// Real-time local coverage map (src/localmap.js) on MapKit: this session's receptions
// aggregated into the SAME hex cells as CoreScope's coverage map (HexGrid, a port of
// cmd/server/hexgrid.go), drawn live, offline-capable and with no server round-trip.
// The live grid is clamped one step coarser than the server's (liveRes) so cells stay
// visible while driving.
//
// One LiveMap lives for the whole app run, like the Leaflet map in the web app, so the
// hexes survive switching tabs.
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

final class HexOverlay: MKPolygon {
    var best: Double?
    var count = 0
}

@MainActor
final class LiveMap: NSObject, MKMapViewDelegate {
    static let pointCap = 5000

    let view = MKMapView()
    private var points: [(lat: Double, lon: Double, snr: Double?)] = []
    private var cells: [String: HexOverlay] = [:]
    private var res = 10
    private var centered = false
    private(set) var follow = true
    private let me = MKPointAnnotation()
    private var meAdded = false
    var onFollowChange: ((Bool) -> Void)?

    override init() {
        super.init()
        view.delegate = self
        view.showsCompass = true
        view.showsScale = true
        view.pointOfInterestFilter = .excludingAll
        view.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 50.85, longitude: 4.5),
                                          span: MKCoordinateSpan(latitudeDelta: 2.5, longitudeDelta: 2.5)), animated: false)
        res = liveRes(zoom())
        // Dragging stops following, so the trail can be inspected; the follow button
        // turns it back on (the 📍 control of the web map).
        let pan = UIPanGestureRecognizer(target: self, action: #selector(userPanned(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    @objc private func userPanned(_ g: UIPanGestureRecognizer) {
        if g.state == .began, follow { follow = false; onFollowChange?(false) }
    }

    func followNow() {
        follow = true
        onFollowChange?(true)
        if meAdded { view.setCenter(me.coordinate, animated: true) }
    }

    /// Web-Mercator zoom level of the visible region (Leaflet's getZoom()).
    private func zoom() -> Int {
        let width = max(Double(view.bounds.width), 320)
        let lonDelta = max(view.region.span.longitudeDelta, 1e-9)
        return Int(log2(360 * width / (lonDelta * 256)).rounded(.down))
    }

    private func liveRes(_ zoom: Int) -> Int { min(10, HexGrid.hexResForZoom(Double(zoom))) }

    private func upsert(_ lat: Double, _ lon: Double, _ snr: Double?) {
        let id = HexGrid.hexCellAt(lat: lat, lon: lon, res: res)
        var cell = cells[id]
        if cell == nil {
            guard let ring = HexGrid.hexBoundary(id) else { return }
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

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        do {
            guard let h = overlay as? HexOverlay else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolygonRenderer(polygon: h)
            r.fillColor = snrColor(h.best).withAlphaComponent(0.65)
            r.strokeColor = UIColor.black.withAlphaComponent(0.5)
            r.lineWidth = 1
            return r
        }
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        do {
            guard annotation === me else { return nil }
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "me") ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "me")
            let size: CGFloat = 14
            let img = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
                UIColor.white.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: size, height: size))
                UIColor(red: 0.231, green: 0.510, blue: 0.965, alpha: 1).setFill() // #3b82f6
                ctx.cgContext.fillEllipse(in: CGRect(x: 2.5, y: 2.5, width: size - 5, height: size - 5))
            }
            v.image = img
            v.annotation = annotation
            return v
        }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        do {
            let nr = liveRes(zoom())
            if nr != res { res = nr; rebuild() }
        }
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
