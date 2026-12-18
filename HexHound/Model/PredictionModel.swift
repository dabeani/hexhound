// The repeater coverage tool: settings (remembered, per repeater the antenna height), the
// elevation tiles, the prediction (HexHoundKit/TerrainCoverage.swift), the terrain profile
// to a tapped point, and the comparison with the coverage measured. What it shows goes to
// both maps as a PredictionOverlay. Estimates only: nothing here is recorded or uploaded.
import Foundation
import HexHoundKit
import UIKit

@MainActor
final class PredictionModel: ObservableObject {
    nonisolated static let setupKey = "hexhound.predict.setup"
    nonisolated static let heightsKey = "hexhound.predict.heights"
    /// The companion's last radio line ("869.525,250,11,5"), saved at connect.
    nonisolated static let radioKey = "hexhound.predict.radio"

    struct Site: Equatable {
        var name: String
        var pubkey: String?
        var position: LatLon
    }

    enum Phase: Equatable {
        case idle
        case loading(Int, Int)
        case computing(Double)
        case done
        case failed(String)
    }

    /// The defaults for every repeater; the antenna height is kept per repeater as well.
    @Published var setup: RadioSetup { didSet { save() } }
    @Published private(set) var site: Site?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: CoveragePrediction?
    @Published var compareOn = false { didSet { if compareOn != oldValue { recompare() } } }
    @Published private(set) var comparison: CoveragePrediction.Comparison?
    @Published private(set) var profile: TerrainProfile?
    @Published var showProfile = false
    @Published private(set) var profileBusy = false
    @Published private(set) var profileError: String?
    /// The point list of "go drive here" cells, nearest first, for the panel.
    @Published private(set) var nextTarget: (distanceM: Double, bearing: Double)?

    /// Measured coverage cell centres (CoreScope's cells on the map and this drive's cells).
    var measured: () -> [LatLon] = { [] }
    var me: () -> LatLon? = { nil }
    /// The connected companion's radio line, nil without one (then the one saved last).
    var liveRadio: () -> String? = { nil }
    /// The map is dark: the coverage colour follows the map style.
    var dark: () -> Bool = { true }

    private let map: LiveMap
    private var task: Task<Void, Never>?
    private var profileTask: Task<Void, Never>?
    private var heights: [String: Double]
    private var overlay = PredictionOverlay()

    var active: Bool { site != nil }

    init(map: LiveMap) {
        self.map = map
        let d = UserDefaults.standard
        if let data = d.data(forKey: Self.setupKey), let s = try? JSONDecoder().decode(RadioSetup.self, from: data) {
            setup = s.clamped()
        } else {
            setup = .defaults
        }
        heights = (d.dictionary(forKey: Self.heightsKey) as? [String: Double]) ?? [:]
    }

    private func save() {
        if let d = try? JSONEncoder().encode(setup) { UserDefaults.standard.set(d, forKey: Self.setupKey) }
    }

    /// The companion's radio, or the defaults' (EU narrow) without one.
    var radioLine: String? { liveRadio() ?? UserDefaults.standard.string(forKey: Self.radioKey) }

    /// What the prediction's radio came from, for the panel and the settings.
    var radioFromCompanion: Bool { radioLine != nil }

    private var palette: CoveragePrediction.Palette { dark() ? .darkMap : .lightMap }

    /// The settings for this site: the defaults, its own antenna height, the companion's radio.
    func setupFor(_ s: Site) -> RadioSetup {
        var r = setup.withRadio(radioLine)
        if let pk = s.pubkey, let h = heights[pk] { r.txHeightM = h }
        return r.clamped()
    }

    func antennaHeight(for s: Site) -> Double { s.pubkey.flatMap { heights[$0] } ?? setup.txHeightM }

    func setAntennaHeight(_ h: Double, for s: Site) {
        guard let pk = s.pubkey else { setup.txHeightM = h; return }
        heights[pk] = min(500, max(0.5, h))
        UserDefaults.standard.set(heights, forKey: Self.heightsKey)
    }

    // MARK: Prediction

