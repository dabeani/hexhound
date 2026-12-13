import Testing
@testable import HexHoundKit

@Suite("Observer") @MainActor
struct ObserverTests {
    let pk = "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"

    @Test func regionCodes() {
        #expect(Observer.normalizeRegion(" vie ") == "VIE")
        #expect(Observer.regionValid("vie"))
        #expect(Observer.regionValid("AT1"))
        #expect(!Observer.regionValid(""))
        #expect(!Observer.regionValid("V"))
        #expect(!Observer.regionValid("VI/E"))
        #expect(!Observer.regionValid("V#"))
        #expect(!Observer.regionValid("ABCDEFGHIJK"))
    }

    @Test func advertGoesToTheObserverTopic() {
        let rec = Observer.advertRecord(rawHex: "1100ab", snr: 6.25, rssi: -88, fix: nil, region: "vie", nowISO: "T")
        #expect(Publisher.topicFor(pk, rec) == "meshcore/VIE/" + pk + "/packets")
        let p = Publisher.payloadFor(pk, rec, name: "BMK")
        #expect(JSONValue.object(p).stringify()
                == #"{"origin_id":""# + pk + #"","origin":"BMK","timestamp":"T","type":"PACKET","direction":"rx","raw":"1100ab","SNR":6.25,"RSSI":-88}"#)
    }

    /// The app shows every packet type it can attribute (heard list, radar, Nerd); only the
    /// observer feed is limited to adverts.
    @Test func onlyAdvertsGoToTheObserverButAllTypesAreHeard() {
        for pt in 0..<16 {
            // FLOOD, one 2-byte hop (path byte 0x41), then some payload
            let raw: Bytes = [UInt8(pt << 2 | 1), 0x41, 0xab, 0xcd] + Bytes(repeating: 0x11, count: 40)
            let pkt = MeshPacket.parse(raw)
            #expect(Observer.isAdvert(pkt) == (pt == MeshPacket.payloadTypeAdvert), "type \(pt)")
            let heard = MeshPacket.deriveHeardKey("rx", pkt)
            // TRACE alone carries per-hop SNR in its path, not node ids
            #expect((heard != nil) == (pt != MeshPacket.payloadTypeTrace), "type \(pt)")
            if pt != MeshPacket.payloadTypeTrace { #expect(heard?.heardKey == "abcd") }
        }
    }

    @Test func advertCarriesPositionWhenThereIsOne() {
        let rec = Observer.advertRecord(rawHex: "11", snr: 1, rssi: -90, fix: Fix(lat: 48.2, lon: 16.4, accM: 5), region: "VIE", nowISO: "T")
        let p = Publisher.payloadFor(pk, rec, name: "")
        #expect(p["gps"] == .object(JSONObject([("lat", .number(48.2)), ("lon", .number(16.4)), ("acc_m", .number(5))])))
        #expect(p["origin"] == nil)
    }

    @Test func statusAnnouncesTheCompanion() {
        let rec = Observer.statusRecord(region: "VIE", clientVersion: "HexHound/1.2.0", nowISO: "T")
        #expect(Publisher.topicFor(pk, rec) == "meshcore/VIE/" + pk + "/status")
        #expect(JSONValue.object(Publisher.payloadFor(pk, rec, name: "BMK")).stringify()
                == #"{"status":"online","timestamp":"T","origin":"BMK","origin_id":""# + pk + #"","client_version":"HexHound/1.2.0"}"#)
    }

    @Test func statusCarriesTheDevice() {
        var d = Observer.Device()
        d.model = "Heltec V3"; d.firmware = "v1.11.0"; d.radio = "869.525,250,11,5"; d.repeats = false
        d.batteryMv = 4012; d.uptimeSecs = 3600; d.noiseFloor = -112; d.txAirSecs = 12; d.rxAirSecs = 340
        d.recvErrors = 3; d.packetsSent = 20; d.packetsRecv = 900
        let rec = Observer.statusRecord(region: "VIE", clientVersion: "HexHound/1.3.0", device: d, nowISO: "T")
        #expect(JSONValue.object(Publisher.payloadFor(pk, rec, name: "BMK")).stringify()
                == #"{"status":"online","timestamp":"T","origin":"BMK","origin_id":""# + pk
                + #"","client_version":"HexHound/1.3.0","model":"Heltec V3","firmware_version":"v1.11.0","radio":"869.525,250,11,5","repeat":"off","#
                + #""stats":{"battery_mv":4012,"uptime_secs":3600,"noise_floor":-112,"tx_air_secs":12,"rx_air_secs":340,"recv_errors":3,"packets_sent":20,"packets_recv":900}}"#)
    }

    @Test func statusLeavesUnknownsOut() {
        var d = Observer.Device()
        d.model = "T-Beam"; d.noiseFloor = 0 // 0 = the radio has not measured yet
        let rec = Observer.statusRecord(region: "VIE", clientVersion: "HexHound/1.3.0", device: d, nowISO: "T")
        #expect(JSONValue.object(Publisher.payloadFor(pk, rec, name: "")).stringify()
                == #"{"status":"online","timestamp":"T","origin_id":""# + pk + #"","client_version":"HexHound/1.3.0","model":"T-Beam"}"#)
    }

    @Test func coverageTopicsUnchanged() {
        #expect(Publisher.topicFor(pk, JSONObject([("raw", .string("ab"))])) == "meshcore/client/" + pk + "/packets")
    }

    @Test func configIsOffByDefault() throws {
        let c = try ConfigLoader.normalize(.object(JSONObject([("mqttUrl", .string("mqtt://h"))])))
        #expect(!c.observerAdverts && !c.observerActive)
        let on = try ConfigLoader.normalize(.object(JSONObject([("mqttUrl", .string("mqtt://h")), ("observerAdverts", .bool(true)), ("observerRegion", .string("vie"))])))
        #expect(on.observerActive && on.observerRegion == "VIE")
    }
}
