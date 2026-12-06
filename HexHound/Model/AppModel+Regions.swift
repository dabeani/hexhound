// Discover sweep (inbound: who can I hear?) and region discovery + node names
// (outbound: what does a repeater claim to forward, what is it called?) — app.js
// sections "Discover", "Region discovery", "Contact-path override". The rules live in
// RegionSched / AskNext / ContactPath (HexHoundKit); this is the BLE round and the log.
import HexHoundKit
import Foundation

extension AppModel {
    // Zero-hop CONTROL/DISCOVER_REQ (CMD_SEND_CONTROL_DATA). Every node in direct range
    // replies with its pubkey; zero-hop, so only local airtime.
    static let cmdSendControlData: UInt8 = 0x37
    static let ctrlNodeDiscoverReq: UInt8 = 0x80
    /// Responders send an 8-byte prefix instead of the full key — dropped when nodeNames
    /// is on, because a name can only be asked of a full pubkey.
    static let discoverPrefixOnly: UInt8 = 0x01
    static let discoverFilterAll: UInt8 = 0xff
    static let regionAckTimeoutMs = 4000.0
    /// Fallback hold of a contact forced to zero-hop when its repeater does not answer.
    static let overrideHoldMs = 20000.0
    static let getContactTimeoutMs = 4000.0
    static let contactWriteTimeoutMs = 4000.0
    /// The longest a region round holds the radio, plus margin.
    static let radioWaitMs = 30000.0

    // MARK: Discover sweep

    @discardableResult
    func sendNodeDiscover(manual: Bool = false) -> Bool {
        guard let t = transport, connected else { return false }
        let flags = ConfigLoader.featureEnabled(config, .nodeNames) ? 0 : Self.discoverPrefixOnly
        let tag = SecureRandom.bytes(4)
        let frame: Bytes = [Self.cmdSendControlData, Self.ctrlNodeDiscoverReq | flags, Self.discoverFilterAll] + tag
        // Replies echo the tag: only those carry how well a repeater hears US.
        // The place re-anchors the distance trigger: automatic and tapped sweeps share one clock.
        discover.noteSent(tag: DiscoverPlan.tag(tag), at: nowMs(), manual: manual,
                          place: currentFix().map { LatLon(lat: $0.lat, lon: $0.lon) })
        lastFireAt = nowMs()
        Task {
            do { try await t.send(frame) } catch { dbg("discover send failed: \(error)", .no) }
        }
        return true
    }

    func fireDiscover(_ movedM: Int) {
        if sendNodeDiscover() { dbg("discover → zero-hop node-discover req (all types) after \(movedM) m", .tx) }
    }

    // MARK: Region discovery

    func asksOn(_ cfg: Config?) -> Bool {
        ConfigLoader.featureEnabled(cfg, .regionDiscovery) || ConfigLoader.featureEnabled(cfg, .nodeNames)
    }

    func askCtx() -> AskNext.AskCtx {
        AskNext.AskCtx(regionsOn: ConfigLoader.featureEnabled(config, .regionDiscovery),
                       namesOn: ConfigLoader.featureEnabled(config, .nodeNames),
                       regionsAnswered: regions.answered, nameWanted: nameAsks.wanted, named: nameAsks.named)
    }

    /// Every reception that identifies a repeater lands here; enqueue decides.
    func noteRepeaterHeard(_ target: String, snr: Double?, rssi: Int?) {
        guard transport != nil else { return }
        if !asksOn(config) || !regions.supported { noteRegionInert(); return }
        regions.heard += 1
        // The signal that matters is the one the ask goes out on, so the latest wins.
        regions.lastSignal[target] = (snr, rssi)
        checkName(target)
        queueAsk(target, snr: snr)
    }

    /// Looks a repeater up in CoreScope once per session; only a positive "known, no
    /// name" makes it wanted. A failed lookup is forgotten so the next reception retries.
    func checkName(_ target: String) {
        guard ConfigLoader.featureEnabled(config, .nodeNames), !nameAsks.checked.contains(target) else { return }
        nameAsks.checked.insert(target)
        Task {
            let missing = await names.nameMissing(target)
            guard let missing else { nameAsks.checked.remove(target); return }
            guard missing else { return }
            nameAsks.wanted.insert(target)
            dbg("names: CoreScope has no name for " + short(target) + " — will ask the repeater", .st)
            if transport != nil { queueAsk(target, snr: regions.lastSignal[target]?.snr ?? nil) }
        }
    }

