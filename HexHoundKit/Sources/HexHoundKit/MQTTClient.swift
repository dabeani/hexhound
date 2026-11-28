// A publish-only MQTT 3.1.1 client over WebSocket/TLS (wss, subprotocol "mqtt"): the
// part of mqtt.js the JS publisher used, with the same lifecycle events so the app
// wiring (app.js onBrokerStatus) ports one to one:
//
//   connect    a CONNACK with return code 0 arrived
//   error      a refused CONNACK ("Connection refused: …"), a connack timeout, a
//              keepalive timeout, or a socket error
//   close      the socket ended, for whatever reason
//   offline    the first close of an outage (once, until the next connect)
//   reconnect  the reconnect timer fired and a new attempt starts
//
// Two mqtt.js field failures shaped this (publisher.js has the logs):
//   - its keepalive ran on a Worker clock that drifted from the page's while an
//     Android device slept, raising bogus 'Keepalive timeout's. Here the keepalive is
//     a plain main-actor sleep loop, one clock domain, re-armed on every CONNACK.
//   - a forced reconnect while a CONNECT was unanswered orphaned the old socket, whose
//     later close tore down the live session. reconnect() declines in that state, and
//     every callback carries the generation of the socket it belongs to, so a stale
//     socket can never touch the current one.
import Foundation

public enum MQTTEvent: Equatable, Sendable {
    case connect(returnCode: UInt8)
    case reconnect
    case offline
    case close
    case error(String)
}

public struct MQTTOptions: Sendable {
    public var url: String
    public var username: String
    public var password: String
    public var clientId: String
    public var keepaliveSecs: Int = 60
    public var reconnectPeriodMs: Double = 4000
    public var connectTimeoutMs: Double = 30000
    public var clean = true
    /// false accepts any broker certificate (self-signed or private CA). Settings ›
    /// MQTT broker › "Verify TLS certificate". The connection stays encrypted; only the
    /// server's identity is no longer checked, so it is off only by explicit choice.
    public var verifyTLS = true
    /// Tests only: the keepalive interval in ms instead of keepaliveSecs × 1000.
    public var keepaliveIntervalMsOverride: Double?

    public init(url: String, username: String, password: String, clientId: String) {
        self.url = url
        self.username = username
        self.password = password
        self.clientId = clientId
    }

    var keepaliveMs: Double { keepaliveIntervalMsOverride ?? Double(keepaliveSecs) * 1000 }
}

public struct MQTTError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

/// One WebSocket connection. open() is called once per instance; the callbacks fire on
/// the main actor. close() must not call onClose (the client already knows).
@MainActor
public protocol WebSocketTransport: AnyObject {
    func open(url: String,
              onOpen: @escaping @MainActor () -> Void,
              onMessage: @escaping @MainActor (Bytes) -> Void,
              onClose: @escaping @MainActor (String?) -> Void)
    func send(_ bytes: Bytes)
    func close()
}

@MainActor
public final class MQTTClient {
    public let options: MQTTOptions
    public var onEvent: ((MQTTEvent) -> Void)?

    public private(set) var connected = false
    private let makeTransport: @MainActor () -> WebSocketTransport
    private var transport: WebSocketTransport?
    private var generation = 0
    private var decoder = MQTTStreamDecoder()
    private var ended = false
    private var outage = false // mqtt.js `reconnecting`: offline already said for this outage
    private var reconnectTask: Task<Void, Never>?
    private var connackTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var pingTimeoutTask: Task<Void, Never>?
    private var nextId: UInt16 = 0
    private var pending: [UInt16: CheckedContinuation<Void, Error>] = [:]

    public init(_ options: MQTTOptions, transport: (@MainActor () -> WebSocketTransport)? = nil) {
        self.options = options
        self.makeTransport = transport ?? { [url = options.url, verify = options.verifyTLS] in MQTTTransportKind.make(url: url, verifyTLS: verify) }
    }

    /// An attempt is in flight: a socket is opening or waiting for its CONNACK, with
    /// neither a session nor an armed reconnect timer (publisher.js reconnect()).
    public var reconnecting: Bool { !ended && !connected && reconnectTask == nil && transport != nil }
    public var reconnectTimerArmed: Bool { reconnectTask != nil }

