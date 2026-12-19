// Loads the coverage CoreScope already knows for the visible map area and hands it to
// LiveMap. Fetched when the map settles (debounced, so a pan does not fire a request per
// frame), the request before it cancelled. Each request covers the view plus half a screen
// on every side; while the view stays inside that (small pans, the map following GPS while
// driving) nothing is fetched again. Only while the Map tab is on screen and the app is in
// the foreground — the map follows GPS in the background too, which must not cost data.
//
// Choices (kept across launches): whose coverage — everyone's or only this companion's
// (rx=<key>, the companion connected last) —, how many days back (1/7/30), and whether to
// show dead spots (cells driven without hearing anything; CoreScope needs RF samples on).
//
// CoreScope's nodes (switch, off by default): every node with a position heard in the last
// 30 days, as dots in their role's colour. Fetched once when switched on or the Map opens,
// again at most every 10 minutes while the Map stays open; kept while it is closed.
//
// Live packets (switch, off by default): CoreScope's live feed as moving lines from node to
// node. Needs the node list for the positions (loaded even with the dots switched off). The
// feed is open only while the Map is on screen and the app in front.
import HexHoundKit
import SwiftUI

@MainActor
final class CoverageLayer: ObservableObject {
    /// The CoreScope coverage on the map now (the prediction compares against it).
    private(set) var lastAnswer: CoverageAnswer? { didSet { onAnswer?() } }
    var onAnswer: (() -> Void)?

    enum Source: String, CaseIterable { case off, all, mine }

    @Published var source: Source { didSet { save(); reload() } }
    @Published var days: Int { didSet { save(); reload() } }
    @Published var gaps: Bool { didSet { save(); reload() } }
    @Published private(set) var status = ""
    @Published private(set) var statusIsError = false
    @Published private(set) var loading = false
    /// The cell tapped: its sheet is open and it is marked on the map.
    @Published var selected: CoverageCell? { didSet { if selected != oldValue { map.setSelectedCell(selected) } } }
    /// CoreScope's nodes on the map. Live packets, neighbours and important links build on
    /// them: switching the nodes off switches those off too, but keeps them as chosen, so
    /// switching the nodes on again brings them back.
    @Published var nodes: Bool {
        didSet {
            store.setItem("hexhound.map.nodes", nodes ? "1" : "0")
            if !nodes {
                holding = true
                live = false; neighbors = false; links = false
                holding = false
            } else if !oldValue {
                live = store.getItem("hexhound.map.live") == "1"
                neighbors = store.getItem("hexhound.map.neighbors") == "1"
                links = store.getItem("hexhound.map.links") == "1"
            }
            nodesLoaded = nil; loadNodes(); checkGrouped()
        }
    }
    /// Switching the nodes off: the switches built on them go off without being stored.
    private var holding = false
    @Published var live: Bool {
        didSet {
            if live && !nodes { live = false; return }
            if !holding { store.setItem("hexhound.map.live", live ? "1" : "0") }
            loadNodes(); updateLive()
        }
    }
    /// Tap a node: lines to its direct neighbours, and the list in its sheet.
    @Published var neighbors: Bool {
        didSet {
            if neighbors && !nodes { neighbors = false; return }
            if !holding { store.setItem("hexhound.map.neighbors", neighbors ? "1" : "0") }
            if !neighbors { neighborsTask?.cancel(); neighborsOf = nil; neighborList = nil; drawLinks() }
            else if let n = selectedNode { loadNeighbors(n) }
        }
    }
    /// The node whose neighbours are drawn, and them (nil: loading or none asked for).
    @Published private(set) var neighborsOf: MeshNode?
    @Published private(set) var neighborList: [MeshNeighbor]?
    @Published private(set) var neighborsError: String?
    private var neighborsTask: Task<Void, Never>?
    /// The most important links of the network (CoreScope's "Show important links").
    @Published var links: Bool {
        didSet {
            if links && !nodes { links = false; return }
            if !holding { store.setItem("hexhound.map.links", links ? "1" : "0") }
            if links { loadGraph() } else { graphTask?.cancel(); graphTask = nil; drawLinks() }
        }
    }
    @Published var linkRank: LinkRank { didSet { store.setItem("hexhound.map.links.rank", linkRank.rawValue); drawLinks() } }
    /// Nodes grouped into numbered circles when zoomed out (on by default).
    @Published var cluster: Bool { didSet { store.setItem("hexhound.map.cluster", cluster ? "1" : "0"); map.setCluster(cluster); checkGrouped() } }
    /// The map shows grouped nodes now: live packets are paused (they resume on zooming in).
    @Published private(set) var grouped = false
    /// Starred nodes (keys), for the search's quick list.
    @Published private(set) var favorites: Set<String> = []

