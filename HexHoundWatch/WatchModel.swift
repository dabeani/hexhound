// The watch's end of the link: the latest state from the iPhone, the commands sent back,
// the wrist taps, and the copy the watch face complications read. The iPhone does all the
// capture work; without it the watch shows the last state it got.
import Foundation
import HexHoundKit
import Observation
import WatchKit
import WidgetKit
@preconcurrency import WatchConnectivity

@MainActor
@Observable
final class WatchModel: NSObject {
    static let shared = WatchModel()

    var state = WatchState()
    /// A state has arrived since launch (before that the screen says it is waiting).
    var hasState = false
    var phoneReachable = false
    /// The iPhone's answer to the last command, shown for a few seconds.
    var reply: WatchReply?
    var busy = false
    /// The page on screen (Status 0, Radar 1, Map 2, Heard 3, Controls 4, Settings 5);
    /// DEBUG `-watchPage N` opens page N.
    var page = UserDefaults.standard.integer(forKey: "watchPage")
    /// A node tapped in Heard: the map centres on it until the location button.
    var focus: String?

    static let mapPage = 2

    /// Heard → Map: only for a node whose position is known.
    func showOnMap(_ b: WatchBlip) {
        guard b.position != nil else { return }
        focus = b.id
        page = Self.mapPage
    }

    var buzzNodes: Bool { didSet { save("watch.buzz.nodes", buzzNodes) } }
    var buzzFirstEver: Bool { didSet { save("watch.buzz.firstEver", buzzFirstEver) } }
    var buzzCells: Bool { didSet { save("watch.buzz.cells", buzzCells) } }
    var buzzLink: Bool { didSet { save("watch.buzz.link", buzzLink) } }

    @ObservationIgnored private var session: WCSession?
    @ObservationIgnored private var lastComplicationReload = Date(timeIntervalSince1970: 0)
    @ObservationIgnored private var replyTask: Task<Void, Never>?

    static let appGroup = "group.at.1tld.hexhound"
    static let stateKey = "watch.state"

