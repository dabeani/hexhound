// The Map tab's flat map on MapLibre: OpenStreetMap vector tiles in OpenFreeMap's dark or
// light ("liberty") style. (The 3D view is Apple's map with real elevation: AppleMap; the
// two are driven together by LiveMap.) On top, in CoreScope's coverage grid
// (ScreenHexGrid: a hex is ~28 px at every zoom, resolution = zoom):
//   - known coverage from CoreScope (/api/rx-coverage, CoverageLayer), pale, underneath;
//     cells driven without hearing anything ("dead spots") dashed grey
//   - this session's receptions, live and bright, on top
// Both use the same cells, so a live hex sits exactly on the CoreScope hex it adds to.
//
// What is drawn lives here (cells, trail, position); the style only shows it. The style
// loads over the network, so everything is put into it once it has loaded (again after a
// switch between dark and light), and without a network a plain style still shows the hexes.
import HexHoundKit
@preconcurrency import MapLibre
import MetalKit
import SwiftUI
import UIKit

@MainActor
final class OSMMap: NSObject {
    static let pointCap = 5000
    /// OpenStreetMap as vector tiles, OpenFreeMap's styles (no key, no account).
    /// Loads a base map into the view: OpenFreeMap's style by address, the topographic one inline.
    static func load(_ s: MapStyle, into v: MLNMapView) {
        if let u = s.url { v.styleURL = u } else { v.styleJSON = MapStyle.topoStyleJSON }
    }

    let view = MLNMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    private var points: [(lat: Double, lon: Double, snr: Double?)] = []
    private var cells: [String: (ring: [CLLocationCoordinate2D], best: Double?)] = [:]
    private var liveDirty = false
    private var flushQueued = false
    private var replaying = false
    private var trail = TrailPieces()
    /// Hot phone or Low Power Mode (LiveMap): 30 frames a second instead of the screen's rate.
    var cool = false { didSet { applyFrameRate() }}
    /// A finger (or the pointer) is moving the map.
    private var handMoving = false

    /// Following, easing to the next fix and drawing live packets look the same at 30
    /// frames a second as at 60, at half the work; a finger on the map gets the full rate
    /// so dragging feels direct. The Mac viewer always has it (no battery to save there,
    /// and its mouse moves the map in code). Hot phone or Low Power Mode: 30 throughout.
    static func framesPerSecond(handMoving: Bool, cool: Bool, viewer: Bool) -> MLNMapViewPreferredFramesPerSecond {
        if cool { return .lowPower }
        return handMoving || viewer ? .default : .lowPower
    }

