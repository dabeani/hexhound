// The Map tab's 3D view: MapLibre GL JS in a web view (Resources/Map3D/map3d.html, the
// library bundled), as on map.meshcore.io: OpenFreeMap's dark or light OpenStreetMap style,
// Mapterhorn terrain raised 1.5×, hill shading, haze, 3D buildings, this session's hexes as
// columns. The same two coverage layers as the flat map:
//   - known coverage from CoreScope, pale, underneath; dead spots dashed grey
//   - this session's receptions, live and bright, on top
//
// What is drawn lives here; the page only shows it. Each change goes to the page as GeoJSON
// once per run-loop turn, and only while the 3D view is on screen: hidden, the page gets
// nothing and draws nothing, and catches up when it is shown. The page loads the first time
// 3D is opened.
import HexHoundKit
import SwiftUI
import UIKit
import WebKit

@MainActor
final class WebMap: NSObject {
    static let pointCap = 5000
    static let pitch = 60.0

    private(set) lazy var view: WKWebView = makeView()
    private var loaded = false
    private(set) var ready = false
    /// On screen: changes are sent; off screen they wait.
    var active = false { didSet { if active { start(); push() } } }

    /// iOS short of memory: a page not on screen is let go (it held several hundred MB).
    /// It loads again when shown and gets everything again ("ready"), where it was left.
    func memoryWarning() {
        guard loaded, !active else { return }
        let v = view
        if ready {
            // the map frees its tiles, GPU memory and workers; then the blank page (unless
            // it was shown again meanwhile and is loading the map anew)
            v.evaluateJavaScript("hh.release()") { [weak self] _, _ in
                guard let self, !self.loaded else { return }
                v.loadHTMLString("<html></html>", baseURL: nil)
            }
        } else {
            v.stopLoading()
            v.loadHTMLString("<html></html>", baseURL: nil)
        }
        pageGone()
        unloadCount += 1
    }
    /// Times the page was let go (tests).
    private(set) var unloadCount = 0

    /// iOS ended the page's process (most often short of memory, e.g. navigation or the
    /// camera in front during a drive): the 3D map stayed blank until HexHound was restarted.
    func pageProcessEnded() {
        guard loaded else { return }
        pageGone()
    }

    /// The page is gone: no longer ready. Shown, it loads again at once; else when it is
    /// next shown.
    private func pageGone() {
        ready = false
        loaded = false
        if pendingCamera == nil { pendingCamera = (center.latitude, center.longitude, zoomGL, bearing, nil) }
        if active { start() }
    }

    private var points: [(lat: Double, lon: Double, snr: Double?)] = []
    private var cells: [String: (ring: [LatLon], best: Double?)] = [:]
    private var trail = TrailPieces()
    /// Hot phone or Low Power Mode (LiveMap): the page draws less.
    var cool = false { didSet { if cool != oldValue, ready { run("hh.setCool(\(cool))") } } }
    /// Live cells and trail pieces changed since the last push, sent alone (hh.patch) unless
    /// the whole layer goes anyway: one new hex no longer sends every hex.
    private var changedCells: Set<String> = []
    private var changedPieces: Set<Int> = []
    /// What went to the page, as setData or patches (tests).
    private(set) var sent: [String] = []
    private var me: LatLon?
    private var serverAnswer: CoverageAnswer?
    private var serverCells: [String: CoverageCell] = [:]
    private var serverRes: Int?
    private var res = 10
    private var dirty: Set<String> = ["live", "server", "gaps", "trail", "me", "nodes", "links", "sel", "pred", "predImg"]
    private var flushQueued = false
    private var lookJSON = ""
    /// A camera move waiting for the page; a later move keeps what it does not set.
    private var pendingCamera: (lat: Double, lon: Double, zoom: Double?, bearing: Double?, pitch: Double?)?