    func queueAsk(_ target: String, snr: Double?) {
        guard let cfg = config else { return }
        let ctx = askCtx()
        // Work on local copies: two `inout` references into `regions` at once is an
        // exclusivity violation Swift traps on at runtime (the first field crash).
        var q = regions.queue
        var targets = regions.targets
        defer { regions.queue = q; regions.targets = targets }
        let verdict = RegionSched.enqueue(&q, target, answered: AskNext.settled(ctx), targets: &targets, now: nowMs(),
                                          opts: SchedOpts(targetGapMs: cfg.regionTargetGapSec * 1000, maxAsks: cfg.regionMaxAsks,
                                                                      forgetMs: cfg.regionForgetMin * 60000, bonusSnrDb: cfg.regionBonusSnrDb),
                                          snr: snr)
        switch verdict {
        case .queuedNow: regions.queued += 1
        case .capped: regions.capped += 1
        case .bonus:
            regions.queued += 1
            regions.bonus += 1
            dbg("regions: heard " + short(target) + " at snr " + js(snr) + ", well above the "
                + js(targets[target]?.bestAskSnr) + " its asks went out on — one more ask", .st)
        default: break
        }
    }

    /// Drains the queue and retires requests too old to be answered; driven by the 1 s
    /// tick. The asking itself is triggered by receptions, never by a clock.
    func regionTick(_ now: Millis) {
        for rec in RegionSched.pruneOutstanding(&regions.outstanding, now: now) {
            regions.dropped += 1
            RegionSched.noteSignal(&regions.sigSilent, snr: rec.snr, rssi: rec.rssi)
        }
        nameAsks.dropped += RegionSched.pruneOutstanding(&nameAsks.outstanding, now: now).count
        guard let cfg = config,
              RegionSched.dueToSend(regions.queue, now: now, lastSentAt: regions.lastSentAt, busy: regions.busy, askGapMs: cfg.regionAskGapSec * 1000),
              let target = takeNextTarget() else { return }
        Task { await askRepeater(target) }
    }

    /// takeNext with the settled-set built BEFORE the queue is borrowed `inout`.
    func takeNextTarget() -> String? {
        let settled = AskNext.settled(askCtx())
        return RegionSched.takeNext(&regions.queue, answered: settled)
    }

    /// settle with the ask context built before the queue is borrowed `inout`.
    func settleTarget(_ target: String) {
        let ctx = askCtx()
        AskNext.settle(&regions.queue, ctx, target)
    }

    enum AckOutcome { case sent(SentAck), refused }

    /// Sends one request and resolves with the companion's RESP_CODE_SENT ack (its tag),
    /// its refusal, or nil when the write failed or nothing came back. An ask whose tag
    /// was never captured cannot be attributed and is not counted.
    func sendAndReadTag(_ frame: Bytes) async -> AckOutcome? {
        guard let t = transport else { return nil }
        do {
            return try await Exchange.run(t, frame, timeoutMs: Self.regionAckTimeoutMs, judge: { b -> Verdict<AckOutcomeBox> in
                if let a = RegionReq.parseSentAck(b) { return .value(AckOutcomeBox(.sent(a))) }
                if RegionReq.parseSendRefusal(b) { return .value(AckOutcomeBox(.refused)) }
                return .ignore
            }, onTimeout: { TimeoutError("no ack") }).outcome
        } catch is TimeoutError {
            return nil
        } catch {
            dbg("regions: ask never left the phone (\(error))", .no)
            return nil
        }
    }

