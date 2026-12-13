// The node sheet's CoreScope tabs, like CoreScope's own node page: the details (status,
// relaying, scores, packet counts, the observers that hear it), the analytics (tiles, the
// activity timeline, the observers' SNR spread, the SNR distribution, the hours it is heard
// and its packet types) and the reach (tiles, a table of its links; the links themselves are
// drawn on the map behind the sheet, coloured by their weaker direction).
import Charts
import HexHoundKit
import SwiftUI

// MARK: Shared pieces

/// "45 s ago", "3 d ago".
@MainActor private let agoFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter(); f.unitsStyle = .abbreviated; return f
}()

@MainActor func agoText(_ d: Date?) -> String {
    guard let d else { return "–" }
    return agoFormatter.localizedString(for: d, relativeTo: Date())
}

func countText(_ n: Int?) -> String {
    guard let n else { return "–" }
    return n.formatted(.number.grouping(.automatic))
}

/// A figure in a box with its name and what it means, like CoreScope's tiles.
struct StatTile: View {
    let title: String
    let value: String
    var note: String = ""
    var color: Color = .primary

    var body: some View {
        VStack(spacing: 3) {
            Text(title.uppercased()).font(.caption2).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.7)
            Text(value).font(.title3.bold()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
            if !note.isEmpty {
                Text(note).font(.system(size: 9)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 74)
        .padding(.vertical, 6).padding(.horizontal, 4)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
    }
}

struct TileGrid<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) { content }
    }
}

/// A score 0–1 as a short bar and a percentage.
struct ScoreBar: View {
    let value: Double
    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(color).frame(width: max(3, g.size.width * min(1, max(0, value))))
                }
            }
            .frame(width: 70, height: 6)
            Text(String(format: "%.1f %%", value * 100)).font(.callout.monospacedDigit()).foregroundStyle(color)
        }
    }
    private var color: Color { value >= 0.5 ? .green : value >= 0.2 ? Theme.amber : Color(red: 0.86, green: 0.21, blue: 0.27) }
}

/// The status of a tab's read: loading, an error with a retry, or nothing.
struct PageStatus: View {
    @ObservedObject var page: NodePageModel
    var body: some View {
        if let e = page.error {
            Section {
                Text(e).font(.footnote).foregroundStyle(Theme.amber)
                Button(tr("page.retry")) { page.load() }
            }
        } else if page.loading {
            Section { HStack { ProgressView(); Text(tr("page.loading")).font(.footnote).foregroundStyle(Theme.muted) } }
        }
    }
}

// MARK: Details

/// CoreScope's figures for the details tab (the rows above come from the node list).
struct NodeDetailRows: View {
    let d: NodeDetail
    /// CoreScope's address: a packet row opens its page there.
    var base = ""
    @State private var allAdverts = false
    @State private var allPackets = false

