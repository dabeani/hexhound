// The Apple TV's map: a UIKit MKMapView, fed by TVMapModel.
//
// Why not SwiftUI's Map: with coverage on, it held up to 2,500 MapPolygons plus pins and
// lines as SwiftUI content, and re-ran all of it for every live packet and every fade step
// (four times a second). That was slow on the Apple TV and pushed its memory past 700 MB.
// Here every layer is one overlay with one renderer that draws only the tiles in view:
//   - CoverageOverlay: the coverage cells and dead spots,
//   - SegmentsOverlay: the important links and the open node's lines,
//   - LiveOverlay: the live packets; its renderer redraws by itself while routes fade.
// Pins are annotation views with images drawn once and cached.
//
// The remote: swipe moves the map, a click opens the node under the crosshair (or zooms
// in when there is none), Play/Pause zooms out, Menu goes back to the sidebar. The arrow
// clicks move the focus as everywhere else.
import HexHoundKit
import MapKit
import SwiftUI
import UIKit

struct TVMapKitView: UIViewRepresentable {
    @ObservedObject var model: TVMapModel
    /// The map got or lost the focus (the crosshair and hint show while it has it).
    var onFocus: (Bool) -> Void
    /// Menu on the map: close the card, or go back to the sidebar.
    var onMenu: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> TVMKMapView {
        let m = TVMKMapView()
        m.delegate = context.coordinator
        // all moving is ours (TVMKMapView's gestures), so it is the same on every remote
        m.isScrollEnabled = false
        m.isZoomEnabled = false
        let cfg = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        cfg.pointOfInterestFilter = .excludingAll
        m.preferredConfiguration = cfg
        m.backgroundColor = .black
        context.coordinator.attach(m)
        return m
    }

    func updateUIView(_ m: TVMKMapView, context: Context) {
        let c = context.coordinator
        m.onFocus = onFocus
        m.onMenu = onMenu
        c.sync()
    }

