// The repeater coverage tool: settings (remembered, per repeater the antenna height), the
// elevation tiles, the prediction (HexHoundKit/TerrainCoverage.swift), the terrain profile
// to a tapped point, and the comparison with the coverage measured. What it shows goes to
// both maps as a PredictionOverlay. Estimates only: nothing here is recorded or uploaded.
import Foundation
import HexHoundKit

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
    var radioLine: String? { UserDefaults.standard.string(forKey: Self.radioKey) }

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
                let raster = await Task.detached(priority: .userInitiated) { pred.raster() }.value
                if Task.isCancelled { return }
                self.result = pred
                self.overlay = PredictionOverlay(image: PredictionOverlay.image(raster), corners: raster.corners,
                                                 site: s.position, ring: PredictionOverlay.circle(s.position, radiusM: pred.radiusM))
                self.phase = .done
                self.recompare(push: false)
                self.map.setPrediction(self.overlay, imageChanged: true)
                let ring = self.overlay.ring
                if let n = ring.first, let e = ring.dropFirst(ring.count / 4).first,
                   let so = ring.dropFirst(ring.count / 2).first, let w = ring.dropFirst(3 * ring.count / 4).first {
                    self.map.fit([n, e, so, w], bottom: 220)
                }
            } catch {
                if Task.isCancelled { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Predict again with changed settings, same site.
    func rerun() { if let s = site { predict(s) } }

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
        profile(from: s, to: p, present: true)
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
        overlay.site = s.position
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
        liveMap.onPointTap = { [weak self] p in self?.predict.tapped(p) ?? false }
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
