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
