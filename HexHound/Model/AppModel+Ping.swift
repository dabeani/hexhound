// Uplink ping (outbound: does the mesh hear US?) and the message-waiting notice — app.js
// sections "Uplink ping" and "Message-waiting notice". UplinkSched decides when,
// AutoScope which scope, UplinkPing the bytes; this is the BLE round and the echo window.
import HexHoundKit
import Foundation

extension AppModel {
    static let pingEchoWindowMs = 10000.0
    static let pingReplyTimeoutMs = 4000.0
    static let serverRegionsMs = 30 * 60000.0
    static let pingCellsKey = "hexhound.uplink-cells"
    static let ownTagCap = 50

    func loadPingCells() -> [String: Millis] {
        guard let s = store.getItem(Self.pingCellsKey), let o = (try? JSONValue.parse(s))?.object else { return [:] }
        var out: [String: Millis] = [:]
        for (k, v) in o.pairs { if let d = v.double { out[k] = d } }
        return out
    }

    func savePingCells(_ cells: [String: Millis]) {
        let o = JSONObject(cells.sorted { $0.key < $1.key }.map { ($0.key, JSONValue.number($0.value)) })
        store.setItem(Self.pingCellsKey, JSONValue.object(o).stringify())
    }

    /// One frame, first reply whose code is in `codes`, nil on timeout or failed write.
    func companionReply(_ frame: Bytes, _ codes: [UInt8]) async -> Bytes? {
        await Exchange.replyCode(transport, frame, codes: codes, timeoutMs: Self.pingReplyTimeoutMs)
    }

    func replyOk(_ r: Bytes?) -> Bool { r?.first == ContactPath.respCodeOk }

    // MARK: Channel setup

    /// Finds or creates the ping channel's slot. A slot holding another channel is never
    /// touched; with no free slot pinging stays off.
    func setupPingChannel() async {
        guard let cfg = config else { return }
        ping.setupTried = true
        ping.ready = false
        func off(_ why: String) { ping.status = "off — " + why; dbg("ping: " + ping.status, .no) }
        guard let max = ping.maxChannels, max > 0 else { off("companion did not report its channel slots"); return }
        let prefs = AutoScope.parseScopeList(cfg.uplinkScope)
        if !prefs.isEmpty && (fwVer ?? 0) < UplinkPing.scopeMinFw { off("a ping scope needs firmware v\(UplinkPing.scopeMinFw)+"); return }
        do { try await acquireRadio() } catch { ping.setupTried = false; return }
        defer { releaseRadio() }
        let key = GrpTxt.channelKey(cfg.uplinkChannel)
        var channels: [ChannelInfo] = []
        for i in 0..<max {
            guard let c = UplinkPing.parseChannelInfo(await companionReply(UplinkPing.buildGetChannel(i), [UplinkPing.respCodeChannelInfo, ContactPath.respCodeErr])) else { break }
            channels.append(c)
            if let s = UplinkPing.pickSlot([c], name: cfg.uplinkChannel, key: key), !s.write { break } // ours found
        }
        guard let slot = UplinkPing.pickSlot(channels, name: cfg.uplinkChannel, key: key) else {
            off("no free channel slot of \(channels.count) read"); return
        }
        if slot.write {
            guard replyOk(await companionReply(UplinkPing.buildSetChannel(idx: slot.idx, name: cfg.uplinkChannel, key: key), [ContactPath.respCodeOk, ContactPath.respCodeErr])) else {
                off("could not write channel slot \(slot.idx)"); return
            }
            dbg("ping: added " + cfg.uplinkChannel + " to the companion in channel slot \(slot.idx)", .st)
            addMsgChannel(MsgChannel(idx: slot.idx, key: key, hashByte: GrpTxt.channelHash(key)))
        }
        ping.idx = slot.idx
        ping.key = key
        ping.hashByte = GrpTxt.channelHash(key)
        ping.prefs = prefs
        ping.companionDefault = nil
        if (fwVer ?? 0) >= AutoScope.defaultScopeMinFw {
            ping.companionDefault = AutoScope.parseDefaultScope(await companionReply(AutoScope.buildGetDefaultScope(), [AutoScope.respCodeDefaultFloodScope, ContactPath.respCodeErr]))
        }
        ping.ready = true
        let def = ping.companionDefault.map { $0.isEmpty ? "none" : $0 } ?? "unknown"
        ping.status = "on — " + cfg.uplinkChannel + " in slot \(slot.idx), scope "
            + (prefs.isEmpty ? "companion default" : "auto from " + prefs.joined(separator: ",")) + " (companion default " + def + ")"
        dbg("ping: " + ping.status, .st)
    }

