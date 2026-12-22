// Around the capture session: the drive history recorder, the 12-hour queue limit,
// auto-connect at launch, the hexhound:// URLs and Shortcuts actions, and the state the
// Home Screen widget, the Control Center control and CarPlay show.
import HexHoundKit
import SwiftUI
import UIKit
import WidgetKit

extension AppModel {
    static let autoConnectKey = "hexhound.autoConnect"
    static let setupDoneKey = "hexhound.setupDone"
    static let tourSeenKey = "hexhound.tourSeen"

    /// The tour is closed (done or skipped): on a first start the setup follows.
    func tourFinished() {
        store.setBool(Self.tourSeenKey, true)
        showTour = false
        guard !store.bool(Self.setupDoneKey) && !settings.isConfigured else { return }
        // after the tour's cover is gone, or the setup's cannot present
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.showSetup = true }
    }
    static let sessionSaveMs: Millis = 60_000

    // MARK: Drive history

    func beginSession() {
        recorder = SessionRecorder(companion: companionName.isEmpty ? String(companionPubkey.prefix(12)) : companionName, now: nowMs())
        lastSessionSaveAt = nowMs()
        liveMap.clearTrail()
        // A drive starts: the map follows "you" again (it was left elsewhere by hand).
        if !liveMap.follow { liveMap.followNow() }
        resetDeviceState()
    }

    func sessionFix(_ fix: Fix) {
        guard connected || connecting else { return }
        if recorder?.addFix(lat: fix.lat, lon: fix.lon, accM: fix.accM, t: nowMs()) == true {
            liveMap.addTrail(lat: fix.lat, lon: fix.lon)
        }
    }

    func sessionReception(lat: Double, lon: Double, snr: Double?, node: String) {
        recorder?.addReception(lat: lat, lon: lon, snr: snr, node: node, t: nowMs())
    }

    /// Every minute while capturing: the session so far, so a crash loses at most a minute.
    /// Written off the main thread: on a long drive it is megabytes, and the map stuttered.
    func sessionTick(_ now: Millis) {
        guard let r = recorder, now - lastSessionSaveAt >= Self.sessionSaveMs else { return }
        lastSessionSaveAt = now
        sessionStore.saveCurrentLater(r.session)
    }

    func endSession() {
        guard var r = recorder else { return }
        recorder = nil
        r.setNewCells(fresh.active ? fresh.count : nil)
        let s = r.finish(now: nowMs())
        if r.worthKeeping {
            // Off the main thread: a long drive is megabytes, and Stop froze the screen.
            driveSummaries.insert(s.summary, at: 0)
            sessionStore.saveLater(s) { [weak self] list, ok in
                if ok { self?.driveSummaries = list } else { self?.dbg("the drive could not be written (storage full?); its last minute save is kept", .no) }
            }
            dbg("drive saved: \(s.summary.receptions) receptions, \(s.summary.hexCells) hex cells, \(Int(s.summary.distanceM)) m", .ok)
            presentDriveSummary(s.summary)
        } else {
            sessionStore.discardCurrent()
        }
    }

    func deleteDrive(_ id: String) {
        sessionStore.delete(id)
        driveSummaries = sessionStore.list()
    }

    func loadSessions() {
        if let s = sessionStore.recoverCurrent() { dbg("recovered the drive of a run that ended without Stop (\(s.summary.receptions) receptions)", .st) }
        driveSummaries = sessionStore.list()
    }

    // MARK: Queue limit (12 h)

    /// Drops what waited longer than 12 hours, and refreshes the size Settings shows.
    func pruneQueue() {
        if let n = try? queue.prune(), n > 0 {
            dbg("discarded \(n) queued record(s) older than 12 h (never uploaded)", .no)
        }
        queueBytes = (try? queue.sizeBytes()) ?? queueBytes
    }

    func discardQueue() async {
        let n = (try? queue.clear()) ?? 0
        dbg("discarded \(n) queued record(s) on request", .no)
        pubFailures = [:]
        queueBytes = 0
        await refreshCounters()
    }

    // MARK: Auto-connect

    /// At launch (in the foreground only: iOS starts location only for an app on screen),
    /// reconnects the companion used last when the user turned it on.
    /// Auto-connect, when the app opens or comes back on screen, or the switch goes on. The
    /// radio may still be off or out of range: while the app stays on screen it tries again
    /// every 30 s until the radio answers.
    func maybeAutoConnect() {
        guard autoConnectTask == nil, autoConnectMay(), let id = ble.rememberedCompanion() else { return }
        dbg("auto-connect: the companion used last", .st)
        autoConnectTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.connectAll(id)
                if self.connected || Task.isCancelled { break }
                self.statusLine = tr("auto.retry.fmt", Self.autoConnectRetryMs / 1000)
                await sleepMs(Double(Self.autoConnectRetryMs))
                guard !Task.isCancelled, self.autoConnectMay() else { break }
            }
            self?.autoConnectTask = nil
        }
    }

    static let autoConnectRetryMs = 30_000

    private func autoConnectMay() -> Bool {
        Self.autoConnectMay(on: autoConnect, viewer: Viewer.on, busy: connected || connecting,
                            onScreen: UIApplication.shared.applicationState != .background, held: autoConnectHeld,
                            tipSeen: store.bool(Self.backgroundTipKey), remembered: ble.rememberedCompanion() != nil)
    }

    /// Whether auto-connect may try now.
    nonisolated static func autoConnectMay(on: Bool, viewer: Bool, busy: Bool, onScreen: Bool, held: Bool,
                                           tipSeen: Bool, remembered: Bool) -> Bool {
        on && !viewer && !busy && onScreen && !held && tipSeen && remembered
    }

    // MARK: URLs, Shortcuts, widgets, CarPlay

    enum StartOutcome { case started, already, needsCompanion, failed(String) }

    /// "Start capture" from Shortcuts, the widget, the control or CarPlay.
    func startCaptureExternally() async -> StartOutcome {
        await start()
        if Viewer.on { return .failed(tr("viewer.noCapture")) }
        if connected { return .already }
        if connecting { return .started }
        guard let id = ble.rememberedCompanion() else {
            presentPicker()
            return .needsCompanion
        }
        store.setBool(Self.backgroundTipKey, true) // asked for it explicitly
        await connectAll(id)
        return connected ? .started : .failed(statusLine)
    }

    func stopCaptureExternally() async -> Bool {
        guard connected else { return false }
        await stopCapture()
        return true
    }

    func handleURL(_ url: URL) {
        // hexhound://setup?address=… — an operator's setup link: opens setup and imports it.
        if Viewer.on {
            // The viewer only opens the map or Settings; nothing starts capture or setup.
            if case .open(let s)? = CaptureURL.parse(url) { tab = s == "settings" ? .settings : .map }
            return
        }
        if url.host?.lowercased() == "setup", let a = SetupImport.addressFromLink(url.absoluteString) {
            dbg("opened via setup link", .st)
            setupAddress = a
            showSetup = true
            return
        }
        guard let c = CaptureURL.parse(url) else { return }
        dbg("opened via " + url.absoluteString, .st)
        switch c {
        case .start: Task { _ = await startCaptureExternally() }
        case .stop: Task { _ = await stopCaptureExternally() }
        case .toggle: Task { if connected { _ = await stopCaptureExternally() } else { _ = await startCaptureExternally() } }
        case .open(let s):
            switch s {
            case "map": tab = .map
            case "settings": tab = .settings
            case "nerd": tab = .nerd
            case "history": tab = .home; showHistory = true
            default: tab = .home
            }
        }
    }

    static let widgetWriteMs: Millis = 30_000
    static func widgetWriteDue(changed: Bool, urgent: Bool, sinceLastMs: Millis) -> Bool {
        urgent || (changed && sinceLastMs >= widgetWriteMs)
    }

    /// Writes what the widget and the control show. Reloads them when capture starts or
    /// stops, otherwise at most every 5 minutes (iOS budgets widget reloads).
    func publishWidgetState(force: Bool = false) {
        var w = WidgetState()
        w.capturing = connected
        w.companion = companionName
        w.receptions = rxTotal
        w.nodes = nodeKeys.count
        w.hexCells = hexCells.count
        w.pending = pendingCount
        w.updatedAt = Date()
        if let l = driveSummaries.first {
            w.last = .init(startedAt: Date(timeIntervalSince1970: l.startedAt / 1000), durationS: l.durationS,
                           receptions: l.receptions, hexCells: l.hexCells, distanceM: l.distanceM)
        }
        // Once a second from the monitor: written only when something the widget shows
        // changed (updatedAt aside), not read back from disk each time, and while numbers
        // tick up at most every 30 s (the widget redraws every 5 minutes at most; each
        // write is a disk write in the shared container). Capture starting or stopping,
        // and every reload, write at once.
        let old = lastWidgetState ?? WidgetState.load()
        var same = old
        same.updatedAt = w.updatedAt
        let now = nowMs()
        let reload = force || old.capturing != w.capturing || now - lastWidgetReloadAt >= 300_000
        if Self.widgetWriteDue(changed: same != w, urgent: reload, sinceLastMs: now - lastWidgetWriteAt) {
            w.save(); lastWidgetState = w; lastWidgetWriteAt = now
        }
        if reload {
            lastWidgetReloadAt = now
            WidgetCenter.shared.reloadAllTimelines()
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
        }
        carPlay?.refresh()
    }

    // MARK: Test connection

    /// Checks the broker login and the CoreScope from a settings form (saved or not).
    /// While a session runs on the same broker, its live state answers instead: a test
    /// CONNECT with the companion's client id would kick the session off the broker.
    func testConnection(_ s: ConnectionSettings) async -> (broker: BrokerCheck?, corescope: CoreScopeCheck?) {
        var broker: BrokerCheck?
        if s.isConfigured {
            if connected, s.mqttUrl == settings.mqttUrl, s.mqttUsername == settings.mqttUsername,
               s.mqttPassword == settings.mqttPassword, publisher?.connected() == true {
                broker = .ok
            } else {
                let last = store.getItem(AppModel.companionPubkeyKey)
                let id = connected || last == nil ? "hexhound-test-" + String(UUID().uuidString.prefix(8)).lowercased() : last!
                var o = MQTTOptions(url: s.mqttUrl.trimmingCharacters(in: .whitespaces), username: s.mqttUsername,
                                    password: s.mqttPassword, clientId: id)
                o.verifyTLS = s.mqttVerifyTLS
                broker = await ConnectionTest.broker(o)
            }
            dbg("test connection: broker \(broker!)", broker == .ok ? .ok : .no)
        }
        var cs: CoreScopeCheck?
        let base = ConfigLoader.webOrigin(s.corescopeUrl)
        if !base.isEmpty {
            cs = await ConnectionTest.corescope(http: http, base: base)
            dbg("test connection: CoreScope \(cs!)", cs == .ok ? .ok : .no)
        }
        return (broker, cs)
    }
}