    static func dismantleUIView(_ m: TVMKMapView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        let model: TVMapModel
        private weak var map: TVMKMapView?
        private var cameraId = -1
        private var coverageVersion = -1
        private var coverage: CoverageOverlay?
        private var segmentsKey = ""
        private var segments: SegmentsOverlay?
        private let live = LiveOverlay()
        private weak var liveRenderer: LiveRenderer?
        private var nodePins: [String: NodeAnnotation] = [:]
        private var groupPins: [String: GroupAnnotation] = [:]
        private var dark: Bool?
        private var settle: Task<Void, Never>?
        /// Still to be brought under the crosshair once the map rests (and again when the
        /// map changes width as the sidebar slides away).
        private var anchor: CLLocationCoordinate2D?

        init(model: TVMapModel) { self.model = model }

        func attach(_ m: TVMKMapView) {
            map = m
            m.addOverlay(live, level: .aboveLabels)
            m.onSelect = { [weak self] in self?.select() }
            m.onZoomOut = { [weak self] in self?.model.zoom(2) }
            m.onPan = { [weak self] ended in self?.panned(ended: ended) }
            m.onResize = { [weak self] in self?.placeAnchor(animated: false) }
            model.onLive = { [weak self] in self?.liveChanged() }
            sync()
        }

        func detach() {
            settle?.cancel()
            model.onLive = nil
        }

        /// Brings the map in line with the model; each layer only when it changed.
        func sync() {
            guard let m = map else { return }
            if dark != model.dark {
                dark = model.dark
                m.overrideUserInterfaceStyle = model.dark ? .dark : .light
                coverageVersion = -1; segmentsKey = ""   // colours follow the look
            }
            if let r = model.cameraRequest, r.id != cameraId {
                cameraId = r.id
                anchor = r.anchor
                m.setRegion(r.region, animated: r.animated)
            }
            syncCoverage(m)
            syncSegments(m)
            syncPins(m)
        }

        // MARK: Coverage

        private func syncCoverage(_ m: MKMapView) {
            guard model.coverageVersion != coverageVersion else { return }
            coverageVersion = model.coverageVersion
            if let o = coverage { m.removeOverlay(o); coverage = nil }
            guard !model.cells.isEmpty || !model.gaps.isEmpty else { return }
            var polys: [MapPoly] = []
            polys.reserveCapacity(model.cells.count + model.gaps.count)
            for g in model.gaps {
                polys.append(MapPoly(g.ring, fill: UIColor.gray.withAlphaComponent(0.18).cgColor,
                                     stroke: UIColor(red: 1, green: 0.18, blue: 0.39, alpha: 0.55).cgColor, width: 2, dashed: true))
            }
            for c in model.cells {
                let col = snrColor(c.hasSig ? c.bestSnr : nil)
                polys.append(MapPoly(c.ring, fill: col.withAlphaComponent(0.33).cgColor, stroke: col.withAlphaComponent(0.7).cgColor,
                                     width: 1, dashed: false))
            }
            let o = CoverageOverlay(polys)
            coverage = o
            m.insertOverlay(o, below: live)
        }

        // MARK: Links and the open node's lines

        private func syncSegments(_ m: MKMapView) {
            let lines = model.lines
            let links = model.importantLinks
            let key = links.map(\.key).joined(separator: ",") + "#" + lines.map { $0.id + "\($0.width)" }.joined(separator: ",")
                + (model.dark ? "d" : "l")
            guard key != segmentsKey else { return }
            segmentsKey = key
            if let o = segments { m.removeOverlay(o); segments = nil }
            guard !lines.isEmpty || !links.isEmpty else { return }
            let traits = m.traitCollection
            var segs: [MapSegment] = []
            for l in links {
                let blue = UIColor(red: 0.29, green: 0.62, blue: 1, alpha: 0.25 + 0.55 * l.weight).cgColor
                segs.append(MapSegment(a: MKMapPoint(CLLocationCoordinate2D(latitude: l.a.lat, longitude: l.a.lon)),
                                       b: MKMapPoint(CLLocationCoordinate2D(latitude: l.b.lat, longitude: l.b.lon)),
                                       color: blue, width: 1.5 * (1 + 6 * l.weight)))
            }
            for l in lines {
                segs.append(MapSegment(a: MKMapPoint(l.a), b: MKMapPoint(l.b),
                                       color: UIColor(l.color).resolvedColor(with: traits).cgColor, width: l.width))
            }
            let o = SegmentsOverlay(segs)
            segments = o
            if let c = coverage { m.insertOverlay(o, above: c) } else { m.insertOverlay(o, below: live) }
        }

        // MARK: Live packets

        private func liveChanged() {
            liveRenderer?.set(model.livePaths.map { p in
                LiveRenderer.Path(points: p.points.map(MKMapPoint.init), color: UIColor(Color(hex: p.hex)).cgColor, at: p.at)
            })
        }

        // MARK: Pins

        private func syncPins(_ m: MKMapView) {
            let want = model.pins
            labelled = placeLabels(want, in: m)
            let wantKeys = Set(want.map(\.pubkey))
            let gone = nodePins.filter { !wantKeys.contains($0.key) }
            if !gone.isEmpty {
                m.removeAnnotations(Array(gone.values))
                for k in gone.keys { nodePins[k] = nil }
            }
            var add: [NodeAnnotation] = []
            for n in want {
                let look = pinLook(n)
                if let a = nodePins[n.pubkey] {
                    if a.look != look {
                        a.look = look
                        (m.view(for: a) as? NodePinView)?.show(a)
                    }
                } else {
                    let a = NodeAnnotation(n, look: look)
                    nodePins[n.pubkey] = a
                    add.append(a)
                }
            }
            if !add.isEmpty { m.addAnnotations(add) }

            let groups = model.groups
            let gk = Set(groups.map { "\($0.id)#\($0.count)" })
            let ggone = groupPins.filter { !gk.contains($0.key) }
            if !ggone.isEmpty {
                m.removeAnnotations(Array(ggone.values))
                for k in ggone.keys { groupPins[k] = nil }
            }
            var gadd: [GroupAnnotation] = []
            for g in groups where groupPins["\(g.id)#\(g.count)"] == nil {
                let a = GroupAnnotation(coordinate: g.coordinate, count: g.count)
                groupPins["\(g.id)#\(g.count)"] = a
                gadd.append(a)
            }
            if !gadd.isEmpty { m.addAnnotations(gadd) }
        }

        /// The pins whose name fits: the open node, the one under the crosshair, favourites,
        /// then repeaters when zoomed in, each only where it does not cover a name already
        /// placed (a city's repeaters would otherwise be one unreadable block of text).
        private var labelled = Set<String>()

        private func placeLabels(_ pins: [MeshNode], in m: MKMapView) -> Set<String> {
            let near = model.region.map { $0.span.longitudeDelta < 0.25 } ?? false
            func rank(_ n: MeshNode) -> Int? {
                if n.pubkey == model.selected?.pubkey { return 0 }
                if n.pubkey == model.hover?.pubkey { return 1 }
                if model.isFavorite(n) { return 2 }
                if near && n.role == "repeater" { return 3 }
                return nil
            }
            let bounds = m.bounds.insetBy(dx: -100, dy: -100)
            let candidates = pins.compactMap { n -> (MeshNode, Int, CGPoint)? in
                guard let r = rank(n) else { return nil }
                let p = m.convert(CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon), toPointTo: m)
                return bounds.contains(p) ? (n, r, p) : nil
            }.sorted { $0.1 < $1.1 }
            var taken: [CGRect] = []
            var out = Set<String>()
            for (n, r, p) in candidates {
                let w = CGFloat(n.label(model.nodeLabel).count) * 11 + 12
                let box = CGRect(x: p.x - w / 2, y: p.y + 10, width: w, height: 28).insetBy(dx: -4, dy: -2)
                if r > 1, taken.contains(where: { $0.intersects(box) }) { continue }
                taken.append(box)
                out.insert(n.pubkey)
            }
            return out
        }

