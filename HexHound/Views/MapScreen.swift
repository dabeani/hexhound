// Map: this session's live hexes over the coverage CoreScope already knows, with the
// follow-GPS and heading-up buttons, the 3D view (tap: on/off, hold: what it shows), the
// coverage layer menu, its status and a detail sheet per cell.
import HexHoundKit
import SwiftUI

struct MapScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        MapContent(model: model, coverage: model.coverage)
    }
}

private struct MapContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var coverage: CoverageLayer
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LiveMapView(map: model.liveMap, is3D: model.map3D.on).ignoresSafeArea(edges: .top)
            if !model.map3D.dark {
                // The app's status bar is light: a shade behind it keeps it readable on the light map.
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 70)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
            }
            VStack(alignment: .trailing, spacing: 8) {
                Button { model.liveMap.followNow() } label: {
                    Image(systemName: model.mapFollow ? "location.fill" : "location")
                        .font(.title3)
                        .frame(width: 22, height: 22)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(tr("map.follow"))
                Button { model.mapHeadingUp.toggle(); model.liveMap.followNow() } label: {
                    Image(systemName: model.mapHeadingUp ? "location.north.line.fill" : "location.north.line")
                        .font(.title3)
                        .frame(width: 22, height: 22)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                        .foregroundStyle(model.mapHeadingUp ? Theme.accent : .primary)
                }
                .accessibilityLabel(tr("map.headingUp"))
                .accessibilityValue(model.mapHeadingUp ? tr("map.headingUp.on") : tr("map.headingUp.off"))
                view3DMenu
                layerMenu
            }
            .padding()
        }
        .overlay(alignment: .bottom) {
            Group {
                if coverage.infoBar { statusBar }
                else if let f = flash { errorToast(f) }
            }
            .padding(.bottom, 12)
            .animation(.easeInOut(duration: 0.25), value: coverage.infoBar)
            .animation(.easeInOut(duration: 0.25), value: flash)
        }
        // Box off: an error still shows, for a few seconds.
        .onChange(of: coverage.status) { st in if coverage.statusIsError { showFlash(st) } }
        .onChange(of: coverage.nodesStatus) { st in if coverage.nodesStatusIsError { showFlash(st) } }
        .sheet(item: Binding(get: { coverage.selected.map(SelectedCell.init) }, set: { coverage.selected = $0?.cell })) { s in
            CellSheet(cell: s.cell, days: coverage.days)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $coverage.selectedNode) { n in
            NodeSheet(node: n, me: model.radarMe)
                .presentationDetents([.height(320), .medium])
        }
        .onAppear { coverage.visible = true }
        .onDisappear { coverage.visible = false }
        .onChange(of: phase) { p in
            if p == .active { coverage.scheduleLoad(delayMs: 0); coverage.loadNodes(); coverage.updateLive() }
            else if p == .background { coverage.pauseLive() }
        }
    }

    /// 3D view (terrain raised, as on map.meshcore.io): a tap switches it; a long press opens
    /// the options (3D buildings, hex columns, dark or light map).
    private var view3DMenu: some View {
        Menu {
            Toggle(tr("map.3d"), isOn: $model.map3D.on)
            Toggle(isOn: $model.map3D.buildings) { Label(tr("map.3d.buildings"), systemImage: "building.2") }
                .disabled(!model.map3D.on)
            Toggle(isOn: $model.map3D.columns) { Label(tr("map.3d.columns"), systemImage: "chart.bar.fill") }
                .disabled(!model.map3D.on)
            Picker(tr("map.look"), selection: $model.map3D.dark) {
                Label(tr("map.dark"), systemImage: "moon.fill").tag(true)
                Label(tr("map.light"), systemImage: "sun.max.fill").tag(false)
            }
        } label: {
            Text("3D")
                .font(.system(.callout, design: .monospaced).weight(.heavy))
                .frame(width: 22, height: 22)
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
                .foregroundStyle(model.map3D.on ? Theme.accent : .primary)
        } primaryAction: {
            model.map3D.on.toggle()
        }
        .accessibilityLabel(tr("map.3d"))
        .accessibilityValue(model.map3D.on ? tr("map.headingUp.on") : tr("map.3d.off"))
        .accessibilityHint(tr("map.3d.hint"))
    }

    private var layerMenu: some View {
        Menu {
            Picker(tr("cov.title"), selection: $coverage.source) {
                Text(tr("cov.off")).tag(CoverageLayer.Source.off)
                Text(tr("cov.all")).tag(CoverageLayer.Source.all)
                Text(tr("cov.mine")).tag(CoverageLayer.Source.mine)
            }
            Picker(tr("cov.period"), selection: $coverage.days) {
                Text(tr("cov.days1")).tag(1)
                Text(tr("cov.days7")).tag(7)
                Text(tr("cov.days30")).tag(30)
            }
            Toggle(tr("cov.gaps"), isOn: $coverage.gaps)
            Toggle(isOn: $coverage.nodes) { Label(tr("map.nodes"), systemImage: "antenna.radiowaves.left.and.right") }
            Toggle(isOn: $coverage.live) { Label(tr("map.livePackets"), systemImage: "point.3.connected.trianglepath.dotted") }
            if coverage.nodes {
                Picker(selection: $coverage.nodeLabel) {
                    Text(tr("map.nodes.label.name")).tag(NodeLabelMode.name)
                    Text(tr("map.nodes.label.hash")).tag(NodeLabelMode.hash)
                    Text(tr("map.nodes.label.both")).tag(NodeLabelMode.both)
                } label: { Label(tr("map.nodes.label"), systemImage: "tag") }
                .pickerStyle(.menu)
            }
            Section(tr("map.show")) {
                Toggle(isOn: $model.mapShow.peaks) { Label(tr("map.show.peaks"), systemImage: "mountain.2") }
                Toggle(isOn: $model.mapShow.places) { Label(tr("map.show.places"), systemImage: "character.textbox") }
                Toggle(isOn: $model.mapShow.roads) { Label(tr("map.show.roads"), systemImage: "road.lanes") }
                Toggle(isOn: $model.mapShow.borders) { Label(tr("map.show.borders"), systemImage: "square.dashed") }
                Toggle(isOn: $coverage.infoBar) { Label(tr("map.show.infoBar"), systemImage: "text.below.photo") }
            }
        } label: {
            Image(systemName: coverage.loading ? "arrow.triangle.2.circlepath" : "square.3.layers.3d")
                .font(.title3)
                .frame(width: 22, height: 22)
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(tr("cov.title"))
    }

    @State private var flash: String?
    @State private var flashTask: Task<Void, Never>?

    private func showFlash(_ text: String) {
        guard !coverage.infoBar, !text.isEmpty else { return }
        flash = text
        flashTask?.cancel()
        flashTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { flash = nil }
        }
    }

    private func errorToast(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(Theme.amber)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
            .transition(.opacity)
            .onTapGesture { flash = nil }
    }

    /// Status and legend; the ✕ hides it (Layers › Show on the map brings it back).
    private var statusBar: some View {
        VStack(spacing: 4) {
            if !coverage.status.isEmpty {
                Text(coverage.status)
                    .foregroundStyle(coverage.statusIsError ? Theme.amber : .primary)
            }
            Text(coverage.source == .off ? tr("map.live") : tr("cov.legend.fmt", coverage.days))
                .foregroundStyle(.secondary)
            if !coverage.nodesStatus.isEmpty && coverage.nodesStatus != coverage.status {
                Text(coverage.nodesStatus).foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 26).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .overlay(alignment: .topTrailing) {
            Button { coverage.infoBar = false } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(tr("map.infoBar.close"))
        }
        .padding(.horizontal)
        .transition(.opacity)
    }
}

