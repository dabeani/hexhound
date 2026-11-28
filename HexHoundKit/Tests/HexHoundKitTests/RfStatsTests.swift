import Testing
@testable import HexHoundKit

@Suite("RfStats")
struct RfStatsTests {
    @Test func recvErrorsAbsentOnShortPacketsFrame() {
        let short: Bytes = [24, 2] + Bytes(repeating: 0, count: 24)
        guard case .packets(let p)? = RfStats.parseStats(short) else { Issue.record("no parse"); return }
        #expect(p.recvErrors == nil)
        let rec = RfStats.mergeSample(core: RfCore(batteryMv: 1, uptimeSecs: 2, errors: 3, queueLen: 4),
                                      radio: RfRadio(noiseFloor: -110, lastRssi: -90, lastSnr: 2.5, txAirSecs: 1, rxAirSecs: 2),
                                      packets: p, fix: Fix(lat: 1, lon: 2, accM: 3), atISO: "t", stationary: false)
        #expect(rec?.has("recv_errors") == false)
        #expect(rec?.keys.first == "kind" && rec?["kind"] == "rf")
    }

    @Test func noFixMeansNoSample() {
        #expect(RfStats.mergeSample(core: nil, radio: nil, packets: nil, fix: nil, atISO: "t", stationary: false) == nil)
    }

    @Test func movingSampleDueByTimeOrDistance() {
        let last = RfLast(at: 0, lat: 50, lon: 4)
        #expect(!RfStats.rfSampleDue(now: 1000, last: last, fix: Fix(lat: 50, lon: 4, accM: 5), paused: false))
        #expect(RfStats.rfSampleDue(now: RfStats.movingMs, last: last, fix: nil, paused: false))
        #expect(RfStats.rfSampleDue(now: 1000, last: last, fix: Fix(lat: 50.001, lon: 4, accM: 5), paused: false))
        #expect(RfStats.rfSampleDue(now: 0, last: last, fix: nil, paused: true))
    }
}
