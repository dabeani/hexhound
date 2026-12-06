// "Who hears me?": the discover reply's uplink SNR and tag, the sweep bookkeeping and
// the cadence that leaves repeaters' shared discover budget for others (DiscoverBook.swift).
import Testing
@testable import HexHoundKit

@Suite("discover book")
struct DiscoverBookTests {
    /// A zero-hop DISCOVER_RESP from a repeater: header (CONTROL, direct), empty path,
    /// [0x92][snr×4][tag LE][8-byte key].
    static func reply(snrX4: Int8, tag: Bytes, key: Bytes = [0xa1, 0xb2, 0xc3, 0xd4, 0xe5, 0xf6, 0x07, 0x18]) -> Bytes {
        [UInt8(MeshPacket.payloadTypeControl << 2 | MeshPacket.routeDirect), 0x00, 0x92, UInt8(bitPattern: snrX4)] + tag + key
    }

    @Test func parsesUplinkSnrAndTag() {
        let p = MeshPacket.parse(Self.reply(snrX4: -26, tag: [0x01, 0x02, 0x03, 0x04]))!
        #expect(p.isDiscoverResp && p.discoverType == 2)
        #expect(p.discoverSnr == -6.5)
        #expect(p.discoverTag == DiscoverPlan.tag([0x01, 0x02, 0x03, 0x04]))
        #expect(p.discoverTag == 0x04030201)
        #expect(p.discoverPubkey == "a1b2c3d4e5f60718")
        // Still attributed exactly as before (the data-integrity rule did not move).
        #expect(MeshPacket.deriveHeardKey("rx", p) == HeardKey(heardKey: "a1b2c3d4e5f60718", heardKeyLen: 8, src: .discover))
    }