        private func pinLook(_ n: MeshNode) -> PinLook {
            let sel = n.pubkey == model.selected?.pubkey
            let fav = model.isFavorite(n)
            let label = labelled.contains(n.pubkey) ? n.label(model.nodeLabel) : nil
            return PinLook(role: n.role, selected: sel, favorite: fav, hover: n.pubkey == model.hover?.pubkey, label: label)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let a = annotation as? NodeAnnotation {
                let v = (mapView.dequeueReusableAnnotationView(withIdentifier: NodePinView.id) as? NodePinView)
                    ?? NodePinView(annotation: a, reuseIdentifier: NodePinView.id)
                v.annotation = a
                v.show(a)
                return v
            }
            if let g = annotation as? GroupAnnotation {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: "group")
                    ?? MKAnnotationView(annotation: g, reuseIdentifier: "group")
                v.annotation = g
                v.image = PinImages.group(g.count)
                v.displayPriority = .required
                v.collisionMode = .none
                v.zPriority = .min
                return v
            }
            return nil
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let o = overlay as? CoverageOverlay { return CoverageRenderer(overlay: o) }
            if let o = overlay as? SegmentsOverlay { return SegmentsRenderer(overlay: o) }
            if let o = overlay as? LiveOverlay {
                let r = LiveRenderer(overlay: o)
                liveRenderer = r
                liveChanged()
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            guard let m = map, !m.panning else { return }
            if placeAnchor(animated: true) { return }   // one more move, then it settles
            settled()
        }

        // MARK: Moving with the remote

        /// Moves the map so the anchor sits under the crosshair; false when it already does.
        @discardableResult
        private func placeAnchor(animated: Bool) -> Bool {
            guard let m = map, let a = anchor, m.bounds.width > 0 else { return false }
            let p = m.convert(a, toPointTo: m)
            let c = crosshair(in: m)
            let dx = p.x - c.x, dy = p.y - c.y
            guard abs(dx) > 3 || abs(dy) > 3 else { anchor = nil; return false }
            let to = m.convert(CGPoint(x: m.bounds.midX + dx, y: m.bounds.midY + dy), toCoordinateFrom: m)
            guard CLLocationCoordinate2DIsValid(to) else { anchor = nil; return false }
            m.setCenter(to, animated: animated)
            return true
        }