    /// One whole round: contact-path override if needed, the request, its ack, the
    /// restore. `busy` covers all of it so two rounds never interleave contact writes.
    func askRepeater(_ target: String) async {
        guard let kind = AskNext.nextAskKind(askCtx(), target) else { return }
        let isOwner = kind == .owner
        let label = isOwner ? "names" : "regions"
        regions.busy = true
        regions.lastSentAt = nowMs()
        let sig = regions.lastSignal[target] ?? (nil, nil)
        let sentAt = regions.lastSentAt!
        RegionSched.markAsked(&regions.targets, target, sentAt, snr: sig.snr)
        var overrode = false
        defer {
            regions.overrideRaw = nil
            regions.busy = false
        }
        do {
            let frame = isOwner ? try RegionReq.buildOwnerRequest(target) : try RegionReq.buildRegionsRequest(target)
            let contact = await getContact(target)
            if ContactPath.needsPathOverride(contact), case .found(_, let raw)? = contact {
                store.setItem(ContactPath.restoreStorageKey, ContactPath.encodePendingRestore(self: companionPubkey, target: target, raw: raw))
                let ok = await writeContact(ContactPath.buildOverrideFrame(raw))
                if !ok { dbg("regions: path override for " + short(target) + " did not ack — asking anyway", .no) }
                overrode = true
                regions.overrideRaw = raw
            }
            let ack = await sendAndReadTag(frame)
            switch ack {
            case nil:
                dbg(label + ": no send-ack for " + short(target) + " — ask not counted", .no)
            case .refused?:
                if isOwner { nameAsks.refused += 1 } else { regions.refused += 1 }
                dbg(label + ": companion refused the ask to " + short(target) + " (table full: contact list full"
                    + " and this repeater is not a contact, fixed in companion firmware v1.17) — ask not counted", .no)
            case .sent(let a)?:
                if a.isFlood {
                    // A repeater ignores a flooded request: "no reply can come", not "not yet".
                    if isOwner { nameAsks.flooded += 1 } else { regions.flooded += 1 }
                    dbg(label + ": " + short(target) + " went out over FLOOD — repeaters only answer DIRECT", .no)
                } else {
                    if isOwner {
                        nameAsks.asks += 1
                        RegionSched.registerOutstanding(&nameAsks.outstanding, tag: a.tag, target: target, now: nowMs(), snr: sig.snr, rssi: sig.rssi)
                    } else {
                        regions.asks += 1
                        RegionSched.registerOutstanding(&regions.outstanding, tag: a.tag, target: target, now: nowMs(), snr: sig.snr, rssi: sig.rssi)
                    }
                    dbg(label + " → asked " + short(target) + " on snr " + js(sig.snr) + " / rssi " + js(sig.rssi)
                        + " (attempt \(regions.targets[target]?.attempts ?? 0) of " + js(config?.regionMaxAsks)
                        + " this encounter, queue \(regions.queue.count), outstanding \(regions.outstanding.count))", .tx)
                }
            }
            if overrode {
                let done = isOwner ? nameAsks.named[target] != nil : regions.answered.contains(target)
                let ended: HoldEnd = done ? .reply : await replyWaiters.hold(target, timeoutMs: Self.overrideHoldMs)
                let why = ended == .reply ? "reply in, hold ended early" : "no reply in \(Int(Self.overrideHoldMs / 1000))s"
                if let raw = regions.overrideRaw, await writeContact(ContactPath.buildRestoreFrame(raw)) {
                    clearPendingRestore(target)
                    dbg("regions: restored " + short(target) + "’s original path (" + why + ")", .st)
                } else {
                    dbg("regions: restore for " + short(target) + " did not ack — will retry on next connect", .no)
                }
            }
        } catch {
            dbg("regions: ask to " + short(target) + " failed: \(error)", .no)
        }
    }

    // MARK: Contact-path override (ContactPath has the frame layout + decision)

    /// Reads one contact by pubkey; nil on timeout or failure, treated as "not a contact".
    func getContact(_ pubkeyHex: String) async -> ContactReply? {
        guard let t = transport else { return nil }
        guard let frame = try? ContactPath.buildGetContactByKey(pubkeyHex) else { return nil }
        let r: ContactReply? = await Exchange.reply(t, frame, timeoutMs: Self.getContactTimeoutMs) { b in
            guard let parsed = ContactPath.parseContactReply(b) else { return nil }
            if case .found(_, let raw) = parsed, Hex.encode(raw.sliced(1, 33)) != pubkeyHex { return nil } // another contact's reply
            return parsed
        }
        if r == nil { dbg("regions: contact lookup timed out for " + short(pubkeyHex) + " — asking without the path check", .no) }
        return r
    }