    var body: some View {
        Section {
            LabeledContent(tr("d.status")) {
                HStack(spacing: 6) {
                    Circle().fill(d.active() ? Color.green : Theme.muted).frame(width: 9, height: 9)
                    Text(d.active() ? tr("d.active") : tr("d.inactive"))
                    Text(tr("d.heard.fmt", agoText(d.lastHeard))).font(.caption).foregroundStyle(Theme.muted)
                }
            }
            if d.lastRelayed != nil || d.relays24h != nil {
                VStack(alignment: .leading, spacing: 3) {
                    LabeledContent(tr("d.relayed"), value: agoText(d.lastRelayed))
                    if d.relayActive {
                        Text(tr("d.relaying.fmt", countText(d.relays1h), countText(d.relays24h))).font(.caption).foregroundStyle(.green)
                    }
                }
            }
            if let t = d.trafficShare { LabeledContent(tr("d.traffic")) { ScoreBar(value: t) } }
            if let b = d.bridge { LabeledContent(tr("d.bridge")) { ScoreBar(value: b) } }
            if let g = d.usefulnessGrade {
                LabeledContent(tr("d.useful"), value: g + (d.usefulness.map { String(format: "  (%.0f %%)", $0 * 100) } ?? ""))
            }
            if !d.scopes.isEmpty {
                LabeledContent(tr("d.scopes")) {
                    Text(d.scopes.joined(separator: "  ")).font(.caption.monospaced().bold()).multilineTextAlignment(.trailing)
                }
            }
            LabeledContent(tr("d.firstSeen"), value: agoText(d.firstSeen))
            if let p = d.totalPackets {
                LabeledContent(tr("d.packets"), value: d.totalSeen.map { tr("d.packets.fmt", countText(p), countText($0)) } ?? countText(p))
            }
            if let t = d.packetsToday { LabeledContent(tr("d.today"), value: countText(t)) }
            if let m = d.hopsMedian {
                LabeledContent(tr("d.hops"), value: tr("d.hops.fmt", String(format: "%.0f", m), d.hopsP90.map { String(format: "%.0f", $0) } ?? "–"))
            }
        } header: {
            Text(tr("d.header"))
        }
        if !d.observers.isEmpty {
            Section {
                ForEach(Array(d.observers.prefix(8).enumerated()), id: \.offset) { _, o in
                    HStack {
                        Text(o.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let s = o.avgSnr {
                            Text(String(format: "%.1f dB", s)).font(.caption.monospacedDigit()).foregroundStyle(Theme.snr(s))
                        }
                        Text("×" + countText(o.packets)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                }
            } header: {
                Text(tr("d.observers"))
            }
        }
        if !d.recentAdverts.isEmpty {
            recentSection(d.recentAdverts, title: tr("d.adverts.fmt", d.recentAdverts.count), all: $allAdverts)
        }
        if !d.recentPackets.isEmpty {
            recentSection(d.recentPackets, title: tr("d.packetsRecent.fmt", d.recentPackets.count), all: $allPackets)
        }
    }

    private func recentSection(_ list: [RecentPacket], title: String, all: Binding<Bool>) -> some View {
        Section {
            ForEach(Array((all.wrappedValue ? list : Array(list.prefix(5))).enumerated()), id: \.offset) { _, p in
                RecentRow(p: p, url: base.isEmpty || p.hash.isEmpty ? nil : NodeDetails.webURL(base: base, packet: p.hash))
            }
            if list.count > 5 {
                Button(all.wrappedValue ? tr("d.less") : tr("d.more.fmt", list.count - 5)) { all.wrappedValue.toggle() }
                    .font(.footnote)
            }
        } header: {
            Text(title)
        } footer: {
            Text(tr("d.recent.note"))
        }
    }
}

/// One packet: type, when, from which observer with what signal, hops and how often seen.
struct RecentRow: View {
    let p: RecentPacket
    let url: URL?
    var body: some View {
        let content = VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(p.type).font(.caption.bold().monospaced()).foregroundStyle(Color(hex: LiveFeed.color(p.type)))
                if !p.kind.isEmpty { Text(p.kind).font(.caption2).foregroundStyle(Theme.muted) }
                Spacer()
                Text(agoText(p.at)).font(.caption2).foregroundStyle(Theme.muted)
                if url != nil { Image(systemName: "arrow.up.right.square").font(.caption2).foregroundStyle(Theme.muted) }
            }
            HStack(spacing: 6) {
                Text(p.observer.isEmpty ? "–" : p.observer).font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let s = p.snr { Text(String(format: "%.1f dB", s)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.snr(s)) }
                if let r = p.rssi { Text(String(format: "%.0f dBm", r)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted) }
                Text(tr("d.hopsSeen.fmt", p.hops, p.seen)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted)
            }
        }
        if let url { Link(destination: url) { content.contentShape(Rectangle()) }.buttonStyle(.plain) } else { content }
    }
}

// MARK: Analytics

struct NodeAnalyticsView: View {
    @ObservedObject var page: NodePageModel
    /// The activity bar tapped (its values show above the chart).
    @State private var picked: NodeAnalytics.Bucket?
    static let certainColor = Color(red: 0.29, green: 0.62, blue: 1)
    static let uncertainColor = Color(white: 0.42)