        private func panned(ended: Bool) {
            anchor = nil
            updateHover()
            settle?.cancel()
            if ended { settled(); return }
            // while swiping, the pins and coverage follow a moment after the map rests
            settle = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled else { return }
                self.settled()
            }
        }

        private func settled() {
            guard let m = map else { return }
            model.cameraChanged(m.region)
            updateHover()
        }

        /// The crosshair: the middle of the map's free part (left of an open card).
        func crosshair(in m: MKMapView) -> CGPoint {
            let w = m.bounds.width
            let x = model.selected != nil ? w * TVMapModel.openMiddle : w / 2
            return CGPoint(x: x, y: m.bounds.height / 2)
        }

        private func updateHover() {
            guard let m = map else { return }
            let c = crosshair(in: m)
            var near: [(key: String, distance: Double)] = []
            for n in model.pins {
                let p = m.convert(CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon), toPointTo: m)
                let d = hypot(p.x - c.x, p.y - c.y)
                if d < TVMapModel.hoverRadius { near.append((n.pubkey, Double(d))) }
            }
            let focused = (m as? TVMKMapView)?.hasFocus == true
            // (a pin is about 40 points wide: closer than half of that, they cover each other)
            let all = focused ? NodePick.near(near, reach: TVMapModel.hoverRadius, margin: 20).compactMap { k in model.pins.first { $0.pubkey == k } } : []
            if all != model.hoverAll { model.hoverAll = all }
            if all.first?.pubkey != model.hover?.pubkey { model.hover = all.first }
        }

        private func select() {
            model.clickMap()
        }

        func focusChanged() { updateHover() }
    }
}

// MARK: The map view

/// An MKMapView that takes the focus and answers the remote itself.
final class TVMKMapView: MKMapView {
    var onFocus: ((Bool) -> Void)?
    var onMenu: (() -> Void)?
    var onSelect: (() -> Void)?
    var onZoomOut: (() -> Void)?
    /// A swipe moved the map (true when it ended).
    var onPan: ((Bool) -> Void)?
    /// The map changed width (the sidebar came or went).
    var onResize: (() -> Void)?
    private var lastWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != lastWidth {
            lastWidth = bounds.width
            onResize?()
        }
    }
    private(set) var panning = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
        for (press, sel) in [(UIPress.PressType.select, #selector(selectPressed)),
                             (.playPause, #selector(playPressed)),
                             (.menu, #selector(menuPressed))] {
            let t = UITapGestureRecognizer(target: self, action: sel)
            t.allowedPressTypes = [NSNumber(value: press.rawValue)]
            t.allowedTouchTypes = []
            addGestureRecognizer(t)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var canBecomeFocused: Bool { true }

    /// Until when the focus may leave the map: right after an arrow click or Menu. A swipe
    /// moves the map and must not also carry the focus away to the sidebar.
    private var leaveUntil = Date.distantPast

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { [.upArrow, .downArrow, .leftArrow, .rightArrow].contains($0.type) }) {
            leaveUntil = Date().addingTimeInterval(0.6)
        }
        super.pressesBegan(presses, with: event)
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if mine(context.previouslyFocusedView), !mine(context.nextFocusedView) {
            return panning ? false : Date() < leaveUntil
        }
        return super.shouldUpdateFocus(in: context)
    }

    /// The map has the focus: itself or (on tvOS MapKit hands it on) one of its own views.
    private(set) var hasFocus = false

    private func mine(_ v: UIView?) -> Bool { v.map { $0 === self || $0.isDescendant(of: self) } ?? false }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let now = mine(context.nextFocusedView)
        guard now != hasFocus else { return }
        hasFocus = now
        onFocus?(now)
        (delegate as? TVMapKitView.Coordinator)?.focusChanged()
    }

    @objc private func swiped(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            panning = true
            let t = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            move(by: CGPoint(x: -t.x * Self.swipeGain, y: -t.y * Self.swipeGain), animated: false)
            onPan?(false)
        case .ended:
            panning = false
            // a little glide in the swipe's direction
            let v = g.velocity(in: self)
            move(by: CGPoint(x: -v.x * 0.12 * Self.swipeGain, y: -v.y * 0.12 * Self.swipeGain), animated: true)
            onPan?(true)
        default:
            panning = false
            onPan?(true)
        }
    }

    /// The remote's touch surface is small; a swipe across it moves about a screen width.
    static let swipeGain: CGFloat = 1.2

    private func move(by d: CGPoint, animated: Bool) {
        let c = CGPoint(x: bounds.midX + d.x, y: bounds.midY + d.y)
        var to = convert(c, toCoordinateFrom: self)
        to.latitude = max(-85, min(85, to.latitude))
        guard CLLocationCoordinate2DIsValid(to) else { return }
        setCenter(to, animated: animated)
    }

    @objc private func selectPressed() { onSelect?() }
    @objc private func playPressed() { onZoomOut?() }
    @objc private func menuPressed() {
        leaveUntil = Date().addingTimeInterval(0.6)
        onMenu?()
    }
}