    private func applyFrameRate() {
        let f = Self.framesPerSecond(handMoving: handMoving || motion.busy, cool: cool, viewer: Viewer.on)
        if view.preferredFramesPerSecond != f { view.preferredFramesPerSecond = f }
    }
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
    /// Turning the map by hand switches it off and leaves the map where it was turned.
    var headingUp = false {
        didSet {
            guard headingUp != oldValue else { return }
            if keepBearing { keepBearing = false; return }
            if !headingUp { turn(to: 0) } else if let h = heading { turn(to: h) }
        }
    }
    private var keepBearing = false
    /// The user turned the map (two fingers, or the compass back to north) while heading-up.
    var onUserRotate: (() -> Void)?
    private var heading: CLLocationDirection?
    /// The base map (dark, light, topographic); switching reloads the style.
    var mapStyle = MapStyle.dark {
        didSet {
            guard mapStyle != oldValue else { return }
            fallbackStyle = false
            style = nil
            topoRetry.reset()
            Self.load(mapStyle, into: view)
            applyMaxZoom()
        }
    }
    private var topoRetry = TopoRetry()
    /// A topographic picture that could not be fetched: MapLibre leaves it out for good, so
    /// its source is put in anew after a while (what it already has comes from its store).
    private func topoTileFailed(_ sourceID: String) {
        guard mapStyle == .topo, topoRetry.failed(sourceID) else { return }
        topoRetry.task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(MapStyle.topoRetryWait(self?.topoRetry.round ?? 0) * 1e9))
            guard !Task.isCancelled, let self else { return }
            self.renewTopo()
        }
    }

    private func renewTopo() {
        let bases = topoRetry.next()
        guard let style, mapStyle == .topo else { return }
        for b in bases {
            guard let s = MapStyle.topoSources.first(where: { $0.id == b }) else { continue }
            let old = topoRetry.live[b] ?? b, new = b + "~\(topoRetry.round)-\(topoRetry.serial)"
            guard let oldLayer = style.layer(withIdentifier: old), style.source(withIdentifier: new) == nil else { continue }
            let src = MLNRasterTileSource(identifier: new, tileURLTemplates: MapStyle.topoTiles, options: [
                .tileSize: 256, .minimumZoomLevel: s.zooms.lowerBound, .maximumZoomLevel: s.zooms.upperBound,
                .attributionInfos: [MLNAttributionInfo(title: NSAttributedString(string: MapStyle.topoAttribution), url: nil)]])
            style.addSource(src)
            let layer = MLNRasterStyleLayer(identifier: new, source: src)
            layer.minimumZoomLevel = Float(s.layerZooms.lowerBound)
            layer.maximumZoomLevel = Float(s.layerZooms.upperBound)
            style.insertLayer(layer, above: oldLayer)
            topoRetry.live[b] = new
            // the one before stays under it until the new one has its pictures: no flash
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let now = self.style, now === style else { return }
                if let l = now.layer(withIdentifier: old) { now.removeLayer(l) }
                if let o = now.source(withIdentifier: old) { now.removeSource(o) }
            }
        }
    }

    /// The topographic map's pictures end at zoom 17 (MapLibre's numbers): no closer, where
    /// it would only get blurry; the other styles go in as far as MapLibre does.
    static func maxZoom(_ s: MapStyle) -> Double { s == .topo ? 17 : 22 }
    private func applyMaxZoom() { view.maximumZoomLevel = Self.maxZoom(mapStyle) }
    /// Dark map: the overlays draw light on it, dark on the others.
    var dark: Bool { mapStyle == .dark }
    /// Peaks, place names, roads, borders.
    var show = MapShow() { didSet { if show != oldValue { applyShow() } } }
    var onFollowChange: ((Bool) -> Void)?
    /// The visible area changed (pan or zoom settled): CoverageLayer loads that view.
    var onRegionChange: ((CoverageBBox, Int) -> Void)?
    var onCellTap: ((CoverageCell) -> Void)?
    /// The nodes a tap can mean: one, or several lying on each other.
    var onNodeTap: (([MeshNode]) -> Void)?
    /// A tap on neither a node nor a cell.
    var onEmptyTap: (() -> Void)?
    /// A tap on the map that is no node or link: true when it was used (the prediction's
    /// terrain profile), so no cell is selected.
    var onPointTap: ((LatLon) -> Bool)?
    var onLinkTap: ((String, String) -> Void)?
    private var nodes: [MeshNode] = []
    private var nodeByKey: [String: MeshNode] = [:]
    var nodeLabel = NodeLabelMode.name { didSet { if nodeLabel != oldValue { source("hh-nodes")?.shape = nodesShape() } } }
    /// Nodes grouped into numbered circles when zoomed out (below `NodeLayer.clusterZoom`).
    var cluster = true { didSet { if cluster != oldValue { applyCluster() } } }

    private var motion = MouseMotion()

    override init() {
        super.init()
        view.delegate = self
        applyFrameRate()
        Self.load(mapStyle, into: view)
        applyMaxZoom()
        view.showsScale = true
        view.scaleBarPosition = .topLeft
        view.scaleBarMargins = CGPoint(x: 12, y: 62)
        view.compassViewPosition = .topLeft
        view.compassViewMargins = CGPoint(x: 12, y: 92)
        view.logoView.isHidden = true
        view.attributionButtonPosition = .bottomLeft
        view.attributionButtonMargins = CGPoint(x: 8, y: 8)
        view.attributionButton.tintColor = UIColor(white: 1, alpha: 0.5)
        view.isPitchEnabled = false   // fingers do not tilt it (that is the 3D view); the mouse can
        view.setCenter(CLLocationCoordinate2D(latitude: 50.85, longitude: 4.5), zoomLevel: 7, animated: false)
        res = ScreenHexGrid.resForZoom(zoom())
        // Dragging stops following, so the trail can be inspected; the follow button
        // turns it back on (the 📍 control of the web map).
        let pan = UIPanGestureRecognizer(target: self, action: #selector(userPanned(_:)))
        pan.delegate = self
        // Ours only watch: they never hold back the touch from the map and the sheets
        // (a held-back touch whose view left the screen crashed UIKit on iOS 26).
        pan.delaysTouchesEnded = false
        view.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        tap.delaysTouchesEnded = false
        view.addGestureRecognizer(tap)
        view.maximumPitch = MouseRates.maxTilt
        // MapLibre's own (double tap, quick zoom) too: while one of them still
        // waited, iOS 26 held the finished touch back and crashed on it (NodeStackTests).
        for g in view.gestureRecognizers ?? [] { g.delaysTouchesEnded = false }
    }

    @objc private func userPanned(_ g: UIPanGestureRecognizer) {
        if g.state == .began, follow { follow = false; onFollowChange?(false) }
    }

    /// The CoreScope cell under the finger, if any: the grid says which cell it is.
    /// A node under the finger comes first.
    @objc private func tapped(_ g: UITapGestureRecognizer) { tap(at: g.location(in: view)) }

    func tap(at pt: CGPoint) {
        if !nodes.isEmpty {
            let box = CGRect(x: pt.x - 16, y: pt.y - 16, width: 32, height: 32)
            // a group: zoom in on it
            if cluster, let f = view.visibleFeatures(in: box, styleLayerIdentifiers: ["hh-cl"]).first {
                view.setCenter(f.coordinate, zoomLevel: min(Double(NodeLayer.clusterZoom) + 0.5, view.zoomLevel + 2), animated: true)
                return
            }
            let hit = nodes(at: pt)
            if !hit.isEmpty { onNodeTap?(hit); return }
        }
        if !linkList.isEmpty {
            let box = CGRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28)
            for f in view.visibleFeatures(in: box, styleLayerIdentifiers: ["hh-links-line"]) {
                if let a = f.attribute(forKey: "a") as? String, let b = f.attribute(forKey: "b") as? String, !a.isEmpty {
                    onLinkTap?(a, b); return
                }
            }
        }
        let c = view.convert(pt, toCoordinateFrom: view)
        if let h = onPointTap, h(LatLon(lat: c.latitude, lon: c.longitude)) { return }
        if let res = serverRes, let cell = serverCells[ScreenHexGrid.cellAt(lat: c.latitude, lon: c.longitude, res: res)] {
            onCellTap?(cell)
        } else {
            onEmptyTap?()
        }
    }

    /// Not following "you" any more (the other map was moved away by hand); GPS stays on.
    func stopFollowing() { follow = false }
    /// Opened where it was left: not following, and the first fix does not move it.
    func holdView() { follow = false; centered = true }
    /// The base map could not be fetched (the plain page is up).
    private(set) var offline = false { didSet { if offline != oldValue { onOffline?(offline) } } }
    var onOffline: ((Bool) -> Void)?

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
            f.attributes = ["band": band]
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

    // MARK: Heading-up

    private func turn(to h: CLLocationDirection) {
        let cam = view.camera
        cam.heading = h
        view.setCamera(cam, animated: true)
    }

    /// The direction of travel, from AppModel's HeadingTracker (the same one the radar
    /// uses). Applied with the next position while following.
    /// Not following, heading-up turns the map where it is.
    func setHeading(_ h: CLLocationDirection?) {
        heading = h
        if let h, headingUp, !follow { turn(to: h) }
    }

    /// The compass (no capture running): turns the map now when heading-up.
    func compassHeading(_ h: CLLocationDirection) {
        heading = h
        if headingUp { turn(to: h) }
    }

    /// Centres on `c` (and turns with the heading when heading-up), keeping zoom and tilt.
    private func move(to c: CLLocationCoordinate2D) {
        let cam = view.camera
        cam.centerCoordinate = c
        if headingUp, let h = heading { cam.heading = h }
        view.setCamera(cam, withDuration: 0.6, animationTimingFunction: CAMediaTimingFunction(name: .easeOut))
    }

    // MARK: Trail

    /// A kept track point (SessionRecorder thins them to ≥ 15 m apart).
    /// Only the piece still growing is redrawn ("hh-trail-head"); finished pieces are drawn
    /// once, when one is finished ("hh-trail", TrailPieces).
    func addTrail(lat: Double, lon: Double) {
        if trail.add(LatLon(lat: lat, lon: lon)) == .newPiece { source("hh-trail")?.shape = trailShape() }
        source("hh-trail-head")?.shape = trailHeadShape()
    }

    private static func line(_ p: [LatLon]) -> MLNPolylineFeature {
        let c = p.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        return MLNPolylineFeature(coordinates: c, count: UInt(c.count))
    }

    /// The finished pieces.
    private func trailShape() -> MLNShape {
        MLNShapeCollectionFeature(shapes: trail.pieces.dropLast().filter { $0.count >= 2 }.map(Self.line))
    }

    /// The piece still growing.
    private func trailHeadShape() -> MLNShape {
        guard let p = trail.pieces.last, p.count >= 2 else { return MLNShapeCollectionFeature(shapes: []) }
        return Self.line(p)
    }

    /// A new session starts a new trail.
    func clearTrail() {
        trail.clear()
        source("hh-trail")?.shape = trailShape()
        source("hh-trail-head")?.shape = trailHeadShape()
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

    // MARK: CoreScope nodes

    /// The same list again (each time the Map tab opens) changes nothing: ~2,000 features
    /// are not rebuilt. A style reload builds them from `nodes` itself.
    /// How often a node list was applied (tests).
    private(set) var nodeUpdates = 0
    func setNodes(_ n: [MeshNode]) {
        guard n != nodes else { return }
        nodeUpdates += 1
        nodes = n
        nodeByKey = Dictionary(n.map { ($0.pubkey, $0) }, uniquingKeysWith: { a, _ in a })
        let shape = nodesShape()
        source("hh-nodes")?.shape = shape
        source("hh-nodes-cl")?.shape = shape
    }

    var nodeCount: Int { nodes.count }

    /// Clustering on: the plain dots start at the cluster zoom and the groups show below it.
    private func applyCluster() {
        guard let style = view.style else { return }
        let z = Float(NodeLayer.clusterZoom)
        for id in ["hh-nodes-glow", "hh-nodes"] { style.layer(withIdentifier: id)?.minimumZoomLevel = cluster ? z : 0 }
        for id in ["hh-cl", "hh-cl-count", "hh-cl-dots"] { style.layer(withIdentifier: id)?.isVisible = cluster }
    }

    private func nodesShape() -> MLNShape {
        MLNShapeCollectionFeature(shapes: nodes.map { n in
            let p = MLNPointFeature()
            p.coordinate = CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon)
            p.attributes = ["pk": n.pubkey, "label": n.label(nodeLabel), "role": n.role]
            return p
        })
    }

    // MARK: The selected node

    private(set) var selectedNode: MeshNode?
    private var selectedCell: CoverageCell?
    private var selectedLink: (a: MeshNode, b: MeshNode)?

    func setSelectedLink(_ a: MeshNode?, _ b: MeshNode?) {
        if let a, let b { selectedLink = (a, b) } else { selectedLink = nil }
        applySel()
    }

    /// Both points in view above `bottom` points; following stops.
    func fit(_ a: LatLon, _ b: LatLon, bottom: CGFloat) {
        if follow { follow = false; onFollowChange?(false) }
        let sw = CLLocationCoordinate2D(latitude: min(a.lat, b.lat), longitude: min(a.lon, b.lon))
        let ne = CLLocationCoordinate2D(latitude: max(a.lat, b.lat), longitude: max(a.lon, b.lon))
        view.setVisibleCoordinateBounds(MLNCoordinateBounds(sw: sw, ne: ne),
                                        edgePadding: UIEdgeInsets(top: 300, left: 70, bottom: bottom, right: 100), animated: true) {}
    }

    func setSelected(_ n: MeshNode?) {
        selectedNode = n
        applySel()
    }

    func setSelectedCell(_ c: CoverageCell?) {
        selectedCell = c
        applySel()
    }

    /// The selection drawn; a pinned node's own label hides (the pin carries its name).
    private func applySel() {
        source("hh-sel")?.shape = selShape()
        guard let names = view.style?.layer(withIdentifier: "hh-nodes-label") as? MLNSymbolStyleLayer else { return }
        let keys = pinnedKeys
        names.predicate = keys.isEmpty ? nil : NSPredicate(format: "NOT (pk IN %@)", keys)
    }

    private var pinnedKeys: [String] {
        var k: [String] = []
        for n in [selectedNode, selectedLink?.a, selectedLink?.b].compactMap({ $0 }) where !k.contains(n.pubkey) { k.append(n.pubkey) }
        return k
    }

    private func selShape() -> MLNShape {
        var shapes: [MLNShape] = []
        if let c = selectedCell, c.ring.count >= 3 {
            var coords = c.ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            if let f = coords.first { coords.append(f) }
            let p = MLNPolygonFeature(coordinates: coords, count: UInt(coords.count))
            p.attributes = ["k": "cell"]
            shapes.append(p)
        }
        var pinned = Set<String>()
        func pin(_ n: MeshNode) {
            guard pinned.insert(n.pubkey).inserted else { return }
            let p = MLNPointFeature()
            p.coordinate = CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon)
            p.attributes = ["k": "node", "name": n.name.isEmpty ? n.hash : n.name, "pk": n.pubkey]
            shapes.append(p)
        }
        if let l = selectedLink {
            var c = [CLLocationCoordinate2D(latitude: l.a.lat, longitude: l.a.lon), CLLocationCoordinate2D(latitude: l.b.lat, longitude: l.b.lon)]
            let f = MLNPolylineFeature(coordinates: &c, count: 2)
            f.attributes = ["k": "link"]
            shapes.append(f)
        }
        if let n = selectedNode { pin(n) }
        if let l = selectedLink { pin(l.a); pin(l.b) }
        return MLNShapeCollectionFeature(shapes: shapes)
    }

    /// Centres on `p` when it is under the bottom `cover` points (a sheet) or off screen.
    func reveal(_ p: LatLon, cover: CGFloat) {
        let c = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
        let pt = view.convert(c, toPointTo: view)
        let b = view.bounds
        guard pt.y > b.height - cover || pt.y < 60 || pt.x < 0 || pt.x > b.width else { return }
        if follow { follow = false; onFollowChange?(false) }
        view.setCenter(c, animated: true)
    }

    // MARK: Links between nodes

    private var linkList: [MapLink] = []
    private var ringList: [LatLon] = []

    func setLinks(_ l: [MapLink], rings: [LatLon]) {
        linkList = l; ringList = rings
        source("hh-links")?.shape = linksShape()
    }

    var linkCount: Int { linkList.count }

    private func linksShape() -> MLNShape {
        var shapes: [MLNShape] = linkList.map { l in
            var c = [CLLocationCoordinate2D(latitude: l.a.lat, longitude: l.a.lon), CLLocationCoordinate2D(latitude: l.b.lat, longitude: l.b.lon)]
            let f = MLNPolylineFeature(coordinates: &c, count: 2)
            f.attributes = ["k": l.kind.rawValue, "w": l.weight, "a": l.aKey, "b": l.bKey, "c": l.color]
            return f
        }
        shapes += ringList.map { r in
            let p = MLNPointFeature()
            p.coordinate = CLLocationCoordinate2D(latitude: r.lat, longitude: r.lon)
            p.attributes = ["k": "ring"]
            return p
        }
        return MLNShapeCollectionFeature(shapes: shapes)
    }

    // MARK: Live packets

    /// A packet travelling its route, slow enough to follow with the eye: a big glowing head
    /// runs hop by hop, the route it has taken follows as a solid line fading out behind it,
    /// each node it reaches pulses, and a ring marks where it arrives. A whole flight lasts
    /// about 1.6–3.2 s (0.8 s a hop, less on long routes) and fades 0.9 s after arrival, and
    /// only a few fly at once, so the map does not fill with lines.
    private struct LiveAnim { let pts: [CLLocationCoordinate2D]; let color: String; let start: CFTimeInterval; let hop: Double }
    private var anims: [LiveAnim] = []
    private var link: CADisplayLink?
    static let fadeS = 0.9, maxAnims = 12
    /// The line behind the head fades out over this long (a comet tail, not the whole route).
    static let tailS = 1.1
    static let tailPieces = 16
    /// How opaque the line is `age` seconds after the head passed: bright at first, then
    /// falling off fast (squared).
    static func tailOpacity(age: Double) -> Double {
        guard age >= 0, age < tailS else { return 0 }
        let f = 1 - age / tailS
        return 0.9 * f * f
    }
    /// Seconds per hop: 0.8, but never more than 3.2 s for the whole route nor less than 0.35 a hop.
    static func hopSeconds(hops: Int) -> Double { max(0.35, min(0.8, 3.2 / Double(max(1, hops)))) }

    var liveCount: Int { anims.count }

    func addLivePath(_ p: [LatLon], color: String) {
        guard p.count >= 2 else { return }
        anims.append(LiveAnim(pts: p.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }, color: color,
                              start: CACurrentMediaTime(), hop: Self.hopSeconds(hops: p.count - 1)))
        if anims.count > Self.maxAnims { anims.removeFirst(anims.count - Self.maxAnims) }
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            // 30 frames a second is smooth for a dot crossing a hop in 0.35–0.8 s, at half
            // the work of 60 (every frame rebuilds the source and redraws the map).
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    func clearLivePaths() {
        anims = []
        link?.invalidate(); link = nil
        source("hh-pkt")?.shape = MLNShapeCollectionFeature(shapes: [])
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        anims.removeAll { now - $0.start > Double($0.pts.count - 1) * $0.hop + max(Self.fadeS, Self.tailS) }
        var feats: [MLNShape] = []
        func point(_ c: CLLocationCoordinate2D, _ kind: String, _ color: String, o: Double, r: Double = 0) {
            let h = MLNPointFeature()
            h.coordinate = c
            h.attributes = ["k": kind, "c": color, "o": o, "r": r]
            feats.append(h)
        }
        for a in anims {
            let segs = Double(a.pts.count - 1)
            let t = now - a.start
            let s = min(segs, t / a.hop)
            let fade = s >= segs ? max(0, 1 - (t - segs * a.hop) / Self.fadeS) : 1
            func line(_ from: Double, _ to: Double, _ kind: String, _ o: Double) {
                var c = [Self.at(a.pts, from)]
                var i = Int(from.rounded(.down)) + 1
                while Double(i) < to { c.append(a.pts[i]); i += 1 }
                c.append(Self.at(a.pts, to))
                let f = MLNPolylineFeature(coordinates: c, count: UInt(c.count))
                f.attributes = ["k": kind, "c": a.color, "o": o]
                feats.append(f)
            }
            // the route flown: one solid line fading out behind the head, drawn in short
            // pieces end to end (butt caps, so no piece overlaps the next). A fixed number
            // of pieces per tail, however short the hops: the fade looks the same, and a
            // dozen packets stay a few hundred shapes a frame.
            if s > 0 {
                let tail = Self.tailS / a.hop
                let step = max(0.05, tail / Double(Self.tailPieces))
                var x = max(0, s - tail)
                while x < s {
                    let to = min(s, x + step)
                    let o = Self.tailOpacity(age: t - (x + to) / 2 * a.hop)
                    if o > 0.02 { line(x, to, "path", o) }
                    x = to
                }
            }
            // a short pulse on every node the packet has reached
            for i in 0...Int(s.rounded(.down)) {
                let since = (s - Double(i)) * a.hop
                if since < 0.5 { point(a.pts[i], "ring", a.color, o: 1 - since / 0.5, r: 6 + 16 * since / 0.5) }
            }
            if s < segs {
                point(Self.at(a.pts, s), "halo", a.color, o: 0.45)
                point(Self.at(a.pts, s), "head", a.color, o: 1)
            } else {
                point(a.pts[a.pts.count - 1], "ring", a.color, o: fade, r: 8 + 22 * (1 - fade))
                point(a.pts[a.pts.count - 1], "head", a.color, o: fade)
            }
        }
        source("hh-pkt")?.shape = MLNShapeCollectionFeature(shapes: feats)
        if anims.isEmpty { link?.invalidate(); link = nil }
    }

    /// The point `s` segments along a route.
    private static func at(_ p: [CLLocationCoordinate2D], _ s: Double) -> CLLocationCoordinate2D {
        let i = max(0, min(p.count - 2, Int(s.rounded(.down)))), t = max(0, min(1, s - Double(i)))
        return CLLocationCoordinate2D(latitude: p[i].latitude + (p[i + 1].latitude - p[i].latitude) * t,
                                      longitude: p[i].longitude + (p[i + 1].longitude - p[i].longitude) * t)
    }

    // MARK: Style

    private func source(_ id: String) -> MLNShapeSource? { style?.source(withIdentifier: id) as? MLNShapeSource }

    private static func bandColor(alpha: CGFloat) -> NSExpression {
        var m: [NSExpression: NSExpression] = [:]
        for (i, c) in bandColors.enumerated() { m[NSExpression(forConstantValue: i)] = NSExpression(forConstantValue: c.withAlphaComponent(alpha)) }
        return NSExpression(forMLNMatchingKey: NSExpression(forKeyPath: "band"), in: m,
                            default: NSExpression(forConstantValue: bandColors[0].withAlphaComponent(alpha)))
    }

    /// Our sources and layers, put into the style once it has loaded: the coverage under
    /// the labels, trail and position on top.
    private func install(_ style: MLNStyle) {
        self.style = style
        // Coverage goes over every area and line of the base map (buildings and roads come
        // after its first labels), under the place names.
        let base = style.layers
        let lastShape = base.lastIndex { !($0 is MLNSymbolStyleLayer) }
        let anchor = lastShape.flatMap { $0 + 1 < base.count ? base[$0 + 1] : nil }
        func below(_ l: MLNStyleLayer) { if let anchor { style.insertLayer(l, below: anchor) } else { style.addLayer(l) } }

        let (cellsShape, gapsShape) = serverShapes()
        let server = MLNShapeSource(identifier: "hh-server", shape: cellsShape)
        let gaps = MLNShapeSource(identifier: "hh-gaps", shape: gapsShape)
        let live = MLNShapeSource(identifier: "hh-live", shape: liveShape())
        let flashSrc = MLNShapeSource(identifier: "hh-flash", shape: MLNShapeCollectionFeature(shapes: []))
        let trailSrc = MLNShapeSource(identifier: "hh-trail", shape: trailShape())
        let trailHeadSrc = MLNShapeSource(identifier: "hh-trail-head", shape: trailHeadShape())
        let meSrc = MLNShapeSource(identifier: "hh-me", shape: meShape())
        for s in [server, gaps, live, flashSrc, trailSrc, trailHeadSrc, meSrc] { style.addSource(s) }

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

        // white like the "you" mark on the dark map, near-black on the light one
        for (id, src) in [("hh-trail-line", trailSrc), ("hh-trail-head-line", trailHeadSrc)] {
            let trailLine = MLNLineStyleLayer(identifier: id, source: src)
            trailLine.lineColor = NSExpression(forConstantValue: dark ? UIColor(white: 1, alpha: 0.85) : UIColor(white: 0.1, alpha: 0.8))
            trailLine.lineWidth = NSExpression(forConstantValue: 3)
            trailLine.lineCap = NSExpression(forConstantValue: "round")
            trailLine.lineJoin = NSExpression(forConstantValue: "round")
            style.addLayer(trailLine)
        }

        // Links between nodes, under the nodes: lines, then rings round a neighbour view's nodes.
        let linksSrc = MLNShapeSource(identifier: "hh-links", shape: linksShape())
        style.addSource(linksSrc)
        let linkLine = MLNLineStyleLayer(identifier: "hh-links-line", source: linksSrc)
        linkLine.predicate = NSPredicate(format: "k != 'ring'")
        linkLine.lineColor = NSExpression(mglJSONObject: LinkLayer.color)
        linkLine.lineWidth = NSExpression(mglJSONObject: LinkLayer.width)
        linkLine.lineOpacity = NSExpression(mglJSONObject: LinkLayer.opacity)
        linkLine.lineCap = NSExpression(forConstantValue: "round")
        style.addLayer(linkLine)
        let linkRing = MLNCircleStyleLayer(identifier: "hh-links-ring", source: linksSrc)
        linkRing.predicate = NSPredicate(format: "k == 'ring'")
        linkRing.circleColor = NSExpression(forConstantValue: UIColor.clear)
        linkRing.circleRadius = NSExpression(mglJSONObject: ["interpolate", ["linear"], ["zoom"], 6, 6, 11, 10, 16, 14])
        linkRing.circleStrokeColor = NSExpression(forConstantValue: UIColor(red: 0, green: 0.898, blue: 1, alpha: 1))
        linkRing.circleStrokeWidth = NSExpression(forConstantValue: 2)
        linkRing.circlePitchAlignment = NSExpression(forConstantValue: "map")
        style.addLayer(linkRing)

        // CoreScope's nodes over the trail, under "you".
        let nodesSrc = MLNShapeSource(identifier: "hh-nodes", shape: nodesShape())
        style.addSource(nodesSrc)
        // On a soft glow of their colour, lying on the map (as in 3D).
        let glow = MLNCircleStyleLayer(identifier: "hh-nodes-glow", source: nodesSrc)
        glow.circleColor = NSExpression(mglJSONObject: NodeLayer.color)
        glow.circleRadius = NSExpression(mglJSONObject: NodeLayer.radius(scale: 2.8))
        glow.circleOpacity = NSExpression(forConstantValue: 0.4)
        glow.circleBlur = NSExpression(forConstantValue: 0.75)
        glow.circlePitchAlignment = NSExpression(forConstantValue: "map")
        style.addLayer(glow)
        let dots = MLNCircleStyleLayer(identifier: "hh-nodes", source: nodesSrc)
        dots.circleColor = NSExpression(mglJSONObject: NodeLayer.color)
        dots.circleRadius = NSExpression(mglJSONObject: NodeLayer.radius(scale: 1))
        dots.circlePitchAlignment = NSExpression(forConstantValue: "map")
        dots.circleStrokeColor = NSExpression(forConstantValue: dark ? UIColor(white: 0, alpha: 0.85) : UIColor.white)
        dots.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
        style.addLayer(dots)
        // Zoomed out: the nodes grouped into circles with their count (switchable).
        let clSrc = MLNShapeSource(identifier: "hh-nodes-cl", shape: nodesShape(),
                                   options: [.clustered: true, .clusterRadius: NodeLayer.clusterRadius,
                                             .maximumZoomLevelForClustering: NodeLayer.clusterZoom - 1])
        style.addSource(clSrc)
        let isCl = NSPredicate(format: "cluster == YES")
        let clCircle = MLNCircleStyleLayer(identifier: "hh-cl", source: clSrc)
        clCircle.predicate = isCl
        clCircle.maximumZoomLevel = Float(NodeLayer.clusterZoom)
        clCircle.circleColor = NSExpression(mglJSONObject: NodeLayer.clusterFill)
        clCircle.circleRadius = NSExpression(mglJSONObject: NodeLayer.clusterRadiusExpr)
        clCircle.circleStrokeColor = NSExpression(forConstantValue: UIColor(red: 1, green: 0.55, blue: 0.1, alpha: 0.95))
        clCircle.circleStrokeWidth = NSExpression(forConstantValue: 2)
        clCircle.circleOpacity = NSExpression(forConstantValue: 0.85)
        style.addLayer(clCircle)
        let clCount = MLNSymbolStyleLayer(identifier: "hh-cl-count", source: clSrc)
        clCount.predicate = isCl
        clCount.maximumZoomLevel = Float(NodeLayer.clusterZoom)
        clCount.text = NSExpression(mglJSONObject: ["to-string", ["get", "point_count"]])
        clCount.textFontNames = NSExpression(forConstantValue: [NodeLayer.font])
        clCount.textFontSize = NSExpression(forConstantValue: 12)
        clCount.textColor = NSExpression(forConstantValue: UIColor.white)
        clCount.textAllowsOverlap = NSExpression(forConstantValue: true)
        style.addLayer(clCount)
        let clDots = MLNCircleStyleLayer(identifier: "hh-cl-dots", source: clSrc)
        clDots.predicate = NSPredicate(format: "cluster != YES")
        clDots.maximumZoomLevel = Float(NodeLayer.clusterZoom)
        clDots.circleColor = NSExpression(mglJSONObject: NodeLayer.color)
        clDots.circleRadius = NSExpression(mglJSONObject: NodeLayer.radius(scale: 1))
        clDots.circleStrokeColor = NSExpression(forConstantValue: dark ? UIColor(white: 0, alpha: 0.85) : UIColor.white)
        clDots.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
        style.addLayer(clDots)
        applyCluster()
        // the role's symbol in the bubble, once there is room for it
        for r in RoleIcon.roles { style.setImage(RoleIcon.glyph(r), forName: RoleIcon.imageName(r)) }
        let icons = MLNSymbolStyleLayer(identifier: "hh-nodes-icon", source: nodesSrc)
        icons.minimumZoomLevel = Float(NodeLayer.iconZoom - 0.2)
        icons.iconImageName = NSExpression(mglJSONObject: RoleIcon.imageExpression)
        icons.iconScale = NSExpression(mglJSONObject: NodeLayer.iconSize)
        icons.iconAllowsOverlap = NSExpression(forConstantValue: true)
        icons.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        icons.iconOpacity = NSExpression(mglJSONObject: ["interpolate", ["linear"], ["zoom"], NodeLayer.iconZoom - 0.2, 0, NodeLayer.iconZoom, 1])
        style.addLayer(icons)
        let names = MLNSymbolStyleLayer(identifier: "hh-nodes-label", source: nodesSrc)
        names.minimumZoomLevel = Float(NodeLayer.labelMinZoom)
        names.text = NSExpression(mglJSONObject: NodeLayer.label)
        names.textFontNames = NSExpression(forConstantValue: [NodeLayer.font])
        names.textFontSize = NSExpression(mglJSONObject: NodeLayer.textSize)
        names.textOpacity = NSExpression(mglJSONObject: NodeLayer.textOpacity)
        names.maximumTextWidth = NSExpression(forConstantValue: 16)   // ems: a name stays on one line
        names.textAnchor = NSExpression(forConstantValue: "top")
        names.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.0)))
        names.textColor = NSExpression(forConstantValue: dark ? UIColor(white: 0.88, alpha: 1) : UIColor(white: 0.15, alpha: 1))
        names.textHaloColor = NSExpression(forConstantValue: dark ? UIColor(white: 0, alpha: 0.85) : UIColor(white: 1, alpha: 0.95))
        names.textHaloWidth = NSExpression(mglJSONObject: NodeLayer.haloWidth)
        names.symbolSortKey = NSExpression(mglJSONObject: NodeLayer.sortKey)
        let pins = pinnedKeys
        if !pins.isEmpty { names.predicate = NSPredicate(format: "NOT (pk IN %@)", pins) }
        style.addLayer(names)

        // The selected node: a soft white halo, a thick white ring and a cyan ring outside it,
        // over every other node, so it is clear which one the sheet is about.
        let selSrc = MLNShapeSource(identifier: "hh-sel", shape: selShape())
        style.addSource(selSrc)
        func selRadius(_ add: Double) -> NSExpression {
            NSExpression(mglJSONObject: ["interpolate", ["linear"], ["zoom"], 6, 9 + add, 11, 13 + add, 16, 18 + add])
        }
        // A selected cell: a light fill and a white outline on a cyan glow.
        let isCell = NSPredicate(format: "k == 'cell'"), isNode = NSPredicate(format: "k == 'node'")
        let cellFill = MLNFillStyleLayer(identifier: "hh-sel-cell-fill", source: selSrc)
        cellFill.predicate = isCell
        cellFill.fillColor = NSExpression(forConstantValue: UIColor.white)
        cellFill.fillOpacity = NSExpression(forConstantValue: 0.25)
        style.addLayer(cellFill)
        let cellGlow = MLNLineStyleLayer(identifier: "hh-sel-cell-glow", source: selSrc)
        cellGlow.predicate = isCell
        cellGlow.lineColor = NSExpression(forConstantValue: UIColor(red: 0, green: 0.898, blue: 1, alpha: 1))
        cellGlow.lineWidth = NSExpression(forConstantValue: 8)
        cellGlow.lineBlur = NSExpression(forConstantValue: 3)
        cellGlow.lineOpacity = NSExpression(forConstantValue: 0.8)
        cellGlow.lineJoin = NSExpression(forConstantValue: "round")
        style.addLayer(cellGlow)
        let cellLine = MLNLineStyleLayer(identifier: "hh-sel-cell-line", source: selSrc)
        cellLine.predicate = isCell
        cellLine.lineColor = NSExpression(forConstantValue: UIColor.white)
        cellLine.lineWidth = NSExpression(forConstantValue: 3)
        cellLine.lineJoin = NSExpression(forConstantValue: "round")
        style.addLayer(cellLine)
        // A selected link: a magenta line on a glow, over the other links.
        let isLink = NSPredicate(format: "k == 'link'")
        let linkGlow = MLNLineStyleLayer(identifier: "hh-sel-link-glow", source: selSrc)
        linkGlow.predicate = isLink
        linkGlow.lineColor = NSExpression(forConstantValue: Self.selColor)
        linkGlow.lineWidth = NSExpression(forConstantValue: 12)
        linkGlow.lineBlur = NSExpression(forConstantValue: 5)
        linkGlow.lineOpacity = NSExpression(forConstantValue: 0.55)
        linkGlow.lineCap = NSExpression(forConstantValue: "round")
        style.addLayer(linkGlow)
        let selLinkLine = MLNLineStyleLayer(identifier: "hh-sel-link", source: selSrc)
        selLinkLine.predicate = isLink
        selLinkLine.lineColor = NSExpression(forConstantValue: Self.selColor)
        selLinkLine.lineWidth = NSExpression(forConstantValue: 4.5)
        selLinkLine.lineCap = NSExpression(forConstantValue: "round")
        style.addLayer(selLinkLine)
        let selHalo = MLNCircleStyleLayer(identifier: "hh-sel-halo", source: selSrc)
        selHalo.predicate = isNode
        selHalo.circleColor = NSExpression(forConstantValue: UIColor.white)
        selHalo.circleOpacity = NSExpression(forConstantValue: 0.22)
        selHalo.circleBlur = NSExpression(forConstantValue: 0.6)
        selHalo.circleRadius = selRadius(14)
        style.addLayer(selHalo)
        let selRing = MLNCircleStyleLayer(identifier: "hh-sel-ring", source: selSrc)
        selRing.predicate = isNode
        selRing.circleColor = NSExpression(forConstantValue: UIColor.clear)
        selRing.circleRadius = selRadius(0)
        selRing.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
        selRing.circleStrokeWidth = NSExpression(forConstantValue: 3.5)
        style.addLayer(selRing)
        // and a pin over it, like a peak's but magenta (no node, link or line has that colour):
        // an arrow pointing down at the node on a dotted stem, its name on top
        style.setImage(Self.selPinImage(height: Self.selPinH), forName: "hh-sel-pin")
        let selPin = MLNSymbolStyleLayer(identifier: "hh-sel-pin", source: selSrc)
        selPin.predicate = isNode
        selPin.iconImageName = NSExpression(forConstantValue: "hh-sel-pin")
        selPin.iconAnchor = NSExpression(forConstantValue: "bottom")
        selPin.iconAllowsOverlap = NSExpression(forConstantValue: true)
        selPin.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        selPin.text = NSExpression(forKeyPath: "name")
        selPin.textFontNames = NSExpression(forConstantValue: [NodeLayer.font])
        selPin.textFontSize = NSExpression(forConstantValue: 13)
        selPin.textAnchor = NSExpression(forConstantValue: "bottom")
        selPin.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -(Self.selPinH + 3) / 13)))
        selPin.textAllowsOverlap = NSExpression(forConstantValue: true)
        selPin.maximumTextWidth = NSExpression(forConstantValue: 24)
        selPin.textIgnoresPlacement = NSExpression(forConstantValue: true)
        selPin.textColor = NSExpression(forConstantValue: Self.selColor)
        selPin.textHaloColor = NSExpression(forConstantValue: dark ? UIColor(white: 0, alpha: 0.9) : UIColor(white: 1, alpha: 0.95))
        selPin.textHaloWidth = NSExpression(forConstantValue: 2)
        let selOuter = MLNCircleStyleLayer(identifier: "hh-sel-outer", source: selSrc)
        selOuter.predicate = isNode
        selOuter.circleColor = NSExpression(forConstantValue: UIColor.clear)
        selOuter.circleRadius = selRadius(5)
        selOuter.circleStrokeColor = NSExpression(forConstantValue: UIColor(red: 0, green: 0.898, blue: 1, alpha: 1))
        selOuter.circleStrokeWidth = NSExpression(forConstantValue: 2)
        style.addLayer(selOuter)
        style.addLayer(selPin)

        // Live packets over the nodes, under "you".
        let pkt = MLNShapeSource(identifier: "hh-pkt", shape: MLNShapeCollectionFeature(shapes: []))
        style.addSource(pkt)
        // (a colour from a feature's string needs a match with literal colours here)
        var pktMatch: [Any] = ["match", ["get", "c"]]
        for c in Set(LiveFeed.typeColors.values) { pktMatch += [c, c] }
        let pktColor = NSExpression(mglJSONObject: pktMatch + [LiveFeed.otherColor])
        // The route flown: a dark (light) casing under the colour, so it reads on any map.
        let casing = MLNLineStyleLayer(identifier: "hh-pkt-casing", source: pkt)
        casing.predicate = NSPredicate(format: "k == 'path'")
        casing.lineColor = NSExpression(forConstantValue: dark ? UIColor.black : UIColor.white)
        casing.lineOpacity = NSExpression(mglJSONObject: ["*", 0.6, ["get", "o"]])
        casing.lineWidth = NSExpression(forConstantValue: 5.5)
        casing.lineCap = NSExpression(forConstantValue: "butt")
        casing.lineJoin = NSExpression(forConstantValue: "round")
        style.addLayer(casing)
        let path = MLNLineStyleLayer(identifier: "hh-pkt-path", source: pkt)
        path.predicate = NSPredicate(format: "k == 'path'")
        path.lineColor = pktColor
        path.lineOpacity = NSExpression(mglJSONObject: ["get", "o"])
        path.lineWidth = NSExpression(forConstantValue: 3)
        path.lineCap = NSExpression(forConstantValue: "butt")
        path.lineJoin = NSExpression(forConstantValue: "round")
        style.addLayer(path)
        // pulses on the nodes passed, and the ring where it arrives
        let ring = MLNCircleStyleLayer(identifier: "hh-pkt-ring", source: pkt)
        ring.predicate = NSPredicate(format: "k == 'ring'")
        ring.circleColor = NSExpression(forConstantValue: UIColor.clear)
        ring.circleRadius = NSExpression(mglJSONObject: ["get", "r"])
        ring.circleStrokeColor = pktColor
        ring.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
        ring.circleStrokeOpacity = NSExpression(mglJSONObject: ["get", "o"])
        style.addLayer(ring)
        let halo = MLNCircleStyleLayer(identifier: "hh-pkt-halo", source: pkt)
        halo.predicate = NSPredicate(format: "k == 'halo'")
        halo.circleColor = pktColor
        halo.circleRadius = NSExpression(forConstantValue: 16)
        halo.circleBlur = NSExpression(forConstantValue: 1)
        halo.circleOpacity = NSExpression(mglJSONObject: ["get", "o"])
        style.addLayer(halo)
        let head = MLNCircleStyleLayer(identifier: "hh-pkt-head", source: pkt)
        head.predicate = NSPredicate(format: "k == 'head'")
        head.circleColor = pktColor
        head.circleRadius = NSExpression(forConstantValue: 7)
        head.circleOpacity = NSExpression(mglJSONObject: ["get", "o"])
        head.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
        head.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
        head.circleStrokeOpacity = NSExpression(mglJSONObject: ["get", "o"])
        style.addLayer(head)

        style.setImage(Self.meImage(), forName: "hh-me")
        let meLayer = MLNSymbolStyleLayer(identifier: "hh-me", source: meSrc)
        meLayer.iconImageName = NSExpression(forConstantValue: "hh-me")
        meLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
        meLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        meLayer.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        style.addLayer(meLayer)

        // Peaks with their height: a small triangle over "name / 2334 m", highest first.
        if let omt = style.source(withIdentifier: "openmaptiles") {
            style.setImage(Self.peakImage(PeakLayer.color(dark: dark)), forName: "hh-peak")
            let p = MLNSymbolStyleLayer(identifier: "hh-peaks", source: omt)
            p.sourceLayerIdentifier = "mountain_peak"
            p.minimumZoomLevel = 9
            p.predicate = NSPredicate(mglJSONObject: PeakLayer.filter)
            p.iconImageName = NSExpression(forConstantValue: "hh-peak")
            p.iconAnchor = NSExpression(forConstantValue: "bottom")
            p.text = NSExpression(mglJSONObject: PeakLayer.text)
            p.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
            p.textFontSize = NSExpression(forConstantValue: 11)
            p.textAnchor = NSExpression(forConstantValue: "top")
            p.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 0.2)))
            p.symbolSortKey = NSExpression(mglJSONObject: PeakLayer.sortKey)
            p.textColor = NSExpression(forConstantValue: PeakLayer.color(dark: dark))
            p.textHaloColor = NSExpression(forConstantValue: dark ? UIColor(white: 0, alpha: 0.85) : UIColor(white: 1, alpha: 0.95))
            p.textHaloWidth = NSExpression(forConstantValue: 1.2)
            if let me = style.layer(withIdentifier: "hh-trail-line") { style.insertLayer(p, below: me) } else { style.addLayer(p) }
        }
        installPrediction(style)
        applyShow()
    }

    // MARK: Coverage prediction (PredictionOverlay)

    private var prediction: PredictionOverlay?

    func setPrediction(_ p: PredictionOverlay?, imageChanged: Bool) {
        prediction = p
        guard let style else { return }
        if imageChanged { applyPredictionImage(style) }
        source("hh-pred")?.shape = predictionShape()
    }

    private func predictionShape() -> MLNShape {
        let fc: [String: Any] = ["type": "FeatureCollection", "features": prediction?.features ?? []]
        guard let d = try? JSONSerialization.data(withJSONObject: fc),
              let shape = try? MLNShape(data: d, encoding: String.Encoding.utf8.rawValue) else {
            return MLNShapeCollectionFeature(shapes: [])
        }
        return shape
    }

    /// The picture under all measured coverage; a new one replaces the old source.
    private func applyPredictionImage(_ style: MLNStyle) {
        if let l = style.layer(withIdentifier: "hh-pred-img") { style.removeLayer(l) }
        if let s = style.source(withIdentifier: "hh-pred-img") { style.removeSource(s) }
        guard let p = prediction, let img = p.image, p.corners.count == 4 else { return }
        func c(_ x: LatLon) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: x.lat, longitude: x.lon) }
        // MLNCoordinateQuad: top-left, bottom-left, bottom-right, top-right
        let quad = MLNCoordinateQuad(topLeft: c(p.corners[0]), bottomLeft: c(p.corners[3]),
                                     bottomRight: c(p.corners[2]), topRight: c(p.corners[1]))
        let src = MLNImageSource(identifier: "hh-pred-img", coordinateQuad: quad, image: img)
        style.addSource(src)
        let layer = MLNRasterStyleLayer(identifier: "hh-pred-img", source: src)
        layer.rasterFadeDuration = NSExpression(forConstantValue: 0)
        if let under = style.layer(withIdentifier: "hh-gaps-fill") { style.insertLayer(layer, below: under) } else { style.addLayer(layer) }
    }

    private func installPrediction(_ style: MLNStyle) {
        applyPredictionImage(style)
        let src = MLNShapeSource(identifier: "hh-pred", shape: predictionShape())
        style.addSource(src)
        let k = NSExpression(forKeyPath: "k")
        func color(_ c: UIColor, s: UIColor, t: UIColor) -> NSExpression {
            NSExpression(forMLNMatchingKey: k, in: [NSExpression(forConstantValue: "c"): NSExpression(forConstantValue: c),
                                                    NSExpression(forConstantValue: "s"): NSExpression(forConstantValue: s)],
                         default: NSExpression(forConstantValue: t))
        }
        let cyan = UIColor(red: 0, green: 0.898, blue: 1, alpha: 1), amber = UIColor(red: 1, green: 0.702, blue: 0, alpha: 1)
        let lime = UIColor(red: 0.651, green: 1, blue: 0.239, alpha: 1)
        let anchor = style.layer(withIdentifier: "hh-trail-line")
        func add(_ l: MLNStyleLayer) { if let anchor { style.insertLayer(l, below: anchor) } else { style.addLayer(l) } }
        let isPoly = NSPredicate(format: "%K == %@", "$geometryType", "Polygon")
        let isLine = NSPredicate(format: "%K == %@", "$geometryType", "LineString")
        let fill = MLNFillStyleLayer(identifier: "hh-pred-fill", source: src)
        fill.predicate = isPoly
        fill.fillColor = color(cyan, s: amber, t: lime)
        fill.fillOpacity = NSExpression(forMLNMatchingKey: k, in: [NSExpression(forConstantValue: "t"): NSExpression(forConstantValue: 0.10)],
                                        default: NSExpression(forConstantValue: 0.35))
        add(fill)
        let cell = MLNLineStyleLayer(identifier: "hh-pred-cell", source: src)
        cell.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [isPoly, NSPredicate(format: "k != 't'")])
        cell.lineColor = color(cyan, s: amber, t: lime)
        cell.lineWidth = NSExpression(forConstantValue: 1.5)
        add(cell)
        let target = MLNLineStyleLayer(identifier: "hh-pred-target", source: src)
        target.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [isPoly, NSPredicate(format: "k == 't'")])
        target.lineColor = NSExpression(forConstantValue: lime)
        target.lineWidth = NSExpression(forConstantValue: 1.5)
        target.lineDashPattern = NSExpression(forConstantValue: [2, 2])
        add(target)
        let ring = MLNLineStyleLayer(identifier: "hh-pred-ring", source: src)
        ring.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [isLine, NSPredicate(format: "k == 'ring'")])
        ring.lineColor = NSExpression(forConstantValue: lime.withAlphaComponent(0.7))
        ring.lineWidth = NSExpression(forConstantValue: 1.5)
        ring.lineDashPattern = NSExpression(forConstantValue: [4, 3])
        style.addLayer(ring)
        let line = MLNLineStyleLayer(identifier: "hh-pred-line", source: src)
        line.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [isLine, NSPredicate(format: "k == 'line'")])
        line.lineColor = NSExpression(forConstantValue: dark ? UIColor.white : UIColor(white: 0.1, alpha: 1))
        line.lineWidth = NSExpression(forConstantValue: 3)
        line.lineCap = NSExpression(forConstantValue: "round")
        style.addLayer(line)
        let pt = MLNCircleStyleLayer(identifier: "hh-pred-pt", source: src)
        pt.predicate = NSPredicate(format: "%K == %@", "$geometryType", "Point")
        pt.circleColor = NSExpression(forMLNMatchingKey: k, in: [NSExpression(forConstantValue: "site"): NSExpression(forConstantValue: lime)],
                                      default: NSExpression(forConstantValue: UIColor.white))
        pt.circleRadius = NSExpression(forConstantValue: 7)
        pt.circleStrokeColor = NSExpression(forConstantValue: UIColor.black)
        pt.circleStrokeWidth = NSExpression(forConstantValue: 2)
        style.addLayer(pt)
    }

    /// Hides or shows the base map's parts (style layers by their OpenMapTiles layer).
    private func applyShow() {
        guard let style else { return }
        for l in style.layers {
            if l.identifier == "hh-peaks" { l.isVisible = show.peaks; continue }
            guard let v = l as? MLNVectorStyleLayer, !v.identifier.hasPrefix("hh-"),
                  let k = MapShow.group(sourceLayer: v.sourceLayerIdentifier) else { continue }
            v.isVisible = show[keyPath: k]
        }
    }

    static let selColor = UIColor(red: 1, green: 0.24, blue: 0.94, alpha: 1)   // #ff3df0
    static let selPinH: CGFloat = 46

    /// The selected node's pin: a magenta arrow pointing down on a dotted stem, outlined so it
    /// reads on any map; its bottom end sits on the node.
    static func selPinImage(height h: CGFloat) -> UIImage {
        let w: CGFloat = 22
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { ctx in
            let g = ctx.cgContext
            for (color, width) in [(UIColor(white: 0, alpha: 0.8), CGFloat(4)), (selColor, CGFloat(2))] {
                g.setStrokeColor(color.cgColor); g.setLineWidth(width); g.setLineDash(phase: 0, lengths: [3, 3])
                g.move(to: CGPoint(x: w / 2, y: 16)); g.addLine(to: CGPoint(x: w / 2, y: h - 2)); g.strokePath()
            }
            g.setLineDash(phase: 0, lengths: [])
            let arrow = UIBezierPath()
            arrow.move(to: CGPoint(x: 1.5, y: 1.5)); arrow.addLine(to: CGPoint(x: w - 1.5, y: 1.5))
            arrow.addLine(to: CGPoint(x: w / 2, y: 19)); arrow.close()
            arrow.lineWidth = 2.5
            UIColor.white.setStroke(); arrow.stroke()
            selColor.setFill(); arrow.fill()
        }
    }

    /// A small peak triangle.
    static func peakImage(_ color: UIColor) -> UIImage {
        let w: CGFloat = 10, h: CGFloat = 8
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { ctx in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: w / 2, y: 0)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.close()
            color.setFill(); p.fill()
        }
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

    /// No network for the base map: a plain page, so the hexes still show.
    static func offlineStyle(dark: Bool) -> String {
        ##"{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":""## + (dark ? "#05080a" : "#eceff1") + ##""}}]}"##
    }
}

