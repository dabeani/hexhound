// The radar on Home: a real one. A node whose position is known (its advert carries it,
// or CoreScope's node record has it) sits at its true bearing and distance from the
// phone — logarithmic rings labelled in metres/km, north-up or heading-up. A node without
// a known position waits on the dashed outer band as a hollow ring, its place there fixed
// per node but meaning nothing. Colour is the signal (SNR), size how often it was heard,
// a lime ring a node heard in the last 3 s. Tap a blip for its distance, bearing and SNR.
// The sweep is decoration: it lights up blips as it passes. Still when idle or with
// Reduce Motion on.
import HexHoundKit
import MapKit
import SwiftUI

struct RadarScope: View {
    let active: Bool
    let blips: [HeardEntry]
    var centerText: String = ""
    /// Node positions by Recent key.
    var positions: [String: LatLon] = [:]
    /// Where the phone is; nil = no fix, every node on the outer band.
    var me: LatLon?
    /// Direction of travel when heading-up is on and known; nil = north-up.
    var heading: Double?
    /// Direction of travel, for the arrow in the centre; nil = a square.
    var track: Double?
    /// The heading-up switch in the legend; nil hides legend and details (drive mode).
    var headingUp: Binding<Bool>?
    /// Shows a car button in the legend that opens drive mode.
    var onDriveMode: (() -> Void)?
    /// The radar's largest side (the legend and details come under it).
    var maxSide: CGFloat = .infinity
    var label: (HeardEntry) -> String = { $0.name.flatMap { $0.isEmpty ? nil : $0 } ?? String($0.key.prefix(8)) }
    /// Apple's map faintly behind the scope (Settings › Look), while a position is known.
    var mapBehind = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var onScreen = false
    @State private var selected: String?

    private static let turnS = 4.0
    /// 20 frames a second is smooth for a 4 s sweep, and two thirds of the work of 30;
    /// 10 while the phone is hot or in Low Power Mode (asked again at each redraw).
    private static var fps: Double { LiveMap.coolNow ? 10 : 20 }
    /// Placed nodes use the inner 78 %; the band for unplaced ones sits at 88 %.
    private static let placedR = 0.78
    private static let bandR = 0.88
    static var placedRatio: Double { placedR }
    static var bandRatio: Double { bandR }

    /// Animates only when it can be seen: a session runs, the app is in front, this view
    /// is on screen (not behind another tab) and Reduce Motion is off.
    private var paused: Bool { !active || reduceMotion || phase != .active || !onScreen }

    // MARK: Layout (shared by drawing and tapping)

    struct Placed {
        let entry: HeardEntry
        let angle: Double          // fraction of a turn, clockwise from the top
        let radius: Double         // fraction of the radar's radius
        let distanceM: Double?     // nil = position unknown
        let bearing: Double?
    }

    struct Layout {
        let rangeM: Double
        let nodes: [Placed]
        var located: Int { nodes.filter { $0.distanceM != nil }.count }
    }

    private func layout() -> Layout {
        var known: [(HeardEntry, Double, Double)] = []
        var unknown: [HeardEntry] = []
        for e in blips {
            if let m = me, let p = positions[e.key] {
                known.append((e, RadarGeo.distanceM(m, p), RadarGeo.bearing(m, p)))
            } else {
                unknown.append(e)
            }
        }
        let range = RadarGeo.range(farthestM: known.map(\.1).max())
        var out = known.map { e, d, b in
            Placed(entry: e, angle: RadarGeo.screenAngle(bearing: b, heading: heading),
                   radius: Self.placedR * RadarGeo.radius(distanceM: d, rangeM: range), distanceM: d, bearing: b)
        }
        out += unknown.map { e in
            Placed(entry: e, angle: Cockpit.blip(key: e.key, snr: nil).angle, radius: Self.bandR, distanceM: nil, bearing: nil)
        }
        return Layout(rangeM: range, nodes: out)
    }

    /// Where the sweep is, as a fraction of a turn (one turn every `turnS`).
    static func sweep(at date: Date) -> Double {
        (date.timeIntervalSinceReferenceDate / turnS).truncatingRemainder(dividingBy: 1)
    }

    private static func point(_ p: Placed, _ c: CGPoint, _ r: CGFloat) -> CGPoint {
        let a = p.angle * 2 * .pi - .pi / 2
        return CGPoint(x: c.x + r * p.radius * cos(a), y: c.y + r * p.radius * sin(a))
    }