// MARK: Overlays (drawn on MapKit's own threads: immutable data only)

/// One coverage cell or dead spot, in map points.
struct MapPoly: @unchecked Sendable {
    let points: [MKMapPoint]
    let rect: MKMapRect
    let fill: CGColor
    let stroke: CGColor
    let width: CGFloat
    let dashed: Bool

    init(_ ring: [LatLon], fill: CGColor, stroke: CGColor, width: CGFloat, dashed: Bool) {
        let pts = ring.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
        points = pts
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let minX = xs.min() ?? 0, minY = ys.min() ?? 0
        rect = MKMapRect(x: minX, y: minY, width: (xs.max() ?? 0) - minX, height: (ys.max() ?? 0) - minY)
        self.fill = fill; self.stroke = stroke; self.width = width; self.dashed = dashed
    }
}

struct MapSegment: @unchecked Sendable {
    let a: MKMapPoint, b: MKMapPoint
    let color: CGColor
    let width: CGFloat
}

final class CoverageOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let polys: [MapPoly]
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D { MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate }

    init(_ polys: [MapPoly]) {
        self.polys = polys
        boundingMapRect = polys.reduce(MKMapRect.null) { $0.union($1.rect) }
    }
}

final class CoverageRenderer: MKOverlayRenderer, @unchecked Sendable {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard let o = overlay as? CoverageOverlay else { return }
        let pad = 4 / zoomScale
        let area = mapRect.insetBy(dx: -pad, dy: -pad)
        ctx.setLineJoin(.round)
        for p in o.polys where p.rect.intersects(area) {
            let path = CGMutablePath()
            for (i, mp) in p.points.enumerated() {
                let q = point(for: mp)
                if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
            }
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(p.fill)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(p.stroke)
            ctx.setLineWidth(p.width / zoomScale)
            if p.dashed { ctx.setLineDash(phase: 0, lengths: [6 / zoomScale, 6 / zoomScale]) } else { ctx.setLineDash(phase: 0, lengths: []) }
            ctx.strokePath()
        }
    }
}

final class SegmentsOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let segments: [MapSegment]
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D { MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate }

    init(_ s: [MapSegment]) {
        segments = s
        boundingMapRect = s.reduce(MKMapRect.null) { r, x in
            r.union(MKMapRect(x: min(x.a.x, x.b.x), y: min(x.a.y, x.b.y), width: abs(x.a.x - x.b.x) + 1, height: abs(x.a.y - x.b.y) + 1))
        }
    }
}

