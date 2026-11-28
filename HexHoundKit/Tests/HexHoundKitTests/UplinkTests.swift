// Uplink health decisions (Uplink.swift); the full matrix is in GoldenAppTests.
import Testing
@testable import HexHoundKit

@Suite("uplink")
struct UplinkTests {
    @Test func noConfigWarnsEvenBeforeConnect() {
        #expect(Uplink.uplinkWarning(.noConfig, connected: false) != nil)
        #expect(Uplink.uplinkWarning(.down, connected: false) == nil)
        #expect(Uplink.uplinkWarning(.ok) == nil)
    }

    @Test func headerNeverCarriesThePassword() {
        var c = Config()
        c.mqttUrl = "wss://b"
        c.mqttPassword = "hunter2"
        let h = Uplink.buildLogHeader(LogHeaderInfo(version: "1.0.0", nowISO: "t", config: c, fwVer: nil, regionsSupported: false,
                                                    companionName: "", companionPubkey: "", uplink: "ok", pending: 0, lineCount: 0), title: "HexHound debug log")
        #expect(!h.contains("hunter2"))
        #expect(h.hasSuffix("==============================\n"))
    }

    @Test func heldQueueIsNamed() {
        #expect(Uplink.pushOutcome(uplink: .ok, pending: 3, published: 0, held: true).message.hasPrefix("3 record(s) held"))
    }
}
