// What a backgrounded app may still record, and what it tells the user afterwards —
// Swift port of src/background.js.
//
// Without a guard, packets heard while GPS updates are stopped would be stamped with the
// last position from before, which can be far behind: wrong data in CoreScope. So while
// in the background only a fresh fix is used. In the iOS app background location keeps
// GPS running, so this rarely applies; it guards the case where iOS paused it anyway.

public enum Background {
    public static let fixStaleMs: Millis = 30000
    public static let bgNoticeMinMs: Millis = 60000 // a short glance at another app is not worth a note

    /// The fix when it may stamp a reception now, else nil. A fix without `at` counts as fresh.
    public static func usableFix(_ fix: Fix?, now: Millis, hidden: Bool) -> Fix? {
        guard let fix else { return nil }
        if !hidden { return fix }
        guard let at = fix.at else { return fix }
        return now - at <= fixStaleMs ? fix : nil
    }

    public struct Spell: Equatable, Sendable {
        public var since: Millis
        public var saved: Int
        public var skipped: Int
        public init(since: Millis, saved: Int = 0, skipped: Int = 0) { self.since = since; self.saved = saved; self.skipped = skipped }
    }

    public struct SpellReport: Equatable, Sendable {
        public let ms: Millis
        public let saved: Int
        public let skipped: Int
        public init(ms: Millis, saved: Int, skipped: Int) { self.ms = ms; self.saved = saved; self.skipped = skipped }
    }

    public static func startSpell(_ now: Millis) -> Spell { Spell(since: now) }

    /// The spell to report, or nil when it was too short to matter.
    public static func endSpell(_ spell: Spell?, now: Millis) -> SpellReport? {
        guard let s = spell, now - s.since >= bgNoticeMinMs else { return nil }
        return SpellReport(ms: now - s.since, saved: s.saved, skipped: s.skipped)
    }

    static func minutes(_ ms: Millis) -> String {
        let m = Monitor.jsRound(ms / 60000)
        return m < 1 ? "under a minute" : String(m) + " min"
    }

    /// DELIBERATE wording difference from the JS: the web app blames "the browser" and
    /// asks to keep the page on screen; in the iOS app it is iOS that pauses GPS, and the
    /// fix is location access, not keeping the screen on.
    public static func spellText(_ s: SpellReport) -> String {
        func rx(_ n: Int) -> String { String(n) + (n == 1 ? " reception" : " receptions") }
        var t = "The app was in the background for " + minutes(s.ms) + ": " + rx(s.saved) + " saved"
        if s.skipped > 0 { t += ", " + rx(s.skipped) + " not saved because iOS paused GPS" }
        return t + ". Allow location access while using the app so capture can continue in the background. Tap to dismiss."
    }
}