final class SegmentsRenderer: MKOverlayRenderer, @unchecked Sendable {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard let o = overlay as? SegmentsOverlay else { return }
        ctx.setLineCap(.round)
        let area = mapRect.insetBy(dx: -20 / zoomScale, dy: -20 / zoomScale)
        for s in o.segments {
            let r = MKMapRect(x: min(s.a.x, s.b.x), y: min(s.a.y, s.b.y), width: abs(s.a.x - s.b.x) + 1, height: abs(s.a.y - s.b.y) + 1)
            guard r.intersects(area) else { continue }
            ctx.move(to: point(for: s.a))
            ctx.addLine(to: point(for: s.b))
            ctx.setStrokeColor(s.color)
            ctx.setLineWidth(s.width / zoomScale)
            ctx.strokePath()
        }
    }
}

/// The whole world: live routes can be anywhere.
final class LiveOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let boundingMapRect = MKMapRect.world
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: 0, longitude: 0) }
}

final class LiveRenderer: MKOverlayRenderer, @unchecked Sendable {
    struct Path: @unchecked Sendable {
        let points: [MKMapPoint]
        let color: CGColor
        let at: Date
        let rect: MKMapRect
        init(points: [MKMapPoint], color: CGColor, at: Date) {
            self.points = points; self.color = color; self.at = at
            let xs = points.map(\.x), ys = points.map(\.y)
            rect = MKMapRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0) + 1,
                             height: (ys.max() ?? 0) - (ys.min() ?? 0) + 1)
        }
    }

    private let lock = NSLock()
    private var paths: [Path] = []
    private var drawnArea = MKMapRect.null

    /// New routes (or fewer after a fade): redraws only where routes are or were.
    func set(_ p: [Path]) {
        lock.lock()
        let old = drawnArea
        paths = p
        drawnArea = p.reduce(MKMapRect.null) { $0.union($1.rect) }
        let dirty = old.union(drawnArea)
        lock.unlock()
        guard !dirty.isNull else { return }
        setNeedsDisplay(dirty.insetBy(dx: -dirty.width * 0.05 - 2000, dy: -dirty.height * 0.05 - 2000))
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        lock.lock()
        let list = paths
        lock.unlock()
        let now = Date()
        let area = mapRect.insetBy(dx: -12 / zoomScale, dy: -12 / zoomScale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for p in list where p.rect.intersects(area) {
            let o = TVMapModel.liveOpacity(age: now.timeIntervalSince(p.at))
            guard o > 0.01, let first = p.points.first else { continue }
            let path = CGMutablePath()
            path.move(to: point(for: first))
            for mp in p.points.dropFirst() { path.addLine(to: point(for: mp)) }
            ctx.addPath(path)
            ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.6 * o).cgColor)
            ctx.setLineWidth(9 / zoomScale)
            ctx.strokePath()
            ctx.addPath(path)
            ctx.setStrokeColor(p.color.copy(alpha: o) ?? p.color)
            ctx.setLineWidth(5 / zoomScale)
            ctx.strokePath()
        }
    }
}

// MARK: Pins

struct PinLook: Equatable {
    let role: String
    let selected: Bool
    let favorite: Bool
    let hover: Bool
    let label: String?
}

final class NodeAnnotation: NSObject, MKAnnotation {
    let node: MeshNode
    var look: PinLook
    let coordinate: CLLocationCoordinate2D
    init(_ n: MeshNode, look: PinLook) {
        node = n
        self.look = look
        coordinate = CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon)
    }
}

final class GroupAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let count: Int
    init(coordinate: CLLocationCoordinate2D, count: Int) { self.coordinate = coordinate; self.count = count }
}

final class NodePinView: MKAnnotationView {
    static let id = "node"
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .required
        collisionMode = .none
        clipsToBounds = false
        label.font = .systemFont(ofSize: 20, weight: .semibold)
        label.textColor = .white
        label.numberOfLines = 2
        label.textAlignment = .center
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowRadius = 3
        label.layer.shadowOpacity = 1
        label.layer.shadowOffset = .zero
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ a: NodeAnnotation) {
        let l = a.look
        image = PinImages.node(l)
        zPriority = l.selected ? .max : l.hover ? MKAnnotationViewZPriority(rawValue: 900) : l.role == "repeater" ? .defaultUnselected : .min
        if let t = l.label {
            label.isHidden = false
            label.text = t
            label.textColor = l.hover ? UIColor(red: 0.65, green: 1, blue: 0.24, alpha: 1) : .white
            let s = label.sizeThatFits(CGSize(width: 320, height: 60))
            label.frame = CGRect(x: bounds.midX - s.width / 2, y: bounds.maxY + 2, width: s.width, height: s.height)
        } else {
            label.isHidden = true
        }
    }
}