    func isFavorite(_ n: MeshNode) -> Bool { favorites.contains(n.pubkey) }

    func toggleFavorite(_ n: MeshNode) {
        if !favorites.insert(n.pubkey).inserted { favorites.remove(n.pubkey) }
        store.setItem("hexhound.map.favorites", favorites.sorted().joined(separator: ","))
    }

    /// The starred nodes the node list has, names A–Z.
    var favoriteNodes: [MeshNode] {
        favorites.compactMap { nodeIndex[$0] }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// CoreScope's address (for opening its pages in the browser); "" without one.
    var webBase: String { base() }

    @Published var linkTop: Int { didSet { store.setItem("hexhound.map.links.top", String(linkTop)); drawLinks() } }
    private var graph: (base: String, at: Date, edges: [MeshEdge])?
    private var graphTask: Task<Void, Never>?
    static let graphRefreshS: TimeInterval = 30 * 60
    private let socket = LiveSocket()
    private var dedupe = LiveDeduper()
    private(set) var nodeList: [MeshNode] = []
    private var nodeIndex: [String: MeshNode] = [:]
    private var observerIndex: [String: MeshNode] = [:]   // by the first 16 hex of the key
    @Published private(set) var nodesStatus = ""
    @Published private(set) var nodesStatusIsError = false
    /// The node tapped: its sheet is open and it is marked on the map.
    /// A tapped link line: its two nodes and what CoreScope says about the pair.
    struct LinkPick: Equatable {
        let a: MeshNode
        let b: MeshNode
        /// From the neighbour list when the line is a neighbour line.
        var neighbor: MeshNeighbor?
        /// Importance relative to the top link (0–1) when it is an important link.
        var weight: Double?
        /// CoreScope's affinity for the pair from the neighbour graph (when the graph is loaded).
        var edgeScore: Double?
        /// Line of sight over the terrain (3D only; nil on the flat map).
        var los: LinkLos?
        /// Both directions' counts when it is a reach line.
        var reach: ReachLink?
        var distanceKm: Double { RadarGeo.distanceM(a.position, b.position) / 1000 }
        func joins(_ x: String, _ y: String) -> Bool { (a.pubkey == x && b.pubkey == y) || (a.pubkey == y && b.pubkey == x) }
    }
    @Published private(set) var selectedLink: LinkPick? {
        didSet {
            if selectedLink?.a != oldValue?.a || selectedLink?.b != oldValue?.b { map.setSelectedLink(selectedLink?.a, selectedLink?.b) }
        }
    }
    /// The important links drawn last (for the card of a tapped one).
    private var drawnTop: [RankedLink] = []

    /// A line was tapped: the first tap marks it and names both nodes; the same line again
    /// brings both nodes into view.
    func linkTapped(_ x: String, _ y: String) {
        if let s = selectedLink, s.joins(x, y) { fitLink(); return }
        guard let a = nodeIndex[x], let b = nodeIndex[y] else { return }
        var pick = LinkPick(a: a, b: b)
        if let c = neighborsOf, c.pubkey == x || c.pubkey == y {
            let other = c.pubkey == x ? y : x
            pick.neighbor = neighborList?.first { $0.pubkey == other }
        }
        pick.weight = drawnTop.first { ($0.a.pubkey == x && $0.b.pubkey == y) || ($0.a.pubkey == y && $0.b.pubkey == x) }?.weight
        if let r = reachShown, let c = selectedNode, c.pubkey == x || c.pubkey == y {
            let other = c.pubkey == x ? y : x
            pick.reach = r.links.first { $0.pubkey == other }
        }
        pick.edgeScore = graph?.edges.first { ($0.a == x && $0.b == y) || ($0.a == y && $0.b == x) }?.score
        selectedLink = pick
    }

    /// Both nodes of the tapped line in view (above the node sheet when it is open).
    func fitLink() {
        guard let s = selectedLink else { return }
        map.fit(s.a.position, s.b.position, bottom: selectedNode != nil ? LiveMap.sheetCover + 30 : 70)
    }

    func clearLink() { selectedLink = nil }

    /// Opens a node from a list (search, cell sheet, link card): its sheet, centred on the map,
    /// with its neighbours when those are on. `afterSheet`: another sheet is closing first.
    func open(_ n: MeshNode, afterSheet: Bool = false) {
        later(afterSheet) { me in
            me.selectedNode = n
            if me.neighbors { me.loadNeighbors(n) }
        }
    }

    /// The map's sheet that is not the coverage's own (the terrain profile): closes it and
    /// says whether it was open. Set by the app.
    var closeOtherSheet: () -> Bool = { false }

    /// Closes the map's sheets except the kind about to open, and says whether one was
    /// open. The map stays usable under a sheet, so a tap can ask for a second sheet while
    /// one is up; two at once (or one opening while another closes) crashed UIKit.
    func closeSheets(keepNode: Bool = false, keepCell: Bool = false, keepChoices: Bool = false) -> Bool {
        var was = closeOtherSheet()
        if chosen != nil { was = true }          // the list is still on its way out
        if !keepChoices, choices != nil { choices = nil; was = true }
        if !keepNode, selectedNode != nil { selectedNode = nil; was = true }
        if !keepCell, selected != nil { selected = nil; was = true }
        return was
    }

    /// A sheet change, made after the touch that asked for it is over, and after a closing
    /// sheet has gone (`afterSheet`). A newer change replaces one still waiting.
    private func later(_ afterSheet: Bool, _ change: @escaping @MainActor (CoverageLayer) -> Void) {
        pendingSheet?.cancel()
        pendingSheet = Task { @MainActor [weak self] in
            // (one sheet goes before the next comes, or SwiftUI drops the second)
            if afterSheet { await MapSheets.gone() }
            guard let self, !Task.isCancelled else { return }
            change(self)
        }
    }
    private var pendingSheet: Task<Void, Never>?

    // MARK: Several nodes on one spot

    /// The nodes a tap can mean, when they lie on each other: the list to choose from.
    struct NodeChoices: Identifiable {
        let nodes: [MeshNode]
        /// Always the same: a tap on another spot changes the open list instead of swapping sheets.
        var id: Int { 0 }
    }
    @Published var choices: NodeChoices?
    private var chosen: MeshNode?

    /// A tap on the map hit these nodes: one opens, several are listed (A to Z) to choose from.
    func nodesTapped(_ hit: [MeshNode]) {
        guard let n = hit.first else { return }
        guard hit.count > 1 else { open(n, afterSheet: closeSheets(keepNode: true)); return }
        let list = hit.sorted { $0.label(.name).localizedCaseInsensitiveCompare($1.label(.name)) == .orderedAscending }
        later(closeSheets(keepChoices: true)) { $0.choices = NodeChoices(nodes: list) }
    }

    /// A row of the list: the list closes, and its node opens once it has gone (`choicesClosed`).
    func choose(_ n: MeshNode) {
        chosen = n
        choices = nil
    }

    func choicesClosed() {
        guard let n = chosen else { return }
        chosen = nil
        open(n, afterSheet: closeSheets(keepNode: true))
    }

    /// Nodes for the search: name or hash contains the text, at most `limit`, names A–Z.
    func search(_ text: String, limit: Int = 100) -> [MeshNode] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        let hits = nodeList.filter { $0.name.lowercased().contains(q) || $0.pubkey.hasPrefix(q) || $0.hash.lowercased() == q }
        return Array(hits.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.prefix(limit))
    }

