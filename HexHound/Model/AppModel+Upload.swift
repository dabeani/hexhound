// The uplink chain (settings → publisher → broker → queue), the CoreScope account and
// the debug-log export — app.js sections "Uplink health + config recovery", "CoreScope
// account", drain/pushNow.
import HexHoundKit
import Foundation
import UIKit

extension AppModel {
    // MARK: Config (from Settings — ConnectionSettings)

    /// Turns the saved settings into the effective Config, or nil while no broker is set.
    /// Local, so unlike the web app's config.json fetch it cannot fail for want of network.
    func applySettings() {
        // The viewer (Mac) never talks to a broker, whatever is stored.
        if !Viewer.on, settings.isConfigured, let c = try? ConfigLoader.fromSettings(settings.asConfigObject()) { config = c } else { config = nil }
        applyConfigToSettings()
        renderUplinkChip()
    }

    /// Kept for the call sites that heal a session started without config: with local
    /// settings that is simply "are settings saved now".
    func retryConfig() async -> Bool { config != nil }

    func onOnline() {
        Task { await drainAndRefresh() }
        if let a = account, !a.discovered { Task { await discoverAccount() } } else { linkCurrentCompanion() }
    }

    /// Validates and saves the Settings form. A change while connected restarts the
    /// session on the new values (the view confirms first).
    func saveSettings() async {
        if let p = Viewer.on ? settingsDraft.corescopeProblem() : settingsDraft.problem() {
            settingsMsgIsError = true
            settingsMsg = p
            return
        }
        settingsDraft.mqttUrl = settingsDraft.mqttUrl.trimmingCharacters(in: .whitespaces)
        settingsDraft.uplinkChannel = settingsDraft.uplinkChannel.trimmingCharacters(in: .whitespaces)
        settingsDraft.corescopeUrl = ConfigLoader.webOrigin(settingsDraft.corescopeUrl)
        guard settingsDraft != settings else {
            settingsMsgIsError = false
            settingsMsg = tr("set.nothingChanged")
            return
        }
        let wasConnected = connected
        settings = settingsDraft
        settings.save(store)
        dbg("settings saved: broker " + settings.mqttUrl + (settings.mqttVerifyTLS ? "" : " (TLS certificate not verified)")
            + ", CoreScope " + (settings.corescopeUrl.isEmpty ? "(none)" : settings.corescopeUrl), .ok)
        if wasConnected { await disconnectAll() }
        account?.cancelTimers()
        account = nil
        accountModel = nil
        publisher?.end()
        publisher = nil
        applySettings()
        coverage.reload()
        coverage.loadNodes()
        coverage.updateLive()
        if !Viewer.on { await initAccount() }
        settingsMsgIsError = false
        settingsMsg = wasConnected ? tr("set.savedReconnect") : tr("set.saved")
    }

    /// Settings' "Check & save": the connection fields only (the features are saved already).
    func saveConnection() async {
        saveFeatures()
        var next = settings
        next.takeConnection(from: settingsDraft)
        settingsDraft = next
        await saveSettings()
    }

    /// The switches and numbers below the connection, saved as they change: no Save button,
    /// no restart. A changed ping channel or scope is set up again on the next ping.
    func saveFeatures(typing: Bool = false) {
        var next = settings
        next.takeFeatures(from: settingsDraft, typing: typing)
        guard next != settings else { return }
        if next.uplinkPing != settings.uplinkPing || next.uplinkChannel != settings.uplinkChannel
            || next.uplinkScope != settings.uplinkScope {
            ping.setupTried = false
            ping.ready = false
        }
        let observerChanged = next.observerAdverts != settings.observerAdverts || next.observerRegion != settings.observerRegion
        settings = next
        settings.save(store)
        applySettings()
        dbg("settings: features saved", .st)
        if observerChanged { observerAnnounce() }
    }

    /// Throws away connection fields typed but not saved.
    func discardSettingsDraft() {
        var d = settingsDraft
        d.takeConnection(from: settings)
        settingsDraft = d
        settingsMsg = ""
    }