/// Pin images, drawn once per look.
@MainActor
enum PinImages {
    private static var cache: [String: UIImage] = [:]

    static func node(_ l: PinLook) -> UIImage {
        let key = "\(l.role)|\(l.selected)|\(l.favorite)|\(l.hover)"
        if let i = cache[key] { return i }
        // the same size for every role, the role's symbol inside (RoleIcon)
        let dot: CGFloat = l.selected ? 30 : 22
        let side: CGFloat = 52
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { ctx in
            let c = ctx.cgContext
            let mid = side / 2
            let fill = Theme.roleUIColor(l.role)
            if l.selected || l.hover {
                let ring = l.selected ? UIColor(red: 0, green: 0.9, blue: 1, alpha: 1) : UIColor(red: 0.65, green: 1, blue: 0.24, alpha: 1)
                c.setShadow(offset: .zero, blur: 10, color: ring.cgColor)
                c.setStrokeColor(ring.cgColor)
                c.setLineWidth(4)
                c.strokeEllipse(in: CGRect(x: mid - 21, y: mid - 21, width: 42, height: 42))
                c.setShadow(offset: .zero, blur: 0, color: nil)
            }
            c.setShadow(offset: .zero, blur: 6, color: fill.withAlphaComponent(0.8).cgColor)
            c.setFillColor(fill.cgColor)
            c.fillEllipse(in: CGRect(x: mid - dot / 2, y: mid - dot / 2, width: dot, height: dot))
            c.setShadow(offset: .zero, blur: 0, color: nil)
            c.setStrokeColor(UIColor.black.withAlphaComponent(0.6).cgColor)
            c.setLineWidth(2)
            c.strokeEllipse(in: CGRect(x: mid - dot / 2, y: mid - dot / 2, width: dot, height: dot))
            let g = dot * 0.6
            RoleIcon.draw(l.role, in: CGRect(x: mid - g / 2, y: mid - g / 2, width: g, height: g))
            if l.favorite {
                let star = UIImage(systemName: "star.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))?
                    .withTintColor(.systemYellow, renderingMode: .alwaysOriginal)
                star?.draw(at: CGPoint(x: mid + 7, y: mid - 22))
            }
        }
        cache[key] = img
        return img
    }

    static func group(_ count: Int) -> UIImage {
        let key = "g\(count)"
        if let i = cache[key] { return i }
        let d: CGFloat = 2 * 1.5 * (count >= 200 ? 25.0 : count >= 50 ? 20 : count >= 10 ? 16 : 13)
        let hex = count >= 200 ? 0xF04A00 : count >= 50 ? 0xDD5A06 : count >= 10 ? 0xC2560A : 0x9A4A0C
        let fill = UIColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 0.85)
        let side = d + 16
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { ctx in
            let c = ctx.cgContext
            let r = CGRect(x: 8, y: 8, width: d, height: d)
            c.setShadow(offset: .zero, blur: 8, color: fill.cgColor)
            c.setFillColor(fill.cgColor)
            c.fillEllipse(in: r)
            c.setShadow(offset: .zero, blur: 0, color: nil)
            c.setStrokeColor(UIColor(red: 1, green: 0.55, blue: 0.1, alpha: 0.95).cgColor)
            c.setLineWidth(2)
            c.strokeEllipse(in: r)
            let s = NSAttributedString(string: "\(count)", attributes: [.font: UIFont.systemFont(ofSize: 18, weight: .bold), .foregroundColor: UIColor.white])
            let z = s.size()
            s.draw(at: CGPoint(x: side / 2 - z.width / 2, y: side / 2 - z.height / 2))
        }
        if cache.count > 600 { cache.removeAll() }
        cache[key] = img
        return img
    }
}
