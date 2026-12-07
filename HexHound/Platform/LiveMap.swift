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

/// The SNR colour band: 0 no signal, 1 ≥ 5 dB, 2 ≥ -3, 3 ≥ -10, 4 below.
func snrBand(_ snr: Double?) -> Int {
    guard let s = snr else { return 0 }
    return s >= 5 ? 1 : s >= -3 ? 2 : s >= -10 ? 3 : 4
}

let bandColors = [
    UIColor(red: 0.290, green: 0.353, blue: 0.376, alpha: 1),   // #4a5a60 no signal
    UIColor(red: 0.000, green: 0.898, blue: 1.000, alpha: 1),   // #00e5ff strong, scope cyan
    UIColor(red: 0.651, green: 1.000, blue: 0.239, alpha: 1),   // #a6ff3d good, lime
    UIColor(red: 1.000, green: 0.702, blue: 0.000, alpha: 1),   // #ffb300 weak, amber
    UIColor(red: 1.000, green: 0.180, blue: 0.388, alpha: 1),   // #ff2e63 faint, hot red
]

func snrColor(_ snr: Double?) -> UIColor { bandColors[snrBand(snr)] }
func snrBandColor(_ band: Int) -> UIColor { bandColors[max(0, min(bandColors.count - 1, band))] }

/// How the Map tab looks. Stored by AppModel.
struct Map3D: Equatable {
    var on = false          // 3D view (MapLibre GL JS: terrain, haze, tilt)
    var buildings = true    // 3D buildings in the 3D view
    var columns = true      // this session's hexes as columns in the 3D view
    var dark = true         // dark or light map, flat and 3D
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

/// CoreScope's nodes on the map (both maps; the 3D page has the same values): a dot in the
/// role's colour (CoreScope's own colours), repeaters a little larger. Labels: repeaters
/// from zoom 11, the rest from 13, repeaters placed first.
enum NodeLayer {
    static let colors: [(role: String, hex: String)] = [
        ("repeater", "#D55E00"), ("companion", "#56B4E9"), ("room", "#009E73"), ("sensor", "#F0E442"),
    ]
    static let otherHex = "#9E9E9E"
    static var color: [Any] {
        var m: [Any] = ["match", ["get", "role"]]
        for c in colors { m += [c.role, c.hex] }
        return m + [otherHex]
    }
    /// Radius by zoom, repeaters larger; `scale` for the glow under the dot.
    static func radius(scale k: Double) -> [Any] {
        func r(_ rep: Double, _ other: Double) -> [Any] { ["match", ["get", "role"], "repeater", rep * k, other * k] }
        return ["interpolate", ["linear"], ["zoom"], 6, r(2.5, 2), 11, r(4.5, 3.5), 16, r(7, 5.5)]
    }
    static var label: [Any] {
        ["step", ["zoom"], ["case", ["==", ["get", "role"], "repeater"], ["get", "label"], ""], 13, ["get", "label"]]
    }
    static var sortKey: [Any] { ["case", ["==", ["get", "role"], "repeater"], 0, 1] }
    static let labelMinZoom = 11.0

    /// The dot colour of a role, for the app's own views.
    static func uiColor(role: String) -> UIColor {
        let hex = colors.first { $0.role == role }?.hex ?? otherHex
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return UIColor(red: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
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
    var onNodeTap: ((MeshNode) -> Void)?

    init() {
        osm.onFollowChange = { [weak self] f in if self?.look.on == false { self?.onFollowChange?(f) } }
        web.onFollowChange = { [weak self] f in if self?.look.on == true { self?.onFollowChange?(f) } }
        osm.onRegionChange = { [weak self] b, z in if self?.look.on == false { self?.onRegionChange?(b, z) } }
        web.onRegionChange = { [weak self] b, z in if self?.look.on == true { self?.onRegionChange?(b, z) } }
        osm.onCellTap = { [weak self] c in self?.onCellTap?(c) }
        web.onCellTap = { [weak self] c in self?.onCellTap?(c) }
        osm.onNodeTap = { [weak self] n in self?.onNodeTap?(n) }
        web.onNodeTap = { [weak self] n in self?.onNodeTap?(n) }
    }

    /// 3D on or off, buildings, columns, dark or light. Switching hands the camera over.
    func setLook(_ v: Map3D, animated: Bool = true) {
        let switching = v.on != look.on
        look = v
        osm.dark = v.dark
        web.setLook(dark: v.dark, buildings: v.buildings, columns: v.columns)
        // The hidden map stops drawing; it still gets every hex, so it is ready.
        osm.view.isHidden = v.on
        web.active = v.on
        guard switching else { return }
        if v.on {
            // Both are MapLibre: the same zoom numbers.
            web.jump(to: osm.view.centerCoordinate, zoomGL: osm.view.zoomLevel, bearing: osm.view.direction)
        } else {
            osm.view.setCenter(web.center, zoomLevel: web.zoomGL, direction: headingUp ? web.bearing : 0, animated: false)
            osm.regionChanged()
        }
        if follow { followNow() }
        onFollowChange?(follow)
    }

    /// Peaks, place names, roads, borders on or off (both maps).
    func setShow(_ s: MapShow) { osm.show = s; web.setShow(s) }

    func followNow() { look.on ? web.followNow() : osm.followNow() }
    func zoom() -> Int { look.on ? web.zoom() : osm.zoom() }
    func visibleBBox() -> CoverageBBox { look.on ? web.visibleBBox() : osm.visibleBBox() }

    func setHeading(_ h: CLLocationDirection?) { osm.setHeading(h); web.setHeading(h) }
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
        }
    }
}

private struct MapHost: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ v: UIView, context: Context) {}
}
