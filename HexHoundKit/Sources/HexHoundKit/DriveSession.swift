// Drive history: one record per capture session — when, how long, how far, what was
// heard, the track driven and where each reception was — kept on the phone only, shown
// under Home › Drive history and exportable as GPX or GeoJSON.
//
// SessionRecorder thins the track while recording: a point is kept when it is 15 m or
// more from the last kept one, so a parked phone does not fill the file with jitter and
// a long drive stays a few hundred kB. Fixes worse than 50 m are ignored for the track.
import Foundation

public struct TrackPoint: Codable, Equatable, Sendable {
    public let lat: Double
    public let lon: Double
    public let t: Double   // Unix ms
    public init(lat: Double, lon: Double, t: Double) { self.lat = lat; self.lon = lon; self.t = t }
}

public struct SessionReception: Codable, Equatable, Sendable {
    public let lat: Double
    public let lon: Double
    public let snr: Double?
    public let t: Double
    public init(lat: Double, lon: Double, snr: Double?, t: Double) { self.lat = lat; self.lon = lon; self.snr = snr; self.t = t }
}

/// What the history list shows (sessions.json): a session without its track.
public struct DriveSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var companion: String
    public var startedAt: Double
    public var endedAt: Double
    public var receptions: Int
    public var nodes: Int
    public var hexCells: Int
    public var distanceM: Double
    /// Cells first covered on this drive (FreshCells); nil when CoreScope could not tell
    /// (none set, coverage off, offline) and in drives recorded before this existed.
    public var newCells: Int? = nil
    public var durationS: Double { max(0, (endedAt - startedAt) / 1000) }
}

public struct DriveSession: Codable, Equatable, Identifiable, Sendable {
    public var summary: DriveSummary
    public var track: [TrackPoint]
    public var heard: [SessionReception]
    public var id: String { summary.id }
}

public struct SessionRecorder: Sendable {
    public static let keepEveryM = 15.0
    public static let maxAccM = 50.0
    public static let maxPoints = 50_000
    public static let maxReceptions = 50_000
    /// Same grid as Home's hex counter (AppModel.hexCountRes), so the numbers match.
    public static let hexRes = 10

    public private(set) var session: DriveSession
    private var nodes = Set<String>()
    private var hexes = Set<String>()

    public init(id: String = UUID().uuidString, companion: String, now: Double) {
        session = DriveSession(summary: DriveSummary(id: id, companion: companion, startedAt: now, endedAt: now,
                                                     receptions: 0, nodes: 0, hexCells: 0, distanceM: 0),
                               track: [], heard: [])
    }

    /// A GPS fix. Returns whether it was kept as a track point.
    @discardableResult
    public mutating func addFix(lat: Double, lon: Double, accM: Double, t: Double) -> Bool {
        session.summary.endedAt = max(session.summary.endedAt, t)
        guard accM >= 0, accM <= Self.maxAccM, session.track.count < Self.maxPoints else { return false }
        let p = TrackPoint(lat: lat, lon: lon, t: t)
        if let last = session.track.last {
            let d = Motion.distanceM(LatLon(lat: last.lat, lon: last.lon), LatLon(lat: lat, lon: lon))
            guard d >= Self.keepEveryM else { return false }
            session.summary.distanceM += d
        }
        session.track.append(p)
        return true
    }

    /// A mapped reception (the same ones that go to the queue).
    public mutating func addReception(lat: Double, lon: Double, snr: Double?, node: String, t: Double) {
        session.summary.endedAt = max(session.summary.endedAt, t)
        session.summary.receptions += 1
        nodes.insert(node)
        hexes.insert(HexGrid.hexCellAt(lat: lat, lon: lon, res: Self.hexRes))
        session.summary.nodes = nodes.count
        session.summary.hexCells = hexes.count
        if session.heard.count < Self.maxReceptions { session.heard.append(SessionReception(lat: lat, lon: lon, snr: snr, t: t)) }
    }

    public mutating func setNewCells(_ n: Int?) { session.summary.newCells = n }

