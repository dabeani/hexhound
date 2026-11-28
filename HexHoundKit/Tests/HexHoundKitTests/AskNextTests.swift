import Testing
@testable import HexHoundKit

@Suite("AskNext")
struct AskNextTests {
    @Test func nameFirstThenRegionsThenNothing() {
        var ctx = AskNext.AskCtx(regionsOn: true, namesOn: true, regionsAnswered: [], nameWanted: ["A"], named: [:])
        #expect(AskNext.nextAskKind(ctx, "A") == .owner)
        ctx.named["A"] = "Rpt"
        #expect(AskNext.nextAskKind(ctx, "A") == .regions)
        var q = ["A", "B"]
        AskNext.settle(&q, ctx, "A")
        #expect(q == ["A", "B"]) // still owes regions
        ctx.regionsAnswered.insert("A")
        AskNext.settle(&q, ctx, "A")
        #expect(q == ["B"])
    }
}