    // MARK: Uplink health

    func currentUplink() -> Uplink.UplinkStateName {
        Uplink.uplinkState(hasConfig: config != nil, hasPublisher: publisher != nil, brokerState: brokerState.rawValue)
    }

    /// Keeps an unhealthy uplink on screen and logs each transition once.
    func renderUplinkChip() {
        uplink = currentUplink()
        // No config on iOS means no broker entered yet (there is no config.json to fetch),
        // so that one warning names the fix instead of a network problem.
        // Uplink.uplinkWarning's rule (English, golden-tested), with a localized text. No
        // config on iOS means no broker entered yet, so that warning names the fix.
        switch uplink {
        case .ok: update(\.uplinkChip, nil)
        case .noConfig: update(\.uplinkChip, tr("chip.uplink.fmt", tr("uplink.why.noConfig")))
        case .noPublisher: update(\.uplinkChip, connected ? tr("chip.uplink.fmt", tr("uplink.why.noPublisher")) : nil)
        case .down: update(\.uplinkChip, connected ? tr("chip.uplink.fmt", tr("uplink.why.down")) : nil)
        }
        if uplink != lastUplinkLogged {
            if lastUplinkLogged != nil { dbg("uplink → " + uplink.rawValue, uplink == .ok ? .ok : .no) }
            lastUplinkLogged = uplink
        }
    }

    // MARK: Publisher

    /// Builds the MQTT publisher from the loaded config and connects it. Never adopts a
    /// publisher that is not connected: it has its own reconnect loop and reporting
    /// success for it once printed "CoreScope connected ✓" over a looping client.
    /// The MQTT connection exists only while a companion session is on AND the companion
    /// is in reach. Without one nothing connects; queued records wait for the next session.
    nonisolated static func brokerWanted(session: Bool, linkUp: Bool, hasConfig: Bool) -> Bool {
        session && linkUp && hasConfig
    }

    func startPublisher() async -> Bool {
        if let p = publisher {
            if p.connected() { return true }
            dbg("retiring publisher #\(p.id) — it was not connected", .no)
            p.end()
            publisher = nil
        }
        guard let cfg = config, !cfg.mqttUrl.isEmpty, bleLinkUp() else { return false }
        let p = Publisher(url: cfg.mqttUrl, username: cfg.mqttUsername, password: cfg.mqttPassword, clientId: companionPubkey,
                          verifyTLS: cfg.mqttVerifyTLS)
        p.onStatus = { [weak self] s, arg, id in self?.onBrokerStatus(s, arg, id) }
        publisher = p
        do {
            try await p.connect()
        } catch {
            dbg("CoreScope connect failed: \(error)", .no)
            renderUplinkChip()
            return false
        }
        if !bleLinkUp() { // the companion went while the broker answered
            p.end(); if publisher === p { publisher = nil }
            return false
        }
        brokerState = .connect
        renderBroker()
        renderUplinkChip()
        return true
    }

    func renderBroker() {
        let m: [PublisherState: String] = [.connect: tr("broker.connected"), .reconnect: tr("broker.reconnecting"), .offline: tr("broker.offline"),
                                           .close: tr("broker.disconnected"), .error: tr("broker.error")]
        brokerStatus = publisher != nil ? (m[brokerState] ?? brokerState.rawValue) : tr("set.notConnected")
    }

