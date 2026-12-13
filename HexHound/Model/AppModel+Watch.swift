// The Apple Watch: what it is sent (the numbers and radar of Home) and what it may ask
// the phone to do. WatchBridge does the talking; HexHoundKit/WatchLink.swift the data.
import HexHoundKit
import UIKit

extension AppModel {
    func setupWatch() {
        watch.state = { [weak self] in self?.watchState() ?? WatchState() }
        watch.onCommand = { [weak self] cmd in await self?.watchCommand(cmd) ?? WatchReply(ok: false, text: "") }
        watch.onChange = { [weak self] in
            guard let self else { return }
            let l = self.watch.link
            if l != self.watchLink { self.watchLink = l; self.dbg("Apple Watch: \(l)", .st) }
        }
        watch.activate()
    }

    func watchState() -> WatchState {
        var w = WatchState()
        w.capturing = connected || demoRunning
        w.connecting = connecting
        w.demo = demoRunning
        w.companion = companionName
        w.status = statusLine
        w.sessionStart = nerd.sessionStart
        w.receptions = rxTotal
        w.nodes = nodeKeys.count
        w.hexCells = hexCells.count
        w.fresh = cFresh
        w.pending = pendingCount
        w.linkUp = bleLinkUp()
        w.brokerUp = publisher?.connected() ?? false
        w.gpsOk = currentFix() != nil
        w.parked = pauseChip
        w.driveMode = showDriveMode
        w.battery = device.battery.flatMap { $0.external ? nil : $0.percent }
        w.lastNode = lastHeard.map { nodeLabel($0.key) }
        w.lastSnr = lastHeard?.snr
        w.lastHeardAt = lastHeard.map { Date(timeIntervalSince1970: $0.at / 1000) }
        let r = WatchState.blips(recent: recent, positions: radarPositions, me: radarMe,
                                 now: nowMs(), label: { [unowned self] in self.nodeLabel($0.key) })
        w.blips = r.blips
        w.rangeM = r.rangeM
        w.heading = radarHeading
        w.me = radarMe.map(WatchPoint.init)
        w.cells = hexOrder
        w.freshCells = Array(fresh.fresh.sorted().suffix(WatchState.maxCells))
        w.canStart = ble.rememberedCompanion() != nil
        return w
    }

    func watchCommand(_ cmd: WatchCommand) async -> WatchReply {
        dbg("Apple Watch asks: " + cmd.rawValue, .st)
        switch cmd {
        case .start:
            if connected || demoRunning { return WatchReply(ok: true, text: tr("intent.already")) }
            // iOS lets an app with "While Using" location start GPS only on screen.
            if UIApplication.shared.applicationState != .active && !gps.canStartInBackground {
                return WatchReply(ok: false, text: tr("watch.err.openPhone"))
            }
            switch await startCaptureExternally() {
            case .started: return WatchReply(ok: true, text: tr("intent.started"))
            case .already: return WatchReply(ok: true, text: tr("intent.already"))
            case .needsCompanion: return WatchReply(ok: false, text: tr("intent.needsCompanion"))
            case .failed(let m): return WatchReply(ok: false, text: tr("intent.failed.fmt", m))
            }
        case .stop:
            if demoRunning { stopDemoDrive(); return WatchReply(ok: true, text: tr("intent.stopped")) }
            let stopped = await stopCaptureExternally()
            return WatchReply(ok: stopped, text: stopped ? tr("intent.stopped") : tr("intent.notRunning"))
        case .driveModeOn:
            guard connected || demoRunning else { return WatchReply(ok: false, text: tr("intent.notRunning")) }
            driveGate.markUsed()
            showDriveMode = true
            return WatchReply(ok: true, text: tr("intent.driveMode.done"))
        case .driveModeOff:
            showDriveMode = false
            return WatchReply(ok: true, text: "")
        case .push:
            guard connected else { return WatchReply(ok: false, text: tr("intent.notRunning")) }
            await pushNow()
            return WatchReply(ok: true, text: tr("watch.pending.fmt", pendingCount))
        case .refresh:
            return WatchReply(ok: true, text: "")
        }
    }
}