    /// The camera as the page last reported it (MapLibre zoom: 512 px tiles).
    private(set) var center = CLLocationCoordinate2D(latitude: 50.85, longitude: 4.5)
    private(set) var zoomGL = 6.0
    private(set) var bearing = 0.0
    private(set) var pitch = WebMap.pitch
    /// Where the pointer was last in a drag that turns the map.
    private var turnFrom: CGPoint?
    private var bounds: CoverageBBox?
    private(set) var follow = true
    private var centered = false
    /// Turning the map by hand switches it off and leaves the map where it was turned.
    var headingUp = false {
        didSet {
            guard headingUp != oldValue else { return }
            if keepBearing { keepBearing = false; return }
            if headingUp, let h = heading { camera(bearing: h, animated: true) } else if !headingUp { camera(bearing: 0, animated: true) }
        }
    }
    private var keepBearing = false
    /// The user turned the map by hand while heading-up.
    var onUserRotate: (() -> Void)?
    private var heading: Double?
    var onFollowChange: ((Bool) -> Void)?
    var onRegionChange: ((CoverageBBox, Int) -> Void)?
    var onCellTap: ((CoverageCell) -> Void)?
    var onNodeTap: (([MeshNode]) -> Void)?
    /// A tap on neither a node nor a cell.
    var onEmptyTap: (() -> Void)?
    var onPointTap: ((LatLon) -> Bool)?
    var onLinkTap: ((String, String) -> Void)?
    var onLinkLos: ((String, String, LinkLos) -> Void)?
    private var nodes: [MeshNode] = []
    private var nodeByKey: [String: MeshNode] = [:]
    var nodeLabel = NodeLabelMode.name { didSet { if nodeLabel != oldValue { mark("nodes") } } }