    private override init() {
        let d = UserDefaults.standard
        let p = WatchBuzz.Prefs()
        buzzNodes = d.object(forKey: "watch.buzz.nodes") as? Bool ?? p.nodes
        buzzFirstEver = d.object(forKey: "watch.buzz.firstEver") as? Bool ?? p.firstEver
        buzzCells = d.object(forKey: "watch.buzz.cells") as? Bool ?? p.cells
        buzzLink = d.object(forKey: "watch.buzz.link") as? Bool ?? p.link
        super.init()
        if let data = UserDefaults(suiteName: Self.appGroup)?.data(forKey: Self.stateKey),
           let s = WatchState.decode([WatchState.contextKey: data]) {
            state = s // the last one, until the iPhone sends a new one
        }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "watchDemo") { state = Self.sample(); hasState = true; phoneReachable = true } // -watchDemo YES
        if let f = UserDefaults.standard.string(forKey: "watchFocus") { focus = f; page = Self.mapPage } // -watchFocus <node id>
        #endif
    }

    #if DEBUG
    /// A made-up session for screenshots (no iPhone in the simulator): on a public
    /// mountain (Schneeberg, Lower Austria) with invented node names.
    static func sample() -> WatchState {
        var s = WatchState()
        s.capturing = true; s.companion = "Trail Companion"; s.sessionStart = Date().addingTimeInterval(-2460)
        s.receptions = 386; s.hexCells = 41; s.nodes = 14; s.fresh = 6; s.pending = 0
        s.linkUp = true; s.brokerUp = true; s.gpsOk = true; s.battery = 82
        s.lastNode = "Eagle Rock"; s.lastSnr = 7.5; s.rangeM = 10_000; s.sentAt = Date()
        let me = LatLon(lat: 47.7676, lon: 15.8072) // Schneeberg summit (public landmark)
        s.me = WatchPoint(me); s.heading = 215
        s.cells = (0..<16).map { HexGrid.hexCellAt(lat: me.lat - 0.0045 + Double($0) * 0.00055, lon: me.lon - 0.0035 + Double($0) * 0.00045, res: 10) }
        s.freshCells = (0..<3).map { HexGrid.hexCellAt(lat: me.lat + 0.002 + Double($0) * 0.0012, lon: me.lon + 0.001, res: FreshCells.res) }
        let names = ["Eagle Rock", "Summit Relay", "Valley Echo", "Pine Ridge Hut", "Glacier Link", "Meadow Mast", "North Col", "Lake View"]
        let snr: [Double] = [7.5, 9.25, 2.0, -3.5, -8.75, 4.5, -13.0, -1.25]
        let count = [31, 48, 12, 7, 3, 19, 2, 9]
        let bearing: [Double] = [205, 30, 95, 150, 260, 320, 0, 60]
        let dist: [Double] = [2400, 3900, 6100, 7800, 9300, 5200, 8800, 4600]
        let ago = [1, 4, 15, 33, 70, 9, 140, 22]
        let geo = me
        s.blips = names.indices.map { i in
            let r = RadarGeo.radius(distanceM: dist[i], rangeM: 10_000)
            return WatchBlip(id: String(format: "de%02x", i * 17), name: names[i], snr: snr[i], count: count[i], fresh: i < 2,
                             radius: r, bearing: bearing[i], distanceM: dist[i], secondsAgo: ago[i],
                             position: Self.offset(geo, bearing: bearing[i], metres: dist[i]))
        }
        return s
    }

    private static func offset(_ p: LatLon, bearing: Double, metres: Double) -> WatchPoint {
        let b = bearing * .pi / 180
        return WatchPoint(lat: p.lat + metres * cos(b) / 111_195, lon: p.lon + metres * sin(b) / (111_195 * cos(p.lat * .pi / 180)))
    }
    #endif

    private func save(_ key: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: key) }

    var prefs: WatchBuzz.Prefs {
        var p = WatchBuzz.Prefs()
        p.nodes = buzzNodes; p.firstEver = buzzFirstEver; p.cells = buzzCells; p.link = buzzLink
        return p
    }

    func activate() {
        guard session == nil, WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
        session = s
    }

    /// Asks the iPhone for the state now (opening the watch app does this).
    func refresh() {
        guard let s = session, s.activationState == .activated, s.isReachable else { return }
        s.sendMessage(WatchCommand.refresh.message, replyHandler: Self.ignoreReply, errorHandler: nil)
    }

    func send(_ cmd: WatchCommand) {
        guard let s = session, s.activationState == .activated else { return }
        guard s.isReachable else { show(WatchReply(ok: false, text: tr("watch.noPhone"))); WKInterfaceDevice.current().play(.failure); return }
        busy = true
        WKInterfaceDevice.current().play(.click)
        s.sendMessage(cmd.message, replyHandler: Self.onReply, errorHandler: Self.onError)
    }

    // WatchConnectivity calls these on its own background queue. A closure written inside
    // a main-actor method is main-actor isolated, and Swift 6 stops the app when it runs
    // elsewhere (it crashed at launch on the real watch). So they are made here, outside
    // the main actor, and hop over themselves.
    nonisolated private static let ignoreReply: @Sendable ([String: Any]) -> Void = { _ in }

    nonisolated private static let onReply: @Sendable ([String: Any]) -> Void = { m in
        let r = WatchReply.from(m)
        Task { @MainActor in
            WatchModel.shared.busy = false
            if !r.text.isEmpty || !r.ok { WatchModel.shared.show(r) }
            if !r.ok { WKInterfaceDevice.current().play(.failure) }
        }
    }

    nonisolated private static let onError: @Sendable (Error) -> Void = { e in
        let text = e.localizedDescription
        Task { @MainActor in
            WatchModel.shared.busy = false
            WatchModel.shared.show(WatchReply(ok: false, text: text))
            WKInterfaceDevice.current().play(.failure)
        }
    }

    private func show(_ r: WatchReply) {
        reply = r
        replyTask?.cancel()
        replyTask = Task { try? await Task.sleep(nanoseconds: 4_000_000_000); if !Task.isCancelled { self.reply = nil } }
    }

    fileprivate func received(_ dict: [String: Any]) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "watchDemo") { return } // screenshots: never the phone's real data
        #endif
        guard let s = WatchState.decode(dict), s.sentAt >= state.sentAt || !hasState else { return }
        let old = hasState ? state : nil
        state = s
        hasState = true
        if let b = WatchBuzz.pick(old: old, new: s, prefs: prefs) { Self.play(b) }
        // The complications: a copy in the shared group, and a redraw when capture starts
        // or stops, otherwise at most every 5 minutes (watchOS limits the redraws).
        if let data = s.encoded()[WatchState.contextKey] as? Data {
            UserDefaults(suiteName: Self.appGroup)?.set(data, forKey: Self.stateKey)
        }
        let now = Date()
        if old?.capturing != s.capturing || now.timeIntervalSince(lastComplicationReload) >= 300 {
            lastComplicationReload = now
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    static func play(_ b: WatchBuzz) {
        let h: WKHapticType
        switch b {
        case .started: h = .start
        case .stopped: h = .stop
        case .linkLost: h = .failure
        case .linkBack: h = .success
        case .firstEver: h = .notification
        case .node: h = .directionUp
        case .cell: h = .click
        }
        WKInterfaceDevice.current().play(h)
    }

    fileprivate func reachability(_ r: Bool) {
        let was = phoneReachable
        phoneReachable = r
        if r && !was { refresh() }
    }

    /// For the watchConnectivity background task: lets queued data arrive before the
    /// watch suspends the app again (at most a few seconds).
    func drainPending() async {
        activate()
        for _ in 0..<20 {
            guard let s = session, s.activationState != .activated || s.hasContentPending else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let ctx = session.receivedApplicationContext
        let r = session.isReachable
        let box = DictBox(dict: ctx)
        Task { @MainActor in
            if !box.dict.isEmpty { WatchModel.shared.received(box.dict) }
            WatchModel.shared.reachability(r)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let r = session.isReachable
        Task { @MainActor in WatchModel.shared.reachability(r) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let box = DictBox(dict: message)
        Task { @MainActor in WatchModel.shared.received(box.dict) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let box = DictBox(dict: applicationContext)
        Task { @MainActor in WatchModel.shared.received(box.dict) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let box = DictBox(dict: userInfo)
        Task { @MainActor in WatchModel.shared.received(box.dict) }
    }
}

/// The dictionaries hold only property-list values (Data, String, Bool).
private struct DictBox: @unchecked Sendable { let dict: [String: Any] }
