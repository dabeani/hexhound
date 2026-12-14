// The Apple Watch app: what the iPhone tells it, what it may ask the iPhone to do, and
// when the watch taps the wrist. The iPhone does all the work (companion, GPS, uploads);
// the watch shows it and is a remote. Everything here is plain data, so both sides and
// the tests share one definition. Nothing secret goes to the watch: no keys, no broker.
import Foundation

/// A place on the map (degrees). Goes only over the phone–watch link.
public struct WatchPoint: Codable, Equatable, Sendable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
    public init(_ p: LatLon) { lat = p.lat; lon = p.lon }
}

/// One node on the watch's radar and in its list.
public struct WatchBlip: Codable, Equatable, Sendable, Identifiable {
    public var id: String          // the Recent key (short node id)
    public var name: String        // label as the phone shows it
    public var snr: Double?
    public var count: Int
    /// Heard in the last few seconds: drawn with a ring.
    public var fresh: Bool
    /// Fraction of the radar radius (0…1) and the compass bearing from the phone in
    /// degrees; nil = position unknown (drawn on the outer band). The watch turns the
    /// bearing itself (north up or direction of travel up, its own setting).
    public var radius: Double?
    public var bearing: Double?
    public var distanceM: Double?
    public var secondsAgo: Int
    /// The node's position, for the map page; nil when unknown.
    public var position: WatchPoint?

    public init(id: String, name: String, snr: Double?, count: Int, fresh: Bool, radius: Double?, bearing: Double?,
                distanceM: Double?, secondsAgo: Int, position: WatchPoint? = nil) {
        self.id = id; self.name = name; self.snr = snr; self.count = count; self.fresh = fresh
        self.radius = radius; self.bearing = bearing; self.distanceM = distanceM; self.secondsAgo = secondsAgo
        self.position = position
    }

    /// Where it sits on screen, as a fraction of a turn clockwise from the top.
    public func angle(heading: Double?) -> Double? { bearing.map { RadarGeo.screenAngle(bearing: $0, heading: heading) } }
}

/// Everything the watch shows, sent by the iPhone.
public struct WatchState: Codable, Equatable, Sendable {
    public var capturing = false
    public var connecting = false
    public var demo = false
    public var companion = ""
    /// The phone's own status line ("Capturing as …", "Connect failed: …").
    public var status = ""
    public var sessionStart: Date?
    public var receptions = 0
    public var nodes = 0
    public var hexCells = 0
    /// Cells nobody had covered before (nil = CoreScope did not say).
    public var fresh: Int?
    public var pending = 0
    public var linkUp = false
    public var brokerUp = false
    public var gpsOk = false
    public var parked = false
    public var driveMode = false
    /// Companion battery %, nil when unknown or on external power.
    public var battery: Int?
    public var lastNode: String?
    public var lastSnr: Double?
    public var lastHeardAt: Date?
    public var rangeM: Double?
    /// Direction of travel in degrees, nil when standing or unknown.
    public var heading: Double?
    /// Where the phone is (map page); nil without a fix.
    public var me: WatchPoint?
    /// This drive's hex cells, newest last (at most maxCells), and the first-ever cells
    /// (nobody had covered them; a finer grid). HexGrid ids, drawn with HexGrid.hexBoundary.
    public var cells: [String] = []
    public var freshCells: [String] = []
    public var blips: [WatchBlip] = []
    /// The phone knows a companion to reconnect to: Start works from the watch.
    public var canStart = false
    public var sentAt = Date(timeIntervalSince1970: 0)

    public init() {}

    /// The most blips sent: a watch face has room for that many, and the message stays small.
    public static let maxBlips = 24
    /// The most cells sent: enough for a long drive around the watch's map, about 6 KB.
    public static let maxCells = 300

    /// Keeps the order cells were added in, for "the newest maxCells": what is still in
    /// the set stays where it was, what is new is appended (several at once sorted, e.g. a
    /// demo restoring the drive's cells).
    public static func cellOrder(_ order: [String], old: Set<String>, new: Set<String>, max: Int = maxCells) -> [String] {
        if new == old { return order }
        let out = order.filter { new.contains($0) } + new.subtracting(old).sorted()
        return out.count > max ? Array(out.suffix(max)) : out
    }

    public static let contextKey = "s"

    public func encoded() -> [String: Any] {
        guard let d = try? JSONEncoder().encode(self) else { return [:] }
        return [Self.contextKey: d]
    }