    // MARK: Body

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let lay = layout()
        VStack(spacing: 8) {
            GeometryReader { g in
                // Three layers, so a frame redraws only what moves (measured on an iPhone 16 Pro
                // Max while connected: laying out the ring and compass texts every frame was
                // ~60 % of the radar's work, the gradient sweep most of the rest):
                // the face (rings, labels, ticks) is drawn when range or heading change; the
                // sweep is turned by Core Animation in the render server (smooth at the
                // screen's rate, no work for the app per frame); the blips and the centre are
                // the only drawing per frame.
                ZStack {
                    if mapBehind, let me {
                        // as far as the outer ring reaches (the rings are logarithmic, the map is not)
                        let side = min(g.size.width, g.size.height)
                        let r = side / 2 - 2
                        RadarMap(center: me, spanM: side * lay.rangeM / (r * Self.placedR), heading: heading ?? 0)
                            .opacity(0.4)
                            .clipShape(Circle().inset(by: 2))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    RadarFace(rangeM: lay.rangeM, heading: heading ?? 0).equatable()
                    if active { RadarSweep(turnS: Self.turnS, running: !paused) }
                    TimelineView(.animation(minimumInterval: 1.0 / Self.fps, paused: paused)) { tl in
                        Canvas { gc, size in
                            draw(gc, size, lay, at: tl.date)
                        }
                    }
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { v in tap(v.location, g.size, lay) })
            }
            .aspectRatio(1, contentMode: .fit)
            // The scope stays an instrument at night in the light look too: its own black face.
            .environment(\.colorScheme, .dark)
            .background(scheme == .light ? Color.black : .clear, in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: maxSide, maxHeight: maxSide)
            .overlay {
                if !centerText.isEmpty {
                    Text(centerText)
                        .font(.caption2.weight(.semibold)).kerning(1.5)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.black.opacity(0.7))
                        .offset(y: 22)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(tr("radar.ax2.fmt", blips.count, lay.located, RadarGeo.formatDistance(lay.rangeM)))
            if headingUp != nil {
                legend(lay)
                if let key = selected, let p = lay.nodes.first(where: { $0.entry.key == key }) { detail(p) }
            }
        }
        .onAppear {
            onScreen = true
        }
        .onDisappear { onScreen = false }
        .onChange(of: blips.map(\.key)) { keys in
            if let s = selected, !keys.contains(s) { selected = nil }
            #if DEBUG
            // -radarSelect YES (screenshots): open the details of the first node with a place.
            if selected == nil, UserDefaults.standard.bool(forKey: "radarSelect"), keys.count >= 2 {
                selected = keys.first { positions[$0] != nil }
            }
            #endif
        }
    }

    private func tap(_ loc: CGPoint, _ size: CGSize, _ lay: Layout) {
        guard headingUp != nil else { return }
        let r = min(size.width, size.height) / 2 - 2
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let hit = lay.nodes
            .map { ($0, hypot(Self.point($0, c, r).x - loc.x, Self.point($0, c, r).y - loc.y)) }
            .filter { $0.1 < 28 }
            .min { $0.1 < $1.1 }
        withAnimation(.easeOut(duration: 0.15)) { selected = hit?.0.entry.key == selected ? nil : hit?.0.entry.key }
    }

    // MARK: Legend and details

    private func legend(_ lay: Layout) -> some View {
        HStack(spacing: 14) {
            item("mappin.and.ellipse", "\(lay.located)", tr("radar.lg.placed"))
            item("questionmark.circle.dashed", "\(lay.nodes.count - lay.located)", tr("radar.lg.unknown"))
            item("scope", RadarGeo.formatDistance(lay.rangeM), tr("radar.lg.range"))
            if me == nil { item("location.slash", "", tr("radar.lg.noFix"), color: Theme.amber) }
            Spacer(minLength: 0)
            if let open = onDriveMode {
                Button(action: open) {
                    Image(systemName: "car.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                        .frame(width: 34, height: 28).overlay(Rectangle().stroke(Theme.line))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("dm.open"))
            }
            if let b = headingUp {
                Button { b.wrappedValue.toggle() } label: {
                    Image(systemName: b.wrappedValue ? "location.north.line.fill" : "n.circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(b.wrappedValue && heading == nil ? Theme.muted : Theme.accent)
                        .frame(width: 34, height: 28)
                        .overlay(Rectangle().stroke(Theme.line))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(b.wrappedValue ? tr("radar.headingUp") : tr("radar.northUp"))
                .accessibilityHint(tr("radar.orientHint"))
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(Theme.muted)
    }

    private func item(_ icon: String, _ value: String, _ ax: String, color: Color = Theme.muted) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(color == Theme.muted ? Theme.accent : color)
            if !value.isEmpty { Text(value) }
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.isEmpty ? ax : ax + ": " + value)
    }

    private func detail(_ p: Placed) -> some View {
        let e = p.entry
        let ageS = max(0, Int((nowMs() - e.last) / 1000))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Rectangle().fill(Theme.snr(e.snr)).frame(width: 10, height: 10)
                Text(label(e)).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Button { selected = nil } label: { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted)
                    .accessibilityLabel(tr("radar.close"))
            }
            HStack(spacing: 14) {
                if let d = p.distanceM, let b = p.bearing {
                    item("ruler", RadarGeo.formatDistance(d), tr("radar.lg.distance"))
                    item("location.north.line", RadarGeo.compass(b) + " \(Int(b.rounded()))°", tr("radar.lg.bearing"))
                } else {
                    item("questionmark.circle.dashed", tr("radar.noPos"), tr("radar.noPos"))
                }
                if let s = e.snr { item("waveform", String(format: "%+.1f dB", s), "SNR", color: Theme.snr(s)) }
                item("clock", ageS < 60 ? "\(ageS) s" : "\(ageS / 60) min", tr("radar.lg.ago"))
                item("number", "\(e.count)×", tr("radar.lg.count"))
            }
            .font(.caption.monospacedDigit())
        }
        .radarPanel(padding: 10)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Drawing

    private func draw(_ gc: GraphicsContext, _ size: CGSize, _ lay: Layout, at date: Date) {
        let r = min(size.width, size.height) / 2 - 2
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let sweep = active ? Self.sweep(at: date) : 0.0
        // Blips.
        let now = Millis(date.timeIntervalSince1970 * 1000)
        for p in lay.nodes {
            let e = p.entry
            let pt = Self.point(p, c, r)
            let age = max(0, now - e.last)
            var alpha = Cockpit.blipAlpha(ageMs: age)
            if active {
                let behind = (sweep - p.angle).truncatingRemainder(dividingBy: 1)
                let since = behind < 0 ? behind + 1 : behind
                if since < 0.12 { alpha = min(1, alpha + 0.6 * (1 - since / 0.12)) }
            }
            let col = Theme.snr(e.snr)
            let dot: CGFloat = 4 + CGFloat(min(e.count, 20)) / 5
            let disc = Path(ellipseIn: CGRect(x: pt.x - dot, y: pt.y - dot, width: 2 * dot, height: 2 * dot))
            if p.distanceM != nil {
                // Glow as a wider faint disc: a shadow filter per blip per frame costs a blur pass each.
                let halo = dot * 2.2
                gc.fill(Path(ellipseIn: CGRect(x: pt.x - halo, y: pt.y - halo, width: 2 * halo, height: 2 * halo)), with: .color(col.opacity(alpha * 0.22)))
                gc.fill(disc, with: .color(col.opacity(alpha)))
            } else {
                gc.stroke(disc, with: .color(col.opacity(alpha * 0.8)), lineWidth: 1.5)
            }
            if age < 3_000 {
                let k = Double(age) / 3_000
                let rr = dot + CGFloat(k) * 22
                gc.stroke(Path(ellipseIn: CGRect(x: pt.x - rr, y: pt.y - rr, width: 2 * rr, height: 2 * rr)),
                          with: .color(Theme.ok.opacity(1 - k)), lineWidth: 2)
            }
            if e.key == selected {
                if p.distanceM != nil {
                    var line = Path(); line.move(to: c); line.addLine(to: pt)
                    gc.stroke(line, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                let s = dot + 7
                var box = Path()
                for (dx, dy) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] {
                    let corner = CGPoint(x: pt.x + s * dx, y: pt.y + s * dy)
                    box.move(to: CGPoint(x: corner.x, y: corner.y - 5 * dy)); box.addLine(to: corner)
                    box.addLine(to: CGPoint(x: corner.x - 5 * dx, y: corner.y))
                }
                gc.stroke(box, with: .color(.white), lineWidth: 1.5)
            }
        }

        // Centre: the phone. An arrow when the direction of travel is known (pointing up in
        // heading-up, along the track in north-up), a square otherwise; no fix → a slash.
        if me == nil {
            let img = gc.resolve(Image(systemName: "location.slash").symbolRenderingMode(.monochrome))
            var g2 = gc; g2.opacity = 0.7
            g2.draw(img, at: c)
        } else if let tr = track {
            let a = (tr - (heading ?? 0)) * .pi / 180
            var arrow = Path()
            arrow.move(to: CGPoint(x: 0, y: -9)); arrow.addLine(to: CGPoint(x: 6, y: 7))
            arrow.addLine(to: CGPoint(x: 0, y: 3)); arrow.addLine(to: CGPoint(x: -6, y: 7)); arrow.closeSubpath()
            gc.fill(arrow.applying(CGAffineTransform(rotationAngle: a)).applying(CGAffineTransform(translationX: c.x, y: c.y)), with: .color(.white))
        } else {
            gc.fill(Path(CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
        }
    }
}

/// The radar's face: distance rings with their labels, the band for unplaced nodes, rim,
/// crosshair, compass ticks and N/E/S/W. Equatable: redrawn only when the range or the
/// heading changes, not every frame.
private struct RadarFace: View, Equatable {
    let rangeM: Double
    let heading: Double

    var body: some View {
        Canvas { gc, size in
            let r = min(size.width, size.height) / 2 - 2
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let cyan = Theme.accent
            let pr = r * RadarScope.placedRatio
        // Distance rings, labelled with what they stand for.
        for f in [1 / 3.0, 2 / 3.0, 1.0] {
            let rr = pr * f
            gc.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)),
                      with: .color(cyan.opacity(f == 1 ? 0.4 : 0.18)), lineWidth: 1)
            let d = RadarGeo.distance(atFraction: f, rangeM: rangeM)
            gc.draw(Text(RadarGeo.formatDistance(d)).font(.system(size: 9, design: .monospaced)).foregroundColor(cyan.opacity(0.6)),
                    at: CGPoint(x: c.x + rr * 0.707 + 2, y: c.y - rr * 0.707 - 2), anchor: .bottomLeading)
        }
        // The band for nodes without a position.
        let br = r * RadarScope.bandRatio
        gc.stroke(Path(ellipseIn: CGRect(x: c.x - br, y: c.y - br, width: 2 * br, height: 2 * br)),
                  with: .color(cyan.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
        // Rim and crosshair.
        gc.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(cyan.opacity(0.45)), lineWidth: 1.5)
        var cross = Path()
        cross.move(to: CGPoint(x: c.x - pr, y: c.y)); cross.addLine(to: CGPoint(x: c.x + pr, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - pr)); cross.addLine(to: CGPoint(x: c.x, y: c.y + pr))
        gc.stroke(cross, with: .color(cyan.opacity(0.1)), lineWidth: 1)
        // Compass ticks every 10°, turned with the heading; N, E, S, W on the rim.
        let turn = heading * .pi / 180
        var ticks = Path()
        for i in 0..<36 {
            let a = Double(i) / 36 * 2 * .pi - .pi / 2 - turn
            let inner = r - (i % 9 == 0 ? 9 : i % 3 == 0 ? 6 : 3)
            ticks.move(to: CGPoint(x: c.x + inner * cos(a), y: c.y + inner * sin(a)))
            ticks.addLine(to: CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)))
        }
        gc.stroke(ticks, with: .color(cyan.opacity(0.35)), lineWidth: 1)
        for (i, l) in ["N", "E", "S", "W"].enumerated() {
            let a = Double(i) * .pi / 2 - .pi / 2 - turn
            let lr = r - 17
            gc.draw(Text(l).font(.system(size: i == 0 ? 12 : 9, weight: .bold, design: .monospaced))
                        .foregroundColor(i == 0 ? Theme.red : cyan.opacity(0.55)),
                    at: CGPoint(x: c.x + lr * cos(a), y: c.y + lr * sin(a)))
        }

        }
    }
}

/// The sweep: a fading 60° wedge behind a bright leading edge. Core Animation turns it
/// (one turn every `turnS`, in phase with `RadarScope.sweep(at:)` so the blips light up as
/// the edge passes); the app does nothing per frame for it.
private struct RadarSweep: UIViewRepresentable {
    let turnS: Double
    let running: Bool

    func makeUIView(context: Context) -> SweepView { SweepView() }
    func updateUIView(_ v: SweepView, context: Context) { v.set(turnS: turnS, running: running) }

    final class SweepView: UIView {
        private let turner = CALayer()
        private let wedge = CAGradientLayer()
        private let wedgeMask = CAShapeLayer()
        private let edge = CAShapeLayer()
        private var turnS = 4.0
        private var running = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            let cyan = UIColor(red: 0, green: 0.898, blue: 1, alpha: 1)   // the scope's cyan (dark face)
            wedge.type = .conic
            wedge.startPoint = CGPoint(x: 0.5, y: 0.5)
            wedge.endPoint = CGPoint(x: 0.5, y: 0)   // 0° points up, at the leading edge
            // clockwise from the edge: bright at the edge going backwards is the end of the
            // turn, so the last sixth fades in towards it
            wedge.colors = [cyan.withAlphaComponent(0).cgColor, cyan.withAlphaComponent(0).cgColor,
                            cyan.withAlphaComponent(0.3).cgColor]
            wedge.locations = [0, NSNumber(value: 5.0 / 6), 1]
            wedge.mask = wedgeMask
            edge.strokeColor = cyan.cgColor
            edge.lineWidth = 2
            turner.addSublayer(wedge)
            turner.addSublayer(edge)
            layer.addSublayer(turner)
            NotificationCenter.default.addObserver(self, selector: #selector(restart), name: UIApplication.willEnterForegroundNotification, object: nil)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let b = bounds
            let r = min(b.width, b.height) / 2 - 2
            let c = CGPoint(x: b.midX, y: b.midY)
            turner.bounds = b
            turner.position = c
            wedge.frame = b
            let p = UIBezierPath()
            p.move(to: c)
            p.addArc(withCenter: c, radius: r, startAngle: -.pi / 2 - .pi / 3, endAngle: -.pi / 2, clockwise: true)
            p.close()
            wedgeMask.path = p.cgPath
            let e = UIBezierPath(); e.move(to: c); e.addLine(to: CGPoint(x: c.x, y: c.y - r))
            edge.path = e.cgPath
            CATransaction.commit()
        }

        override func didMoveToWindow() { super.didMoveToWindow(); restart() }

        func set(turnS: Double, running: Bool) {
            guard turnS != self.turnS || running != self.running else { return }
            self.turnS = turnS
            self.running = running
            restart()
        }

        /// (Re)starts the turn in phase with the clock, or holds it where the clock says.
        @objc func restart() {
            turner.removeAnimation(forKey: "turn")
            let phase = (Date().timeIntervalSinceReferenceDate / turnS).truncatingRemainder(dividingBy: 1)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            turner.transform = CATransform3DMakeRotation(phase * 2 * .pi, 0, 0, 1)
            CATransaction.commit()
            guard running, window != nil else { return }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = phase * 2 * .pi
            a.toValue = phase * 2 * .pi + 2 * .pi
            a.duration = turnS
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            turner.add(a, forKey: "turn")
        }
    }
}

/// Apple's map behind the scope: dark, muted, no points of interest, not touchable. It is
/// moved only when the phone moved 1 % of the view or turned 2°, without animation, so it
/// costs a redraw every few seconds while driving, not every frame.
private struct RadarMap: UIViewRepresentable {
    let center: LatLon
    let spanM: Double
    let heading: Double

    final class Coordinator { var last: (lat: Double, lon: Double, span: Double, heading: Double)? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.isUserInteractionEnabled = false
        m.overrideUserInterfaceStyle = .dark
        let cfg = MKStandardMapConfiguration(emphasisStyle: .muted)
        cfg.pointOfInterestFilter = .excludingAll
        m.preferredConfiguration = cfg
        m.showsCompass = false
        m.showsScale = false
        m.showsUserLocation = false
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        if let l = c.last {
            let moved = RadarGeo.distanceM(LatLon(lat: l.lat, lon: l.lon), center)
            var turned = abs(l.heading - heading).truncatingRemainder(dividingBy: 360)
            if turned > 180 { turned = 360 - turned }
            guard moved > spanM * 0.01 || abs(l.span - spanM) > spanM * 0.01 || turned > 2 else { return }
        }
        c.last = (center.lat, center.lon, spanM, heading)
        let coord = CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon)
        m.setRegion(MKCoordinateRegion(center: coord, latitudinalMeters: spanM, longitudinalMeters: spanM), animated: false)
        if heading != 0, let cam = m.camera.copy() as? MKMapCamera {
            cam.heading = heading
            m.setCamera(cam, animated: false)
        }
    }
}
