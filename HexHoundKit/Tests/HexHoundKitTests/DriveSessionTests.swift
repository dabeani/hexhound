// Drive history: recording (track thinning, counters), export (GPX, GeoJSON), the store.
import Foundation
import Testing
@testable import HexHoundKit

@Suite("drive sessions")
struct DriveSessionTests {
    // ~111 m per 0.001° of latitude
    @Test func trackKeepsPointsFifteenMetresApartAndAddsDistance() {
        var r = SessionRecorder(id: "s1", companion: "Probe", now: 1_000)
        let k1 = r.addFix(lat: 51.0, lon: 3.7, accM: 5, t: 1_000)
        #expect(k1)
        let k2 = r.addFix(lat: 51.00005, lon: 3.7, accM: 5, t: 2_000)
        #expect(!k2)   // ~5.5 m: jitter, dropped
        let k3 = r.addFix(lat: 51.002, lon: 3.7, accM: 80, t: 3_000)
        #expect(!k3)    // too inaccurate
        let k4 = r.addFix(lat: 51.001, lon: 3.7, accM: 5, t: 4_000)
        #expect(k4)      // ~111 m
        #expect(r.session.track.count == 2)
        #expect(abs(r.session.summary.distanceM - 111.2) < 1)
        #expect(r.session.summary.endedAt == 4_000)
        #expect(!r.worthKeeping) // nothing heard, < 300 m
    }

    @Test func receptionsCountNodesAndHexes() {
        var r = SessionRecorder(id: "s2", companion: "Probe", now: 0)
        r.addReception(lat: 51.0, lon: 3.7, snr: 5.5, node: "aa11", t: 10)
        r.addReception(lat: 51.0, lon: 3.7, snr: -2, node: "aa11", t: 20)
        r.addReception(lat: 51.05, lon: 3.75, snr: nil, node: "bb22", t: 30)
        let s = r.finish(now: 99)
        #expect(s.summary.receptions == 3 && s.summary.nodes == 2 && s.summary.hexCells == 2)
        #expect(s.summary.endedAt == 99 && s.summary.durationS == 0.099)
        #expect(s.heard.count == 3)
        #expect(r.worthKeeping)
    }

    func sample() -> DriveSession {
        var r = SessionRecorder(id: "s3", companion: "Probe <1>", now: 1_700_000_000_000)
        r.addFix(lat: 51.0, lon: 3.7, accM: 5, t: 1_700_000_000_000)
        r.addFix(lat: 51.001, lon: 3.7, accM: 5, t: 1_700_000_010_000)
        r.addReception(lat: 51.0005, lon: 3.7, snr: 4.25, node: "aa", t: 1_700_000_005_000)
        return r.finish(now: 1_700_000_010_000)
    }

