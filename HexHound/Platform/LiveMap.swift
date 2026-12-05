// The Map tab on MapKit, two layers in CoreScope's coverage grid (ScreenHexGrid: a hex is
// ~28 px at every zoom, resolution = zoom):
//   - known coverage from CoreScope (/api/rx-coverage, CoverageLayer), pale, underneath;
//     cells driven without hearing anything ("dead spots") dashed grey
//   - this session's receptions, live and bright, on top
// Both use the same cells, so a live hex sits exactly on the CoreScope hex it adds to.
// Tapping a CoreScope cell shows what was heard there.
//
// One LiveMap lives for the whole app run, so the hexes survive switching tabs.
import HexHoundKit
import MapKit
import SwiftUI
import UIKit

func snrColor(_ snr: Double?) -> UIColor {
    guard let s = snr else { return UIColor(red: 0.584, green: 0.647, blue: 0.651, alpha: 1) }   // #95a5a6
    if s >= 5 { return UIColor(red: 0.180, green: 0.800, blue: 0.443, alpha: 1) }               // #2ecc71
    if s >= -3 { return UIColor(red: 0.945, green: 0.769, blue: 0.059, alpha: 1) }              // #f1c40f
    if s >= -10 { return UIColor(red: 0.902, green: 0.494, blue: 0.133, alpha: 1) }             // #e67e22
    return UIColor(red: 0.906, green: 0.298, blue: 0.235, alpha: 1)                             // #e74c3c
}

/// A live hex of this session.
final class HexOverlay: MKPolygon {
    var best: Double?
    var count = 0
}

/// A hex of known coverage from CoreScope.
final class ServerHexOverlay: MKPolygon {
    var cell: CoverageCell?
}

/// A hex someone drove through without hearing anything.
final class GapOverlay: MKPolygon {}

@MainActor
final class LiveMap: NSObject, MKMapViewDelegate {
    static let pointCap = 5000

    let view = MKMapView()
    private var points: [(lat: Double, lon: Double, snr: Double?)] = []
    private var cells: [String: HexOverlay] = [:]
    private var serverOverlays: [MKOverlay] = []
    private var res = 10
    private var centered = false
    private(set) var follow = true
    private let me = MKPointAnnotation()
    private var meAdded = false
    var onFollowChange: ((Bool) -> Void)?
    /// The visible area changed (pan or zoom settled): CoverageLayer loads that view.
    var onRegionChange: ((CoverageBBox, Int) -> Void)?
    var onCellTap: ((CoverageCell) -> Void)?

