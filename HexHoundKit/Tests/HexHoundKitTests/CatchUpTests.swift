// Timer catch-up (CatchUp.swift); the full matrix is in GoldenAppTests.
import Testing
@testable import HexHoundKit

@Suite("catchup")
struct CatchUpTests {
    @Test func nothingBeforeAnythingRan() {
        let p = CatchUp.plan(now: 1e6, lastTickAt: nil, lastDrainAt: nil, rfDueAt: nil, publisherDown: true, lastKickAt: nil)
        #expect(p == CatchUpPlan(tick: false, drain: false, rf: false, reconnect: false))
    }

    @Test func reconnectOnlyWhenDrainIsLateToo() {
        let p = CatchUp.plan(now: 10000, lastTickAt: 0, lastDrainAt: 9000, rfDueAt: nil, publisherDown: true, lastKickAt: nil)
        #expect(p.tick && !p.drain && !p.reconnect)
    }
}
