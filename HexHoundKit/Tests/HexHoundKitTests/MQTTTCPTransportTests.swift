// mqtt:// / mqtts:// next to ws:// / wss://: the scheme picks the transport, and a real
// TCP round trip against a loopback "broker" (NWListener) connects and gets a PUBACK.
import Foundation
import Network
import Testing
@testable import HexHoundKit

@Suite("mqtt tcp transport")
@MainActor
struct MQTTTCPTransportTests {
    @Test func schemePicksTransport() {
        #expect(MQTTTransportKind.forURL("wss://b.example:8084/ws") == .webSocket)
        #expect(MQTTTransportKind.forURL("ws://10.0.0.2:8083/mqtt") == .webSocket)
        #expect(MQTTTransportKind.forURL("mqtt://b.example") == .tcp(tls: false))
        #expect(MQTTTransportKind.forURL("MQTTS://b.example:8883") == .tcp(tls: true))
        #expect(MQTTTransportKind.forURL("tcp://b") == .tcp(tls: false))
        #expect(MQTTTransportKind.forURL("ssl://b") == .tcp(tls: true))
        #expect(MQTTTransportKind.forURL("https://b") == nil)
        #expect(MQTTTransportKind.forURL("b.example") == nil)
    }

    /// A one-connection broker: answers CONNECT with CONNACK rc 0 and every QoS1
    /// PUBLISH with its PUBACK. Records the topics it was sent.
    final class LoopbackBroker: @unchecked Sendable {
        let listener: NWListener
        let q = DispatchQueue(label: "test.broker")
        var buf: [UInt8] = []
        var topics: [String] = []
        let lock = NSLock()

        init() throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [weak self] c in
                guard let self else { c.cancel(); return }
                c.start(queue: self.q)
                self.read(c)
            }
            listener.start(queue: q)
        }

        var port: UInt16? { listener.port?.rawValue }

        func read(_ c: NWConnection) {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
                guard let self else { c.cancel(); return }
                if let d = data { self.buf += Bytes(d); self.drain(c) }
                if done || err != nil { return }
                self.read(c)
            }
        }

        func drain(_ c: NWConnection) {
            while buf.count >= 2 {
                var mult = 1, len = 0, i = 1
                while true {
                    guard i < buf.count else { return }
                    len += Int(buf[i] & 0x7f) * mult
                    if buf[i] & 0x80 == 0 { break }
                    mult *= 128; i += 1
                }
                let total = i + 1 + len
                guard buf.count >= total else { return }
                let pkt = Array(buf[0..<total]); buf.removeFirst(total)
                switch pkt[0] >> 4 {
                case 1: c.send(content: Data([0x20, 0x02, 0x00, 0x00]), completion: .idempotent) // CONNACK rc 0
                case 3:
                    let body = Array(pkt[(i + 1)...])
                    let tl = Int(body[0]) << 8 | Int(body[1])
                    lock.lock(); topics.append(String(decoding: body[2..<(2 + tl)], as: UTF8.self)); lock.unlock()
                    c.send(content: Data([0x40, 0x02, body[2 + tl], body[3 + tl]]), completion: .idempotent) // PUBACK
                case 12: c.send(content: Data([0xd0, 0x00]), completion: .idempotent) // PINGRESP
                default: break
                }
            }
        }
    }

    @Test func connectsAndPublishesOverPlainTCP() async throws {
        let broker = try LoopbackBroker()
        var waited = 0
        while broker.port == nil || broker.port == 0 { try await Task.sleep(nanoseconds: 20_000_000); waited += 1; if waited > 100 { break } }
        let port = try #require(broker.port)
        let p = Publisher(url: "mqtt://127.0.0.1:\(port)", username: "u", password: "p", clientId: "ab".repeated(32))
        try await p.connect()
        #expect(p.connected())
        let rec = JSONObject([("rx_at", "2026-11-28T00:00:00.000Z"), ("raw", "00"), ("snr", 1.5), ("rssi", -90),
                              ("lat", 50.0), ("lon", 4.0), ("acc_m", 5)])
        try await p.publish("ab".repeated(32), rec, name: "x", timeoutMs: 3000)
        let topics = broker.lock.withLock { broker.topics }
        #expect(topics == ["meshcore/client/" + "ab".repeated(32) + "/packets"])
        p.end()
        broker.listener.cancel()
    }
}

private extension String {
    func repeated(_ n: Int) -> String { String(repeating: self, count: n) }
}