    private func makeView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(WeakHandler(self), name: "hh")
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: cfg)
        v.navigationDelegate = navigation
        v.isOpaque = false
        v.backgroundColor = .black
        v.scrollView.isScrollEnabled = false
        v.scrollView.bounces = false
        v.scrollView.contentInsetAdjustmentBehavior = .never
        #if DEBUG
        if #available(iOS 16.4, *) { v.isInspectable = true }
        #endif
        return v
    }
    private lazy var navigation = PageWatch(self)

    /// Loads the page the first time the 3D view is shown.
    private func start() {
        guard !loaded, let url = Bundle.main.url(forResource: "map3d", withExtension: "html") else { return }
        loaded = true
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    // MARK: Camera

    func zoom() -> Int { Int((zoomGL + 1).rounded(.down)) }

    /// A few view widths around the centre: tilted, the view reaches to the horizon.
    func visibleBBox() -> CoverageBBox {
        let degPerPt = 360 / (512 * pow(2, zoomGL))
        let halfLon = Double(max(view.bounds.width, 320)) * degPerPt * 1.5
        let halfLat = halfLon * cos(center.latitude * .pi / 180)
        var b = CoverageBBox(minLat: center.latitude - halfLat, minLon: center.longitude - halfLon,
                             maxLat: center.latitude + halfLat, maxLon: center.longitude + halfLon)
        if let v = bounds {
            b = CoverageBBox(minLat: max(b.minLat, v.minLat), minLon: max(b.minLon, v.minLon),
                             maxLat: min(b.maxLat, v.maxLat), maxLon: min(b.maxLon, v.maxLon))
        }
        return CoverageBBox(minLat: max(-ScreenHexGrid.maxLat, b.minLat), minLon: max(-180, b.minLon),
                            maxLat: min(ScreenHexGrid.maxLat, b.maxLat), maxLon: min(180, b.maxLon))
    }

    /// Hands the view over from the flat map: same place, zoom and bearing, tilted.
    func jump(to c: CLLocationCoordinate2D, zoomGL z: Double, bearing b: Double) {
        center = c; zoomGL = z; bearing = b
        // Taken over from a flat map that showed a position: keep its zoom. Without one
        // yet, the first fix still closes in.
        if me != nil { centered = true }
        sendCamera(lat: c.latitude, lon: c.longitude, zoom: z, bearing: b, pitch: Self.pitch, ms: 0)
        regionChanged()
    }

    /// Turns the map: around "you" while following, else around the spot on screen.
    private func camera(bearing b: Double, animated: Bool) {
        let c = follow ? me.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } ?? center : center
        sendCamera(lat: c.latitude, lon: c.longitude,
                   zoom: nil, bearing: b, pitch: nil, ms: animated ? 600 : 0)
    }

    private func sendCamera(lat: Double, lon: Double, zoom: Double?, bearing: Double?, pitch: Double?, ms: Int) {
        if ready && active {
            run(Self.cameraJS(lat: lat, lon: lon, zoom: zoom, bearing: bearing, pitch: pitch, ms: ms))
        } else {
            let p = pendingCamera
            pendingCamera = (lat, lon, zoom ?? p?.zoom, bearing ?? p?.bearing, pitch ?? p?.pitch)
        }
    }

    private static func cameraJS(lat: Double, lon: Double, zoom: Double?, bearing: Double?, pitch: Double?, ms: Int) -> String {
        func n(_ v: Double?) -> String { v.map { String($0) } ?? "null" }
        return "hh.camera({lat:\(lat),lon:\(lon),zoom:\(n(zoom)),bearing:\(n(bearing)),pitch:\(n(pitch)),duration:\(ms)})"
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
        if let me { sendCamera(lat: me.lat, lon: me.lon, zoom: nil, bearing: headingUp ? heading : nil, pitch: nil, ms: 600) }
    }

    /// The direction of travel (capture). Following, it turns the map with the next position;
    /// not following, heading-up turns the map where it is.
    func setHeading(_ h: Double?) {
        heading = h
        if let h, headingUp, !follow { camera(bearing: h, animated: true) }
    }

    /// The compass (no capture running): turns the map now when heading-up.
    func compassHeading(_ h: Double) {
        heading = h
        if headingUp { camera(bearing: h, animated: true) }
    }

    // MARK: Data

    private func upsert(_ lat: Double, _ lon: Double, _ snr: Double?) {
        let id = ScreenHexGrid.cellAt(lat: lat, lon: lon, res: res)
        if var c = cells[id] {
            guard let s = snr, c.best == nil || s > c.best! else { return }
            let before = snrBand(c.best)
            c.best = s
            cells[id] = c
            if snrBand(s) != before { changedCells.insert(id); mark("patch") }
        } else {
            guard let ring = ScreenHexGrid.boundary(id) else { return }
            cells[id] = (ring, snr)
            changedCells.insert(id); mark("patch")
        }
    }

    private func rebuild() {
        cells = [:]
        for p in points { upsert(p.lat, p.lon, p.snr) }
        mark("live")
    }

    func addPoint(lat: Double, lon: Double, snr: Double?) {
        points.append((lat, lon, snr))
        if points.count > Self.pointCap { points.removeFirst() }
        upsert(lat, lon, snr)
        setPosition(lat: lat, lon: lon)
    }

    func setPosition(lat: Double, lon: Double) {
        me = LatLon(lat: lat, lon: lon)
        mark("me")
        if !centered {
            // The first fix: close in (~1.5 km across a phone), tilted.
            centered = true
            center = CLLocationCoordinate2D(latitude: lat, longitude: lon); zoomGL = 14
            sendCamera(lat: lat, lon: lon, zoom: 14, bearing: headingUp ? heading : nil, pitch: Self.pitch, ms: 0)
        } else if follow { sendCamera(lat: lat, lon: lon, zoom: nil, bearing: headingUp ? heading : nil, pitch: nil, ms: 600) }
    }

    func addTrail(lat: Double, lon: Double) {
        if trail.add(LatLon(lat: lat, lon: lon)) == .newPiece, trail.pieces.count >= 2 { changedPieces.insert(trail.pieces.count - 2) }
        changedPieces.insert(trail.pieces.count - 1)
        mark("patch")
    }

    func clearTrail() { trail.clear(); mark("trail") }

    func clearLive() { points = []; rebuild(); clearTrail() }

    func setServerCoverage(_ a: CoverageAnswer?) {
        serverAnswer = a
        serverCells = [:]
        serverRes = nil
        if let a {
            for c in a.cells { serverCells[c.cell] = c }
            serverRes = a.cells.first.flatMap { Int($0.cell.split(separator: ":").first ?? "") }
        }
        mark("server"); mark("gaps")
    }

    /// Dark, light or topographic (a new style on the page), 3D buildings, hex columns.
    func setLook(style: MapStyle, buildings: Bool, columns: Bool) {
        let dark = style == .dark
        lookJSON = "hh.setLook({dark:\(dark),topo:\(style == .topo),buildings:\(buildings),columns:\(columns)})"
        if ready { run(lookJSON) }
        view.backgroundColor = dark ? .black : UIColor(white: 0.93, alpha: 1)
    }

    private var showJSON = ""

    /// Peaks, place names, roads, borders on the page.
    func setShow(_ s: MapShow) {
        showJSON = "hh.setShow(\(s.json))"
        if ready { run(showJSON) }
    }

    /// CoreScope's nodes (empty: none).
    /// Nodes grouped when zoomed out.
    var cluster = true { didSet { if cluster != oldValue, ready { run("hh.setCluster(\(cluster))") } } }

    /// The same list again changes nothing: the page is not sent ~2,000 nodes to re-cluster.
    /// A reloaded page gets them anyway ("ready").
    /// How often a node list was applied (tests).
    private(set) var nodeUpdates = 0
    func setNodes(_ n: [MeshNode]) {
        guard n != nodes else { return }
        nodeUpdates += 1
        nodes = n
        nodeByKey = Dictionary(n.map { ($0.pubkey, $0) }, uniquingKeysWith: { a, _ in a })
        mark("nodes")
    }

    private var linkList: [MapLink] = []
    private var ringList: [LatLon] = []

    private(set) var selectedNode: MeshNode?
    /// The tapped node, marked on the page.
    func setSelected(_ n: MeshNode?) { selectedNode = n; mark("sel") }
    private var selectedCell: CoverageCell?
    private var selectedLink: (a: MeshNode, b: MeshNode)?

    func setSelectedLink(_ a: MeshNode?, _ b: MeshNode?) {
        if let a, let b { selectedLink = (a, b) } else { selectedLink = nil }
        mark("sel")
        if ready { runSelectLink() }
    }

    private func runSelectLink() {
        run(selectedLink.map { "hh.selectLink('\($0.a.pubkey)','\($0.b.pubkey)',\($0.a.lon),\($0.a.lat),\($0.b.lon),\($0.b.lat))" }
            ?? "hh.selectLink(null,null)")
    }

    /// Both points in view above `bottom` points; following stops.
    func fit(_ a: LatLon, _ b: LatLon, bottom: CGFloat) {
        guard ready, active else { return }
        if follow { follow = false; onFollowChange?(false) }
        run("hh.fit(\(min(a.lon, b.lon)),\(min(a.lat, b.lat)),\(max(a.lon, b.lon)),\(max(a.lat, b.lat)),\(Double(bottom)))")
    }

    /// Centres on `p` when it is under the bottom `cover` points (a sheet) or off screen.
    func reveal(_ p: LatLon, cover: CGFloat) {
        guard ready, active else { return }
        view.evaluateJavaScript("hh.reveal(\(p.lon),\(p.lat),\(Double(cover)))") { [weak self] r, _ in
            MainActor.assumeIsolated {
                guard let self, (r as? Bool) == true, self.follow else { return }
                self.follow = false; self.onFollowChange?(false)
            }
        }
    }
    func setSelectedCell(_ c: CoverageCell?) { selectedCell = c; mark("sel") }

    /// Lines between nodes and rings round a neighbour view's nodes.
    func setLinks(_ l: [MapLink], rings: [LatLon]) {
        linkList = l; ringList = rings
        mark("links")
    }

    /// A live packet's route, animated on the page (nothing is kept: it is gone when done).
    func addLivePath(_ pts: [LatLon], color: String) {
        guard ready, active, pts.count >= 2 else { return }
        let coords = pts.map { String(format: "[%.6f,%.6f]", $0.lon, $0.lat) }.joined(separator: ",")
        run("hh.live([\(coords)],'\(color)')")
    }

    func clearLivePaths() { if ready { run("hh.liveClear()") } }

    /// The coverage prediction (PredictionOverlay); the picture goes again only when it changed.
    private var prediction: PredictionOverlay?
    func setPrediction(_ p: PredictionOverlay?, imageChanged: Bool) {
        prediction = p
        mark("pred")
        if imageChanged { mark("predImg") }
    }

    var trailPointCount: Int { trail.count }
    var summary: (live: Int, server: Int) { (cells.count, serverCells.count) }
    var liveBands: [Int: Int] { cells.values.reduce(into: [:]) { $0[snrBand($1.best), default: 0] += 1 } }

    // MARK: GeoJSON to the page

    private func mark(_ name: String) {
        dirty.insert(name)
        guard !flushQueued else { return }
        flushQueued = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.push() } }
    }

    /// Sends what changed, if the page is ready and on screen.
    private func push() {
        flushQueued = false
        guard ready, active else { return }
        if let c = pendingCamera {
            pendingCamera = nil
            run(Self.cameraJS(lat: c.lat, lon: c.lon, zoom: c.zoom, bearing: c.bearing, pitch: c.pitch, ms: 0))
        }
        let patch = dirty.remove("patch") != nil
        if dirty.remove("predImg") != nil {
            if let p = prediction?.pageImage, let d = try? JSONSerialization.data(withJSONObject: ["url": p.url, "coords": p.coords]) {
                send("hh.setPredImage(\(String(decoding: d, as: UTF8.self)))", "predImg")
            } else {
                send("hh.setPredImage(null)", "predImg")
            }
        }
        for name in dirty.sorted() { send("hh.setData('\(name)',\(geoJSON(name)))", name) }
        if patch {
            if !dirty.contains("live"), !changedCells.isEmpty { send("hh.patch('live',\(json(changedCells.compactMap(cellFeature))))", "patch live") }
            if !dirty.contains("trail"), !changedPieces.isEmpty {
                send("hh.patch('trail',\(json(changedPieces.sorted().compactMap(pieceFeature))))", "patch trail")
            }
        }
        changedCells = []; changedPieces = []
        dirty = []
    }

    private func send(_ js: String, _ what: String) {
        run(js)
        sent.append(what)
        if sent.count > 50 { sent.removeFirst(sent.count - 50) }
    }

    /// A live hex, keyed by its cell (the page replaces it by that id).
    private func cellFeature(_ id: String) -> [String: Any]? {
        guard let c = cells[id] else { return nil }
        var r = c.ring.map { [$0.lon, $0.lat] }
        if let f = r.first, f != r.last { r.append(f) }
        return ["type": "Feature", "id": cellNumber(id), "properties": ["band": snrBand(c.best)], "geometry": ["type": "Polygon", "coordinates": [r]]]
    }

    /// A number per cell for the page (MapLibre keeps only number ids in its tiles).
    private var cellNumbers: [String: Int] = [:]
    private func cellNumber(_ id: String) -> Int {
        if let n = cellNumbers[id] { return n }
        let n = cellNumbers.count
        cellNumbers[id] = n
        return n
    }

    /// A trail piece, keyed by its number.
    private func pieceFeature(_ i: Int) -> [String: Any]? {
        guard trail.pieces.indices.contains(i), trail.pieces[i].count >= 2 else { return nil }
        return ["type": "Feature", "id": i, "properties": [:] as [String: Any],
                "geometry": ["type": "LineString", "coordinates": trail.pieces[i].map { [$0.lon, $0.lat] }]]
    }

    private func json(_ features: [[String: Any]]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: features) else { return "[]" }
        return String(decoding: d, as: UTF8.self)
    }

    /// One layer's data as GeoJSON (rings closed, [lon, lat]).
    func geoJSON(_ name: String) -> String {
        func ring(_ r: [LatLon]) -> [[Double]] {
            var c = r.map { [$0.lon, $0.lat] }
            if let f = c.first, f != c.last { c.append(f) }
            return c
        }
        func poly(_ r: [LatLon], band: Int) -> [String: Any] {
            ["type": "Feature", "properties": ["band": band], "geometry": ["type": "Polygon", "coordinates": [ring(r)]]]
        }
        var features: [[String: Any]] = []
        switch name {
        case "live": features = cells.keys.compactMap(cellFeature)
        case "server": features = (serverAnswer?.cells ?? []).map { poly($0.ring, band: snrBand($0.hasSig ? $0.bestSnr : nil)) }
        case "gaps": features = (serverAnswer?.gaps ?? []).map { poly($0.ring, band: -1) }
        case "trail": features = trail.pieces.indices.compactMap(pieceFeature)
        case "pred": features = prediction?.features ?? []
        case "me":
            if let me { features = [["type": "Feature", "properties": [:] as [String: Any], "geometry": ["type": "Point", "coordinates": [me.lon, me.lat]]]] }
        case "nodes":
            features = nodes.map { n in
                ["type": "Feature", "properties": ["pk": n.pubkey, "label": n.label(nodeLabel), "role": n.role],
                 "geometry": ["type": "Point", "coordinates": [n.lon, n.lat]]]
            }
        case "sel":
            if let c = selectedCell, c.ring.count >= 3 {
                features.append(["type": "Feature", "properties": ["k": "cell"], "geometry": ["type": "Polygon", "coordinates": [ring(c.ring)]]])
            }
            if let l = selectedLink {
                features.append(["type": "Feature", "properties": ["k": "link"],
                                 "geometry": ["type": "LineString", "coordinates": [[l.a.lon, l.a.lat], [l.b.lon, l.b.lat]]]])
            }
            var pinned = Set<String>()
            for n in [selectedNode, selectedLink?.a, selectedLink?.b].compactMap({ $0 }) where pinned.insert(n.pubkey).inserted {
                features.append(["type": "Feature", "properties": ["k": "node", "name": n.name.isEmpty ? n.hash : n.name, "pk": n.pubkey],
                                 "geometry": ["type": "Point", "coordinates": [n.lon, n.lat]]])
            }
        case "links":
            features = linkList.map { l in
                ["type": "Feature", "properties": ["k": l.kind.rawValue, "w": l.weight, "a": l.aKey, "b": l.bKey, "c": l.color] as [String: Any],
                 "geometry": ["type": "LineString", "coordinates": [[l.a.lon, l.a.lat], [l.b.lon, l.b.lat]]]]
            } + ringList.map { r in
                ["type": "Feature", "properties": ["k": "ring"], "geometry": ["type": "Point", "coordinates": [r.lon, r.lat]]]
            }
        default: break
        }
        let obj: [String: Any] = ["type": "FeatureCollection", "features": features]
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return "{\"type\":\"FeatureCollection\",\"features\":[]}" }
        return String(decoding: d, as: UTF8.self)
    }

    private func run(_ js: String) { view.evaluateJavaScript(js, completionHandler: nil) }

    // MARK: From the page

    func received(_ body: Any) {
        guard let m = body as? [String: Any], let t = m["t"] as? String else { return }
        switch t {
        case "ready":
            ready = true
            #if DEBUG
            if UserDefaults.standard.string(forKey: "topoTiles") != nil { run("hh.topoTiles(['\(MapStyle.topoTiles[0])'])") }
            #endif
            if !lookJSON.isEmpty { run(lookJSON) }
            if !showJSON.isEmpty { run(showJSON) }
            dirty = ["live", "server", "gaps", "trail", "me", "nodes", "links", "sel", "pred", "predImg"]
            push()
            if selectedLink != nil { runSelectLink() }
            if let d = try? JSONSerialization.data(withJSONObject: RoleIcon.pageIcons()) {
                run("hh.setRoleIcons(\(String(decoding: d, as: UTF8.self)))")
            }
            run("hh.setCluster(\(cluster))")
            run("hh.mouseRates(\(MouseRates.wheel))")
            if cool { run("hh.setCool(true)") }
        case "region":
            func d(_ k: String) -> Double? { (m[k] as? NSNumber)?.doubleValue }
            if let lat = d("lat"), let lon = d("lon") { center = CLLocationCoordinate2D(latitude: lat, longitude: lon) }
            if let z = d("zoom") { zoomGL = z }
            if let b = d("bearing") { bearing = b }
            if let p = d("pitch") { pitch = p }
            if let s = d("south"), let w = d("west"), let n = d("north"), let e = d("east") {
                bounds = CoverageBBox(minLat: s, minLon: w, maxLat: n, maxLon: e)
            }
            regionChanged()
        case "link":
            if let a = m["a"] as? String, let b = m["b"] as? String { onLinkTap?(a, b) }
        case "los":
            if let a = m["a"] as? String, let b = m["b"] as? String {
                func d(_ k: String) -> Double? { (m[k] as? NSNumber)?.doubleValue }
                let los = m["pending"] as? Bool == true ? LinkLos.pending
                    : LinkLos(pending: false, clearanceM: Int(d("clearance") ?? 0), atKm: d("atKm") ?? 0, blockedShare: d("blocked") ?? 0)
                onLinkLos?(a, b, los)
            }
        case "rotate":
            if headingUp { keepBearing = true; headingUp = false; onUserRotate?() }
        case "drag":
            if follow { follow = false; onFollowChange?(false) }
        case "offline":
            offline = (m["on"] as? Bool) ?? false
        case "log":
            NSLog("HexHound 3D page: %@", (m["m"] as? String) ?? "")
        case "node":
            let hit = (m["pks"] as? [String] ?? []).compactMap { nodeByKey[$0] }
            if !hit.isEmpty { onNodeTap?(hit) }
        case "tap":
            guard let lat = (m["lat"] as? NSNumber)?.doubleValue, let lon = (m["lon"] as? NSNumber)?.doubleValue else { return }
            if let h = onPointTap, h(LatLon(lat: lat, lon: lon)) { return }
            if let res = serverRes, let cell = serverCells[ScreenHexGrid.cellAt(lat: lat, lon: lon, res: res)] { onCellTap?(cell) }
            else { onEmptyTap?() }
        default: break
        }
    }

    func regionChanged() {
        let z = zoom()
        let nr = ScreenHexGrid.resForZoom(z)
        if nr != res { res = nr; rebuild() }
        onRegionChange?(visibleBBox(), z)
    }
}

