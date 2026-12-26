// The companion and the area around it, for Home:
//   - the device card (battery, Bluetooth link, radio channel, firmware, readiness),
//     read once a minute with local BLE queries, and its two alarms;
//   - "Who hears me?": the discover sweep's results in both directions, its cadence and a
//     manual sweep (DiscoverBook has the protocol and the rate-limit reasoning);
//   - first-ever cells (FreshCells): cells this drive covered that CoreScope did not know;
//   - the summary shown when a drive ends.
import HexHoundKit
import SwiftUI
import UIKit

/// What the device card shows. Only local readings, nothing from the air.
struct DeviceStatus: Equatable {
    var battery: BatteryReading?
    var uptimeS: Int?
    var noiseFloor: Int?
    var rssi: Int?
    var linkUpSince: Date?
    var reconnects = 0
    var updatedAt: Date?
}

/// One row of "Who hears me?".
struct DiscoverRow: Identifiable, Equatable {
    let id: String
    let label: String
    let up: Double?       // it hears us
    let down: Double?     // we hear it
    let ago: String
    let answers: Int
}

extension AppModel {
    static let healthEveryMs: Millis = 60_000
    static let rssiEveryMs: Millis = 5_000

    // MARK: Session start

    func resetDeviceState() {
        device = DeviceStatus()
        lastHealthAt = 0
        lastRssiAt = 0
        batteryAlarm = BatteryAlarm()
        linkAlarm = LinkAlarm()
        discover = DiscoverBook()
        discoverTrigger = DiscoverTrigger()
        discoverRows = []
        discoverSummary = ""
        fresh = FreshCells()
        freshOff = false
        freshRetryAt = 0
        freshLoading = false
        cFresh = nil
    }

    // MARK: Device card

    /// From the monitor tick while the link is up.
    func healthTick(_ now: Millis) {
        device.linkUpSince = ble.linkUpSince
        device.reconnects = ble.reconnects
        if device.rssi != ble.linkRSSI { device.rssi = ble.linkRSSI }
        if now - lastRssiAt >= Self.rssiEveryMs { lastRssiAt = now; ble.readRSSI() }
        guard !signing, (fwVer ?? RfStats.minFw) >= RfStats.minFw, now - lastHealthAt >= Self.healthEveryMs else { return }
        lastHealthAt = now
        Task {
            var core: RfCore?, radio: RfRadio?
            if case .core(let c)? = await askStats(RfStats.statsCore) { core = c }
            if case .radio(let r)? = await askStats(RfStats.statsRadio) { radio = r }
            noteDeviceStats(core: core, radio: radio)
        }
    }

    /// Stats from the health poll or the RF sampler.
    func noteDeviceStats(core: RfCore?, radio: RfRadio?) {
        guard connected, core != nil || radio != nil else { return }
        if let c = core {
            device.battery = DeviceHealth.battery(mv: Int(c.batteryMv))
            device.uptimeS = Int(c.uptimeSecs)
            if batteryAlarm.check(device.battery), let b = device.battery {
                dbg("companion battery low: \(b.percent) % (\(String(format: "%.2f", b.volts)) V)", .no)
                Notifier.post(tr("alert.battery.fmt", b.percent), id: "hexhound.battery")
            }
        }
        if let r = radio { device.noiseFloor = Int(r.noiseFloor) }
        device.updatedAt = Date()
    }

    /// A notification once the link has been gone for a minute (only when capture rides
    /// out drops; by default it stops at once and says so itself).
    func linkAlarmTick(_ now: Millis) {
        guard connected, linkLossStopMin != 0 else { return }
        if linkAlarm.check(downAt: linkDownAt, now: now) {
            Notifier.post(tr("alert.linkDown"), id: "hexhound.linkdown")
        }
    }

    var firmwareNeeded: Int {
        DeviceHealth.firmwareNeeded(regionAsks: asksOn(config), uplinkPing: ConfigLoader.featureEnabled(config, .uplinkPing))
    }

