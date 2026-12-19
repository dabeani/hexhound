import Testing
@testable import HexHoundKit

@Suite("Which nodes a tap can mean")
struct NodePickTests {
    @Test func oneClearNodeIsTakenAlone() {
        #expect(NodePick.near([("a", 3), ("b", 18)], reach: 22, margin: 10) == ["a"])
    }
    @Test func nodesOnOneSpotAreAllOffered() {
        #expect(NodePick.near([("far", 21), ("b", 6), ("a", 5), ("c", 5.5)], reach: 22, margin: 10) == ["a", "c", "b"])
    }
    @Test func theNearestComesFirstWhateverTheDrawingOrder() {
        #expect(NodePick.near([("b", 20), ("a", 2)], reach: 22, margin: 10).first == "a")
    }
    @Test func nothingInReachAndNoDoubles() {
        #expect(NodePick.near([("a", 30)], reach: 22, margin: 10).isEmpty)
        #expect(NodePick.near([("a", 4), ("a", 1)], reach: 22, margin: 10) == ["a"])
    }
}
