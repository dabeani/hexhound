// Catch-up for work that runs on timers — Swift port of src/catchup.js. With the screen
// off the Android WebView stopped running timers while Bluetooth frames and GPS fixes
// still arrived (field log 2026-11-10: eleven minutes of receptions, no upload). Every
// frame and fix asks plan() which timed jobs are overdue and runs them itself. On iOS
// timers keep running while background location keeps the app alive; this stays as the
// safety net for whenever they do not.

public enum CatchUp {
    public struct Periods: Sendable {
        public var tickMs: Millis = 1000   // monitor tick
        public var drainMs: Millis = 5000  // drain loop
        public var slackMs: Millis = 3000  // how late a timer may be before an event runs the job
        public var kickMs: Millis = 15000  // at most one forced broker reconnect per this many ms
        public init() {}
    }

    public struct Plan: Equatable, Sendable {
        public let tick: Bool
        public let drain: Bool
        public let rf: Bool
        public let reconnect: Bool
    }

    public static func plan(now: Millis, lastTickAt: Millis?, lastDrainAt: Millis?, rfDueAt: Millis?,
                            publisherDown: Bool, lastKickAt: Millis?, periods c: Periods = Periods()) -> Plan {
        func late(_ at: Millis?, _ period: Millis) -> Bool {
            guard let at else { return false }
            return now - at >= period + c.slackMs
        }
        let drain = late(lastDrainAt, c.drainMs)
        return Plan(
            tick: late(lastTickAt, c.tickMs),
            drain: drain,
            rf: rfDueAt.map { now - $0 >= c.slackMs } ?? false,
            // Only when the drain timer is late too: with timers running, the MQTT client's
            // own reconnect timer is in charge and a second attempt would get in its way.
            reconnect: drain && publisherDown && (lastKickAt.map { now - $0 >= c.kickMs } ?? true))
    }
}

public typealias CatchUpPlan = CatchUp.Plan