extension MeshNode: @retroactive Identifiable {
    public var id: String { pubkey }
}

/// One CoreScope node: name, role in its map colour, where it is and how far.
private struct NodeSheet: View {
    let node: MeshNode
    let me: LatLon?

    var body: some View {
        NavigationStack {
            List { RadarRows {
                Section {
                    LabeledContent(tr("node.role")) {
                        HStack(spacing: 6) {
                            Circle().fill(Color(uiColor: NodeLayer.uiColor(role: node.role)))
                                .frame(width: 9, height: 9)
                            Text(tr(node.role.isEmpty ? "role.unknown" : "role." + node.role))
                        }
                    }
                    LabeledContent(tr("node.position"), value: String(format: "%.5f, %.5f", node.lat, node.lon))
                        .font(.callout.monospacedDigit())
                    if let me, RadarGeo.valid(me) {
                        let p = LatLon(lat: node.lat, lon: node.lon)
                        LabeledContent(tr("node.distance"),
                                       value: RadarGeo.formatDistance(RadarGeo.distanceM(me, p)) + " " + RadarGeo.compass(RadarGeo.bearing(me, p)))
                    }
                    LabeledContent(tr("node.hash"), value: node.hash + (node.hashSize.map { "  (" + ($0 == 1 ? tr("node.hash.byte") : tr("node.hash.bytes.fmt", $0)) + ")" } ?? ""))
                        .font(.callout.monospaced())
                    LabeledContent(tr("node.key"), value: String(node.pubkey.prefix(16)) + "…").font(.caption.monospaced())
                } footer: {
                    Text(tr("node.footer"))
                }
            }}
            .radarList()
            .navigationTitle(node.name.isEmpty ? tr("node.unnamed") : node.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct SelectedCell: Identifiable {
    let cell: CoverageCell
    var id: String { cell.cell }
}

/// What CoreScope knows about one cell.
private struct CellSheet: View {
    let cell: CoverageCell
    let days: Int

    var body: some View {
        NavigationStack {
            List { RadarRows {
                Section {
                    LabeledContent(tr("cell.receptions"), value: "\(cell.count)")
                    LabeledContent(tr("cell.bestSnr"), value: cell.hasSig ? String(format: "%.2f dB", cell.bestSnr ?? 0) : tr("cell.noSig"))
                    LabeledContent(tr("cell.id"), value: cell.cell).font(.caption.monospaced())
                } footer: {
                    Text(tr("cov.legend.fmt", days))
                }
                Section(tr("cell.nodes")) {
                    ForEach(Array(cell.nodes.enumerated()), id: \.offset) { _, n in
                        HStack {
                            Rectangle().fill(Theme.snr(n.snr)).frame(width: 7, height: 7)
                            Text(n.label).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(n.snr.map { String(format: "%.2f dB", $0) } ?? tr("cell.noSig")).font(.caption.monospacedDigit()).foregroundStyle(Theme.snr(n.snr))
                            Text("×\(n.count)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                        }
                    }
                    if cell.nodesTruncated { Text(tr("cell.more")).font(.footnote).foregroundStyle(Theme.muted) }
                }
            }}
.radarList()
            .navigationTitle(tr("cell.title"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
