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
                // (the viewer on a Mac has no position to follow)
                if !Viewer.on {
                Button { model.liveMap.followNow(); model.mapLocateTapped() } label: {
                    Image(systemName: model.mapFollow ? "location.fill" : "location")
                        .font(.title3)
                        .frame(width: 22, height: 22)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(tr("map.follow"))
                Button { model.mapHeadingUp.toggle(); model.liveMap.followNow(); model.mapLocateTapped() } label: {
                    Image(systemName: model.mapHeadingUp ? "location.north.line.fill" : "location.north.line")
                        .font(.title3)
                        .frame(width: 22, height: 22)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                        .foregroundStyle(model.mapHeadingUp ? Theme.accent : .primary)
                }
                .accessibilityLabel(tr("map.headingUp"))
                .accessibilityValue(model.mapHeadingUp ? tr("map.headingUp.on") : tr("map.headingUp.off"))
                }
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
        // A tapped link: both names, what CoreScope knows of it, and a button to see both.
        .overlay(alignment: .topLeading) {
            if let l = coverage.selectedLink {
                LinkCard(link: l, fit: { coverage.fitLink() }, close: { coverage.clearLink() })
                    .padding(.leading, 12).padding(.trailing, 76).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: coverage.selectedLink)
        // Box off: an error still shows, for a few seconds.
        .onChange(of: coverage.status) { st in if coverage.statusIsError { showFlash(st) } }
        .onChange(of: coverage.nodesStatus) { st in if coverage.nodesStatusIsError { showFlash(st) } }
        .sheet(item: Binding(get: { coverage.selected.map(SelectedCell.init) }, set: { coverage.selected = $0?.cell })) { s in
            CellSheet(cell: s.cell, days: coverage.days, coverage: coverage)
                .presentationDetents([.height(320), .medium])
                .mapStaysUsable()
        }
        .sheet(item: $coverage.selectedNode) { n in
            NodeSheet(node: n, me: model.radarMe, coverage: coverage, is3D: model.map3D.on)
                .presentationDetents([.height(320), .medium])
                .mapStaysUsable()
        }
        .onAppear { coverage.visible = true; model.updateMapLocator() }
        .onDisappear { coverage.visible = false; model.saveViewerCamera(); model.updateMapLocator() }
        .onChange(of: phase) { p in
            if p == .active { coverage.scheduleLoad(delayMs: 0); coverage.loadNodes(); coverage.updateLive(); model.updateMapLocator() }
            else {
                model.mapLocator.stop()
                model.saveViewerCamera()
                if p == .background { coverage.pauseLive() }
            }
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

    /// The layers menu, in titled sections so it says what is what: CoreScope's coverage
    /// cells, its nodes with what builds on them (greyed out while the nodes are off), and
    /// what the base map shows.
    private var layerMenu: some View {
        Menu {
            Section(tr("map.sec.coverage")) {
                Picker(selection: $coverage.source) {
                    Label(tr("cov.src.off"), systemImage: "eye.slash").tag(CoverageLayer.Source.off)
                    Label(tr("cov.src.all"), systemImage: "person.3").tag(CoverageLayer.Source.all)
                    Label(tr("cov.src.mine"), systemImage: "person").tag(CoverageLayer.Source.mine)
                } label: { Label(tr("cov.src"), systemImage: "hexagon") }
                .pickerStyle(.menu)
                Picker(selection: $coverage.days) {
                    Text(tr("cov.days1")).tag(1)
                    Text(tr("cov.days7")).tag(7)
                    Text(tr("cov.days30")).tag(30)
                } label: { Label(tr("cov.period"), systemImage: "calendar") }
                .pickerStyle(.menu)
                .disabled(coverage.source == .off)
                Toggle(isOn: $coverage.gaps) { Label(tr("cov.gaps.long"), systemImage: "circle.dashed") }
                    .disabled(coverage.source == .off)
            }
            Section(tr("map.sec.nodes")) {
                Toggle(isOn: $coverage.nodes) { Label(tr("map.nodes"), systemImage: "antenna.radiowaves.left.and.right") }
                if coverage.nodes {
                    Picker(selection: $coverage.nodeLabel) {
                        Text(tr("map.nodes.label.name")).tag(NodeLabelMode.name)
                        Text(tr("map.nodes.label.hash")).tag(NodeLabelMode.hash)
                        Text(tr("map.nodes.label.both")).tag(NodeLabelMode.both)
                    } label: { Label(tr("map.nodes.label"), systemImage: "tag") }
                    .pickerStyle(.menu)
                }
                needsNodes(Toggle(isOn: $coverage.live) {
                    menuLabel(tr("map.livePackets"), coverage.nodes ? nil : tr("map.needsNodes"), "point.3.connected.trianglepath.dotted")
                })
                needsNodes(Toggle(isOn: $coverage.neighbors) {
                    menuLabel(tr("map.neighbors"), coverage.nodes ? tr("map.neighbors.hint") : tr("map.needsNodes"), "point.topleft.down.to.point.bottomright.curvepath")
                })
                needsNodes(Toggle(isOn: $coverage.links) {
                    menuLabel(tr("map.links"), coverage.nodes ? nil : tr("map.needsNodes"), "point.3.filled.connected.trianglepath.dotted")
                })
                if coverage.links {
                    Picker(selection: $coverage.linkRank) {
                        Text(tr("map.links.rank.usefulness")).tag(LinkRank.usefulness)
                        Text(tr("map.links.rank.bridge")).tag(LinkRank.bridge)
                        Text(tr("map.links.rank.redundancy")).tag(LinkRank.redundancy)
                        Text(tr("map.links.rank.traffic")).tag(LinkRank.traffic)
                        Text(tr("map.links.rank.affinity")).tag(LinkRank.affinity)
                    } label: { Label(tr("map.links.rank"), systemImage: "arrow.up.arrow.down") }
                    .pickerStyle(.menu)
                    Picker(selection: $coverage.linkTop) {
                        ForEach([10, 20, 30, 50, 75, 100, 150, 200], id: \.self) { n in Text(tr("map.links.top.fmt", n)).tag(n) }
                    } label: { Label(tr("map.links.top"), systemImage: "number") }
                    .pickerStyle(.menu)
                }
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

    /// A menu entry with a second line (what it needs, or how to use it).
    private func menuLabel(_ title: String, _ sub: String?, _ icon: String) -> some View {
        Label {
            Text(title)
            if let sub { Text(sub) }
        } icon: { Image(systemName: icon) }
    }

    private func needsNodes<V: View>(_ v: V) -> some View { v.disabled(!coverage.nodes) }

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
    @ObservedObject var coverage: CoverageLayer
    let is3D: Bool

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
                if coverage.neighbors && coverage.neighborsOf == node { neighborSection }
            }}
            .radarList()
            .navigationTitle(node.name.isEmpty ? tr("node.unnamed") : node.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

extension NodeSheet {
    /// The node's direct neighbours, strongest first; a row with a known node opens it.
    @ViewBuilder var neighborSection: some View {
        Section {
            if let list = coverage.neighborList {
                if let e = coverage.neighborsError { Text(e).font(.footnote).foregroundStyle(Theme.amber) }
                else if list.isEmpty { Text(tr("node.neighbors.none")).font(.footnote).foregroundStyle(Theme.muted) }
                ForEach(list, id: \.pubkey) { nb in
                    Button {
                        if let n = coverage.node(nb.pubkey) { coverage.selectedNode = n; coverage.loadNeighbors(n) }
                    } label: {
                        HStack(spacing: 8) {
                            Circle().fill(Color(uiColor: NodeLayer.uiColor(role: nb.role))).frame(width: 9, height: 9)
                            Text((nb.name.isEmpty ? String(nb.pubkey.prefix(8)).uppercased() : nb.name) + (nb.ambiguous ? " ?" : ""))
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let km = nb.distanceKm { Text(RadarGeo.formatDistance(km * 1000)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }
                            Text("×\(nb.count)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                        }
                    }
                    .foregroundStyle(.primary)
                    .disabled(coverage.node(nb.pubkey) == nil)
                }
            } else {
                HStack { ProgressView(); Text(tr("node.neighbors.loading")).foregroundStyle(Theme.muted) }
            }
        } header: {
            Text(tr("node.neighbors"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("node.neighbors.footer"))
                if is3D { Text(tr("node.neighbors.los")) }
            }
        }
    }
}

private extension View {
    /// The map behind a sheet stays usable (iOS 16.4+): the neighbour lines can be seen and
    /// another node tapped without closing it. Sheets go up to half the screen, never over it.
    @ViewBuilder func mapStaysUsable() -> some View {
        if #available(iOS 16.4, *) { presentationBackgroundInteraction(.enabled(upThrough: .medium)) } else { self }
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
    @ObservedObject var coverage: CoverageLayer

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
                        // a tap opens the node on the map
                        Button { coverage.jump(to: n) } label: {
                            HStack {
                                Rectangle().fill(Theme.snr(n.snr)).frame(width: 7, height: 7)
                                Text(n.label).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(n.snr.map { String(format: "%.2f dB", $0) } ?? tr("cell.noSig")).font(.caption.monospacedDigit()).foregroundStyle(Theme.snr(n.snr))
                                Text("×\(n.count)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.muted)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!coverage.nodeList.isEmpty && coverage.node(for: n) == nil)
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

/// The card for a tapped link line: both nodes, the distance and what CoreScope says.
private struct LinkCard: View {
    let link: CoverageLayer.LinkPick
    let fit: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name(link.a)).font(.subheadline.bold()).lineLimit(1)
                    Label { Text(name(link.b)).font(.subheadline.bold()).lineLimit(1) } icon: {
                        Image(systemName: "arrow.left.and.right").font(.caption)
                    }
                    .labelStyle(.titleAndIcon)
                }
                Spacer(minLength: 4)
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("link.close"))
            }
            Text(facts).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                Button(action: fit) { Label(tr("link.fit"), systemImage: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .tint(Color(red: 1, green: 0.24, blue: 0.94))
                Text(tr("link.hint")).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(12)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(red: 1, green: 0.24, blue: 0.94).opacity(0.7), lineWidth: 1.5))
    }

    private func name(_ n: MeshNode) -> String { n.name.isEmpty ? n.hash : n.name }

    private var facts: String {
        var f = [RadarGeo.formatDistance(link.distanceKm * 1000)]
        if let nb = link.neighbor {
            f.append(tr("link.seen.fmt", String(nb.count)))
            f.append(tr("link.affinity.fmt", String(format: "%.2f", nb.score)))
        }
        if let w = link.weight { f.append(tr("link.importance.fmt", String(Int((w * 100).rounded())))) }
        return f.joined(separator: " · ")
    }
}
