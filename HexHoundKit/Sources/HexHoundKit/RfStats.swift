// Companion radio statistics (CMD_GET_STATS = 56 / RESP_CODE_STATS = 24, v8+) — Swift
// port of src/rfstats.js. Layouts: meshcore-firmware/docs/stats_binary_frames.md, all
// little-endian. These are LOCAL BLE queries: reading them puts nothing on the air.

public struct RfCore: Equatable, Sendable {
    public let batteryMv: UInt16, uptimeSecs: UInt32, errors: UInt16, queueLen: UInt8
}
public struct RfRadio: Equatable, Sendable {
    public let noiseFloor: Int16, lastRssi: Int8, lastSnr: Double, txAirSecs: UInt32, rxAirSecs: UInt32
}
public struct RfPackets: Equatable, Sendable {
    public let recv, sent, floodTx, directTx, floodRx, directRx: UInt32
    /// Exists ONLY in the 30-byte frame. Absent must stay absent — reporting 0 would
    /// look like a clean channel on firmware that cannot count.
    public let recvErrors: UInt32?
}

public enum RfStat: Equatable, Sendable {
    case core(RfCore)
    case radio(RfRadio)
    case packets(RfPackets)

    public var subType: UInt8 {
        switch self {
        case .core: return RfStats.statsCore
        case .radio: return RfStats.statsRadio
        case .packets: return RfStats.statsPackets
        }
    }
}

public struct RfLast: Equatable, Sendable {
    public var at: Millis
    public var lat: Double
    public var lon: Double
    public init(at: Millis, lat: Double, lon: Double) { self.at = at; self.lat = lat; self.lon = lon }
}

public enum RfStats {
    public static let cmdGetStats: UInt8 = 56
    /// CMD_GET_STATS exists from companion firmware v8.
    public static let minFw = 8
    public static let respCodeStats: UInt8 = 24
    public static let statsCore: UInt8 = 0
    public static let statsRadio: UInt8 = 1
    public static let statsPackets: UInt8 = 2

    // Cadence. A stationary RF sample is NOT redundant (the noise floor at one spot
    // changes over the day), so the sampler slows down instead of stopping. While moving
    // a sample is due every rfStepM of travel or every movingMs: at 90 km/h a 15 s cadence
    // left 375 m gaps, more than one CoreScope hex at zoom 13 (~340 m).
    public static let movingMs: Millis = 15000
    public static let parkedMs: Millis = 300000
    public static let rfStepM: Double = 100
    public static let rfCheckMs: Millis = 2000

    public static func buildStatsRequest(_ subType: UInt8) -> Bytes { [cmdGetStats, subType] }

    /// Decodes one RESP_CODE_STATS frame, nil when not a stats response or too short.
    public static func parseStats(_ b: Bytes) -> RfStat? {
        guard b.count >= 2, b[0] == respCodeStats else { return nil }
        switch b[1] {
        case statsCore:
            guard b.count >= 11 else { return nil }
            return .core(RfCore(batteryMv: b.u16LE(2), uptimeSecs: b.u32LE(4), errors: b.u16LE(8), queueLen: b[10]))
        case statsRadio:
            guard b.count >= 14 else { return nil }
            return .radio(RfRadio(noiseFloor: b.i16LE(2), lastRssi: b.i8(4), lastSnr: Double(b.i8(5)) / 4.0,
                                  txAirSecs: b.u32LE(6), rxAirSecs: b.u32LE(10)))
        case statsPackets:
            guard b.count >= 26 else { return nil }
            return .packets(RfPackets(recv: b.u32LE(2), sent: b.u32LE(6), floodTx: b.u32LE(10), directTx: b.u32LE(14),
                                      floodRx: b.u32LE(18), directRx: b.u32LE(22), recvErrors: b.count >= 30 ? b.u32LE(26) : nil))
        default:
            return nil
        }
    }

    /// Flattens the three responses plus the GPS fix into one queued record, keys in the
    /// JS order. Whole-sample-or-nothing: a partial tick would skew the delta chain.
    public static func mergeSample(core: RfCore?, radio: RfRadio?, packets: RfPackets?, fix: Fix?, atISO: String, stationary: Bool) -> JSONObject? {
        guard let core, let radio, let packets, let fix else { return nil }
        var s = JSONObject([
            ("kind", "rf"),
            ("at", .string(atISO)),
            ("lat", .number(fix.lat)),
            ("lon", .number(fix.lon)),
            ("acc_m", .number(fix.accM)),
            ("stationary", .bool(stationary)),
            ("uptime_secs", .num(core.uptimeSecs)),
            ("battery_mv", .num(Int(core.batteryMv))),
            ("errors", .num(Int(core.errors))),
            ("queue_len", .num(Int(core.queueLen))),
            ("noise_floor", .num(Int(radio.noiseFloor))),
            ("last_rssi", .num(Int(radio.lastRssi))),
            ("last_snr", .number(radio.lastSnr)),
            ("tx_air_secs", .num(radio.txAirSecs)),
            ("rx_air_secs", .num(radio.rxAirSecs)),
            ("recv", .num(packets.recv)),
            ("sent", .num(packets.sent)),
            ("flood_tx", .num(packets.floodTx)),
            ("direct_tx", .num(packets.directTx)),
            ("flood_rx", .num(packets.floodRx)),
            ("direct_rx", .num(packets.directRx)),
        ])
        if let e = packets.recvErrors { s["recv_errors"] = .num(e) }
        return s
    }

    public static func nextSampleDelay(paused: Bool) -> Millis { paused ? parkedMs : rfCheckMs }

    /// A parked sample runs on the parkedMs timer and is always due.
    public static func rfSampleDue(now: Millis, last: RfLast?, fix: Fix?, paused: Bool) -> Bool {
        guard !paused, let last else { return true }
        if now - last.at >= movingMs { return true }
        guard let fix else { return false }
        return Motion.distanceM(LatLon(lat: last.lat, lon: last.lon), LatLon(lat: fix.lat, lon: fix.lon)) >= rfStepM
    }

    /// On moving again, a sample still armed on the parked cadence would leave the first
    /// minutes of the drive unsampled (seen: 4 min 19 s). Returns the delay to re-arm
    /// with, or nil when the armed sample is due sooner anyway or none is armed.
    public static func resumeDelay(dueAt: Millis?, now: Millis) -> Millis? {
        guard let dueAt, dueAt - now > rfCheckMs else { return nil }
        return rfCheckMs
    }
}