    /// Whether a node is a direct neighbour of the node whose neighbours are shown.
    func isNeighbor(_ n: MeshNode) -> Bool { neighborList?.contains { $0.pubkey == n.pubkey } ?? false }

    /// The node a row of the cell sheet stands for, when the node list has it.
    func node(for info: CoverageNodeInfo) -> MeshNode? { info.match(in: nodeList) }

    /// A node row in the cell sheet was tapped: the cell closes and the node opens (centred,
    /// with its neighbours when those are on). With the nodes off they are switched on first
    /// and the jump follows once the list is in.
    func jump(to info: CoverageNodeInfo) {
        if let n = node(for: info) {
            let wasOpen = selected != nil
            selected = nil
            open(n, afterSheet: wasOpen)
            return
        }
        guard nodeList.isEmpty || !nodes else {
            nodesStatusIsError = true; nodesStatus = tr("cell.node.unknown")
            return
        }
        pendingJump = info
        if !nodes { nodes = true }
    }
    private var pendingJump: CoverageNodeInfo?

    @Published var selectedNode: MeshNode? {
        didSet {
            guard selectedNode != oldValue else { return }
            map.setSelected(selectedNode)
            page.show(selectedNode)
        }
    }

    // MARK: The node page (the sheet's tabs, like CoreScope's node page)

