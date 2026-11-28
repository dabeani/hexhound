import Testing
@testable import HexHoundKit

@Suite("Capture")
struct CaptureTests {
    let fix = Fix(lat: 50.5, lon: 4.5, accM: 6)

    @Test func receptionRecordKeyOrder() {
        let r = Capture.buildReceptionRecord(rawHex: "ab", snr: -1.25, rssi: -99, fix: fix, nowISO: "T")
        #expect(r.keys == ["rx_at", "raw", "snr", "rssi", "lat", "lon", "acc_m"])
        #expect(JSONValue.object(r).stringify() == #"{"rx_at":"T","raw":"ab","snr":-1.25,"rssi":-99,"lat":50.5,"lon":4.5,"acc_m":6}"#)
    }

    @Test func rfLogGates() {
        let hk = HeardKey(heardKey: "aabb", heardKeyLen: 2, src: .rxlog)
        func b(_ hk: HeardKey?, _ on: Bool, _ fix: Fix?, _ ok: Bool) -> JSONObject? {
            Capture.buildRfLogRecord(hk: hk, fullRfLog: on, rawHex: "ab", snr: 1, rssi: 2, fix: fix, captureAllowed: ok, nowISO: "T")
        }
        #expect(b(nil, true, fix, true) != nil)
        #expect(b(hk, true, fix, true) == nil)
        #expect(b(nil, false, fix, true) == nil)
        #expect(b(nil, true, nil, true) == nil)
        #expect(b(nil, true, fix, false) == nil)
    }
}
