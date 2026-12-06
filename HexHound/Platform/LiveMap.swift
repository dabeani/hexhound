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

/// The live layer: one overlay per SNR band holding all of this session's hexes in that
/// band. A reception that adds a hex or raises one to a better band redraws only that band.
final class LiveBandOverlay: MKMultiPolygon {
    var band = 0
}

/// The route driven this session: a thin line over the hexes.
final class TrailOverlay: MKPolyline {}

/// A short glow over a hex that just appeared (cyan) or was never covered before (lime,
/// pulsing). Removed when its animation ends.
final class FlashOverlay: MKPolygon {
    var color: UIColor = .white
    var pulses = 1
}

/// One live hex: its outline, best SNR so far, and which batch of its band draws it.
private struct LiveCell {
    let poly: MKPolygon
    var best: Double?
    var band: Int { snrBand(best) }
    var chunk = 0
}

/// A band's batch of cells: drawn as one overlay. Only a batch that changed is redrawn,
/// so a new cell on a long drive redraws ≤ chunkSize hexes, not every hex of its colour.
private struct ChunkKey: Hashable {
    let band: Int
    let index: Int
}

/// The CoreScope layer: one overlay per colour band (and one for dead spots) holding all
/// its hexes, so thousands of cells cost a handful of renderers instead of one each.
final class ServerBandOverlay: MKMultiPolygon {
    var band = 0          // snrBand, or -1 for dead spots
}

@MainActor
final class LiveMap: NSObject, MKMapViewDelegate {
    static let pointCap = 5000

    let view = MKMapView()
    private var points: [(lat: Double, lon: Double, snr: Double?)] = []
    private var cells: [String: LiveCell] = [:]
    static let chunkSize = 300
    private var chunks: [ChunkKey: [String]] = [:]        // cell ids per batch
    private var chunkCount: [Int: Int] = [:]              // batches per band
    private var liveBands: [ChunkKey: LiveBandOverlay] = [:]
    private var dirtyBands: Set<ChunkKey> = []
    private var flushQueued = false
    // The trail: finished pieces of `trailPiece` points stay as they are; only the piece
    // being driven is redrawn when a point is added.
    static let trailPiece = 200
    private var trailDone: [TrailOverlay] = []
    private var trailOpen: [CLLocationCoordinate2D] = []
    private var trailOpenOverlay: TrailOverlay?
    private var serverOverlays: [MKOverlay] = []
    private var serverCells: [String: CoverageCell] = [:]   // by cell id, for taps
    private var serverRes: Int?
    private var res = 10
    private var centered = false
    private(set) var follow = true
    private let me = MKPointAnnotation()
    private var meAdded = false
    private var flashRenderers: [ObjectIdentifier: MKPolygonRenderer] = [:]
    /// Heading-up: while following, the map turns so the direction of travel points up.
    var headingUp = false { didSet { if !headingUp { turn(to: 0) } else if let h = heading { turn(to: h) } } }
    private var headingFrom: CLLocationCoordinate2D?
    private var heading: CLLocationDirection?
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
        // Muted dark base map, so the scope colours of the hexes carry the picture.
        let cfg = MKStandardMapConfiguration(emphasisStyle: .muted)
        cfg.pointOfInterestFilter = .excludingAll
        view.preferredConfiguration = cfg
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

