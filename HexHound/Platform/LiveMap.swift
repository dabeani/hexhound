// The Map tab on MapLibre: OpenStreetMap vector tiles in OpenFreeMap's dark style, and an
// optional 3D view (tilted camera, 3D buildings, relief shading from Mapterhorn elevation,
// this session's hexes as columns by signal). On top, in CoreScope's coverage grid
// (ScreenHexGrid: a hex is ~28 px at every zoom, resolution = zoom):
//   - known coverage from CoreScope (/api/rx-coverage, CoverageLayer), pale, underneath;
//     cells driven without hearing anything ("dead spots") dashed grey
//   - this session's receptions, live and bright, on top
// Both use the same cells, so a live hex sits exactly on the CoreScope hex it adds to.
// Tapping a CoreScope cell shows what was heard there.
//
// What is drawn lives here (cells, trail, position); the style only shows it. The style
// loads over the network, so everything is put into it once it has loaded, and without a
// network a plain black style still shows the hexes.
//
// One LiveMap lives for the whole app run, so the hexes survive switching tabs.
import HexHoundKit
@preconcurrency import MapLibre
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

/// The 3D view and what it shows. Stored by AppModel.
struct Map3D: Equatable {
    var on = false
    var buildings = true
    var relief = true
    var columns = true
}

@MainActor
final class LiveMap: NSObject {
    static let pointCap = 5000
    /// OpenStreetMap as vector tiles, OpenFreeMap's dark style (no key, no account).
    static let styleURL = URL(string: "https://tiles.openfreemap.org/styles/dark")!
    /// Elevation for the relief shading (Terrarium-encoded, 512 px, up to z12).
    static let demTiles = "https://tiles.mapterhorn.com/{z}/{x}/{y}.webp"
    static let pitch3D: CGFloat = 60
    /// Column height per SNR band in metres (no signal, strong, good, weak, faint).
    static let columnM: [Double] = [15, 160, 110, 65, 35]

    let view = MLNMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    private var points: [(lat: Double, lon: Double, snr: Double?)] = []
    private var cells: [String: (ring: [CLLocationCoordinate2D], best: Double?)] = [:]
    private var liveDirty = false
    private var flushQueued = false
    private var replaying = false
    private var trail: [CLLocationCoordinate2D] = []
    private var serverAnswer: CoverageAnswer?
    private var serverCells: [String: CoverageCell] = [:]   // by cell id, for taps
    private var serverRes: Int?
    private var res = 10
    private var centered = false
    private(set) var follow = true
    private var me: CLLocationCoordinate2D?
    private var flashes: [(id: Int, ring: [CLLocationCoordinate2D], color: Int, pulses: Int, frame: Int)] = []
    private var flashSeq = 0
    private var flashTask: Task<Void, Never>?
    private var style: MLNStyle?
    private var fallbackStyle = false
    /// Heading-up: while following, the map turns so the direction of travel points up.
    var headingUp = false { didSet { if !headingUp { turn(to: 0) } else if let h = heading { turn(to: h) } } }
    private var heading: CLLocationDirection?
    private(set) var view3D = Map3D()
    var onFollowChange: ((Bool) -> Void)?
    /// The visible area changed (pan or zoom settled): CoverageLayer loads that view.
    var onRegionChange: ((CoverageBBox, Int) -> Void)?
    var onCellTap: ((CoverageCell) -> Void)?

    override init() {
        super.init()
        view.delegate = self
        view.styleURL = Self.styleURL
        view.showsScale = true
        view.scaleBarPosition = .topLeft
        view.scaleBarMargins = CGPoint(x: 12, y: 62)
        view.compassViewPosition = .topLeft
        view.compassViewMargins = CGPoint(x: 12, y: 92)
        view.logoView.isHidden = true
        view.attributionButtonPosition = .bottomLeft
        view.attributionButtonMargins = CGPoint(x: 8, y: 8)
        view.attributionButton.tintColor = UIColor(white: 1, alpha: 0.5)
        view.isPitchEnabled = false
        view.maximumPitch = 75
        view.setCenter(CLLocationCoordinate2D(latitude: 50.85, longitude: 4.5), zoomLevel: 7, animated: false)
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
        if let me { move(to: me) }
    }

