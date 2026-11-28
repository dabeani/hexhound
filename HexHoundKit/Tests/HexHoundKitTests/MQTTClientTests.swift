// MQTTClient and Publisher against a fake broker (UploadTestSupport below).
import Testing
@testable import HexHoundKit

@MainActor
final class FakeBroker {
    var connackCode: UInt8 = 0
    var answerConnect = true
    var ackPublishes = true
    var answerPings = true
    var openSockets = true
    private(set) var sockets: [FakeSocket] = []
    private(set) var published: [(topic: String, payload: String)] = []
    private(set) var pings = 0
    private(set) var disconnects = 0

    func factory() -> @MainActor () -> WebSocketTransport {
        { [unowned self] in
            let s = FakeSocket(self)
            self.sockets.append(s)
            return s
        }
    }

    var current: FakeSocket? { sockets.last }
    var attempts: Int { sockets.count }

    fileprivate func received(_ b: Bytes, on s: FakeSocket) {
        switch b[0] >> 4 {
        case 1: if answerConnect { s.deliver([0x20, 0x02, 0x00, connackCode]) }
        case 3:
            // topic length at the byte after the 1-4 byte remaining length
            var i = 1
            while b[i] & 0x80 != 0 { i += 1 }
            i += 1
            let tl = Int(b[i]) << 8 | Int(b[i + 1])
            let topic = String(decoding: b[(i + 2)..<(i + 2 + tl)], as: UTF8.self)
            let idAt = i + 2 + tl
            let payload = String(decoding: b[(idAt + 2)...], as: UTF8.self)
            published.append((topic, payload))
            if ackPublishes { s.deliver([0x40, 0x02, b[idAt], b[idAt + 1]]) }
        case 12:
            pings += 1
            if answerPings { s.deliver([0xd0, 0x00]) }
        case 14: disconnects += 1
        default: break
        }
    }
}

@MainActor
final class FakeSocket: WebSocketTransport {
    unowned let broker: FakeBroker
    var onMessage: (@MainActor (Bytes) -> Void)?
    var onClose: (@MainActor (String?) -> Void)?
    private(set) var closedByClient = false
    init(_ b: FakeBroker) { broker = b }

    func open(url: String, onOpen: @escaping @MainActor () -> Void, onMessage: @escaping @MainActor (Bytes) -> Void,
              onClose: @escaping @MainActor (String?) -> Void) {
        self.onMessage = onMessage
        self.onClose = onClose
        let ok = broker.openSockets
        Task { @MainActor in ok ? onOpen() : onClose("connection refused") }
    }
    func send(_ bytes: Bytes) {
        guard !closedByClient else { return }
        broker.received(bytes, on: self)
    }
    func close() { closedByClient = true }
    func deliver(_ b: Bytes) { Task { @MainActor in if !self.closedByClient { self.onMessage?(b) } } }
    /// The network drops the socket.
    func drop() { onClose?("socket dropped") }
}

@MainActor
func eventually(_ ms: Double = 2000, _ cond: @MainActor () -> Bool) async -> Bool {
    let end = nowMs() + ms
    while nowMs() < end {
        if cond() { return true }
        await sleepMs(5)
    }
    return cond()
}

@MainActor
func makeClient(_ broker: FakeBroker, reconnectMs: Double = 50, keepaliveMs: Double? = nil, connectTimeoutMs: Double = 30000) -> (MQTTClient, Box<[MQTTEvent]>) {
    var o = MQTTOptions(url: "wss://broker/ws", username: "u", password: "p", clientId: "cid")
    o.reconnectPeriodMs = reconnectMs
    o.keepaliveIntervalMsOverride = keepaliveMs
    o.connectTimeoutMs = connectTimeoutMs
    let c = MQTTClient(o, transport: broker.factory())
    let events = Box<[MQTTEvent]>([])
    c.onEvent = { events.value.append($0) }
    return (c, events)
}

@MainActor
final class Box<T> {
    var value: T
    init(_ v: T) { value = v }
}

@Suite("MQTT client")
@MainActor
struct MQTTClientTests {
    @Test func connectsAndPublishesWithAck() async throws {
        let b = FakeBroker()
        let (c, ev) = makeClient(b)
        c.connect()
        #expect(await eventually { c.connected })
        #expect(ev.value == [.connect(returnCode: 0)])
        try await c.publish(topic: "t/1", payload: "{\"a\":1}")
        #expect(b.published.map(\.topic) == ["t/1"])
        #expect(b.published[0].payload == "{\"a\":1}")
        c.end()
        #expect(b.disconnects == 1)
    }

