import Testing
@testable import HexHoundKit

@Suite("Live stats (Apple TV live view)")
struct LiveStatsTests {
    @Test func countsPerMinuteAndHistory() {
        var s = LiveStats()
        for i in 0..<5 { s.add(type: "ADVERT", keys: ["a"], from: "A", heardBy: nil, hops: 0, now: 1000 + Double(i)) }
        for i in 0..<3 { s.add(type: "GRP_TXT", keys: ["b", "c"], from: nil, heardBy: "C", hops: 2, now: 1090 + Double(i)) }
        #expect(s.perMinute(now: 1100) == 3)          // the adverts are older than a minute
        #expect(s.perMinuteHistory(now: 1100, minutes: 3) == [0, 5, 3])
        #expect(s.total == 8)
    }

    @Test func typesActiveNodesAndBusiest() {
        var s = LiveStats()
        s.add(type: "ADVERT", keys: ["a", "r"], from: nil, heardBy: nil, hops: 1, now: 10)
        s.add(type: "GRP_TXT", keys: ["b", "r"], from: nil, heardBy: nil, hops: 1, now: 11)
        s.add(type: "GRP_TXT", keys: ["c", "r", "r"], from: nil, heardBy: nil, hops: 2, now: 12)
        #expect(s.types.map(\.type) == ["GRP_TXT", "ADVERT"])
        #expect(s.activeNodes == 4)
        #expect(s.busiest?.key == "r" && s.busiest?.count == 3)   // a node twice in one packet counts once
    }

    @Test func oldEntriesLeaveTheWindowAndTheListStaysShort() {
        var s = LiveStats()
        for i in 0..<40 { s.add(type: "ACK", keys: ["k\(i)"], from: nil, heardBy: nil, hops: 0, now: Double(i)) }
        #expect(s.recent.count == LiveStats.recentMax)
        #expect(s.recent.first?.id == 40)              // newest first
        s.prune(LiveStats.windowS + 100)
        #expect(s.activeNodes == 0 && s.types.isEmpty && s.perMinute(now: LiveStats.windowS + 100) == 0)
        #expect(s.total == 40)
    }
}