    /// Web-Mercator zoom level on 256 px tiles (Leaflet's getZoom()); MapLibre counts on
    /// 512 px tiles, one lower at the same scale.
    func zoom() -> Int { Int((view.zoomLevel + 1).rounded(.down)) }

    /// The area to load CoreScope cells for. Tilted, the view reaches to the horizon, so it
    /// is held to a few screen widths around the centre (cells far off are specks anyway).
    func visibleBBox() -> CoverageBBox {
        var b = view.visibleCoordinateBounds
        if view.camera.pitch > 1 {
            let c = view.centerCoordinate
            let degPerPt = 360 / (512 * pow(2, view.zoomLevel))
            let halfLon = Double(max(view.bounds.width, 320)) * degPerPt * 1.5
            let halfLat = halfLon * cos(c.latitude * .pi / 180)
            b.sw.latitude = max(b.sw.latitude, c.latitude - halfLat)
            b.ne.latitude = min(b.ne.latitude, c.latitude + halfLat)
            b.sw.longitude = max(b.sw.longitude, c.longitude - halfLon)
            b.ne.longitude = min(b.ne.longitude, c.longitude + halfLon)
        }
        return CoverageBBox(minLat: max(-ScreenHexGrid.maxLat, b.sw.latitude), minLon: max(-180, b.sw.longitude),
                            maxLat: min(ScreenHexGrid.maxLat, b.ne.latitude), maxLon: min(180, b.ne.longitude))
    }

    // MARK: Live layer