    /// Only the CURRENT publisher moves the broker state; a retired one is named once.
    func onBrokerStatus(_ s: PublisherState, _ arg: String?, _ id: Int) {
        let live = publisher?.id
        if id != live {
            if !staleReported.contains(id) {
                staleReported.insert(id)
                dbg("ignoring MQTT events from retired publisher #\(id) (live: " + (live.map(String.init) ?? "none") + "), first was \"" + s.rawValue + "\"", .no)
            }
            return
        }
        brokerState = s
        nerdNoteBroker(s)
        switch s {
        case .connect: dbg("CoreScope connected (publisher #\(id), connack rc=" + (arg ?? "?") + ", keepalive \(Publisher.keepaliveSecs)s)", .ok)
        case .reconnect: dbg("CoreScope reconnecting…", .st)
        case .offline: dbg("CoreScope offline (no network?)", .no)
        case .close: dbg("CoreScope connection closed", .no)
        case .error: dbg("CoreScope error: " + (arg ?? "?"), .no)
        }
        renderBroker()
        Task { await renderStatusStrip() }
        if s == .connect { observerAnnounce(); Task { await drainAndRefresh() } }
    }

    /// The companion as an observer (/status), when the upload connection comes up or the
    /// observer switch or region changes. Nothing without a companion or region code.
    /// Every 5 minutes while connected, so the observer page shows a live battery, uptime
    /// and noise floor (a MeshCore observer sends its own status about as often).
    static let observerStatusEveryMs: Millis = 300_000

    func observerAnnounce() {
        guard connected, !companionPubkey.isEmpty, let cfg = config, cfg.observerActive else { return }
        let first = lastObserverStatusAt == 0
        lastObserverStatusAt = nowMs()
        Task {
            let d = await observerDeviceNow()
            guard connected, let cfg = config, cfg.observerActive else { return }
            enqueue(Observer.statusRecord(region: cfg.observerRegion, clientVersion: "HexHound/" + version, device: d, nowISO: isoString(nowMs())))
            if first { dbg("observer: adverts go to meshcore/" + cfg.observerRegion + "/…/packets as " + (companionName.isEmpty ? "the companion" : companionName), .st) }
        }
    }

    /// The facts from connect plus the companion's counters, asked for now. A counter the
    /// companion does not answer (old firmware, link down, signing) is left out.
    func observerDeviceNow() async -> Observer.Device {
        var d = observerDevice
        guard bleLinkUp(), !signing, (fwVer ?? RfStats.minFw) >= RfStats.minFw else { return d }
        var core: RfCore?, radio: RfRadio?
        if case .core(let c)? = await askStats(RfStats.statsCore) {
            core = c; d.batteryMv = Int(c.batteryMv); d.uptimeSecs = Int(c.uptimeSecs)
        }
        if case .radio(let r)? = await askStats(RfStats.statsRadio) {
            radio = r; d.noiseFloor = Int(r.noiseFloor); d.txAirSecs = Int(r.txAirSecs); d.rxAirSecs = Int(r.rxAirSecs)
        }
        if case .packets(let p)? = await askStats(RfStats.statsPackets) {
            d.packetsRecv = Int(p.recv); d.packetsSent = Int(p.sent); d.recvErrors = p.recvErrors.map { Int($0) }
        }
        noteDeviceStats(core: core, radio: radio) // the Device card gets the fresh values too
        return d
    }

    // MARK: Drain

    /// How often the queue goes out. Every 5 s with the app in front; every 15 s with the
    /// screen off (each upload wakes the phone's mobile radio, which then stays up for
    /// seconds: fewer, larger batches let it sleep in between); every 30 s with no session
    /// and nothing waiting. A new session, the broker coming up and going online upload at
    /// once regardless.
    static func uploadEveryMs(connected: Bool, background: Bool, pending: Int) -> Millis {
        if !connected && pending == 0 { return 30_000 }
        return background ? 15_000 : 5_000
    }

    func uploadEveryMs() -> Millis { Self.uploadEveryMs(connected: connected, background: inBackground, pending: pendingCount) }