    /// CMD_ADD_UPDATE_CONTACT and its OK/ERR (no correlator; one such command in flight).
    func writeContact(_ frame: Bytes) async -> Bool {
        let r = await Exchange.replyCode(transport, frame, codes: [ContactPath.respCodeOk, ContactPath.respCodeErr], timeoutMs: Self.contactWriteTimeoutMs)
        return r?.first == ContactPath.respCodeOk
    }

    /// Once per connect, before any ask: a contact left zero-hop by a crash or a BLE drop
    /// between override and restore is put back — only on the SAME companion.
    func maybeReplayPendingRestore() async {
        guard let stored = store.getItem(ContactPath.restoreStorageKey) else { return }
        guard let rec = ContactPath.decodePendingRestore(stored) else { store.removeItem(ContactPath.restoreStorageKey); return }
        guard rec.selfPubkey == companionPubkey else { return }
        dbg("regions: replaying a pending contact-path restore for " + short(rec.target) + " left over from a previous session", .st)
        if await writeContact(ContactPath.buildRestoreFrame(rec.raw)) {
            store.removeItem(ContactPath.restoreStorageKey)
            dbg("regions: pending restore replayed OK", .ok)
        } else {
            dbg("regions: pending restore did not ack — will retry next connect", .no)
        }
    }

    func clearPendingRestore(_ target: String) {
        if let rec = ContactPath.decodePendingRestore(store.getItem(ContactPath.restoreStorageKey)),
           rec.selfPubkey == companionPubkey, rec.target == target {
            store.removeItem(ContactPath.restoreStorageKey)
        }
    }

    // MARK: Replies

    /// ANON_REQ replies, attributed by the tag they echo — never by "something is
    /// outstanding". An owner reply has the regions layout; the tag decides which it is.
    func onRegionsFrame(_ bytes: Bytes) {
        if let owner = RegionReq.parseOwnerResponse(bytes), nameAsks.outstanding[owner.tag] != nil {
            onOwnerReply(owner)
            return
        }
        guard let parsed = RegionReq.parseRegionsResponse(bytes) else { return }
        guard let hit = RegionSched.matchOutstanding(&regions.outstanding, parsed) else {
            regions.unmatched += 1
            dbg("regions ← reply tag \(parsed.tag) matches no outstanding ask — dropped, not attributed", .no)
            return
        }
        regions.replies += 1
        RegionSched.noteSignal(&regions.sigAnswered, snr: hit.snr, rssi: hit.rssi)
        regions.answered.insert(hit.target)
        settleTarget(hit.target)
        replyWaiters.release(hit.target)
        noteRegionsAnswer(hit.target, hit.regions, hit.truncated)
        enqueue(JSONObject([
            ("kind", "regions"), ("at", .string(isoString(nowMs()))), ("target", .string(hit.target)),
            ("regions", .strings(hit.regions)), ("truncated", .bool(hit.truncated)), ("repeater_clock", .num(hit.repeaterClock)),
            ("rx_pubkey", .string(companionPubkey)),
        ]))
        dbg("regions ← " + short(hit.target) + " declares: " + (hit.regions.isEmpty ? "(none)" : hit.regions.joined(separator: ","))
            + " — asked on snr " + js(hit.snr) + " / rssi " + js(hit.rssi)
            + " (\(regions.replies) of \(regions.asks) asks answered)", .ok)
    }

