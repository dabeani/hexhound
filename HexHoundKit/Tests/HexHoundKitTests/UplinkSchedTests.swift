import Testing
@testable import HexHoundKit

@Suite("UplinkSched")
struct UplinkSchedTests {
    @Test func firstPingWithGoodFixGoesOut() {
        let fix = Fix(lat: 50.85, lon: 4.35, accM: 10)
        #expect(UplinkSched.pingDecision(now: 1e12, fix: fix, last: nil, sentTimes: [], recentCells: [:], cfg: Config())
                == .send(cell: UplinkSched.skipCell(fix)))
    }

    @Test func poorAccuracyIsRoundedLikeJS() {
        let fix = Fix(lat: 50.85, lon: 4.35, accM: 120.5)
        #expect(UplinkSched.pingDecision(now: 0, fix: fix, last: nil, sentTimes: [], recentCells: [:], cfg: Config()) == .skip(reason: "GPS accuracy 121 m"))
    }

    @Test func hourlyCapCountsOnlyTheLastHour() {
        var cfg = Config(); cfg.uplinkMaxPerHour = 1
        let fix = Fix(lat: 1, lon: 1, accM: 5)
        let now: Millis = 10_000_000
        #expect(UplinkSched.pingDecision(now: now, fix: fix, last: nil, sentTimes: [now - 10], recentCells: [:], cfg: cfg) == .skip(reason: "hourly cap 1"))
        if case .send = UplinkSched.pingDecision(now: now, fix: fix, last: nil, sentTimes: [now - 3_700_000], recentCells: [:], cfg: cfg) {} else { Issue.record("expected send") }
    }
}