    // MARK: Tick + send

    func pingTick(_ now: Millis) {
        let on = ConfigLoader.featureEnabled(config, .uplinkPing)
        pingNowVisible = on && ping.ready
        guard on, let cfg = config else { return }
        if !ping.setupTried { Task { await setupPingChannel() }; return }
        if ping.ready && !ping.prefs.isEmpty { refreshServerRegions(now) }
        if !ping.ready || ping.running || ping.window != nil || signing || regions.busy || paused { return }
        if case .send(let cell) = UplinkSched.pingDecision(now: now, fix: currentFix(), last: ping.last, sentTimes: ping.sentTimes, recentCells: ping.cells, cfg: cfg) {
            Task { await sendPing(now, cell) }
        }
    }

    /// CoreScope's declared regions, once per 30 min; a failure retries after a minute.
    func refreshServerRegions(_ now: Millis) {
        guard let url = config?.uplinkRegionsUrl, !url.isEmpty, !ping.regionsFetching, now - ping.regionsAt >= Self.serverRegionsMs else { return }
        ping.regionsFetching = true
        Task {
            defer { ping.regionsFetching = false }
            do {
                let r = try await http.get(url)
                guard r.status == 200 else { throw NetworkError("HTTP \(r.status)") }
                ping.serverRegions = r.json?["nodes"]?.array ?? []
                ping.regionsAt = now
                dbg("ping: declared regions of \(ping.serverRegions.count) repeaters from CoreScope", .st)
            } catch {
                ping.regionsAt = now - Self.serverRegionsMs + 60000
                dbg("ping: declared regions fetch failed (\(error)), retry in 1 min", .no)
            }
        }
    }

    func pingScope(_ now: Millis) -> ScopeChoice {
        if ping.prefs.isEmpty {
            return ScopeChoice(mode: .default, scope: ping.companionDefault ?? "", reason: "no uplinkScope configured", key: nil)
        }
        AutoScope.pruneHeard(&ping.heard, now: now)
        var c = AutoScope.chooseScope(prefs: ping.prefs, companionDefault: ping.companionDefault, heardKeys: Array(ping.heard.keys),
                                      table: AutoScope.mergeRegionTable(serverNodes: ping.serverRegions, sessionAnswers: regions.answers))
        if c.mode == .unscoped && ping.companionDefault == "" { c.mode = .default; return c }
        if c.mode == .unscoped && !((fwVer ?? 0) >= AutoScope.unscopedMinFw) {
            return ScopeChoice(mode: .default, scope: ping.companionDefault ?? "", reason: c.reason + "; unscoped needs firmware v\(AutoScope.unscopedMinFw)+", key: nil)
        }
        if c.mode == .scope {
            // A region key derives like a hashtag channel key: SHA-256("#name")[0..16].
            let name = UplinkPing.scopeKeyName(c.scope)
            if ping.scopeKeys[name] == nil { ping.scopeKeys[name] = GrpTxt.channelKey(name) }
            c.key = ping.scopeKeys[name]
        }
        return c
    }