    // MARK: Who hears me?

    /// From the monitor tick: decides and, when due, sends one zero-hop discover.
    /// Not while signing: the sweep answers RESP_CODE_OK, which the sign exchange cannot
    /// tell from its own (the trigger keeps its anchor, so it goes out right after).
    func discoverTick(_ now: Millis, linkUp: Bool) {
        let fix = currentFix().map { LatLon(lat: $0.lat, lon: $0.lon) }
        let input = DiscoverTrigger.Input(on: settings.autoDiscover, capturing: connected, linkUp: linkUp, parked: paused,
                                          fix: fix, everyM: settings.discoverEveryM, gapS: settings.discoverGapS, now: now)
        var why = discoverTrigger.decide(input, book: discover)
        if why == .send && !signing {
            let moved = fix.flatMap { f in discoverTrigger.anchor.map { Int(Motion.distanceM($0, f)) } } ?? 0
            fireDiscover(moved)
            why = discoverTrigger.decide(input, book: discover)   // re-anchored at the sweep
        }
        renderDiscoverStatus(why)
        if connected { renderDiscover(now) }
    }

    /// "Ask now" tapped: the same sender and the same shortest time as the automatic sweep,
    /// so a tap also counts for the move it was made on.
    func discoverNow() {
        let now = nowMs()
        guard connected, bleLinkUp(), !signing,
              DiscoverPlan.waitS(now: now, lastSentAt: discover.lastSweep?.at, gapS: settings.discoverGapS) == 0 else { return }
        if sendNodeDiscover(manual: true) { dbg("discover → zero-hop node-discover req (tapped)", .tx) }
        renderDiscover(now)
    }

    func noteDiscoverReply(key: String, pkt: ParsedPacket, snr: Double) {
        let ours = discover.noteReply(key: key, tag: pkt.discoverTag, up: pkt.discoverSnr, down: snr, at: nowMs())
        if ours {
            dbg("discover reply " + String(key.prefix(8)) + " hears us at " + (pkt.discoverSnr.map { String(format: "%.1f", $0) } ?? "?")
                + " dB, we hear it at " + String(format: "%.1f", snr) + " dB", .ok)
        }
        renderDiscover(nowMs())
    }

    func renderDiscover(_ now: Millis) {
        discoverWaitS = DiscoverPlan.waitS(now: now, lastSentAt: discover.lastSweep?.at, gapS: settings.discoverGapS)
        discoverRows = discover.inRange(now: now).map { n in
            DiscoverRow(id: n.key, label: nodeLabel(n.key), up: n.up, down: n.down, ago: agoText(n.lastAt, now), answers: n.answers)
        }
        if let s = discover.lastSweep {
            discoverSummary = tr("who.last.fmt", agoText(s.at, now), s.replies, s.recorded, discover.sent)
        } else {
            discoverSummary = tr("who.lastNone.fmt", discover.sent)
        }
    }

    // MARK: First-ever cells

    /// From each GPS fix while capturing: loads what CoreScope knows ahead of the car.
    func freshFix(_ fix: Fix, _ now: Millis) {
        guard connected, !freshOff, !freshLoading, now >= freshRetryAt else { return }
        let base = config?.corescopeUrl ?? ""
        guard !base.isEmpty, let area = fresh.areaToLoad(lat: fix.lat, lon: fix.lon) else { return }
        freshLoading = true
        Task {
            defer { freshLoading = false }
            do {
                let a = try await RxCoverage.fetch(http: http, base: base, bbox: area, zoom: FreshCells.res,
                                                   days: FreshCells.days, rx: nil, gaps: false)
                guard connected else { return }
                fresh.loaded(area: area, cells: a.cells.map(\.cell))
                cFresh = fresh.count
                dbg("first-ever cells: CoreScope knows \(a.cells.count) cell(s) within 3 km", .st)
            } catch let e as CoverageError where e.kind == .notEnabled {
                freshOff = true
                dbg("first-ever cells off: this CoreScope has RX coverage disabled", .no)
            } catch {
                freshRetryAt = nowMs() + 60_000
                dbg("first-ever cells: coverage not loaded (\(error)), retry in a minute", .no)
            }
        }
    }

