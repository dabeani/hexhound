// The Map tab: two maps driven together. Flat, it is OpenStreetMap natively (OSMMap,
// MapLibre Native with OpenFreeMap's dark or light style); in 3D it is MapLibre GL JS in a
// web view (WebMap), which raises the terrain like map.meshcore.io. Both get every hex,
// CoreScope cell, trail point and position; the 3D page is only sent them while it is on
// screen. The camera is handed over on a switch (centre, zoom, bearing). Only the map on
// screen reports pans and asks for coverage.
//
// One LiveMap lives for the whole app run, so the hexes survive switching tabs.
import HexHoundKit
@preconcurrency import MapLibre
import WebKit
import SwiftUI
import UIKit


/// How the Map tab looks. Stored by AppModel.
struct Map3D: Equatable {
    var on = false          // 3D view (MapLibre GL JS: terrain, haze, tilt)
    var buildings = true    // 3D buildings in the 3D view
    var columns = true      // this session's hexes as columns in the 3D view
    var style = MapStyle.dark   // the base map, flat and 3D
    /// Dark map (the overlays' colours follow: light marks on dark, dark ones otherwise).
    var dark: Bool { style == .dark }
}

/// The base map: OpenFreeMap's dark or light OpenStreetMap style, or OpenTopoMap's
/// topographic map (contour lines, hill shading, paths), flat and draped over the 3D terrain.
enum MapStyle: String, CaseIterable, Identifiable {
    case dark, light, topo
    var id: String { rawValue }
    var titleKey: String { "map.style." + rawValue }
    var icon: String { switch self { case .dark: "moon.fill"; case .light: "sun.max.fill"; case .topo: "mountain.2.fill" } }
    /// OpenFreeMap's vector style; nil for the topographic map (a raster style, `topoStyleJSON`).
    var url: URL? {
        switch self {
        case .dark: URL(string: "https://tiles.openfreemap.org/styles/dark")
        case .light: URL(string: "https://tiles.openfreemap.org/styles/liberty")
        case .topo: nil
        }
    }
    /// The base map's own parts (peaks, places, roads, borders) can be switched: not on the
    /// topographic map, which comes as finished pictures.
    var hasParts: Bool { self != .topo }
    /// The stored choice; before there were three, a dark/light switch ("0" light), which an
    /// update carries over rather than resetting.
    static func stored(_ v: String?, oldDark: String?) -> MapStyle {
        MapStyle(rawValue: v ?? "") ?? (oldDark == "0" ? .light : .dark)
    }
    /// OpenTopoMap's tiles (CC-BY-SA, 256 px, up to zoom 17), also used by the Apple TV.
    static let topoTiles: [String] = {
        #if DEBUG
        // -topoTiles <address>: another tile server (StyleSwitchTests' unreliable one)
        if let t = UserDefaults.standard.string(forKey: "topoTiles") { return [t] }
        #endif
        return ["a", "b", "c"].map { "https://\($0).tile.opentopomap.org/{z}/{x}/{y}.png" }
    }()
    static let topoAttribution = "© OpenStreetMap contributors, SRTM | © OpenTopoMap (CC-BY-SA)"
    /// The topographic map's pictures as sources, lowest first. `far` (one zoom level, few
    /// pictures) lies under `near`, so a slow or lost picture shows a coarser map and not an
    /// empty page. Up to zoom 10 OpenTopoMap has other colours (brown-red mountains): `low`
    /// ends there, or the flat map stretched those over the ones still loading.
    /// Tile zooms; a layer starts at the map zoom one below (256-px tiles).
    static let topoSources: [(id: String, zooms: ClosedRange<Int>, layerZooms: ClosedRange<Double>)] = [
        ("otm-low", 0...10, 0...10), ("otm-far", 11...11, 10...24), ("otm", 12...17, 11...24)]
    /// The topographic map as a MapLibre style. Glyphs from OpenFreeMap, for the node names.
    static var topoStyleJSON: String {
        let src = topoSources.map { s -> (String, [String: Any]) in
            (s.id, ["type": "raster", "tiles": topoTiles, "tileSize": 256, "minzoom": s.zooms.lowerBound,
                    "maxzoom": s.zooms.upperBound, "attribution": topoAttribution])
        }
        let layers: [[String: Any]] = [["id": "bg", "type": "background", "paint": ["background-color": "#eceff1"]]]
            + topoSources.map { ["id": $0.id, "type": "raster", "source": $0.id, "minzoom": $0.layerZooms.lowerBound, "maxzoom": $0.layerZooms.upperBound] }
        let style: [String: Any] = ["version": 8, "glyphs": "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf",
                                    "sources": Dictionary(uniqueKeysWithValues: src), "layers": layers]
        return (try? JSONSerialization.data(withJSONObject: style)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    /// Seconds until lost topographic pictures are asked for again: 4, 8, 16 … at most two
    /// minutes, so a server in trouble is not pressed.
    static func topoRetryWait(_ round: Int) -> Double { min(120, 4 * pow(2, Double(max(0, min(round, 10))))) }
}

/// Which parts of the base map are drawn (both maps). Peaks are HexHound's own layer
/// (the OpenFreeMap styles have none); the rest are the style's layers, found by the
/// OpenMapTiles layer they draw.
struct MapShow: Equatable {
    var peaks = true      // mountain peaks with their height
    var places = true     // place names
    var roads = true      // roads, railways and their names
    var borders = true    // country and state borders

    /// The switch a base-map layer belongs to, by its OpenMapTiles source layer.
    static func group(sourceLayer: String?) -> WritableKeyPath<MapShow, Bool>? {
        switch sourceLayer {
        case "mountain_peak": return \.peaks
        case "place": return \.places
        case "transportation", "transportation_name": return \.roads
        case "boundary": return \.borders
        default: return nil
        }
    }

    /// For the 3D page.
    var json: String { "{peaks:\(peaks),places:\(places),roads:\(roads),borders:\(borders)}" }
}

/// The peak layer's filter and label, as style-spec JSON (both maps): named peaks and
/// volcanoes with a height, "name" over "2334 m", the highest placed first.
enum PeakLayer {
    static var filter: [Any] { ["all", ["in", ["get", "class"], ["literal", ["peak", "volcano"]]], ["has", "name"], ["has", "ele"]] }
    static var text: [Any] { ["format",
                              ["coalesce", ["get", "name:latin"], ["get", "name"]], [String: Any](),
                              "\n", [String: Any](),
                              ["concat", ["to-string", ["round", ["get", "ele"]]], " m"], ["font-scale": 0.85]] }
    static var sortKey: [Any] { ["-", 0, ["get", "ele"]] }
    static func color(dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.86, green: 0.68, blue: 0.50, alpha: 1) : UIColor(red: 0.60, green: 0.39, blue: 0.21, alpha: 1)
    }
}

/// CoreScope's nodes on the map (both maps; the 3D page has the same values): a bubble in
/// the role's colour (CoreScope's own colours), the same size for every role, with the
/// role's symbol in it once zoomed in far enough to read it (RoleIcon). Labels: repeaters
/// from zoom 9, the rest from 11, repeaters placed first; faint and small far out, growing
/// and getting solid as you zoom in.
enum NodeLayer {
    static let colors = Theme.roleColors
    static let otherHex = Theme.otherRoleHex
    static var color: [Any] {
        var m: [Any] = ["match", ["get", "role"]]
        for c in colors { m += [c.role, c.hex] }
        return m + [otherHex]
    }
    /// Radius by zoom, the same for every role; `scale` for the glow under the bubble.
    /// From iconZoom on it grows to hold the symbol.
    static func radius(scale k: Double) -> [Any] {
        ["interpolate", ["linear"], ["zoom"], 6, 2.5 * k, 10, 4 * k, iconZoom, 7.5 * k, 16, 11 * k]
    }
    /// The symbols show from here (smaller, they could not be read).
    static let iconZoom = 11.0
    /// The symbol's size: about 1.2 × the bubble's radius, on a 20-point image.
    static var iconSize: [Any] { ["interpolate", ["linear"], ["zoom"], iconZoom, 0.45, 16, 0.66] }
    static var label: [Any] {
        ["step", ["zoom"], ["case", ["==", ["get", "role"], "repeater"], ["get", "label"], ""], 11, ["get", "label"]]
    }
    static var textSize: [Any] { ["interpolate", ["linear"], ["zoom"], 9, 9, 12, 11.5, 15, 14, 18, 17] }
    static var textOpacity: [Any] { ["interpolate", ["linear"], ["zoom"], 9, 0.45, 11, 0.75, 12.5, 1] }
    static var haloWidth: [Any] { ["interpolate", ["linear"], ["zoom"], 9, 1, 14, 1.8] }
    static let font = "Noto Sans Bold"
    static var sortKey: [Any] { ["case", ["==", ["get", "role"], "repeater"], 0, 1] }
    static let labelMinZoom = 9.0

