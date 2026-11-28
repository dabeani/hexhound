// Region-discovery scheduling — Swift port of src/regionsched.js: which repeater to ask,
// when, and when to stop. The rule is that a repeater is asked while we are hearing it,
// and not otherwise; everything here bounds that. Three earlier limits each cost answers
// in the field (a shared 1-per-60s budget, a per-session 5/15/30-min backoff, a single
// in-flight slot), so replies are matched on the 4-byte tag the companion echoes back
// and several requests may be outstanding at once.
//
// Limits (all in config.json, defaults in RegionSchedDefaults): askGapMs between ANY two
// asks; targetGapMs between two asks to the SAME repeater (30 s, shorter than the
// firmware limiter's 45 s because at road speed a node is often gone before that);
// maxAsks unanswered asks per ENCOUNTER (what keeps us inside the repeater's 4-per-180s
// anon limiter); forgetMs of silence starts a new encounter.
//
// NOT here: a client-side copy of the repeater's limiter. RateLimiter.h is a FIXED
// window anchored to the repeater's clock, which a client cannot observe; a copy would
// refuse asks the repeater would answer. A denied request costs nothing anyway.
//
// Bonus: a reception at least bonusSnrDb better than the best one an ask of this
// encounter went out on buys exactly ONE more ask (2026-09-12: a repeater spent its asks
// at -115 dBm, then was heard 46 dB stronger with nothing left to spend). A signal floor
// was rejected: two of three answers that drive came from asks at -5.25 and -1.75 dB.

public struct TargetRec: Equatable, Sendable {
    public var attempts: Int
    public var lastAskedAt: Millis?
    public var lastHeardAt: Millis
    public var bestAskSnr: Double?
    public var bonusUsed: Bool
    public init(attempts: Int = 0, lastAskedAt: Millis? = nil, lastHeardAt: Millis, bestAskSnr: Double? = nil, bonusUsed: Bool = false) {
        self.attempts = attempts; self.lastAskedAt = lastAskedAt; self.lastHeardAt = lastHeardAt
        self.bestAskSnr = bestAskSnr; self.bonusUsed = bonusUsed
    }
}

public struct SchedOpts: Equatable, Sendable {
    public var targetGapMs: Double
    public var maxAsks: Double
    public var forgetMs: Double
    public var bonusSnrDb: Double?
    public init(targetGapMs: Double, maxAsks: Double, forgetMs: Double, bonusSnrDb: Double? = nil) {
        self.targetGapMs = targetGapMs; self.maxAsks = maxAsks; self.forgetMs = forgetMs; self.bonusSnrDb = bonusSnrDb
    }
}

/// Why enqueue spoke, so the log can say which rule it was.
public enum EnqueueVerdict: String, Sendable {
    case answered, queued, capped
    case tooSoon = "too-soon"
    case bonus
    case queuedNow = "queued-now"
}

public struct Outstanding: Equatable, Sendable {
    public let target: String
    public let sentAt: Millis
    public let snr: Double?
    public let rssi: Int?
    public init(target: String, sentAt: Millis, snr: Double?, rssi: Int?) {
        self.target = target; self.sentAt = sentAt; self.snr = snr; self.rssi = rssi
    }
}

public struct SignalRange: Equatable, Sendable {
    public var n = 0
    public var rssiMin: Int?
    public var rssiMax: Int?
    public var snrMin: Double?
    public var snrMax: Double?
    public init() {}
}

public struct RegionsMatch: Equatable, Sendable {
    public let target: String
    public let regions: [String]
    public let truncated: Bool
    public let repeaterClock: UInt32
    public let snr: Double?
    public let rssi: Int?
}

public enum HoldEnd: String, Sendable { case reply, timeout }

public enum RegionSched {
    public static let outstandingTtlMs: Millis = 120000 // how long an unanswered tag stays matchable

    /// A gap of forgetMs since the last reception starts a NEW encounter: attempts and the
    /// per-target clock are cleared.
    @discardableResult
    public static func noteHeard(_ targets: inout [String: TargetRec], _ target: String, _ now: Millis, forgetMs: Millis) -> TargetRec {
        guard var rec = targets[target] else {
            let fresh = TargetRec(lastHeardAt: now)
            targets[target] = fresh
            return fresh
        }
        if now - rec.lastHeardAt >= forgetMs {
            rec.attempts = 0
            rec.lastAskedAt = nil
            rec.bestAskSnr = nil
            rec.bonusUsed = false
        }
        rec.lastHeardAt = now
        targets[target] = rec
        return rec
    }

    /// Records that this repeater was heard again; the only thing that ever creates an ask.
    public static func enqueue(_ queue: inout [String], _ target: String, answered: (String) -> Bool,
                               targets: inout [String: TargetRec], now: Millis, opts: SchedOpts, snr: Double?) -> EnqueueVerdict {
        var rec = noteHeard(&targets, target, now, forgetMs: opts.forgetMs)
        if answered(target) { return .answered }
        if queue.contains(target) { return .queued }
        var bonus = false
        if Double(rec.attempts) >= opts.maxAsks {
            let gain = opts.bonusSnrDb ?? RegionSchedDefaults.bonusSnrDb
            let better = snr != nil && rec.bestAskSnr != nil && snr! - rec.bestAskSnr! >= gain
            if rec.bonusUsed || !better { return .capped }
            bonus = true
        }
        if let last = rec.lastAskedAt, now - last < opts.targetGapMs { return .tooSoon }
        // Spent on queueing, not sending: a bonus that never leaves the queue because the
        // repeater answered meanwhile has cost nothing.
        if bonus { rec.bonusUsed = true; targets[target] = rec }
        queue.append(target)
        return bonus ? .bonus : .queuedNow
    }