    public mutating func finish(now: Double) -> DriveSession {
        session.summary.endedAt = max(session.summary.endedAt, now)
        return session
    }

    /// Worth keeping: something was heard, or at least a few hundred metres were driven.
    public var worthKeeping: Bool { session.summary.receptions > 0 || session.summary.distanceM >= 300 }
}

public enum SessionExport {
    private static func xml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func coord(_ d: Double) -> String { String(format: "%.7f", d) }

    /// GPX 1.1: the track, and one waypoint per reception named by its SNR.
    public static func gpx(_ s: DriveSession) -> String {
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="HexHound" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(xml("HexHound " + s.summary.companion))</name><time>\(isoString(s.summary.startedAt))</time></metadata>

        """
        for r in s.heard {
            let name = r.snr.map { String(format: "SNR %.1f dB", $0) } ?? "no SNR"
            out += "  <wpt lat=\"\(coord(r.lat))\" lon=\"\(coord(r.lon))\"><time>\(isoString(r.t))</time><name>\(name)</name></wpt>\n"
        }
        out += "  <trk><name>\(xml(s.summary.companion))</name><trkseg>\n"
        for p in s.track {
            out += "    <trkpt lat=\"\(coord(p.lat))\" lon=\"\(coord(p.lon))\"><time>\(isoString(p.t))</time></trkpt>\n"
        }
        out += "  </trkseg></trk>\n</gpx>\n"
        return out
    }

    /// GeoJSON FeatureCollection: the track as a LineString with the session's numbers,
    /// and one Point per reception with its SNR.
    public static func geojson(_ s: DriveSession) -> String {
        func pos(_ lat: Double, _ lon: Double) -> JSONValue { .array([.number(lon), .number(lat)]) }
        let sum = s.summary
        var features: [JSONValue] = [
            .object(JSONObject([
                ("type", .string("Feature")),
                ("geometry", .object(JSONObject([("type", .string("LineString")), ("coordinates", .array(s.track.map { pos($0.lat, $0.lon) }))]))),
                ("properties", .object(JSONObject([
                    ("kind", .string("track")), ("companion", .string(sum.companion)),
                    ("started", .string(isoString(sum.startedAt))), ("ended", .string(isoString(sum.endedAt))),
                    ("receptions", .number(Double(sum.receptions))), ("nodes", .number(Double(sum.nodes))),
                    ("hex_cells", .number(Double(sum.hexCells))), ("distance_m", .number(sum.distanceM.rounded())),
                ]))),
            ])),
        ]
        for r in s.heard {
            features.append(.object(JSONObject([
                ("type", .string("Feature")),
                ("geometry", .object(JSONObject([("type", .string("Point")), ("coordinates", pos(r.lat, r.lon))]))),
                ("properties", .object(JSONObject([("kind", .string("reception")), ("snr", r.snr.map { .number($0) } ?? .null),
                                                   ("time", .string(isoString(r.t)))]))),
            ])))
        }
        return JSONValue.object(JSONObject([("type", .string("FeatureCollection")), ("features", .array(features))])).stringify()
    }
}

/// The sessions on disk: <dir>/sessions.json (summaries, newest first) and <dir>/<id>.json.
/// The session being recorded is saved as <dir>/current.json now and then, so a crash or
/// a killed app loses at most a minute; recoverCurrent() files it on the next launch.
public final class SessionStore: @unchecked Sendable {
    public static let keep = 200
    public let dir: URL
    private let enc = JSONEncoder()
    private let dec = JSONDecoder()
    /// The minute saves of the drive being recorded run here, off the main thread (a long
    /// drive is megabytes of JSON). Filing, discarding and recovering wait for them first,
    /// so a late save can never bring back a drive that was already filed.
    private let io = DispatchQueue(label: "hexhound.sessions", qos: .utility)

    public init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private var indexURL: URL { dir.appendingPathComponent("sessions.json") }
    private var currentURL: URL { dir.appendingPathComponent("current.json") }
    private func fileURL(_ id: String) -> URL { dir.appendingPathComponent(id.filter { $0.isLetter || $0.isNumber || $0 == "-" } + ".json") }

    public func list() -> [DriveSummary] { (try? readIndex()) ?? [] }

    /// The list on disk; none yet is an empty one. An unreadable list throws (it must not be
    /// taken for empty and written over); a damaged one is made again from the drives' files.
    private func readIndex() throws -> [DriveSummary] {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return [] }
        let d = try Data(contentsOf: indexURL)
        if let l = try? JSONDecoder().decode([DriveSummary].self, from: d) { return l }
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        return files.filter { $0.pathExtension == "json" && $0 != indexURL && $0 != currentURL
                && !["sessions.json", "current.json"].contains($0.lastPathComponent) }
            .compactMap { try? JSONDecoder().decode(DriveSession.self, from: Data(contentsOf: $0)).summary }
            .sorted { $0.startedAt > $1.startedAt }
    }

    private func writeIndex(_ l: [DriveSummary]) throws {
        try JSONEncoder().encode(l).write(to: indexURL, options: .atomic)
    }

    public func load(_ id: String) -> DriveSession? {
        io.sync {}   // a drive just ended may still be on its way to disk
        guard let d = try? Data(contentsOf: fileURL(id)) else { return nil }
        return try? dec.decode(DriveSession.self, from: d)
    }

    /// Files a finished session, newest first, and drops the oldest beyond `keep`. False when
    /// it could not be written (storage full): the minute save then stays, and the next
    /// launch files that (recoverCurrent).
    @discardableResult
    public func save(_ s: DriveSession) -> Bool { io.sync { file(s) } }

    /// save off the caller's thread; `done` (on the main actor) gets the new list, and
    /// whether the drive was written.
    public func saveLater(_ s: DriveSession, done: @escaping @MainActor @Sendable ([DriveSummary], Bool) -> Void) {
        io.async {
            let ok = self.file(s), l = self.list()
            Task { @MainActor in done(l, ok) }
        }
    }

    /// On `io` only.
    private func file(_ s: DriveSession) -> Bool {
        do {
            try JSONEncoder().encode(s).write(to: fileURL(s.id), options: .atomic)
            var l = try readIndex().filter { $0.id != s.id }
            l.insert(s.summary, at: 0)
            l.sort { $0.startedAt > $1.startedAt }
            var gone: [String] = []
            while l.count > Self.keep { gone.append(l.removeLast().id) }
            try writeIndex(l)
            for id in gone { try? FileManager.default.removeItem(at: fileURL(id)) }
        } catch { return false }
        try? FileManager.default.removeItem(at: currentURL)
        return true
    }

    public func delete(_ id: String) {
        io.sync {
            guard let l = try? readIndex() else { return }
            try? FileManager.default.removeItem(at: fileURL(id))
            try? writeIndex(l.filter { $0.id != id })
        }
    }

    public func saveCurrent(_ s: DriveSession) {
        io.sync {}
        try? enc.encode(s).write(to: currentURL, options: .atomic)
    }

    /// saveCurrent off the caller's thread (the app's minute save while recording).
    public func saveCurrentLater(_ s: DriveSession) {
        let url = currentURL
        io.async { try? JSONEncoder().encode(s).write(to: url, options: .atomic) }
    }

    /// Waits for saves still running (tests, and before filing).
    public func flush() { io.sync {} }

    public func discardCurrent() { io.sync {}; try? FileManager.default.removeItem(at: currentURL) }

    /// A session left by a run that ended without stopping (crash, killed): filed if it
    /// recorded anything. Returns it when one was filed.
    @discardableResult
    public func recoverCurrent() -> DriveSession? {
        io.sync {}
        // Not there, or not readable now (before the first unlock): leave it for next time.
        guard let d = try? Data(contentsOf: currentURL) else { return nil }
        guard let s = try? dec.decode(DriveSession.self, from: d) else { discardCurrent(); return nil }
        guard s.summary.receptions > 0 || s.summary.distanceM >= 300 else { discardCurrent(); return nil }
        return save(s) ? s : nil
    }
}
