// HexHound on Apple TV: CoreScope's map on the big screen. Coverage cells, nodes, a node's
// neighbours and reach, and live packets, read from the CoreScope address entered in
// Settings. Nothing is captured or sent: no companion, no GPS, no MQTT broker. The map is
// Apple's MapKit (MapLibre has no tvOS build), so there is no 3D view.
//
// Speed: the map is a UIKit MKMapView (TVMapKitView) fed by this model. Coverage cells are
// drawn by one overlay renderer, not thousands of SwiftUI shapes; live packets go straight
// to their own renderer (onLive), so a busy feed never re-runs SwiftUI. The feed's JSON is
// read off the main thread.
import Foundation
import HexHoundKit
import MapKit
import SwiftUI

@MainActor
final class TVMapModel: ObservableObject {
    static let baseKey = "hexhound.tv.corescope"
    static let cameraKey = "hexhound.tv.camera"
    static let favoritesKey = "hexhound.tv.favorites"
    /// Never more node pins than this on screen (MapKit annotations are views).
    static let maxPins = 250
    /// How near the crosshair a pin must be to count as under it (screen points).
    static let hoverRadius: CGFloat = 60
    /// Never more coverage cells than this.
    static let maxCells = 2500
    /// How long a live packet stays on the map, in seconds.
    nonisolated static let liveS = 4.0
    static let sidebarWidth: CGFloat = 600
    static let cardWidth: CGFloat = 780
    static let screenWidth: Double = 1920
    /// While a card is open the map shows left of it: the middle of that part, as a share
    /// of the screen width right of the left edge.
    static var openMiddle: Double { (screenWidth - Double(cardWidth) - 40) / 2 / screenWidth }

    /// A live packet's route and when it arrived.
    struct LivePath: Identifiable {
        let id = UUID()
        let points: [CLLocationCoordinate2D]
        /// The packet type's colour, "#rrggbb".
        let hex: String
        let at: Date
    }