    /// Starts connecting. Non-blocking; the outcome arrives as events.
    public func connect() {
        guard !ended, transport == nil, reconnectTask == nil else { return }
        startAttempt()
    }

    /// Forces a fresh attempt now. Declines (false) while a CONNECT is still unanswered:
    /// a second socket would orphan the first (see the file comment).
    @discardableResult
    public func reconnect() -> Bool {
        guard !ended else { return false }
        if !connected && reconnectTask == nil { return false }
        reconnectTask?.cancel()
        reconnectTask = nil
        if transport != nil { dropConnection(emitClose: true, scheduleRetry: false) }
        onEvent?(.reconnect)
        startAttempt()
        return true
    }

    /// Ends the client for good: no more events, timers or reconnects.
    public func end() {
        guard !ended else { return }
        ended = true
        if connected { transport?.send(MQTTCodec.disconnect()) }
        reconnectTask?.cancel(); reconnectTask = nil
        stopTimers()
        transport?.close()
        transport = nil
        generation += 1
        connected = false
        failPending("client ended")
        onEvent = nil
    }

    /// QoS 1 publish; returns once the broker's PUBACK for this packet arrives. Fails
    /// at once when not connected, and when the socket drops before the ack.
    public func publish(topic: String, payload: String) async throws {
        guard connected, let t = transport else { throw MQTTError("client disconnected") }
        nextId = nextId == UInt16.max ? 1 : nextId + 1
        let id = nextId
        let frame = MQTTCodec.publish(topic: topic, payload: Array(payload.utf8), qos: 1, packetId: id)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            pending[id] = c
            t.send(frame)
        }
    }

    // MARK: - Lifecycle

    private func startAttempt() {
        generation += 1
        let gen = generation
        decoder = MQTTStreamDecoder()
        let t = makeTransport()
        transport = t
        connackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.options.connectTimeoutMs ?? 0) * 1_000_000))
            guard let self, !Task.isCancelled, self.generation == gen, !self.connected else { return }
            self.onEvent?(.error("connack timeout"))
            self.dropConnection(emitClose: true, scheduleRetry: true)
        }
        t.open(url: options.url, onOpen: { [weak self] in
            guard let self, self.generation == gen else { return }
            let o = self.options
            self.transport?.send(MQTTCodec.connect(clientId: o.clientId, username: o.username, password: o.password,
                                                   keepalive: o.keepaliveSecs, clean: o.clean))
        }, onMessage: { [weak self] bytes in
            guard let self, self.generation == gen else { return }
            self.receive(bytes)
        }, onClose: { [weak self] reason in
            guard let self, self.generation == gen else { return }
            if let reason { self.onEvent?(.error(reason)) }
            self.dropConnection(emitClose: true, scheduleRetry: true, alreadyClosed: true)
        })
    }

    private func receive(_ bytes: Bytes) {
        let packets: [MQTTPacket]
        do { packets = try decoder.feed(bytes) } catch {
            onEvent?(.error(String(describing: error)))
            dropConnection(emitClose: true, scheduleRetry: true)
            return
        }
        for p in packets {
            switch p {
            case .connack(_, let rc):
                connackTask?.cancel(); connackTask = nil
                if rc == 0 {
                    connected = true
                    outage = false
                    startKeepalive()
                    onEvent?(.connect(returnCode: rc))
                } else {
                    onEvent?(.error("Connection refused: " + MQTTCodec.connackReason(rc)))
                    dropConnection(emitClose: true, scheduleRetry: true)
                    return
                }
            case .puback(let id):
                pending.removeValue(forKey: id)?.resume()
            case .pingresp:
                pingTimeoutTask?.cancel(); pingTimeoutTask = nil
            default:
                break
            }
        }
    }

    private func startKeepalive() {
        keepaliveTask?.cancel()
        pingTimeoutTask?.cancel(); pingTimeoutTask = nil
        let gen = generation
        let interval = options.keepaliveMs
        guard interval > 0 else { return }
        keepaliveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000))
                guard let self, !Task.isCancelled, self.generation == gen, self.connected else { return }
                if self.pingTimeoutTask != nil { continue } // a ping is still unanswered
                self.transport?.send(MQTTCodec.pingreq())
                self.pingTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(interval / 2 * 1_000_000))
                    guard let self, !Task.isCancelled, self.generation == gen, self.connected else { return }
                    self.onEvent?(.error("Keepalive timeout"))
                    self.dropConnection(emitClose: true, scheduleRetry: true)
                }
            }
        }
    }

    private func stopTimers() {
        connackTask?.cancel(); connackTask = nil
        keepaliveTask?.cancel(); keepaliveTask = nil
        pingTimeoutTask?.cancel(); pingTimeoutTask = nil
    }

    private func failPending(_ why: String) {
        let p = pending
        pending = [:]
        for (_, c) in p { c.resume(throwing: MQTTError(why)) }
    }

    /// Tears the current socket down: close event, offline once per outage, and the
    /// reconnect timer unless the caller starts the next attempt itself.
    private func dropConnection(emitClose: Bool, scheduleRetry: Bool, alreadyClosed: Bool = false) {
        stopTimers()
        if !alreadyClosed { transport?.close() }
        transport = nil
        generation += 1
        connected = false
        failPending("connection closed")
        if emitClose { onEvent?(.close) }
        guard scheduleRetry, !ended, reconnectTask == nil else { return }
        if !outage { outage = true; onEvent?(.offline) }
        let period = options.reconnectPeriodMs
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(period * 1_000_000))
            guard let self, !Task.isCancelled, !self.ended else { return }
            self.reconnectTask = nil
            self.onEvent?(.reconnect)
            self.startAttempt()
        }
    }
}

