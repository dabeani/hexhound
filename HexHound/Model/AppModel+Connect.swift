// Connect / disconnect, the per-second monitor tick, timer catch-up and the RF sampler
// (app.js connectAll, disconnectAll, monitorTick, catchUp, startRfSampler).
import HexHoundKit
import Foundation
import UIKit

extension AppModel {
    static let backgroundTipKey = "hexhound.bgtip.seen"
    /// The companion's public key (the map's "only mine" coverage). Not the Bluetooth ID:
    /// that is BLETransport.lastDeviceKey (one key held both once, and auto connect broke).
    static let companionPubkeyKey = "hexhound.lastCompanion"
    static let rfTimeoutMs = 2000.0

    // MARK: Connect button

    func connectButtonTapped() {
        guard !Viewer.on else { return }
        if connected {
            dbg("Disconnect pressed: capture stopped", .st)
            holdAutoConnect()
            Task { await disconnectAll() }
            return
        }
        // One-time note before the first Connect (the Android battery tip's slot): what
        // keeps capture going with the screen off on iOS, and how to end it.
        if !store.bool(Self.backgroundTipKey) { showBackgroundTip = true; return }
        presentPicker()
    }

    func backgroundTipAcknowledged() {
        store.setBool(Self.backgroundTipKey, true)
        showBackgroundTip = false
        presentPicker()
    }

    func presentPicker() {
        guard !Viewer.on else { return }
        ble.startScan()
        showDevicePicker = true
    }

    func pickerCancelled() {
        ble.stopScan()
        showDevicePicker = false
    }

    func pickCompanion(_ id: UUID) {
        showDevicePicker = false
        ble.stopScan()
        Task { await connectAll(id) }
    }

    /// Home's "Stop" (the Android "Stop & close"; iOS apps never quit themselves, so it
    /// stops capture and leaves the app open). Queued receptions stay and go out on the
    /// next connect.
    func stopCapture() async {
        dbg("Stop pressed", .st)
        holdAutoConnect()
        await sendLastRecords()
        await disconnectAll()
    }

