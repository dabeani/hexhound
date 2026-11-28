// Recent-list merging (Recent.swift); sequences are in GoldenAppTests.
import Testing
@testable import HexHoundKit

@Suite("recent")
struct RecentTests {
    @Test func mergeKeepsResolvedNameAndLongestKey() {
        var list = Recent.upsertHeard([], Reception(key: "152c", keylen: 2, snr: 1, rssi: -90, src: .rxlog, now: 1), max: 5)
        list[0].name = "Roof"
        list[0].requested = true
        list = Recent.upsertHeard(list, Reception(key: "152cabcd", keylen: 4, snr: 2, rssi: -80, src: .rxlog, now: 2), max: 5)
        #expect(list.count == 1)
        #expect(list[0].key == "152cabcd" && list[0].count == 2 && list[0].name == "Roof" && list[0].requested)
        list = Recent.upsertHeard(list, Reception(key: "15", keylen: 1, snr: nil, rssi: nil, src: .rxlog, now: 3), max: 5)
        #expect(list[0].key == "152cabcd" && list[0].count == 3 && list[0].snr == nil)
    }

    @Test func capped() {
        var list: [HeardEntry] = []
        for k in ["aa", "bb", "cc"] { list = Recent.upsertHeard(list, Reception(key: k, keylen: 1, snr: 0, rssi: 0, src: .rxlog, now: 0), max: 2) }
        #expect(list.map(\.key) == ["cc", "bb"])
    }
}