    @Test func publishWhileDisconnectedFailsAtOnce() async {
        let b = FakeBroker()
        let (c, _) = makeClient(b)
        await #expect(throws: MQTTError.self) { try await c.publish(topic: "t", payload: "x") }
    }

    @Test func dropBeforeAckFailsThePublishAndReconnects() async throws {
        let b = FakeBroker()
        b.ackPublishes = false
        let (c, ev) = makeClient(b)
        c.connect()
        #expect(await eventually { c.connected })
        let t = Task { @MainActor in try await c.publish(topic: "t", payload: "x") }
        #expect(await eventually { b.published.count == 1 })
        b.current!.drop()
        await #expect(throws: MQTTError.self) { try await t.value }
        #expect(!c.connected)
        #expect(await eventually { c.connected })
        #expect(b.attempts == 2)
        #expect(ev.value == [.connect(returnCode: 0), .error("socket dropped"), .close, .offline, .reconnect, .connect(returnCode: 0)])
        c.end()
    }

    @Test func refusedConnackIsAnErrorThenClose() async {
        let b = FakeBroker()
        b.connackCode = 4
        let (c, ev) = makeClient(b, reconnectMs: 10_000)
        c.connect()
        #expect(await eventually { ev.value.count >= 3 })
        #expect(ev.value == [.error("Connection refused: Bad username or password"), .close, .offline])
        #expect(!c.connected)
        #expect(c.reconnectTimerArmed)
        c.end()
    }

    @Test func offlineIsSaidOncePerOutage() async {
        let b = FakeBroker()
        b.openSockets = false
        let (c, ev) = makeClient(b, reconnectMs: 20)
        c.connect()
        #expect(await eventually { b.attempts >= 3 })
        c.end()
        #expect(ev.value.filter { $0 == .offline }.count == 1)
        #expect(ev.value.filter { $0 == .reconnect }.count >= 2)
    }

    @Test func reconnectDeclinesWhileConnectUnanswered() async {
        let b = FakeBroker()
        b.answerConnect = false
        let (c, _) = makeClient(b)
        c.connect()
        await sleepMs(20)
        #expect(c.reconnecting)
        #expect(c.reconnect() == false)
        #expect(b.attempts == 1)
        c.end()
    }

    @Test func reconnectWhenConnectedOpensAFreshSocket() async {
        let b = FakeBroker()
        let (c, ev) = makeClient(b)
        c.connect()
        #expect(await eventually { c.connected })
        #expect(c.reconnect())
        #expect(b.sockets[0].closedByClient)
        #expect(await eventually { c.connected && b.attempts == 2 })
        #expect(ev.value == [.connect(returnCode: 0), .close, .reconnect, .connect(returnCode: 0)])
        c.end()
    }

    @Test func staleSocketCannotTouchTheLiveSession() async {
        let b = FakeBroker()
        let (c, _) = makeClient(b)
        c.connect()
        #expect(await eventually { c.connected })
        c.reconnect()
        #expect(await eventually { c.connected && b.attempts == 2 })
        b.sockets[0].drop() // the orphan closes late
        await sleepMs(20)
        #expect(c.connected)
        c.end()
    }

    @Test func keepaliveTimeoutDropsAndReconnects() async {
        let b = FakeBroker()
        b.answerPings = false
        let (c, ev) = makeClient(b, reconnectMs: 20, keepaliveMs: 40)
        c.connect()
        #expect(await eventually { ev.value.contains(.error("Keepalive timeout")) })
        #expect(b.pings >= 1)
        b.answerPings = true
        #expect(await eventually { c.connected && b.attempts >= 2 })
        c.end()
    }

    @Test func answeredPingsKeepTheSession() async {
        let b = FakeBroker()
        let (c, ev) = makeClient(b, keepaliveMs: 20)
        c.connect()
        #expect(await eventually { b.pings >= 4 })
        #expect(c.connected)
        #expect(!ev.value.contains(.error("Keepalive timeout")))
        c.end()
    }

    @Test func connackTimeout() async {
        let b = FakeBroker()
        b.answerConnect = false
        let (c, ev) = makeClient(b, reconnectMs: 10_000, connectTimeoutMs: 30)
        c.connect()
        #expect(await eventually { ev.value.contains(.error("connack timeout")) })
        #expect(ev.value.contains(.close))
        c.end()
    }

    @Test func endStopsEverything() async {
        let b = FakeBroker()
        b.openSockets = false
        let (c, ev) = makeClient(b, reconnectMs: 10)
        c.connect()
        #expect(await eventually { b.attempts >= 1 })
        c.end()
        let n = b.attempts
        let e = ev.value.count
        await sleepMs(60)
        #expect(b.attempts == n)
        #expect(ev.value.count == e)
        #expect(c.reconnect() == false)
    }
}
