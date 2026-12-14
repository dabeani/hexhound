// The repeater coverage tool's screens (PredictionModel): the settings for a prediction,
// the panel on the map while one is shown, and the terrain profile between the repeater
// and a point. Opened from a node's sheet on the Map.
import HexHoundKit
import SwiftUI

/// The node sheet's part: predict this node's coverage, or the profile from it to you.
struct PredictSection: View {
    let node: MeshNode
    let me: LatLon?
    @ObservedObject var predict: PredictionModel
    let close: () -> Void

    var site: PredictionModel.Site { .init(name: node.name.isEmpty ? node.hash : node.name, pubkey: node.pubkey, position: node.position) }

    var body: some View {
        Section {
            NavigationLink {
                PredictSetupView(site: site, predict: predict, start: { predict.predict(site); close() })
            } label: {
                Label(tr("pred.run"), systemImage: "dot.radiowaves.up.forward")
            }
            if let me, RadarGeo.valid(me) {
                NavigationLink {
                    TerrainProfileView(predict: predict, embedded: true)
                        .onAppear { predict.profile(from: site, to: me) }
                        .onDisappear { predict.profileClosed() }
                } label: {
                    Label(tr("pred.profileToMe"), systemImage: "mountain.2")
                }
            }
        } header: {
            HelpHeader(tr("pred.title"), [.predict, .predProfile])
        } footer: {
            Text(tr("pred.footer"))
        }
    }
}

/// The settings of a prediction: the repeater's antenna height (kept for this repeater),
/// the defaults for all (gain 2 dBi, 22 dBm, …) and the radio from the companion.
struct PredictSetupView: View {
    let site: PredictionModel.Site
    @ObservedObject var predict: PredictionModel
    let start: () -> Void
    @State private var height = 10.0

    private var radio: RadioSetup {
        var r = predict.setupFor(site)
        r.txHeightM = height
        return r
    }

