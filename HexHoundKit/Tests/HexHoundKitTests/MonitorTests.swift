// Home monitor rules (Monitor.swift); the full matrix is in GoldenAppTests.
import Testing
@testable import HexHoundKit

@Suite("monitor")
struct MonitorTests {
    @Test func linkDownComesFirst() {
        #expect(Monitor.discoverDecision(now: 1, lastHeardAt: 0, lastFireAt: 0, paused: true, linkUp: false).state == .linkDown)
    }

    @Test func steadyLinkAnnouncesNothing() {
        // prevQuiet holds the inverse of linkUp in the steady state.
        #expect(Monitor.linkTransition(prevQuiet: false, linkUp: true) == nil)
        #expect(Monitor.linkTransition(prevQuiet: true, linkUp: false) == nil)
        #expect(Monitor.linkTransition(prevQuiet: false, linkUp: false) == .down)
        #expect(Monitor.linkTransition(prevQuiet: true, linkUp: true) == .back)
    }

    @Test func discoverRepliesAreNotOrganic() {
        #expect(!Monitor.isOrganicHeard(HeardKey(heardKey: "ab", heardKeyLen: 8, src: .discover)))
        #expect(Monitor.isOrganicHeard(HeardKey(heardKey: "ab", heardKeyLen: 2, src: .rxlog)))
        #expect(!Monitor.isOrganicHeard(nil))
    }
}
