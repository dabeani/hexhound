// The app's wiring and on-screen state — the Swift counterpart of src/app.js.
// Pipeline: companion BLE 0x88 frame → parse raw packet → direct-heard filter → tag with
// phone GPS → SQLite queue → MQTT publish to CoreScope's ingestor. The companion's own
// pubkey (SELF_INFO) is the identity / clientId / topic; the user never types it.
//
// All decisions live in HexHoundKit (tested there and against the JS); this class is the
// wiring, the timers and what the screens show. It runs on the main actor, like the one
// JS event loop it replaces, so frame listeners, GPS callbacks and timers never race.
//
// Split by area, as app.js is by section:
//   AppModel.swift            state, startup, log, settings toggles
//   AppModel+Connect.swift    connect/disconnect, monitor tick, catch-up, RF sampler
//   AppModel+Capture.swift    processFrame, heard list, counters
//   AppModel+Regions.swift    discover sweep, region discovery, names, contact path
//   AppModel+Ping.swift       uplink ping, message-waiting notice
//   AppModel+Upload.swift     settings, publisher, drain, push, account, log share
import HexHoundKit
import SwiftUI
import UIKit

enum Tab: Hashable { case home, map, nerd, settings }

struct LogLine: Identifiable, Equatable {
    let id: Int
    let text: String
    let level: LogLevel
}

struct ProgressStep: Identifiable, Equatable {
    enum Kind { case pending, done, error }
    let id: Int
    var text: String
    var kind: Kind
}

enum UploadDot { case idle, ok, reconnecting, down }

@MainActor
final class AppModel: ObservableObject {
    /// The one model of the app run: the SwiftUI scene, Shortcuts actions and CarPlay share it.
    static let shared = AppModel()
    static let logLineCap = 2000
    static let recentMax = 20
    static let regionsAnswersMax = 200
    static let hexCountRes = 10 // ~90 m cells for the distinct-hex session counter
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"

    // MARK: Services
    let ble = BLETransport()
    let gps = LocationService()
    let store = AppStore()
    let http: HTTPClient = URLSessionHTTPClient()
    let liveMap = LiveMap()
    /// The repeater coverage tool (Map tab): prediction, terrain profile, predicted vs measured.
    lazy var predict = PredictionModel(map: liveMap)
    /// "You" and the compass on the Map while no capture runs (follow, heading-up).
    let mapLocator = MapLocator()
    /// Known coverage from CoreScope under the live hexes (Map tab).
    lazy var coverage = CoverageLayer(map: liveMap, store: store, http: http,
                                      // the broker's config when there is one, else the CoreScope address alone
                                      // (the Map needs no broker; a Mac never has one)
                                      base: { [weak self] in self?.config?.corescopeUrl ?? ConfigLoader.webOrigin(self?.settings.corescopeUrl ?? "") },
                                      companion: { [weak self] in self?.store.getItem(AppModel.companionPubkeyKey) })
    let beeper = Beeper()
    let liveActivity = LiveActivityController()
    let watch = WatchBridge()
    /// The Apple Watch app: no watch, not installed, installed, open now (Settings).
    @Published var watchLink: WatchBridge.Link = .none
    var queue: RecordQueue!
    lazy var names = NameResolver(http: http, config: { [weak self] in self?.config })
    /// Node positions from CoreScope, only while node names are looked up there too.
    lazy var locator = NodeLocator(http: http, base: { [weak self] in
        guard let c = self?.config, !c.resolveUrl.isEmpty else { return "" }
        return c.corescopeUrl
    })

