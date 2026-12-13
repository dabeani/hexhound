// Nerd tab: everything the radio, the mesh, the uplink and the GPS are doing — link and
// radio stats, charts, the packet mix and the last raw packets decoded. Read-only.
import Charts
import Combine
import HexHoundKit
import CoreLocation
import SwiftUI

struct NerdView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var ble: BLETransport
    @ObservedObject var gps: LocationService
    @ObservedObject var stats: NerdStore
    @State private var now = Date()
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if !model.connected && !model.demoRunning {
                        // nothing live without a radio: say so instead of a page of dashes
                        Card {
                            Label(tr("nerd.empty"), systemImage: "antenna.radiowaves.left.and.right.slash")
                                .font(.footnote)
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    sessionCard
                    companionCard
                    radioCard
                    signalCard
                    packetMixCard
                    uplinkCard
                    gpsCard
                    meshOpsCard
                    rawCard
                }
                .padding()
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.bg)
            .navigationTitle(tr("tab.nerd"))
            .onReceive(timer) { d in
                now = d
                ble.readRSSI()
            }
        }
    }

    private var n: NerdStats { stats.stats }

    // MARK: Cards

    private var sessionCard: some View {
        Card(title: tr("nerd.session")) {
            Grid2 {
                Row(tr("nerd.duration"), n.sessionStart.map { dur(now.timeIntervalSince($0)) } ?? "—")
                Row(tr("nerd.frames"), "\(n.framesTotal)")
                Row(tr("nerd.attributed"), n.framesTotal > 0 ? "\(n.attributed) (\(pct(Double(n.attributed) / Double(n.framesTotal))))" : "—")
                Row(tr("nerd.rate"), model.rateText)
                Row(tr("nerd.nodes"), "\(model.cNodes)")
                Row(tr("nerd.hexCells"), "\(model.cHex)")
            }
        }
    }

    private var companionCard: some View {
        Card(title: tr("nerd.companion")) {
            Grid2 {
                Row(tr("nerd.name"), model.companionName.isEmpty ? "—" : model.companionName)
                Row(tr("nerd.firmware"), model.fwVer.map { "v\($0)" } ?? "—")
                Row(tr("nerd.pathHash"), model.pathHashMode.map { tr("nerd.bytes.fmt", $0 + 1) } ?? "—")
                Row(tr("nerd.channelSlots"), model.ping.maxChannels.map(String.init) ?? "—")
                Row(tr("nerd.bleRssi"), ble.linkRSSI.map { "\($0) dBm" } ?? "—")
                Row(tr("nerd.maxWrite"), ble.maxWriteLen.map { tr("nerd.bytes.fmt", $0) } ?? "—")
                Row(tr("nerd.linkUp"), ble.linkUpSince.map { dur(now.timeIntervalSince($0)) } ?? "—")
                Row(tr("nerd.framesInOut"), "\(ble.framesIn) / \(ble.framesOut)")
                Row(tr("nerd.bytesInOut"), bytes(ble.bytesIn) + " / " + bytes(ble.bytesOut))
                Row(tr("nerd.bleReconnects"), "\(ble.reconnects)")
            }
            if !model.companionPubkey.isEmpty {
                Text(model.companionPubkey).font(.caption2.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
            }
        }
    }

    private var radioCard: some View {
        Card(title: tr("nerd.radio")) {
            if let s = n.lastRf {
                Grid2 {
                    Row(tr("nerd.noiseFloor"), v(s, "noise_floor", "dBm"))
                    Row(tr("nerd.lastRssi"), v(s, "last_rssi", "dBm"))
                    Row(tr("nerd.lastSnr"), v(s, "last_snr", "dB"))
                    Row(tr("nerd.battery"), s["battery_mv"]?.double.map { String(format: "%.2f V", $0 / 1000) } ?? "—")
                    Row(tr("nerd.uptime"), s["uptime_secs"]?.double.map { dur($0) } ?? "—")
                    Row(tr("nerd.airTxRx"), v(s, "tx_air_secs", "s") + " / " + v(s, "rx_air_secs", "s"))
                    Row(tr("nerd.recvSent"), v(s, "recv", "") + " / " + v(s, "sent", ""))
                    Row(tr("nerd.floodRxTx"), v(s, "flood_rx", "") + " / " + v(s, "flood_tx", ""))
                    Row(tr("nerd.directRxTx"), v(s, "direct_rx", "") + " / " + v(s, "direct_tx", ""))
                    Row(tr("nerd.recvErrors"), s.has("recv_errors") ? v(s, "recv_errors", "") : tr("nerd.notReported"))
                    Row(tr("nerd.txQueue"), v(s, "queue_len", ""))
                    Row(tr("nerd.fwErrors"), v(s, "errors", ""))
                }
            } else {
                Text(tr("nerd.noRf")).font(.footnote).foregroundStyle(Theme.muted)
            }
            if n.noiseSeries.count > 1 {
                ChartTitle(tr("nerd.chart.noise"))
                Chart(n.noiseSeries) { p in
                    LineMark(x: .value("t", p.at), y: .value("dBm", p.value)).interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 120)
            }
            if n.txDutySeries.count > 1 {
                ChartTitle(tr("nerd.chart.duty"))
                Chart {
                    ForEach(n.rxDutySeries) { p in
                        LineMark(x: .value("t", p.at), y: .value("%", p.value), series: .value("k", "RX")).foregroundStyle(Theme.accent)
                    }
                    ForEach(n.txDutySeries) { p in
                        LineMark(x: .value("t", p.at), y: .value("%", p.value), series: .value("k", "TX")).foregroundStyle(Theme.amber)
                    }
                }
                .chartForegroundStyleScale(["RX": Theme.accent, "TX": Theme.amber])
                .frame(height: 120)
            }
        }
    }

    private var signalCard: some View {
        Card(title: tr("nerd.signal")) {
            Grid2 {
                Row(tr("nerd.snrRange"), range(n.worstSnr, n.bestSnr, "dB"))
                Row(tr("nerd.rssiRange"), range(n.worstRssi.map(Double.init), n.bestRssi.map(Double.init), "dBm"))
            }
            if n.snrSeries.count > 1 {
                ChartTitle(tr("nerd.chart.snrTime"))
                Chart(n.snrSeries) { p in
                    PointMark(x: .value("t", p.at), y: .value("dB", p.value))
                        .symbolSize(14)
                        .foregroundStyle(Theme.snr(p.value))
                }
                .frame(height: 140)
                ChartTitle(tr("nerd.chart.snrHist"))
                histogram(n.snrSeries.map(\.value), bin: 2.5, unit: "dB")
                ChartTitle(tr("nerd.chart.rssiHist"))
                histogram(n.rssiSeries.map(\.value), bin: 5, unit: "dBm")
            } else {
                Text(tr("nerd.noPackets")).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private var packetMixCard: some View {
        Card(title: tr("nerd.packetMix")) {
            if n.framesTotal == 0 {
                Text(tr("nerd.noPackets")).font(.footnote).foregroundStyle(Theme.muted)
            } else {
                ChartTitle(tr("nerd.chart.payload"))
                bars(n.payloadTypes.map { (NerdStats.payloadName($0.key), $0.value) })
                ChartTitle(tr("nerd.chart.route"))
                bars(n.routeTypes.map { (NerdStats.routeName($0.key), $0.value) })
                ChartTitle(tr("nerd.chart.hops"))
                bars(n.hopCounts.sorted { $0.key < $1.key }.map { ("\($0.key)", $0.value) }, sort: false)
                ChartTitle(tr("nerd.chart.source"))
                bars(n.sources.map { ($0.key, $0.value) })
                if !n.hashSizes.isEmpty {
                    Grid2 {
                        ForEach(n.hashSizes.sorted { $0.key < $1.key }, id: \.key) { k, c in
                            Row(tr("nerd.hashSize.fmt", k), "\(c)")
                        }
                    }
                }
            }
        }
    }

    private var uplinkCard: some View {
        Card(title: tr("nerd.uplink")) {
            Grid2 {
                Row(tr("nerd.broker"), model.config?.mqttUrl ?? "—")
                Row(tr("nerd.transport"), transportName)
                Row(tr("nerd.tlsVerify"), model.config.map { $0.mqttVerifyTLS ? tr("common.on") : tr("common.off") } ?? "—")
                Row(tr("nerd.state"), model.brokerStatus)
                Row(tr("nerd.brokerUp"), n.brokerUpSince.map { dur(now.timeIntervalSince($0)) } ?? "—")
                Row(tr("nerd.connectsDrops"), "\(n.brokerConnects) / \(n.brokerDrops)")
                Row(tr("nerd.published"), "\(n.publishedTotal)")
                Row(tr("nerd.pending"), "\(model.pendingCount)")
                Row(tr("nerd.clientId"), model.companionPubkey.isEmpty ? "—" : String(model.companionPubkey.prefix(16)) + "…")
            }
        }
    }

    private var transportName: String {
        guard let u = model.config?.mqttUrl else { return "—" }
        switch MQTTTransportKind.forURL(u) {
        case .tcp(let tls)?: return tls ? "MQTT/TCP + TLS" : "MQTT/TCP"
        case .webSocket?: return u.lowercased().hasPrefix("wss") ? "MQTT/WebSocket + TLS" : "MQTT/WebSocket"
        case nil: return "—"
        }
    }

    private var gpsCard: some View {
        Card(title: tr("nerd.gps")) {
            Row(tr("nerd.gpsState"), gps.isRunning ? tr("common.on") : tr("common.off"))
            if let l = gps.lastLocation {
                Grid2 {
                    Row(tr("nerd.position"), String(format: "%.6f, %.6f", l.coordinate.latitude, l.coordinate.longitude))
                    Row(tr("nerd.accuracy"), String(format: "± %.0f m", l.horizontalAccuracy))
                    Row(tr("nerd.altitude"), l.verticalAccuracy >= 0 ? String(format: "%.0f m ± %.0f", l.altitude, l.verticalAccuracy) : "—")
                    Row(tr("nerd.speed"), l.speed >= 0 ? String(format: "%.0f km/h", l.speed * 3.6) : "—")
                    Row(tr("nerd.course"), l.course >= 0 ? String(format: "%.0f°", l.course) : "—")
                    Row(tr("nerd.fixAge"), dur(max(0, now.timeIntervalSince(l.timestamp))))
                    Row(tr("nerd.fixes"), "\(gps.fixCount)")
                    Row(tr("nerd.precise"), gps.preciseDenied ? tr("common.off") : tr("common.on"))
                    Row(tr("nerd.motion"), motionText)
                    Row(tr("nerd.hex10"), HexGrid.hexCellAt(lat: l.coordinate.latitude, lon: l.coordinate.longitude, res: 10))
                    Row(tr("nerd.hex9"), HexGrid.hexCellAt(lat: l.coordinate.latitude, lon: l.coordinate.longitude, res: 9))
                }
            } else {
                Text(tr("nerd.noGps")).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private var motionText: String {
        guard let m = model.motion else { return "—" }
        let since = dur(max(0, nowMs() - m.anchorTime) / 1000)
        return m.paused ? tr("nerd.motion.parked.fmt", since) : tr("nerd.motion.moving.fmt", since)
    }

    private var meshOpsCard: some View {
        Card(title: tr("nerd.meshOps")) {
            let r = model.regions
            let na = model.nameAsks
            let p = model.ping
            Grid2 {
                Row(tr("nerd.discover"), model.discStatus.isEmpty ? "—" : model.discStatus)
                Row(tr("nerd.regionAsks"), "\(r.asks) → \(r.replies) (\(r.answered.count) " + tr("nerd.repeaters") + ")")
                Row(tr("nerd.regionQueue"), "\(r.queue.count) / \(r.outstanding.count)")
                Row(tr("nerd.regionLost"), "\(r.dropped) / \(r.flooded) / \(r.refused) / \(r.unmatched)")
                Row(tr("nerd.regionCapped"), "\(r.capped) / \(r.bonus)")
                Row(tr("nerd.nameAsks"), "\(na.asks) → \(na.replies) (\(na.wanted.count) " + tr("nerd.wanted") + ")")
                Row(tr("nerd.pings"), "\(p.sent) / \(p.echoed) / \(p.failed)")
                Row(tr("nerd.pathResolve"), "\(model.pathResolve.values.filter { $0 }.count) / \(model.pathResolve.count)")
            }
        }
    }

    private var rawCard: some View {
        Card(title: tr("nerd.raw")) {
            if n.raw.isEmpty { Text(tr("nerd.noPackets")).font(.footnote).foregroundStyle(Theme.muted) }
            ForEach(n.raw) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(row.at, format: .dateTime.hour().minute().second()).font(.caption2.monospacedDigit())
                        Text(row.payloadType.map(NerdStats.payloadName) ?? "?").font(.caption2.weight(.bold))
                        Text(row.route.map(NerdStats.routeName) ?? "?").font(.caption2).foregroundStyle(Theme.muted)
                        Spacer()
                        Text(String(format: "%.2f dB · %d dBm", row.snr, row.rssi)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.snr(row.snr))
                    }
                    if !row.hops.isEmpty {
                        Text(tr("nerd.path") + " " + row.hops.joined(separator: " › ")).font(.caption2.monospaced()).foregroundStyle(Theme.muted)
                    }
                    if let h = row.heard {
                        Text("→ " + h + " (" + (row.source ?? "") + ")").font(.caption2.monospaced()).foregroundStyle(Theme.ok).lineLimit(1).truncationMode(.middle)
                    }
                    Text(row.hex).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(2).truncationMode(.tail)
                }
                .padding(.vertical, 3)
                .contextMenu {
                    Button(tr("nerd.copyHex")) { UIPasteboard.general.string = row.hex }
                }
                Divider()
            }
        }
    }

    // MARK: Building blocks

    private func histogram(_ values: [Double], bin: Double, unit: String) -> some View {
        var counts: [Double: Int] = [:]
        for x in values { counts[(x / bin).rounded(.down) * bin, default: 0] += 1 }
        let rows = counts.sorted { $0.key < $1.key }
        return Chart(rows, id: \.key) { k, c in
            BarMark(x: .value(unit, k), y: .value("n", c), width: .fixed(10))
                .foregroundStyle(unit == "dB" ? Theme.snr(k) : Theme.blue)
        }
        .frame(height: 110)
    }

    private func bars(_ items: [(String, Int)], sort: Bool = true) -> some View {
        let rows = sort ? items.sorted { $0.1 > $1.1 } : items
        return Chart(rows, id: \.0) { name, c in
            BarMark(x: .value("n", c), y: .value("k", name))
                .annotation(position: .trailing) { Text("\(c)").font(.caption2).foregroundStyle(Theme.muted) }
        }
        .frame(height: CGFloat(max(1, rows.count)) * 22 + 10)
    }

    private func v(_ s: JSONObject, _ k: String, _ unit: String) -> String {
        guard let x = s[k] else { return "—" }
        return x.jsString + (unit.isEmpty ? "" : " " + unit)
    }

    private func range(_ lo: Double?, _ hi: Double?, _ unit: String) -> String {
        guard let lo, let hi else { return "—" }
        return String(format: "%.2f … %.2f ", lo, hi) + unit
    }

    private func pct(_ f: Double) -> String { String(format: "%.0f%%", f * 100) }

    private func bytes(_ b: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .binary) }

    private func dur(_ secs: Double) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = secs >= 86400 ? [.day, .hour, .minute] : secs >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        return f.string(from: secs) ?? "—"
    }
}

/// Two-column key/value grid.
struct Grid2<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { VStack(spacing: 4) { content } }
}

struct Row: View {
    let k: String
    let v: String
    init(_ k: String, _ v: String) { self.k = k; self.v = v }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(.caption).foregroundStyle(Theme.muted)
            Spacer(minLength: 12)
            Text(v).font(.caption.monospacedDigit()).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ChartTitle: View {
    let t: String
    init(_ t: String) { self.t = t }
    var body: some View { Text(t).font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted).padding(.top, 6) }
}
