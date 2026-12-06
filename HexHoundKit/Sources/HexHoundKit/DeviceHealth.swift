// The companion's state in plain words for Home's device card: battery, Bluetooth link,
// radio channel, firmware and capture readiness, each rated good / fair / poor. The
// numbers come from local BLE queries (CMD_GET_STATS core + radio, the link RSSI iOS
// reports, DEVICE_INFO): none of them puts anything on the air.
//
// Also the two alarms that are worth a notification while the phone is in a pocket: the
// companion battery running low, and the Bluetooth link gone for a minute.
import Foundation

public enum HealthLevel: Int, Comparable, Sendable {
    case good, fair, poor, unknown
    public static func < (a: HealthLevel, b: HealthLevel) -> Bool { a.rawValue < b.rawValue }
}

public struct BatteryReading: Equatable, Sendable {
    public let percent: Int
    public let volts: Double
    /// Above a full LiPo: on USB or a charger, so the percentage says nothing.
    public let external: Bool
    public var level: HealthLevel { external ? .good : DeviceHealth.batteryLevel(percent) }
}

public enum DeviceHealth {
    /// A single LiPo cell under light load (mV → %), the curve most MeshCore boards follow.
    /// Linear between the points.
    static let curve: [(mv: Double, pct: Double)] = [
        (4200, 100), (4100, 90), (4000, 80), (3920, 70), (3870, 60), (3820, 50),
        (3790, 40), (3770, 30), (3740, 20), (3680, 10), (3450, 5), (3000, 0),
    ]
    public static let externalAboveMv = 4250.0
    public static let batteryLowPct = 25
    public static let batteryCriticalPct = 10

    /// nil when the firmware reported no battery (0 mV) or a value no cell can have.
    public static func battery(mv: Int) -> BatteryReading? {
        guard mv >= 2500, mv <= 6000 else { return nil }
        let v = Double(mv)
        if v > externalAboveMv { return BatteryReading(percent: 100, volts: v / 1000, external: true) }
        var pct = 0.0
        if v >= curve[0].mv { pct = 100 } else if v > curve.last!.mv {
            for i in 1..<curve.count where v >= curve[i].mv {
                let hi = curve[i - 1], lo = curve[i]
                pct = lo.pct + (v - lo.mv) / (hi.mv - lo.mv) * (hi.pct - lo.pct)
                break
            }
        }
        return BatteryReading(percent: Int(pct.rounded()), volts: v / 1000, external: false)
    }

    public static func batteryLevel(_ pct: Int) -> HealthLevel {
        pct >= batteryLowPct ? .good : pct >= batteryCriticalPct ? .fair : .poor
    }

    /// Bluetooth link between phone and companion (RSSI in dBm, as iOS reports it).
    public static func bleLink(rssi: Int?) -> HealthLevel {
        guard let r = rssi, r < 0 else { return .unknown }
        return r >= -70 ? .good : r >= -85 ? .fair : .poor
    }

    /// The radio channel by its noise floor: quiet, busy or noisy. A high floor means
    /// weak signals drown, so fewer nodes are heard than are there.
    public static func channel(noiseFloor: Int?) -> HealthLevel {
        guard let n = noiseFloor, n < 0 else { return .unknown }
        return n <= -110 ? .good : n <= -100 ? .fair : .poor
    }

    /// The firmware the enabled features need: stats (battery, noise) need v8; region
    /// discovery and node names v13; the unscoped uplink ping v12.
    public static func firmwareNeeded(regionAsks: Bool, uplinkPing: Bool) -> Int {
        var need = RfStats.minFw
        if uplinkPing { need = max(need, AutoScope.unscopedMinFw) }
        if regionAsks { need = max(need, Uplink.regionDiscoveryMinFw) }
        return need
    }

    /// 2-byte (or longer) path hashes: only then can a forwarded packet be attributed
    /// (the capture rule refuses 1-byte hashes). mode = bytes − 1.
    public static func pathHashReady(_ mode: Int?) -> Bool { (mode ?? 0) >= 1 }
}

/// Notifies once when the companion battery drops below `belowPct`, and again only after
/// it has been back above `rearmPct` (charging), so a reading that wobbles around the
/// threshold does not notify every minute.
public struct BatteryAlarm: Equatable, Sendable {
    public static let belowPct = 15
    public static let rearmPct = 20
    public private(set) var armed = true
    public init() {}

    public mutating func check(_ b: BatteryReading?) -> Bool {
        guard let b, !b.external else { return false }
        if b.percent >= Self.rearmPct { armed = true; return false }
        if armed && b.percent < Self.belowPct { armed = false; return true }
        return false
    }
}

/// Notifies once per outage when the Bluetooth link has been down for `afterMs`.
public struct LinkAlarm: Equatable, Sendable {
    public static let afterMs: Millis = 60_000
    public private(set) var fired = false
    public init() {}

    public mutating func check(downAt: Millis?, now: Millis) -> Bool {
        guard let d = downAt else { fired = false; return false }
        if !fired && now - d >= Self.afterMs { fired = true; return true }
        return false
    }
}
