// The capture path and the Home monitor (app.js processFrame, noteHeard, renderers).
//
// DATA-INTEGRITY INVARIANT (AGENTS.md, do not weaken): only what the companion heard
// itself and directly is recorded — MeshPacket.deriveHeardKey decides, nothing here
// second-guesses it.
import HexHoundKit
import Foundation
import UIKit

extension AppModel {
    // MARK: Queue

    /// Stamps a record with the companion connected now (Drain.stampRecord), so a backlog
    /// is only ever published while the companion that captured it is connected.
    func enqueue(_ rec: JSONObject) {
        // No MQTT broker: coverage mapping is off, nothing is kept for CoreScope.
        guard config != nil else {
            if !mappingOffLogged { mappingOffLogged = true; dbg("no MQTT broker set: coverage mapping is off, receptions are not recorded for CoreScope", .no) }
            return
        }
        do { try queue.add(Drain.stampRecord(rec, pubkey: companionPubkey, name: companionName)) }
        catch { dbg("queue failed: \(error)", .no) }
    }

    // MARK: processFrame

    func processFrame(_ bytes: Bytes) {
        if let t = MultiSF.parseTag(bytes) { sfTag = t; return }
        guard case .rxLog(let snr, let rssi, let raw)? = Frames.parse(bytes) else { return }
        // The SF it came in on, when the radio says so, and whether that SF is to be uploaded.
        // Only the upload is held back: lists, counters, map and sound show all that is heard.
        let sf = sfTag.flatMap { $0.matches(raw) ? $0.sf : nil }
        sfTag = nil
        let upload = multiSF?.uploads(sf, settings.mqttSF) ?? true
        // A radio that reports its SFs sent this one without a note: its notes are off (they
        // stop when the link drops). Ask for them again, at most every 30 s.
        if sf == nil, multiSF?.heard != nil, nowMs() - sfAskedAt > 30_000 { Task { await askMultiSF() } }
        let rawHex = Hex.encode(raw)
        let sig = " snr=" + js(snr) + " rssi=\(rssi)" + (sf.map { " sf=\($0)" } ?? "") + (upload ? "" : sf == nil ? " (SF not known, not uploaded)" : " (SF not uploaded)")
        if verbose { dbg("0x88 raw=" + rawHex + sig, .st) }
        let pkt = MeshPacket.parse(raw)
        let now = nowMs()
        if msgNotify, let p = pkt, p.payloadType == MeshPacket.payloadTypeGrpTxt || p.payloadType == MeshPacket.payloadTypeGrpData {
            noteChannelRx(raw, now)
        }
        if ping.window != nil, let p = pkt, p.payloadType == MeshPacket.payloadTypeGrpTxt, !p.hops.isEmpty {
            notePingEcho(raw: raw, snr: snr, rssi: rssi)
        }
        // An advert's Ed25519 signature is the only proof its pubkey belongs to a node
        // that exists. With verifyAdverts on, a failed check drops the identity and the
        // reception falls through to the non-attributed path, where the measurement is
        // still recorded.
        // Adverts as an observer (opt-in): every advert heard while connected, parked or not,
        // with or without a fix; it does not touch the coverage counters or the map.
        if upload, connected, let cfg = config, cfg.observerActive, Observer.isAdvert(pkt) {
            enqueue(Observer.advertRecord(rawHex: rawHex, snr: snr, rssi: rssi, fix: currentFix(),
                                          region: cfg.observerRegion, nowISO: isoString(nowMs())))
            observerSent += 1
        }
        let claimed = MeshPacket.deriveHeardKey("rx", pkt)
        let hk = AdvertVerify.heardKeyAfterVerify(claimed, pkt, enabled: ConfigLoader.featureEnabled(config, .verifyAdverts))
        nerdNoteFrame(raw: raw, rawHex: rawHex, pkt: pkt, snr: snr, rssi: rssi, hk: hk)
        if let c = claimed, hk == nil { dbg("advert " + String(c.heardKey.prefix(8)) + "… failed its signature check, identity dropped", .no) }

        guard let hk else {
            let lastHop = pkt?.hops.last
            let logged = ConfigLoader.featureEnabled(config, .fullRfLog)
            let suffix = logged ? ", logged" : ", skipped"
            if let lh = lastHop, let p = pkt, !MeshPacket.isFloodRoute(p.routeType) { _ = lh; dbg("direct route — transmitter not in path" + suffix, .st) }
            else if let lh = lastHop, lh.count == 2 { dbg("1-byte path-hash (" + lh + ") — seen" + suffix, .st) }
            else if verbose { dbg("not attributable (tx / no advert)" + suffix + sig, .no) }
            // fullRfLog: not coverage, so counters, meter, heard list, beeper and map do
            // not move. The idle gate DOES apply: a parked phone queues no RF-log rows.
            guard logged else { return }
            let rfFix = currentFix()
            var rfCapture = false
            if let f = rfFix {
                let d = Motion.captureDecision(motion, f, nowMs())
                motion = d.motion
                setPaused(d.motion.paused)
                rfCapture = d.capture
            }
            guard upload, let rec = Capture.buildRfLogRecord(hk: nil, fullRfLog: logged, rawHex: rawHex, snr: snr, rssi: rssi,
                                                     fix: rfFix, captureAllowed: rfCapture, nowISO: isoString(nowMs())) else { return }
            rfLogged += 1
            enqueue(rec)
            renderCounters()
            return
        }

        if hk.src == .discover, let p = pkt { noteDiscoverReply(key: hk.heardKey, pkt: p, snr: snr) }
        // A node that puts its position in its advert: the radar places it exactly.
        if hk.src == .advert, let loc = RadarGeo.advertLocation(pkt) { nodePos[hk.heardKey] = loc }
        // Organic traffic (not our own discover reply) means an active area: back off.
        if Monitor.isOrganicHeard(hk) { lastHeardAt = nowMs() }

        // Region-discovery / name candidates (see app.js for the full reasoning):
        //  - a 0-hop repeater advert carries the full pubkey a request must address;
        //  - a discover reply from a repeater carries a prefix, resolved first;
        //  - a FLOOD path[last] is a one-hop neighbour that retransmitted, resolved first.
        let asks = asksOn(config)
        if asks, hk.src == .advert, pkt?.advertType == MeshPacket.advTypeRepeater, pkt?.advertTs != nil {
            noteRepeaterHeard(hk.heardKey, snr: snr, rssi: rssi)
        }
        if asks, hk.src == .discover, pkt?.discoverType == MeshPacket.advTypeRepeater {
            let key = hk.heardKey
            Task {
                let pk = await names.resolvePubkey(key)
                if !pk.isEmpty { noteRepeaterHeard(pk, snr: snr, rssi: rssi) }
            }
        }
        if asks, hk.src == .rxlog {
            let key = hk.heardKey
            Task {
                let pk = await names.resolvePubkey(key)
                pathResolve[key] = !pk.isEmpty
                if !pk.isEmpty { noteRepeaterHeard(pk, snr: snr, rssi: rssi) }
            }
        }

        noteHeard(hk.heardKey, hk.heardKeyLen, snr: snr, rssi: rssi, src: hk.src) // listed even without a fix
        ping.heard[hk.heardKey.lowercased()] = nowMs()
        rxTotal += 1
        rxTimes.append(nowMs())
        let newNode = Recent.addNodeKey(&nodeKeys, hk.heardKey)   // a node new this session
        lastHeard = (hk.heardKey, snr, nowMs())
        noteSnr(snr)
        renderCounters()
        renderLastHeard()

        guard let fix = currentFix() else {
            let stale = gps.latest() != nil
            if stale { bgSpell?.skipped += 1 }
            dbg("heard " + hk.heardKey + " (" + hk.src.rawValue + ")" + sig
                + (stale ? " — GPS fix too old, not queued" : " — no GPS, not queued"), .no)
            buzz(newNode: newNode, nodeName: nodeLabel(hk.heardKey))
            return
        }
        // Wake-on-packet: a reception advances the idle gate too.
        let dec = Motion.captureDecision(motion, fix, nowMs())
        motion = dec.motion
        setPaused(dec.motion.paused)
        if !dec.capture {
            dbg("heard " + hk.heardKey + " (" + hk.src.rawValue + ")" + sig + " — stationary, not queued", .no)
            buzz(newNode: newNode, nodeName: nodeLabel(hk.heardKey))
            return
        }
        dbg("heard " + hk.heardKey + " (\(hk.heardKeyLen)B, " + hk.src.rawValue + ")" + sig, .ok)
        let newHex = hexCells.insert(HexGrid.hexCellAt(lat: fix.lat, lon: fix.lon, res: Self.hexCountRes)).inserted
        renderCounters()
        if upload {
            enqueue(Capture.buildReceptionRecord(rawHex: rawHex, snr: snr, rssi: rssi, fix: fix, nowISO: isoString(nowMs())))
            bgSpell?.saved += 1
        }
        // A discover answer just became a coverage record: Home shows how many did.
        if upload, hk.src == .discover, discover.noteRecorded(tag: pkt?.discoverTag, at: nowMs()) { renderDiscover(nowMs()) }
        if soundEnabled { beeper.beep() }
        liveMap.addPoint(lat: fix.lat, lon: fix.lon, snr: snr)
        sessionReception(lat: fix.lat, lon: fix.lon, snr: snr, node: hk.heardKey)
        let firstEver = freshReception(lat: fix.lat, lon: fix.lon)
        buzz(newNode: newNode, newCell: newHex, firstEver: firstEver, nodeName: nodeLabel(hk.heardKey))
        Task { await refreshCounters() }
    }