    /// A mapped reception: counts its cell when CoreScope never had one there.
    /// True when it was one (the caller buzzes).
    @discardableResult func freshReception(lat: Double, lon: Double) -> Bool {
        guard fresh.reception(lat: lat, lon: lon) else { return false }
        cFresh = fresh.count
        recorder?.setNewCells(fresh.count)
        dbg("first-ever cell #\(fresh.count): nobody covered it in the last \(FreshCells.days) days", .ok)
        liveMap.pulseFresh(lat: lat, lon: lon)
        return true
    }

    // MARK: Drive summary

    /// The line a notification and the summary sheet share.
    static func driveLine(_ s: DriveSummary) -> String {
        var parts = [DriveFormat.distance(s.distanceM), DriveFormat.duration(s.durationS),
                     tr("sum.receptions.fmt", s.receptions), tr("sum.cells.fmt", s.hexCells)]
        if let n = s.newCells, n > 0 { parts.append(tr("sum.new.fmt", n)) }
        return parts.joined(separator: " · ")
    }

    func presentDriveSummary(_ s: DriveSummary) {
        if UIApplication.shared.applicationState == .active {
            finishedDrive = s
        } else {
            Notifier.post(tr("sum.notify.fmt", Self.driveLine(s)), id: "hexhound.drive")
            pendingDriveSummary = s
        }
    }

    /// Back in the foreground after a drive ended in the background: show it now.
    func showPendingDriveSummary() {
        if let s = pendingDriveSummary { pendingDriveSummary = nil; finishedDrive = s }
    }

    // MARK: Diagnostics

