// "Try it without a radio": a scripted drive (DemoDrive) shown on the radar, the counters
// and the map. It only touches what is on screen — never the queue, the broker, the
// session recorder or CoreScope — and puts the previous screen state back when it ends.
import Foundation
import HexHoundKit

/// What the demo borrows from the screen state, given back at the end.
struct DemoSnapshot {
    let rxTotal: Int
    let nodeKeys: [String]
    let hexCells: Set<String>
    let recent: [HeardEntry]
    let lastHeard: (key: String, snr: Double?, at: Millis)?
}

extension AppModel {
    func startDemoDrive() {
        guard !Viewer.on else { return }
        guard !connected, !connecting, !demoRunning else { return }
        // Around where the phone is (stays on the phone), else a public landmark.
        let here = gps.latest()
        var drive = DemoDrive(baseLat: here?.lat ?? 48.2082, baseLon: here?.lon ?? 16.3738)
        #if DEBUG
        if let b = Self.shotBase { drive = DemoDrive(baseLat: b.lat, baseLon: b.lon, loopM: 350, nodeScale: 3) }
        #endif
        demoSaved = DemoSnapshot(rxTotal: rxTotal, nodeKeys: nodeKeys, hexCells: hexCells, recent: recent, lastHeard: lastHeard)
        rxTotal = 0; nodeKeys = []; hexCells = []; recent = []; lastHeard = nil
        snrPeakPct = 0
        renderCounters(); renderLastHeard()
        // The made-up nodes stand around the loop, so the radar shows real bearings.
        for (i, k) in DemoDrive.nodes.enumerated() { nodePos[k] = drive.nodePosition(i) }
        headingTracker.reset(); radarHeading = nil; liveMap.setHeading(nil)
        demoRunning = true
        tab = .home
        dbg("demo drive started (screen only: nothing is queued or uploaded)", .st)
        var first = 0
        #if DEBUG
        if Self.shotBase != nil {
            // the made-up neighbours also stand on the map as nodes, with their names
            coverage.fakeNodes = DemoDrive.nodes.enumerated().map { i, k in
                let p = drive.nodePosition(i)
                return MeshNode(pubkey: k, name: Self.shotNames[i % Self.shotNames.count], role: ["repeater", "repeater", "companion", "room", "sensor", "repeater"][i % 6],
                                lat: p.lat, lon: p.lon, hashSize: 2)
            }
            coverage.loadNodes()
        }
        // -shotSteps N: N steps at once, so the screens are full when the screenshot is taken
        first = max(0, UserDefaults.standard.integer(forKey: "shotSteps"))
        for s in 0..<first { demoStep(drive, s) }
        if Self.shotBase != nil {
            gpsText = "✓ 4 m"; rateText = "14 pkt/min"; uploadDot = .ok; cFresh = 6
            companionName = "Trail Companion"; companionInfo = companionName // made up
            uploadText = tr("strip.upload.fmt", tr("dur.s.fmt", 3))
        }
        #endif
        let start = first
        demoTask = Task { [weak self] in
            var step = start
            while !Task.isCancelled {
                guard let self, self.demoRunning else { return }
                self.demoStep(drive, step)
                step += 1
                try? await Task.sleep(nanoseconds: UInt64(DemoDrive.stepMs) * 1_000_000)
            }
        }
    }

    func stopDemoDrive() {
        guard demoRunning else { return }
        demoRunning = false
        demoTask?.cancel()
        demoTask = nil
        if let s = demoSaved {
            rxTotal = s.rxTotal; nodeKeys = s.nodeKeys; hexCells = s.hexCells; recent = s.recent; lastHeard = s.lastHeard
        }
        demoSaved = nil
        for k in DemoDrive.nodes { nodePos[k] = nil }
        headingTracker.reset(); radarHeading = nil; liveMap.setHeading(nil)
        radarMe = gps.latest().map { LatLon(lat: $0.lat, lon: $0.lon) }
        snrValue = nil; snrBarPct = 0; snrPeakPct = 0
        renderCounters(); renderLastHeard()
        liveMap.clearLive()
        dbg("demo drive ended", .st)
    }

    private func demoStep(_ drive: DemoDrive, _ step: Int) {
        let p = drive.position(step)
        defer { watch.send() } // the watch shows the demo too
        radarFix(LatLon(lat: p.lat, lon: p.lon))
        liveMap.setPosition(lat: p.lat, lon: p.lon)
        guard let e = drive.event(step) else { return }
        let now = nowMs()
        recent = Recent.upsertHeard(recent, Reception(key: e.key, keylen: 8, snr: e.snr, rssi: nil, src: .rxlog, now: now), max: Self.recentMax)
        // Named here, so the demo never asks CoreScope about made-up keys.
        if let i = recent.firstIndex(where: { $0.key == e.key }), recent[i].name == nil {
            let n = (DemoDrive.nodes.firstIndex(of: e.key) ?? 0) + 1
            recent[i].name = tr("demo.node.fmt", n)
            #if DEBUG
            if Self.shotBase != nil { recent[i].name = Self.shotNames[(n - 1) % Self.shotNames.count] }
            #endif
            recent[i].requested = true
        }
        rxTotal += 1
        let newNode = Recent.addNodeKey(&nodeKeys, e.key)
        let newCell = hexCells.insert(HexGrid.hexCellAt(lat: e.lat, lon: e.lon, res: Self.hexCountRes)).inserted
        buzz(newNode: newNode, newCell: newCell)
        lastHeard = (e.key, e.snr, now)
        noteSnr(e.snr)
        renderCounters(); renderLastHeard()
        if soundEnabled { beeper.beep() }
        liveMap.addPoint(lat: e.lat, lon: e.lon, snr: e.snr)
    }
}

extension AppModel {
    /// Screenshots only (DEBUG `-shotBase`): the demo shown as a real drive, without the
    /// demo labels. Always false in release builds.
    var showcase: Bool {
        #if DEBUG
        return demoRunning && Self.shotBase != nil
        #else
        return false
        #endif
    }

    /// The demo as the demo: its banner, "DEMO" on the radar, End demo.
    var demoLook: Bool { demoRunning && !showcase }
}

#if DEBUG
extension AppModel {
    /// Screenshots: `-shotBase "lat,lon"` puts the demo on that spot (a public mountain,
    /// never a user's place) with a small loop around it, neighbours far out in the
    /// valleys, invented node names, and those nodes on the map. Debug builds only.
    static var shotBase: LatLon? {
        guard let c = UserDefaults.standard.string(forKey: "shotBase")?.split(separator: ",").compactMap({ Double($0) }), c.count == 2
        else { return nil }
        return LatLon(lat: c[0], lon: c[1])
    }

    /// Made up for screenshots; no real node is called that on purpose.
    static let shotNames = ["Summit Relay", "Eagle Rock", "Valley Echo", "Pine Ridge Hut", "Glacier Link", "Meadow Mast",
                            "Cliffside", "North Col", "Stone Hut", "Lake View", "Forest Edge", "Sky Mast", "Twin Peaks", "Sunset Ridge"]
}
#endif