    private func upsert(_ lat: Double, _ lon: Double, _ snr: Double?) {
        let id = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: res)
        if var c = cells[id] {
            guard let s = snr, c.best == nil || s > c.best! else { return }
            let before = snrBand(c.best)
            c.best = s
            cells[id] = c
            if snrBand(s) != before { liveDirty = true }
        } else {
            guard let ring = ScreenHexGrid.boundary(id) else { return }
            let coords = ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            cells[id] = (coords, snr)
            liveDirty = true
            if !replaying { flash(coords, color: 1, pulses: 1) }
        }
        scheduleFlush()
    }

    /// Redraws the live hexes once per run-loop turn (a zoom change replays thousands of
    /// points; they cost one redraw, not one each).
    private func scheduleFlush() {
        guard liveDirty, !flushQueued else { return }
        flushQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private func flush() {
        flushQueued = false
        guard liveDirty else { return }
        liveDirty = false
        source("hh-live")?.shape = liveShape()
    }

    private func liveShape() -> MLNShape {
        MLNShapeCollectionFeature(shapes: cells.values.map { c in
            let f = MLNPolygonFeature(coordinates: c.ring, count: UInt(c.ring.count))
            let band = snrBand(c.best)
            f.attributes = ["band": band, "h": Self.columnM[band]]
            return f
        })
    }

    private func rebuild() {
        cells = [:]
        replaying = true
        for p in points { upsert(p.lat, p.lon, p.snr) }
        replaying = false
        liveDirty = true
        flush()
    }

    /// Empties the live layer and the trail (after a demo drive).
    func clearLive() {
        points = []
        rebuild()
        clearTrail()
    }

    /// Live hexes per SNR band (tests, VoiceOver).
    var liveBands: [Int: Int] { cells.values.reduce(into: [:]) { $0[snrBand($1.best), default: 0] += 1 } }

    // MARK: Glow

    /// A first-ever cell (nobody covered it before): three lime pulses over its hex.
    func pulseFresh(lat: Double, lon: Double) {
        let id = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: res)
        guard let ring = ScreenHexGrid.boundary(id) else { return }
        flash(ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }, color: 2, pulses: 3)
    }

    /// A short glow over a hex that just appeared (cyan) or was never covered before (lime,
    /// pulsing): one source for all glows, redrawn 24 times a second while any is on.
    private func flash(_ ring: [CLLocationCoordinate2D], color: Int, pulses: Int) {
        flashSeq += 1
        flashes.append((flashSeq, ring, color, pulses, 0))
        guard flashTask == nil else { return }
        flashTask = Task { @MainActor [weak self] in
            while let self, !self.flashes.isEmpty {
                self.source("hh-flash")?.shape = MLNShapeCollectionFeature(shapes: self.flashes.map { f in
                    let p = MLNPolygonFeature(coordinates: f.ring, count: UInt(f.ring.count))
                    p.attributes = ["c": f.color, "k": Double(f.frame % 24) / 24]
                    return p
                })
                for i in self.flashes.indices { self.flashes[i].frame += 1 }
                self.flashes.removeAll { $0.frame >= 24 * $0.pulses }
                try? await Task.sleep(nanoseconds: 41_666_667)
            }
            self?.source("hh-flash")?.shape = MLNShapeCollectionFeature(shapes: [])
            self?.flashTask = nil
        }
    }

    // MARK: Heading-up and 3D

    private func turn(to h: CLLocationDirection) {
        let cam = view.camera
        cam.heading = h
        view.setCamera(cam, animated: true)
    }

    /// The direction of travel, from AppModel's HeadingTracker (the same one the radar
    /// uses). Applied with the next position while following.
    func setHeading(_ h: CLLocationDirection?) { heading = h }

    /// Centres on `c` (and turns with the heading when heading-up), keeping zoom and tilt.
    private func move(to c: CLLocationCoordinate2D) {
        let cam = view.camera
        cam.centerCoordinate = c
        if headingUp, let h = heading { cam.heading = h }
        view.setCamera(cam, withDuration: 0.6, animationTimingFunction: CAMediaTimingFunction(name: .easeOut))
    }

    /// 3D view on or off, and what it shows.
    func set3D(_ v: Map3D, animated: Bool = true) {
        let tilt = v.on != view3D.on
        view3D = v
        view.isPitchEnabled = v.on
        applyLayers()
        guard tilt else { return }
        applyTilt(animated: animated)
    }

    /// Tilts to the 3D pitch, or back flat, about the centre at the same zoom: the distance
    /// to the centre is kept (MapLibre keeps the altitude otherwise, which zooms out).
    private func applyTilt(animated: Bool) {
        let cam = view.camera
        let distance = cam.viewingDistance
        cam.pitch = view3D.on ? Self.pitch3D : 0
        cam.viewingDistance = distance
        if !view3D.on && !headingUp { cam.heading = 0 }
        if animated {
            view.setCamera(cam, withDuration: 0.8, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
        } else {
            view.camera = cam
        }
    }

    /// Shows the layers that go with the 3D settings.
    private func applyLayers() {
        guard let style else { return }
        func show(_ id: String, _ on: Bool) { style.layer(withIdentifier: id)?.isVisible = on }
        let v = view3D
        show("hh-buildings", v.on && v.buildings)
        show("hh-relief", v.on && v.relief)
        show("hh-live-columns", v.on && v.columns)
        show("hh-live-fill", !(v.on && v.columns))
    }

    // MARK: Trail

    /// A kept track point (SessionRecorder thins them to ≥ 15 m apart).
    func addTrail(lat: Double, lon: Double) {
        trail.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        source("hh-trail")?.shape = trailShape()
    }

    private func trailShape() -> MLNShape? {
        guard trail.count >= 2 else { return MLNShapeCollectionFeature(shapes: []) }
        return MLNPolylineFeature(coordinates: trail, count: UInt(trail.count))
    }

    /// A new session starts a new trail.
    func clearTrail() {
        trail = []
        source("hh-trail")?.shape = trailShape()
    }

    var trailPointCount: Int { trail.count }

    /// Live hexes and CoreScope cells on screen (for VoiceOver).
    var summary: (live: Int, server: Int) { (cells.count, serverCells.count) }

    /// Live GPS: moves the "you are here" mark and keeps it centred while following.
    func setPosition(lat: Double, lon: Double) {
        let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        me = c
        source("hh-me")?.shape = meShape()
        if !centered {
            centered = true
            view.setCenter(c, zoomLevel: 14, animated: false)   // ~1.5 km across a phone
            if view3D.on { applyTilt(animated: false) }          // the jump resets the tilt
        } else if follow {
            move(to: c)
        }
    }

    private func meShape() -> MLNShape {
        guard let me else { return MLNShapeCollectionFeature(shapes: []) }
        let p = MLNPointFeature()
        p.coordinate = me
        return p
    }

    /// A mapped reception: a hex, and the position synced.
    func addPoint(lat: Double, lon: Double, snr: Double?) {
        points.append((lat, lon, snr))
        if points.count > Self.pointCap { points.removeFirst() }
        upsert(lat, lon, snr)
        setPosition(lat: lat, lon: lon)
    }

    // MARK: CoreScope layer

    /// Replaces the known-coverage layer (nil clears it). Drawn below the live hexes.
    func setServerCoverage(_ a: CoverageAnswer?) {
        serverAnswer = a
        serverCells = [:]
        serverRes = nil
        if let a {
            for c in a.cells { serverCells[c.cell] = c }
            serverRes = a.cells.first.flatMap { Int($0.cell.split(separator: ":").first ?? "") }
        }
        let (cellsShape, gapsShape) = serverShapes()
        source("hh-server")?.shape = cellsShape
        source("hh-gaps")?.shape = gapsShape
    }

    /// CoreScope cells per SNR band (tests).
    var serverBands: [Int: Int] {
        (serverAnswer?.cells ?? []).reduce(into: [:]) { $0[snrBand($1.hasSig ? $1.bestSnr : nil), default: 0] += 1 }
    }

    private func serverShapes() -> (MLNShape, MLNShape) {
        func poly(_ ring: [LatLon], band: Int) -> MLNPolygonFeature {
            let coords = ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            let f = MLNPolygonFeature(coordinates: coords, count: UInt(coords.count))
            f.attributes = ["band": band]
            return f
        }
        let a = serverAnswer
        return (MLNShapeCollectionFeature(shapes: (a?.cells ?? []).map { poly($0.ring, band: snrBand($0.hasSig ? $0.bestSnr : nil)) }),
                MLNShapeCollectionFeature(shapes: (a?.gaps ?? []).map { poly($0.ring, band: -1) }))
    }

    // MARK: Style

    private func source(_ id: String) -> MLNShapeSource? { style?.source(withIdentifier: id) as? MLNShapeSource }

    private static func bandColor(alpha: CGFloat) -> NSExpression {
        var m: [NSExpression: NSExpression] = [:]
        for (i, c) in bandColors.enumerated() { m[NSExpression(forConstantValue: i)] = NSExpression(forConstantValue: c.withAlphaComponent(alpha)) }
        return NSExpression(forMLNMatchingKey: NSExpression(forKeyPath: "band"), in: m,
                            default: NSExpression(forConstantValue: bandColors[0].withAlphaComponent(alpha)))
    }

    /// Our sources and layers, put into the style once it has loaded: relief and buildings
    /// with the base map, the coverage under the labels, trail and position on top.
    private func install(_ style: MLNStyle) {
        self.style = style
        // Coverage and 3D buildings go over every area and line of the base map (buildings
        // and roads come after its first labels), under the place names; the relief goes
        // under the buildings' footprints.
        let base = style.layers
        let lastShape = base.lastIndex { !($0 is MLNSymbolStyleLayer) }
        let anchor = lastShape.flatMap { $0 + 1 < base.count ? base[$0 + 1] : nil }
        func below(_ l: MLNStyleLayer) { if let anchor { style.insertLayer(l, below: anchor) } else { style.addLayer(l) } }
        let footprints = style.layer(withIdentifier: "building") ?? base.first { $0 is MLNSymbolStyleLayer }

        if !fallbackStyle {
            let dem = MLNRasterDEMSource(identifier: "hh-dem", tileURLTemplates: [Self.demTiles], options: [
                .tileSize: 512, .maximumZoomLevel: 12,
                .demEncoding: MLNDEMEncoding.terrarium.rawValue,
                .attributionHTMLString: "Elevation: <a href=\"https://mapterhorn.com/attribution\">© Mapterhorn</a>",
            ])
            style.addSource(dem)
            let relief = MLNHillshadeStyleLayer(identifier: "hh-relief", source: dem)
            relief.hillshadeExaggeration = NSExpression(forConstantValue: 0.55)
            // (shadow and highlight take one colour per light direction)
            relief.hillshadeShadowColor = NSExpression(forConstantValue: [UIColor(white: 0, alpha: 0.65)])
            relief.hillshadeHighlightColor = NSExpression(forConstantValue: [UIColor(white: 1, alpha: 0.10)])
            relief.hillshadeAccentColor = NSExpression(forConstantValue: UIColor(red: 0, green: 0.2, blue: 0.25, alpha: 0.3))
            if let footprints { style.insertLayer(relief, below: footprints) } else { below(relief) }
            if let omt = style.source(withIdentifier: "openmaptiles") {
                let b = MLNFillExtrusionStyleLayer(identifier: "hh-buildings", source: omt)
                b.sourceLayerIdentifier = "building"
                b.minimumZoomLevel = 13
                b.fillExtrusionColor = NSExpression(forConstantValue: UIColor(red: 0.09, green: 0.12, blue: 0.14, alpha: 1))
                b.fillExtrusionHeight = NSExpression(forKeyPath: "render_height")
                b.fillExtrusionBase = NSExpression(forKeyPath: "render_min_height")
                b.fillExtrusionOpacity = NSExpression(forConstantValue: 0.9)
                below(b)
            }
        }

        let (cellsShape, gapsShape) = serverShapes()
        let server = MLNShapeSource(identifier: "hh-server", shape: cellsShape)
        let gaps = MLNShapeSource(identifier: "hh-gaps", shape: gapsShape)
        let live = MLNShapeSource(identifier: "hh-live", shape: liveShape())
        let flashSrc = MLNShapeSource(identifier: "hh-flash", shape: MLNShapeCollectionFeature(shapes: []))
        let trailSrc = MLNShapeSource(identifier: "hh-trail", shape: trailShape())
        let meSrc = MLNShapeSource(identifier: "hh-me", shape: meShape())
        for s in [server, gaps, live, flashSrc, trailSrc, meSrc] { style.addSource(s) }

        let gapFill = MLNFillStyleLayer(identifier: "hh-gaps-fill", source: gaps)
        gapFill.fillColor = NSExpression(forConstantValue: UIColor.gray.withAlphaComponent(0.18))
        below(gapFill)
        let gapLine = MLNLineStyleLayer(identifier: "hh-gaps-line", source: gaps)
        gapLine.lineColor = NSExpression(forConstantValue: UIColor(red: 1, green: 0.18, blue: 0.388, alpha: 0.55))
        gapLine.lineWidth = NSExpression(forConstantValue: 1)
        gapLine.lineDashPattern = NSExpression(forConstantValue: [3, 3])
        below(gapLine)
        let serverFill = MLNFillStyleLayer(identifier: "hh-server-fill", source: server)
        serverFill.fillColor = Self.bandColor(alpha: 0.32)
        below(serverFill)
        let serverLine = MLNLineStyleLayer(identifier: "hh-server-line", source: server)
        serverLine.lineColor = NSExpression(forConstantValue: UIColor(white: 1, alpha: 0.18))
        serverLine.lineWidth = NSExpression(forConstantValue: 0.5)
        below(serverLine)
        let liveFill = MLNFillStyleLayer(identifier: "hh-live-fill", source: live)
        liveFill.fillColor = Self.bandColor(alpha: 0.7)
        below(liveFill)
        let liveLine = MLNLineStyleLayer(identifier: "hh-live-line", source: live)
        liveLine.lineColor = NSExpression(forConstantValue: UIColor(white: 0, alpha: 0.55))
        liveLine.lineWidth = NSExpression(forConstantValue: 1)
        below(liveLine)
        // 3D: this session's hexes stand up as columns, taller the better the signal.
        let columns = MLNFillExtrusionStyleLayer(identifier: "hh-live-columns", source: live)
        columns.fillExtrusionColor = Self.bandColor(alpha: 1)
        columns.fillExtrusionHeight = NSExpression(forKeyPath: "h")
        columns.fillExtrusionOpacity = NSExpression(forConstantValue: 0.8)
        style.addLayer(columns)

        let flashFill = MLNFillStyleLayer(identifier: "hh-flash-fill", source: flashSrc)
        let flashColor = NSExpression(forMLNMatchingKey: NSExpression(forKeyPath: "c"),
                                      in: [NSExpression(forConstantValue: 2): NSExpression(forConstantValue: bandColors[2])],
                                      default: NSExpression(forConstantValue: bandColors[1]))
        flashFill.fillColor = flashColor
        flashFill.fillOpacity = NSExpression(format: "0.35 * (1 - k)")
        style.addLayer(flashFill)
        let flashLine = MLNLineStyleLayer(identifier: "hh-flash-line", source: flashSrc)
        flashLine.lineColor = flashColor
        flashLine.lineOpacity = NSExpression(format: "1 - k")
        flashLine.lineWidth = NSExpression(format: "2 + 6 * k")
        style.addLayer(flashLine)

        let trailLine = MLNLineStyleLayer(identifier: "hh-trail-line", source: trailSrc)
        trailLine.lineColor = NSExpression(forConstantValue: UIColor(white: 1, alpha: 0.85))   // white like the "you" mark
        trailLine.lineWidth = NSExpression(forConstantValue: 3)
        trailLine.lineCap = NSExpression(forConstantValue: "round")
        trailLine.lineJoin = NSExpression(forConstantValue: "round")
        style.addLayer(trailLine)

        style.setImage(Self.meImage(), forName: "hh-me")
        let meLayer = MLNSymbolStyleLayer(identifier: "hh-me", source: meSrc)
        meLayer.iconImageName = NSExpression(forConstantValue: "hh-me")
        meLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
        meLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        meLayer.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        style.addLayer(meLayer)

        applyLayers()
    }

    /// A white square reticle with a black core: "you", apart from every band colour.
    private static func meImage() -> UIImage {
        let size: CGFloat = 14
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fill(CGRect(x: 0, y: 0, width: size, height: size))
            UIColor.black.setFill()
            ctx.cgContext.fill(CGRect(x: 3, y: 3, width: size - 6, height: size - 6))
            UIColor.white.setFill()
            ctx.cgContext.fill(CGRect(x: 5.5, y: 5.5, width: size - 11, height: size - 11))
        }
    }

    /// No network for the base map: a black page, so the hexes still show.
    static let offlineStyle = ##"{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#05080a"}}]}"##
}

extension LiveMap: @preconcurrency MLNMapViewDelegate {
    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) { install(style) }

    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
        guard !fallbackStyle else { return }
        fallbackStyle = true
        mapView.styleJSON = Self.offlineStyle
    }

    func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) { regionChanged() }

    /// Also called by tests (no style, no rendering there).
    func regionChanged() {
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
    func makeUIView(context: Context) -> MLNMapView { map.view }
    func updateUIView(_ v: MLNMapView, context: Context) {}
}