// MARK: Mouse and keys (MouseControls)

extension WebMap: PointerMap {
    func pointerZoom(_ levels: Double, at p: CGPoint?, animated: Bool) {
        guard ready, active else { return }
        // Following a position, the zoom stays on "you".
        let a = follow && me != nil ? nil : p
        run("hh.zoomBy(\(levels),\(a.map { "\(Double($0.x))" } ?? "null"),\(a.map { "\(Double($0.y))" } ?? "null"),\(animated ? 300 : 0))")
    }

    func pointerPan(_ d: CGPoint, animated: Bool) {
        guard ready, active else { return }
        if follow { follow = false; onFollowChange?(false) }
        run("hh.panBy(\(Double(d.x)),\(Double(d.y)),\(animated ? 400 : 0))")
    }

    func pointerTurn(degrees: Double, tilt: Double) {
        guard ready, active, degrees != 0 || tilt != 0 else { return }
        if degrees != 0 { handTurned() }
        run("hh.turnBy(\(degrees),\(tilt))")
    }

    func pointerNorth() {
        guard ready, active else { return }
        handTurned()
        run("hh.north()")
    }

    private func handTurned() {
        guard headingUp else { return }
        keepBearing = true
        headingUp = false
        onUserRotate?()
    }

    var pointerTurned: Bool { abs(bearing.truncatingRemainder(dividingBy: 360)) > 0.5 }

