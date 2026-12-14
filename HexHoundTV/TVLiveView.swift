// The live view: the whole screen as a mesh dashboard. On the left a radar around the
// middle of the map (the nodes as dots by direction and distance, each live packet as a
// blip where it passed), on the right the numbers of CoreScope's live feed: packets per
// minute with the last ten minutes, active nodes, the busiest node, the packet types and
// the latest packets. The screen saver stays off while it shows. Menu goes back.
import HexHoundKit
import SwiftUI

struct TVLiveView: View {
    @ObservedObject var model: TVMapModel
    @ObservedObject var store: TVLiveStatsStore
    @State private var radar = TVRadarSnapshot.empty
    @State private var helpOpen = false

    var body: some View {
        let s = store.stats
        let now = store.now.timeIntervalSince1970
        ZStack {
            Color.black.ignoresSafeArea()
            TVHexBackdrop().ignoresSafeArea().opacity(0.6)
            HStack(alignment: .top, spacing: 60) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    TVLiveRadar(snap: radar, blips: store.blips)
                        .frame(width: 820, height: 820)
                    Text(tr("tv.live.range.fmt", radar.rangeText))
                        .font(.system(size: 22, weight: .medium, design: .monospaced)).foregroundStyle(Theme.muted)
                }
                VStack(alignment: .leading, spacing: 26) {
                    HStack(spacing: 26) {
                        TVBigTile(title: tr("tv.live.perMin"), value: "\(s.perMinute(now: now))", color: TVStyle.glow) {
                            TVSparkline(values: s.perMinuteHistory(now: now), color: TVStyle.glow).frame(height: 70)
                        }
                        TVBigTile(title: tr("tv.live.active"), value: "\(s.activeNodes)", color: TVStyle.lime) {
                            Text(tr("tv.live.nodes.fmt", model.nodes.count, model.repeaterCount))
                                .font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.muted)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(alignment: .top, spacing: 26) {
                        TVPanel(title: tr("tv.live.types")) {
                            let types = Array(s.types.prefix(6))
                            let top = types.first?.count ?? 1
                            if types.isEmpty { waiting }
                            ForEach(types, id: \.type) { t in
                                HStack(spacing: 12) {
                                    Text(t.type).font(.system(size: 20, weight: .semibold, design: .monospaced))
                                        .frame(width: 150, alignment: .leading).lineLimit(1)
                                    GeometryReader { g in
                                        Capsule().fill(Color(hex: LiveFeed.color(t.type)))
                                            .frame(width: max(8, g.size.width * CGFloat(t.count) / CGFloat(max(1, top))))
                                            .shadow(color: Color(hex: LiveFeed.color(t.type)).opacity(0.7), radius: 5)
                                    }
                                    .frame(height: 14)
                                    Text("\(t.count)").font(.system(size: 20, design: .monospaced)).foregroundStyle(Theme.muted)
                                        .frame(width: 70, alignment: .trailing)
                                }
                            }
                        }
                        TVPanel(title: tr("tv.live.busiest")) {
                            if let b = s.busiest {
                                let n = model.node(b.key)
                                Text(n.map { $0.name.isEmpty ? $0.hash : $0.name } ?? String(b.key.prefix(8)))
                                    .font(.system(size: 34, weight: .bold)).lineLimit(2).foregroundStyle(TVStyle.lime)
                                Text(tr("tv.live.inPackets.fmt", b.count)).font(.system(size: 20)).foregroundStyle(Theme.muted)
                            } else { waiting }
                        }
                        .frame(width: 330)
                    }
                    TVPanel(title: tr("tv.live.latest")) {
                        if s.recent.isEmpty { waiting }
                        ForEach(s.recent.prefix(7)) { r in
                            HStack(spacing: 14) {
                                Text(r.type).font(.system(size: 18, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10).padding(.vertical, 3)
                                    .background(Color(hex: LiveFeed.color(r.type)), in: Capsule())
                                    .frame(width: 170, alignment: .leading)
                                Text(line(r)).font(.system(size: 22)).lineLimit(1)
                                Spacer(minLength: 10)
                                Text(ago(now - r.at)).font(.system(size: 20, design: .monospaced)).foregroundStyle(Theme.muted)
                            }
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.35), value: s.recent.first?.id)
                    HStack(spacing: 14) {
                        Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(Theme.accent)
                        Text(tr("tv.live.back")).foregroundStyle(Theme.muted)
                        Spacer()
                        Button { helpOpen = true } label: { Label(tr("help.menu"), systemImage: "questionmark.circle") }
                    }
                    .font(.system(size: 22))
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 80).padding(.vertical, 50)
        }
        // the nodes may still be loading when the live view opens at start
        .onChange(of: model.nodes.count) { _, _ in radar = TVRadarSnapshot.make(model: model) }
        .onAppear {
            radar = TVRadarSnapshot.make(model: model)
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onExitCommand { model.liveViewOpen = false }
        .sheet(isPresented: $helpOpen) { HelpSheet(topics: [.tvLive], title: tr("tv.live.title")) }
    }

    private var header: some View {
        HStack(spacing: 18) {
            TVHexLogo().frame(width: 58, height: 58)
            Text("HEXHOUND LIVE")
                .font(.system(size: 42, weight: .heavy, design: .monospaced))
                .foregroundStyle(TVStyle.glow).shadow(color: TVStyle.glow.opacity(0.8), radius: 10)
            Circle().fill(TVStyle.lime).frame(width: 14, height: 14).shadow(color: TVStyle.lime, radius: 6)
                .opacity(store.stats.perMinute(now: store.now.timeIntervalSince1970) > 0 ? 1 : 0.3)
        }
    }

    private var waiting: some View {
        Text(tr("tv.live.waiting")).font(.system(size: 22)).foregroundStyle(Theme.muted)
    }

    private func line(_ r: LiveStats.Recent) -> String {
        var parts: [String] = []
        if let f = r.from { parts.append(f) }
        if let h = r.heardBy { parts.append(tr("tv.live.heardBy.fmt", h)) }
        if r.hops > 0 { parts.append(tr("tv.live.hops.fmt", r.hops)) }
        return parts.isEmpty ? "—" : parts.joined(separator: "  ·  ")
    }

    private func ago(_ s: Double) -> String {
        let v = max(0, Int(s))
        return v < 60 ? "\(v) s" : "\(v / 60) min"
    }
}

/// A big number with a title and something below it.
struct TVBigTile<Below: View>: View {
    let title: String
    let value: String
    let color: Color
    @ViewBuilder let below: () -> Below

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 18, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 88, weight: .heavy, design: .monospaced)).foregroundStyle(color)
                .shadow(color: color.opacity(0.7), radius: 14)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.3), value: value)
            below()
        }
        .padding(26)
        .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 24).fill(Theme.hex(0x06161C).opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(color.opacity(0.35), lineWidth: 1.5))
    }
}