    public static func decode(_ dict: [String: Any]) -> WatchState? {
        guard let d = dict[contextKey] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchState.self, from: d)
    }

    /// The same state, ignoring when it was sent: decides whether a send is needed.
    public func sameAs(_ o: WatchState) -> Bool {
        var a = self, b = o
        a.sentAt = .init(timeIntervalSince1970: 0); b.sentAt = a.sentAt
        // seconds-ago ticks every second; the watch counts them itself from lastHeardAt
        a.blips = a.blips.map { var x = $0; x.secondsAgo = 0; return x }
        b.blips = b.blips.map { var x = $0; x.secondsAgo = 0; return x }
        return a == b
    }

    /// The radar's blips, the strongest-recent first, placed like the phone's radar:
    /// true bearing and logarithmic distance when the node's position and the phone's are
    /// known, otherwise on the outer band.
    public static func blips(recent: [HeardEntry], positions: [String: LatLon], me: LatLon?,
                             now: Millis, label: (HeardEntry) -> String) -> (blips: [WatchBlip], rangeM: Double?) {
        let shown = Array(recent.prefix(maxBlips))
        var dist: [String: (d: Double, b: Double)] = [:]
        if let me {
            for e in shown { if let p = positions[e.key] { dist[e.key] = (RadarGeo.distanceM(me, p), RadarGeo.bearing(me, p)) } }
        }
        let range = dist.isEmpty ? nil : RadarGeo.range(farthestM: dist.values.map(\.d).max())
        let out = shown.map { e -> WatchBlip in
            let ago = max(0, Int((now - e.last) / 1000))
            var r: Double?, b: Double?, d: Double?
            if let x = dist[e.key], let range {
                d = x.d
                r = RadarGeo.radius(distanceM: x.d, rangeM: range)
                b = x.b
            }
            return WatchBlip(id: e.key, name: label(e), snr: e.snr, count: e.count, fresh: ago < 3,
                             radius: r, bearing: b, distanceM: d, secondsAgo: ago, position: positions[e.key].map(WatchPoint.init))
        }
        return (out, range)
    }
}

/// What the watch asks the iPhone to do.
public enum WatchCommand: String, Codable, Sendable, CaseIterable {
    case start, stop, driveModeOn, driveModeOff, push, refresh

    public static let key = "cmd"
    public var message: [String: Any] { [Self.key: rawValue] }
    public static func from(_ m: [String: Any]) -> WatchCommand? { (m[key] as? String).flatMap(WatchCommand.init(rawValue:)) }
}

/// The iPhone's answer to a command: whether it worked, and a line to show.
public struct WatchReply: Equatable, Sendable {
    public var ok: Bool
    public var text: String
    public init(ok: Bool, text: String) { self.ok = ok; self.text = text }
    public var message: [String: Any] { ["ok": ok, "text": text] }
    public static func from(_ m: [String: Any]) -> WatchReply {
        WatchReply(ok: m["ok"] as? Bool ?? false, text: m["text"] as? String ?? "")
    }
}

/// What the watch taps the wrist for, decided from two states in a row.
public enum WatchBuzz: String, Equatable, Sendable, CaseIterable {
    case started, stopped, linkLost, linkBack, node, firstEver, cell

    public struct Prefs: Equatable, Sendable {
        public var nodes = true
        public var firstEver = true
        public var cells = false
        public var link = true
        public init() {}
    }

    /// At most one tap per update, the most important first. Counts only compare within
    /// one session (a new session starts them at 0 again).
    public static func pick(old: WatchState?, new: WatchState, prefs: Prefs) -> WatchBuzz? {
        guard let old else { return nil } // the first state after launch is not news
        if !old.capturing && new.capturing { return .started }
        if old.capturing && !new.capturing { return .stopped }
        guard new.capturing, old.sessionStart == new.sessionStart else { return nil }
        if prefs.link && old.linkUp && !new.linkUp { return .linkLost }
        if prefs.link && !old.linkUp && new.linkUp { return .linkBack }
        if prefs.firstEver, let a = old.fresh, let b = new.fresh, b > a { return .firstEver }
        if prefs.nodes && new.nodes > old.nodes { return .node }
        if prefs.cells && new.hexCells > old.hexCells { return .cell }
        return nil
    }
}

/// When the iPhone sends: live (the watch app is open) at most every 2 s; in the
/// background as an application context at most every 30 s, at once when capture starts
/// or stops. Unchanged states are not sent.
public enum WatchSync {
    public static let liveEveryMs: Millis = 2_000
    public static let backgroundEveryMs: Millis = 30_000
    /// While the watch app is open and capture runs, the phone sends at least this often,
    /// even with nothing new: a quiet watch can then tell "nothing heard" from "no phone".
    public static let heartbeatMs: Millis = 10_000
    /// A capturing state older than this is shown as stale on the watch (several missed
    /// heartbeats: the phone app stopped, was closed by iOS, or is out of range).
    public static let staleAfterS: TimeInterval = 45
    /// The watch face stops claiming "capturing" from a state this old.
    public static let faceStaleAfterS: TimeInterval = 15 * 60

    public static func due(changed: Bool, urgent: Bool, live: Bool, sinceLastMs: Millis, capturing: Bool = false) -> Bool {
        if urgent { return true }
        if live, capturing, sinceLastMs >= heartbeatMs { return true }
        guard changed else { return false }
        return sinceLastMs >= (live ? liveEveryMs : backgroundEveryMs)
    }

    /// Seconds since the state was sent, when that is long enough to warn about; nil while
    /// fresh or when no capture is claimed.
    public static func staleSeconds(_ s: WatchState, now: Date, after: TimeInterval = staleAfterS) -> Int? {
        guard s.capturing || s.connecting, s.sentAt.timeIntervalSince1970 > 0 else { return nil }
        let age = now.timeIntervalSince(s.sentAt)
        return age >= after ? Int(age) : nil
    }

    /// What the watch face shows: an old capturing state counts as not capturing.
    public static func forFace(_ s: WatchState, now: Date) -> WatchState {
        guard staleSeconds(s, now: now, after: faceStaleAfterS) != nil else { return s }
        var out = s
        out.capturing = false; out.connecting = false
        return out
    }
}