    func sendPing(_ now: Millis, _ cell: String) async {
        guard let cfg = config, let idx = ping.idx else { return }
        let fix = currentFix()
        let tag = UplinkPing.makeTag()
        noteOwnTag(tag)
        ping.running = true
        do { try await acquireRadio() } catch { ping.running = false; return }
        var sent = false
        var scoped = false
        let choice = pingScope(now)
        if choice.mode != .default {
            let frame = choice.mode == .scope ? UplinkPing.buildScopeFrame(choice.key) : AutoScope.buildUnscopedFrame()
            scoped = replyOk(await companionReply(frame, [ContactPath.respCodeOk, ContactPath.respCodeErr]))
            if !scoped { ping.failed += 1; dbg("ping: scope " + (choice.scope.isEmpty ? "unscoped" : choice.scope) + " not set — ping not sent", .no) }
        }
        if choice.mode == .default || scoped {
            sent = replyOk(await companionReply(UplinkPing.buildChannelMessage(idx: idx, unixTs: UInt32(Date().timeIntervalSince1970), text: UplinkPing.pingText(tag)),
                                                [ContactPath.respCodeOk, ContactPath.respCodeErr]))
        }
        // Reset the override straight away: it would otherwise scope every later flood.
        if scoped {
            let reset = await companionReply(UplinkPing.buildScopeFrame(nil), [ContactPath.respCodeOk, ContactPath.respCodeErr])
            if !replyOk(reset) { dbg("ping: scope reset did not ack — the override may still be set on the companion", .no) }
        }
        releaseRadio()
        ping.running = false
        if choice.mode != .default && !scoped { return }
        guard sent else { ping.failed += 1; dbg("ping: channel send not acknowledged", .no); return }
        ping.sent += 1
        ping.sentTimes = ping.sentTimes.filter { now - $0 < 3600 * 1000 } + [now]
        if let f = fix { ping.last = PingLast(at: now, lat: f.lat, lon: f.lon) }
        var cells = ping.cells
        cells[cell] = now
        ping.cells = UplinkSched.pruneCells(cells, now: now, skipDays: cfg.uplinkSkipDays)
        savePingCells(ping.cells)
        let scope = choice.scope.isEmpty ? "" : UplinkPing.scopeKeyName(choice.scope)
        ping.window = PingWindow(tag: tag, at: isoString(now), fix: fix, channel: cfg.uplinkChannel, scope: scope)
        dbg("ping → " + cfg.uplinkChannel + " \"" + UplinkPing.pingText(tag) + "\" " + (scope.isEmpty ? "unscoped" : "scope " + scope)
            + (choice.mode == .default ? " (companion default)" : "") + " — " + choice.reason
            + " (\(ping.sentTimes.count) this hour)", .tx)
        Task {
            await sleepMs(Self.pingEchoWindowMs)
            closePingWindow()
        }
    }

    /// The manual test ping: skips interval, distance, parked and skip-cell rules but
    /// keeps the hourly cap, and needs a fix to file the result.
    func pingNow() {
        let now = nowMs()
        guard ping.ready else { dbg("ping: not ready — " + (ping.status.isEmpty ? "channel not set up" : ping.status), .no); return }
        if ping.running || ping.window != nil { dbg("ping: one is still in flight", .no); return }
        if signing || regions.busy { dbg("ping: radio busy, try again in a few seconds", .no); return }
        guard let fix = currentFix() else { dbg("ping: no GPS fix yet", .no); return }
        let lastHour = ping.sentTimes.filter { now - $0 < 3600 * 1000 }.count
        if Double(lastHour) >= (config?.uplinkMaxPerHour ?? 0) { dbg("ping: hourly cap reached", .no); return }
        dbg("ping: manual", .st)
        Task { await sendPing(now, UplinkSched.skipCell(fix)) }
    }

    func notePingEcho(raw: Bytes, snr: Double, rssi: Int) {
        guard let w = ping.window, let key = ping.key, let hb = ping.hashByte,
              let e = UplinkPing.matchEcho(raw: raw, key: key, hashByte: hb, tag: w.tag) else { return }
        if ping.window?.hash == nil { ping.window?.hash = e.hash }
        ping.window?.echoes.append(.object(JSONObject([
            ("first_hop", .string(e.firstHop)), ("last_hop", .string(e.lastHop)), ("hops", .num(e.hops)),
            ("snr", .num(snr)), ("rssi", .num(rssi)),
        ])))
        dbg("ping ← echo via " + e.firstHop + (e.hops > 1 ? " … " + e.lastHop + " (\(e.hops) hops)" : "") + " snr " + js(snr), .ok)
    }

