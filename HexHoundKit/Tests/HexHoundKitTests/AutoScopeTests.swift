import Testing
@testable import HexHoundKit

@Suite("AutoScope")
struct AutoScopeTests {
    let pkA = String(repeating: "a", count: 64)
    let pkB = String(repeating: "b", count: 64)

    @Test func scopeListDedupesAndDropsWildcard() {
        #expect(AutoScope.parseScopeList(" #DE, nl,*,de,") == ["de", "nl"])
    }

    @Test func sessionAnswerReplacesServerEntryInPlace() {
        let server: [JSONValue] = [.object(JSONObject([("pubkey", .string(pkA)), ("regions", ["be"])])),
                                   .object(JSONObject([("pubkey", .string(pkB)), ("regions", ["nl"])]))]
        let t = AutoScope.mergeRegionTable(serverNodes: server, sessionAnswers: [RegionAnswer(target: pkA, regions: ["de", "*"], truncated: false, at: 9)])
        #expect(t.map { $0.0 } == [pkA, pkB])
        #expect(t[0].1 == RegionEntry(regions: ["de"], wildcard: true, at: 9))
    }

    @Test func ambiguousPrefixIsNotCounted() {
        let t: RegionTable = [("aaaa11" + String(repeating: "0", count: 58), RegionEntry(regions: ["be"], wildcard: false, at: 0)),
                              ("aaaa22" + String(repeating: "0", count: 58), RegionEntry(regions: ["be"], wildcard: false, at: 0))]
        #expect(AutoScope.matchHeard(["aaaa"], t).isEmpty)
        #expect(AutoScope.matchHeard(["aaaa11"], t).count == 1)
    }

    @Test func defaultWinsATie() {
        let t: RegionTable = [(pkA, RegionEntry(regions: ["be", "nl"], wildcard: false, at: 0))]
        let c = AutoScope.chooseScope(prefs: ["nl"], companionDefault: "be", heardKeys: ["aaaa"], table: t)
        #expect(c.mode == .scope && c.scope == "be")
    }

    @Test func pruneHeardDropsOld() {
        var h: [String: Millis] = ["a": 0, "b": 299_000]
        AutoScope.pruneHeard(&h, now: 300_001)
        #expect(Array(h.keys) == ["b"])
    }
}
