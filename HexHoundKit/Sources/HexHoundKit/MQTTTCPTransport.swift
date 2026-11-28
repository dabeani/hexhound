// MQTT over plain TCP (mqtt://, default port 1883) and over TLS (mqtts://, default port
// 8883), next to the WebSocket transport (ws:// / wss://). Network.framework, no
// dependency. The MQTT client is byte-stream based (MQTTStreamDecoder reassembles
// packets), so TCP chunks feed it exactly like WebSocket frames do.
//
// "Verify TLS certificate" off (MQTTOptions.verifyTLS false) accepts whatever certificate
// the broker presents — encrypted, but the server's identity is not checked.
import Foundation
import Network

public enum MQTTTransportKind: Equatable, Sendable {
    case webSocket          // ws:// wss://
    case tcp(tls: Bool)     // mqtt:// mqtts://

    /// The transport for a broker URL, nil for a scheme the app cannot speak.
    public static func forURL(_ url: String) -> MQTTTransportKind? {
        guard let scheme = URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.scheme?.lowercased() else { return nil }
        switch scheme {
        case "ws", "wss": return .webSocket
        case "mqtt", "tcp": return .tcp(tls: false)
        case "mqtts", "ssl", "tls": return .tcp(tls: true)
        default: return nil
        }
    }

    @MainActor
    public static func make(url: String, verifyTLS: Bool) -> WebSocketTransport {
        switch forURL(url) {
        case .tcp(let tls)?: return MQTTTCPTransport(tls: tls, verifyTLS: verifyTLS)
        default: return URLSessionWebSocketTransport(verifyTLS: verifyTLS)
        }
    }
}

@MainActor
public final class MQTTTCPTransport: WebSocketTransport {
    private let tls: Bool
    private let verifyTLS: Bool
    private var conn: NWConnection?
    private var onOpen: (@MainActor () -> Void)?
    private var onMessage: (@MainActor (Bytes) -> Void)?
    private var onClose: (@MainActor (String?) -> Void)?
    private var closed = false
    private var opened = false
    private let queue = DispatchQueue(label: "hexhound.mqtt.tcp")

    public init(tls: Bool, verifyTLS: Bool = true) {
        self.tls = tls
        self.verifyTLS = verifyTLS
    }

    public func open(url: String, onOpen: @escaping @MainActor () -> Void,
                     onMessage: @escaping @MainActor (Bytes) -> Void,
                     onClose: @escaping @MainActor (String?) -> Void) {
        self.onOpen = onOpen
        self.onMessage = onMessage
        self.onClose = onClose
        guard let u = URLComponents(string: url), let host = u.host, !host.isEmpty else {
            Task { @MainActor in self.fail("invalid broker URL") }
            return
        }
        let port = UInt16(u.port ?? (tls ? 8883 : 1883))
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        let params: NWParameters
        if tls {
            let t = NWProtocolTLS.Options()
            if !verifyTLS {
                sec_protocol_options_set_verify_block(t.securityProtocolOptions, { _, _, complete in complete(true) }, queue)
            }
            sec_protocol_options_set_tls_server_name(t.securityProtocolOptions, host)
            params = NWParameters(tls: t, tcp: tcp)
        } else {
            params = NWParameters(tls: nil, tcp: tcp)
        }
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
        conn = c
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.stateChanged(state) }
        }
        c.start(queue: queue)
    }

    private func stateChanged(_ state: NWConnection.State) {
        guard !closed else { return }
        switch state {
        case .ready:
            if !opened {
                opened = true
                onOpen?()
                if let c = conn { receive(c) }
            }
        case .failed(let e): fail(e.localizedDescription)
        case .waiting(let e): fail(e.localizedDescription) // no route now; the client's reconnect timer retries
        case .cancelled: fail(nil)
        default: break
        }
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            let bytes = data.map { Bytes($0) }
            let err = error?.localizedDescription
            Task { @MainActor in
                guard let self, !self.closed, self.conn === c else { return }
                if let b = bytes, !b.isEmpty { self.onMessage?(b) }
                if let err { self.fail(err); return }
                if isComplete { self.fail("connection closed by broker"); return }
                self.receive(c)
            }
        }
    }

    public func send(_ bytes: Bytes) {
        guard let c = conn, !closed else { return }
        c.send(content: Data(bytes), completion: .contentProcessed { [weak self] err in
            guard let err else { return }
            let m = err.localizedDescription
            Task { @MainActor in self?.fail(m) }
        })
    }

    public func close() {
        guard !closed else { return }
        closed = true
        conn?.cancel()
        conn = nil
    }

    private func fail(_ reason: String?) {
        guard !closed else { return }
        closed = true
        conn?.cancel()
        conn = nil
        onClose?(reason)
    }
}