    func startDrainLoop() {
        drainTask?.cancel()
        drainTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.lastDrainAt = nowMs()
                await self.drainAndRefresh()
                // in steps, so a shorter period (the app back in front) applies soon
                while !Task.isCancelled, let at = self.lastDrainAt, nowMs() - at < self.uploadEveryMs() {
                    await sleepMs(min(5000, self.uploadEveryMs() - (nowMs() - at)))
                }
            }
        }
    }

    func drainAndRefresh() async {
        // the 12-hour limit needs no 5-second precision
        if nowMs() - lastPruneAt >= 60_000 { lastPruneAt = nowMs(); pruneQueue() }
        do { _ = try await drainSerial.run() } catch { dbg("publish error (kept buffered): \(error)", .no) }
        await refreshCounters()
    }

    /// One serialised pass (DrainSerializer): overlapping passes once published the same
    /// rows twice.
    func drainPass() async throws -> Int {
        // The failure counts live across passes; DrainSerializer keeps passes one at a
        // time, so the local copy written back after the pass cannot race another one.
        // Still held for this companion, as the last pass found: do not read and parse the
        // whole queue again every 5 s of the drive only to send nothing.
        if lastDrainHeld, heldFor == companionPubkey, account?.shouldHold(companionPubkey) ?? false,
           publisher?.connected() ?? false, ((try? queue.count()) ?? 0) > 0 { return 0 }
        var failures = pubFailures
        defer { pubFailures = failures }
        let r = try await Drain.drainOnce(queue: queue, publisher: publisher, pubkey: companionPubkey, name: companionName,
                                          failures: &failures, log: { [weak self] m, l in self?.dbg(m, l) },
                                          hold: { [weak self] pk in self?.account?.shouldHold(pk) ?? false })
        if r.stopped != .link {
            lastDrainHeld = r.stopped == .held
            heldFor = companionPubkey
            if lastDrainHeld != holdLogged {
                holdLogged = lastDrainHeld
                dbg(lastDrainHeld
                    ? "uploads held — this CoreScope only accepts data from companions linked to an account; the queue keeps everything until this one is linked"
                    : "uploads released — this companion is linked", lastDrainHeld ? .no : .ok)
                renderAccount()
            }
            if r.waiting != waitingLogged {
                waitingLogged = r.waiting
                if r.waiting > 0 { dbg("\(r.waiting) queued record(s) belong to another companion, kept until that one is connected again", .no) }
            }
        }
        if r.committed > 0 {
            nerd.publishedTotal += r.committed
            lastUploadAt = nowMs()
            dbg("published \(r.committed) record(s)" + (r.stopped == .link ? " before the link dropped — rest kept" : ""), .ok)
        }
        return r.committed
    }

    /// "Push pending now": reports queue depth separately from link health and runs the
    /// repair that matches the fault (Uplink.pushOutcome decides both).
    func pushNow() async {
        let pending = (try? queue.count()) ?? 0
        let up = currentUplink()
        var published = 0
        if up == .ok { published = (try? await drainSerial.run()) ?? 0 }
        let o = Uplink.pushOutcome(uplink: up, pending: pending, published: published, held: lastDrainHeld)
        dbg(up == .noConfig ? "no MQTT broker set — \(pending) record(s) buffered; enter one under Settings" : o.message, o.level)
        if o.reloadConfig {
            if await retryConfig() { await drainAndRefresh() }
        } else if o.reconnect {
            if let p = publisher {
                if !p.reconnect() { dbg("a connection attempt is already under way — not starting a second one", .st) }
            } else if Self.brokerWanted(session: connected, linkUp: bleLinkUp(), hasConfig: config != nil) {
                _ = await startPublisher()
            }
        }
        await refreshCounters()
        renderUplinkChip()
    }

    // MARK: CoreScope account (Account.swift does the work)

    func initAccount() async {
        guard account == nil, let cfg = config, !cfg.corescopeUrl.isEmpty else { renderAccount(); return }
        account = Account(baseUrl: cfg.corescopeUrl, http: http, storage: store,
                          log: { [weak self] m, l in self?.dbg(m, l) },
                          onChange: { [weak self] in self?.renderAccount() },
                          onRetry: { [weak self] what in
                              guard let self else { return }
                              if what == .discover { Task { await self.discoverAccount() } } else { self.linkCurrentCompanion() }
                          })
        renderAccount()
        await discoverAccount()
    }

    /// A fresh Account for the saved CoreScope: picks up a login made in the setup.
    func reloadAccount() async {
        account?.cancelTimers()
        account = nil
        accountModel = nil
        await initAccount()
    }

    func discoverAccount() async {
        guard let a = account else { return }
        _ = await a.discover()
        if a.enabled && a.loggedIn {
            do { _ = try await a.refreshCompanions() } catch { dbg("account: companions list not refreshed (\(error))", .no) }
        }
        renderAccount()
        linkCurrentCompanion()
    }

    func renderAccount() {
        guard let a = account else { update(\.accountModel, nil); return }
        let pk = connected ? companionPubkey : ""
        var v = AccountView.view(enabled: a.enabled, loggedIn: a.loggedIn, displayName: a.displayName, companions: a.companions,
                                 connectedPubkey: pk, link: a.linkState, holding: !pk.isEmpty && a.shouldHold(pk), pending: pendingCount)
        localizeAccount(&v, a, pk)
        update(\.accountModel, v.visible ? v : nil)
    }

    /// The companion signs a link challenge. A link that is down, drops mid-exchange or
    /// now belongs to another companion is transient: Account retries later, and one
    /// companion never signs another's challenge.
    func signOnCompanion(_ bytes: Bytes, _ pubkey: String) async throws -> Bytes {
        let isTarget = { self.companionPubkey.lowercased() == pubkey }
        guard bleLinkUp() else { throw AccountSupport.transientError("the companion link is down") }
        guard isTarget() else { throw AccountSupport.transientError("another companion is connected now") }
        try await acquireRadio()
        defer { releaseRadio() }
        let epoch = bleEpoch
        do {
            guard bleLinkUp() else { throw AccountSupport.transientError("the companion link is down") }
            guard isTarget(), let t = transport else { throw AccountSupport.transientError("another companion is connected now") }
            return try await CompanionSign.signWithCompanion(t, data: bytes)
        } catch {
            throw AccountSupport.signFailure(error, linkUp: bleLinkUp(), linkChanged: bleEpoch != epoch)
        }
    }

    func linkCurrentCompanion(force: Bool = false) {
        guard let a = account, a.enabled, a.loggedIn, connected, !companionPubkey.isEmpty else { return }
        let pk = companionPubkey, nm = companionName
        Task { [weak self] in
            let outcome = await a.link(pubkey: pk, name: nm, sign: { [weak self] b, p in
                guard let self else { throw AccountSupport.transientError("app closed") }
                return try await self.signOnCompanion(b, p)
            }, force: force)
            if outcome == .linked { await self?.drainAndRefresh() }
        }
    }

    func login(email: String, password: String) async -> Bool {
        guard let a = account else { return false }
        loginBusy = true
        acctMsg = ""
        defer { loginBusy = false; renderAccount() }
        let r = await a.login(email: email, password: password, deviceName: AccountSupport.deviceName())
        if r.ok { linkCurrentCompanion(); return true }
        acctMsg = localizedLoginMessage(r.message)
        return false
    }

    /// AccountView's texts (English, golden-tested against accountview.js) in the user's
    /// language, by the same rules.
    func localizeAccount(_ v: inout AccountViewModel, _ a: Account, _ pk: String) {
        if v.mode == .in { v.who = tr("acct.who.fmt", a.displayName.isEmpty ? tr("acct.noDisplayName") : a.displayName) }
        let link = a.linkState
        let current = !pk.isEmpty && link.pubkey == pk ? link : nil
        let name = current.map { $0.name.isEmpty ? String($0.pubkey.prefix(12)) + "…" : $0.name } ?? ""
        if !v.linkText.isEmpty, let c = current {
            switch c.status {
            case .linked: v.linkText = tr("link.linked.fmt", name)
            case .working: v.linkText = tr("link.working.fmt", name)
            case .waiting: v.linkText = tr("link.waiting.fmt", name)
            case .unsupported: v.linkText = tr("link.unsupported")
            case .failed: v.linkText = tr("link.failed.fmt", c.reason)
            default: break
            }
        }
        if !v.holdText.isEmpty {
            if !a.loggedIn { v.holdText = tr("hold.login.fmt", pendingCount) }
            else if let c = current, c.status == .failed || c.status == .unsupported { v.holdText = tr("hold.notLinked.fmt", pendingCount) }
            else { v.holdText = tr("hold.linking.fmt", name.isEmpty ? tr("acct.thisCompanion") : name, pendingCount) }
        }
    }

    /// Account.login's fixed messages in the user's language; a CoreScope error text is
    /// shown as CoreScope wrote it.
    func localizedLoginMessage(_ m: String) -> String {
        if m.hasPrefix("CoreScope is unreachable ("), m.hasSuffix(")") {
            return tr("login.unreachable.fmt", String(m.dropFirst("CoreScope is unreachable (".count).dropLast()))
        }
        if m.hasPrefix("Try again in "), let n = Int(m.dropFirst("Try again in ".count).prefix { $0.isNumber }) { return tr("login.retryIn.fmt", n) }
        if m == "Too many attempts. Try again later." { return tr("login.tooMany") }
        if m.hasPrefix("Login failed (HTTP "), let n = Int(m.dropFirst("Login failed (HTTP ".count).prefix { $0.isNumber }) { return tr("login.failed.fmt", n) }
        return m
    }

    func logout() {
        account?.logout()
        acctMsg = ""
        renderAccount()
    }

    // MARK: Debug log export

    /// The header is built at share time so it can never roll out of the ring buffer.
    func buildShareText() -> String {
        let lines = logLines.map(\.text)
        let rg = regions, na = nameAsks
        func lr(_ r: SignalRange) -> LogSignalRange {
            LogSignalRange(n: r.n, rssiMin: r.rssiMin, rssiMax: r.rssiMax, snrMin: r.snrMin, snrMax: r.snrMax)
        }
        var asks = Uplink.LogAsks()
        asks.heard = rg.heard; asks.seen = rg.targets.count; asks.asks = rg.asks; asks.replies = rg.replies
        asks.answered = rg.answered.count; asks.queue = rg.queue.count; asks.outstanding = rg.outstanding.count
        asks.flooded = rg.flooded; asks.refused = rg.refused; asks.unmatched = rg.unmatched; asks.dropped = rg.dropped
        asks.capped = rg.capped; asks.bonus = rg.bonus
        asks.sigAnswered = lr(rg.sigAnswered); asks.sigSilent = lr(rg.sigSilent)
        var nm = Uplink.LogNames()
        nm.wanted = na.wanted.count; nm.named = na.named.count; nm.asks = na.asks; nm.replies = na.replies
        nm.dropped = na.dropped; nm.flooded = na.flooded
        let info = LogHeaderInfo(
            version: version + " (iOS build " + build + ")", nowISO: isoString(nowMs()), config: config, fwVer: fwVer,
            regionsSupported: rg.supported, companionName: companionName, companionPubkey: companionPubkey,
            uplink: currentUplink().rawValue, pending: pendingCount, lineCount: lines.count, lineCap: Self.logLineCap,
            pathResolve: Uplink.LogPathResolve(attempted: pathResolve.count, resolved: pathResolve.values.filter { $0 }.count),
            asks: asks, names: nm, ping: Uplink.LogPing(status: ping.status, sent: ping.sent, echoed: ping.echoed, failed: ping.failed))
        let header = Uplink.buildLogHeader(info, title: "HexHound diagnostics")
        let text = header + diagnosticsBlock() + "--- log, newest first ---\n" + (lines.isEmpty ? "(empty log)" : lines.joined(separator: "\n"))
        // Last, over everything: no password or token may leave the phone in a report.
        return Diagnostics.redact(text, secrets: diagnosticsSecrets())
    }
}