extension OSMMap: @preconcurrency MLNMapViewDelegate {
    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        if !fallbackStyle { offline = false }
        install(style)
    }

    /// Not on the main thread. Only errors matter, and only the topographic map's.
    nonisolated func mapView(_ mapView: MLNMapView, tileDidTriggerAction operation: MLNTileOperation, x: Int, y: Int, z: Int,
                             wrap: Int, overscaledZ: Int, sourceID: String) {
        guard operation == .error, sourceID.hasPrefix("otm") else { return }
        Task { @MainActor [weak self] in self?.topoTileFailed(sourceID) }
    }

    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
        guard !fallbackStyle else { return }
        fallbackStyle = true
        mapView.styleJSON = Self.offlineStyle(dark: dark)
        offline = true
        // The real map again after a while: the plain page used to stay until the style was
        // switched by hand. (Failing again comes back here and waits once more.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.fallbackStyle else { return }
            self.fallbackStyle = false
            self.style = nil
            self.topoRetry.reset()
            Self.load(self.mapStyle, into: self.view)
        }
    }

    func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
        if handMoving { handMoving = false; applyFrameRate() }
        regionChanged()
    }

    func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
        let gestures: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut,
                                               .gestureOneFingerZoom, .gestureTilt]
        if !reason.isDisjoint(with: gestures), !handMoving { handMoving = true; applyFrameRate() }
        guard headingUp, reason.contains(.gestureRotate) || reason.contains(.resetNorth) else { return }
        keepBearing = true
        headingUp = false
        onUserRotate?()
    }

    /// Also called by tests (no style, no rendering there).
    func regionChanged() {
        let z = zoom()
        let nr = ScreenHexGrid.resForZoom(z)
        if nr != res { res = nr; rebuild() }
        onRegionChange?(visibleBBox(), z)
    }
}

