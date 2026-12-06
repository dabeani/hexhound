// The radar on Home: range rings, a sweep that turns while a session runs, and a blip for
// every recently heard node — bearing fixed per node, closer to the centre the stronger it
// was heard (Cockpit.blip). A blip lights up when the sweep passes it; a node heard in the
// last few seconds sends out a lime ring. Still when idle or with Reduce Motion on.
import HexHoundKit
import SwiftUI

struct RadarScope: View {
    let active: Bool
    let blips: [HeardEntry]
    var centerText: String = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var onScreen = false

    private static let turnS = 4.0
    /// 20 frames a second is smooth for a 4 s sweep, and two thirds of the work of 30.
    private static let fps = 20.0

    /// Animates only when it can be seen: a session runs, the app is in front, this view
    /// is on screen (not behind another tab) and Reduce Motion is off.
    private var paused: Bool { !active || reduceMotion || phase != .active || !onScreen }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / Self.fps, paused: paused)) { tl in
            Canvas { gc, size in
                draw(gc, size, at: tl.date)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .overlay {
            if !centerText.isEmpty {
                Text(centerText)
                    .font(.caption2.weight(.semibold)).kerning(1.5)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.black.opacity(0.7))
                    .offset(y: 22)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(tr("radar.ax.fmt", blips.count))
    }

    private func draw(_ gc: GraphicsContext, _ size: CGSize, at date: Date) {
        let r = min(size.width, size.height) / 2 - 2
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let cyan = Theme.accent

        // Rings and crosshair.
        for f in [0.33, 0.66, 1.0] {
            let rr = r * f
            gc.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)),
                      with: .color(cyan.opacity(f == 1 ? 0.45 : 0.18)), lineWidth: f == 1 ? 1.5 : 1)
        }
        var cross = Path()
        cross.move(to: CGPoint(x: c.x - r, y: c.y)); cross.addLine(to: CGPoint(x: c.x + r, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - r)); cross.addLine(to: CGPoint(x: c.x, y: c.y + r))
        gc.stroke(cross, with: .color(cyan.opacity(0.12)), lineWidth: 1)
        // Tick marks around the rim every 10°.
        var ticks = Path()
        for i in 0..<36 {
            let a = Double(i) / 36 * 2 * .pi
            let inner = r - (i % 3 == 0 ? 8 : 4)
            ticks.move(to: CGPoint(x: c.x + inner * cos(a), y: c.y + inner * sin(a)))
            ticks.addLine(to: CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)))
        }
        gc.stroke(ticks, with: .color(cyan.opacity(0.35)), lineWidth: 1)

        // The sweep: a fading 60° wedge behind the leading edge (clockwise from north).
        let t = date.timeIntervalSinceReferenceDate
        let sweep = active ? (t / Self.turnS).truncatingRemainder(dividingBy: 1) : 0.0
        let lead = sweep * 2 * .pi - .pi / 2
        if active {
            let span = Double.pi / 3
            var wedge = Path()
            wedge.move(to: c)
            wedge.addArc(center: c, radius: r, startAngle: .radians(lead - span), endAngle: .radians(lead), clockwise: false)
            wedge.closeSubpath()
            let g = Gradient(stops: [.init(color: cyan.opacity(0), location: 0), .init(color: cyan.opacity(0.35), location: 1)])
            gc.fill(wedge, with: .conicGradient(g, center: c, angle: .radians(lead - span)))
            var edge = Path()
            edge.move(to: c)
            edge.addLine(to: CGPoint(x: c.x + r * cos(lead), y: c.y + r * sin(lead)))
            gc.stroke(edge, with: .color(cyan), lineWidth: 2)
        }

        // Blips.
        let now = Millis(date.timeIntervalSince1970 * 1000)
        for e in blips {
            let p = Cockpit.blip(key: e.key, snr: e.snr)
            let a = p.angle * 2 * .pi - .pi / 2
            let pt = CGPoint(x: c.x + r * p.radius * cos(a), y: c.y + r * p.radius * sin(a))
            let age = max(0, now - e.last)
            var alpha = Cockpit.blipAlpha(ageMs: age)
            // Lit for a moment after the sweep passes over it.
            if active {
                let behind = (sweep - p.angle).truncatingRemainder(dividingBy: 1)
                let since = behind < 0 ? behind + 1 : behind
                if since < 0.12 { alpha = min(1, alpha + 0.6 * (1 - since / 0.12)) }
            }
            let col = Theme.snr(e.snr)
            let dot: CGFloat = 4 + CGFloat(min(e.count, 20)) / 5
            // Glow as a wider faint disc: a shadow filter per blip per frame costs a blur pass each.
            let halo = dot * 2.2
            gc.fill(Path(ellipseIn: CGRect(x: pt.x - halo, y: pt.y - halo, width: 2 * halo, height: 2 * halo)), with: .color(col.opacity(alpha * 0.22)))
            gc.fill(Path(ellipseIn: CGRect(x: pt.x - dot, y: pt.y - dot, width: 2 * dot, height: 2 * dot)), with: .color(col.opacity(alpha)))
            // A fresh node sends out a lime ring for 3 s.
            if age < 3_000 {
                let k = Double(age) / 3_000
                let rr = dot + CGFloat(k) * 22
                gc.stroke(Path(ellipseIn: CGRect(x: pt.x - rr, y: pt.y - rr, width: 2 * rr, height: 2 * rr)),
                          with: .color(Theme.ok.opacity(1 - k)), lineWidth: 2)
            }
        }

        // Centre: "you".
        gc.fill(Path(CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
    }
}