    var body: some View {
        Section {
            Picker("", selection: $page.analyticsDays) {
                ForEach(NodeDetails.analyticsDays, id: \.self) { d in Text(d == 365 ? tr("a.all") : d == 1 ? "24h" : "\(d)d").tag(d) }
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        PageStatus(page: page)
        if let a = page.analytics, a.days == page.analyticsDays {
            Section {
                TileGrid {
                    StatTile(title: tr("a.avail"), value: a.availabilityPct.map { String(format: "%.0f %%", $0) } ?? "–", note: tr("a.avail.note"))
                    StatTile(title: tr("a.grade"), value: a.signalGrade ?? "–", note: tr("a.grade.note"), color: gradeColor(a.signalGrade))
                    StatTile(title: tr("a.perDay"), value: a.packetsPerDay.map { String(format: "%.1f", $0) } ?? "–", note: tr("a.perDay.note"))
                    StatTile(title: tr("a.observers"), value: countText(a.observers), note: tr("a.observers.note"))
                    StatTile(title: tr("a.relay"), value: a.relayPct.map { String(format: "%.0f %%", $0) } ?? "–", note: tr("a.relay.note"))
                    StatTile(title: tr("a.silence"), value: a.longestSilenceS.map(durationText) ?? "–", note: tr("a.silence.note"))
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            if !a.timeline.isEmpty { timeline(a) }
            if !a.heardBy.isEmpty { heardBy(a) }
            if !a.snr.isEmpty { snrHistogram(a) }
            heatmap(a)
            if !a.packetTypes.isEmpty { packetTypes(a) }
        }
    }

    private func gradeColor(_ g: String?) -> Color {
        switch g { case "A": .green; case "B": Color(red: 0.5, green: 0.8, blue: 0.3); case "C": Theme.amber; case nil: .primary; default: Color(red: 1, green: 0.4, blue: 0.4) }
    }

    private func durationText(_ s: Double) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = s >= 86_400 ? [.day, .hour] : [.hour, .minute]
        f.unitsStyle = .abbreviated
        return f.string(from: s) ?? "–"
    }

    private func timeline(_ a: NodeAnalytics) -> some View {
        Section {
            #if os(iOS)
            Text(pickedText(a)).font(.caption.monospacedDigit()).foregroundStyle(picked == nil ? Theme.muted : .primary)
            #endif
            Chart {
                ForEach(Array(a.timeline.enumerated()), id: \.offset) { _, b in
                    BarMark(x: .value("t", b.at), y: .value("n", b.certain))
                        .foregroundStyle(by: .value("k", tr("a.certain")))
                    BarMark(x: .value("t", b.at), y: .value("n", b.uncertain))
                        .foregroundStyle(by: .value("k", tr("a.uncertain")))
                }
                if let p = picked {
                    RuleMark(x: .value("t", p.at)).foregroundStyle(.white.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartForegroundStyleScale([tr("a.certain"): Self.certainColor, tr("a.uncertain"): Self.uncertainColor])
            .chartLegend(position: .bottom)
            #if os(iOS)
            // a tap or a drag on the chart picks the bar under the finger
            .chartOverlay { proxy in
                GeometryReader { g in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            let x = v.location.x - g[proxy.plotAreaFrame].origin.x
                            guard let d: Date = proxy.value(atX: x) else { return }
                            picked = a.timeline.min { abs($0.at.timeIntervalSince(d)) < abs($1.at.timeIntervalSince(d)) }
                        })
                }
            }
            #endif
            .frame(height: 170)
        } header: {
            Text(tr("a.timeline"))
        } footer: {
            Text(tr("a.timeline.note"))
        }
    }

    private func heardBy(_ a: NodeAnalytics) -> some View {
        Section {
            ForEach(Array(a.heardBy.enumerated()), id: \.offset) { _, h in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(h.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("×" + countText(h.count)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                        Text(h.median.map { String(format: "%.1f dB", $0) } ?? "–").font(.caption.monospacedDigit().bold())
                            .foregroundStyle(Theme.snr(h.median))
                        Text(changeText(h.change)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 34, alignment: .trailing)
                    }
                    SnrRange(p10: h.p10, median: h.median, p90: h.p90)
                }
            }
        } header: {
            Text(tr("a.heardBy"))
        } footer: {
            Text(tr("a.heardBy.note"))
        }
    }

    private func pickedText(_ a: NodeAnalytics) -> String {
        guard let p = picked, a.timeline.contains(p) else { return tr("a.pick") }
        let f = DateFormatter()
        f.dateFormat = a.days <= 7 ? "EEE d MMM HH:mm" : "EEE d MMM"
        return tr("a.picked.fmt", f.string(from: p.at), p.total, p.certain, p.uncertain)
    }

    private func changeText(_ c: Double?) -> String {
        guard let c else { return "" }
        if abs(c) < 0.5 { return "=" }
        return (c > 0 ? "▲" : "▼") + String(format: "%.0f", abs(c))
    }

    private func snrHistogram(_ a: NodeAnalytics) -> some View {
        // 1 dB bins
        let bins = Dictionary(grouping: a.snr, by: { Int(($0).rounded(.down)) }).map { (snr: $0.key, n: $0.value.count) }.sorted { $0.snr < $1.snr }
        return Section {
            Chart(bins, id: \.snr) { b in
                BarMark(x: .value("dB", b.snr), y: .value("n", b.n)).foregroundStyle(Theme.snr(Double(b.snr)))
            }
            .chartXAxisLabel("dB")
            .frame(height: 120)
        } header: {
            Text(tr("a.snr"))
        } footer: {
            Text(tr("a.snr.fmt", a.snr.count))
        }
    }

    private func heatmap(_ a: NodeAnalytics) -> some View {
        let peak = max(1, a.heatmap.flatMap { $0 }.max() ?? 1)
        let days = Calendar.current.shortWeekdaySymbols   // Sunday first, like CoreScope's dayOfWeek
        return Section {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(0..<7, id: \.self) { d in
                    HStack(spacing: 2) {
                        Text(days[d]).font(.system(size: 9)).foregroundStyle(Theme.muted).frame(width: 26, alignment: .leading)
                        ForEach(0..<24, id: \.self) { h in
                            let v = a.heatmap[d][h]
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(v == 0 ? Theme.line.opacity(0.5) : Self.certainColor.opacity(0.2 + 0.8 * Double(v) / Double(peak)))
                                .frame(height: 11)
                        }
                    }
                }
                HStack {
                    Text("0h").font(.system(size: 9)).foregroundStyle(Theme.muted).padding(.leading, 28)
                    Spacer()
                    Text("12h").font(.system(size: 9)).foregroundStyle(Theme.muted)
                    Spacer()
                    Text("23h").font(.system(size: 9)).foregroundStyle(Theme.muted)
                }
            }
        } header: {
            Text(tr("a.heatmap"))
        } footer: {
            Text(tr("a.heatmap.note"))
        }
    }

    private func packetTypes(_ a: NodeAnalytics) -> some View {
        Section {
            Chart(Array(a.packetTypes.prefix(10).enumerated()), id: \.offset) { _, p in
                BarMark(x: .value("n", p.count), y: .value("type", p.type))
                    .foregroundStyle(Color(hex: LiveFeed.color(p.type)))
                    .annotation(position: .trailing) { Text(countText(p.count)).font(.system(size: 9)).foregroundStyle(Theme.muted) }
            }
            .frame(height: CGFloat(min(10, a.packetTypes.count)) * 22 + 20)
        } header: {
            Text(tr("a.types"))
        }
    }
}

/// An observer's SNR spread on a −20…+20 dB scale: the bar from p10 to p90, a dot at the median.
struct SnrRange: View {
    let p10: Double?, median: Double?, p90: Double?
    var body: some View {
        GeometryReader { g in
            let x = { (v: Double) in g.size.width * CGFloat((min(20, max(-20, v)) + 20) / 40) }
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(height: 6)
                Rectangle().fill(Theme.muted).frame(width: 1, height: 10).offset(x: x(0))        // 0 dB
                if let a = p10, let b = p90 {
                    Capsule().fill(Color.gray).frame(width: max(4, x(b) - x(a)), height: 6).offset(x: x(a))
                }
                if let m = median {
                    Circle().fill(Theme.snr(m)).frame(width: 10, height: 10).offset(x: x(m) - 5)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
    }
}

// MARK: Reach

struct NodeReachView: View {
    @ObservedObject var page: NodePageModel

    var body: some View {
        Section {
            Picker("", selection: $page.reachDays) {
                ForEach(NodeDetails.reachDays, id: \.self) { d in Text(d == 1 ? "24h" : "\(d)d").tag(d) }
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        PageStatus(page: page)
        if let r = page.reach, r.days == page.reachDays {
            Section {
                TileGrid {
                    StatTile(title: tr("r.neighbours"), value: countText(r.neighbours), note: tr("r.neighbours.note"))
                    StatTile(title: tr("r.rank"), value: r.rank.map { "#\($0)" + (r.rankOf.map { " / \($0)" } ?? "") } ?? "–", note: tr("r.rank.note"))
                    StatTile(title: tr("r.links"), value: countText(r.links.count), note: tr("r.links.note"))
                    StatTile(title: tr("r.twoWay"), value: countText(r.twoWay ?? r.links.filter(\.twoWay).count), note: tr("r.twoWay.note"))
                    StatTile(title: tr("r.relayObs"), value: countText(r.relayObservations), note: tr("r.relayObs.note"))
                    StatTile(title: tr("r.direct"), value: countText(r.directObservers), note: tr("r.direct.note"))
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                Toggle(tr("r.oneWay"), isOn: $page.reachOneWay)
                legend
            } footer: {
                Text(tr("r.mapNote"))
            }
            linkTable(r)
        }
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach([ReachTier.strong, .medium, .weak, .oneWay], id: \.self) { t in
                HStack(spacing: 4) {
                    Capsule().fill(Color(hex: t.color)).frame(width: 14, height: 4)
                    Text(tierName(t)).font(.caption2).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func linkTable(_ r: NodeReach) -> some View {
        let shown = r.links.filter { page.reachOneWay || $0.twoWay }
        return Section {
            if shown.isEmpty { Text(tr("r.none")).font(.footnote).foregroundStyle(Theme.muted) }
            HStack {
                Text(tr("r.col.node")); Spacer()
                Text(tr("r.col.hear")).frame(width: 92, alignment: .trailing)
                Text(tr("r.col.km")).frame(width: 40, alignment: .trailing)
            }
            .font(.caption2).foregroundStyle(Theme.muted)
            ForEach(Array(shown.enumerated()), id: \.offset) { i, l in
                Button {
                    if let n = page.lookup(l.pubkey) { page.open(n) }
                } label: {
                    HStack(spacing: 6) {
                        Text("\(i + 1)").font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 20, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l.name.isEmpty ? String(l.pubkey.prefix(8)).uppercased() : l.name).lineLimit(1).truncationMode(.middle)
                            Text(countText(l.bottleneck) + " " + dots(l.tier)).font(.caption2.monospacedDigit().bold()).foregroundStyle(Color(hex: l.tier.color))
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("↓ " + countText(l.weHear)).font(.caption2.monospacedDigit())
                            Text("↑ " + countText(l.theyHear)).font(.caption2.monospacedDigit())
                        }
                        .foregroundStyle(Theme.muted).frame(width: 92, alignment: .trailing)
                        Text(l.distanceKm.map { String(format: "%.1f", $0) } ?? "–").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(page.lookup(l.pubkey) == nil)
            }
        } header: {
            Text(tr("r.table"))
        } footer: {
            Text(tr("r.table.note"))
        }
    }

    private func tierName(_ t: ReachTier) -> String {
        switch t { case .strong: tr("r.tier.strong"); case .medium: tr("r.tier.medium"); case .weak: tr("r.tier.weak"); case .oneWay: tr("r.tier.oneWay") }
    }

    private func dots(_ t: ReachTier) -> String {
        switch t { case .strong: "●●●"; case .medium: "●●○"; case .weak: "●○○"; case .oneWay: "○○○" }
    }
}

extension Color {
    /// "#rrggbb".
    init(hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let v = UInt32(h, radix: 16) ?? 0x888888
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}