struct TVPanel<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased()).font(.system(size: 18, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.muted)
            content()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24).fill(Theme.hex(0x06161C).opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Theme.accent.opacity(0.25), lineWidth: 1))
    }
}

/// Packets per minute over the last minutes, as a glowing line.
struct TVSparkline: View {
    let values: [Int]
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            let top = Double(max(1, values.max() ?? 1))
            var p = Path()
            for (i, v) in values.enumerated() {
                let pt = CGPoint(x: size.width * Double(i) / Double(values.count - 1), y: size.height * (1 - Double(v) / top) * 0.9 + 3)
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            var fill = p
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [color.opacity(0.35), color.opacity(0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A faint hex grid behind the live view.
struct TVHexBackdrop: View {
    var body: some View {
        Canvas { ctx, size in
            let r: CGFloat = 46
            let dx = sqrt(3) * r, dy = 1.5 * r
            var path = Path()
            var row = 0
            var y: CGFloat = -r
            while y < size.height + r {
                var x: CGFloat = (row % 2 == 0 ? 0 : dx / 2) - dx
                while x < size.width + dx {
                    for i in 0..<6 {
                        let a = CGFloat.pi / 180 * (60 * CGFloat(i) - 90)
                        let p = CGPoint(x: x + r * cos(a), y: y + r * sin(a))
                        i == 0 ? path.move(to: p) : path.addLine(to: p)
                    }
                    path.closeSubpath()
                    x += dx
                }
                y += dy; row += 1
            }
            ctx.stroke(path, with: .color(TVStyle.glow.opacity(0.06)), lineWidth: 1)
        }
    }
}

// MARK: Radar

/// The nodes around the middle of the map, placed once when the live view opens.
struct TVRadarSnapshot: Equatable {
    struct Dot: Equatable {
        let x: Double, y: Double   // -1…1 from the middle
        let rgb: UInt32
        let repeater: Bool
    }
    let center: LatLon
    let rangeM: Double
    let dots: [Dot]
    static let empty = TVRadarSnapshot(center: LatLon(lat: 0, lon: 0), rangeM: 50_000, dots: [])

    var rangeText: String { rangeM >= 1000 ? String(format: "%.0f km", rangeM / 1000) : String(format: "%.0f m", rangeM) }

    @MainActor static func make(model: TVMapModel) -> TVRadarSnapshot {
        let c = model.selected?.position ?? model.region.map { LatLon(lat: $0.center.latitude, lon: $0.center.longitude) }
            ?? model.nodes.first?.position ?? LatLon(lat: 0, lon: 0)
        return make(center: c, nodes: model.nodes)
    }

    /// The range is where the 150 nearest nodes end (5–150 km); distance on a square-root
    /// scale so the near ones do not crowd the middle.
    static func make(center c: LatLon, nodes: [MeshNode]) -> TVRadarSnapshot {
        let near = nodes.map { ($0, RadarGeo.distanceM(c, $0.position)) }.sorted { $0.1 < $1.1 }.prefix(400)
        let k = min(near.count, 150)
        let reach = k > 0 ? near[near.index(near.startIndex, offsetBy: k - 1)].1 : 50_000
        let range = min(150_000, max(5_000, reach * 1.1))
        var dots: [Dot] = []
        for (n, d) in near where d <= range {
            let b = RadarGeo.bearing(c, n.position) * .pi / 180
            let f = sqrt(d / range)
            dots.append(Dot(x: f * sin(b), y: -f * cos(b), rgb: Self.rgb(n.role), repeater: n.role == "repeater"))
        }
        return TVRadarSnapshot(center: c, rangeM: range, dots: dots)
    }

    static func rgb(_ role: String) -> UInt32 {
        let hex = Theme.roleColors.first { $0.role == role }?.hex ?? Theme.otherRoleHex
        return UInt32(hex.dropFirst(), radix: 16) ?? 0x9E9E9E
    }
}

struct TVLiveRadar: View {
    let snap: TVRadarSnapshot
    let blips: [LiveBlip]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { t in
            let phase = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) / 6
            let now = t.date
            Canvas { ctx, size in
                draw(ctx, size, phase: phase, now: now)
            }
        }
    }

    private func color(_ v: UInt32, _ a: Double = 1) -> Color { Theme.hex(v, a) }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, phase: Double, now: Date) {
        let r = min(size.width, size.height) / 2 - 6
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let cyan: UInt32 = 0x00E5FF
        // scope
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                 with: .radialGradient(Gradient(colors: [color(cyan, 0.10), color(cyan, 0.02)]), center: c, startRadius: 0, endRadius: r))
        for f in [0.25, 0.5, 0.75, 1.0] {
            let q = r * f
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - q, y: c.y - q, width: 2 * q, height: 2 * q)),
                       with: .color(color(cyan, f == 1 ? 0.55 : 0.22)), lineWidth: f == 1 ? 2.5 : 1.2)
        }
        var cross = Path()
        cross.move(to: CGPoint(x: c.x - r, y: c.y)); cross.addLine(to: CGPoint(x: c.x + r, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - r)); cross.addLine(to: CGPoint(x: c.x, y: c.y + r))
        ctx.stroke(cross, with: .color(color(cyan, 0.15)), lineWidth: 1)
        // sweep
        let lead = Angle(degrees: phase * 360 - 90)
        for i in 0..<40 {
            let a0 = lead.degrees - 60 * Double(i + 1) / 40, a1 = lead.degrees - 60 * Double(i) / 40
            var w = Path()
            w.move(to: c)
            w.addArc(center: c, radius: r, startAngle: .degrees(a0), endAngle: .degrees(a1), clockwise: false)
            w.closeSubpath()
            ctx.fill(w, with: .color(color(cyan, 0.22 * pow(1 - Double(i) / 40, 1.8))))
        }
        var beam = Path()
        beam.move(to: c)
        beam.addLine(to: CGPoint(x: c.x + r * cos(lead.radians), y: c.y + r * sin(lead.radians)))
        ctx.stroke(beam, with: .color(color(cyan, 0.9)), lineWidth: 3)
        // nodes: brighter just after the beam passed
        for d in snap.dots {
            let p = CGPoint(x: c.x + d.x * r, y: c.y + d.y * r)
            var ang = atan2(d.y, d.x) * 180 / .pi - lead.degrees
            ang = (ang.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            let lit = ang > 300 ? (ang - 300) / 60 : 0   // the 60° behind the beam
            let s: CGFloat = d.repeater ? 9 : 6
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)),
                     with: .color(color(d.rgb, 0.45 + 0.55 * lit)))
        }
        // live blips: where packets passed, fading over 6 s
        for b in blips {
            let age = now.timeIntervalSince(b.at)
            guard age < 6 else { continue }
            let dist = RadarGeo.distanceM(snap.center, b.pos)
            guard dist <= snap.rangeM else { continue }
            let br = RadarGeo.bearing(snap.center, b.pos) * .pi / 180
            let f = sqrt(dist / snap.rangeM)
            let p = CGPoint(x: c.x + f * sin(br) * r, y: c.y - f * cos(br) * r)
            let o = max(0, 1 - age / 6)
            let rgb = UInt32(b.hex.dropFirst(), radix: 16) ?? 0xA6FF3D
            let ring = 8 + (1 - o) * 30
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - ring, y: p.y - ring, width: 2 * ring, height: 2 * ring)),
                       with: .color(color(rgb, 0.8 * o)), lineWidth: 2)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(color(rgb, o)))
        }
        // the middle
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(.white))
    }
}
