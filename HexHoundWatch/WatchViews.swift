// The watch screens, one page each (swipe up/down or turn the Digital Crown):
// Status, Radar, Heard, Controls, Settings. Every page has a "?" with its explanation.
import HexHoundKit
import SwiftUI

enum WTheme {
    static let accent = Color(red: 0.000, green: 0.898, blue: 1.000)   // #00e5ff scope cyan
    static let ok = Color(red: 0.651, green: 1.000, blue: 0.239)       // #a6ff3d lime
    static let warn = Color(red: 1.000, green: 0.702, blue: 0.000)     // #ffb300 amber
    static let bad = Color(red: 1.000, green: 0.180, blue: 0.388)      // #ff2e63 red
    static let dim = Color(red: 0.290, green: 0.353, blue: 0.376)      // #4a5a60

    /// The app's SNR colours (strong, good, weak, faint; grey = unknown).
    static func snr(_ s: Double?) -> Color {
        guard let s else { return dim }
        if s >= 5 { return accent }
        if s >= -3 { return ok }
        if s >= -10 { return warn }
        return bad
    }

    static func snrText(_ s: Double?) -> String { s.map { String(format: "%+.1f dB", $0) } ?? "–" }
}

/// The help topics on the watch: title key and text key (help.watch.<id>).
enum WatchHelpTopic: String, CaseIterable, Identifiable {
    case status, radar, map, heard, controls, settings, vibrate, complication
    var id: String { rawValue }
    var title: String {
        switch self {
        case .status: return tr("watch.page.status")
        case .radar: return tr("watch.page.radar")
        case .map: return tr("watch.page.map")
        case .heard: return tr("watch.page.heard")
        case .controls: return tr("watch.page.controls")
        case .settings: return tr("watch.page.settings")
        case .vibrate: return tr("watch.vibrate")
        case .complication: return tr("watch.complication")
        }
    }
    var text: String { let k = "help.watch." + rawValue; return tr(k) }
}

struct WatchHelpView: View {
    let topic: WatchHelpTopic
    var body: some View {
        ScrollView {
            Text(topic.text).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(topic.title)
    }
}

/// A "?" in the toolbar of a page.
struct HelpToolbar: ViewModifier {
    let topic: WatchHelpTopic
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { WatchHelpView(topic: topic) } label: { Image(systemName: "questionmark.circle") }
                    .accessibilityLabel(tr("watch.help"))
            }
        }
    }
}

extension View {
    func watchHelp(_ t: WatchHelpTopic) -> some View { modifier(HelpToolbar(topic: t)) }
}

struct WatchRootView: View {
    @State private var model = WatchModel.shared
    @Environment(\.scenePhase) private var phase
    var body: some View {
        NavigationStack {
            TabView(selection: $model.page) {
                StatusPage(model: model).watchHelp(.status).tag(0)
                RadarPage(model: model).watchHelp(.radar).tag(1)
                MapPage(model: model).watchHelp(.map).tag(WatchModel.mapPage)
                HeardPage(model: model).watchHelp(.heard).tag(3)
                ControlsPage(model: model).watchHelp(.controls).tag(4)
                SettingsPage(model: model).watchHelp(.settings).tag(5)
            }
            .tabViewStyle(.verticalPage)
        }
        .overlay(alignment: .bottom) {
            if let r = model.reply, !r.text.isEmpty {
                Text(r.text).font(.caption2).multilineTextAlignment(.center)
                    .padding(6).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(r.ok ? WTheme.ok : WTheme.warn)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
            }
        }
        .onChange(of: phase) { _, p in if p == .active { model.refresh() } }
        .onAppear { model.activate(); model.refresh() }
    }
}

// MARK: Status