    // MARK: Recently heard

    func noteHeard(_ key: String, _ keylen: Int, snr: Double?, rssi: Int?, src: HeardSource) {
        recent = Recent.upsertHeard(recent, Reception(key: key, keylen: keylen, snr: snr, rssi: rssi, src: src, now: nowMs()), max: Self.recentMax)
        guard var e = recent.first else { return }
        // Resolve the name once per node, keyed on the canonical (longest) key; the
        // result is written back by sameNode so a key promotion mid-flight still lands.
        if e.name == nil && !e.requested {
            e.requested = true
            recent[0] = e
            let canon = e.key
            Task {
                let nm = await names.resolveName(canon)
                if let i = recent.firstIndex(where: { Recent.sameNode($0.key, canon) }) { recent[i].name = nm }
                await locateNode(canon)
            }
        }
    }

    // MARK: Radar

    /// Where the node stands, for the radar: its advert said so already, or CoreScope knows.
    func locateNode(_ key: String) async {
        guard radarPosition(key) == nil else { return }
        let pk = key.count == 64 ? key : await names.resolvePubkey(key)
        guard !pk.isEmpty, let p = await locator.locate(pk) else { return }
        if radarPosition(key) == nil { nodePos[key] = p }
    }

    /// The position of a heard node by its Recent key (a promoted key still finds it).
    func radarPosition(_ key: String) -> LatLon? {
        if let p = nodePos[key] { return p }
        return nodePos.first { Recent.sameNode($0.key, key) }?.value
    }

