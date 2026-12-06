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
            if let title { Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).textCase(.uppercase) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Chip: View {
    let text: String
    let fg: Color
    let bg: Color
    var action: (() -> Void)?

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(bg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(fg.opacity(0.35)))
            .onTapGesture { action?() }
            .accessibilityAddTraits(action == nil ? .isStaticText : .isButton)
    }
}

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmStop = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    countersCard
                    if model.connected {
                        DeviceCard()
                        WhoHearsMeCard()
                    }
                    if let line = model.lastHeardLine { lastHeardCard(line) }
                    chips
                    recentCard
                    if !model.regionRows.isEmpty { regionsCard }
                    NavigationLink { HistoryView() } label: {
                        HStack {
                            Label(tr("hist.title"), systemImage: "clock.arrow.circlepath")
                            Spacer()
                            Text("\(model.driveSummaries.count)").foregroundStyle(Theme.muted)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.muted)
                        }
                        .padding(12)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    if model.connected {
                        Button(role: .destructive) { confirmStop = true } label: {
                            Label(tr("home.stop"), systemImage: "stop.circle").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.large)
                    } else {
                        Button { model.tab = .settings } label: {
                            Label(tr("home.connectHint"), systemImage: "antenna.radiowaves.left.and.right").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }
                .padding()
                .frame(maxWidth: 720) // readable on iPad
                .frame(maxWidth: .infinity)
            }
            .background(Theme.bg)
            .navigationTitle("HexHound")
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
            Circle().fill(dotColor).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(model.uploadText)
        }
    }

    private var dotColor: Color {
        switch model.uploadDot {
        case .idle: return Theme.muted
        case .ok: return Theme.green
        case .reconnecting: return Theme.amber
        case .down: return Color(red: 0.906, green: 0.298, blue: 0.235)
        }
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.title2.weight(.bold).monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func lastHeardCard(_ line: String) -> some View {
        Card(title: tr("home.lastReception")) {
            Text(line).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(Theme.snr(model.snrValue)).frame(width: g.size.width * model.snrBarPct / 100)
                    Rectangle().fill(.white).frame(width: 2).offset(x: max(0, g.size.width * model.snrPeakPct / 100 - 1))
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

    @ViewBuilder private var chips: some View {
        // Receptions waiting for upload, while they cannot go out: in a session with
        // CoreScope unreachable, or after the session (they go with the next connect).
        if model.pendingCount > 0 && (!model.connected || model.uploadDot != .ok) {
            Chip(text: model.connected ? tr("chip.queued.fmt", model.pendingCount) : tr("chip.queuedNext.fmt", model.pendingCount),
                 fg: Theme.blue, bg: Color(red: 0.063, green: 0.157, blue: 0.227))
        }
        if model.pauseChip {
            Chip(text: tr("chip.paused"), fg: Theme.amber, bg: Color(red: 0.227, green: 0.18, blue: 0.063))
        }
        if let u = model.uplinkChip {
            Chip(text: u, fg: Color(red: 1, green: 0.541, blue: 0.502), bg: Color(red: 0.227, green: 0.078, blue: 0.078))
        }
        if let i = model.infoChip {
            Chip(text: i, fg: Theme.amber, bg: Color(red: 0.227, green: 0.18, blue: 0.063)) { model.infoChip = nil }
        }
        if let b = model.bgChip {
            Chip(text: b, fg: Theme.amber, bg: Color(red: 0.227, green: 0.18, blue: 0.063)) { model.bgChip = nil }
        }
        if let m = model.msgChip {
            Chip(text: m, fg: Theme.blue, bg: Color(red: 0.063, green: 0.157, blue: 0.227)) { model.dismissMsgChip() }
        }
    }

    private var recentCard: some View {
        Card(title: tr("home.recent")) {
            if model.recent.isEmpty {
                Text(tr("home.nothingYet")).font(.footnote).foregroundStyle(Theme.muted)
            }
            ForEach(model.recent, id: \.key) { e in
                HStack(spacing: 8) {
                    Circle().fill(Theme.snr(e.snr)).frame(width: 8, height: 8)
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
                        if r.unscoped { Text(tr("home.unscoped")).font(.caption).foregroundStyle(Theme.green) }
                    }
                    .font(.footnote)
                    if r.truncated { Text(tr("home.truncated")).font(.caption).foregroundStyle(Theme.amber) }
                }
                .padding(.vertical, 2)
            }
        }
    }
}