    /// The dot colour of a role, for the app's own views.
    static func uiColor(role: String) -> UIColor { Theme.roleUIColor(role) }
}

/// A line between two nodes: an important link (CoreScope's accent blue, thicker and
/// stronger the more important) or a tapped node's direct neighbour (cyan, by affinity).
struct MapLink: Equatable {
    enum Kind: String { case important = "imp", neighbor = "nb", reach = "rch" }
    let a: LatLon
    let b: LatLon
    /// 0–1, relative to the strongest shown.
    let weight: Double
    let kind: Kind
    /// The two nodes' keys (a tap on the line names them).
    var aKey = ""
    var bKey = ""
    /// A reach line's own colour (its bottleneck tier), "#rrggbb".
    var color = ""
}

/// The links layer's look, as style-spec JSON (both maps; the 3D page has the same values).
extension NodeLayer {
    /// Below this zoom the nodes are grouped (when switched on).
    static let clusterZoom = 8
    /// The map shows groups now (grouping on and zoomed out past it): live packets pause
    /// then, since their routes run between nodes hidden inside the circles.
    static func grouped(cluster: Bool, nodes: Bool, zoomGL: Double) -> Bool {
        cluster && nodes && zoomGL < Double(clusterZoom)
    }
    static let clusterRadius = 45
    /// Bigger and warmer circles for bigger groups.
    static var clusterRadiusExpr: [Any] { ["step", ["get", "point_count"], 13, 10, 16, 50, 20, 200, 25] }
    static var clusterFill: [Any] {
        ["step", ["get", "point_count"], "#9A4A0C", 10, "#C2560A", 50, "#DD5A06", 200, "#F04A00"]
    }
}

enum LinkLayer {
    static let importantHex = "#4a9eff"   // CoreScope's accent
    static let neighborHex = "#00e5ff"
    static var width: [Any] {
        ["case", ["==", ["get", "k"], "imp"], ["+", 1, ["*", 6, ["get", "w"]]], ["+", 2, ["*", 3, ["get", "w"]]]]
    }
    static var opacity: [Any] {
        ["case", ["==", ["get", "k"], "imp"], ["+", 0.25, ["*", 0.55, ["get", "w"]]], ["+", 0.6, ["*", 0.4, ["get", "w"]]]]
    }
    static var color: [Any] { ["match", ["get", "k"], "imp", importantHex, "rch", ["to-color", ["get", "c"]], neighborHex] }
}

@MainActor
final class LiveMap {
    let osm = OSMMap()
    let web = WebMap()
    private(set) var look = Map3D()

