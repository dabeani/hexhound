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
            refreshTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    await sleepMs(Self.refreshMs)
                    guard let self, !Task.isCancelled else { return }
                    self.reload()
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
