// The Map tab: two maps driven together. Flat, it is OpenStreetMap (OSMMap, MapLibre with
// OpenFreeMap's dark or light style); in 3D it is Apple's map with real elevation, so
// mountains stand up (AppleMap, MapKit). Both get every hex, CoreScope cell, trail point
// and position, so switching shows the same picture at once; the camera is handed over
// (centre, zoom, heading). Only the map on screen reports pans and asks for coverage.
//
// One LiveMap lives for the whole app run, so the hexes survive switching tabs.
import HexHoundKit
@preconcurrency import MapLibre
import MapKit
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
    var on = false          // 3D view (Apple's map, tilted, with elevation)
    var buildings = true    // 3D buildings in the 3D view
    var dark = true         // dark or light map, flat and 3D
}

@MainActor
final class LiveMap {
    let osm = OSMMap()
    let apple = AppleMap()
    private(set) var look = Map3D()

    var headingUp = false { didSet { osm.headingUp = headingUp; apple.headingUp = headingUp } }
    var follow: Bool { look.on ? apple.follow : osm.follow }
    var onFollowChange: ((Bool) -> Void)?
    /// The visible area changed (pan or zoom settled): CoverageLayer loads that view.
    var onRegionChange: ((CoverageBBox, Int) -> Void)?
    var onCellTap: ((CoverageCell) -> Void)?

    init() {
        osm.onFollowChange = { [weak self] f in if self?.look.on == false { self?.onFollowChange?(f) } }
        apple.onFollowChange = { [weak self] f in if self?.look.on == true { self?.onFollowChange?(f) } }
        osm.onRegionChange = { [weak self] b, z in if self?.look.on == false { self?.onRegionChange?(b, z) } }
        apple.onRegionChange = { [weak self] b, z in if self?.look.on == true { self?.onRegionChange?(b, z) } }
        osm.onCellTap = { [weak self] c in self?.onCellTap?(c) }
        apple.onCellTap = { [weak self] c in self?.onCellTap?(c) }
    }

    /// 3D on or off, buildings, dark or light. Switching hands the camera over.
    func setLook(_ v: Map3D, animated: Bool = true) {
        let switching = v.on != look.on
        look = v
        // The hidden map stops drawing; it still gets every hex, so it is ready.
        osm.view.isHidden = v.on
        apple.view.isHidden = !v.on
        osm.dark = v.dark
        apple.dark = v.dark
        apple.buildings = v.buildings
        guard switching else { return }
        if v.on {
            // Same place and zoom, tilted; MapLibre's camera distance is in metres too.
            let cam = osm.view.camera
            apple.look(at: osm.view.centerCoordinate, distance: max(cam.viewingDistance, 300),
                       heading: osm.view.direction, animated: false)
            apple.regionChanged()
        } else {
            let cam = MLNMapCamera(lookingAtCenter: apple.view.centerCoordinate, altitude: max(apple.distance, 300),
                                   pitch: 0, heading: headingUp ? apple.view.camera.heading : 0)
            osm.view.setCamera(cam, animated: false)
            osm.regionChanged()
        }
        if follow { followNow() }
        onFollowChange?(follow)
    }

    func followNow() { look.on ? apple.followNow() : osm.followNow() }
    func zoom() -> Int { look.on ? apple.zoom() : osm.zoom() }
    func visibleBBox() -> CoverageBBox { look.on ? apple.visibleBBox() : osm.visibleBBox() }

    func setHeading(_ h: CLLocationDirection?) { osm.setHeading(h); apple.setHeading(h) }
    func setPosition(lat: Double, lon: Double) { osm.setPosition(lat: lat, lon: lon); apple.setPosition(lat: lat, lon: lon) }
    func addPoint(lat: Double, lon: Double, snr: Double?) { osm.addPoint(lat: lat, lon: lon, snr: snr); apple.addPoint(lat: lat, lon: lon, snr: snr) }
    func pulseFresh(lat: Double, lon: Double) { (look.on ? apple.pulseFresh : osm.pulseFresh)(lat, lon) }
    func addTrail(lat: Double, lon: Double) { osm.addTrail(lat: lat, lon: lon); apple.addTrail(lat: lat, lon: lon) }
    func clearTrail() { osm.clearTrail(); apple.clearTrail() }
    func clearLive() { osm.clearLive(); apple.clearLive() }
    func setServerCoverage(_ a: CoverageAnswer?) { osm.setServerCoverage(a); apple.setServerCoverage(a) }

    var trailPointCount: Int { osm.trailPointCount }
    var summary: (live: Int, server: Int) { look.on ? apple.summary : osm.summary }
}

/// The map on screen: the flat OSM map, or Apple's 3D map.
struct LiveMapView: View {
    let map: LiveMap
    let is3D: Bool
    var body: some View {
        ZStack {
            MapHost(view: map.osm.view).allowsHitTesting(!is3D)
            MapHost(view: map.apple.view).allowsHitTesting(is3D)
        }
    }
}

private struct MapHost: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ v: UIView, context: Context) {}
}
