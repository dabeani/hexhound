import Testing
@testable import HexHoundKit

@Suite("RegionsView")
struct RegionsViewTests {
    @Test func lastFiveMostRecentFirstWithWildcardSplitOut() {
        let answers = (0..<7).map { RegionAnswer(target: "t\($0)", regions: $0 == 6 ? ["*"] : ["r\($0)"], truncated: false, at: Double($0)) }
        let rows = RegionsView.rows(answers)
        #expect(rows.map(\.target) == ["t6", "t5", "t4", "t3", "t2"])
        #expect(rows[0].unscoped && rows[0].declaresNothing && rows[0].regions.isEmpty)
        #expect(rows[1].name == "")
    }
}