    func pointerSpot(at p: CGPoint, _ done: @escaping @MainActor ([MeshNode], CLLocationCoordinate2D) -> Void) {
        guard ready, active else { return }
        view.evaluateJavaScript("hh.spot(\(Double(p.x)),\(Double(p.y)))") { [weak self] r, _ in
            MainActor.assumeIsolated {
                guard let self, let m = r as? [String: Any],
                      let lat = (m["lat"] as? NSNumber)?.doubleValue, let lon = (m["lon"] as? NSNumber)?.doubleValue else { return }
                done((m["pks"] as? [String] ?? []).compactMap { self.nodeByKey[$0] }, CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
        }
    }

    func pointerOpen(_ n: MeshNode) { onNodeTap?([n]) }

    // MARK: The mouse (PointerLayer): the page's MapLibre gets clean mouse events and does
    // what it does in a browser (drag with a glide, right drag, wheel, double click).
    private func mouse(_ what: String, _ p: CGPoint, _ extra: String = "0") {
        guard ready, active else { return }
        run("hh.mouse('\(what)',\(Double(p.x)),\(Double(p.y)),\(extra))")
    }
    func mouseDown(at p: CGPoint, turn: Bool) {
        turnFrom = turn ? p : nil
        if !turn { mouse("down", p) }
    }
    func mouseDragged(to p: CGPoint) {
        guard let a = turnFrom else { mouse("move", p); return }
        turnFrom = p
        pointerTurn(degrees: Double(p.x - a.x) * MouseRates.turn, tilt: Double(a.y - p.y) * MouseRates.tilt)
    }
    func mouseUp(at p: CGPoint) {
        if turnFrom == nil { mouse("up", p) }
        turnFrom = nil
    }
    func mouseClick(at p: CGPoint) { mouse("click", p) }
    func mouseDoubleClick(at p: CGPoint) { mouse("dblclick", p) }
    func mouseWheel(_ dy: CGFloat, at p: CGPoint) {
        if follow, me != nil { pointerZoom(-Double(dy) * MouseRates.wheel, at: nil, animated: false) } else { mouse("wheel", p, "\(Double(dy))") }
    }
    func mouseBelongsToMap(at p: CGPoint) -> Bool { false }   // the page finds its own buttons
}

/// The page's messages, without the web view keeping the map alive.
/// Tells the map when iOS ended its page's process.
private final class PageWatch: NSObject, WKNavigationDelegate {
    weak var map: WebMap?
    init(_ map: WebMap) { self.map = map }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MainActor.assumeIsolated { map?.pageProcessEnded() }
    }
}

private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var map: WebMap?
    init(_ map: WebMap) { self.map = map }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { map?.received(body) }
    }
}
