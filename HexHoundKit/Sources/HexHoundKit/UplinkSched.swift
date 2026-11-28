// When to send an uplink ping — Swift port of src/uplinksched.js. Every ping is a flood
// the whole region carries, so the rules exist to keep airtime down: a minimum interval
// and distance between pings, an hourly cap, and "smart skip" of hex cells pinged in the
// last N days. Pure functions of their inputs; the app owns the state.
import Foundation

public struct PingLast: Equatable, Sendable {
    public var at: Millis
    public var lat: Double
    public var lon: Double
    public init(at: Millis, lat: Double, lon: Double) { self.at = at; self.lat = lat; self.lon = lon }
}

public enum PingDecision: Equatable, Sendable {
    case send(cell: String)
    case skip(reason: String)
}

public enum UplinkSched {
    /// ~180 m cells (the coverage map's res-9 hexes), about the distance between two
    /// pings at the default 250 m.
    public static let skipCellRes = 9
    /// A position worse than this cannot place a ping in the right cell.
    public static let maxFixAccM = 100.0
    static let hourMs: Millis = 3600 * 1000

    public static func skipCell(_ fix: Fix) -> String { HexGrid.hexCellAt(lat: fix.lat, lon: fix.lon, res: skipCellRes) }

    public static func pingDecision(now: Millis, fix: Fix?, last: PingLast?, sentTimes: [Millis],
                                    recentCells: [String: Millis], cfg: Config) -> PingDecision {
        guard let fix else { return .skip(reason: "no GPS fix") }
        if fix.accM > maxFixAccM { return .skip(reason: "GPS accuracy " + JSONValue.formatNumber(HexGrid.jsRound(fix.accM)) + " m") }
        if let last {
            if now - last.at < cfg.uplinkIntervalSec * 1000 { return .skip(reason: "interval") }
            if Motion.distanceM(LatLon(lat: last.lat, lon: last.lon), LatLon(lat: fix.lat, lon: fix.lon)) < cfg.uplinkMinMoveM {
                return .skip(reason: "not moved " + JSONValue.formatNumber(cfg.uplinkMinMoveM) + " m")
            }
        }
        let lastHour = sentTimes.filter { now - $0 < hourMs }.count
        if Double(lastHour) >= cfg.uplinkMaxPerHour { return .skip(reason: "hourly cap " + JSONValue.formatNumber(cfg.uplinkMaxPerHour)) }
        let cell = skipCell(fix)
        if let seen = recentCells[cell], now - seen < cfg.uplinkSkipDays * 24 * hourMs { return .skip(reason: "cell pinged recently") }
        return .send(cell: cell)
    }

    /// Drops cells older than the skip window, so the stored map stays bounded.
    public static func pruneCells(_ recentCells: [String: Millis], now: Millis, skipDays: Double) -> [String: Millis] {
        let max = skipDays * 24 * hourMs
        return recentCells.filter { now - $0.value < max }
    }
}