    var body: some View {
        Form {
            Section {
                stepper(tr("pred.txHeight"), $height, 0.5...500, 1, "%.1f m")
            } header: {
                HelpHeader(site.name, .predRadio)
            } footer: {
                Text(tr("pred.txHeight.footer"))
            }
            Section(tr("pred.antennas")) {
                stepper(tr("pred.txGain"), $predict.setup.txGainDbi, -10...20, 0.5, "%.1f dBi")
                stepper(tr("pred.txPower"), $predict.setup.txDbm, 0...36, 1, "%.0f dBm")
                stepper(tr("pred.cable"), $predict.setup.cableLossDb, 0...20, 0.5, "%.1f dB")
                stepper(tr("pred.rxHeight"), $predict.setup.rxHeightM, 0.5...100, 0.5, "%.1f m")
                stepper(tr("pred.rxGain"), $predict.setup.rxGainDbi, -10...20, 0.5, "%.1f dBi")
                stepper(tr("pred.maxRange"), $predict.setup.maxRangeKm, 5...150, 5, "%.0f km")
                Button(tr("pred.defaults")) {
                    let keep = predict.setup.maxRangeKm
                    predict.setup = .defaults
                    predict.setup.maxRangeKm = keep
                    height = RadioSetup.defaults.txHeightM
                }
            }
            Section {
                LabeledContent(tr("pred.radio"), value: radio.radioText).font(.callout.monospacedDigit())
                LabeledContent(tr("pred.sensitivity"), value: String(format: "%.1f dBm", LinkBudget.sensitivityDbm(radio)))
                LabeledContent(tr("pred.budget"), value: String(format: "%.1f dB", LinkBudget.budgetDb(radio)))
                LabeledContent(tr("pred.flatRange"), value: RadarGeo.formatDistance(LinkBudget.flatRangeM(radio)))
            } footer: {
                Text(predict.radioFromCompanion ? tr("pred.radio.companion") : tr("pred.radio.default"))
            }
            Section {
                Button {
                    predict.setAntennaHeight(height, for: site)
                    start()
                } label: {
                    Label(tr("pred.run"), systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle(tr("pred.title"))
        .onAppear { height = predict.antennaHeight(for: site) }
    }

    private func stepper(_ label: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double, _ fmt: String) -> some View {
        Stepper(value: v, in: range, step: step) {
            LabeledContent(label, value: String(format: fmt, v.wrappedValue)).monospacedDigit()
        }
    }
}

/// On the map while a prediction is shown: progress, the result, the legend, compare.
struct PredictPanel: View {
    @ObservedObject var predict: PredictionModel
    @State private var setupOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.up.forward").foregroundStyle(predict.dark() ? Color(red: 1, green: 0.3, blue: 0.3) : Color(red: 0.25, green: 0.55, blue: 1))
                Text(predict.site?.name ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                HelpButton([.predict, .predProfile, .predCompare], title: tr("pred.title"))
                Button { setupOpen = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel(tr("pred.settings"))
                Button { predict.clear() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                    .accessibilityLabel(tr("pred.close"))
            }
            switch predict.phase {
            case .loading(let d, let t):
                ProgressView(value: Double(d), total: Double(max(t, 1))) { Text(tr("pred.loading")).font(.caption) }
            case .computing(let p):
                ProgressView(value: p) { Text(tr("pred.computing")).font(.caption) }
            case .failed(let m):
                Text(m).font(.caption).foregroundStyle(Theme.red)
                Button(tr("page.retry")) { predict.rerun() }.font(.caption)
            case .done:
                if let r = predict.result { result(r) }
            case .idle:
                EmptyView()
            }
        }
        .padding(12)
        .background(Theme.card.opacity(0.94), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line, lineWidth: 1))
        .sheet(isPresented: $setupOpen) {
            if let s = predict.site {
                NavigationStack {
                    PredictSetupView(site: s, predict: predict, start: { setupOpen = false; predict.predict(s) })
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("common.close")) { setupOpen = false } } }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    @ViewBuilder private func result(_ r: CoveragePrediction) -> some View {
        // the same colour as on the map: strong full, weak lighter
        let c = predict.dark() ? Color(red: 1, green: 0.165, blue: 0.165) : Color(red: 0.082, green: 0.396, blue: 1)
        HStack(spacing: 10) {
            legend(c, 0.85, tr("pred.strong"), r.stats.strongPct)
            legend(c, 0.4, tr("pred.marginal"), r.stats.marginalPct)
        }
        Label(r.radio.radioText, systemImage: predict.radioFromCompanion ? "antenna.radiowaves.left.and.right" : "exclamationmark.triangle")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(predict.radioFromCompanion ? Theme.muted : Theme.amber)
            .accessibilityLabel(tr("pred.radio") + ": " + r.radio.radioText)
        if !predict.radioFromCompanion {
            Text(tr("pred.radio.default")).font(.caption2).foregroundStyle(Theme.amber)
        }
        Text(tr("pred.reach.fmt", RadarGeo.formatDistance(r.stats.farthestM), RadarGeo.formatDistance(r.radiusM)))
            .font(.caption2).foregroundStyle(Theme.muted)
        Toggle(isOn: $predict.compareOn) { Text(tr("pred.compare")).font(.caption.weight(.semibold)) }
            .toggleStyle(.switch).tint(Theme.accent)
        if let c = predict.comparison {
            HStack(spacing: 10) {
                count(Theme.accent, c.confirmed.count, tr("pred.cmp.confirmed"))
                count(Theme.amber, c.surprise.count, tr("pred.cmp.surprise"))
                count(Theme.ok, c.targets.count, tr("pred.cmp.targets"))
            }
            if let t = predict.nextTarget {
                Label(tr("pred.next.fmt", RadarGeo.formatDistance(t.distanceM), RadarGeo.compass(t.bearing)), systemImage: "location.north.line")
                    .font(.caption2).foregroundStyle(Theme.ok)
            }
        } else {
            Text(tr("pred.tapHint")).font(.caption2).foregroundStyle(Theme.muted)
        }
    }

    private func legend(_ c: Color, _ opacity: Double, _ label: String, _ pct: Double) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c.opacity(opacity)).frame(width: 10, height: 10)
            Text(label + " " + String(format: "%.0f%%", pct)).font(.caption2).monospacedDigit()
        }
    }

    private func count(_ c: Color, _ n: Int, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text("\(n)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(c)
            Text(label).font(.caption2).foregroundStyle(Theme.muted)
        }
    }
}

/// The ground between the repeater and a point, the straight line, the radio's Fresnel
/// zone and what the link should manage.
struct TerrainProfileView: View {
    @ObservedObject var predict: PredictionModel
    /// Inside a navigation stack already (the node sheet), so no close button of its own.
    var embedded = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let content = List {
            if let p = predict.profile {
                Section {
                    ProfileChart(profile: p)
                        .frame(height: 190)
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                } footer: {
                    Text(tr("pred.chart.footer"))
                }
                Section {
                    let l = p.link
                    LabeledContent(tr("pred.verdict")) {
                        Text(gradeText(l.grade)).foregroundStyle(gradeColor(l.grade)).bold()
                    }
                    LabeledContent(tr("node.distance"), value: RadarGeo.formatDistance(l.distanceM))
                    LabeledContent(tr("pred.los"), value: l.lineOfSight ? tr("common.yes") : tr("common.no"))
                    LabeledContent(tr("pred.fresnel"), value: String(format: "%.0f %%", max(-999, min(100, l.fresnelClearance * 100))))
                    if let o = l.obstacleAtM {
                        LabeledContent(tr("pred.obstacle"), value: RadarGeo.formatDistance(o) + String(format: " · %.0f dB", l.diffractionDb))
                    }
                    LabeledContent(tr("pred.pathLoss"), value: String(format: "%.1f dB", l.pathLossDb))
                    LabeledContent(tr("pred.rssi"), value: String(format: "%.0f dBm · SNR %.1f dB", l.rssiDbm, l.snrDb))
                    LabeledContent(tr("pred.margin"), value: String(format: "%+.1f dB", l.marginDb))
                } header: {
                    HelpHeader(tr("pred.profile"), .predProfile)
                }
            } else if predict.profileBusy {
                HStack { ProgressView(); Text(tr("pred.loading")).foregroundStyle(Theme.muted) }
            } else if let e = predict.profileError {
                Text(e).foregroundStyle(Theme.red)
            }
        }
        .radarList()
        .navigationTitle(tr("pred.profile"))
        .navigationBarTitleDisplayMode(.inline)
        if embedded {
            content
        } else {
            NavigationStack {
                content.toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("common.close")) { dismiss() } } }
            }
        }
    }

    private func gradeColor(_ g: LinkResult.Grade) -> Color {
        switch g { case .strong: return Theme.ok; case .marginal: return Theme.amber; case .none: return Theme.red }
    }
}

