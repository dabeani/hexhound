// Home: the live monitor (index.html #view-home) — session counters, status strip,
// last reception with its SNR meter, the warning chips, recently heard nodes and the
// last declared scopes.
import HexHoundKit
import SwiftUI

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 6) {
                    Rectangle().fill(Theme.accent).frame(width: 3, height: 11)
                    Text(title).font(.caption2.weight(.semibold)).kerning(1.5).textCase(.uppercase)
                }
                .foregroundStyle(Theme.accent)
                .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .radarPanel()
    }
}

/// A status line: a coloured bar at the left edge on a faint wash of the same colour.
struct Chip: View {
    let text: String
    let fg: Color
    var action: (() -> Void)?

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .padding(.leading, 4)
            .background(fg.opacity(0.08))
            .overlay(alignment: .leading) { Rectangle().fill(fg).frame(width: 3) }
            .overlay(Rectangle().stroke(fg.opacity(0.35), lineWidth: 1))
            .onTapGesture { action?() }
            .accessibilityAddTraits(action == nil ? .isStaticText : .isButton)
    }
}

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmStop = false
    @State private var showDetails = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    cockpit
                    countersCard
                    if model.connected {
                        DeviceCard()
                        WhoHearsMeCard()
                    }
                    if let line = model.lastHeardLine { lastHeardCard(line) }
                    messageChips
                    if showDetails { detailChips }
                    recentCard
                    if !model.regionRows.isEmpty { regionsCard }
                    NavigationLink { HistoryView() } label: {
                        HStack {
                            Label(tr("hist.title"), systemImage: "clock.arrow.circlepath")
                            Spacer()
                            Text("\(model.driveSummaries.count)").foregroundStyle(Theme.muted)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.muted)
                        }
                        .radarPanel()
                    }
                    .buttonStyle(.plain)
                }
                .padding()
                .frame(maxWidth: 720) // readable on iPad
                .frame(maxWidth: .infinity)
            }
            .background(Theme.bg)
            .navigationTitle("HEXHOUND")
            .navigationDestination(isPresented: $model.showHistory) { HistoryView() }
            .confirmationDialog(tr("home.stopConfirm.title"), isPresented: $confirmStop, titleVisibility: .visible) {
                Button(tr("home.stopConfirm.button"), role: .destructive) { Task { await model.stopCapture() } }
            } message: {
                Text(tr("home.stopConfirm.msg"))
            }
        }
    }

    private var countersCard: some View {
        Card {
            HStack {
                stat(model.cNodes, tr("home.nodes"))
                stat(model.cHex, tr("home.hexCells"))
                stat(model.cRx, tr("home.receptions"))
                if let f = model.cFresh { stat(f, tr("home.fresh")) }
                if model.fullRfLogInfo { stat(model.cRfLog, tr("home.rfLog")) }
            }
            // One line when it fits, stacked at large text sizes instead of shrunk unreadable.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(model.gpsText); Text("·")
                    Text(tr("strip.pending.fmt", model.pendingCount)); Text("·")
                    uploadState; Text("·")
                    Text(model.rateText)
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.gpsText)
                    Text(tr("strip.pending.fmt", model.pendingCount))
                    uploadState
                    Text(model.rateText)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.muted)
            .accessibilityElement(children: .combine)
        }
    }

    private var uploadState: some View {
        HStack(spacing: 4) {
            Rectangle().fill(dotColor).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(model.uploadText)
        }
    }

    private var dotColor: Color {
        switch model.uploadDot {
        case .idle: return Theme.muted
        case .ok: return Theme.ok
        case .reconnecting: return Theme.amber
        case .down: return Theme.red
        }
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.title2.weight(.bold).monospacedDigit()).foregroundStyle(Theme.accent)
                .shadow(color: Theme.accent.opacity(0.6), radius: 6)
            Text(label).font(.caption2).foregroundStyle(Theme.muted).textCase(.uppercase).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func lastHeardCard(_ line: String) -> some View {
        Card(title: tr("home.lastReception")) {
            Text(line).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.accent.opacity(0.08))
                    Rectangle().fill(Theme.snr(model.snrValue)).frame(width: g.size.width * model.snrBarPct / 100)
                    // Tick marks every 5 % over the bar, so it reads like a scope's scale.
                    HStack(spacing: 0) {
                        ForEach(0..<20, id: \.self) { _ in
                            Spacer(minLength: 0)
                            Rectangle().fill(Color.black).frame(width: 2)
                        }
                    }
                    Rectangle().fill(Theme.accent).frame(width: 2).offset(x: max(0, g.size.width * model.snrPeakPct / 100 - 1))
                }
            }
            .frame(height: 12)
            .animation(.easeOut(duration: 0.25), value: model.snrBarPct)
            .accessibilityHidden(true)   // the dB value below says the same
            if let s = model.snrValue {
                Text(String(format: "%.1f dB", s)).font(.caption.monospacedDigit()).foregroundStyle(Theme.snr(s))
            }
        }
    }

    // MARK: Cockpit

    /// The status line, the radar and the one big button that always says the next step.
    private var cockpit: some View {
        VStack(spacing: 12) {
            statusLine
            RadarScope(active: (model.connected || model.demoRunning) && !model.showDriveMode, blips: model.recent,
                       centerText: model.demoLook ? tr("radar.demo")
                           : model.connected || model.showcase ? (model.pauseChip ? tr("radar.parked") : tr("radar.listening")) : "",
                       positions: model.radarPositions, me: model.radarMe,
                       heading: model.radarHeadingUp ? model.radarHeading : nil, track: model.radarHeading,
                       headingUp: $model.radarHeadingUp,
                       onDriveMode: model.connected || model.demoRunning ? { model.showDriveMode = true } : nil,
                       maxSide: 300, label: { model.nodeLabel($0.key) }, mapBehind: model.radarMap && !model.showDriveMode)
                .padding(.horizontal, 8)
            if model.demoLook {
                Button { model.stopDemoDrive() } label: {
                    Label(tr("demo.stop"), systemImage: "stop.fill").font(.title3.weight(.bold))
                }
                .buttonStyle(RadarButtonStyle(color: Theme.blue))
            } else {
                bigButton
                nextLine
                if model.cockpitStep == .connect || model.cockpitStep == .setUp {
                    Button { model.startDemoDrive() } label: {
                        Label(tr("demo.try"), systemImage: "sparkles").font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .tint(Theme.blue)
                }
            }
        }
        .radarPanel()
    }

    @ViewBuilder private var statusLine: some View {
        if model.demoLook {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                Text(tr("st.demo")).font(.footnote.weight(.semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.blue)
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(Theme.blue.opacity(0.08))
            .overlay(alignment: .leading) { Rectangle().fill(Theme.blue).frame(width: 3) }
        } else {
            liveStatusLine
        }
    }

    private var liveStatusLine: some View {
        let st = model.cockpitStatus
        let (icon, color, text): (String, Color, String) = {
            switch st {
            case .idle: return ("moon.zzz", Theme.muted, tr("st.idle"))
            case .linkDown: return ("antenna.radiowaves.left.and.right.slash", Theme.red, tr("st.linkDown"))
            case .noGPS: return ("location.slash", Theme.red, tr("st.noGPS"))
            case .uploadDown(let n): return ("icloud.slash", Theme.red, tr("st.uploadDown.fmt", n))
            case .reconnecting(let n): return ("arrow.triangle.2.circlepath", Theme.amber, tr("st.reconnecting.fmt", n))
            case .parked: return ("parkingsign.circle", Theme.amber, tr("st.parked"))
            case .allGood(let n): return ("checkmark.seal", Theme.ok, n > 0 ? tr("st.allGoodPending.fmt", n) : tr("st.allGood"))
            case .loginNeeded: return ("person.crop.circle.badge.exclamationmark", Theme.amber, tr("st.loginNeeded"))
            case .held(let n): return ("lock.icloud", Theme.amber, tr("st.held.fmt", n))
            }
        }()
        let toAccount = st == .loginNeeded || { if case .held = st { return true } else { return false } }()
        let hasDetails = detailCount > 0 && !toAccount
        return Button {
            if toAccount { model.openAccountLogin(); return }
            if hasDetails { withAnimation(.easeInOut(duration: 0.2)) { showDetails.toggle() } }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).symbolRenderingMode(.hierarchical)
                Text(text).font(.footnote.weight(.semibold)).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if toAccount {
                    Image(systemName: "chevron.right").font(.caption)
                } else if hasDetails {
                    Image(systemName: showDetails ? "chevron.up" : "chevron.down").font(.caption)
                }
            }
            .foregroundStyle(color)
            .padding(.vertical, 8).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.08))
            .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        }
        .buttonStyle(.plain)
        .accessibilityHint(toAccount ? tr("st.loginHint") : hasDetails ? tr("st.detailsHint") : "")
    }

    private var bigButton: some View {
        let step = model.cockpitStep
        let (icon, title, sub, color): (String, String, String, Color) = {
            switch step {
            case .setUp:
                if model.mappingOff { return ("icloud.slash", tr("ck.mappingOff"), tr("ck.mappingOff.sub"), Theme.amber) }
                return ("wand.and.stars", tr("ck.setUp"), tr("ck.setUp.sub"), Theme.accent)
            case .connect:
                let sub = model.cockpitKnowsCompanion && !model.companionName.isEmpty
                    ? tr("ck.connect.known.fmt", model.companionName) : tr("ck.connect.sub")
                return ("play.fill", tr("ck.connect"), sub, Theme.accent)
            case .connecting: return ("antenna.radiowaves.left.and.right", tr("ck.connecting"), model.statusLine, Theme.amber)
            case .driving: return ("stop.fill", tr("ck.stop"), tr("ck.stop.sub"), Theme.red)
            }
        }()
        return Button {
            nodeHaptic.impactOccurred()
            if step == .driving { confirmStop = true } else { model.cockpitTapped() }
        } label: {
            VStack(spacing: 3) {
                HStack(spacing: 10) {
                    if step == .connecting { ProgressView().tint(color) } else { Image(systemName: icon) }
                    Text(title)
                }
                .font(.title3.weight(.bold))
                if !sub.isEmpty {
                    Text(sub).font(.caption2).textCase(nil).kerning(0).opacity(0.8).lineLimit(1)
                }
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(RadarButtonStyle(color: color))
        .disabled(step == .connecting)
    }

    /// The one thing to do now, in plain words, under the big button.
    private var nextLine: some View {
        let n = Cockpit.next(step: model.cockpitStep, mappingOff: model.mappingOff,
                             knowsCompanion: model.cockpitKnowsCompanion && !model.companionName.isEmpty,
                             receptions: model.cRx, status: model.cockpitStatus)
        let (icon, text): (String, String) = {
            switch n {
            case .setUp: return ("list.number", tr("next.setUp"))
            case .addBroker: return ("icloud.slash", tr("next.addBroker"))
            case .connect: return ("power", tr("next.connect"))
            case .connectKnown: return ("power", tr("next.connectKnown.fmt", model.companionName))
            case .connecting: return ("antenna.radiowaves.left.and.right", tr("next.connecting"))
            case .listen: return ("ear", tr("next.listen"))
            case .mapping(let r): return ("checkmark.circle", tr("next.mapping.fmt", r))
            case .parked: return ("parkingsign.circle", tr("next.parked"))
            case .fix: return ("exclamationmark.triangle", tr("next.fix"))
            }
        }()
        return Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon).foregroundStyle(Theme.accent)
        }
        .font(.footnote)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// How many detail chips the status line hides.
    private var detailCount: Int {
        var n = 0
        if model.pendingCount > 0 && (!model.connected || model.uploadDot != .ok) { n += 1 }
        if model.pauseChip { n += 1 }
        if model.uplinkChip != nil { n += 1 }
        return n
    }

    /// The details behind the status line: queue, parked, uplink problem.
    @ViewBuilder private var detailChips: some View {
        // Receptions waiting for upload, while they cannot go out: in a session with
        // CoreScope unreachable, or after the session (they go with the next connect).
        if model.pendingCount > 0 && (!model.connected || model.uploadDot != .ok) {
            Chip(text: model.connected ? tr("chip.queued.fmt", model.pendingCount) : tr("chip.queuedNext.fmt", model.pendingCount),
                 fg: Theme.blue)
        }
        if model.pauseChip {
            Chip(text: tr("chip.paused"), fg: Theme.amber)
        }
        if let u = model.uplinkChip {
            Chip(text: u, fg: Theme.red)
        }
    }

    /// Messages that stay visible until dismissed (tap): info, background, direct message.
    @ViewBuilder private var messageChips: some View {
        if let i = model.infoChip {
            Chip(text: i, fg: Theme.amber) { model.infoChip = nil }
        }
        if let b = model.bgChip {
            Chip(text: b, fg: Theme.amber) { model.bgChip = nil }
        }
        if let m = model.msgChip {
            Chip(text: m, fg: Theme.blue) { model.dismissMsgChip() }
        }
    }

    private var recentCard: some View {
        Card(title: tr("home.recent")) {
            if model.recent.isEmpty {
                Text(model.connected ? tr("home.empty.driving") : tr("home.empty.idle")).font(.footnote).foregroundStyle(Theme.muted)
            }
            ForEach(model.recent, id: \.key) { e in
                HStack(spacing: 8) {
                    Rectangle().fill(Theme.snr(e.snr)).frame(width: 7, height: 7)
                    if let n = e.name, !n.isEmpty { Text(n).lineLimit(1) }
                    else { Text(e.key).font(.callout.monospaced()).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle) }
                    Spacer()
                    Text(e.snr.map { String(format: "%.1f dB", $0) } ?? tr("home.noSignal")).font(.callout.monospacedDigit()).foregroundStyle(Theme.snr(e.snr))
                    Text("×\(e.count)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).frame(minWidth: 32, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var regionsCard: some View {
        Card(title: tr("home.regions")) {
            ForEach(model.regionRows, id: \.target) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name.isEmpty ? String(r.target.prefix(12)) + "…" : r.name)
                        .font(r.name.isEmpty ? .callout.monospaced() : .callout.weight(.semibold))
                    HStack(spacing: 6) {
                        // '*' is not a region name: it declares that plain unscoped floods are forwarded.
                        Text(r.declaresNothing ? tr("home.declaresNothing") : r.regions.joined(separator: ", "))
                            .foregroundStyle(r.declaresNothing ? Theme.muted : .primary)
                        if r.unscoped { Text(tr("home.unscoped")).font(.caption).foregroundStyle(Theme.ok) }
                    }
                    .font(.footnote)
                    if r.truncated { Text(tr("home.truncated")).font(.caption).foregroundStyle(Theme.amber) }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// A full-width outlined button: coloured outline and text on black, filled faintly when pressed.
struct RadarButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, color: color)
    }

    private struct Face: View {
        let configuration: Configuration
        let color: Color
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let c = enabled ? color : Theme.muted.opacity(0.5)
            configuration.label
                .font(.callout.weight(.semibold))
                .textCase(.uppercase)
                .kerning(1)
                .foregroundStyle(c)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(c.opacity(configuration.isPressed ? 0.25 : 0.06))
                .overlay(Rectangle().stroke(c, lineWidth: 1))
                .overlay(CornerTicks(len: 8).stroke(c, lineWidth: 3))
                .contentShape(Rectangle())
        }
    }
}
