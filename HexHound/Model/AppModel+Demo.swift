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
        let drive = DemoDrive(baseLat: here?.lat ?? 48.2082, baseLon: here?.lon ?? 16.3738)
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
        demoTask = Task { [weak self] in
            var step = 0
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