    /// The CoreScope cell under the finger, if any: the grid says which cell it is.
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let res = serverRes else { return }
        let c = view.convert(g.location(in: view), toCoordinateFrom: view)
        if let cell = serverCells[ScreenHexGrid.cellAt(lat: c.latitude, lon: c.longitude, res: res)] { onCellTap?(cell) }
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
        if var c = cells[id] {
            guard let s = snr, c.best == nil || s > c.best! else { return }
            let before = c.band
            c.best = s
            if c.band != before {
                // Moves to the better band's open batch.
                let old = ChunkKey(band: before, index: c.chunk)
                chunks[old]?.removeAll { $0 == id }
                dirtyBands.insert(old)
                c.chunk = place(id, band: c.band)
            }
            cells[id] = c
        } else {
            guard let ring = ScreenHexGrid.boundary(id) else { return }
            let coords = ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            var c = LiveCell(poly: MKPolygon(coordinates: coords, count: coords.count), best: snr)
            c.chunk = place(id, band: c.band)
            cells[id] = c
            if !replaying { flash(coords, color: UIColor(red: 0, green: 0.898, blue: 1, alpha: 1), pulses: 1) }
        }
        scheduleFlush()
    }

    /// Puts a cell into its band's open batch (a new one when full); returns the batch.
    private func place(_ id: String, band: Int) -> Int {
        var n = chunkCount[band] ?? 0
        if n == 0 || (chunks[ChunkKey(band: band, index: n - 1)]?.count ?? 0) >= Self.chunkSize {
            chunks[ChunkKey(band: band, index: n)] = []
            n += 1
            chunkCount[band] = n
        }
        let k = ChunkKey(band: band, index: n - 1)
        chunks[k, default: []].append(id)
        dirtyBands.insert(k)
        return k.index
    }

    /// Redraws the changed bands once per run-loop turn (a zoom change replays thousands
    /// of points; they cost one redraw, not one each).
    private func scheduleFlush() {
        guard !flushQueued else { return }
        flushQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private func flush() {
        flushQueued = false
        let dirty = dirtyBands
        dirtyBands = []
        for k in dirty {
            if let old = liveBands.removeValue(forKey: k) { view.removeOverlay(old) }
            let polys = (chunks[k] ?? []).compactMap { cells[$0]?.poly }
            guard !polys.isEmpty else { continue }
            let o = LiveBandOverlay(polys)
            o.band = k.band
            liveBands[k] = o
            view.addOverlay(o, level: .aboveRoads)   // on top of the CoreScope layer
        }
    }

    private var replaying = false

    private func rebuild() {
        view.removeOverlays(Array(liveBands.values))
        liveBands = [:]
        cells = [:]
        chunks = [:]
        chunkCount = [:]
        dirtyBands = []
        replaying = true
        for p in points { upsert(p.lat, p.lon, p.snr) }
        replaying = false
    }

    /// Empties the live layer and the trail (after a demo drive).
    func clearLive() {
        points = []
        rebuild()
        clearTrail()
    }

    // MARK: Glow

    /// A first-ever cell (nobody covered it before): three lime pulses over its hex.
    func pulseFresh(lat: Double, lon: Double) {
        let id = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: res)
        guard let ring = ScreenHexGrid.boundary(id) else { return }
        flash(ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
              color: UIColor(red: 0.651, green: 1, blue: 0.239, alpha: 1), pulses: 3)
    }

    private func flash(_ coords: [CLLocationCoordinate2D], color: UIColor, pulses: Int) {
        let o = FlashOverlay(coordinates: coords, count: coords.count)
        o.color = color
        o.pulses = pulses
        view.addOverlay(o, level: .aboveLabels)
        let frames = 24 * pulses, key = ObjectIdentifier(o)
        Task { @MainActor [weak self] in
            for f in 1..<frames {
                try? await Task.sleep(nanoseconds: 41_666_667)   // 24 frames a second
                guard let self else { return }
                // Each pulse: bright, then fading out.
                let k = Double(f % 24) / 24
                if let r = self.flashRenderers[key] {
                    r.alpha = CGFloat(1 - k)
                    r.lineWidth = CGFloat(2 + 6 * k)
                    r.setNeedsDisplay()
                }
            }
            self?.view.removeOverlay(o)
            self?.flashRenderers[key] = nil
        }
    }

    // MARK: Heading-up

    private func turn(to h: CLLocationDirection) {
        let cam = view.camera.copy() as! MKMapCamera
        cam.heading = h
        view.setCamera(cam, animated: true)
    }

    /// The direction of travel from the last point at least 15 m back.
    private func noteMove(_ c: CLLocationCoordinate2D) {
        guard let from = headingFrom else { headingFrom = c; return }
        let a = CLLocation(latitude: from.latitude, longitude: from.longitude)
        let b = CLLocation(latitude: c.latitude, longitude: c.longitude)
        guard b.distance(from: a) >= 15 else { return }
        heading = Self.bearing(from, c)
        headingFrom = c
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDirection {
        let f1 = a.latitude * .pi / 180, f2 = b.latitude * .pi / 180, dl = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dl) * cos(f2), x = cos(f1) * sin(f2) - sin(f1) * cos(f2) * cos(dl)
        let deg = atan2(y, x) * 180 / .pi
        return deg < 0 ? deg + 360 : deg
    }

    // MARK: Trail

    /// A kept track point (SessionRecorder thins them to ≥ 15 m apart).
    func addTrail(lat: Double, lon: Double) {
        trailOpen.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        if let o = trailOpenOverlay { view.removeOverlay(o); trailOpenOverlay = nil }
        guard trailOpen.count >= 2 else { return }
        let o = TrailOverlay(coordinates: trailOpen, count: trailOpen.count)
        if trailOpen.count >= Self.trailPiece {
            trailDone.append(o)
            trailOpen = [trailOpen.last!]   // the next piece starts where this one ends
        } else {
            trailOpenOverlay = o
        }
        view.addOverlay(o, level: .aboveLabels)
    }

    /// A new session starts a new trail.
    func clearTrail() {
        view.removeOverlays(trailDone)
        if let o = trailOpenOverlay { view.removeOverlay(o) }
        trailDone = []
        trailOpen = []
        trailOpenOverlay = nil
    }

    var trailPointCount: Int { trailDone.reduce(0) { $0 + $1.pointCount - 1 } + trailOpen.count }

    /// Live hexes and CoreScope cells on screen (for VoiceOver).
    var summary: (live: Int, server: Int) { (cells.count, serverCells.count) }

    /// Live GPS: moves the "you are here" dot and keeps it centred while following.
    func setPosition(lat: Double, lon: Double) {
        me.coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        if !meAdded { view.addAnnotation(me); meAdded = true }
        noteMove(me.coordinate)
        if !centered {
            centered = true
            view.setRegion(MKCoordinateRegion(center: me.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500), animated: false)
        } else if follow {
            if headingUp, let h = heading {
                let cam = view.camera.copy() as! MKMapCamera
                cam.centerCoordinate = me.coordinate
                cam.heading = h
                view.setCamera(cam, animated: true)
            } else {
                view.setCenter(me.coordinate, animated: true)
            }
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
        serverCells = [:]
        serverRes = nil
        guard let a else { return }
        func poly(_ ring: [LatLon]) -> MKPolygon {
            let coords = ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            return MKPolygon(coordinates: coords, count: coords.count)
        }
        var bands: [Int: [MKPolygon]] = [:]
        if !a.gaps.isEmpty { bands[-1] = a.gaps.map { poly($0.ring) } }
        for c in a.cells {
            bands[snrBand(c.hasSig ? c.bestSnr : nil), default: []].append(poly(c.ring))
            serverCells[c.cell] = c
        }
        serverRes = a.cells.first.flatMap { Int($0.cell.split(separator: ":").first ?? "") }
        let add: [MKOverlay] = bands.keys.sorted().map { b in
            let o = ServerBandOverlay(bands[b]!)
            o.band = b
            return o
        }
        serverOverlays = add
        // .aboveRoads, inserted under the first live hex so the session stays on top.
        if let firstLive = view.overlays(in: .aboveRoads).first(where: { $0 is LiveBandOverlay }) {
            for o in add { view.insertOverlay(o, below: firstLive) }
        } else {
            view.addOverlays(add, level: .aboveRoads)
        }
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let h = overlay as? LiveBandOverlay {
            let r = MKMultiPolygonRenderer(multiPolygon: h)
            r.fillColor = bandColors[h.band].withAlphaComponent(0.7)
            r.strokeColor = UIColor.black.withAlphaComponent(0.55)
            r.lineWidth = 1
            return r
        }
        if let f = overlay as? FlashOverlay {
            let r = MKPolygonRenderer(polygon: f)
            r.fillColor = f.color.withAlphaComponent(0.35)
            r.strokeColor = f.color
            r.lineWidth = 2
            flashRenderers[ObjectIdentifier(f)] = r
            return r
        }
        if let t = overlay as? TrailOverlay {
            let r = MKPolylineRenderer(polyline: t)
            r.strokeColor = UIColor.white.withAlphaComponent(0.85) // the route, white like the "you" marker
            r.lineWidth = 3
            r.lineCap = .round
            r.lineJoin = .round
            return r
        }
        if let s = overlay as? ServerBandOverlay {
            let r = MKMultiPolygonRenderer(multiPolygon: s)
            if s.band < 0 {   // dead spots
                r.fillColor = UIColor.gray.withAlphaComponent(0.18)
                r.strokeColor = UIColor(red: 1.000, green: 0.180, blue: 0.388, alpha: 0.55)
                r.lineWidth = 1
                r.lineDashPattern = [3, 3]
            } else {
                r.fillColor = bandColors[s.band].withAlphaComponent(0.32)
                r.strokeColor = UIColor.white.withAlphaComponent(0.18)
                r.lineWidth = 0.5
            }
            return r
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation === me else { return nil }
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: "me") ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "me")
        let size: CGFloat = 14
        v.image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            // A white square reticle with a black core: "you", apart from every band colour.
            UIColor.white.setFill()
            ctx.cgContext.fill(CGRect(x: 0, y: 0, width: size, height: size))
            UIColor.black.setFill()
            ctx.cgContext.fill(CGRect(x: 3, y: 3, width: size - 6, height: size - 6))
            UIColor.white.setFill()
            ctx.cgContext.fill(CGRect(x: 5.5, y: 5.5, width: size - 11, height: size - 11))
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
