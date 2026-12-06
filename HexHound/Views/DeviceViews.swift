// Home's companion cards and the drive-end summary:
//   DeviceCard        the companion in plain words, one coloured dot per line
//   WhoHearsMeCard    the discover sweep's two-way results and a manual sweep
//   DriveSummarySheet what the drive just ended brought
import HexHoundKit
import SwiftUI

extension HealthLevel {
    var color: Color {
        switch self {
        case .good: return Theme.ok
        case .fair: return Theme.amber
        case .poor: return Theme.red
        case .unknown: return Theme.muted
        }
    }
}

private struct StatusLine: View {
    let level: HealthLevel
    let title: String
    let value: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Rectangle().fill(level.color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(title).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(value).font(.callout.weight(.semibold)).foregroundStyle(level == .unknown ? Theme.muted : .primary)
                if let d = detail { Text(d).font(.caption2).foregroundStyle(Theme.muted) }
            }
            .multilineTextAlignment(.trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct DeviceCard: View {
    @EnvironmentObject var model: AppModel

    private var d: DeviceStatus { model.device }

    var body: some View {
        Button { model.tab = .nerd } label: {
            Card(title: model.companionName.isEmpty ? tr("dev.title") : tr("dev.title") + " · " + model.companionName) {
                battery
                link
                channel
                firmware
                readiness
                if let u = d.uptimeS {
                    StatusLine(level: .unknown, title: tr("dev.uptime"), value: model.durText(Double(u)))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint(tr("dev.hint"))
    }

    @ViewBuilder private var battery: some View {
        if let b = d.battery {
            StatusLine(level: b.level, title: tr("dev.battery"),
                       value: b.external ? tr("dev.external") : "\(b.percent) %",
                       detail: String(format: "%.2f V", b.volts) + (b.level == .poor ? " · " + tr("dev.batteryCharge") : ""))
        } else {
            StatusLine(level: .unknown, title: tr("dev.battery"), value: d.updatedAt == nil ? tr("dev.reading") : "—")
        }
    }

    private var link: some View {
        let lvl = model.bleLinkUp() ? DeviceHealth.bleLink(rssi: d.rssi) : .poor
        let word = !model.bleLinkUp() ? tr("dev.link.down") : lvl == .good ? tr("dev.link.strong") : lvl == .fair ? tr("dev.link.ok")
            : lvl == .poor ? tr("dev.link.weak") : tr("dev.link.connected")
        var parts: [String] = []
        if let r = d.rssi, model.bleLinkUp() { parts.append("\(r) dBm") }
        if let since = d.linkUpSince, model.bleLinkUp() { parts.append(tr("dev.since.fmt", model.durText(Date().timeIntervalSince(since)))) }
        if d.reconnects > 0 { parts.append(tr("dev.drops.fmt", d.reconnects)) }
        return StatusLine(level: lvl, title: tr("dev.link"), value: word, detail: parts.isEmpty ? nil : parts.joined(separator: " · "))
    }

    private var channel: some View {
        let lvl = DeviceHealth.channel(noiseFloor: d.noiseFloor)
        let word = lvl == .good ? tr("dev.ch.quiet") : lvl == .fair ? tr("dev.ch.busy") : lvl == .poor ? tr("dev.ch.noisy") : "—"
        return StatusLine(level: lvl, title: tr("dev.channel"), value: word,
                          detail: d.noiseFloor.map { tr("dev.noise.fmt", $0) + (lvl == .poor ? " · " + tr("dev.ch.noisyHint") : "") })
    }

    private var firmware: some View {
        let need = model.firmwareNeeded
        guard let fw = model.fwVer else { return StatusLine(level: .unknown, title: tr("dev.firmware"), value: "—") }
        return fw >= need
            ? StatusLine(level: .good, title: tr("dev.firmware"), value: "v\(fw) ✓")
            : StatusLine(level: .fair, title: tr("dev.firmware"), value: "v\(fw)", detail: tr("dev.fwUpdate.fmt", need))
    }

    private var readiness: some View {
        DeviceHealth.pathHashReady(model.pathHashMode)
            ? StatusLine(level: .good, title: tr("dev.capture"), value: tr("dev.ready"), detail: tr("dev.hash.fmt", (model.pathHashMode ?? 1) + 1))
            : StatusLine(level: model.pathHashMode == nil ? .unknown : .poor, title: tr("dev.capture"),
                         value: model.pathHashMode == nil ? "—" : tr("dev.notReady"), detail: model.pathHashMode == nil ? nil : tr("dev.hash1"))
    }
}

struct WhoHearsMeCard: View {
    @EnvironmentObject var model: AppModel
    @State private var showHelp = false

    var body: some View {
        Card(title: tr("who.title")) {
            // Status: why the automatic sweep sends or waits, then the last sweep's answers,
            // how many became coverage records, and how many were sent this session.
            if !model.discStatus.isEmpty {
                Label(model.discStatus, systemImage: model.settings.autoDiscover ? "location.circle" : "pause.circle")
                    .font(.caption).foregroundStyle(model.settings.autoDiscover ? .primary : Theme.muted)
            }
            if !model.discoverSummary.isEmpty {
                Text(model.discoverSummary).font(.caption).foregroundStyle(Theme.muted)
            }
            if model.discoverRows.isEmpty {
                Text(tr("who.none")).font(.footnote).foregroundStyle(Theme.muted)
            } else {
                HStack {
                    Spacer()
                    Text(tr("who.hearsMe")).frame(width: 64, alignment: .trailing)
                    Text(tr("who.iHear")).frame(width: 64, alignment: .trailing)
                }
                .font(.caption2).foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
                ForEach(model.discoverRows.prefix(12)) { r in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.label).font(r.label == r.id ? .caption.monospaced() : .callout).lineLimit(1).truncationMode(.middle)
                            Text(r.ago).font(.caption2).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        db(r.up, placeholder: tr("who.noAnswer"))
                        db(r.down, placeholder: "—")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(r.label + ", " + (r.up.map { tr("who.ax.up.fmt", $0) } ?? tr("who.noAnswer")) + ", "
                                        + (r.down.map { tr("who.ax.down.fmt", $0) } ?? ""))
                }
            }
            HStack {
                Button {
                    model.discoverNow()
                } label: {
                    Label(model.discoverWaitS > 0 ? tr("who.wait.fmt", model.discoverWaitS) : tr("who.sweep"),
                          systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.bordered)
                .disabled(model.discoverWaitS > 0 || !model.bleLinkUp())
                Spacer()
                Button { showHelp.toggle() } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel(tr("who.help.title"))
            }
            if showHelp { Text(tr("who.help")).font(.caption).foregroundStyle(Theme.muted) }
        }
    }

    private func db(_ v: Double?, placeholder: String) -> some View {
        Text(v.map { String(format: "%+.1f dB", $0) } ?? placeholder)
            .font(.callout.monospacedDigit())
            .foregroundStyle(v == nil ? Theme.muted : Theme.snr(v))
            .frame(width: 64, alignment: .trailing)
            .lineLimit(1).minimumScaleFactor(0.7)
    }
}

struct DriveSummarySheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let summary: DriveSummary

    var body: some View {
        NavigationStack {
            List { RadarRows {
                Section {
                    VStack(spacing: 14) {
                        Image(systemName: "flag.checkered").font(.largeTitle).foregroundStyle(Theme.accent)
                        Text(DriveFormat.distance(summary.distanceM) + " · " + DriveFormat.duration(summary.durationS))
                            .font(.title3.weight(.semibold))
                        HStack {
                            big(summary.receptions, tr("home.receptions"))
                            big(summary.hexCells, tr("home.hexCells"))
                            big(summary.nodes, tr("home.nodes"))
                            if let n = summary.newCells { big(n, tr("home.fresh"), highlight: n > 0) }
                        }
                        if let n = summary.newCells, n > 0 {
                            Text(tr("sum.newExplain.fmt", n)).font(.footnote).foregroundStyle(Theme.ok).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                Section {
                    ShareDriveCardButton(summary: summary)
                    NavigationLink { DriveDetailView(summary: summary) } label: {
                        Label(tr("sum.open"), systemImage: "map")
                    }
                } footer: {
                    Text(tr("card.privacy"))
                }
            }}
.radarList()
            .navigationTitle(tr("sum.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("sum.done")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func big(_ n: Int, _ label: String, highlight: Bool = false) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.title2.weight(.bold).monospacedDigit()).foregroundStyle(highlight ? Theme.ok : .primary)
            Text(label).font(.caption2).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