    /// The open node's CoreScope page (its card's tabs).
    let page: NodePageModel

    /// The reach lines shown on the map: the reach tab is open and its answer is in.
    private var reachShown: NodeReach? { nodes ? page.reachShown : nil }

    /// What node labels show: name, path hash, or both.
    @Published var nodeLabel: NodeLabelMode { didSet { store.setItem("hexhound.map.nodes.label", nodeLabel.rawValue); map.setNodeLabel(nodeLabel) } }
    /// The info box at the bottom of the map (status and legend). Off unless switched on;
    /// while off, only errors show, briefly.
    @Published var infoBar: Bool { didSet { store.setItem("hexhound.map.infoBar", infoBar ? "1" : "0") } }
    private var nodesLoaded: (base: String, at: Date)?
    private var nodesTask: Task<Void, Never>?
    private var nodesGen = 0
    static let nodesRefreshS: TimeInterval = 10 * 60

    private let map: LiveMap
    private let store: KeyValueStore
    private let http: HTTPClient
    private let base: () -> String          // CoreScope origin, "" when none set
    private let companion: () -> String?    // the companion connected last
    private var task: Task<Void, Never>?
    private var loaded: (filters: String, z: Int, area: CoverageBBox)?
    private var refreshTask: Task<Void, Never>?
    /// While the Map stays open the view is fetched again this often, so what was just
    /// uploaded (and what others drove) shows up without panning.
    static let refreshMs: Double = 5 * 60_000