    /// Counts the attempt when an ask is actually transmitted (never when merely queued).
    public static func markAsked(_ targets: inout [String: TargetRec], _ target: String, _ now: Millis, snr: Double? = nil) {
        var rec = targets[target] ?? TargetRec(lastHeardAt: now)
        rec.attempts += 1
        rec.lastAskedAt = now
        if let s = snr, rec.bestAskSnr == nil || s > rec.bestAskSnr! { rec.bestAskSnr = s }
        targets[target] = rec
    }

    /// One round at a time (busy covers the contact-path hold), at most one ask per askGapMs.
    public static func dueToSend(_ queue: [String], now: Millis, lastSentAt: Millis?, busy: Bool, askGapMs: Millis) -> Bool {
        if busy || queue.isEmpty { return false }
        guard let last = lastSentAt else { return true }
        return now - last >= askGapMs
    }

    /// Pops the next target that has not answered in the meantime.
    public static func takeNext(_ queue: inout [String], answered: (String) -> Bool) -> String? {
        while !queue.isEmpty {
            let t = queue.removeFirst()
            if !answered(t) { return t }
        }
        return nil
    }

    /// Files the signal of the triggering reception with the ask, which turns the
    /// answered/silent split into a measurement.
    public static func registerOutstanding(_ o: inout [UInt32: Outstanding], tag: UInt32, target: String, now: Millis, snr: Double?, rssi: Int?) {
        o[tag] = Outstanding(target: target, sentAt: now, snr: snr, rssi: rssi)
    }

    public static func newSignalRange() -> SignalRange { SignalRange() }

    /// Null-safe on both fields: snr and rssi can each be missing on a frame.
    public static func noteSignal(_ r: inout SignalRange, snr: Double?, rssi: Int?) {
        r.n += 1
        if let rssi {
            r.rssiMin = r.rssiMin.map { Swift.min($0, rssi) } ?? rssi
            r.rssiMax = r.rssiMax.map { Swift.max($0, rssi) } ?? rssi
        }
        if let snr {
            r.snrMin = r.snrMin.map { Swift.min($0, snr) } ?? snr
            r.snrMax = r.snrMax.map { Swift.max($0, snr) } ?? snr
        }
    }

    /// Attributes a reply ONLY by the tag it echoes; an unmatched reply is dropped
    /// rather than filed under a guessed repeater.
    public static func matchOutstanding(_ o: inout [UInt32: Outstanding], _ parsed: RegionsReply?) -> RegionsMatch? {
        guard let p = parsed, let hit = o[p.tag] else { return nil }
        o[p.tag] = nil
        return RegionsMatch(target: hit.target, regions: p.regions, truncated: p.truncated, repeaterClock: p.repeaterClock, snr: hit.snr, rssi: hit.rssi)
    }

    /// Drops tags too old to be answered and returns them (the silent half of the signal
    /// measurement). Returned oldest-sent first, so callers see a stable order.
    public static func pruneOutstanding(_ o: inout [UInt32: Outstanding], now: Millis, ttlMs: Millis = outstandingTtlMs) -> [Outstanding] {
        let dropped = o.filter { now - $0.value.sentAt >= ttlMs }.sorted { ($0.value.sentAt, $0.key) < ($1.value.sentAt, $1.key) }
        for (k, _) in dropped { o[k] = nil }
        return dropped.map { $0.value }
    }

    public static func markAnswered(_ answered: inout Set<String>, _ queue: inout [String], _ target: String) {
        answered.insert(target)
        if let i = queue.firstIndex(of: target) { queue.remove(at: i) }
    }
}

/// holdUntilReply / releaseHold: a round that overrode a saved contact's path waits for
/// that repeater's reply, or the timeout. Every answer in the field logs came 1–2 s after
/// its ask, while a flat 20 s hold blocked the queue for the rest (2026-09-14 log).
@MainActor
public final class ReplyWaiters {
    private var waiters: [String: (id: UInt64, end: (HoldEnd) -> Void)] = [:]
    private var seq: UInt64 = 0

    public init() {}

    public func hold(_ target: String, timeoutMs: Double) async -> HoldEnd {
        seq += 1
        let id = seq
        return await withCheckedContinuation { (cont: CheckedContinuation<HoldEnd, Never>) in
            // A second hold for the same target supersedes the first, which ends as a timeout.
            if let old = waiters.removeValue(forKey: target) { old.end(.timeout) }
            let timer = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Swift.max(0, timeoutMs) * 1_000_000))
                if Task.isCancelled { return }
                self?.fire(target, .timeout, id: id)
            }
            waiters[target] = (id, { end in
                timer.cancel()
                cont.resume(returning: end)
            })
        }
    }

    private func fire(_ target: String, _ end: HoldEnd, id: UInt64? = nil) {
        guard let w = waiters[target], id == nil || w.id == id else { return }
        waiters[target] = nil
        w.end(end)
    }

    /// Ends the hold for `target` if one is waiting; false (a no-op) otherwise.
    @discardableResult
    public func release(_ target: String) -> Bool {
        guard waiters[target] != nil else { return false }
        fire(target, .reply)
        return true
    }

    public var count: Int { waiters.count }
}

import Foundation