    /// The phone / companion / session block of the diagnostics report.
    func diagnosticsBlock() -> String {
        let d = UIDevice.current
        var model = "?"
        var sys = utsname()
        if uname(&sys) == 0 {
            model = withUnsafePointer(to: &sys.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
        }
        let b = device.battery
        let rows: [(String, String)] = [
            ("iOS", d.systemVersion + " (" + model + ")"),
            ("language", Locale.preferredLanguages.first ?? "?"),
            ("location", locationText + (gps.preciseDenied ? ", precise off" : "")),
            ("bluetooth", BLETransport.authorized ? "allowed" : "not allowed"),
            ("session", connected ? "capturing" + (paused ? " (paused, stationary)" : "") : "not connected"),
            ("battery", b.map { $0.external ? "external power (\(String(format: "%.2f", $0.volts)) V)" : "\($0.percent) % (\(String(format: "%.2f", $0.volts)) V)" } ?? "—"),
            ("ble rssi", device.rssi.map { "\($0) dBm" } ?? "—"),
            ("noise", device.noiseFloor.map { "\($0) dBm" } ?? "—"),
            ("uptime", device.uptimeS.map { durText(Double($0)) } ?? "—"),
            ("path hash", pathHashMode.map { "\($0 + 1)-byte" } ?? "—"),
            ("fw needed", "v\(firmwareNeeded)"),
            ("discover", (settings.autoDiscover ? "on" : "off") + ", every \(settings.discoverEveryM) m, at most every \(settings.discoverGapS) s; "
                + "\(discover.sent) sweeps, \(discover.matched) replies to ours, \(discover.sweeps.reduce(0) { $0 + $1.recorded }) recorded, "
                + "\(discover.foreign) to others', \(discover.inRange(now: nowMs()).count) in range; now: \(discStatus.isEmpty ? "-" : discStatus)"),
            ("fresh", fresh.active ? "\(fresh.count) first-ever cells" : freshOff ? "off (coverage disabled)" : "not loaded"),
            ("counters", "rx \(rxTotal), nodes \(nodeKeys.count), hex \(hexCells.count), rf-log \(rfLogged)"),
            ("queue", "\(pendingCount) waiting, " + ByteCountFormatter.string(fromByteCount: Int64(queueBytes), countStyle: .file)),
            ("drives", "\(driveSummaries.count) kept"),
            ("settings", "sound \(soundEnabled), haptics \(haptics), msgNotify \(msgNotify), linkLossStop \(linkLossStopMin), autoConnect \(autoConnect), verbose \(verbose)"),
        ]
        return Diagnostics.block("phone, companion, session", rows)
    }

    private var locationText: String {
        switch gps.authorization {
        case .authorizedAlways: return "always"
        case .authorizedWhenInUse: return "while using"
        case .denied: return "denied"
        case .restricted: return "restricted"
        default: return "not asked"
        }
    }

    /// Everything that must never appear in a shared report.
    func diagnosticsSecrets() -> [String] {
        [settings.mqttPassword, settingsDraft.mqttPassword, store.getItem("hexhound.cs-token") ?? ""]
    }

    #if DEBUG
    /// Simulator only (-demoDevice YES): the device card, "Who hears me?" and the drive
    /// summary with made-up readings, to check their layout without a companion.
    func loadDeviceDemo() {
        connected = true
        companionName = "Demo T1000"
        fwVer = 12
        pathHashMode = 1
        // -demoSF 8,9,10 (what an LR2021 radio reports), -demoSF none (firmware without it)
        if let l = UserDefaults.standard.string(forKey: "demoSF") {
            multiSF = MultiSF.Radio(radio: "869.618,62.5,8,8", list: MultiSF.parseList("> " + l))
        }
        device = DeviceStatus(battery: DeviceHealth.battery(mv: 3760), uptimeS: 11_520, noiseFloor: -104, rssi: -66,
                              linkUpSince: Date().addingTimeInterval(-2520), reconnects: 2, updatedAt: Date())
        let now = nowMs()
        discover.noteSent(tag: 1, at: now - 42_000)
        discover.noteRecorded(tag: 1, at: now - 40_000)
        discover.noteRecorded(tag: 1, at: now - 39_000)
        discover.noteReply(key: "a1b2c3d4e5f60718", tag: 1, up: 6.25, down: 3.5, at: now - 40_000)
        discover.noteReply(key: "0badc0ffee123456", tag: 1, up: -7.5, down: -11, at: now - 39_000)
        discover.noteReply(key: "77aa88bb99cc0011", tag: 9, up: 2, down: -2.25, at: now - 20_000)
        renderDiscoverStatus(.moved(240, 500))
        cFresh = 3
        renderDiscover(now)
        let demoTab = UserDefaults.standard.string(forKey: "demoTab") ?? ""   // -demoTab settings|discover|corescope|broker
        tab = ["settings", "discover", "corescope", "broker"].contains(demoTab) ? .settings : .home
        if UserDefaults.standard.bool(forKey: "demoSummary") {
            // A 45-minute loop around the city centre with receptions from nine nodes.
            connected = false
            var r = SessionRecorder(companion: "Demo T1000", now: now - 2_700_000)
            let steps = 90
            for i in 0...steps {
                let a = Double(i) / Double(steps) * 2 * .pi
                let lat = 48.2082 + 0.03 * sin(a) + 0.008 * sin(3 * a), lon = 16.3738 + 0.045 * cos(a)
                let t = now - 2_700_000 + Millis(i) * 30_000
                r.addFix(lat: lat, lon: lon, accM: 5, t: t)
                if i % 2 == 0 { r.addReception(lat: lat, lon: lon, snr: Double((i * 37) % 24) - 12, node: "de\(i % 9)", t: t) }
            }
            r.setNewCells(7)
            finishedDrive = r.finish(now: now).summary
        }
    }
    #endif
}