    @Test func gpxHasTrackAndWaypointsEscaped() {
        let g = SessionExport.gpx(sample())
        #expect(g.hasPrefix("<?xml"))
        #expect(g.contains("<name>HexHound Probe &lt;1&gt;</name>"))
        #expect(g.components(separatedBy: "<trkpt ").count - 1 == 2)
        #expect(g.contains("<wpt lat=\"51.0005000\" lon=\"3.7000000\"><time>2023-11-14T22:13:25.000Z</time><name>SNR 4.2 dB</name></wpt>")
                || g.contains("<name>SNR 4.3 dB</name>"))
    }

    @Test func geojsonIsLonLatWithProperties() throws {
        let j = try JSONValue.parse(SessionExport.geojson(sample()))
        let f = j["features"]!.array!
        #expect(f.count == 2)
        #expect(f[0]["geometry"]?["type"]?.string == "LineString")
        #expect(f[0]["geometry"]?["coordinates"]?[0]?[0]?.double == 3.7)   // lon first
        #expect(f[0]["properties"]?["receptions"]?.int == 1)
        #expect(f[1]["properties"]?["snr"]?.double == 4.25)
    }

    @Test func storeFilesListsDeletesAndRecovers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hh-sessions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let st = SessionStore(dir: dir)
        let s = sample()
        st.save(s)
        #expect(st.list().map(\.id) == ["s3"])
        #expect(st.load("s3") == s)
        // A run killed mid-session: current.json is filed on the next launch.
        var r = SessionRecorder(id: "s4", companion: "P", now: 1_800_000_000_000)
        r.addReception(lat: 51, lon: 3, snr: 1, node: "x", t: 1_800_000_000_100)
        st.saveCurrent(r.session)
        #expect(st.recoverCurrent()?.id == "s4")
        #expect(st.list().map(\.id) == ["s4", "s3"]) // newest first
        #expect(st.recoverCurrent() == nil)           // nothing left
        st.delete("s3")
        #expect(st.list().map(\.id) == ["s4"] && st.load("s3") == nil)
    }

    /// A damaged list is made again from the drives' own files, not taken for empty.
    @Test func aDamagedListComesBackFromTheDrives() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hh-sessions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let st = SessionStore(dir: dir)
        #expect(st.save(sample()))
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("sessions.json"))
        #expect(st.list().map(\.id) == ["s3"])
        var r = SessionRecorder(id: "s6", companion: "P", now: 1_800_000_000_000)
        r.addReception(lat: 51, lon: 3, snr: 1, node: "x", t: 1_800_000_000_100)
        #expect(st.save(r.session))
        #expect(Set(st.list().map(\.id)) == ["s3", "s6"])
    }

    /// A drive that cannot be written (storage full) keeps its minute save for the next launch.
    @Test func aDriveThatCannotBeWrittenKeepsItsMinuteSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hh-sessions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let st = SessionStore(dir: dir)
        var r = SessionRecorder(id: "s7", companion: "P", now: 1_800_000_000_000)
        r.addReception(lat: 51, lon: 3, snr: 1, node: "x", t: 1_800_000_000_100)
        st.saveCurrent(r.session)
        let blocked = dir.appendingPathComponent("s7.json")   // a folder in the way: the write fails
        try FileManager.default.createDirectory(at: blocked.appendingPathComponent("x"), withIntermediateDirectories: true)
        #expect(!st.save(r.session))
        #expect(st.recoverCurrent() == nil)
        try FileManager.default.removeItem(at: blocked)
        #expect(st.recoverCurrent()?.id == "s7")
        #expect(st.list().map(\.id) == ["s7"])
    }

    /// The minute save runs off the main thread; filing the drive waits for it, so a late
    /// save never brings back a drive that was already filed or discarded.
    @Test func backgroundSavesNeverOutliveTheDrive() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hh-sessions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let st = SessionStore(dir: dir)
        var r = SessionRecorder(id: "s5", companion: "P", now: 1_800_000_000_000)
        r.addReception(lat: 51, lon: 3, snr: 1, node: "x", t: 1_800_000_000_100)
        for _ in 0..<20 { st.saveCurrentLater(r.session) }
        st.discardCurrent()
        #expect(st.recoverCurrent() == nil)
        st.saveCurrentLater(r.session)
        st.flush()
        #expect(st.recoverCurrent()?.id == "s5")
    }
}

@Suite("drive summary compatibility")
struct DriveSummaryCompatTests {
    @Test func oldSummariesDecodeWithoutNewCells() throws {
        let old = #"{"id":"a","companion":"c","startedAt":0,"endedAt":60000,"receptions":3,"nodes":2,"hexCells":1,"distanceM":500}"#
        let s = try JSONDecoder().decode(DriveSummary.self, from: Data(old.utf8))
        #expect(s.newCells == nil && s.receptions == 3)
        var r = SessionRecorder(companion: "c", now: 0)
        r.setNewCells(4)
        let back = try JSONDecoder().decode(DriveSummary.self, from: JSONEncoder().encode(r.finish(now: 1).summary))
        #expect(back.newCells == 4)
    }
}