struct StatusPage: View {
    let model: WatchModel
    var s: WatchState { model.state }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                headline
                if model.hasState || s.capturing {
                    HStack(spacing: 4) {
                        count(s.receptions, tr("home.receptions"))
                        count(s.hexCells, tr("home.hexCells"))
                        count(s.nodes, tr("home.nodes"))
                    }
                    if let f = s.fresh { Label("\(f) " + tr("home.fresh"), systemImage: "sparkles").font(.caption2).foregroundStyle(WTheme.ok) }
                    lights
                    if let n = s.lastNode { lastNode(n) }
                    if s.pending > 0 { Text(tr("watch.pending.fmt", s.pending)).font(.caption2).foregroundStyle(.secondary) }
                }
                if !model.phoneReachable { Label(tr("watch.noPhone"), systemImage: "iphone.slash").font(.caption2).foregroundStyle(WTheme.warn) }
                staleNote
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("HexHound")
    }

    /// While capture runs the iPhone sends at least every 10 s; an older state says so,
    /// so old numbers are never taken for live ones.
    private var staleNote: some View {
        TimelineView(.periodic(from: .now, by: 5)) { t in
            if let age = WatchSync.staleSeconds(s, now: t.date) {
                Label(tr("watch.stale.fmt", WatchTime.ago(age)), systemImage: "clock.badge.exclamationmark")
                    .font(.caption2).foregroundStyle(WTheme.warn)
            }
        }
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(stateText).font(.headline).foregroundStyle(s.capturing ? WTheme.ok : .secondary)
            if !s.companion.isEmpty { Text(s.companion).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            if let t = s.sessionStart, s.capturing {
                Text(t, style: .timer).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            if !model.hasState { Text(tr("watch.waiting")).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private var stateText: String {
        if s.demo { return tr("watch.demo") }
        if s.connecting { return tr("watch.connecting") }
        if s.capturing { return s.parked ? tr("watch.parked") : tr("watch.capturing") }
        return tr("watch.idle")
    }

    private func count(_ n: Int, _ label: String) -> some View {
        VStack(spacing: 0) {
            Text("\(n)").font(.system(.title3, design: .monospaced).weight(.bold)).foregroundStyle(WTheme.accent)
                .minimumScaleFactor(0.5).lineLimit(1)
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private var lights: some View {
        HStack(spacing: 8) {
            light("antenna.radiowaves.left.and.right", s.linkUp, tr("watch.chip.ble"))
            light("icloud.and.arrow.up", s.brokerUp, tr("watch.chip.mqtt"))
            light("location.fill", s.gpsOk, tr("watch.chip.gps"))
            if let b = s.battery {
                Label("\(b)%", systemImage: b < 20 ? "battery.25" : "battery.75").font(.caption2)
                    .foregroundStyle(b < 20 ? WTheme.bad : .secondary)
                    .accessibilityLabel(tr("watch.battery") + " \(b)%")
            }
        }
        .opacity(s.capturing ? 1 : 0.4)
    }

    private func light(_ icon: String, _ on: Bool, _ label: String) -> some View {
        Image(systemName: icon).font(.caption2).foregroundStyle(on ? WTheme.ok : WTheme.bad)
            .accessibilityLabel(label + ": " + (on ? tr("common.on") : tr("common.off")))
    }

    private func lastNode(_ n: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(WTheme.snr(s.lastSnr)).frame(width: 7, height: 7)
            Text(n).font(.caption2).lineLimit(1)
            Spacer(minLength: 2)
            Text(WTheme.snrText(s.lastSnr)).font(.caption2.monospacedDigit()).foregroundStyle(WTheme.snr(s.lastSnr))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tr("watch.lastNode") + ": " + n)
    }
}

// MARK: Radar

struct RadarPage: View {
    let model: WatchModel
    @AppStorage("watch.headingUp") private var headingUp = false
    @AppStorage("watch.sweep") private var sweep = true
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = model.state
        let animate = sweep && s.capturing && !dimmed && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !animate)) { t in
            WatchRadar(state: s, heading: headingUp ? s.heading : nil,
                       sweep: animate ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) / 4 : nil)
        }
        .padding(2)
        .opacity(dimmed ? 0.6 : 1)
        .navigationTitle(tr("watch.page.radar"))
        .accessibilityLabel(tr("watch.page.radar") + ": \(s.blips.count) " + tr("home.nodes"))
    }
}