    var headingUp = false { didSet { osm.headingUp = headingUp; web.headingUp = headingUp } }
    var follow: Bool { look.on ? web.follow : osm.follow }
    var onFollowChange: ((Bool) -> Void)?
    /// The visible area changed (pan or zoom settled): CoverageLayer loads that view.
    var onRegionChange: ((CoverageBBox, Int) -> Void)?
    var onCellTap: ((CoverageCell) -> Void)?
    /// The nodes a tap can mean: one, or several lying on each other.
    var onNodeTap: (([MeshNode]) -> Void)?
    var onEmptyTap: (() -> Void)?
    /// A tap on the map itself (no node, no link): true when it was used.
    var onPointTap: ((LatLon) -> Bool)? { didSet { osm.onPointTap = onPointTap; web.onPointTap = onPointTap } }
    /// A tap on a link line: the keys of its two nodes.
    var onLinkTap: ((String, String) -> Void)?
    /// The 3D map's line-of-sight answer for the selected link.
    var onLinkLos: ((String, String, LinkLos) -> Void)?
    /// The map on screen was turned by hand while heading-up (it is now off on that map).
    var onUserRotate: (() -> Void)?

    init() {
        osm.onFollowChange = { [weak self] f in if self?.look.on == false { self?.onFollowChange?(f) } }
        web.onFollowChange = { [weak self] f in if self?.look.on == true { self?.onFollowChange?(f) } }
        osm.onOffline = { [weak self] o in if self?.look.on == false { self?.onOffline?(o) } }
        web.onOffline = { [weak self] o in if self?.look.on == true { self?.onOffline?(o) } }
        osm.onRegionChange = { [weak self] b, z in if self?.look.on == false { self?.onRegionChange?(b, z) } }
        web.onRegionChange = { [weak self] b, z in if self?.look.on == true { self?.onRegionChange?(b, z) } }
        osm.onCellTap = { [weak self] c in self?.onCellTap?(c) }
        web.onCellTap = { [weak self] c in self?.onCellTap?(c) }
        osm.onNodeTap = { [weak self] n in self?.onNodeTap?(n) }
        web.onNodeTap = { [weak self] n in self?.onNodeTap?(n) }
        osm.onEmptyTap = { [weak self] in self?.onEmptyTap?() }
        osm.onLinkTap = { [weak self] a, b in self?.onLinkTap?(a, b) }
        web.onLinkTap = { [weak self] a, b in self?.onLinkTap?(a, b) }
        web.onLinkLos = { [weak self] a, b, l in self?.onLinkLos?(a, b, l) }
        osm.onUserRotate = { [weak self] in self?.onUserRotate?() }
        web.onUserRotate = { [weak self] in self?.onUserRotate?() }
        web.onEmptyTap = { [weak self] in self?.onEmptyTap?() }
        // iOS short of memory: a 3D page not on screen goes (the 2D map frees its own tiles).
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.web.memoryWarning() }
        }
        for n in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHeat() }
            }
        }
        checkHeat()
    }

    /// The phone hot (iOS says serious or critical) or in Low Power Mode: both maps draw
    /// fewer frames, the 3D one fewer pixels and no hill shading, until that is over.
    nonisolated static func shouldCool(_ t: ProcessInfo.ThermalState, lowPower: Bool) -> Bool {
        lowPower || t == .serious || t == .critical
    }
    private(set) var cool = false
    /// Hot or saving power right now (the radar asks when it draws).
    nonisolated static var coolNow: Bool {
        shouldCool(ProcessInfo.processInfo.thermalState, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
    private func checkHeat() {
        let c = Self.coolNow
        guard c != cool else { return }
        cool = c
        osm.cool = c
        web.cool = c
    }

    /// Drive mode (a full-screen cover) is over the map: neither map draws. Under the cover
    /// the map stayed in the window and kept drawing every frame, unseen (about a third of
    /// the app's CPU while driving). Both still get every hex, so they are ready again.
    var covered = false { didSet { if covered != oldValue { applyShown() } } }
    /// The Map is not on screen (another tab): the 3D page draws nothing and, when iOS is
    /// short of memory, is let go (WebMap.memoryWarning).
    var offScreen = false { didSet { if offScreen != oldValue { applyShown() } } }
    private func applyShown() {
        osm.view.isHidden = look.on || covered
        // Hidden in 2D too: under the 2D map it still counted as shown and could keep drawing.
        web.view.isHidden = !look.on || covered
        web.active = look.on && !covered && !offScreen
    }

    /// 3D on or off, buildings, columns, dark or light. Switching hands the camera over.
    func setLook(_ v: Map3D, animated: Bool = true) {
        let switching = v.on != look.on
        // Following or not, as on the map on screen now: each map keeps its own flag, and the
        // other one's was still "following" after the map had been moved away by hand, so the
        // switch jumped back to your position.
        let wasFollowing = follow
        look = v
        osm.mapStyle = v.style
        web.setLook(style: v.style, buildings: v.buildings, columns: v.columns)
        // The hidden map stops drawing; it still gets every hex, so it is ready.
        applyShown()
        guard switching else { return }
        if v.on {
            // Both are MapLibre: the same zoom numbers.
            web.jump(to: osm.view.centerCoordinate, zoomGL: osm.view.zoomLevel, bearing: osm.view.direction)
        } else {
            // the map as turned in 3D (by hand or heading-up): it used to snap back to north
            osm.view.setCenter(web.center, zoomLevel: web.zoomGL, direction: web.bearing, animated: false)
            osm.regionChanged()
        }
        if wasFollowing { followNow() } else { (v.on ? web : osm as FollowingMap).stopFollowing() }
        onFollowChange?(follow)
        onOffline?(offline)
    }

    /// The base map of the map on screen could not be fetched: a plain page until it can.
    var offline: Bool { look.on ? web.offline : osm.offline }
    var onOffline: ((Bool) -> Void)?

    /// Opens where the map was left, not following "you" (the first GPS fix does not move
    /// it either); GPS stays on.
    func holdView(lat: Double, lon: Double, zoom: Double) {
        let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        osm.view.setCenter(c, zoomLevel: zoom, animated: false)
        web.jump(to: c, zoomGL: zoom, bearing: 0)
        osm.holdView(); web.holdView()
        onFollowChange?(false)
    }

    /// Peaks, place names, roads, borders on or off (both maps).
    func setShow(_ s: MapShow) { osm.show = s; web.setShow(s) }

    func followNow() { look.on ? web.followNow() : osm.followNow() }

    // The map keys (MapKeys): on the map on screen.
    private var onScreen: PointerMap { look.on ? web : osm }
    /// Takes the mouse for the map on screen (LiveMapView puts its layer on top).
    private(set) lazy var mouse = MouseControls { [weak self] in self?.onScreen }
    private var size: CGSize { (look.on ? web.view : osm.view).bounds.size }
    func keyZoom(_ levels: Double) { onScreen.pointerZoom(levels, at: nil, animated: true) }
    /// A quarter of the view towards (dx, dy): right and down are positive.
    func keyPan(dx: CGFloat, dy: CGFloat) {
        onScreen.pointerPan(CGPoint(x: -dx * size.width / 4, y: -dy * size.height / 4), animated: true)
    }
    func keyTurn(_ degrees: Double) { onScreen.pointerTurn(degrees: degrees, tilt: 0) }
    /// Tilts the map.
    func keyTilt(_ degrees: Double) { onScreen.pointerTurn(degrees: 0, tilt: degrees) }
    func keyNorth() { onScreen.pointerNorth() }
    #if DEBUG
    /// The view in numbers for the mouse UI test (`-mapProbe YES`): zoom, bearing, tilt, centre.
    var probe: String {
        let c = camera
        return String(format: "%.3f %.1f %.1f %.5f %.5f", c.zoom, look.on ? web.bearing : osm.view.direction,
                      look.on ? web.pitch : Double(osm.view.camera.pitch), c.lat, c.lon)
    }
    #endif
    /// Where the map on screen looks (MapLibre zoom numbers on both).
    var camera: (lat: Double, lon: Double, zoom: Double) {
        look.on ? (web.center.latitude, web.center.longitude, web.zoomGL)
                : (osm.view.centerCoordinate.latitude, osm.view.centerCoordinate.longitude, osm.view.zoomLevel)
    }
    func zoom() -> Int { look.on ? web.zoom() : osm.zoom() }
    func visibleBBox() -> CoverageBBox { look.on ? web.visibleBBox() : osm.visibleBBox() }

    func setHeading(_ h: CLLocationDirection?) { osm.setHeading(h); web.setHeading(h) }
    /// The compass while no capture runs: the map on screen turns now (heading-up).
    func compassHeading(_ h: CLLocationDirection) {
        if look.on { web.compassHeading(h); osm.setHeading(h) } else { osm.compassHeading(h); web.setHeading(h) }
    }
    func setPosition(lat: Double, lon: Double) { osm.setPosition(lat: lat, lon: lon); web.setPosition(lat: lat, lon: lon) }
    func addPoint(lat: Double, lon: Double, snr: Double?) { osm.addPoint(lat: lat, lon: lon, snr: snr); web.addPoint(lat: lat, lon: lon, snr: snr) }
    func pulseFresh(lat: Double, lon: Double) { if !look.on { osm.pulseFresh(lat: lat, lon: lon) } }
    func addTrail(lat: Double, lon: Double) { osm.addTrail(lat: lat, lon: lon); web.addTrail(lat: lat, lon: lon) }
    func clearTrail() { osm.clearTrail(); web.clearTrail() }
    func clearLive() { osm.clearLive(); web.clearLive() }
    func setServerCoverage(_ a: CoverageAnswer?) { osm.setServerCoverage(a); web.setServerCoverage(a) }
    /// CoreScope's nodes (empty: none shown).
    func setNodes(_ n: [MeshNode]) { osm.setNodes(n); web.setNodes(n) }
    /// A live packet's route, animated on the map on screen (colour: "#rrggbb").
    func addLivePath(_ pts: [LatLon], color: String) { look.on ? web.addLivePath(pts, color: color) : osm.addLivePath(pts, color: color) }
    func clearLivePaths() { osm.clearLivePaths(); web.clearLivePaths() }
    /// Lines between nodes (important links, a node's neighbours) and rings round the nodes
    /// a neighbour view involves.
    func setLinks(_ l: [MapLink], rings: [LatLon]) { osm.setLinks(l, rings: rings); web.setLinks(l, rings: rings) }
    func setPrediction(_ p: PredictionOverlay?, imageChanged: Bool) {
        osm.setPrediction(p, imageChanged: imageChanged); web.setPrediction(p, imageChanged: imageChanged)
    }
    /// The tapped node, marked so it stands out (nil: none).
    func setSelected(_ n: MeshNode?) {
        osm.setSelected(n); web.setSelected(n)
        if let n { reveal(n.position) }
    }
    /// The tapped coverage cell, outlined so it stands out (nil: none).
    func setSelectedCell(_ c: CoverageCell?) {
        osm.setSelectedCell(c); web.setSelectedCell(c)
        if let c, !c.ring.isEmpty {
            reveal(LatLon(lat: c.ring.map(\.lat).reduce(0, +) / Double(c.ring.count),
                          lon: c.ring.map(\.lon).reduce(0, +) / Double(c.ring.count)))
        }
    }
    /// Nodes grouped into numbered circles when zoomed out.
    func setCluster(_ on: Bool) { osm.cluster = on; web.cluster = on }

    /// A tapped link: the line stands out and both nodes get a pin (nil: none).
    func setSelectedLink(_ a: MeshNode?, _ b: MeshNode?) { osm.setSelectedLink(a, b); web.setSelectedLink(a, b) }

    /// Both points in view, above `bottom` points (a sheet) and clear of the buttons.
    func fit(_ a: LatLon, _ b: LatLon, bottom: CGFloat) { look.on ? web.fit(a, b, bottom: bottom) : osm.fit(a, b, bottom: bottom) }

    /// All the points in view (their bounding box), above `bottom` points.
    func fit(_ points: [LatLon], bottom: CGFloat) {
        guard let f = points.first else { return }
        var sw = f, ne = f
        for p in points {
            sw = LatLon(lat: min(sw.lat, p.lat), lon: min(sw.lon, p.lon))
            ne = LatLon(lat: max(ne.lat, p.lat), lon: max(ne.lon, p.lon))
        }
        fit(sw, ne, bottom: bottom)
    }

    /// The sheet for a tapped node or cell covers the bottom of the map: what it is about
    /// moves to the middle when it would be hidden under it (following GPS stops).
    static let sheetCover: CGFloat = 340
    private func reveal(_ p: LatLon) { look.on ? web.reveal(p, cover: Self.sheetCover) : osm.reveal(p, cover: Self.sheetCover) }
    /// What a node's label shows: name, hash, or both.
    func setNodeLabel(_ m: NodeLabelMode) { osm.nodeLabel = m; web.nodeLabel = m }

    var trailPointCount: Int { osm.trailPointCount }
    var summary: (live: Int, server: Int) { look.on ? web.summary : osm.summary }
}

/// The map on screen: the flat OSM map, or the 3D web map over it.
struct LiveMapView: View {
    let map: LiveMap
    let is3D: Bool
    var body: some View {
        ZStack {
            MapHost(view: map.osm.view).allowsHitTesting(!is3D)
            if is3D { MapHost(view: map.web.view) }
            MapHost(view: map.mouse.layer)
        }
    }
}

private struct MapHost: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ v: UIView, context: Context) {}
}

/// Line of sight over the terrain between two 10 m masts (from the 3D map's heights).
struct LinkLos: Equatable {
    /// The heights along the line are not loaded yet.
    var pending: Bool
    /// The least clearance between the line and the ground, in metres (negative: blocked).
    var clearanceM = 0
    /// Where that is, from the first node.
    var atKm = 0.0
    /// The share of the line that is under ground (0–1).
    var blockedShare = 0.0
    static let pending = LinkLos(pending: true)
    var clear: Bool { !pending && clearanceM >= 0 }
}

/// Both maps: stop following quietly (LiveMap.setLook reports the result itself).
@MainActor
protocol FollowingMap: AnyObject { func stopFollowing() }
// (both also have holdView(): not following, and the first GPS fix leaves the view alone)
extension OSMMap: FollowingMap {}
extension WebMap: FollowingMap {}