    // Settings, each kept across launches.
    @Published var address: String { didSet { save(address, Self.baseKey); if base != oldValue { reload() } } }
    @Published var showCoverage: Bool { didSet { save(showCoverage, "hexhound.tv.coverage"); scheduleCoverage(0) } }
    @Published var coverageDays: Int { didSet { save(coverageDays, "hexhound.tv.days"); loaded = nil; scheduleCoverage(0) } }
    @Published var showNodes: Bool { didSet { save(showNodes, "hexhound.tv.nodes"); refreshPins() } }
    @Published var showNeighbors: Bool { didSet { save(showNeighbors, "hexhound.tv.neighbors"); loadNeighbors() } }
    @Published var showLive: Bool { didSet { save(showLive, "hexhound.tv.live"); updateLive() } }
    /// As on the phone's layers menu: dead spots, groups when zoomed out, the pin labels,
    /// the important links (ranked, top N), and the dark or light map.
    @Published var showGaps: Bool { didSet { save(showGaps, "hexhound.tv.gaps"); loaded = nil; if !showGaps { gaps = [] }; scheduleCoverage(0) } }
    @Published var cluster: Bool { didSet { save(cluster, "hexhound.tv.cluster"); refreshPins() } }
    @Published var nodeLabel: NodeLabelMode { didSet { save(nodeLabel.rawValue, "hexhound.tv.label") } }
    @Published var showLinks: Bool { didSet { save(showLinks, "hexhound.tv.links"); loadLinks() } }
    @Published var linkRank: LinkRank { didSet { save(linkRank.rawValue, "hexhound.tv.links.rank"); rankLinks() } }
    @Published var linkTop: Int { didSet { save(linkTop, "hexhound.tv.links.top"); rankLinks() } }
    @Published var dark: Bool { didSet { save(dark, "hexhound.tv.dark") } }
    /// The app's own look, as on the phone (dark unless chosen otherwise).
    @Published var appearance: Appearance { didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "hexhound.tv.appearance") } }
    @Published private(set) var gaps: [CoverageGapCell] = [] { didSet { coverageVersion &+= 1 } }
    @Published private(set) var importantLinks: [RankedLink] = []
    /// Nodes grouped on the map when zoomed out (with the pins that stay single).
    struct Group: Identifiable, Equatable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let count: Int
        static func == (a: Group, b: Group) -> Bool { a.id == b.id && a.count == b.count }
    }
    @Published private(set) var groups: [Group] = []
    @Published private(set) var favorites: [String]

    @Published private(set) var nodes: [MeshNode] = []
    /// The nodes shown as pins: those in view (repeaters first), the open node and favourites.
    @Published private(set) var pins: [MeshNode] = []
    @Published private(set) var cells: [CoverageCell] = [] { didSet { coverageVersion &+= 1 } }
    /// Counts up with every new set of cells or dead spots: the map redraws its coverage
    /// only then (comparing thousands of cells on every update would cost more).
    private(set) var coverageVersion = 0
    @Published private(set) var neighbors: [MeshNeighbor]?
    @Published private(set) var status = ""
    @Published private(set) var statusIsError = false
    /// Where the map should go: the map view moves when the id changes.
    struct CameraRequest: Equatable {
        let id: Int
        let region: MKCoordinateRegion
        let animated: Bool
        /// A point that must end up under the crosshair (an opened node).
        var anchor: CLLocationCoordinate2D?
        static func == (a: CameraRequest, b: CameraRequest) -> Bool { a.id == b.id }
    }
    @Published private(set) var cameraRequest: CameraRequest?
    private var cameraSeq = 0
    func move(to r: MKCoordinateRegion, animated: Bool = true, anchor: CLLocationCoordinate2D? = nil) {
        cameraSeq += 1
        cameraRequest = CameraRequest(id: cameraSeq, region: r, animated: animated, anchor: anchor)
    }
    /// The node under the map's crosshair (a click opens it).
    @Published var hover: MeshNode?
    /// Every node the crosshair can mean, when several lie on each other (nearest first).
    @Published var hoverAll: [MeshNode] = []
    /// The list to choose from after a click on such a spot.
    @Published var choices: [MeshNode] = []

    /// A click on the map: the node under the crosshair opens, several are listed first (A to Z),
    /// and where there is none the map zooms in.
    func clickMap() {
        if hoverAll.count > 1 {
            choices = hoverAll.sorted { $0.label(.name).localizedCaseInsensitiveCompare($1.label(.name)) == .orderedAscending }
        } else if let h = hover { open(h) } else { zoom(0.5) }
    }
    /// The live view fills the screen (TVLiveView); it keeps the feed open on its own.
    @Published var liveViewOpen = false { didSet { if liveViewOpen != oldValue { updateLive(); if liveViewOpen { publishStatsNow() } } } }
    /// The live view's numbers, refreshed once a second (its own object: only it redraws).
    let liveStats = TVLiveStatsStore()
    /// Counts up when Menu on the map asks the sidebar to take the focus back.
    @Published var sidebarFocusRequest = 0
    /// Settings: open the live view when the app starts (a TV left on as a mesh dashboard).
    @Published var startInLive: Bool { didSet { save(startInLive, "hexhound.tv.startLive") } }
    private var startChecked = false

    /// At launch only: the live view when chosen in Settings.
    func openLiveAtStartIfWanted() {
        guard !startChecked else { return }
        startChecked = true
        if startInLive { liveViewOpen = true }
        #if DEBUG
        if store.bool(forKey: "tvLive") { liveViewOpen = true }   // -tvLive YES (screenshots)
        #endif
    }
    @Published var selected: MeshNode? {
        didSet {
            guard selected?.pubkey != oldValue?.pubkey else { return }
            page.show(selected)
            loadNeighbors()
            refreshPins()
        }
    }

    /// The open node's card (the phone's tabs). It reads the address that is current.
    lazy var page: NodePageModel = {
        let p = NodePageModel(http: http, base: { [weak self] in self?.base ?? "" })
        p.lookup = { [weak self] k in self?.index[k] }
        p.open = { [weak self] n in self?.open(n) }
        p.onChange = { [weak self] in self?.objectWillChange.send() }
        p.onReach = { [weak self] r, n in self?.fitReach(r, n) }
        return p
    }()
    let http: HTTPClient
    private let store = UserDefaults.standard
    private(set) var region: MKCoordinateRegion?
    private var index: [String: MeshNode] = [:]
    private var observerIndex: [String: MeshNode] = [:]
    private var nodesTask: Task<Void, Never>?
    private var coverageTask: Task<Void, Never>?
    private var neighborsTask: Task<Void, Never>?
    private var loaded: (filters: String, res: Int, area: CoverageBBox)?
    private var edges: [MeshEdge]?
    private var linksTask: Task<Void, Never>?
    private let socket = LiveSocket()
    private var dedupe = LiveDeduper()
    private var sweep: Task<Void, Never>?
    private var active = true

    init(http: HTTPClient = URLSessionHTTPClient()) {
        let s = UserDefaults.standard
        func bool(_ k: String, _ d: Bool) -> Bool { s.object(forKey: k) == nil ? d : s.bool(forKey: k) }
        self.http = http
        address = s.string(forKey: Self.baseKey) ?? ""
        showCoverage = bool("hexhound.tv.coverage", true)
        coverageDays = [1, 7, 30].contains(s.integer(forKey: "hexhound.tv.days")) ? s.integer(forKey: "hexhound.tv.days") : 7
        showNodes = bool("hexhound.tv.nodes", true)
        showNeighbors = bool("hexhound.tv.neighbors", true)
        showLive = bool("hexhound.tv.live", false)
        showGaps = bool("hexhound.tv.gaps", false)
        cluster = bool("hexhound.tv.cluster", true)
        nodeLabel = NodeLabelMode(rawValue: s.string(forKey: "hexhound.tv.label") ?? "") ?? .name
        showLinks = bool("hexhound.tv.links", false)
        linkRank = LinkRank(rawValue: s.string(forKey: "hexhound.tv.links.rank") ?? "") ?? .usefulness
        linkTop = s.integer(forKey: "hexhound.tv.links.top") > 0 ? s.integer(forKey: "hexhound.tv.links.top") : MeshLinks.topDefault
        dark = bool("hexhound.tv.dark", true)
        appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "hexhound.tv.appearance") ?? "") ?? .dark
        favorites = s.stringArray(forKey: Self.favoritesKey) ?? []
        startInLive = bool("hexhound.tv.startLive", false)
        socket.onMessage = { [weak self] t in self?.received(t) }
        if let c = Self.parseCamera(s.string(forKey: Self.cameraKey)) { move(to: c, animated: false) }
        #if DEBUG
        if let a = s.string(forKey: "tvBase") { address = a }
        #endif
    }

    /// CoreScope's origin ("https://map.example.org"), "" while none is entered.
    var base: String { ConfigLoader.webOrigin(address.trimmingCharacters(in: .whitespaces)) }

    private func save(_ v: Any, _ k: String) { store.set(v, forKey: k) }

    // MARK: Lifecycle

    /// The app came to the front (or went away): the live feed only runs while it is watched.
    func setActive(_ on: Bool) {
        active = on
        updateLive()
        if !on { liveBlips = [] }
        if on && nodes.isEmpty { reload() }
    }

    /// Everything again from CoreScope (a new address).
    func reload() {
        nodesTask?.cancel(); coverageTask?.cancel(); neighborsTask?.cancel(); linksTask?.cancel()
        nodes = []; index = [:]; observerIndex = [:]; pins = []; groups = []; cells = []; gaps = []; neighbors = nil; loaded = nil
        edges = nil; importantLinks = []
        selected = nil
        socket.stop(); livePaths = []; onLive?()
        let b = base
        guard !b.isEmpty else { status = tr("tv.noServer"); statusIsError = true; return }
        status = tr("search.loading"); statusIsError = false
        let http = self.http
        nodesTask = Task { @MainActor [weak self] in
            do {
                let list = try await MeshNodes.fetchAll(http: http, base: b)
                guard let self, !Task.isCancelled, self.base == b else { return }
                self.setNodes(list)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.statusIsError = true
                self.status = tr("map.nodes.error.fmt", (error as? CoverageError)?.description ?? "\(error)")
            }
        }
        scheduleCoverage(0)
        updateLive()
    }

    /// Repeaters among the nodes (the live view).
    private(set) var repeaterCount = 0

    private func setNodes(_ list: [MeshNode]) {
        nodes = list
        repeaterCount = list.filter { $0.role == "repeater" }.count
        index = Dictionary(list.map { ($0.pubkey, $0) }, uniquingKeysWith: { a, _ in a })
        observerIndex = Dictionary(list.map { (String($0.pubkey.prefix(16)), $0) }, uniquingKeysWith: { a, _ in a })
        statusIsError = false
        status = tr("map.nodes.fmt", list.count)
        // The first start: over the middle of the mesh.
        if region == nil, Self.parseCamera(store.string(forKey: Self.cameraKey)) == nil, !list.isEmpty {
            let lats = list.map(\.lat).sorted(), lons = list.map(\.lon).sorted()
            let c = CLLocationCoordinate2D(latitude: lats[lats.count / 2], longitude: lons[lons.count / 2])
            move(to: MKCoordinateRegion(center: c, span: MKCoordinateSpan(latitudeDelta: 1.2, longitudeDelta: 2)), animated: false)
        }
        #if DEBUG
        if let k = store.string(forKey: "tvOpen"), let n = list.first(where: { $0.pubkey.hasPrefix(k) || $0.name == k }) {
            open(n)
            if let t = store.string(forKey: "nodeTab").flatMap(NodePageModel.Tab.init(rawValue:)) { page.tab = t }
        }
        #endif
        refreshPins()
        loadLinks()
    }

    // MARK: Important links

    /// CoreScope's neighbour graph, once per server, ranked like the phone's links layer.
    private func loadLinks() {
        guard showLinks else { importantLinks = []; return }
        if edges != nil { rankLinks(); return }
        let b = base
        guard !b.isEmpty, linksTask == nil else { return }
        let http = self.http
        linksTask = Task { @MainActor [weak self] in
            var e: [MeshEdge]?, why = ""
            do { e = try await MeshLinks.fetchGraph(http: http, base: b) } catch { why = (error as? CoverageError)?.description ?? "\(error)" }
            guard let self else { return }
            self.linksTask = nil
            guard !Task.isCancelled, self.base == b else { return }
            if e == nil { self.statusIsError = true; self.status = tr("map.links.error.fmt", why) }
            self.edges = e ?? []
            self.rankLinks()
        }
    }

    private func rankLinks() {
        guard showLinks, let e = edges else { importantLinks = []; return }
        importantLinks = MeshLinks.top(e, nodes: index, rank: linkRank, top: linkTop)
    }

    // MARK: Camera

    /// The map stopped moving: new pins, new coverage.
    func cameraChanged(_ r: MKCoordinateRegion) {
        region = r
        store.set(String(format: "%.5f,%.5f,%.5f,%.5f", r.center.latitude, r.center.longitude, r.span.latitudeDelta, r.span.longitudeDelta),
                  forKey: Self.cameraKey)
        refreshPins()
        scheduleCoverage(400)
    }

    static func parseCamera(_ s: String?) -> MKCoordinateRegion? {
        guard let p = s?.split(separator: ",").compactMap({ Double($0) }), p.count == 4,
              (-90...90).contains(p[0]), (-180...180).contains(p[1]), p[2] > 0, p[3] > 0 else { return nil }
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: p[0], longitude: p[1]),
                                  span: MKCoordinateSpan(latitudeDelta: min(p[2], 160), longitudeDelta: min(p[3], 340)))
    }

    /// Zoom in (factor < 1) or out around the centre.
    func zoom(_ factor: Double) {
        guard let r = region else { return }
        let s = MKCoordinateSpan(latitudeDelta: min(160, max(0.002, r.span.latitudeDelta * factor)),
                                 longitudeDelta: min(340, max(0.002, r.span.longitudeDelta * factor)))
        move(to: MKCoordinateRegion(center: r.center, span: s))
    }

    /// Move the view by a share of its size (dx right, dy up).
    func pan(dx: Double, dy: Double) {
        guard let r = region else { return }
        let c = CLLocationCoordinate2D(latitude: max(-85, min(85, r.center.latitude + dy * r.span.latitudeDelta)),
                                       longitude: r.center.longitude + dx * r.span.longitudeDelta)
        move(to: MKCoordinateRegion(center: c, span: r.span))
    }

    /// The web map zoom level of a view this wide (for the coverage grid).
    static func zoomLevel(lonDelta: Double, widthPx: Double = 1920) -> Int {
        guard lonDelta > 0 else { return 18 }
        return Int(log2(widthPx * 360 / (256 * lonDelta)).rounded())
    }

    static func bbox(_ r: MKCoordinateRegion) -> CoverageBBox {
        CoverageBBox(minLat: max(-85, r.center.latitude - r.span.latitudeDelta / 2), minLon: max(-180, r.center.longitude - r.span.longitudeDelta / 2),
                     maxLat: min(85, r.center.latitude + r.span.latitudeDelta / 2), maxLon: min(180, r.center.longitude + r.span.longitudeDelta / 2))
    }

    // MARK: Nodes

    /// The pins for the view: the open node, favourites, its neighbours, then repeaters
    /// before the rest, up to `maxPins`.
    func refreshPins() {
        refreshInView()
        let isGrouped = Self.liveGrouped(cluster: cluster, nodes: showNodes, region: region)
        if isGrouped != grouped { grouped = isGrouped; updateLive() }
        guard showNodes, let r = region else { pins = selected.map { [$0] } ?? []; return }
        let view = Self.bbox(r).padded(0.1)
        let keep = Set(favorites + [selected?.pubkey].compactMap { $0 } + (neighbors ?? []).map(\.pubkey))
        let inView = nodes.filter { view.contains(lat: $0.lat, lon: $0.lon) }
        let first = inView.filter { keep.contains($0.pubkey) }
        let rest = inView.filter { !keep.contains($0.pubkey) }.sorted { ($0.role == "repeater" ? 0 : 1) < ($1.role == "repeater" ? 0 : 1) }
        var out: [MeshNode]
        var g: [Group] = []
        if cluster, Self.zoomLevel(lonDelta: r.span.longitudeDelta) < Self.groupBelowZoom {
            // zoomed out: the nodes grouped, the ones kept (open, favourites) stay pins
            let (single, grouped) = Self.group(rest, region: r)
            out = first + single
            g = grouped
        } else {
            out = Array((first + rest).prefix(Self.maxPins))
        }
        if let s = selected, !out.contains(where: { $0.pubkey == s.pubkey }) { out.append(s) }
        if out.map(\.pubkey) != pins.map(\.pubkey) { pins = out }
        if g != groups { groups = g }
    }

    /// Below this zoom the nodes are grouped (the phone's zoom 8 on 512-point tiles).
    static let groupBelowZoom = 9
    /// The map shows groups now: live packets pause, as on the phone (their routes would run
    /// between nodes hidden inside the circles); zooming in starts them again.
    @Published private(set) var grouped = false
    static func liveGrouped(cluster: Bool, nodes: Bool, region r: MKCoordinateRegion?) -> Bool {
        guard cluster, nodes, let r else { return false }
        return zoomLevel(lonDelta: r.span.longitudeDelta) < groupBelowZoom
    }
    /// The grid the groups are made on: about 110 points of the screen per square.
    static let groupGrid = (cols: 16.0, rows: 9.0)

    /// Nodes that share a grid square become one group (at their middle, with their
    /// number); a square with one node keeps it as a pin.
    static func group(_ nodes: [MeshNode], region r: MKCoordinateRegion) -> (single: [MeshNode], groups: [Group]) {
        let w = r.span.longitudeDelta / groupGrid.cols, h = r.span.latitudeDelta / groupGrid.rows
        guard w > 0, h > 0 else { return (nodes, []) }
        var squares: [String: [MeshNode]] = [:]
        var order: [String] = []
        for n in nodes {
            let k = "\(Int(floor(n.lon / w))):\(Int(floor(n.lat / h)))"
            if squares[k] == nil { order.append(k) }
            squares[k, default: []].append(n)
        }
        var single: [MeshNode] = [], groups: [Group] = []
        for k in order {
            let list = squares[k]!
            if list.count == 1 { single.append(list[0]); continue }
            let lat = list.map(\.lat).reduce(0, +) / Double(list.count), lon = list.map(\.lon).reduce(0, +) / Double(list.count)
            groups.append(Group(id: k, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), count: list.count))
        }
        return (single, groups)
    }

    /// The nodes in view, by name (the sidebar list). Sorted once per camera move or node
    /// list, not on every redraw.
    @Published private(set) var nodesInView: [MeshNode] = []

    private func refreshInView() {
        guard let r = region else { if !nodesInView.isEmpty { nodesInView = [] }; return }
        let view = Self.bbox(r)
        let list = nodes.filter { view.contains(lat: $0.lat, lon: $0.lon) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if list.map(\.pubkey) != nodesInView.map(\.pubkey) { nodesInView = list }
    }

    func search(_ text: String, limit: Int = 60) -> [MeshNode] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return Array(nodes.filter { $0.name.lowercased().contains(q) || $0.pubkey.hasPrefix(q) || $0.hash.lowercased() == q }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.prefix(limit))
    }

    /// Opens a node: its card, centred on the map.
    func open(_ n: MeshNode) {
        let wasOpen = selected != nil
        selected = n
        // The sidebar goes away when a card opens, so the map grows to the full width.
        var span = region?.span ?? MKCoordinateSpan(latitudeDelta: 0.3, longitudeDelta: 0.8)
        if !wasOpen { span.longitudeDelta *= Self.screenWidth / (Self.screenWidth - Double(Self.sidebarWidth)) }
        if span.latitudeDelta > 0.5 { span = MKCoordinateSpan(latitudeDelta: 0.3, longitudeDelta: 0.8) }
        show(n.position, span: span)
    }

    /// The longitude span MapKit really shows for a region on the full-width map: it widens
    /// the narrower side to the screen's 16:9 (in Mercator, a degree of longitude is
    /// cos(lat) of a degree of latitude on screen).
    static func shownLonSpan(_ s: MKCoordinateSpan, lat: Double) -> Double {
        max(s.longitudeDelta, s.latitudeDelta * (16.0 / 9) / max(0.1, cos(lat * .pi / 180)))
    }

    /// Puts a point in the middle of the map left of the card.
    private func show(_ p: LatLon, span: MKCoordinateSpan) {
        let c = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon + Self.shownLonSpan(span, lat: p.lat) * (0.5 - Self.openMiddle))
        move(to: MKCoordinateRegion(center: c, span: span), anchor: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
    }

    func node(_ pubkey: String) -> MeshNode? { index[pubkey] }

    // MARK: Favourites

    func isFavorite(_ n: MeshNode) -> Bool { favorites.contains(n.pubkey) }

    func toggleFavorite(_ n: MeshNode) {
        if let i = favorites.firstIndex(of: n.pubkey) { favorites.remove(at: i) } else { favorites.append(n.pubkey) }
        store.set(favorites, forKey: Self.favoritesKey)
        refreshPins()
    }

    var favoriteNodes: [MeshNode] {
        favorites.compactMap { index[$0] }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Neighbours and reach

    private func loadNeighbors() {
        neighborsTask?.cancel()
        neighbors = nil
        let b = base
        guard showNeighbors, let n = selected, !b.isEmpty else { return }
        let http = self.http
        neighborsTask = Task { @MainActor [weak self] in
            let list = (try? await MeshLinks.fetchNeighbors(http: http, base: b, pubkey: n.pubkey)) ?? []
            guard let self, !Task.isCancelled, self.selected?.pubkey == n.pubkey else { return }
            self.neighbors = list
            self.refreshPins()
        }
    }

    /// The lines from the open node: its reach links while the reach tab shows, else its
    /// neighbours (strongest brightest).
    struct Line: Identifiable {
        let id: String
        let a: CLLocationCoordinate2D, b: CLLocationCoordinate2D
        let color: Color
        let width: CGFloat
    }

    var lines: [Line] {
        guard let n = selected else { return [] }
        let from = CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon)
        if let r = page.reachShown {
            return r.links.filter { page.reachOneWay || $0.tier != .oneWay }.compactMap { l in
                guard let p = l.position ?? index[l.pubkey]?.position else { return nil }
                return Line(id: "r" + l.pubkey, a: from, b: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                            color: Self.tierColor(l.tier), width: l.tier == .strong ? 5 : 3)
            }
        }
        guard showNeighbors, let list = neighbors else { return [] }
        let top = list.map(\.score).max() ?? 1
        return list.compactMap { nb in
            guard let o = index[nb.pubkey] else { return nil }
            let k = top > 0 ? nb.score / top : 0
            return Line(id: "n" + nb.pubkey, a: from, b: CLLocationCoordinate2D(latitude: o.lat, longitude: o.lon),
                        color: Theme.accent.opacity(0.35 + 0.65 * k), width: 2 + 4 * k)
        }
    }

    static func tierColor(_ t: ReachTier) -> Color {
        switch t {
        case .strong: Color(hex: "#22a34a")
        case .medium: Color(hex: "#d4a017")
        case .weak: Color(hex: "#dc3545")
        case .oneWay: Color(hex: "#8a8f98")
        }
    }

    /// Brings a reach answer into view: the node and every link end.
    private func fitReach(_ r: NodeReach, _ n: MeshNode) {
        let pts = [n.position] + r.links.compactMap { $0.position ?? index[$0.pubkey]?.position }
        guard pts.count > 1 else { return }
        let lats = pts.map(\.lat), lons = pts.map(\.lon)
        let visible = 2 * Self.openMiddle   // the share of the width left of the card
        let s = MKCoordinateSpan(latitudeDelta: max(0.05, (lats.max()! - lats.min()!) * 1.3),
                                 longitudeDelta: max(0.1, (lons.max()! - lons.min()!) * 1.3 / visible))
        show(LatLon(lat: (lats.min()! + lats.max()!) / 2, lon: (lons.min()! + lons.max()!) / 2), span: s)
    }

    // MARK: Coverage

    private func scheduleCoverage(_ delayMs: UInt64) {
        coverageTask?.cancel()
        coverageTask = Task { @MainActor [weak self] in
            if delayMs > 0 { try? await Task.sleep(nanoseconds: delayMs * 1_000_000) }
            guard let self, !Task.isCancelled else { return }
            await self.loadCoverage()
        }
    }

    private func loadCoverage() async {
        let b = base
        guard showCoverage, !b.isEmpty, let r = region else { if !showCoverage { cells = []; gaps = [] }; return }
        let view = Self.bbox(r)
        let res = ScreenHexGrid.resForZoom(Self.zoomLevel(lonDelta: r.span.longitudeDelta))
        let filters = "\(b)|\(coverageDays)|\(showGaps)"
        if let l = loaded, l.filters == filters, l.res == res, l.area.contains(view) { return }
        let area = view.padded(0.5)
        do {
            let a = try await RxCoverage.fetch(http: http, base: b, bbox: area, zoom: res, days: coverageDays, rx: nil, gaps: showGaps)
            if Task.isCancelled { return }
            loaded = (filters, res, area)
            cells = Array(a.cells.prefix(Self.maxCells))
            gaps = showGaps ? Array(a.gaps.prefix(Self.maxCells)) : []
        } catch let e as CoverageError {
            if Task.isCancelled { return }
            if e.kind == .notEnabled { cells = [] }
            statusIsError = true
            status = e.kind == .notEnabled ? tr("cov.notEnabled") : tr("cov.error.fmt", e.description)
        } catch {}
    }

    // MARK: Live packets

    /// The feed runs while someone looks: the map's live layer (not while grouped) or the
    /// live view, and only with the app in front.
    private func updateLive() {
        let mapLive = showLive && !grouped
        guard mapLive || liveViewOpen, active, let url = LiveFeed.url(base: base) else {
            socket.stop(); sweep?.cancel(); sweep = nil
            if !livePaths.isEmpty { livePaths = []; onLive?() }
            return
        }
        if !mapLive, !livePaths.isEmpty { livePaths = []; onLive?() }
        socket.start(url)
        guard sweep == nil else { return }
        // Four times a second: old routes go and the live renderer redraws their fade;
        // once a second the live view's numbers.
        sweep = Task { @MainActor [weak self] in
            var n = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self else { return }
                n += 1
                if !self.livePaths.isEmpty {
                    let now = Date()
                    self.livePaths.removeAll { now.timeIntervalSince($0.at) > Self.liveS }
                    self.onLive?()
                }
                if n % 4 == 0, self.liveViewOpen { self.liveStats.publish(self.stats, blips: self.liveBlips) }
            }
        }
    }

    /// The live routes now (read by the map's live renderer through onLive).
    private(set) var livePaths: [LivePath] = []
    /// Called when the live routes change or fade: the map redraws only its live layer.
    var onLive: (() -> Void)?
    private var stats = LiveStats()
    /// Points of the last packets, for the live view's radar blips.
    private(set) var liveBlips: [LiveBlip] = []

    /// How strong a live route still shows (1 new, 0 gone): fades out, faster at the end.
    nonisolated static func liveOpacity(age: Double) -> Double {
        let f = max(0, 1 - age / liveS)
        return 0.95 * f * f
    }

    /// A message from the feed: read off the main thread (a busy mesh sends many a
    /// second), then only the result comes back here.
    private func received(_ text: String) {
        guard !index.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let p = LiveFeed.parse(text) else { return }
            await self?.handle(p)
        }
    }

    private func handle(_ p: LivePacket) {
        guard !index.isEmpty else { return }
        let idx = index, obs = observerIndex
        let observer = obs[String(p.observer.prefix(16))]
        // the live view's numbers: every packet, wherever it is
        var keys = p.hops.compactMap { $0 }
        if let s = p.sender { keys.append(s) }
        if let o = observer { keys.append(o.pubkey) }
        let fromKey = p.sender ?? p.hops.compactMap { $0 }.first
        func name(_ k: String?) -> String? { k.flatMap { idx[$0] }.map { $0.name.isEmpty ? $0.hash : $0.name } }
        stats.add(type: p.type, keys: keys, from: name(fromKey), heardBy: observer.map { $0.name.isEmpty ? $0.hash : $0.name },
                  hops: p.hops.count, now: Date().timeIntervalSince1970)
        guard let route = LiveFeed.route(p, position: { k in idx[k]?.position },
                                         observer: { o in obs[String(o.prefix(16))].map { ($0.pubkey, $0.position) } }),
              dedupe.isNew(route.key) else { return }
        if liveViewOpen {
            let now = Date()
            liveBlips.removeAll { now.timeIntervalSince($0.at) > 6 }
            for pt in route.points { liveBlips.append(LiveBlip(pos: pt, at: now, hex: LiveFeed.color(p.type))) }
            if liveBlips.count > 300 { liveBlips.removeFirst(liveBlips.count - 300) }
        }
        guard showLive, !grouped, let r = region else { return }
        let view = Self.bbox(r).padded(1)
        guard route.points.contains(where: { view.contains(lat: $0.lat, lon: $0.lon) }) else { return }
        if livePaths.count > 80 { livePaths.removeFirst(livePaths.count - 80) }
        livePaths.append(LivePath(points: route.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                                  hex: LiveFeed.color(p.type), at: Date()))
        onLive?()
    }

    /// The live view opened: its numbers at once.
    func publishStatsNow() { liveStats.publish(stats, blips: liveBlips) }
}

/// A point a live packet passed, for the live view's radar.
struct LiveBlip: Sendable {
    let pos: LatLon
    let at: Date
    let hex: String
}

/// The live view's numbers (TVMapModel.liveStats), refreshed once a second.
@MainActor
final class TVLiveStatsStore: ObservableObject {
    @Published private(set) var stats = LiveStats()
    @Published private(set) var blips: [LiveBlip] = []
    @Published private(set) var now = Date()
    func publish(_ s: LiveStats, blips b: [LiveBlip]) {
        var s = s
        now = Date()
        s.prune(now.timeIntervalSince1970)
        stats = s
        blips = b
    }
}