struct WatchRadar: View {
    let state: WatchState
    let heading: Double?
    /// Sweep position, a fraction of a turn; nil = no sweep.
    let sweep: Double?
    private static let placedR = 0.78
    private static let bandR = 0.9

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let R = side / 2
            // rings: 3 placed rings and the dashed band for unplaced nodes
            for f in [0.33, 0.66, 1.0] {
                let r = R * Self.placedR * f
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(WTheme.accent.opacity(0.25)), lineWidth: 1)
            }
            let br = R * Self.bandR
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - br, y: c.y - br, width: 2 * br, height: 2 * br)),
                       with: .color(WTheme.dim.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            // north marker
            let nAngle = (heading.map { -$0 / 360 } ?? 0) * 2 * .pi
            let np = CGPoint(x: c.x + sin(nAngle) * (R - 5), y: c.y - cos(nAngle) * (R - 5))
            ctx.draw(Text("N").font(.system(size: 9, weight: .bold)).foregroundStyle(WTheme.bad), at: np)
            // the sweep
            if let sw = sweep {
                let a = sw * 2 * .pi
                var p = Path()
                p.move(to: c)
                p.addArc(center: c, radius: R * Self.placedR, startAngle: .radians(a - .pi / 2 - 0.6), endAngle: .radians(a - .pi / 2), clockwise: false)
                p.closeSubpath()
                ctx.fill(p, with: .color(WTheme.accent.opacity(0.18)))
            }
            // nodes
            for (i, b) in state.blips.enumerated() {
                let frac: Double, ang: Double
                if let r = b.radius, let a = b.angle(heading: heading) {
                    frac = r * Self.placedR; ang = a
                } else {
                    frac = Self.bandR; ang = Self.bandSpot(b.id, i)
                }
                let rad = ang * 2 * .pi
                let p = CGPoint(x: c.x + sin(rad) * R * frac, y: c.y - cos(rad) * R * frac)
                let d = 4 + min(5, Double(b.count).squareRoot())
                let rect = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
                if b.radius == nil {
                    ctx.stroke(Path(ellipseIn: rect), with: .color(WTheme.snr(b.snr)), lineWidth: 1.5)
                } else {
                    ctx.fill(Path(ellipseIn: rect), with: .color(WTheme.snr(b.snr)))
                }
                if b.fresh {
                    ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -3, dy: -3)), with: .color(WTheme.ok), lineWidth: 1)
                }
            }
            // centre: the phone
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(.white))
            if let r = state.rangeM {
                ctx.draw(Text(RadarGeo.formatDistance(r)).font(.system(size: 9)).foregroundStyle(.secondary),
                         at: CGPoint(x: c.x, y: c.y + R * Self.placedR + 6))
            }
        }
    }

    /// A fixed place on the band per node (it means nothing, it only must not jump).
    static func bandSpot(_ id: String, _ i: Int) -> Double {
        var h: UInt32 = 2166136261
        for u in id.utf8 { h = (h ^ UInt32(u)) &* 16777619 }
        return Double(h % 360) / 360
    }
}

// MARK: Heard

struct HeardPage: View {
    let model: WatchModel