    @Test func onlyOurOwnSweepsGiveAnUplink() {
        var b = DiscoverBook()
        b.noteSent(tag: 7, at: 1000)
        do { let v = b.noteReply(key: "AA11", tag: 7, up: 4.5, down: -3, at: 3000); #expect(v) }
        do { let v = b.noteReply(key: "bb22", tag: 99, up: 9, down: 1, at: 3500); #expect(!v) }     // someone else's sweep
        do { let v = b.noteReply(key: "cc33", tag: 7, up: 2, down: 0, at: 1000 + 25_000); #expect(!v) } // too late
        #expect(b.nodes["aa11"]?.up == 4.5 && b.nodes["aa11"]?.down == -3)
        #expect(b.nodes["bb22"]?.up == nil && b.nodes["bb22"]?.down == 1)
        #expect(b.nodes["cc33"]?.up == nil)
        #expect(b.lastSweep?.replies == 1 && b.matched == 1 && b.foreign == 2)
    }

    @Test func aRepeatedReplyCountsOnce() {
        var b = DiscoverBook()
        b.noteSent(tag: 1, at: 0)
        b.noteReply(key: "aa", tag: 1, up: 1, down: 1, at: 100)
        b.noteReply(key: "aa", tag: 1, up: 3, down: 1, at: 200)
        #expect(b.lastSweep?.replies == 1 && b.nodes["aa"]?.answers == 1 && b.nodes["aa"]?.up == 3)
        b.noteSent(tag: 2, at: 60_000)
        b.noteReply(key: "aa", tag: 2, up: -2, down: 0, at: 61_000)
        #expect(b.nodes["aa"]?.answers == 2 && b.nodes["aa"]?.bestUp == 3 && b.nodes["aa"]?.up == -2)
        #expect(b.answeredShare == 1)
    }

    @Test func inRangeListsTwoWayFirstAndForgetsOld() {
        var b = DiscoverBook()
        b.noteSent(tag: 1, at: 0)
        b.noteReply(key: "weak", tag: 1, up: -8, down: 5, at: 1000)
        b.noteReply(key: "strong", tag: 1, up: 6, down: -10, at: 1000)
        b.noteReply(key: "oneway", tag: 42, up: 12, down: 9, at: 1000)
        #expect(b.inRange(now: 2000).map(\.key) == ["strong", "weak", "oneway"])
        #expect(b.inRange(now: 1000 + DiscoverBook.inRangeMs + 1).isEmpty)
    }

    // ~100 m north per step at 48.2° N.
    static let base = LatLon(lat: 48.2, lon: 16.37)
    static func north(_ m: Double) -> LatLon { LatLon(lat: 48.2 + m / 111_195, lon: 16.37) }
    static func input(_ fix: LatLon?, _ now: Millis, on: Bool = true, capturing: Bool = true, linkUp: Bool = true,
                      parked: Bool = false, everyM: Int = 500, gapS: Int = 60) -> DiscoverTrigger.Input {
        DiscoverTrigger.Input(on: on, capturing: capturing, linkUp: linkUp, parked: parked, fix: fix, everyM: everyM, gapS: gapS, now: now)
    }

    @Test func settingsRanges() {
        #expect(!DiscoverPlan.everyMValid(99) && DiscoverPlan.everyMValid(100) && DiscoverPlan.everyMValid(5000) && !DiscoverPlan.everyMValid(5001))
        #expect(!DiscoverPlan.gapSValid(14) && DiscoverPlan.gapSValid(15) && DiscoverPlan.gapSValid(3600) && !DiscoverPlan.gapSValid(3601))
        #expect(DiscoverPlan.defaultEveryM == 100 && DiscoverPlan.defaultGapS == 60 && DiscoverPlan.warnBelowS == 60)
    }

    @Test func oneSweepPerDistanceStep() {
        var t = DiscoverTrigger(); var b = DiscoverBook()
        #expect(t.decide(Self.input(Self.base, 1000), book: b) == .moved(0, 500))   // first fix: anchor only
        guard case .moved(let m, 500) = t.decide(Self.input(Self.north(400), 2000), book: b) else { Issue.record("not moving"); return }
        #expect((395...405).contains(m))
        #expect(t.decide(Self.input(Self.north(600), 3000), book: b) == .send)
        b.noteSent(tag: 1, at: 3000, place: Self.north(600))
        // re-anchored at the sweep's place: standing there again is no new move
        #expect(t.decide(Self.input(Self.north(600), 90_000), book: b) == .moved(0, 500))
        #expect(t.decide(Self.input(Self.north(1150), 90_000), book: b) == .send)
    }

    @Test func shortestTimeHoldsAndThenSendsOnce() {
        var t = DiscoverTrigger(); var b = DiscoverBook()
        _ = t.decide(Self.input(Self.base, 0), book: b)
        b.noteSent(tag: 1, at: 1000, place: Self.base)
        #expect(t.decide(Self.input(Self.north(700), 11_000), book: b) == .waiting(50))
        #expect(t.decide(Self.input(Self.north(700), 60_999), book: b) == .waiting(1))
        #expect(t.decide(Self.input(Self.north(700), 61_000), book: b) == .send)
        // 15 s minimum works the same way
        var t2 = DiscoverTrigger(); var b2 = DiscoverBook()
        _ = t2.decide(Self.input(Self.base, 0, gapS: 15), book: b2)
        b2.noteSent(tag: 1, at: 0, place: Self.base)
        #expect(t2.decide(Self.input(Self.north(600), 14_000, gapS: 15), book: b2) == .waiting(1))
        #expect(t2.decide(Self.input(Self.north(600), 15_000, gapS: 15), book: b2) == .send)
    }

    @Test func nothingWhileParkedNoFixOffOrNotCapturing() {
        var t = DiscoverTrigger(); let b = DiscoverBook()
        _ = t.decide(Self.input(Self.base, 0), book: b)
        #expect(t.decide(Self.input(Self.north(900), 1000, parked: true), book: b) == .parked)
        #expect(t.anchor == Self.base)   // kept while parked
        #expect(t.decide(Self.input(Self.north(900), 1000, linkUp: false), book: b) == .linkDown)
        #expect(t.anchor == Self.base)   // kept while the link is down
        #expect(t.decide(Self.input(nil, 1000), book: b) == .noFix)
        #expect(t.anchor == nil)          // forgotten: a move without a fix sends nothing
        #expect(t.decide(Self.input(Self.base, 1000, on: false), book: b) == .off)
        #expect(t.decide(Self.input(Self.base, 1000, capturing: false), book: b) == .notCapturing)
        // after any of them the first fix only sets the anchor again
        #expect(t.decide(Self.input(Self.north(2000), 2000), book: b) == .moved(0, 500))
    }

    @Test func aTappedSweepCountsForTheMove() {
        // "Ask now" and the automatic sweep share one clock: one move, one request.
        var t = DiscoverTrigger(); var b = DiscoverBook()
        _ = t.decide(Self.input(Self.base, 0), book: b)
        b.noteSent(tag: 5, at: 5000, manual: true, place: Self.north(600))
        #expect(t.decide(Self.input(Self.north(600), 5100), book: b) == .moved(0, 500))
        #expect(t.decide(Self.input(Self.north(1200), 30_000), book: b) == .waiting(35))
        #expect(DiscoverPlan.waitS(now: 30_000, lastSentAt: 5000, gapS: 60) == 35)
        #expect(DiscoverPlan.waitS(now: 65_000, lastSentAt: 5000, gapS: 60) == 0)
        #expect(DiscoverPlan.waitS(now: 5, lastSentAt: nil, gapS: 60) == 0)
    }

    @Test func answersThatBecameRecords() {
        var b = DiscoverBook()
        b.noteSent(tag: 7, at: 1000)
        do { let v = b.noteRecorded(tag: 7, at: 3000); #expect(v) }
        do { let v = b.noteRecorded(tag: 99, at: 3000); #expect(!v) }          // someone else's sweep
        do { let v = b.noteRecorded(tag: 7, at: 1000 + 25_000); #expect(!v) }  // outside the reply window
        do { let v = b.noteRecorded(tag: nil, at: 3000); #expect(!v) }
        #expect(b.lastSweep?.recorded == 1)
        b.noteSent(tag: 8, at: 60_000)
        #expect(b.lastSweep?.recorded == 0)
    }
}
