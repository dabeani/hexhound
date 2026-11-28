import Testing
@testable import HexHoundKit

@Suite("Publisher")
@MainActor
struct PublisherTests {
    func make(_ b: FakeBroker) -> (Publisher, Box<[(PublisherState, String?, Int)]>) {
        let p = Publisher(url: "wss://b/ws", username: "u", password: "p", clientId: "cid", transport: b.factory()) {
            $0.reconnectPeriodMs = 20
        }
        let ev = Box<[(PublisherState, String?, Int)]>([])
        p.onStatus = { ev.value.append(($0, $1, $2)) }
        return (p, ev)
    }

    @Test func idsAreMonotonic() {
        let b = FakeBroker()
        let a = Publisher(url: "wss://x", username: "", password: "", clientId: "c", transport: b.factory())
        let c = Publisher(url: "wss://x", username: "", password: "", clientId: "c", transport: b.factory())
        #expect(c.id > a.id)
    }

    @Test func connectResolvesOnConnackAndStatusCarriesId() async throws {
        let b = FakeBroker()
        let (p, ev) = make(b)
        try await p.connect()
        #expect(p.connected())
        #expect(ev.value.first?.0 == .connect)
        #expect(ev.value.first?.1 == "0")
        #expect(ev.value.first?.2 == p.id)
        p.end()
        #expect(!p.connected())
    }

    @Test func connectRejectsOnFirstError() async {
        let b = FakeBroker()
        b.connackCode = 5
        let (p, _) = make(b)
        await #expect(throws: MQTTError.self) { try await p.connect() }
        p.end()
    }

    @Test func publishSendsTopicAndContractPayload() async throws {
        let b = FakeBroker()
        let (p, _) = make(b)
        try await p.connect()
        let rec = JSONObject([("rx_at", "2026-01-01T00:00:00.000Z"), ("raw", "00"), ("snr", 1.5), ("rssi", -80),
                              ("lat", 50.0), ("lon", 4.0), ("acc_m", 3)])
        try await p.publish("pk", rec, name: "")
        #expect(b.published[0].topic == "meshcore/client/pk/packets")
        #expect(b.published[0].payload == #"{"origin_id":"pk","timestamp":"2026-01-01T00:00:00.000Z","type":"PACKET","direction":"rx","raw":"00","SNR":1.5,"RSSI":-80,"gps":{"lat":50,"lon":4,"acc_m":3}}"#)
        p.end()
    }

    @Test func publishTimesOutWithoutAck() async throws {
        let b = FakeBroker()
        b.ackPublishes = false
        let (p, _) = make(b)
        try await p.connect()
        do {
            try await p.publish("pk", JSONObject(), name: "", timeoutMs: 30)
            Issue.record("expected a timeout")
        } catch let e as MQTTError {
            #expect(e.message == "publish timeout")
        }
        p.end()
    }

    @Test func endedPublisherNeitherReconnectsNorReportsConnected() async throws {
        let b = FakeBroker()
        let (p, _) = make(b)
        try await p.connect()
        p.end()
        #expect(p.reconnect() == false)
        #expect(!p.connected())
    }
}