    func predict(_ s: Site) {
        task?.cancel()
        profileTask?.cancel()
        site = s
        profile = nil
        comparison = nil
        result = nil
        phase = .loading(0, 1)
        let radio = setupFor(s)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let radius = min(LinkBudget.flatRangeM(radio) * 1.6, radio.maxRangeKm * 1000)
                let z = DEMTiles.zoom(forRadiusM: radius, lat: s.position.lat)
                let keys = DEMTiles.tiles(center: s.position, radiusM: radius, z: z)
                let grid = try await DEMStore.shared.grid(keys) { done, total in
                    Task { @MainActor [weak self] in if case .loading = self?.phase { self?.phase = .loading(done, total) } }
                }
                if Task.isCancelled { return }
                self.phase = .computing(0)
                let pred = await Task.detached(priority: .userInitiated) {
                    await CoveragePrediction.compute(center: s.position, radio: radio, elevation: { grid.elevation($0) }) { p in
                        Task { @MainActor [weak self] in if case .computing = self?.phase { self?.phase = .computing(p) } }
                    }
                }.value
                if Task.isCancelled { return }
                let pal = self.palette
                let raster = await Task.detached(priority: .userInitiated) { pred.raster(palette: pal) }.value
                if Task.isCancelled { return }
                self.result = pred
                // only the covered area: no repeater mark, no outer circle
                self.overlay = PredictionOverlay(image: PredictionOverlay.image(raster), corners: raster.corners)
                self.drawnPalette = pal
                self.phase = .done
                self.recompare(push: false)
                self.map.setPrediction(self.overlay, imageChanged: true)
                let far = max(pred.stats.farthestM, 2000)
                self.map.fit([0.0, 90, 180, 270].map { CoveragePrediction.destination(s.position, bearing: $0, distanceM: far) }, bottom: 220)
            } catch {
                if Task.isCancelled { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Predict again with changed settings, same site.
    func rerun() { if let s = site { predict(s) } }

    private var drawnPalette: CoveragePrediction.Palette?

    /// The map switched between dark and light: the same prediction in the other colour.
    func styleChanged() {
        guard let pred = result, palette != drawnPalette else { return }
        let pal = palette
        drawnPalette = pal
        Task { [weak self] in
            let raster = await Task.detached(priority: .userInitiated) { pred.raster(palette: pal) }.value
            guard let self, self.result != nil, self.drawnPalette == pal else { return }
            self.overlay.image = PredictionOverlay.image(raster)
            self.overlay.corners = raster.corners
            self.map.setPrediction(self.overlay, imageChanged: true)
        }
    }

    /// A companion connected: a prediction made with another radio (SF, bandwidth, CR,
    /// frequency) is calculated again with this one.
    func radioChanged() {
        guard let pred = result, let s = site, !pred.radio.sameRadio(setupFor(s)) else { return }
        predict(s)
    }

    func clear() {
        task?.cancel(); profileTask?.cancel()
        site = nil; result = nil; comparison = nil; profile = nil; showProfile = false
        phase = .idle
        compareOn = false
        nextTarget = nil
        overlay = PredictionOverlay()
        map.setPrediction(nil, imageChanged: true)
    }

    // MARK: Predicted vs measured

    /// The measured coverage changed (another part of the map loaded, a new cell driven).
    func measuredChanged() { if compareOn { recompare() } }

    private func recompare(push: Bool = true) {
        guard let pred = result else { return }
        if compareOn {
            let cmp = pred.compare(measured: measured(), res: pred.radiusM > 15_000 ? 8 : 9, near: me())
            comparison = cmp
            func ring(_ id: String) -> [LatLon]? { HexGrid.hexBoundary(id) }
            overlay.cells = cmp.confirmed.compactMap { ring($0).map { ("c", $0) } }
                + cmp.surprise.compactMap { ring($0).map { ("s", $0) } }
                + cmp.targets.compactMap { ring($0).map { ("t", $0) } }
            if let first = cmp.targets.first, let r = ring(first), let ref = me() ?? site?.position {
                let c = LatLon(lat: r.map(\.lat).reduce(0, +) / Double(r.count), lon: r.map(\.lon).reduce(0, +) / Double(r.count))
                nextTarget = (RadarGeo.distanceM(ref, c), RadarGeo.bearing(ref, c))
            } else {
                nextTarget = nil
            }
        } else {
            comparison = nil
            nextTarget = nil
            overlay.cells = []
        }
        if push { map.setPrediction(overlay, imageChanged: false) }
    }

    // MARK: Terrain profile

    /// A tap on the map while a prediction is shown: the profile from the repeater there.
    func tapped(_ p: LatLon) -> Bool {
        guard let s = site, phase == .done else { return false }
        // Another sheet open (a node, a cell): it closes first and the profile follows once
        // it has gone; two sheets at once crashed UIKit. Never inside the tap itself.
        let wait = closeSheets()
        openTask?.cancel()
        openTask = Task { [weak self] in
            if wait { try? await Task.sleep(nanoseconds: 450_000_000) }
            guard let self, !Task.isCancelled else { return }
            self.profile(from: s, to: p, present: true)
        }
        return true
    }
    private var openTask: Task<Void, Never>?
    /// Closes the map's other sheets; true when one was open. Set by the app.
    var closeSheets: () -> Bool = { false }

    /// The profile sheet, closed for another sheet; true when it was open.
    func closeProfileSheet() -> Bool {
        openTask?.cancel()
        guard showProfile else { return false }
        showProfile = false
        return true
    }

    /// `present`: the map shows the profile sheet itself (a tap); from a node's sheet the
    /// profile opens inside that sheet.
    func profile(from s: Site, to p: LatLon, present: Bool = false) {
        profileTask?.cancel()
        if site == nil { site = s }
        profileBusy = true
        profileError = nil
        if present { showProfile = true }
        overlay.line = [s.position, p]
        overlay.point = p
        map.setPrediction(overlay, imageChanged: false)
        let radio = setupFor(s)
        profileTask = Task { [weak self] in
            guard let self else { return }
            defer { self.profileBusy = false }
            do {
                let d = RadarGeo.distanceM(s.position, p)
                let z = d < 15_000 ? DEMTiles.maxZoom : (d < 40_000 ? 11 : 10)
                let grid = try await DEMStore.shared.grid(DEMTiles.tiles(from: s.position, to: p, z: z))
                if Task.isCancelled { return }
                self.profile = TerrainProfile.make(from: s.position, to: p, radio: radio, elevation: { grid.elevation($0) })
                if self.profile == nil { self.profileError = tr("pred.profile.tooShort") }
            } catch {
                if Task.isCancelled { return }
                self.profileError = error.localizedDescription
            }
        }
    }

    /// The profile sheet closed: the line goes, the prediction stays.
    func profileClosed() {
        profileTask?.cancel()
        profile = nil
        overlay.line = []
        overlay.point = nil
        if result == nil {
            site = nil
            overlay = PredictionOverlay()
            map.setPrediction(nil, imageChanged: true)
        } else {
            map.setPrediction(overlay, imageChanged: false)
        }
    }
}

extension AppModel {
    /// The coverage tool's links to the rest: what was measured, where "you" are, map taps.
    func setupPrediction() {
        predict.measured = { [weak self] in
            guard let self else { return [] }
            var pts: [LatLon] = (self.coverage.lastAnswer?.cells ?? []).compactMap { c in
                guard !c.ring.isEmpty else { return nil }
                return LatLon(lat: c.ring.map(\.lat).reduce(0, +) / Double(c.ring.count),
                              lon: c.ring.map(\.lon).reduce(0, +) / Double(c.ring.count))
            }
            for id in self.hexCells {
                if let r = HexGrid.hexBoundary(id), !r.isEmpty {
                    pts.append(LatLon(lat: r.map(\.lat).reduce(0, +) / Double(r.count), lon: r.map(\.lon).reduce(0, +) / Double(r.count)))
                }
            }
            return pts
        }
        predict.me = { [weak self] in self?.radarMe ?? self?.gps.latest().map { LatLon(lat: $0.lat, lon: $0.lon) } }
        predict.liveRadio = { [weak self] in
            guard let self, self.connected, let r = self.observerDevice.radio, !r.isEmpty else { return nil }
            return r
        }
        predict.dark = { [weak self] in self?.map3D.dark ?? true }
        liveMap.onPointTap = { [weak self] p in self?.predict.tapped(p) ?? false }
        // iOS short of memory: the elevation tiles in memory go (up to 48 MB); a new
        // prediction reads them from the disk cache again.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Task { await DEMStore.shared.dropMemory() }
        }
        // One sheet on the map at a time (see CoverageLayer.closeSheets).
        predict.closeSheets = { [weak self] in self?.coverage.closeSheets() ?? false }
        coverage.closeOtherSheet = { [weak self] in self?.predict.closeProfileSheet() ?? false }
        coverage.onAnswer = { [weak self] in self?.predict.measuredChanged() }
        #if DEBUG
        // Simulator checks: `-predictAt "47.7676,15.8072"` predicts from there (a made-up
        // repeater), `-predictCompare YES` turns the comparison on, `-predictProfile
        // "lat,lon"` then opens the profile to that point.
        if let at = UserDefaults.standard.string(forKey: "predictAt") {
            let v = at.split(separator: ",").compactMap { Double($0) }
            if v.count == 2 {
                let site = PredictionModel.Site(name: "Summit Relay", pubkey: nil, position: LatLon(lat: v[0], lon: v[1]))
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard let self else { return }
                    self.predict.predict(site)
                    while self.predict.phase != .done { try? await Task.sleep(nanoseconds: 300_000_000); if case .failed = self.predict.phase { return } }
                    if UserDefaults.standard.bool(forKey: "predictCompare") { self.predict.compareOn = true }
                    if let pr = UserDefaults.standard.string(forKey: "predictProfile") {
                        let q = pr.split(separator: ",").compactMap { Double($0) }
                        if q.count == 2 { _ = self.predict.tapped(LatLon(lat: q[0], lon: q[1])) }
                    }
                }
            }
        }
        #endif
    }
}