    /// Positions of the nodes on the radar now, by their Recent key.
    var radarPositions: [String: LatLon] {
        var out: [String: LatLon] = [:]
        for e in recent { if let p = radarPosition(e.key) { out[e.key] = p } }
        return out
    }

    /// A position for the radar and the map's heading-up: both turn with the same heading.
    func radarFix(_ p: LatLon, fix: Fix? = nil) {
        radarMe = p
        headingTracker.feed(p, accM: fix?.accM ?? 0, speedMps: fix?.speedMps,
                            course: fix?.course, courseAccDeg: fix?.courseAccDeg)
        if radarHeading != headingTracker.heading { radarHeading = headingTracker.heading }
        liveMap.setHeading(headingTracker.heading)
    }

    func renderRecent() { /* SwiftUI renders `recent` directly */ }

    func nodeLabel(_ key: String) -> String {
        if let e = recent.first(where: { Recent.sameNode($0.key, key) }), let n = e.name, !n.isEmpty { return n }
        return key
    }

    // MARK: Home renderers

    func renderCounters() {
        update(\.cNodes, nodeKeys.count)
        update(\.cHex, hexCells.count)
        update(\.cRx, rxTotal)
        update(\.fullRfLogInfo, ConfigLoader.featureEnabled(config, .fullRfLog))
        update(\.cRfLog, rfLogged)
    }

    func agoText(_ at: Millis?, _ now: Millis) -> String {
        guard let at else { return "—" }
        let s = max(0, Int(((now - at) / 1000).rounded()))
        return s < 60 ? tr("ago.s.fmt", s) : tr("ago.m.fmt", s / 60)
    }

    func refreshCounters() async {
        renderCounters()
        await renderStatusStrip()
    }

    func renderStatusStrip() async {
        if showcase { return } // screenshots keep their made-up strip
        let now = nowMs()
        var g = currentFix().map { "✓ \(Int($0.accM.rounded())) m" } ?? tr("strip.noFix")
        if gps.preciseDenied { g += " " + tr("strip.preciseOff") }
        update(\.gpsText, g)
        update(\.pendingCount, (try? queue.count()) ?? pendingCount)
        renderAccount()
        update(\.rateText, "\(rxTimes.count) pkt/min")
        update(\.uploadDot, publisher == nil ? .idle : brokerState == .connect ? .ok : brokerState == .reconnect ? .reconnecting : .down)
        update(\.uploadText, lastUploadAt != nil ? tr("strip.upload.fmt", agoText(lastUploadAt, now)) : tr("strip.upload.none"))
    }

