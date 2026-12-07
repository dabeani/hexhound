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
import HexHoundKit
import SwiftUI

@MainActor
final class CoverageLayer: ObservableObject {
    enum Source: String, CaseIterable { case off, all, mine }

    @Published var source: Source { didSet { save(); reload() } }
    @Published var days: Int { didSet { save(); reload() } }
    @Published var gaps: Bool { didSet { save(); reload() } }
    @Published private(set) var status = ""
    @Published private(set) var statusIsError = false
    @Published private(set) var loading = false
    @Published var selected: CoverageCell?
    @Published var nodes: Bool { didSet { store.setItem("hexhound.map.nodes", nodes ? "1" : "0"); nodesLoaded = nil; loadNodes() } }
    @Published private(set) var nodesStatus = ""
    @Published private(set) var nodesStatusIsError = false
    @Published var selectedNode: MeshNode?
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
    private let store: AppStore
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
            guard visible else { return }
            scheduleLoad(delayMs: 0)
            loadNodes()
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

    init(map: LiveMap, store: AppStore, http: HTTPClient, base: @escaping () -> String, companion: @escaping () -> String?) {
        self.map = map
        self.store = store
        self.http = http
        self.base = base
        self.companion = companion
        source = Source(rawValue: store.getItem("hexhound.cov.source") ?? "") ?? .all
        days = Int(store.getItem("hexhound.cov.days") ?? "") ?? 7
        gaps = store.getItem("hexhound.cov.gaps").map { $0 == "1" } ?? true
        nodes = store.getItem("hexhound.map.nodes") == "1"
        nodeLabel = NodeLabelMode(rawValue: store.getItem("hexhound.map.nodes.label") ?? "") ?? .name
        infoBar = store.getItem("hexhound.map.infoBar") == "1"
        map.setNodeLabel(nodeLabel)   // (didSet does not run in init)
        map.onNodeTap = { [weak self] n in self?.selectedNode = n }
        map.onRegionChange = { [weak self] _, _ in self?.scheduleLoad() }
        map.onCellTap = { [weak self] c in self?.selected = c }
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

    /// CoreScope's nodes on the map: loads them if switched on and due (new CoreScope, or
    /// older than 10 minutes); switched off, clears them.
    func loadNodes() {
        guard nodes else {
            nodesTask?.cancel(); nodesTask = nil; nodesGen += 1
            map.setNodes([]); nodesStatus = ""; selectedNode = nil
            return
        }
        let b = base()
        guard !b.isEmpty else { map.setNodes([]); nodesStatus = tr("cov.noCorescope"); return }
        guard visible, UIApplication.shared.applicationState == .active, nodesTask == nil else { return }
        if let l = nodesLoaded, l.base == b, Date().timeIntervalSince(l.at) < Self.nodesRefreshS { return }
        let http = self.http
        nodesGen += 1
        let gen = nodesGen
        nodesTask = Task { @MainActor [weak self] in
            defer { if self?.nodesGen == gen { self?.nodesTask = nil } }
            do {
                let list = try await MeshNodes.fetchAll(http: http, base: b)
                guard let self, self.nodes, !Task.isCancelled else { return }
                self.nodesLoaded = (b, Date())
                self.map.setNodes(list)
                self.nodesStatus = tr("map.nodes.fmt", list.count)
                self.nodesStatusIsError = false
            } catch {
                // What is on screen stays; the next refresh tries again.
                guard let self, self.nodes, !Task.isCancelled else { return }
                self.nodesStatusIsError = true
                self.nodesStatus = tr("map.nodes.error.fmt", (error as? CoverageError)?.description ?? "\(error)")
            }
        }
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