    func closePingWindow() {
        guard let w = ping.window else { return }
        ping.window = nil
        if !w.echoes.isEmpty { ping.echoed += 1 }
        var rec = JSONObject([
            ("kind", "uplink"), ("at", .string(w.at)), ("tag", .string(w.tag)), ("channel", .string(w.channel)), ("scope", .string(w.scope)),
            ("pkt_hash", w.hash.map { .string($0) } ?? .null), ("echoes", .array(w.echoes)), ("rx_pubkey", .string(companionPubkey)),
        ])
        if let f = w.fix { rec["lat"] = .num(f.lat); rec["lon"] = .num(f.lon); rec["acc_m"] = .num(f.accM) }
        enqueue(rec)
        let first = w.echoes.first?["first_hop"]?.string ?? ""
        dbg("ping " + w.tag + ": " + (w.echoes.isEmpty ? "no echo heard" : "\(w.echoes.count) echo(es), first hop " + first), w.echoes.isEmpty ? .st : .ok)
    }

    // MARK: Message-waiting notice (MsgWait has the firmware reasoning)

    func noteOwnTag(_ tag: String) {
        msg.ownTags.append(tag)
        if msg.ownTags.count > Self.ownTagCap { msg.ownTags.removeFirst() }
    }

    func addMsgChannel(_ c: MsgChannel) {
        if !msg.channels.contains(where: { $0.idx == c.idx }) { msg.channels.append(c) }
    }

    /// Reads every channel slot once per connection, so channel traffic can be told from
    /// direct messages the way the firmware does. Nothing is fetched from the companion.
    func readMsgChannels() async {
        msg.channelsTried = true
        guard let max = ping.maxChannels, max > 0 else { dbg("messages: companion did not report its channel slots, every message counts", .no); return }
        do { try await acquireRadio() } catch { msg.channelsTried = false; return }
        defer { releaseRadio() }
        var found: [MsgChannel] = []
        for i in 0..<max {
            guard let c = UplinkPing.parseChannelInfo(await companionReply(UplinkPing.buildGetChannel(i), [UplinkPing.respCodeChannelInfo, ContactPath.respCodeErr])) else { break }
            if c.name.isEmpty && c.secret.allSatisfy({ $0 == 0 }) { continue }
            found.append(MsgChannel(idx: c.idx, key: c.secret, hashByte: GrpTxt.channelHash(c.secret)))
        }
        for c in found { addMsgChannel(c) }
        dbg("messages: \(msg.channels.count) channel(s) on the companion are filtered, direct messages are counted", .st)
    }

    func msgTick() {
        if msgNotify && !msg.channelsTried { Task { await readMsgChannels() } }
    }

    /// The 0x88 of a channel message precedes its 0x83 in the same firmware call; both
    /// run synchronously here in arrival order, so no promise chain is needed.
    func noteChannelRx(_ raw: Bytes, _ now: Millis) {
        guard let hit = UplinkPing.channelPacket(raw: raw, channels: msg.channels, ownTags: Set(msg.ownTags)) else { return }
        msg.wait.noteChannelPacket(hash: hit.hash, own: hit.own, now: now)
    }

    func onMsgWaitingFrame(_ b: Bytes) {
        guard b.first == Frames.pushCodeMsgWaiting, msgNotify else { return }
        if msg.wait.onMessageWaiting(now: nowMs()) == .channel { dbg("channel message on the companion, not counted", .st); return }
        dbg("direct message waiting on the companion (\(msg.wait.count))", .st)
        renderMsgChip()
        if msgSound { beeper.chime() }
    }

    func renderMsgChip() {
        let n = msg.wait.count
        guard msgNotify, n > 0 else { msgChip = nil; return }
        msgChip = tr("chip.msg.fmt", n)
    }
}