    override init() {
        super.init()
        view.delegate = self
        view.showsCompass = true
        view.showsScale = true
        view.pointOfInterestFilter = .excludingAll
        view.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 50.85, longitude: 4.5),
                                          span: MKCoordinateSpan(latitudeDelta: 2.5, longitudeDelta: 2.5)), animated: false)
        res = ScreenHexGrid.resForZoom(zoom())
        // Dragging stops following, so the trail can be inspected; the follow button
        // turns it back on (the 📍 control of the web map).
        let pan = UIPanGestureRecognizer(target: self, action: #selector(userPanned(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    @objc private func userPanned(_ g: UIPanGestureRecognizer) {
        if g.state == .began, follow { follow = false; onFollowChange?(false) }
    }

    /// The CoreScope cell under the finger, if any.
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let pt = MKMapPoint(view.convert(g.location(in: view), toCoordinateFrom: view))
        for o in serverOverlays {
            guard let s = o as? ServerHexOverlay, let c = s.cell, let r = view.renderer(for: s) as? MKPolygonRenderer else { continue }
            if r.path?.contains(r.point(for: pt)) == true { onCellTap?(c); return }
        }
    }

    func followNow() {
        follow = true
        onFollowChange?(true)
        if meAdded { view.setCenter(me.coordinate, animated: true) }
    }

    /// Web-Mercator zoom level of the visible region (Leaflet's getZoom()).
    func zoom() -> Int {
        let width = max(Double(view.bounds.width), 320)
        let lonDelta = max(view.region.span.longitudeDelta, 1e-9)
        return Int(log2(360 * width / (lonDelta * 256)).rounded(.down))
    }

    func visibleBBox() -> CoverageBBox {
        let r = view.region
        return CoverageBBox(minLat: max(-ScreenHexGrid.maxLat, r.center.latitude - r.span.latitudeDelta / 2),
                            minLon: max(-180, r.center.longitude - r.span.longitudeDelta / 2),
                            maxLat: min(ScreenHexGrid.maxLat, r.center.latitude + r.span.latitudeDelta / 2),
                            maxLon: min(180, r.center.longitude + r.span.longitudeDelta / 2))
    }

    // MARK: Live layer

    private func upsert(_ lat: Double, _ lon: Double, _ snr: Double?) {
        let id = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: res)
        var cell = cells[id]
        if cell == nil {
            guard let ring = ScreenHexGrid.boundary(id) else { return }
            let coords = ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            let poly = HexOverlay(coordinates: coords, count: coords.count)
            cells[id] = poly
            cell = poly
            view.addOverlay(poly, level: .aboveRoads)
        }
        guard let c = cell else { return }
        c.count += 1
        if let s = snr, c.best == nil || s > c.best! {
            c.best = s
            // MapKit renders an overlay once; re-add it to repaint in its new colour.
            view.removeOverlay(c)
            view.addOverlay(c, level: .aboveRoads)
        }
    }

    private func rebuild() {
        view.removeOverlays(Array(cells.values))
        cells = [:]
        for p in points { upsert(p.lat, p.lon, p.snr) }
    }

    /// Live GPS: moves the "you are here" dot and keeps it centred while following.
    func setPosition(lat: Double, lon: Double) {
        me.coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        if !meAdded { view.addAnnotation(me); meAdded = true }
        if !centered {
            centered = true
            view.setRegion(MKCoordinateRegion(center: me.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500), animated: false)
        } else if follow {
            view.setCenter(me.coordinate, animated: true)
        }
    }

    /// A mapped reception: a hex, and the position synced.
    func addPoint(lat: Double, lon: Double, snr: Double?) {
        points.append((lat, lon, snr))
        if points.count > Self.pointCap { points.removeFirst() }
        upsert(lat, lon, snr)
        setPosition(lat: lat, lon: lon)
    }

    // MARK: CoreScope layer

    /// Replaces the known-coverage layer (nil clears it). Added below the live hexes.
    func setServerCoverage(_ a: CoverageAnswer?) {
        view.removeOverlays(serverOverlays)
        serverOverlays = []
        guard let a else { return }
        var add: [MKOverlay] = []
        for g in a.gaps {
            let coords = g.ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            add.append(GapOverlay(coordinates: coords, count: coords.count))
        }
        for c in a.cells {
            let coords = c.ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            let o = ServerHexOverlay(coordinates: coords, count: coords.count)
            o.cell = c
            add.append(o)
        }
        serverOverlays = add
        // .aboveRoads, inserted under the first live hex so the session stays on top.
        if let firstLive = view.overlays(in: .aboveRoads).first(where: { $0 is HexOverlay }) {
            for o in add { view.insertOverlay(o, below: firstLive) }
        } else {
            view.addOverlays(add, level: .aboveRoads)
        }
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let h = overlay as? HexOverlay {
            let r = MKPolygonRenderer(polygon: h)
            r.fillColor = snrColor(h.best).withAlphaComponent(0.7)
            r.strokeColor = UIColor.black.withAlphaComponent(0.55)
            r.lineWidth = 1
            return r
        }
        if let s = overlay as? ServerHexOverlay {
            let r = MKPolygonRenderer(polygon: s)
            let c = s.cell
            r.fillColor = snrColor(c?.hasSig == true ? c?.bestSnr : nil).withAlphaComponent(0.32)
            r.strokeColor = UIColor.white.withAlphaComponent(0.18)
            r.lineWidth = 0.5
            return r
        }
        if let g = overlay as? GapOverlay {
            let r = MKPolygonRenderer(polygon: g)
            r.fillColor = UIColor.gray.withAlphaComponent(0.18)
            r.strokeColor = UIColor(red: 0.906, green: 0.298, blue: 0.235, alpha: 0.55)
            r.lineWidth = 1
            r.lineDashPattern = [3, 3]
            return r
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation === me else { return nil }
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: "me") ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "me")
        let size: CGFloat = 14
        v.image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: size, height: size))
            UIColor(red: 0.231, green: 0.510, blue: 0.965, alpha: 1).setFill() // #3b82f6
            ctx.cgContext.fillEllipse(in: CGRect(x: 2.5, y: 2.5, width: size - 5, height: size - 5))
        }
        v.annotation = annotation
        return v
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        let z = zoom()
        let nr = ScreenHexGrid.resForZoom(z)
        if nr != res { res = nr; rebuild() }
        onRegionChange?(visibleBBox(), z)
    }
}

extension LiveMap: UIGestureRecognizerDelegate {
    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

struct LiveMapView: UIViewRepresentable {
    let map: LiveMap
    func makeUIView(context: Context) -> MKMapView { map.view }
    func updateUIView(_ v: MKMapView, context: Context) {}
}