// MARK: - URLSession WebSocket

/// The real transport: URLSessionWebSocketTask with the "mqtt" subprotocol, binary
/// messages. One URLSession per connection, invalidated on close (a session retains its
/// delegate, so it must be invalidated or every connection would leak).
@MainActor
public final class URLSessionWebSocketTransport: NSObject, WebSocketTransport {
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var onOpen: (@MainActor () -> Void)?
    private var onMessage: (@MainActor (Bytes) -> Void)?
    private var onClose: (@MainActor (String?) -> Void)?
    private var closed = false

    private let verifyTLS: Bool

    public init(verifyTLS: Bool = true) {
        self.verifyTLS = verifyTLS
        super.init()
    }

    public func open(url: String, onOpen: @escaping @MainActor () -> Void,
                     onMessage: @escaping @MainActor (Bytes) -> Void,
                     onClose: @escaping @MainActor (String?) -> Void) {
        self.onOpen = onOpen
        self.onMessage = onMessage
        self.onClose = onClose
        guard let u = URL(string: url) else {
            Task { @MainActor in self.fail("invalid broker URL") }
            return
        }
        let delegate = Delegate(owner: self, verifyTLS: verifyTLS)
        let s = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        session = s
        let t = s.webSocketTask(with: u, protocols: ["mqtt"])
        t.maximumMessageSize = 1 << 20
        task = t
        t.resume()
        receiveLoop(t)
    }

    private func receiveLoop(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, !self.closed, self.task === t else { return }
                switch result {
                case .success(let msg):
                    switch msg {
                    case .data(let d): self.onMessage?(Bytes(d))
                    case .string(let s): self.onMessage?(Array(s.utf8))
                    @unknown default: break
                    }
                    self.receiveLoop(t)
                case .failure(let e):
                    self.fail(e.localizedDescription)
                }
            }
        }
    }

    public func send(_ bytes: Bytes) {
        guard let t = task, !closed else { return }
        t.send(.data(Data(bytes))) { [weak self] err in
            guard let err else { return }
            Task { @MainActor in self?.fail(err.localizedDescription) }
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        task = nil
        session = nil
    }

    fileprivate func opened() { if !closed { onOpen?() } }

    fileprivate func fail(_ reason: String?) {
        guard !closed else { return }
        let cb = onClose
        close()
        cb?(reason)
    }

    private final class Delegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
        weak var owner: URLSessionWebSocketTransport?
        let verifyTLS: Bool
        init(owner: URLSessionWebSocketTransport, verifyTLS: Bool) { self.owner = owner; self.verifyTLS = verifyTLS }

        // TLS verification off: trust whatever certificate the broker presents.
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if !verifyTLS, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
            Task { @MainActor [weak self] in self?.owner?.opened() }
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            Task { @MainActor [weak self] in self?.owner?.fail(nil) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let msg = error?.localizedDescription
            Task { @MainActor [weak self] in self?.owner?.fail(msg) }
        }
    }
}
