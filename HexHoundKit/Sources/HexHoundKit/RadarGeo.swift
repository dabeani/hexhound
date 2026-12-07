// The real radar: where a heard node is, seen from the phone. Bearing and distance come
// from the phone's GPS fix and the node's own position (its advert, or CoreScope's node
// record). The scale is logarithmic so a repeater 300 m away and one 20 km away both fit;
// the range snaps to a round number that holds every placed node.
import Foundation

public enum RadarGeo {
    /// Initial great-circle bearing from a to b, degrees clockwise from true north, 0..<360.
    public static func bearing(_ a: LatLon, _ b: LatLon) -> Double {
        let f1 = a.lat * .pi / 180, f2 = b.lat * .pi / 180, dl = (b.lon - a.lon) * .pi / 180
        let y = sin(dl) * cos(f2), x = cos(f1) * sin(f2) - sin(f1) * cos(f2) * cos(dl)
        let d = atan2(y, x) * 180 / .pi
        return d < 0 ? d + 360 : d
    }

    public static func distanceM(_ a: LatLon, _ b: LatLon) -> Double { Motion.distanceM(a, b) }

    /// Round ranges the radar snaps to.
    public static let ranges: [Double] = [500, 1_000, 2_000, 5_000, 10_000, 20_000, 50_000, 100_000]

    /// The smallest round range that holds `farthestM`; 2 km when nothing is placed.
    public static func range(farthestM: Double?) -> Double {
        guard let d = farthestM, d > 0 else { return 2_000 }
        return ranges.first { $0 >= d } ?? ranges.last!
    }

    /// Distance → 0…1 of the radius, logarithmic: log10(1 + 9·d/R). Beyond the range → 1.
    public static func radius(distanceM d: Double, rangeM r: Double) -> Double {
        log10(1 + 9 * min(max(d, 0), r) / r)
    }

    /// The inverse: which distance a ring at fraction `f` of the radius stands for.
    public static func distance(atFraction f: Double, rangeM r: Double) -> Double {
        (pow(10, f) - 1) / 9 * r
    }

    /// Angle on screen as a fraction of a turn clockwise from the top: north-up when
    /// `heading` is nil, otherwise the direction of travel points up.
    public static func screenAngle(bearing: Double, heading: Double?) -> Double {
        let a = (bearing - (heading ?? 0)).truncatingRemainder(dividingBy: 360)
        return (a < 0 ? a + 360 : a) / 360
    }

    /// N, NE, E … for a bearing.
    public static func compass(_ deg: Double) -> String {
        let pts = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let d = deg.truncatingRemainder(dividingBy: 360)
        return pts[Int(((d < 0 ? d + 360 : d) + 22.5) / 45) % 8]
    }

    /// "850 m", "2.4 km", "12 km".
    public static func formatDistance(_ m: Double) -> String {
        if m < 1_000 { return String(Int((m / 10).rounded() * 10)) + " m" }
        if m < 10_000 { return String(format: "%.1f km", m / 1_000) }
        return String(Int((m / 1_000).rounded())) + " km"
    }

    /// A usable node position: on Earth and not the 0,0 a node without GPS reports.
    public static func valid(_ p: LatLon) -> Bool {
        p.lat.isFinite && p.lon.isFinite && abs(p.lat) <= 90 && abs(p.lon) <= 180 && !(abs(p.lat) < 1e-4 && abs(p.lon) < 1e-4)
    }

    /// The position an advert's app data carries (flags 0x10: lat, lon as int32 LE ×1e6).
    /// Screen-only: it is never uploaded, so the MQTT payload stays as it is.
    public static func advertLocation(_ pkt: ParsedPacket?) -> LatLon? {
        guard let m = pkt?.advertSig?.message, m.count >= 36 + 9 else { return nil }
        let a = Array(m[36...])
        guard a[0] & 0x10 != 0 else { return nil }
        func i32(_ o: Int) -> Int32 { Int32(bitPattern: UInt32(a[o]) | UInt32(a[o + 1]) << 8 | UInt32(a[o + 2]) << 16 | UInt32(a[o + 3]) << 24) }
        let p = LatLon(lat: Double(i32(1)) / 1e6, lon: Double(i32(5)) / 1e6)
        return valid(p) ? p : nil
    }
}