/// The profile drawn: ground filled, the line between the antennas, the Fresnel zone as a
/// band around it, the worst obstacle marked. Heights exaggerated to fit.
struct ProfileChart: View {
    let profile: TerrainProfile

    var body: some View {
        Canvas { ctx, size in
            let s = profile.samples
            guard let last = s.last, last.distanceM > 0 else { return }
            let D = last.distanceM, r = profile.radio
            let htx = s[0].groundM + r.txHeightM, hrx = last.groundM + r.rxHeightM
            let twoKR = 2 * LinkBudget.kFactor * LinkBudget.earthRadiusM
            // the ground as the radio sees it: raised in the middle by the earth's curve
            let ground = s.map { $0.groundM + $0.distanceM * (D - $0.distanceM) / twoKR }
            func fres(_ d: Double) -> Double { LinkBudget.fresnelRadiusM(d1: d, d2: D - d, wavelengthM: r.wavelengthM) }
            func line(_ d: Double) -> Double { htx + (hrx - htx) * d / D }
            let lo = (ground.min() ?? 0) - 10
            let hi = max(ground.max() ?? 0, htx, hrx, s.map { line($0.distanceM) + fres($0.distanceM) }.max() ?? 0) + 15
            let left: CGFloat = 4, bottom: CGFloat = 16
            let w = size.width - 2 * left, h = size.height - bottom - 4
            func pt(_ d: Double, _ e: Double) -> CGPoint {
                CGPoint(x: left + w * d / D, y: 4 + h * (1 - (e - lo) / max(1, hi - lo)))
            }
            // Fresnel zone
            var zone = Path()
            zone.move(to: pt(0, line(0)))
            for x in s { zone.addLine(to: pt(x.distanceM, line(x.distanceM) + fres(x.distanceM))) }
            for x in s.reversed() { zone.addLine(to: pt(x.distanceM, line(x.distanceM) - fres(x.distanceM))) }
            zone.closeSubpath()
            ctx.fill(zone, with: .color(Theme.accent.opacity(0.15)))
            // ground
            var g = Path()
            g.move(to: pt(0, lo))
            for (i, x) in s.enumerated() { g.addLine(to: pt(x.distanceM, ground[i])) }
            g.addLine(to: pt(D, lo))
            g.closeSubpath()
            ctx.fill(g, with: .linearGradient(Gradient(colors: [Color(red: 0.35, green: 0.30, blue: 0.22), Color(red: 0.16, green: 0.13, blue: 0.10)]),
                                              startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
            var top = Path()
            for (i, x) in s.enumerated() { i == 0 ? top.move(to: pt(x.distanceM, ground[i])) : top.addLine(to: pt(x.distanceM, ground[i])) }
            ctx.stroke(top, with: .color(Color(red: 0.75, green: 0.65, blue: 0.45)), lineWidth: 1.2)
            // antennas and the line between them
            let a = pt(0, htx), b = pt(D, hrx)
            ctx.stroke(Path { $0.move(to: pt(0, s[0].groundM)); $0.addLine(to: a) }, with: .color(Theme.ok), lineWidth: 2)
            ctx.stroke(Path { $0.move(to: pt(D, last.groundM)); $0.addLine(to: b) }, with: .color(.white), lineWidth: 2)
            let col: Color = profile.link.grade == .strong ? Theme.ok : profile.link.grade == .marginal ? Theme.amber : Theme.red
            ctx.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(col),
                       style: StrokeStyle(lineWidth: 2, dash: profile.link.lineOfSight ? [] : [5, 4]))
            ctx.fill(Path(ellipseIn: CGRect(x: a.x - 4, y: a.y - 4, width: 8, height: 8)), with: .color(Theme.ok))
            ctx.fill(Path(ellipseIn: CGRect(x: b.x - 4, y: b.y - 4, width: 8, height: 8)), with: .color(.white))
            if let o = profile.link.obstacleAtM {
                let i = min(s.count - 1, max(0, Int((o / D * Double(s.count - 1)).rounded())))
                let p = pt(o, ground[i])
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(Theme.red))
            }
            // scale
            ctx.draw(Text("0").font(.caption2).foregroundColor(Theme.muted), at: CGPoint(x: left + 6, y: size.height - 7))
            ctx.draw(Text(RadarGeo.formatDistance(D)).font(.caption2).foregroundColor(Theme.muted),
                     at: CGPoint(x: size.width - 30, y: size.height - 7))
            ctx.draw(Text(String(format: "%.0f m", hi)).font(.caption2).foregroundColor(Theme.muted), at: CGPoint(x: size.width - 34, y: 10))
        }
        .accessibilityElement()
        .accessibilityLabel(tr("pred.profile"))
        .accessibilityValue(gradeText(profile.link.grade))
    }
}

func gradeText(_ g: LinkResult.Grade) -> String {
    switch g {
    case .strong: return tr("pred.grade.strong")
    case .marginal: return tr("pred.grade.marginal")
    case .none: return tr("pred.grade.none")
    }
}
