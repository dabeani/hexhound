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

    init() {
        osm.onFollowChange = { [weak self] f in if self?.look.on == false { self?.onFollowChange?(f) } }
        web.onFollowChange = { [weak self] f in if self?.look.on == true { self?.onFollowChange?(f) } }
        osm.onRegionChange = { [weak self] b, z in if self?.look.on == false { self?.onRegionChange?(b, z) } }
        web.onRegionChange = { [weak self] b, z in if self?.look.on == true { self?.onRegionChange?(b, z) } }
        osm.onCellTap = { [weak self] c in self?.onCellTap?(c) }
        web.onCellTap = { [weak self] c in self?.onCellTap?(c) }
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

    var trailPointCount: Int { osm.trailPointCount }
    var summary: (live: Int, server: Int) { look.on ? web.summary : osm.summary }
}

/// The map on screen: the flat OSM map, or Apple's 3D map.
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