/// Which way the phone is going. At speed, the GPS course (CoreLocation's own direction of
/// travel, smoothed by the chip) is used as it comes. Otherwise the bearing between fixes,
/// but only over a stretch longer than the fixes' uncertainty: a phone standing still
/// wanders 10–30 m in GPS noise, and a bearing taken across that noise points anywhere,
/// which spun the map and the radar while parked. When standing still the last heading is
/// kept. Nil until the phone has really moved.
public struct HeadingTracker: Sendable {
    public static let minMoveM = 15.0
    /// From this speed on (≈ 9 km/h) the GPS course is trusted.
    public static let courseSpeedMps = 2.5
    /// Below this speed (≈ 2 km/h) nothing changes the heading: that is GPS noise.
    public static let standMps = 0.5
    public static let maxCourseAccDeg = 45.0
    private var anchor: LatLon?
    private var anchorAcc = 0.0
    public private(set) var heading: Double?

    public init() {}

    /// A fix. `course` and `speedMps` are CoreLocation's (negative or nil = unknown),
    /// `courseAccDeg` its course accuracy (negative or nil = unknown), `accM` the
    /// horizontal accuracy.
    public mutating func feed(_ p: LatLon, accM: Double = 0, speedMps: Double? = nil,
                              course: Double? = nil, courseAccDeg: Double? = nil) {
        let speed = speedMps.flatMap { $0 >= 0 ? $0 : nil }
        if let v = speed, v >= Self.courseSpeedMps, let c = course, c >= 0, c < 360,
           (courseAccDeg ?? -1) < 0 || courseAccDeg! <= Self.maxCourseAccDeg {
            heading = c
            anchor = p; anchorAcc = accM
            return
        }
        if let v = speed, v < Self.standMps { return }
        guard let a = anchor else { anchor = p; anchorAcc = accM; return }
        let need = max(Self.minMoveM, 2 * max(accM, anchorAcc))
        guard RadarGeo.distanceM(a, p) >= need else { return }
        heading = RadarGeo.bearing(a, p)
        anchor = p; anchorAcc = accM
    }

    public mutating func reset() { self = HeadingTracker() }
}

/// Node positions from CoreScope (GET {corescope}/api/nodes/{pubkey} → node.lat/lon),
/// once per node per run. A node without a position is remembered as such; a network
/// error is not, so a later call asks again.
@MainActor
public final class NodeLocator {
    private var cache: [String: LatLon?] = [:]
    private var inFlight: [String: Task<LatLon?, Never>] = [:]
    private let http: HTTPClient
    private let base: @MainActor () -> String

    /// `base` is the CoreScope origin, or "" while node lookups are off.
    public init(http: HTTPClient, base: @escaping @MainActor () -> String) {
        self.http = http
        self.base = base
    }

    public func cached(_ pubkey: String) -> LatLon?? { cache[pubkey.lowercased()] }

    public func locate(_ pubkey: String) async -> LatLon? {
        let pk = pubkey.lowercased()
        guard pk.count == 64, pk.allSatisfy(\.isHexDigit) else { return nil }
        if let c = cache[pk] { return c }
        if let t = inFlight[pk] { return await t.value }
        let b = base()
        guard !b.isEmpty else { return nil }
        let http = self.http
        let t = Task<LatLon?, Never> { @MainActor in
            defer { self.inFlight[pk] = nil }
            guard let r = try? await http.get(b + "/api/nodes/" + pk, timeout: 10) else { return nil }
            var p: LatLon?
            if r.status == 200, let n = r.json?["node"], let lat = n["lat"]?.double, let lon = n["lon"]?.double {
                let q = LatLon(lat: lat, lon: lon)
                if RadarGeo.valid(q) { p = q }
            }
            if (200..<300).contains(r.status) || r.status == 404 { self.cache[pk] = .some(p) }
            return p
        }
        inFlight[pk] = t
        return await t.value
    }
}