    var body: some View {
        let blips = model.state.blips
        List {
            if blips.isEmpty {
                Text(tr("watch.heard.none")).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(blips) { b in
                Button { model.showOnMap(b) } label: { row(b) }
                    .disabled(b.position == nil)
                    .accessibilityHint(b.position == nil ? tr("watch.noPosition") : tr("watch.showOnMap"))
            }
        }
        .navigationTitle(tr("watch.page.heard"))
    }

    private func row(_ b: WatchBlip) -> some View {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Circle().fill(WTheme.snr(b.snr)).frame(width: 7, height: 7)
                        Text(b.name).font(.footnote.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        if b.position != nil { Image(systemName: "map").font(.caption2).foregroundStyle(WTheme.accent) }
                    }
                    HStack(spacing: 6) {
                        Text(WTheme.snrText(b.snr)).foregroundStyle(WTheme.snr(b.snr))
                        Text("×\(b.count)")
                        if let d = b.distanceM { Text(RadarGeo.formatDistance(d)) }
                        Spacer(minLength: 0)
                        Text(ago(b))
                    }
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .opacity(b.position == nil ? 0.75 : 1)
    }

    /// Seconds ago when sent, plus the time since (the phone does not resend just for that).
    private func ago(_ b: WatchBlip) -> String {
        WatchTime.ago(b.secondsAgo + max(0, Int(Date().timeIntervalSince(model.state.sentAt))))
    }
}

enum WatchTime {
    static func ago(_ s: Int) -> String {
        if s < 60 { return tr("watch.ago.s.fmt", s) }
        if s < 3600 { return tr("watch.ago.m.fmt", s / 60) }
        return tr("watch.ago.h.fmt", s / 3600)
    }
}

// MARK: Controls

struct ControlsPage: View {
    let model: WatchModel

    var body: some View {
        let s = model.state
        ScrollView {
            VStack(spacing: 8) {
                if s.capturing {
                    Button(role: .destructive) { model.send(.stop) } label: {
                        Label(tr("watch.stop"), systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .tint(WTheme.bad)
                    Button { model.send(s.driveMode ? .driveModeOff : .driveModeOn) } label: {
                        Label(s.driveMode ? tr("watch.driveModeOff") : tr("watch.driveModeOn"), systemImage: "car.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(s.demo)
                    Button { model.send(.push) } label: {
                        Label(tr("watch.push"), systemImage: "icloud.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .disabled(s.demo)
                } else {
                    Button { model.send(.start) } label: {
                        Label(s.connecting ? tr("watch.connecting") : tr("watch.start"), systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .tint(WTheme.ok)
                    .disabled(s.connecting)
                    if model.hasState && !s.canStart {
                        Text(tr("watch.pickFirst")).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                if model.busy { ProgressView() }
            }
        }
        .navigationTitle(tr("watch.page.controls"))
    }
}

// MARK: Settings

struct SettingsPage: View {
    @Bindable var model: WatchModel
    @AppStorage("watch.headingUp") private var headingUp = false
    @AppStorage("watch.sweep") private var sweep = true
    @AppStorage("watch.map3d") private var threeD = true
    @AppStorage("watch.mapLook") private var look = "standard"

    var body: some View {
        List {
            Section {
                Toggle(tr("watch.buzz.nodes"), isOn: $model.buzzNodes)
                Toggle(tr("watch.buzz.firstEver"), isOn: $model.buzzFirstEver)
                Toggle(tr("watch.buzz.cells"), isOn: $model.buzzCells)
                Toggle(tr("watch.buzz.link"), isOn: $model.buzzLink)
                NavigationLink { WatchHelpView(topic: .vibrate) } label: { Label(tr("watch.help"), systemImage: "questionmark.circle") }
            } header: { Text(tr("watch.vibrate")) }
            Section {
                Toggle(tr("watch.headingUp"), isOn: $headingUp)
                Toggle(tr("watch.sweep"), isOn: $sweep)
            } header: { Text(tr("watch.page.radar")) }
            Section {
                Toggle(tr("watch.map3d"), isOn: $threeD)
                Picker(tr("watch.mapLook"), selection: $look) {
                    Text(tr("watch.look.standard")).tag("standard")
                    Text(tr("watch.look.imagery")).tag("imagery")
                    Text(tr("watch.look.hybrid")).tag("hybrid")
                }
                NavigationLink { WatchHelpView(topic: .map) } label: { Label(tr("watch.help"), systemImage: "questionmark.circle") }
            } header: { Text(tr("watch.page.map")) }
            Section {
                NavigationLink { WatchHelpView(topic: .complication) } label: { Label(tr("watch.complication"), systemImage: "applewatch.watchface") }
            }
        }
        .navigationTitle(tr("watch.page.settings"))
    }
}
