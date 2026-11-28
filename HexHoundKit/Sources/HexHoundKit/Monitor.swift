// Pure monitoring/state helpers for the Home monitor + auto-discover — Swift port of
// src/monitor.js. No UI, no timers, no network: the caller passes `now` (ms epoch).

public enum Monitor {
    // --- Auto-discover scheduling ---
    // Discover runs automatically while connected, backs off while organic traffic
    // arrives (we already see those packets), and only sweeps after a quiet gap.
    public static let discoverIntervalMs: Millis = 30000
    public static let discoverBackoffMs: Millis = 15000

    public enum DiscoverState: String, Sendable { case linkDown = "link-down", paused, backoff, active }

    public struct DiscoverDecision: Equatable, Sendable {
        public let fire: Bool
        public let state: DiscoverState
        public let secs: Int
    }

    /// link-down comes FIRST: a sweep over a dead link is a write that throws (field log
    /// 2026-09-13: 2.5 minutes of "discover send failed" every 30 s). lastFireAt is not
    /// advanced while down, so the first tick after the link returns sweeps at once.
    public static func discoverDecision(now: Millis, lastHeardAt: Millis?, lastFireAt: Millis, paused: Bool,
                                        linkUp: Bool = true, intervalMs: Millis = discoverIntervalMs,
                                        backoffMs: Millis = discoverBackoffMs) -> DiscoverDecision {
        if !linkUp { return DiscoverDecision(fire: false, state: .linkDown, secs: 0) }
        if paused { return DiscoverDecision(fire: false, state: .paused, secs: 0) }
        if let h = lastHeardAt, now - h < backoffMs {
            return DiscoverDecision(fire: false, state: .backoff, secs: Int(((backoffMs - (now - h)) / 1000).rounded(.up)))
        }
        let dueIn = intervalMs - (now - lastFireAt)
        if lastFireAt == 0 || dueIn <= 0 { return DiscoverDecision(fire: true, state: .active, secs: 0) }
        return DiscoverDecision(fire: false, state: .active, secs: Int((dueIn / 1000).rounded(.up)))
    }

    /// Anything attributed that is NOT a reply to our own discover poll counts as organic.
    public static func isOrganicHeard(_ hk: HeardKey?) -> Bool {
        guard let hk else { return false }
        return hk.src != .discover
    }

    // --- SNR volume meter ---
    public static let snrMinDb = -20.0
    public static let snrMaxDb = 10.0
    public static let peakDecayPctPerS = 25.0

    public static func snrToPct(_ snr: Double?) -> Double {
        guard let snr else { return 0 }
        let f = (snr - snrMinDb) / (snrMaxDb - snrMinDb)
        return Swift.max(0, Swift.min(1, f)) * 100
    }

    /// Moves the peak marker toward target, never below it.
    public static func decayPeak(_ peakPct: Double, _ targetPct: Double, dtMs: Millis, ratePctPerS: Double = peakDecayPctPerS) -> Double {
        Swift.max(targetPct, peakPct - ratePctPerS * (dtMs / 1000))
    }

    // --- Capture rate (rolling window) ---
    public static func pruneTimestamps(_ times: [Millis], now: Millis, windowMs: Millis = 60000) -> [Millis] {
        let cutoff = now - windowMs
        return times.filter { $0 >= cutoff }
    }

    // --- Companion link edges ---
    public enum LinkEdge: String, Sendable { case down, back }

    /// `prevQuiet` holds the INVERSE of the link being up, so the steady state is
    /// `prevQuiet != linkUp` and an edge is `prevQuiet == linkUp`. Getting this the wrong
    /// way round announced "link back" every second for three minutes (2026-09-14).
    public static func linkTransition(prevQuiet: Bool, linkUp: Bool) -> LinkEdge? {
        if prevQuiet != linkUp { return nil }
        return linkUp ? .back : .down
    }

    /// The red banner text while the companion link is down, "" when it is up (a 2026-11-24
    /// drive lost the companion for 10 and 4+ minutes with nothing on screen saying so).
    public static func linkDownWarning(downAt: Millis?, now: Millis) -> String {
        guard let downAt else { return "" }
        let t = Swift.max(0, jsRound((now - downAt) / 1000))
        let dur = t < 60 ? String(t) + " s" : String(t / 60) + " min"
        return "⚠️ Companion link down for " + dur + ". Nothing is being received. Restart the companion if it does not come back."
    }

    /// Math.round: halves round toward +∞.
    static func jsRound(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
}