    /// The Map tab is on screen (MapScreen sets it).
    var visible = false {
        didSet {
            guard visible != oldValue else { return }
            refreshTask?.cancel()
            refreshTask = nil
            updateLive()
            guard visible else { return }
            scheduleLoad(delayMs: 0)
            loadNodes()
            loadGraph()
            refreshTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    await sleepMs(Self.refreshMs)
                    guard let self, !Task.isCancelled else { return }
                    self.reload()
                    self.loadNodes()
                }
            }
        }
    }

    init(map: LiveMap, store: KeyValueStore, http: HTTPClient, base: @escaping () -> String, companion: @escaping () -> String?) {
        self.map = map
        self.store = store
        self.http = http
        self.base = base
        self.companion = companion
        self.page = NodePageModel(http: http, base: base)
        // the Mac has no companion of its own: "only mine" falls back to everyone's
        let src = Source(rawValue: store.getItem("hexhound.cov.source") ?? "") ?? .all
        source = Viewer.on && src == .mine ? .all : src
        days = Int(store.getItem("hexhound.cov.days") ?? "") ?? 7
        gaps = store.getItem("hexhound.cov.gaps").map { $0 == "1" } ?? true
        // On a Mac (the viewer) the nodes are on unless switched off: they are what it is for.
        let nodesOn = store.getItem("hexhound.map.nodes").map { $0 == "1" } ?? Viewer.on
        nodes = nodesOn
        live = nodesOn && store.getItem("hexhound.map.live") == "1"
        neighbors = nodesOn && store.getItem("hexhound.map.neighbors") == "1"
        links = nodesOn && store.getItem("hexhound.map.links") == "1"
        linkRank = LinkRank(rawValue: store.getItem("hexhound.map.links.rank") ?? "") ?? .usefulness
        linkTop = Int(store.getItem("hexhound.map.links.top") ?? "").map { min(MeshLinks.topRange.upperBound, max(MeshLinks.topRange.lowerBound, $0)) } ?? MeshLinks.topDefault
        nodeLabel = NodeLabelMode(rawValue: store.getItem("hexhound.map.nodes.label") ?? "") ?? .name
        cluster = store.getItem("hexhound.map.cluster") != "0"
        favorites = Set((store.getItem("hexhound.map.favorites") ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty })
        infoBar = store.getItem("hexhound.map.infoBar") == "1"
        map.setNodeLabel(nodeLabel)   // (didSet does not run in init)
        map.setCluster(cluster)
        checkGrouped()
        #if DEBUG
        if let t = UserDefaults.standard.string(forKey: "nodeTab").flatMap(NodePageModel.Tab.init(rawValue:)) { page.tab = t }
        #endif
        socket.onMessage = { [weak self] text in self?.received(text) }
        page.onChange = { [weak self] in self?.drawLinks() }
        // a reach answer: all its links in view, like CoreScope's reach map
        page.onReach = { [weak self] r, n in
            guard let self else { return }
            let pts = r.links.filter { self.page.reachOneWay || $0.twoWay }.compactMap(\.position)
            if !pts.isEmpty { self.map.fit(pts + [n.position], bottom: LiveMap.sheetCover + 30) }
        }
        page.lookup = { [weak self] pk in self?.nodeIndex[pk] }
        page.open = { [weak self] n in self?.open(n) }
        map.onNodeTap = { [weak self] hit in self?.nodesTapped(hit) }
        map.onRegionChange = { [weak self] _, _ in self?.checkGrouped(); self?.scheduleLoad() }
        // A tap on empty map: back to the normal view (nothing selected, no neighbour lines).
        map.onEmptyTap = { [weak self] in self?.clearSelection() }
        map.onLinkTap = { [weak self] a, b in self?.linkTapped(a, b) }
        map.onLinkLos = { [weak self] a, b, los in
            guard let self, var s = self.selectedLink, s.joins(a, b) else { return }
            s.los = los
            self.selectedLink = s
        }
        map.onCellTap = { [weak self] c in
            guard let self else { return }
            self.later(self.closeSheets(keepCell: true)) { $0.selected = c }
        }
    }

    var mineAvailable: Bool { companion() != nil }

    private func save() {
        store.setItem("hexhound.cov.source", source.rawValue)
        store.setItem("hexhound.cov.days", String(days))
        store.setItem("hexhound.cov.gaps", gaps ? "1" : "0")
    }

    /// Settings changed (e.g. a CoreScope URL saved): load again.
    func reload() {
        loaded = nil
        scheduleLoad(delayMs: 0)
    }

    /// CoreScope's node list: loaded when the dots or the live packets need it and due (new
    /// CoreScope, or older than 10 minutes). The dots show only with "CoreScope nodes" on.
    func loadNodes() {
        guard nodes || live else {
            nodesTask?.cancel(); nodesTask = nil; nodesGen += 1
            nodesLoaded = nil
            setNodeList([])
            nodesStatus = ""; selectedNode = nil; choices = nil
            return
        }
        if let f = fakeNodes { setNodeList(f); nodesStatus = ""; return }
        map.setNodes(nodes ? nodeList : [])
        if !nodes { selectedNode = nil; choices = nil; nodesStatus = "" }
        let b = base()
        guard !b.isEmpty else { setNodeList([]); nodesStatus = tr("cov.noCorescope"); return }
        guard visible, UIApplication.shared.applicationState == .active, nodesTask == nil else { return }
        if let l = nodesLoaded, l.base == b, Date().timeIntervalSince(l.at) < Self.nodesRefreshS { return }
        let http = self.http
        nodesGen += 1
        let gen = nodesGen
        nodesTask = Task { @MainActor [weak self] in
            defer { if self?.nodesGen == gen { self?.nodesTask = nil } }
            do {
                let list = try await MeshNodes.fetchAll(http: http, base: b)
                guard let self, self.nodes || self.live, !Task.isCancelled else { return }
                self.nodesLoaded = (b, Date())
                self.setNodeList(list)
                if self.nodes { self.nodesStatus = tr("map.nodes.fmt", list.count) }
                self.nodesStatusIsError = false
            } catch {
                // What is on screen stays; the next refresh tries again.
                guard let self, self.nodes || self.live, !Task.isCancelled else { return }
                self.nodesStatusIsError = true
                self.nodesStatus = tr("map.nodes.error.fmt", (error as? CoverageError)?.description ?? "\(error)")
            }
        }
    }

    /// Screenshots (DEBUG): made-up nodes shown instead of CoreScope's.
    var fakeNodes: [MeshNode]? = {
        #if DEBUG
        // `-nodeStack YES`: three made-up nodes on one spot in Vienna and one beside them (NodeStackTests)
        if UserDefaults.standard.bool(forKey: "nodeStack") {
            return [("Tower Repeater", "repeater", 0.0), ("Tower Room", "room", 0), ("Tower Sensor", "sensor", 0), ("Lone Repeater", "repeater", 0.004)].enumerated().map { i, n in
                MeshNode(pubkey: String(repeating: "\(i + 1)", count: 64), name: n.0, role: n.1, lat: 48.2082 + n.2, lon: 16.3738)
            }
        }
        #endif
        return nil
    }()

    func setNodeList(_ list: [MeshNode]) {
        let list = fakeNodes ?? list
        nodeList = list
        nodeIndex = Dictionary(list.map { ($0.pubkey, $0) }, uniquingKeysWith: { a, _ in a })
        observerIndex = Dictionary(list.map { (String($0.pubkey.prefix(16)), $0) }, uniquingKeysWith: { a, _ in a })
        map.setNodes(nodes ? list : [])
        if links { loadGraph() }
        if let j = pendingJump, !list.isEmpty {
            pendingJump = nil
            if node(for: j) != nil { jump(to: j) } else { nodesStatusIsError = true; nodesStatus = tr("cell.node.unknown") }
        }
        drawLinks()
        if !list.isEmpty, let f = onFirstNodes {
            onFirstNodes = nil
            f(list.map { LatLonPair(lat: $0.lat, lon: $0.lon) })
        }
        #if DEBUG
        // Simulator checks: `-mapTapNode <key>` taps that node once the list is in.
        if selectedNode == nil, let pk = UserDefaults.standard.string(forKey: "mapTapNode"), let n = nodeIndex[pk] {
            map.onNodeTap?([n])
        }
        #endif
    }

    /// Called once with the first node list (the viewer opens the map over it).
    var onFirstNodes: (([LatLonPair]) -> Void)?

    /// Nothing selected: the sheet closes, the marks and neighbour lines go.
    func clearSelection() {
        pendingSheet?.cancel()
        chosen = nil
        choices = nil
        selectedNode = nil
        selected = nil
        selectedLink = nil
        neighborsTask?.cancel()
        if neighborsOf != nil { neighborsOf = nil; neighborList = nil; drawLinks() }
    }

    /// A node from the list by key (for a neighbour row in the sheet).
    func node(_ pubkey: String) -> MeshNode? { nodeIndex[pubkey] }

    // MARK: Neighbours and important links

    /// The neighbours of the node just tapped: lines on the map and the list in its sheet.
    func loadNeighbors(_ n: MeshNode) {
        neighborsTask?.cancel()
        neighborsOf = n; neighborList = nil; neighborsError = nil
        drawLinks()
        let b = base()
        guard neighbors, !b.isEmpty else { return }
        let http = self.http
        neighborsTask = Task { @MainActor [weak self] in
            do {
                let list = try await MeshLinks.fetchNeighbors(http: http, base: b, pubkey: n.pubkey)
                guard let self, !Task.isCancelled, self.neighborsOf == n else { return }
                self.neighborList = list
            } catch {
                guard let self, !Task.isCancelled, self.neighborsOf == n else { return }
                self.neighborList = []
                self.neighborsError = tr("node.neighbors.error.fmt", (error as? CoverageError)?.description ?? "\(error)")
            }
            self?.drawLinks()
            #if DEBUG
            // -mapTapLink 1: the strongest neighbour line tapped (2: tapped twice)
            if let self, let t = UserDefaults.standard.string(forKey: "mapTapLink"), let o = self.neighborList?.first?.pubkey {
                self.linkTapped(n.pubkey, o)
                if t == "2" { try? await Task.sleep(nanoseconds: 1_500_000_000); self.linkTapped(o, n.pubkey) }
            }
            #endif
        }
    }

    /// CoreScope's link graph, fetched when the switch is on and it is due (new CoreScope,
    /// or older than 30 minutes).
    private func loadGraph() {
        let b = base()
        guard links, !b.isEmpty, visible, graphTask == nil else { return }
        if let g = graph, g.base == b, Date().timeIntervalSince(g.at) < Self.graphRefreshS { drawLinks(); return }
        let http = self.http
        graphTask = Task { @MainActor [weak self] in
            defer { self?.graphTask = nil }
            do {
                let edges = try await MeshLinks.fetchGraph(http: http, base: b)
                guard let self, self.links, !Task.isCancelled else { return }
                self.graph = (b, Date(), edges)
                self.drawLinks()
            } catch {
                guard let self, self.links, !Task.isCancelled else { return }
                self.nodesStatusIsError = true
                self.nodesStatus = tr("map.links.error.fmt", (error as? CoverageError)?.description ?? "\(error)")
            }
        }
    }

    /// What the links layer shows now: the important links (switch on, graph loaded) and the
    /// lines from the tapped node to its neighbours.
    private func drawLinks() {
        var out: [MapLink] = []
        drawnTop = []
        if links, nodes, let g = graph {
            let top = MeshLinks.top(g.edges, nodes: nodeIndex, rank: linkRank, top: linkTop)
            drawnTop = top
            out += top.map { MapLink(a: $0.a.position, b: $0.b.position, weight: $0.weight, kind: .important, aKey: $0.a.pubkey, bKey: $0.b.pubkey) }
            if top.isEmpty, !g.edges.isEmpty || !nodeList.isEmpty { nodesStatusIsError = true; nodesStatus = tr("map.links.none") }
        }
        var ring: [LatLon] = []
        if let r = reachShown, let c = selectedNode {
            let shown = r.links.filter { page.reachOneWay || $0.twoWay }
            let best = Double(shown.map(\.bottleneck).max() ?? 1)
            for l in shown {
                guard let p = l.position else { continue }
                out.append(MapLink(a: c.position, b: p, weight: best > 0 ? Double(l.bottleneck) / best : 0, kind: .reach,
                                   aKey: c.pubkey, bKey: l.pubkey, color: l.tier.color))
                ring.append(p)
            }
            ring.append(c.position)
        } else if neighbors, nodes, let c = neighborsOf, let list = neighborList {
            let best = list.map(\.score).max() ?? 1
            for nb in list {
                guard let n = nodeIndex[nb.pubkey] else { continue }
                out.append(MapLink(a: c.position, b: n.position, weight: best > 0 ? nb.score / best : 0, kind: .neighbor,
                                   aKey: c.pubkey, bKey: n.pubkey))
                ring.append(n.position)
            }
            ring.append(c.position)
        }
        map.setLinks(out, rings: ring)
        // a marked line that is no longer drawn: unmarked
        if let s = selectedLink, !out.contains(where: { ($0.aKey == s.a.pubkey && $0.bKey == s.b.pubkey) || ($0.aKey == s.b.pubkey && $0.bKey == s.a.pubkey) }) {
            selectedLink = nil
        }
    }

    // MARK: Live packets

    /// Opens the live feed while it is wanted and someone looks; closes it otherwise.
    func updateLive() {
        let want = live && !grouped && visible && UIApplication.shared.applicationState == .active
        guard want, let url = LiveFeed.url(base: base()) else {
            socket.stop()
            if !live || grouped { map.clearLivePaths() }
            return
        }
        socket.start(url)
    }

    /// Zoomed out into groups (or back in): live packets pause or resume.
    func checkGrouped() {
        let g = NodeLayer.grouped(cluster: cluster, nodes: nodes, zoomGL: map.camera.zoom)
        guard g != grouped else { return }
        grouped = g
        updateLive()
    }

    /// The app went to the background (MapScreen): the feed closes.
    func pauseLive() { socket.stop() }

    private func received(_ text: String) {
        guard live, !grouped, !nodeIndex.isEmpty, let p = LiveFeed.parse(text) else { return }
        let idx = nodeIndex, obs = observerIndex
        guard let r = LiveFeed.route(p, position: { k in idx[k].map { LatLon(lat: $0.lat, lon: $0.lon) } },
                                     observer: { o in
                                         guard let n = obs[String(o.prefix(16))] else { return nil }
                                         return (n.pubkey, LatLon(lat: n.lat, lon: n.lon))
                                     }),
              dedupe.isNew(r.key) else { return }
        // Only what crosses the view (and a screen around it).
        let view = map.visibleBBox().padded(1.0)
        guard r.points.contains(where: { view.contains(lat: $0.lat, lon: $0.lon) }) else { return }
        map.addLivePath(r.points, color: LiveFeed.color(p.type))
    }

    func scheduleLoad(delayMs: Double = 600) {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            if delayMs > 0 { await sleepMs(delayMs) }
            guard let self, !Task.isCancelled else { return }
            await self.load()
        }
    }

    private func load() async {
        guard visible, UIApplication.shared.applicationState == .active else { return }
        let b = base()
        guard source != .off else { map.setServerCoverage(nil); status = ""; return }
        guard !b.isEmpty else {
            map.setServerCoverage(nil)
            status = tr("cov.noCorescope"); statusIsError = true
            return
        }
        let rx = source == .mine ? companion() : nil
        if source == .mine && rx == nil {
            map.setServerCoverage(nil)
            status = tr("cov.mineNeedsCompanion"); statusIsError = true
            return
        }
        let view = map.visibleBBox()
        let z = ScreenHexGrid.resForZoom(map.zoom())
        let filters = "\(b)|\(rx ?? "")|\(days)|\(gaps)"
        if let l = loaded, l.filters == filters, l.z == z, l.area.contains(view) { return }
        // A refresh keeps the old cells on screen until the new answer is in: no flicker.
        let area = view.padded(0.5)
        loading = true
        defer { loading = false }
        do {
            let a = try await RxCoverage.fetch(http: http, base: b, bbox: area, zoom: z, days: days, rx: rx, gaps: gaps)
            if Task.isCancelled { return }
            loaded = (filters, z, area)
            map.setServerCoverage(a)
            lastAnswer = a
            #if DEBUG
            // Simulator checks: `-mapTapCell 1` taps the cell nearest the centre once.
            if selected == nil, UserDefaults.standard.bool(forKey: "mapTapCell") {
                let c = LatLon(lat: (view.minLat + view.maxLat) / 2, lon: (view.minLon + view.maxLon) / 2)
                selected = a.cells.min { abs($0.ring[0].lat - c.lat) + abs($0.ring[0].lon - c.lon) < abs($1.ring[0].lat - c.lat) + abs($1.ring[0].lon - c.lon) }
                // `-mapTapCellNode 1`: then its first node row, 3 s later
                if UserDefaults.standard.bool(forKey: "mapTapCellNode"), let row = selected?.nodes.first {
                    Task { @MainActor [weak self] in try? await Task.sleep(nanoseconds: 3_000_000_000); self?.jump(to: row) }
                }
            }
            #endif
            statusIsError = false
            status = a.cells.isEmpty ? tr("cov.none") : tr("cov.cells.fmt", a.cells.count) + (a.truncated ? " " + tr("cov.truncated") : "")
        } catch let e as CoverageError {
            if Task.isCancelled { return }
            // A network hiccup keeps what is on screen; a CoreScope with coverage off clears it.
            if e.kind == .notEnabled { map.setServerCoverage(nil) }
            statusIsError = true
            status = e.kind == .notEnabled ? tr("cov.notEnabled") : tr("cov.error.fmt", e.description)
        } catch {
            if Task.isCancelled { return }
            statusIsError = true
            status = tr("cov.error.fmt", "\(error)")
        }
    }
}