/// The topographic map's lost pictures: which sources lost some, and the wait before the
/// next try, longer each round until one goes well for a while.
@MainActor
struct TopoRetry {
    var task: Task<Void, Never>?
    private(set) var round = 0
    /// Counts the sources made, so each gets its own name.
    private(set) var serial = 0
    /// The source shown now for each of MapStyle.topoSources (none: the style's own).
    var live: [String: String] = [:]
    private var lost: Set<String> = []
    private var lastRenewed = Date.distantPast

    /// A picture of this source failed. True: start the wait (none runs yet).
    mutating func failed(_ source: String, now: Date = Date()) -> Bool {
        let base = source.split(separator: "~").first.map(String.init) ?? source
        // (a source already replaced still finishing is no news)
        guard base.hasPrefix("otm"), (live[base] ?? base) == source else { return false }
        let first = lost.isEmpty
        lost.insert(base)
        if first, now.timeIntervalSince(lastRenewed) > 120 { round = 0 }
        return first
    }
    /// The wait is over: the sources to renew.
    mutating func next(now: Date = Date()) -> [String] {
        defer { lost = []; round += 1; serial += 1; lastRenewed = now; task = nil }
        return lost.sorted()
    }
    mutating func reset() { task?.cancel(); self = TopoRetry() }
}

