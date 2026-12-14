// The map's legend: what the colours, dots and lines mean, drawn with the colours the maps
// use (Theme's SNR bands and role colours, CoreScope's link and packet colours). Shared by
// the phone, the Mac and the Apple TV; without capture (Mac, TV) there is no drive, trail or
// "you" to explain.
import HexHoundKit
import SwiftUI

struct LegendView: View {
    /// The map has a drive of its own (the phone): bright cells, the trail, you.
    let capture: Bool
    /// CoreScope's period in days (the pale cells).
    let days: Int
    /// Side by side (the TV: a whole screen, nothing to scroll with the remote).
    var columns = false

    var body: some View {
        Group {
            if columns {
                HStack(alignment: .top, spacing: 60) { first; second }
            } else {
                VStack(alignment: .leading, spacing: 18) { first; second }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var first: some View {
        VStack(alignment: .leading, spacing: 18) {
            group(tr("legend.cells")) {
                Text(tr("legend.cells.note")).font(.footnote).foregroundStyle(Theme.muted)
                ForEach([1, 2, 3, 4, 0], id: \.self) { b in
                    row(tr(Self.bandKey(b))) { HexShape().fill(Color(uiColor: snrBandColor(b)).opacity(0.8)) }
                }
                row(tr("legend.pale.fmt", days)) { HexShape().fill(Color(uiColor: snrBandColor(2)).opacity(0.32)) }
                if capture { row(tr("legend.bright")) { HexShape().fill(Color(uiColor: snrBandColor(2)).opacity(0.75)) } }
                row(tr("legend.gap")) {
                    HexShape().fill(Color.gray.opacity(0.25))
                        .overlay(HexShape().stroke(Theme.hex(0xFF2E63, 0.8), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])))
                }
            }
            group(tr("legend.nodes")) {
                ForEach(Theme.roleColors, id: \.role) { r in
                    row(tr(Self.roleKey(r.role))) { RoleBadge(role: r.role, size: 20) }
                }
                row(tr("role.unknown")) { RoleBadge(role: "", size: 20) }
                row(tr("legend.group")) {
                    ZStack {
                        Circle().fill(Color.orange.opacity(0.85))
                        Text("12").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    }
                }
            }
        }
    }

    private var second: some View {
        VStack(alignment: .leading, spacing: 18) {
            group(tr("legend.lines")) {
                if capture { row(tr("legend.trail")) { line(.primary, 3) } }
                row(tr("legend.neighbours")) { line(Theme.hex(0x00E5FF), 2.5) }
                row(tr("legend.important")) { line(Theme.hex(0x4A9EFF), 3) }
                row(tr("legend.selected")) { line(Theme.hex(0xFF3DF0), 3) }
            }
            group(tr("legend.live")) {
                Text(tr("legend.live.note")).font(.footnote).foregroundStyle(Theme.muted)
                row(tr("legend.pkt.advert")) { dot(packet("ADVERT")) }
                row(tr("legend.pkt.group")) { dot(packet("GRP_TXT")) }
                row(tr("legend.pkt.direct")) { dot(packet("TXT_MSG")) }
                row(tr("legend.pkt.other")) { dot(packet("")) }
            }
            if capture {
                group(tr("legend.youTitle")) {
                    row(tr("legend.you")) {
                        Image(systemName: "location.north.fill").font(.system(size: 14)).foregroundStyle(Theme.accent)
                    }
                }
            }
        }
    }

    static func roleKey(_ role: String) -> String { "role." + role }
    static func bandKey(_ b: Int) -> String { "legend.band" + String(b) }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(Theme.accent).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row<S: View>(_ text: String, @ViewBuilder _ swatch: () -> S) -> some View {
        HStack(spacing: 12) {
            swatch().frame(width: 22, height: 22).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func dot(_ c: Color) -> some View {
        Circle().fill(c).frame(width: 12, height: 12).overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 1))
    }

    private func line(_ c: Color, _ w: CGFloat) -> some View {
        Capsule().fill(c).frame(width: 22, height: w)
    }

    private func packet(_ type: String) -> Color {
        let v = UInt32(LiveFeed.color(type).dropFirst(), radix: 16) ?? 0
        return Theme.hex(v)
    }
}

/// A flat-topped hexagon, as the map's cells.
struct HexShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), rad = min(r.width, r.height) / 2
        for i in 0..<6 {
            let a = Double(i) * .pi / 3
            let q = CGPoint(x: c.x + rad * cos(a), y: c.y + rad * sin(a))
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        return p
    }
}

#if os(iOS)
/// The legend as a sheet from the map's button.
struct LegendSheet: View {
    let capture: Bool
    let days: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LegendView(capture: capture, days: days).padding()
            }
            .background(Theme.raised)
            .navigationTitle(tr("legend.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("help.done")) { dismiss() } }
            }
        }
    }
}
#endif