    // MARK: Screen state
    @Published var tab: Tab = .settings
    @Published var connected = false { didSet { if connected != oldValue { updateMapLocator(); watch.send(urgent: true, face: true) } } }
    @Published var connecting = false { didSet { if connecting != oldValue { watch.send(urgent: true) } } }
    @Published var progress: [ProgressStep] = []
    @Published var statusLine = ""
    @Published var companionInfo = tr("set.notConnected")
    @Published var hashInfo = ""
    @Published var cNodes = 0
    @Published var cHex = 0
    @Published var cRx = 0
    @Published var cRfLog = 0
    @Published var gpsText = tr("strip.noFix")
    @Published var pendingCount = 0
    @Published var uploadDot: UploadDot = .idle
    @Published var uploadText = tr("strip.upload.none")
    @Published var rateText = "0 pkt/min"
    @Published var discStatus = ""
    @Published var lastHeardLine: String?
    @Published var snrBarPct = 0.0
    @Published var snrPeakPct = 0.0
    @Published var snrValue: Double?
    @Published var pauseChip = false
    @Published var uplinkChip: String?
    @Published var bgChip: String?
    @Published var msgChip: String?
    @Published var linkChip = ""
    @Published var recent: [HeardEntry] = []
    @Published var regionRows: [RegionsRow] = []
    @Published var brokerStatus = tr("set.notConnected")
    @Published var accountModel: AccountViewModel?
    @Published var acctMsg = ""
    @Published var loginBusy = false
    /// A Settings section to scroll to once ("account").
    @Published var settingsJump: String?
    // Connection settings (broker + CoreScope), saved values and the form being edited
    @Published var settings = ConnectionSettings()
    @Published var settingsDraft = ConnectionSettings()
    @Published var settingsMsg = ""
    @Published var settingsMsgIsError = false
    // Settings / diagnostics
    @Published var soundEnabled = false { didSet { store.setBool("hexhound.sound", soundEnabled) } }
    /// A short tap on the phone for every new hex cell (not every reception).
    @Published var haptics = false { didSet { store.setBool("hexhound.haptics", haptics) } }
    /// What vibrates (under the switch above): new nodes, first-time cells (nobody had
    /// covered them), cell updates (a cell new in this drive). Only first-time cells unless chosen.
    @Published var buzzNodes = false { didSet { store.setBool("hexhound.haptics.nodes", buzzNodes) } }
    @Published var buzzFirstEver = true { didSet { store.setBool("hexhound.haptics.firstEver", buzzFirstEver) } }
    @Published var buzzCells = false { didSet { store.setBool("hexhound.haptics.cells", buzzCells) } }
    @Published var msgNotify = false { didSet { store.setBool("hexhound.msgNotify", msgNotify); renderMsgChip() } }
    @Published var msgSound = false { didSet { store.setBool("hexhound.msgSound", msgSound) } }
    /// Minutes the companion may be gone before capture stops by itself: 0 = immediately
    /// (the default: no Bluetooth link, no GPS), -1 = never. Stored under a new key because the
    /// first version used 0 for "never".
    @Published var linkLossStopMin = 0 { didSet { store.setItem("hexhound.linkLossStop", String(linkLossStopMin)) } }
    /// A dismissible notice on Home, e.g. that capture stopped because the companion was gone.
    @Published var infoChip: String?
    @Published var verbose = false
    @Published var fullRfLogInfo = false
    @Published var rfSamplerInfo: String?
    @Published var regionsInfo: String?
    @Published var pingNowVisible = false
    /// The debug log and the Nerd stats change with every frame. Each lives in its own
    /// object, so only the screen showing it redraws, not every view watching AppModel.
    let logStore = LogStore()
    var logLines: [LogLine] { logStore.lines }
    @Published var showDevicePicker = false
    @Published var showBackgroundTip = false
    @Published var mapFollow = true
    /// The map on screen has no base map (no network): "Map offline – retrying".
    @Published var mapOffline = false
    /// "No broker, mapping off" logged once per run.
    var mappingOffLogged = false
    // Radar: where heard nodes stand (by Recent key), where the phone is, which way it goes.
    @Published var nodePos: [String: LatLon] = [:]
    @Published var radarMe: LatLon?
    @Published var radarHeading: Double?
    var headingTracker = HeadingTracker()
    @Published var radarHeadingUp = false { didSet { store.setBool("hexhound.radarHeadingUp", radarHeadingUp) } }
    @Published var mapHeadingUp = false {
        didSet { liveMap.headingUp = mapHeadingUp; store.setBool("hexhound.headingUp", mapHeadingUp); updateMapLocator() }
    }
    /// Which parts of the base map show: peaks, place names, roads, borders.
    @Published var mapShow = MapShow() {
        didSet {
            liveMap.setShow(mapShow)
            store.setBool("hexhound.map.show.peaks", mapShow.peaks)
            store.setBool("hexhound.map.show.places", mapShow.places)
            store.setBool("hexhound.map.show.roads", mapShow.roads)
            store.setBool("hexhound.map.show.borders", mapShow.borders)
        }
    }
    /// The app's own look: dark (the radar scope at night, as before), light, or as the system.
    @Published var appearance = Appearance.dark {
        didSet { store.setItem("hexhound.appearance", appearance.rawValue); applyAppearance() }
    }
    /// Sets the look on every window, so sheets and system bars follow at once.
    func applyAppearance() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows { w.overrideUserInterfaceStyle = appearance.style }
        }
    }
    /// The Map tab's look: 3D (terrain, MapLibre GL JS), 3D buildings, hex columns, dark or light.
    @Published var map3D = Map3D() {
        didSet {
            liveMap.setLook(map3D)
            if map3D.dark != oldValue.dark { predict.styleChanged() }
            store.setBool("hexhound.map3d", map3D.on)
            store.setBool("hexhound.map3d.buildings", map3D.buildings)
            store.setBool("hexhound.map3d.columns", map3D.columns)
            store.setItem("hexhound.map.style", map3D.style.rawValue)
        }
    }
    let nerdStore = NerdStore()
    var nerd: NerdStats {
        get { nerdStore.stats }
        set { nerdStore.stats = newValue }
    }
    // Drive history, queue size, auto-connect, first-launch setup
    @Published var driveSummaries: [DriveSummary] = []
    @Published var showHistory = false
    @Published var queueBytes = 0
    @Published var autoConnect = false {
        didSet {
            store.setBool(Self.autoConnectKey, autoConnect)
            // switched on: try now, not only at the next launch (not while init loads it)
            if autoConnect && !oldValue && didStart { autoConnectHeld = false; maybeAutoConnect() }
            if !autoConnect { autoConnectTask?.cancel(); autoConnectTask = nil }
        }
    }
    /// A drive stopped by hand: auto-connect waits until the app was in the background.
    var autoConnectHeld = false
    /// Auto-connect's tries while the app is on screen (one every `autoConnectRetryMs`).
    var autoConnectTask: Task<Void, Never>?
    @Published var showSetup = false
    /// The first-start tour (three cards); Settings › About & help opens it again.
    @Published var showTour = false
    /// A setup address from a scanned hexhound://setup link: the setup opens and imports it.
    @Published var setupAddress: String?
    // Device card, "Who hears me?", first-ever cells, the drive-end summary
    @Published var device = DeviceStatus()
    @Published var discoverRows: [DiscoverRow] = []
    @Published var discoverSummary = ""   // last sweep: age, answers, recorded, total sent
    @Published var discoverWaitS = 0
    /// First-ever cells this drive; nil while CoreScope could not tell (none, off, offline).
    @Published var cFresh: Int?
    @Published var finishedDrive: DriveSummary?
    /// Drive mode: big numbers, screen kept on (DriveModeView).
    @Published var showDriveMode = false {
        didSet {
            guard showDriveMode != oldValue else { return }
            // the map under drive mode is not seen: it stops drawing and loading
            liveMap.covered = showDriveMode
            if tab == .map { coverage.visible = !showDriveMode }
            watch.send(urgent: true)
        }
    }
    /// Drive mode opens by itself once moving (DriveModeGate). On unless switched off.
    @Published var autoDriveMode = true { didSet { store.setItem("hexhound.autoDriveMode", autoDriveMode ? "1" : "0") } }
    /// Apple's map faintly behind the radar (Settings › Look). New in 1.2: on unless switched off.
    @Published var radarMap = true { didSet { store.setItem("hexhound.radarMap", radarMap ? "1" : "0") } }
    var driveGate = DriveModeGate()
    /// A demo drive is running (AppModel+Demo): screen only, nothing queued or uploaded.
    @Published var demoRunning = false { didSet { if demoRunning != oldValue { watch.send(urgent: true, face: true) } } }
    var demoTask: Task<Void, Never>?
    var demoSaved: DemoSnapshot?

    // MARK: Session state (app.js `state`)
    var config: Config?
    var transport: BLETransport? // non-nil while a companion session exists
    var publisher: Publisher?
    var companionPubkey = ""
    var companionName = ""
    var motion: Motion.State?
    var paused = false
    var rxTotal = 0
    var rfLogged = 0
    /// Adverts queued for the observer topic this session (Settings › Advanced shows it).
    @Published var observerSent = 0
    /// Set while a radio with an LR2021 chip is connected (MultiSF.swift): what it says about its
    /// SFs. Settings then offers which of them are uploaded.
    @Published var multiSF: MultiSF.Radio?
    /// The SF note the radio sent for the packet that follows it.
    var sfTag: MultiSF.Tag?
    /// Counts the SF requests, so that an answer to an older one (another radio since) is dropped.
    var sfAsk = 0
    var sfAskedAt = 0.0
    var nodeKeys: [String] = []
    var hexCells = Set<String>() {
        didSet {
            hexOrder = WatchState.cellOrder(hexOrder, old: oldValue, new: hexCells)
            if predict.compareOn, hexCells.count != oldValue.count { predict.measuredChanged() }
        }
    }
    /// The newest cells in the order they were added (the watch's map draws them).
    var hexOrder: [String] = []
    var rxTimes: [Millis] = []
    var lastUploadAt: Millis?
    var brokerState: PublisherState = .offline
    var fwVer: Int?
    var pathHashMode: Int?
    var uplink: Uplink.UplinkStateName = .noConfig
    var lastUplinkLogged: Uplink.UplinkStateName?
    var lastRegionInertLogged: String?
    var lastConfigTryAt: Millis?
    var pubFailures: [Int64: Int] = [:]
    var staleReported = Set<Int>()
    var lastHeard: (key: String, snr: Double?, at: Millis)?
    var lastHeardAt: Millis?
    var lastFireAt: Millis = 0
    var tickTask: Task<Void, Never>?
    var drainTask: Task<Void, Never>?
    var rfTask: Task<Void, Never>?
    var rfGen = 0
    var rfLastAt: RfLast?
    var rfDueAt: Millis?
    var rfListener: ListenerToken?
    var rfPending: [UInt8: (RfStat?) -> Void] = [:]
    var lastRfSample: JSONObject?
    var bgSpell: Background.Spell?
    var lastTickAt: Millis?
    var lastDrainAt: Millis?
    var lastPruneAt: Millis = 0
    var lastKickAt: Millis?
    var linkQuiet = false
    var linkDownAt: Millis?
    var gpsPausedForLink = false
    var gpsResumeAsked = false
    var inBackground = false
    var frameListeners: [ListenerToken] = []
    var signing = false
    var lastDrainHeld = false
    var heldFor = ""   // the companion that was held
    var holdLogged = false
    var waitingLogged = 0
    var bleEpoch = 0
    var account: Account?
    var pathResolve: [String: Bool] = [:]
    var msg = MsgState()
    var regions = RegionsState()
    let replyWaiters = ReplyWaiters()
    var nameAsks = NamesState()
    var ping = PingState()
    var recorder: SessionRecorder?
    var lastSessionSaveAt: Millis = 0
    var lastWidgetReloadAt: Millis = 0
    /// What the widget was last given: an unchanged state is not written again.
    var lastWidgetState: WidgetState?
    var lastWidgetWriteAt: Millis = 0
    var didStart = false
    var lastHealthAt: Millis = 0
    /// What the companion told us about itself at connect (board, firmware, radio), for the
    /// observer status; the counters are read fresh for each status.
    var observerDevice = Observer.Device()
    var lastObserverStatusAt: Millis = 0
    var lastRssiAt: Millis = 0
    var batteryAlarm = BatteryAlarm()
    var linkAlarm = LinkAlarm()
    var discover = DiscoverBook()
    var discoverTrigger = DiscoverTrigger()
    var fresh = FreshCells()
    var freshOff = false
    var freshLoading = false
    var freshRetryAt: Millis = 0
    var pendingDriveSummary: DriveSummary?
    weak var carPlay: CarPlaySceneDelegate?
    lazy var sessionStore = SessionStore(dir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("sessions", isDirectory: true))
    lazy var drainSerial = DrainSerializer { [unowned self] in try await self.drainPass() }
    private var logSeq = 0

    struct MsgState {
        var wait = MsgWait()
        var ownTags: [String] = []
        var channels: [MsgChannel] = []
        var channelsTried = false
    }

    struct RegionsState {
        var supported = false
        var queue: [String] = []
        var targets: [String: TargetRec] = [:]
        var answered = Set<String>()
        var outstanding: [UInt32: Outstanding] = [:]
        var lastSignal: [String: (snr: Double?, rssi: Int?)] = [:]
        var lastSentAt: Millis?
        var busy = false
        var overrideRaw: Bytes?
        var heard = 0, queued = 0, asks = 0, replies = 0, flooded = 0, refused = 0, unmatched = 0, dropped = 0
        var capped = 0, bonus = 0
        var sigAnswered = RegionSched.newSignalRange()
        var sigSilent = RegionSched.newSignalRange()
        var answers: [RegionAnswer] = []
    }

    struct NamesState {
        var checked = Set<String>()
        var wanted = Set<String>()
        var named: [String: String] = [:]
        var outstanding: [UInt32: Outstanding] = [:]
        var asks = 0, replies = 0, flooded = 0, refused = 0, dropped = 0
    }

    struct PingWindow {
        let tag: String
        let at: String
        let fix: Fix?
        var echoes: [JSONValue] = []
        var hash: String?
        let channel: String
        let scope: String
    }

    struct PingState {
        var maxChannels: Int?
        var setupTried = false
        var ready = false
        var running = false
        var status = ""
        var idx: Int?
        var key: Bytes?
        var hashByte: UInt8?
        var prefs: [String] = []
        var companionDefault: String?
        var heard: [String: Millis] = [:]
        var serverRegions: [JSONValue] = []
        var regionsAt: Millis = 0
        var regionsFetching = false
        var scopeKeys: [String: Bytes] = [:]
        var window: PingWindow?
        var last: PingLast?
        var sentTimes: [Millis] = []
        var cells: [String: Millis] = [:]
        var sent = 0, echoed = 0, failed = 0
    }

    // MARK: Startup (DOMContentLoaded)

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            let q = try RecordQueue.openOrReplace(path: dir.appendingPathComponent("queue.sqlite").path)
            queue = q.queue
            if let bad = q.setAside { dbg("the upload queue was damaged: put aside as " + bad + ", a new one started", .no) }
        } catch {
            // Capture keeps working for this run, but what is not uploaded is lost with it: say so.
            queue = try? RecordQueue(path: ":memory:")
            dbg("the upload queue could not be opened, kept in memory only: \(error)", .no)
            infoChip = tr("queue.memoryOnly")
        }
        ping.cells = loadPingCells()
        ble.log = { [weak self] m, l in self?.dbg(m, l) }
        gps.onError = { [weak self] m in self?.dbg("GPS: " + m, .no) }
        liveMap.onFollowChange = { [weak self] f in self?.mapFollow = f; self?.updateMapLocator() }
        liveMap.onOffline = { [weak self] o in if self?.mapOffline != o { self?.mapOffline = o } }
        // Turning the map by hand ends heading-up (the button shows it off; the map on screen
        // already stopped and keeps where it was turned); tapping the button starts it again.
        liveMap.onUserRotate = { [weak self] in self?.mapHeadingUp = false }
        mapLocator.onFix = { [weak self] l in
            guard let self, !self.connected else { return }
            self.liveMap.setPosition(lat: l.coordinate.latitude, lon: l.coordinate.longitude)
        }
        mapLocator.onHeading = { [weak self] h in
            guard let self, !self.connected else { return }
            self.liveMap.compassHeading(h)
        }
        liveActivity.log = { [weak self] m in self?.dbg(m, .st) }
        // First thing, also when iOS relaunched the app in the background to resume a session
        // from a killed run: nothing may hold location while no capture session runs.
        if gps.clearLeftovers() { dbg("cleared background location left by a previous run (no session is running)", .st) }
        soundEnabled = store.bool("hexhound.sound")
        // On unless switched off: the taps are how a driver notices without looking.
        haptics = store.getItem("hexhound.haptics") == nil ? true : store.bool("hexhound.haptics")
        buzzNodes = store.bool("hexhound.haptics.nodes")
        buzzFirstEver = store.getItem("hexhound.haptics.firstEver") != "0"
        buzzCells = store.bool("hexhound.haptics.cells")
        mapHeadingUp = store.bool("hexhound.headingUp")
        radarHeadingUp = store.bool("hexhound.radarHeadingUp")
        func on(_ k: String) -> Bool { store.getItem(k) != "0" }   // on unless switched off
        appearance = Appearance(rawValue: store.getItem("hexhound.appearance") ?? "") ?? .dark
        map3D = Map3D(on: store.bool("hexhound.map3d"), buildings: on("hexhound.map3d.buildings"),
                      columns: on("hexhound.map3d.columns"),
                      style: MapStyle.stored(store.getItem("hexhound.map.style"), oldDark: store.getItem("hexhound.map.dark")))
        // (didSet does not run inside init: hand the loaded values to the map here)
        liveMap.headingUp = mapHeadingUp
        liveMap.setLook(map3D, animated: false)
        mapShow = MapShow(peaks: on("hexhound.map.show.peaks"), places: on("hexhound.map.show.places"),
                          roads: on("hexhound.map.show.roads"), borders: on("hexhound.map.show.borders"))
        liveMap.setShow(mapShow)
        autoDriveMode = store.getItem("hexhound.autoDriveMode") != "0"
        radarMap = store.getItem("hexhound.radarMap") != "0"
        msgNotify = store.bool("hexhound.msgNotify")
        msgSound = store.bool("hexhound.msgSound")
        if let v = Self.storedLinkLossStop(new: store.getItem("hexhound.linkLossStop"), old: store.getItem("hexhound.linkLossStopMin")) {
            linkLossStopMin = v
        }
        autoConnect = store.bool(Self.autoConnectKey)
    }

    /// Runs once per app run (the scene's .task, a Shortcut or CarPlay may each come first).
    func start() async {
        guard !didStart else { return }
        didStart = true
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "cpuMeter") { CPUMeter.start { [weak self] in self?.dbg($0, .st) } }   // -cpuMeter YES
        #endif
        dbg("HexHound v\(version) (\(build)) started on iOS \(UIDevice.current.systemVersion)", .st)
        liveActivity.endLeftovers()
        settings = ConnectionSettings.load(store)
        settingsDraft = settings
        applySettings()
        setupPrediction() // the Mac's map has the coverage tool too
        if Viewer.on {
            startViewer()
            return
        }
        setupWatch()
        if config == nil {
            statusLine = tr("set.statusNoBroker")
        } else {
            dbg("broker " + (config!.mqttUrl) + (config!.mqttVerifyTLS ? "" : " (TLS certificate not verified)")
                + ", CoreScope " + (config!.corescopeUrl.isEmpty ? "(none)" : config!.corescopeUrl), .st)
            Task { await initAccount() }
        }
        renderUplinkChip()
        renderRecent()
        renderCounters()
        await renderStatusStrip()
        renderBroker()
        startDrainLoop()
        restoreMapView()
        tab = .home   // Home's big button says the next step, set up or not
        #if DEBUG
        // Screenshots/simulator checks: `-startTab map` opens that tab (never in release builds).
        if let t = UserDefaults.standard.string(forKey: "startTab") { tab = ["home": .home, "map": .map, "nerd": .nerd, "settings": .settings][t] ?? tab }
        // -demoDrive YES: start the demo drive at launch (screenshots).
        if UserDefaults.standard.bool(forKey: "demoDrive") {
            startDemoDrive()
            if let t = UserDefaults.standard.string(forKey: "startTab") { tab = ["home": .home, "map": .map, "nerd": .nerd, "settings": .settings][t] ?? tab }
            if UserDefaults.standard.bool(forKey: "driveMode") { showDriveMode = true }
        }
        // -mapCenter "lat,lon": put the map (and "you") there, on the Map tab (3D checks).
        if let c = UserDefaults.standard.string(forKey: "mapCenter")?.split(separator: ",").compactMap({ Double($0) }), c.count == 2 {
            tab = .map
            liveMap.setPosition(lat: c[0], lon: c[1])
            // -mapZoom z: start at that zoom (MapLibre numbers) instead of 14.
            let z = UserDefaults.standard.double(forKey: "mapZoom")
            if z > 0 {
                let cc = CLLocationCoordinate2D(latitude: c[0], longitude: c[1])
                liveMap.osm.view.setCenter(cc, zoomLevel: z, animated: false)
                liveMap.web.jump(to: cc, zoomGL: z, bearing: 0)
            }
        }
        // -demoCard YES: write a drive card for a made-up drive to tmp/card.png (layout check).
        if UserDefaults.standard.bool(forKey: "demoCard") {
            let d = DemoDrive(baseLat: 48.2082, baseLon: 16.3738)
            var r = SessionRecorder(companion: "Demo", now: 0)
            for i in 0..<60 {
                let p = d.position(i)
                r.addFix(lat: p.lat, lon: p.lon, accM: 5, t: Double(i) * 30_000)
                if let e = d.event(i) { r.addReception(lat: e.lat, lon: e.lon, snr: e.snr, node: e.key, t: Double(i) * 30_000) }
            }
            r.setNewCells(7)
            let sess = r.finish(now: 1_800_000)
            if let png = DriveCardView.image(sess.summary, sess)?.pngData() {
                try? png.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("card.png"))
            }
        }
        #endif
        NetworkMonitor.shared.onOnline = { [weak self] in self?.onOnline() }
        NetworkMonitor.shared.start()
        loadSessions()
        pruneQueue()
        publishWidgetState(force: true)
        // First launch: the tour, then the setup (explains the permissions, asks for the servers).
        // Someone who updates has set up already and never sees the tour on its own.
        if !store.bool(Self.setupDoneKey) && !settings.isConfigured {
            if store.bool(Self.tourSeenKey) { showSetup = true } else { showTour = true }
        }
        else { maybeAutoConnect() }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "showSetup") { showSetup = true }   // -showSetup YES (screenshots)
        if UserDefaults.standard.bool(forKey: "showTour") { showTour = true }     // -showTour YES (screenshots)
        if UserDefaults.standard.bool(forKey: "demoDevice") { loadDeviceDemo() }  // -demoDevice YES (simulator, no companion)
        #endif
    }

    // MARK: You on the map (no capture)

    /// The follow or heading-up button: location (and the compass) for the map, asking for
    /// the permission if it was never asked.
    func mapLocateTapped() { updateMapLocator(ask: true) }

    /// Location for the map runs while the Map is on screen, the app is in front, no capture
    /// runs and follow or heading-up is on; otherwise it stops.
    func updateMapLocator(ask: Bool = false) {
        let want = !Viewer.on && coverage.visible && UIApplication.shared.applicationState != .background
            && !connected && (mapFollow || mapHeadingUp)
        if want { mapLocator.start(heading: mapHeadingUp, ask: ask) } else { mapLocator.stop() }
    }

    // MARK: Viewer (Mac)

    /// The Mac's start: only the Map and the CoreScope settings. No companion, GPS, broker,
    /// queue or upload is started; the map opens where it was left (or over the nodes).
    private func startViewer() {
        dbg("viewer mode (Mac): map only, nothing is captured or sent", .st)
        tab = .map
        if let c = Viewer.parseCamera(store.getItem(Viewer.cameraKey)) {
            jumpMap(lat: c.lat, lon: c.lon, zoom: c.zoom)
        } else {
            coverage.onFirstNodes = { [weak self] pts in
                guard let self, Viewer.parseCamera(self.store.getItem(Viewer.cameraKey)) == nil,
                      let c = Viewer.startCenter(pts) else { return }
                self.jumpMap(lat: c.lat, lon: c.lon, zoom: Viewer.startZoom)
            }
        }
        #if DEBUG
        if let c = UserDefaults.standard.string(forKey: "mapCenter")?.split(separator: ",").compactMap({ Double($0) }), c.count == 2 {
            let z = UserDefaults.standard.double(forKey: "mapZoom")
            jumpMap(lat: c[0], lon: c[1], zoom: z > 0 ? z : 12)
        }
        if UserDefaults.standard.string(forKey: "startTab") == "settings" { tab = .settings }
        #endif
        NetworkMonitor.shared.onOnline = { [weak self] in self?.coverage.reload(); self?.coverage.loadNodes() }
        NetworkMonitor.shared.start()
    }

    /// Both maps to a place (no "you": the viewer has no position).
    func jumpMap(lat: Double, lon: Double, zoom: Double) {
        let cc = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        liveMap.osm.view.setCenter(cc, zoomLevel: zoom, animated: false)
        liveMap.web.jump(to: cc, zoomGL: zoom, bearing: 0)
    }

    /// The viewer keeps where the map is, for the next start.
    /// The "stop after the companion is gone" minutes. Stored as linkLossStopMin until Dec 2026,
    /// where 0 meant "never"; now 0 means "at once". A number of minutes carries over, a 0 can
    /// not (it would turn into the opposite).
    static func storedLinkLossStop(new: String?, old: String?) -> Int? {
        if let v = new.flatMap(Int.init) { return v }
        if let v = old.flatMap(Int.init), v > 0 { return v }
        return nil
    }

    /// Where the map is (and on the phone whether it follows "you"), for the next start.
    func saveViewerCamera() {
        let c = liveMap.camera
        let v = String(format: "%.5f,%.5f,%.2f", c.lat, c.lon, c.zoom)
        if Viewer.on { store.setItem(Viewer.cameraKey, v); return }
        store.setItem(Self.mapCameraKey, v)
        store.setItem(Self.mapFollowKey, liveMap.follow ? "1" : "0")
    }
    static let mapCameraKey = "hexhound.map.camera"
    static let mapFollowKey = "hexhound.map.follow"

    /// The phone's start: moved away from "you" last time, the map opens there, not
    /// following; following, it opens on the first GPS fix as always.
    private func restoreMapView() {
        guard store.getItem(Self.mapFollowKey) == "0", let c = Viewer.parseCamera(store.getItem(Self.mapCameraKey)) else { return }
        liveMap.holdView(lat: c.lat, lon: c.lon, zoom: c.zoom)
    }

    // MARK: Debug log (app.js dbg)

    /// One formatter for every log line (a new one per line cost more than the line).
    private static let logTime: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    func dbg(_ msg: String, _ level: LogLevel = .st) {
        logSeq += 1
        #if DEBUG
        print("HHLOG " + msg)   // the same line on the Xcode / devicectl console (checks on a USB phone)
        #endif
        var l = logStore.lines
        l.insert(LogLine(id: logSeq, text: "[" + Self.logTime.string(from: Date()) + "] " + msg, level: level), at: 0)
        if l.count > Self.logLineCap { l.removeLast(l.count - Self.logLineCap) }
        logStore.lines = l
    }

    func clearLog() { logStore.lines = [] }

    /// Sets a published value only when it changes: every assignment to an @Published
    /// property redraws every view watching AppModel, even with the same value.
    func update<T: Equatable>(_ key: ReferenceWritableKeyPath<AppModel, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    // MARK: Scene phase (visibilitychange)

    func scenePhaseChanged(_ phase: ScenePhase) {
        liveActivity.appOnScreen = phase == .active
        switch phase {
        case .background:
            if inBackground { return }
            inBackground = true
            saveViewerCamera()
            dbg(connected ? "app in the background (screen off or another app), capture goes on" : "app in the background", .st)
            bgSpell = connected ? Background.startSpell(nowMs()) : nil
            // off screen: no tries; back on screen, a drive stopped by hand may connect again
            autoConnectTask?.cancel()
            autoConnectTask = nil
            autoConnectHeld = false
        case .active:
            showPendingDriveSummary()
            if didStart { maybeAutoConnect() }   // back on screen, not only at launch
            guard inBackground else { return }
            inBackground = false
            dbg("app on screen again", .st)
            if connected { gpsFollowLink(bleLinkUp(), nowMs()) }
            if let s = Background.endSpell(bgSpell, now: nowMs()) {
                dbg("background \(Int((s.ms / 1000).rounded()))s: \(s.saved) saved, \(s.skipped) not saved (GPS fix too old)", s.skipped > 0 ? .no : .st)
                if s.skipped > 0 { bgChip = tr("chip.bg.fmt", durText(s.ms / 1000), s.saved, s.skipped) }
            }
            bgSpell = nil
            Task { await renderStatusStrip() }
        default: break
        }
    }

    /// A fix may stamp a reception only while fresh (30 s) and from this drive. In front as
    /// well as in the background: GPS reports every second, also when parked, so an older
    /// one means iOS stopped delivering them and the phone may be far away by now.
    func currentFix() -> Fix? { Background.usableFix(gps.captureFix, now: nowMs(), hidden: true) }

    // MARK: Settings toggles

    func setSound(_ on: Bool) {
        soundEnabled = on
        if on { beeper.beep() }
    }

    func setMsgSound(_ on: Bool) {
        msgSound = on
        if on { beeper.chime() }
    }

    func dismissMsgChip() {
        msg.wait.clearCount()
        renderMsgChip()
    }

    // MARK: Helpers

    func short(_ k: String) -> String { String(k.prefix(12)) + "…" }

    /// JS `String(number)` / `'' + number` for log lines (null prints "null").
    func js(_ d: Double?) -> String { d.map { JSONValue.formatNumber($0) } ?? "null" }
    func js(_ i: Int?) -> String { i.map(String.init) ?? "null" }
}

/// The debug log (AppModel.dbg), watched only by the log screen.
@MainActor
final class LogStore: ObservableObject {
    @Published var lines: [LogLine] = []
}

/// The Nerd tab's numbers (AppModel.nerd), watched only by the Nerd tab.
@MainActor
final class NerdStore: ObservableObject {
    @Published var stats = NerdStats()
}

