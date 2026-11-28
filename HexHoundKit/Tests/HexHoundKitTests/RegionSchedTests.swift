import Testing
@testable import HexHoundKit

@Suite("RegionSched")
@MainActor
struct RegionSchedTests {
    let opts = SchedOpts(targetGapMs: RegionSchedDefaults.targetGapMs, maxAsks: RegionSchedDefaults.maxAsks, forgetMs: RegionSchedDefaults.forgetMs)

    @Test func newEncounterAfterSilenceResetsTheCount() {
        var targets: [String: TargetRec] = [:]
        var queue: [String] = []
        for i in 0..<4 {
            let t = Double(i) * 31000
            _ = RegionSched.enqueue(&queue, "A", answered: { _ in false }, targets: &targets, now: t, opts: opts, snr: -5)
            _ = RegionSched.takeNext(&queue, answered: { _ in false })
            RegionSched.markAsked(&targets, "A", t, snr: -5)
        }
        #expect(RegionSched.enqueue(&queue, "A", answered: { _ in false }, targets: &targets, now: 130000, opts: opts, snr: -5) == .capped)
        let fresh = 130000 + RegionSchedDefaults.forgetMs
        #expect(RegionSched.enqueue(&queue, "A", answered: { _ in false }, targets: &targets, now: fresh, opts: opts, snr: -5) == .queuedNow)
        #expect(targets["A"]?.attempts == 0)
    }

    @Test func holdEndsOnReplyOrTimeout() async {
        let w = ReplyWaiters()
        async let ended = w.hold("A", timeoutMs: 5000)
        await Task.yield()
        await Task.yield()
        #expect(w.release("A"))
        #expect(await ended == .reply)
        #expect(!w.release("A"))
        #expect(await w.hold("B", timeoutMs: 10) == .timeout)
        #expect(w.count == 0)
    }

    @Test func secondHoldSupersedesTheFirst() async {
        let w = ReplyWaiters()
        async let first = w.hold("A", timeoutMs: 5000)
        await Task.yield(); await Task.yield()
        async let second = w.hold("A", timeoutMs: 5000)
        await Task.yield(); await Task.yield()
        #expect(await first == .timeout)
        w.release("A")
        #expect(await second == .reply)
    }

    @Test func signalRange() {
        var r = RegionSched.newSignalRange()
        RegionSched.noteSignal(&r, snr: nil, rssi: nil)
        RegionSched.noteSignal(&r, snr: 2, rssi: -100)
        RegionSched.noteSignal(&r, snr: -1, rssi: -90)
        #expect(r.n == 3 && r.snrMin == -1 && r.snrMax == 2 && r.rssiMin == -100 && r.rssiMax == -90)
    }
}