    func renderLastHeard() {
        update(\.lastHeardLine, lastHeard.map { nodeLabel($0.key) + " — " + agoText($0.at, nowMs()) })
    }

    func noteSnr(_ snr: Double?) {
        snrBarPct = Monitor.snrToPct(snr)
        if snrBarPct > snrPeakPct { snrPeakPct = snrBarPct }
        snrValue = snr
    }

    /// The reason line under "Who hears me?" and on the Nerd tab.
    func renderDiscoverStatus(_ why: DiscoverWhy) {
        switch why {
        case .send: discStatus = tr("disc.sending")
        case .off: discStatus = tr("disc.off")
        case .notCapturing: discStatus = ""
        case .linkDown: discStatus = tr("disc.linkDown")
        case .noFix: discStatus = tr("disc.noFix")
        case .parked: discStatus = tr("disc.parked")
        case .moved(let m, let of): discStatus = tr("disc.moved.fmt", m, of)
        case .waiting(let s): discStatus = tr("disc.waiting.fmt", s)
        }
    }

    /// "%d s" under a minute, else whole minutes (monitor.js linkDownWarning's rule).
    func durText(_ secs: Double) -> String {
        let s = Int(secs.rounded())
        return s < 60 ? tr("dur.s.fmt", s) : tr("dur.min.fmt", s / 60)
    }

    func renderLinkChip(_ now: Millis) {
        // Monitor.linkDownWarning is the English original (golden-tested); the banner is
        // the same rule, localized.
        guard let down = linkDownAt else { linkChip = ""; return }
        linkChip = tr("chip.linkDown.fmt", durText(max(0, (now - down) / 1000)))
    }
}

/// The tap for a new hex (AppModel.haptics). One generator, so iOS keeps the engine warm.
@MainActor let hexHaptic = UIImpactFeedbackGenerator(style: .heavy)
/// A firm tap for a node heard for the first time this session (a light one was not felt
/// in a car mount). Also the cockpit button's touch.
@MainActor let nodeHaptic = UIImpactFeedbackGenerator(style: .rigid)
/// The "success" buzz for a first-ever cell (nobody covered it before).
@MainActor let freshHaptic = UINotificationFeedbackGenerator()

/// What one reception is felt as: only the strongest of what it brought. Several taps in
/// the same millisecond (a new node, a new cell and a first-ever cell at once) merge or are
/// dropped by the Taptic Engine, so the strongest got lost.
enum Buzz: Equatable {
    case node, cell, firstEver

    static func pick(newNode: Bool, newCell: Bool, firstEver: Bool) -> Buzz? {
        firstEver ? .firstEver : newCell ? .cell : newNode ? .node : nil
    }

    /// Plays it (iOS plays app vibrations only while the app is on screen), and gets the
    /// engine ready for the next one.
    @MainActor func play() {
        switch self {
        case .node: nodeHaptic.impactOccurred(intensity: 1); nodeHaptic.prepare()
        case .cell: hexHaptic.impactOccurred(intensity: 1); hexHaptic.prepare()
        case .firstEver: freshHaptic.notificationOccurred(.success); freshHaptic.prepare()
        }
    }
}

extension AppModel {
    /// One vibration for a reception, for what is switched on (Settings › Vibrate: new
    /// nodes, first-time cells, cell updates). On screen the phone taps; with the phone
    /// locked or another app in front (iOS plays no app vibrations then) the Live Activity
    /// lights up with an alert, which buzzes.
    func buzz(newNode: Bool, newCell: Bool = false, firstEver: Bool = false, nodeName: String? = nil) {
        guard haptics, let b = Buzz.pick(newNode: newNode && buzzNodes, newCell: newCell && buzzCells,
                                         firstEver: firstEver && buzzFirstEver) else { return }
        if liveActivity.appOnScreen || !connected { b.play(); return }
        switch b {
        case .firstEver: liveActivity.alert(title: tr("buzz.firstEver"), body: tr("buzz.firstEver.fmt", cFresh ?? 0), state: activityState())
        case .cell: liveActivity.alert(title: tr("buzz.cell"), body: tr("buzz.cell.fmt", hexCells.count), state: activityState())
        case .node: liveActivity.alert(title: tr("buzz.node"), body: nodeName ?? "", state: activityState())
        }
    }
}