    /// The receptions since the last upload go out before the connection closes: at Stop they
    /// used to wait for the next drive, and were dropped when that was over 12 h away.
    /// At most 5 s, also with the phone locked; what does not make it stays queued.
    private func sendLastRecords() async {
        guard connected, let p = publisher, p.connected(), let q = queue, ((try? q.count()) ?? 0) > 0 else { return }
        var bg = UIBackgroundTaskIdentifier.invalid
        let end = { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid } }
        bg = UIApplication.shared.beginBackgroundTask(withName: "last records") { end() }
        var done = false
        Task { await drainAndRefresh(); done = true }
        let until = nowMs() + 5000
        while !done, nowMs() < until { await sleepMs(50) }
        dbg(done ? "last records sent before the stop" : "the last records did not all go out in 5 s; they stay queued", done ? .ok : .st)
        end()
    }

    /// Stopped by hand: auto-connect must not start the drive again at once.
    func holdAutoConnect() {
        autoConnectHeld = true
        autoConnectTask?.cancel()
        autoConnectTask = nil
    }

    // MARK: connectAll

    private func step(_ text: String, _ kind: ProgressStep.Kind = .done) -> Int {
        let id = (progress.last?.id ?? 0) + 1
        progress.append(ProgressStep(id: id, text: text, kind: kind))
        return id
    }

    private func setStep(_ id: Int, _ text: String, _ kind: ProgressStep.Kind) {
        if let i = progress.firstIndex(where: { $0.id == id }) { progress[i].text = text; progress[i].kind = kind }
    }

    func connectAll(_ id: UUID) async {
        // Never on a Mac (the viewer): no companion, GPS, broker or upload there.
        guard !Viewer.on else { return }
        stopDemoDrive()   // a real drive replaces a running demo
        driveGate.reset()
        connecting = true
        infoChip = nil
        Notifier.prepare()
        progress = []
        companionInfo = tr("set.notConnected")
        hashInfo = ""
        statusLine = ""
        let s1 = step(tr("step.connecting"), .pending)
        do {
            transport = ble
            frameListeners = [
                ble.addFrameListener { [weak self] b in self?.processFrame(b) },
                ble.addFrameListener { [weak self] b in self?.onMsgWaitingFrame(b) },
                ble.addFrameListener { [weak self] b in self?.onRegionsFrame(b) }, // no-op unless a request is in flight
                ble.addFrameListener { [weak self] _ in self?.catchUp() },
            ]
            ble.onStatus { [weak self] s in
                guard let self else { return }
                self.bleEpoch += 1
                self.dbg("BLE: " + s.rawValue)
                if self.connected { self.statusLine = s == .connected ? tr("status.capturing") : tr("status.bleReconnecting") }
                if s == .connected { self.linkCurrentCompanion() } // a link that dropped mid-sign retries here
                // The radio stops its SF notes when the link drops: ask again.
                if s == .connected, self.connected, self.multiSF != nil { Task { await self.askMultiSF() } }
                // Default: the moment the Bluetooth link drops, the session ends, so GPS never
                // runs without a connected companion.
                if s == .reconnecting, self.connected, self.linkLossStopMin == 0 {
                    Task { await self.stopForLostCompanion() }
                }
                // MQTT only while the companion is really there: a session riding out a
                // drop closes the broker connection and opens it again when the link is back.
                if s == .reconnecting, let p = self.publisher {
                    self.dbg("companion out of reach — CoreScope connection closed until it is back", .st)
                    p.end(); self.publisher = nil
                    self.brokerState = .offline
                    self.renderBroker()
                }
                if s == .connected, Self.brokerWanted(session: self.connected, linkUp: true, hasConfig: self.config != nil), self.publisher == nil {
                    Task { _ = await self.startPublisher() }
                }
            }
            try await ble.connect(to: id)
            setStep(s1, tr("step.connected"), .done)
            resetNerd()

            let s2 = step(tr("step.readingId"), .pending)
            let info = try await SelfInfo.requestSelfInfo(ble)
            companionPubkey = info.pubkey.lowercased()
            store.setItem(Self.companionPubkeyKey, companionPubkey) // the Map's "mine" coverage filter
            companionName = info.name
            observerDevice = Observer.Device()
            observerDevice.radio = info.radio
            if let r = info.radio, !r.isEmpty { UserDefaults.standard.set(r, forKey: PredictionModel.radioKey) } // the prediction's radio
            predict.radioChanged()
            lastObserverStatusAt = 0
            multiSF = nil; sfTag = nil; sfAsk += 1
            setStep(s2, tr("step.companion.fmt", info.name.isEmpty ? tr("step.unnamed") : info.name), .done)
            companionInfo = (info.name.isEmpty ? "" : info.name + " · ") + String(companionPubkey.prefix(20)) + "…"
            dbg("SELF_INFO → " + (info.name.isEmpty ? "(unnamed)" : info.name) + " " + companionPubkey)
            account?.newConnection()
            await maybeReplayPendingRestore()

            // 2-byte path hashes: 1-byte mode gives collision-prone ids the capture rule
            // refuses, so a companion in that mode would contribute nothing. `supported`
            // resets BEFORE the query so a stale true can never carry over.
            regions.supported = false
            do {
                let di = try await SelfInfo.requestDeviceInfo(ble)
                if di.pathHashMode == nil || di.pathHashMode == 0 {
                    try await SelfInfo.setPathHashMode(ble, mode: 1)
                    hashInfo = tr("hash.set")
                    dbg("path-hash mode was " + js(di.pathHashMode) + " → set to 1 (2-byte)")
                } else {
                    hashInfo = tr("hash.mode.fmt", di.pathHashMode! + 1)
                    dbg("path-hash mode already \(di.pathHashMode!) (\(di.pathHashMode! + 1)-byte)")
                }
                fwVer = di.fwVer
                observerDevice.model = di.model
                observerDevice.firmware = di.firmware
                observerDevice.repeats = di.repeats
                pathHashMode = (di.pathHashMode == nil || di.pathHashMode == 0) ? 1 : di.pathHashMode
                regions.supported = di.fwVer >= Uplink.regionDiscoveryMinFw
                ping.maxChannels = di.maxChannels
                await askMultiSF()
            } catch {
                dbg("hash-mode check skipped: \(error)")
            }
            applyConfigToSettings()
            noteRegionInert()

            startGPS()

            let s3 = step(tr("step.corescope"), .pending)
            _ = await retryConfig()
            let uploading = await startPublisher()
            if uploading { setStep(s3, tr("step.corescopeOk"), .done) }
            else { setStep(s3, config == nil ? tr("step.noBroker") : tr("step.brokerDown"), .error) }
            // Never claim an uplink we do not have.
            _ = uploading ? step(tr("step.allOk")) : step(tr("step.buffering"), .error)

            connected = true
            connecting = false
            beginSession()
            UIApplication.shared.isIdleTimerDisabled = true // screen stays on while capturing
            startTick()
            startRfSampler()
            renderUplinkChip()
            statusLine = tr("status.capturingAs.fmt", info.name.isEmpty ? String(companionPubkey.prefix(12)) : info.name)
            tab = .home
            liveActivity.start(companionName: companionName, state: activityState())
            publishWidgetState(force: true)
            linkCurrentCompanion() // last, after setup's own commands were answered
        } catch {
            _ = step(tr("step.failed.fmt", error.localizedDescription), .error)
            dbg("connect failed: \(error.localizedDescription)", .no)
            statusLine = tr("status.connectFailed.fmt", error.localizedDescription)
            await disconnectAll(keepProgress: true)
        }
        connecting = false
        await refreshCounters()
    }

    /// An LR2021 radio (SenseCAP X1, ...) hears several SFs at once: ask it to say which one each
    /// packet came in on. Firmware that cannot leaves everything as on any other radio.
    func askMultiSF() async {
        sfAsk += 1
        let ask = sfAsk
        sfAskedAt = nowMs()
        guard MultiSF.isCapable(model: observerDevice.model) else { return }
        // Asked again after a Bluetooth reconnect: one lost answer must not end the choice, so
        // it is tried three times and, without a clear answer, the SFs known before stay.
        let known = multiSF?.heard
        let reply = (fwVer ?? 0) >= MultiSF.minFw ? await MultiSF.requestReports(ble, tries: known == nil ? 1 : 3) : .no
        guard ask == sfAsk, transport != nil else { return }   // disconnected or asked again meanwhile
        let list = reply.list(known: known)
        multiSF = MultiSF.Radio(radio: observerDevice.radio, list: list)
        let sfs = list.map { $0.map(String.init).joined(separator: ", ") }
        if let sfs, reply == .unclear { dbg("LR2021 radio gave no clear answer; going on with SF " + sfs, .no) }
        else if let sfs { dbg("LR2021 radio, receives on SF " + sfs + "; uploading: " + settings.mqttSF.stored, .st) }
        else { dbg("LR2021 radio, but its firmware does not report the SF of a packet: everything is uploaded", .st) }
    }

    // MARK: disconnectAll

    func disconnectAll(keepProgress: Bool = false) async {
        let wasConnected = connected
        connected = false
        showDriveMode = false
        endSession()
        msg.wait = MsgWait() // the count was this connection's; the MeshCore app takes over
        msg.channels = []
        msg.channelsTried = false
        renderMsgChip()
        motion = nil
        paused = false
        pauseChip = false
        tickTask?.cancel(); tickTask = nil
        liveActivity.end()
        linkDownAt = nil; linkQuiet = false // a link the user closed is not a link that dropped
        renderLinkChip(nowMs())
        stopRfSampler()
        // Outstanding requests die with the transport: a tag from this session must never
        // match one from the next.
        regions.outstanding.removeAll()
        nameAsks.outstanding.removeAll()
        ping.setupTried = false; ping.ready = false; ping.running = false; ping.window = nil
        ping.maxChannels = nil; ping.status = ""; ping.companionDefault = nil
        ping.heard.removeAll()
        regions.queue.removeAll()
        // A contact left zero-hop stays covered by the persisted restore record, replayed
        // on the next connect — never restored over a transport that is gone.
        discStatus = ""
        UIApplication.shared.isIdleTimerDisabled = false
        if let p = publisher { p.end(); publisher = nil }
        brokerState = .offline
        renderBroker()
        gps.stop()
        gpsPausedForLink = false
        gpsResumeAsked = false
        for t in frameListeners { ble.removeFrameListener(t) }
        frameListeners = []
        multiSF = nil; sfTag = nil; sfAsk += 1
        if transport != nil { await ble.disconnect(); transport = nil }
        companionInfo = tr("set.notConnected")
        hashInfo = ""
        if !keepProgress { progress = []; statusLine = tr("status.disconnected") }
        pingNowVisible = false
        if wasConnected { publishWidgetState(force: true) }
        watch.send(urgent: true) // the final state: lights off, status line, counts kept
    }

    /// Ends a session whose companion is gone: at once by default, or after linkLossStopMin
    /// minutes when the user chose to ride out drops. Background
    /// modes exist to keep capturing WITH a companion; a session that only waits for one
    /// would keep GPS (and the blue location indicator) running for hours with nothing to
    /// record. Buffered receptions stay queued; Connect resumes in a tap.
    func stopForLostCompanion() async {
        guard connected else { return } // the BLE callback and the tick can both get here
        let min = linkLossStopMin
        dbg(min == 0 ? "companion disconnected — capture stopped, GPS off (no companion, no background activity)"
                     : "companion gone for \(min) min — capture stopped so the app does not run in the background without a companion", .no)
        await disconnectAll(keepProgress: true)
        let text = min == 0 ? tr("autoStop.immediate") : tr("autoStop.fmt", min)
        statusLine = text
        infoChip = text
        watch.send(urgent: true) // the watch shows why capture stopped
        Notifier.post(text, id: "hexhound.autostop")
        maybeAutoConnect()   // the radio switched off or out of range: connect again when it is back
    }

    // MARK: GPS follows the companion link

    /// How long GPS keeps running after the Bluetooth link drops: long enough for the brief
    /// glitches a car produces all the time, short enough that the location indicator never
    /// shows for long without a companion.
    static let gpsGraceMs: Millis = 60_000

    func startGPS() {
        guard !Viewer.on else { return }
        gpsPausedForLink = false
        gps.start { [weak self] fix in
            guard let self else { return }
            // Heading first, so the map turns with this fix and not the one before.
            if !self.demoRunning { self.radarFix(LatLon(lat: fix.lat, lon: fix.lon), fix: fix) }
            self.liveMap.setPosition(lat: fix.lat, lon: fix.lon)
            if self.autoDriveMode, self.connected, !self.showDriveMode,
               self.driveGate.fix(lat: fix.lat, lon: fix.lon, at: fix.at ?? nowMs()) {
                self.dbg("moving: drive mode opened", .st)
                self.showDriveMode = true
            }
            self.sessionFix(fix)
            self.freshFix(fix, nowMs())
            self.motion = Motion.update(self.motion, fix, nowMs())
            self.setPaused(self.motion!.paused)
            self.catchUp()
        }
        dbg("GPS on", .st)
    }

    /// Called every tick while connected: GPS off once the link has been down for the grace
    /// period, back on when the link returns.
    func gpsFollowLink(_ linkUp: Bool, _ now: Millis) {
        if !linkUp, !gpsPausedForLink, gps.isRunning, let down = linkDownAt, now - down >= Self.gpsGraceMs {
            gps.stop()
            gpsPausedForLink = true
            dbg("GPS off — companion link down for \(Int(Self.gpsGraceMs / 1000)) s; Bluetooth keeps waiting for it", .no)
            return
        }
        if linkUp, gpsPausedForLink {
            if inBackground && !gps.canStartInBackground {
                // iOS refuses to start location from the background with "While Using";
                // ask once per return, and start the moment the app is opened.
                if !gpsResumeAsked {
                    gpsResumeAsked = true
                    dbg("companion back while in the background — GPS waits until the app is opened (location is \"While Using\")", .no)
                    Notifier.post(tr("gpsResume.notify"), id: "hexhound.gpsresume")
                    infoChip = tr("gpsResume.notify")
                }
                return
            }
            gpsResumeAsked = false
            startGPS()
        }
    }

    // MARK: Monitor tick (1 s)

    func startTick() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await sleepMs(1000)
                if Task.isCancelled { return }
                await self?.monitorTick()
            }
        }
    }

    func bleLinkUp() -> Bool { transport?.isUp ?? false }

    /// Says once that the radio work stopped, and once that it resumed.
    func noteLinkState(_ linkUp: Bool) {
        guard let edge = Monitor.linkTransition(prevQuiet: linkQuiet, linkUp: linkUp) else { return }
        linkQuiet = !linkUp
        linkDownAt = linkUp ? nil : nowMs()
        if edge == .down { dbg("companion link down — discover, RF sampling and region asks held until it is back", .no) }
        else { dbg("companion link back — discover, RF sampling and region asks resumed", .ok) }
    }

    func monitorTick() async {
        let now = nowMs()
        lastTickAt = now
        let linkUp = bleLinkUp()
        noteLinkState(linkUp)
        // No companion, no background activity: a session whose companion stays gone ends
        // itself, so GPS stops and iOS can suspend the app (see stopForLostCompanion).
        if connected, linkLossStopMin >= 0, let down = linkDownAt, now - down >= Double(linkLossStopMin) * 60000 {
            await stopForLostCompanion()
            return
        }
        if connected { gpsFollowLink(linkUp, now) }
        // Discover on the road (DiscoverTrigger): Off by default; when On one sweep per
        // distance step, at most once per the set time, never parked or without a fix.
        discoverTick(now, linkUp: linkUp)
        renderLinkChip(now)
        linkAlarmTick(now)
        if linkUp {
            if connected { healthTick(now) }
            if connected, now - lastObserverStatusAt >= Self.observerStatusEveryMs { observerAnnounce() }
            regionTick(now)
            pingTick(now)
            msgTick()
            // A publisher that never came up (broker unreachable at connect) is retried
            // once a minute, so the session heals without the user reconnecting.
            if Self.brokerWanted(session: connected, linkUp: linkUp, hasConfig: config != nil) && publisher == nil
                && (lastConfigTryAt == nil || now - lastConfigTryAt! >= 60000) {
                lastConfigTryAt = now
                Task { _ = await self.startPublisher() }
            }
        }
        renderUplinkChip()
        update(\.snrPeakPct, Monitor.decayPeak(snrPeakPct, snrBarPct, dtMs: 1000))
        rxTimes = Monitor.pruneTimestamps(rxTimes, now: now)
        await renderStatusStrip()
        renderLastHeard()
        liveActivity.update(activityState())
        sessionTick(now)
        publishWidgetState()
        watch.send()
    }

    /// Runs overdue timed jobs from an incoming frame or fix (src/catchup.js). On iOS the
    /// timers keep running in the background, so this rarely fires; it stays as the
    /// safety net for the case iOS throttles the app anyway.
    func catchUp() {
        guard connected else { return }
        let now = nowMs()
        let plan = CatchUp.plan(now: now, lastTickAt: lastTickAt, lastDrainAt: lastDrainAt, rfDueAt: rfDueAt,
                                publisherDown: publisher != nil && !(publisher!.connected()), lastKickAt: lastKickAt,
                                periods: { var c = CatchUp.Periods(); c.drainMs = uploadEveryMs(); return c }())
        if plan.tick { Task { await monitorTick() } }
        if plan.rf { rfTask?.cancel(); rfTask = nil; Task { await rfTick(rfGen) } }
        if plan.reconnect, let p = publisher {
            lastKickAt = now
            if p.reconnect() { dbg("reopening the CoreScope link from a reception", .st) }
        }
        if plan.drain {
            lastDrainAt = now
            Task { await self.drainAndRefresh() }
        }
    }

    /// What the lock screen / Dynamic Island shows (Shared/CaptureActivity.swift).
    func activityState() -> CaptureActivityAttributes.ContentState {
        CaptureActivityAttributes.ContentState(
            receptions: rxTotal, nodes: nodeKeys.count, hexCells: hexCells.count, pending: pendingCount,
            lastSnr: lastHeard?.snr, lastNode: lastHeard.map { nodeLabel($0.key) },
            lastHeardAt: lastHeard.map { Date(timeIntervalSince1970: $0.at / 1000) },
            linkUp: bleLinkUp(), brokerUp: publisher?.connected() ?? false, paused: paused, gpsOk: currentFix() != nil,
            battery: device.battery.flatMap { $0.external ? nil : $0.percent })
    }

    // MARK: Pause (idle gate)

    func setPaused(_ p: Bool) {
        if p == paused { return }
        paused = p
        pauseChip = p
        dbg(p ? "stationary — capture/upload paused" : "moving again — capture/upload resumed", p ? .no : .ok)
        // Driving off after a stop is a new leg: drive mode may open by itself again,
        // even if it was opened or closed by hand before the stop.
        if !p { driveGate.reset() }
        if !p, rfTask != nil, let delay = RfStats.resumeDelay(dueAt: rfDueAt, now: nowMs()) {
            scheduleRf(delay: delay)
        }
    }

    // MARK: RF sampler — three local BLE stats queries, nothing on the air

    func startRfSampler() {
        guard ConfigLoader.featureEnabled(config, .rfSampler), transport != nil else { return }
        // Generation guard: a tick that is mid-await when a disconnect/reconnect happens
        // must not reschedule itself into the new session.
        rfGen += 1
        scheduleRf()
    }

    func scheduleRf(delay: Millis? = nil) {
        let d = delay ?? RfStats.nextSampleDelay(paused: motion?.paused ?? false)
        let gen = rfGen
        rfDueAt = nowMs() + d
        rfTask?.cancel()
        rfTask = Task { @MainActor [weak self] in
            await sleepMs(d)
            if Task.isCancelled { return }
            await self?.rfTick(gen)
        }
    }

    func stopRfSampler() {
        rfGen += 1
        rfTask?.cancel(); rfTask = nil
        rfDueAt = nil
    }

    func askStats(_ sub: UInt8) async -> RfStat? {
        await Exchange.reply(transport, RfStats.buildStatsRequest(sub), timeoutMs: Self.rfTimeoutMs) { b in
            guard let s = RfStats.parseStats(b), s.subType == sub else { return nil }
            return s
        }
    }

    func rfTick(_ gen: Int) async {
        rfDueAt = nil // running now; catch-up must not start a second one
        guard transport != nil, !companionPubkey.isEmpty, gen == rfGen else { return }
        if !bleLinkUp() || signing { scheduleRf(); return }
        let fix = currentFix()
        let p = motion?.paused ?? false
        if let fix, RfStats.rfSampleDue(now: nowMs(), last: rfLastAt, fix: fix, paused: p) {
            rfLastAt = RfLast(at: nowMs(), lat: fix.lat, lon: fix.lon)
            var core: RfCore?, radio: RfRadio?, packets: RfPackets?
            if case .core(let c)? = await askStats(RfStats.statsCore) { core = c }
            if case .radio(let r)? = await askStats(RfStats.statsRadio) { radio = r }
            if case .packets(let p)? = await askStats(RfStats.statsPackets) { packets = p }
            noteDeviceStats(core: core, radio: radio)
            lastHealthAt = nowMs()
            if let sample = RfStats.mergeSample(core: core, radio: radio, packets: packets, fix: fix, atISO: isoString(nowMs()), stationary: p) {
                enqueue(sample)
                lastRfSample = sample
                nerdNoteRf(sample)
                renderRfSampler()
                dbg("rf sample noise=" + (sample["noise_floor"]?.jsString ?? "?") + "dBm rx_air=" + (sample["rx_air_secs"]?.jsString ?? "?") + "s", .st)
            } else {
                dbg("rf sample incomplete — discarded", .no)
            }
        }
        if gen != rfGen { return } // superseded during the awaits above
        scheduleRf()
    }

    func renderRfSampler() {
        guard let s = lastRfSample else { return }
        rfSamplerInfo = tr("rf.info.fmt", s["noise_floor"]?.jsString ?? "?", s["rx_air_secs"]?.jsString ?? "?")
    }
}