/// What the mouse is doing to the flat map.
struct MouseMotion {
    var held = false
    var turning = false
    var last = CGPoint.zero
    /// The place under the pointer: it stays there.
    var grab = CLLocationCoordinate2D()
    var trail: [(p: CGPoint, t: Double)] = []
    var zoomTo: Double?
    var glide: CGPoint?
    var link: CADisplayLink?
    /// The map draws at the full frame rate.
    var busy: Bool { held || link != nil }
    @MainActor mutating func stop() { link?.invalidate(); link = nil; zoomTo = nil; glide = nil }
}

// MARK: Mouse and keys (MouseControls)

extension OSMMap: PointerMap {
    /// The nodes under a point (a finger's or the pointer's), nearest first: several when
    /// they lie so close together that the point does not say which.
    func nodes(at pt: CGPoint) -> [MeshNode] {
        guard !nodes.isEmpty else { return [] }
        let box = CGRect(x: pt.x - 16, y: pt.y - 16, width: 32, height: 32)
        let hits = view.visibleFeatures(in: box, styleLayerIdentifiers: ["hh-nodes", "hh-cl-dots"]).compactMap { f -> (key: String, distance: Double)? in
            guard let pk = f.attribute(forKey: "pk") as? String, let n = nodeByKey[pk] else { return nil }
            let p = view.convert(CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon), toPointTo: view)
            return (pk, Double(hypot(p.x - pt.x, p.y - pt.y)))
        }
        // (the box already holds the reach: a dot's edge counts, its middle may lie outside)
        return NodePick.near(hits, reach: .infinity, margin: 10).compactMap { nodeByKey[$0] }
    }

    /// The centre of the view on screen (the map's own, with any content inset).
    private var centerPoint: CGPoint { view.convert(view.centerCoordinate, toPointTo: view) }

    func pointerZoom(_ levels: Double, at p: CGPoint?, animated: Bool) {
        let z = min(max(view.zoomLevel + levels, view.minimumZoomLevel), view.maximumZoomLevel)
        let s = pow(2, z - view.zoomLevel)
        guard abs(s - 1) > 1e-6 else { return }
        // Following a position, the zoom stays on "you".
        let c = centerPoint, a = follow && me != nil ? c : (p ?? c)
        if !animated {
            let spot = view.convert(a, toCoordinateFrom: view)
            view.setZoomLevel(z, animated: false)
            hold(spot, at: a)
            return
        }
        // Zooming by s around a: the new centre is what is now at a + (centre - a) / s.
        let q = CGPoint(x: a.x + (c.x - a.x) / s, y: a.y + (c.y - a.y) / s)
        view.setCenter(view.convert(q, toCoordinateFrom: view), zoomLevel: z, animated: animated)
    }

    func pointerPan(_ d: CGPoint, animated: Bool) {
        if follow { follow = false; onFollowChange?(false) }
        let c = centerPoint
        view.setCenter(view.convert(CGPoint(x: c.x - d.x, y: c.y - d.y), toCoordinateFrom: view), animated: animated)
    }

    func pointerTurn(degrees: Double, tilt: Double) {
        guard degrees != 0 || tilt != 0 else { return }
        if degrees != 0 { handTurned() }
        let cam = view.camera, far = cam.viewingDistance, z = view.zoomLevel
        cam.heading = (view.direction + degrees + 360).truncatingRemainder(dividingBy: 360)
        cam.pitch = max(0, min(MouseRates.maxTilt, Double(cam.pitch) + tilt))
        cam.viewingDistance = far
        view.setCamera(cam, animated: false)
        if abs(view.zoomLevel - z) > 1e-6 { view.setZoomLevel(z, animated: false) }
    }

    /// North up, and flat again.
    func pointerNorth() {
        handTurned()
        let cam = view.camera, far = cam.viewingDistance
        cam.heading = 0; cam.pitch = 0; cam.viewingDistance = far
        view.setCamera(cam, animated: true)
    }

    /// Turned by hand while heading-up: heading-up goes off and the map stays as turned.
    private func handTurned() {
        guard headingUp else { return }
        keepBearing = true
        headingUp = false
        onUserRotate?()
    }

    var pointerTurned: Bool { abs(view.direction.truncatingRemainder(dividingBy: 360)) > 0.5 || view.camera.pitch > 0.5 }

    func pointerSpot(at p: CGPoint, _ done: @escaping @MainActor ([MeshNode], CLLocationCoordinate2D) -> Void) {
        done(nodes(at: p), view.convert(p, toCoordinateFrom: view))
    }

    func pointerOpen(_ n: MeshNode) { onNodeTap?([n]) }

    // MARK: The mouse (PointerLayer)

    /// Moves the map so that `c` lies under `p`, at any tilt: on the Mercator plane the
    /// centre moves by as much as the place under the pointer.
    private func hold(_ c: CLLocationCoordinate2D, at p: CGPoint) {
        func y(_ lat: Double) -> Double { log(tan(.pi / 4 + max(-85, min(85, lat)) * .pi / 360)) }
        let now = view.convert(p, toCoordinateFrom: view), mid = view.centerCoordinate
        let lat = (2 * atan(exp(y(mid.latitude) + y(c.latitude) - y(now.latitude))) - .pi / 2) * 180 / .pi
        view.setCenter(CLLocationCoordinate2D(latitude: lat, longitude: mid.longitude + c.longitude - now.longitude), animated: false)
    }

    func mouseDown(at p: CGPoint, turn: Bool) {
        motion.stop()
        motion.held = true
        applyFrameRate()
        motion.turning = turn
        motion.last = p
        motion.trail = []
        motion.grab = view.convert(p, toCoordinateFrom: view)
        if !turn, follow { follow = false; onFollowChange?(false) }
    }

    func mouseDragged(to p: CGPoint) {
        if motion.turning {
            pointerTurn(degrees: Double(p.x - motion.last.x) * MouseRates.turn, tilt: Double(motion.last.y - p.y) * MouseRates.tilt)
        } else {
            hold(motion.grab, at: p)
            let t = CACurrentMediaTime()
            motion.trail = motion.trail.filter { t - $0.t < 0.08 } + [(p, t)]
        }
        motion.last = p
    }

    func mouseUp(at p: CGPoint) {
        motion.held = false
        let t = CACurrentMediaTime(), recent = motion.trail.filter { t - $0.t < 0.08 }
        // let go while moving: the map glides on a little, as under a finger
        if !motion.turning, let a = recent.first, let b = recent.last, b.t - a.t > 0.015 {
            let v = CGPoint(x: (b.p.x - a.p.x) / (b.t - a.t), y: (b.p.y - a.p.y) / (b.t - a.t))
            if hypot(v.x, v.y) > 300 { motion.glide = v; startMotion() }
        }
        applyFrameRate()
    }

    func mouseClick(at p: CGPoint) { tap(at: p) }

    func mouseDoubleClick(at p: CGPoint) { zoomSmoothly(1, at: p) }

    func mouseWheel(_ dy: CGFloat, at p: CGPoint) { zoomSmoothly(-Double(dy) * MouseRates.wheel, at: p) }

    /// Zooms towards a goal over a few frames; more wheel moves the goal.
    private func zoomSmoothly(_ levels: Double, at p: CGPoint) {
        motion.glide = nil
        let a = follow && me != nil ? centerPoint : p
        let from = motion.zoomTo ?? view.zoomLevel
        if motion.zoomTo == nil || hypot(a.x - motion.last.x, a.y - motion.last.y) > 2 {
            motion.grab = view.convert(a, toCoordinateFrom: view)
            motion.last = a
        }
        motion.zoomTo = min(max(from + levels, view.minimumZoomLevel), view.maximumZoomLevel)
        startMotion()
    }

    private func startMotion() {
        guard motion.link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(moveOn(_:)))
        l.add(to: .main, forMode: .common)
        motion.link = l
        applyFrameRate()
    }

    @objc private func moveOn(_ l: CADisplayLink) {
        let dt = min(0.05, max(0.004, l.targetTimestamp - l.timestamp))
        if let goal = motion.zoomTo {
            var z = view.zoomLevel + (goal - view.zoomLevel) * (1 - exp(-dt * 16))
            if abs(goal - z) < 0.003 { z = goal; motion.zoomTo = nil }
            view.setZoomLevel(z, animated: false)
            hold(motion.grab, at: motion.last)
        } else if let v = motion.glide {
            let p = CGPoint(x: centerPoint.x - v.x * dt, y: centerPoint.y - v.y * dt)
            view.setCenter(view.convert(p, toCoordinateFrom: view), animated: false)
            let k = exp(-dt * 6)
            motion.glide = hypot(v.x, v.y) * k < 25 ? nil : CGPoint(x: v.x * k, y: v.y * k)
        }
        if motion.zoomTo == nil && motion.glide == nil { motion.stop(); applyFrameRate() }
    }

    /// The compass and the credits button are the map's own.
    func mouseBelongsToMap(at p: CGPoint) -> Bool {
        guard let hit = view.hitTest(p, with: nil) else { return false }
        return hit !== view && !(hit is MTKView)
    }
}

extension OSMMap: UIGestureRecognizerDelegate {
    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