    /// A repeater's own name: in the session, on screen and on /names with where it was
    /// heard from. An empty name still settles the ask but is not published.
    func onOwnerReply(_ owner: OwnerReply) {
        guard let req = nameAsks.outstanding.removeValue(forKey: owner.tag) else { return }
        nameAsks.replies += 1
        let target = req.target
        nameAsks.named[target] = owner.name
        settleTarget(target)
        replyWaiters.release(target)
        if owner.name.isEmpty { dbg("names ← " + short(target) + " answered with an empty name", .no); return }
        names.rememberName(target, owner.name)
        for i in recent.indices where Recent.sameNode(recent[i].key, target) { recent[i].name = owner.name }
        for i in regions.answers.indices where regions.answers[i].target == target { regions.answers[i].name = owner.name }
        renderRegionsCard()
        var rec = JSONObject([
            ("kind", "names"), ("at", .string(isoString(nowMs()))), ("target", .string(target)), ("name", .string(owner.name)),
            ("repeater_clock", .num(owner.repeaterClock)), ("rx_pubkey", .string(companionPubkey)),
        ])
        if let f = currentFix() { rec["lat"] = .num(f.lat); rec["lon"] = .num(f.lon); rec["acc_m"] = .num(f.accM) }
        enqueue(rec)
        dbg("names ← " + short(target) + " is \"" + owner.name + "\" — asked on snr " + js(req.snr) + " / rssi " + js(req.rssi)
            + " (\(nameAsks.replies) of \(nameAsks.asks) asks answered)", .ok)
    }

    func noteRegionsAnswer(_ target: String, _ list: [String], _ truncated: Bool) {
        regions.answers.append(RegionAnswer(target: target, regions: list, truncated: truncated, at: nowMs(), name: nil))
        if regions.answers.count > Self.regionsAnswersMax { regions.answers.removeFirst() }
        renderRegionsCard()
        Task {
            let nm = await names.resolveName(target)
            for i in regions.answers.indices where regions.answers[i].target == target && regions.answers[i].name == nil { regions.answers[i].name = nm }
            renderRegionsCard()
        }
    }

    func renderRegionsCard() { regionRows = RegionsView.rows(regions.answers) }

    // MARK: Radio ownership (sign exchange, ping, channel reads)

    /// Waits for a running region round, then holds `busy` (no new round) and `signing`
    /// (discover sweep and RF sampler stand down): OK/ERR replies carry no correlator.
    func acquireRadio() async throws {
        let deadline = nowMs() + Self.radioWaitMs
        while regions.busy {
            if nowMs() > deadline { throw AccountSupport.transientError("the radio stayed busy with region discovery") }
            await sleepMs(250)
        }
        regions.busy = true
        signing = true
    }

    func releaseRadio() {
        signing = false
        regions.busy = false
    }

    // MARK: Settings lines

    /// The single writer of the region-discovery line on Settings.
    func applyConfigToSettings() {
        fullRfLogInfo = ConfigLoader.featureEnabled(config, .fullRfLog)
        if !ConfigLoader.featureEnabled(config, .rfSampler) { rfSamplerInfo = nil } else if rfSamplerInfo == nil { rfSamplerInfo = "" }
        guard ConfigLoader.featureEnabled(config, .regionDiscovery) else { regionsInfo = nil; return }
        if fwVer == nil && !connected { regionsInfo = tr("regions.onPending"); return }
        // Same gates as Uplink.regionInertReason (English, for the log), localized.
        let why: String?
        if config == nil { why = tr("regions.why.noConfig") }
        else if config?.regionDiscovery != true { why = tr("regions.why.disabled") }
        else if regions.supported { why = nil }
        else if let v = fwVer { why = tr("regions.why.fwOld.fmt", v, Uplink.regionDiscoveryMinFw) }
        else { why = tr("regions.why.fwUnknown") }
        regionsInfo = why.map { tr("regions.off.fmt", $0) } ?? tr("regions.on")
    }

    /// Says ONCE whether region discovery can transmit, and if not, which gate holds it.
    func noteRegionInert() {
        let why = Uplink.regionInertReason(config: config, supported: regions.supported, fwVer: fwVer)
        let key = why ?? "active"
        if key == lastRegionInertLogged { return }
        lastRegionInertLogged = key
        dbg(why.map { "regions: inert — " + $0 } ?? "regions: active — will ask repeaters as they are heard", why == nil ? .ok : .no)
    }
}

/// Sendable wrapper so an ack outcome can cross Exchange.run.
struct AckOutcomeBox: Sendable {
    let outcome: AppModel.AckOutcome
    init(_ o: AppModel.AckOutcome) { outcome = o }
}

extension AppModel.AckOutcome: @unchecked Sendable {}
