// Map: this session's live hexes over the coverage CoreScope already knows, with the
// follow-GPS and heading-up buttons, the 3D view (tap: on/off, hold: what it shows), the
// coverage layer menu, its status and a detail sheet per cell.
import HexHoundKit
import SwiftUI

struct MapScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        MapContent(model: model, coverage: model.coverage, predict: model.predict)
    }
}

private struct MapContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var coverage: CoverageLayer
    @ObservedObject var predict: PredictionModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LiveMapView(map: model.liveMap, is3D: model.map3D.on).ignoresSafeArea(edges: .top)
                .background { MapKeys(map: model.liveMap) }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "mapProbe") {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    Text(model.liveMap.probe).font(.caption2.monospaced()).accessibilityIdentifier("mapProbe")
                }
                .frame(maxWidth: .infinity, alignment: .center).allowsHitTesting(false)
            }
            #endif
            if !model.map3D.dark && scheme == .dark {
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
                    // cyan and filled while the map follows you; an outline once moved away by hand
                    Image(systemName: model.mapFollow ? "location.fill" : "location")
                        .font(.title3)
                        .frame(width: 22, height: 22)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                        .foregroundStyle(model.mapFollow ? Theme.accent : .primary)
                }
                .accessibilityLabel(tr("map.follow"))
                .accessibilityValue(model.mapFollow ? tr("map.headingUp.on") : tr("map.follow.off"))
                // heading-up turns the map where it is; it does not jump to "you" (that is the follow button)
                Button { model.mapHeadingUp.toggle(); model.mapLocateTapped() } label: {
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
                Button { openSheet { searching = true } } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .frame(width: 22, height: 22)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(tr("search.title"))
                // what the colours, dots and lines mean
                Button { openSheet { legendOpen = true } } label: {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.title3)
                        .frame(width: 22, height: 22)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(tr("legend.title"))
                // Their own views, redrawn only when what they show changes: the screen
                // redraws about once a second while driving, and an open menu rebuilt under
                // the finger jumped while it was being scrolled.
                View3DMenu(model: model, look: model.map3D).equatable()
                LayerMenu(model: model, coverage: coverage, now: LayerMenu.Snapshot(coverage, model.mapShow, model.map3D.style)).equatable()
                    .overlay(alignment: .bottomLeading) { LoadingDot(coverage: coverage) }
            }
            .padding()
        }
        // No base map (no network): say so, it comes back on its own.
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if model.mapOffline {
                    Label(tr("map.offline"), systemImage: "wifi.slash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.amber)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .transition(.opacity)
                        .accessibilityAddTraits(.isStaticText)
                }
                if mouseTip { mouseTipCard }
                if model.settings.corescopeUrl.isEmpty && !model.showcase { noMapCard }
            }
            .padding(.top, 8)
        }
        .animation(.easeInOut(duration: 0.25), value: mouseTip)
        .animation(.easeInOut(duration: 0.25), value: model.mapOffline)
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
                LinkCard(link: l, is3D: model.map3D.on, fit: { coverage.fitLink() }, close: { coverage.clearLink() },
                         open: { coverage.open($0) })
                    .padding(.leading, 12).padding(.trailing, 76).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: coverage.selectedLink)
        // The repeater coverage tool: its panel while a prediction is shown, and the terrain
        // profile to a tapped point.
        .overlay(alignment: .topLeading) {
            if predict.active && coverage.selectedLink == nil && predict.phase != .idle {
                PredictPanel(predict: predict)
                    .frame(maxWidth: 380)
                    .padding(.leading, 12).padding(.trailing, 76).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: predict.active)
        .sheet(isPresented: $predict.showProfile, onDismiss: { predict.profileClosed() }) {
            TerrainProfileView(predict: predict)
                .presentationDetents([.medium, .large])
                .mapStaysUsable()
        }
        .sheet(isPresented: $legendOpen) {
            LegendSheet(capture: !Viewer.on, days: coverage.days).presentationDetents([.medium, .large])
        }
        // The picked node opens once the search has fully gone, keyboard included: its
        // sheet coming up while the keyboard was still leaving crashed UIKit.
        .sheet(isPresented: $searching, onDismiss: {
            guard let n = searchPick else { return }
            searchPick = nil
            _ = coverage.closeSheets(keepNode: true)
            coverage.open(n)
        }) {
            NodeSearch(coverage: coverage) { n in
                searchPick = n
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                searching = false
            }
            .presentationDetents([.medium, .large])
        }
        // Box off: an error still shows, for a few seconds.
        .onChange(of: coverage.status) { st in if coverage.statusIsError { showFlash(st) } }
        .onChange(of: coverage.nodesStatus) { st in if coverage.nodesStatusIsError { showFlash(st) } }
        // Zoomed out into groups: say once why the live packets stopped.
        .onChange(of: coverage.grouped) { g in if g && coverage.live { showFlash(tr("map.live.grouped")) } }
        .sheet(item: Binding(get: { coverage.selected.map(SelectedCell.init) }, set: { coverage.selected = $0?.cell })) { s in
            CellSheet(cell: s.cell, days: coverage.days, coverage: coverage)
                .presentationDetents([.height(320), .medium])
                .mapStaysUsable()
        }
        .sheet(item: $coverage.choices, onDismiss: { coverage.choicesClosed() }) { c in
            NodeChoiceSheet(coverage: coverage, nodes: c.nodes)
                .presentationDetents([.height(320), .medium])
                .presentationDragIndicator(.visible)
                .mapStaysUsable()
        }
        .sheet(item: $coverage.selectedNode) { n in
            NodeSheet(node: n, me: model.radarMe, coverage: coverage, page: coverage.page, predict: predict, is3D: model.map3D.on)
                // opens small; drag up to half, then to full screen for the tabs' charts and tables
                .presentationDetents(Self.debugTall ? [.large] : [.height(320), .medium, .large])
                .presentationDragIndicator(.visible)
                .mapStaysUsable()
        }
        .onAppear {
            coverage.visible = true; model.liveMap.offScreen = false; model.updateMapLocator()
            #if DEBUG
            if UserDefaults.standard.string(forKey: "mapSearch") != nil { searching = true }
            if UserDefaults.standard.bool(forKey: "mapLegend") { legendOpen = true }
            #endif
        }
        .onDisappear { coverage.visible = false; model.liveMap.offScreen = true; model.saveViewerCamera(); model.updateMapLocator() }
        .onChange(of: phase) { p in
            if p == .active { coverage.scheduleLoad(delayMs: 0); coverage.loadNodes(); coverage.updateLive(); model.updateMapLocator() }
            else {
                model.mapLocator.stop()
                model.saveViewerCamera()
                if p == .background { coverage.pauseLive() }
            }
        }
    }

    @State private var flash: String?
    #if DEBUG
    static let debugTall = UserDefaults.standard.bool(forKey: "sheetTall")
    #else
    static let debugTall = false
    #endif
    @State private var searching = false
    @State private var searchPick: MeshNode?

    /// Opens one of the map's own sheets (search, legend). The map stays usable under a
    /// node's, cell's or profile's sheet: that one closes first and this one follows once
    /// it has gone (two sheets at once crashed UIKit).
    private func openSheet(_ open: @escaping () -> Void) {
        let wait = coverage.closeSheets()
        Task { @MainActor in
            if wait { await MapSheets.gone() }
            open()
        }
    }
    @State private var legendOpen = false
    /// The Mac's first map: how the mouse works, until closed once.
    @AppStorage("hexhound.mouseTipSeen") private var mouseTipSeen = false
    private var mouseTip: Bool { Viewer.on && !mouseTipSeen }

    /// No CoreScope address: the map has nothing of the mesh to show. Say why, and where to fix it.
    private var noMapCard: some View {
        Button { model.tab = .settings; model.settingsJump = "corescope" } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "map").font(.title3).foregroundStyle(Theme.amber)
                Text(tr("map.empty")).font(.footnote).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: 460)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 70)
    }

    private var mouseTipCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "computermouse").font(.title3).foregroundStyle(Theme.accent)
            Text(tr("mouse.tip")).font(.footnote).fixedSize(horizontal: false, vertical: true)
            Button { mouseTipSeen = true } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel(tr("map.infoBar.close"))
        }
        .padding(.leading, 12).padding(.vertical, 6)
        .frame(maxWidth: 460)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 70)
        .transition(.opacity)
    }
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
            if coverage.live && coverage.grouped {
                Text(tr("map.live.grouped")).foregroundStyle(.secondary)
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

/// 3D view (terrain raised, as on map.meshcore.io): a tap switches it; a long press opens
/// the options (3D buildings, hex columns, dark or light map). Redrawn only when the look
/// changes, so an open menu holds still.
private struct View3DMenu: View, Equatable {
    let model: AppModel
    let look: Map3D

    nonisolated static func == (a: Self, b: Self) -> Bool { a.look == b.look }
    @State private var helpOpen = false

    private func set<T>(_ k: WritableKeyPath<Map3D, T>) -> Binding<T> {
        Binding(get: { model.map3D[keyPath: k] }, set: { model.map3D[keyPath: k] = $0 })
    }

    var body: some View {
        Menu {
            Toggle(tr("map.3d"), isOn: set(\.on))
            Toggle(isOn: set(\.buildings)) { Label(tr("map.3d.buildings"), systemImage: "building.2") }
                .disabled(!look.on)
            Toggle(isOn: set(\.columns)) { Label(tr("map.3d.columns"), systemImage: "chart.bar.fill") }
                .disabled(!look.on)
            MapStylePicker(model: model)
            Section {
                Button { helpOpen = true } label: { Label(tr("help.menu"), systemImage: "questionmark.circle") }
            }
        } label: {
            Text("3D")
                .font(.system(.callout, design: .monospaced).weight(.heavy))
                .frame(width: 22, height: 22)
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
                .foregroundStyle(look.on ? Theme.accent : .primary)
        } primaryAction: {
            model.map3D.on.toggle()
        }
        .accessibilityLabel(tr("map.3d"))
        .accessibilityValue(look.on ? tr("map.headingUp.on") : tr("map.3d.off"))
        .accessibilityHint(tr("map.3d.hint"))
        .sheet(isPresented: $helpOpen) { HelpSheet(topics: HelpTopic.mapButtons(viewer: Viewer.on), title: tr("help.mapButtons")) }
    }
}

/// Coverage loading: a small spinner beside the layers button, outside the menu, so the
/// open menu does not change with every reload.
private struct LoadingDot: View {
    @ObservedObject var coverage: CoverageLayer
    var body: some View {
        if coverage.loading {
            ProgressView()
                .controlSize(.mini)
                .padding(3)
                .background(.ultraThinMaterial, in: Circle())
                .offset(x: -4, y: 4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The base map, in both map menus: dark, light or topographic.
private struct MapStylePicker: View {
    let model: AppModel
    var body: some View {
        Picker(selection: Binding(get: { model.map3D.style }, set: { model.map3D.style = $0 })) {
            ForEach(MapStyle.allCases) { s in Label(tr(s.titleKey), systemImage: s.icon).tag(s) }
        } label: { Label(tr("map.look"), systemImage: "map") }
        .pickerStyle(.menu)
    }
}

/// The layers menu. Redrawn only when one of its settings changes (Snapshot), so an open
/// menu holds still while the map and the counters change underneath.
private struct LayerMenu: View, Equatable {
    let model: AppModel
    let coverage: CoverageLayer
    let now: Snapshot

    struct Snapshot: Equatable {
        var source: CoverageLayer.Source, days: Int, gaps: Bool, nodes: Bool, nodeLabel: NodeLabelMode
        var cluster: Bool, live: Bool, grouped: Bool, neighbors: Bool, links: Bool, linkRank: LinkRank, linkTop: Int
        // (not `loading`: it flips with every reload while driving, and each flip rebuilt the
        // open menu under the finger, so it could hardly be scrolled; the spinner sits outside)
        var infoBar: Bool, show: MapShow, style: MapStyle
        @MainActor init(_ c: CoverageLayer, _ show: MapShow, _ style: MapStyle) {
            source = c.source; days = c.days; gaps = c.gaps; nodes = c.nodes; nodeLabel = c.nodeLabel
            cluster = c.cluster; live = c.live; grouped = c.grouped; neighbors = c.neighbors; links = c.links; linkRank = c.linkRank
            linkTop = c.linkTop; infoBar = c.infoBar; self.show = show; self.style = style
        }
    }

    nonisolated static func == (a: Self, b: Self) -> Bool { a.now == b.now }
    @State private var helpOpen = false

    private func bind<T>(_ k: ReferenceWritableKeyPath<CoverageLayer, T>) -> Binding<T> {
        Binding(get: { coverage[keyPath: k] }, set: { coverage[keyPath: k] = $0 })
    }
    private func show(_ k: WritableKeyPath<MapShow, Bool>) -> Binding<Bool> {
        Binding(get: { model.mapShow[keyPath: k] }, set: { model.mapShow[keyPath: k] = $0 })
    }

    /// The layers menu, in titled sections so it says what is what: CoreScope's coverage
    /// cells, its nodes with what builds on them (greyed out while the nodes are off), and
    /// what the base map shows.
    var body: some View {
        Menu {
            Section(tr("map.sec.coverage")) {
                Picker(selection: bind(\.source)) {
                    Label(tr("cov.src.off"), systemImage: "eye.slash").tag(CoverageLayer.Source.off)
                    Label(tr("cov.src.all"), systemImage: "person.3").tag(CoverageLayer.Source.all)
                    // "Only mine" needs a companion: the Mac viewer has none
                    if !Viewer.on { Label(tr("cov.src.mine"), systemImage: "person").tag(CoverageLayer.Source.mine) }
                } label: { Label(tr("cov.src"), systemImage: "hexagon") }
                .pickerStyle(.menu)
                Picker(selection: bind(\.days)) {
                    Text(tr("cov.days1")).tag(1)
                    Text(tr("cov.days7")).tag(7)
                    Text(tr("cov.days30")).tag(30)
                } label: { Label(tr("cov.period"), systemImage: "calendar") }
                .pickerStyle(.menu)
                .disabled(coverage.source == .off)
                Toggle(isOn: bind(\.gaps)) { Label(tr("cov.gaps.long"), systemImage: "circle.dashed") }
                    .disabled(coverage.source == .off)
            }
            Section(tr("map.sec.nodes")) {
                Toggle(isOn: bind(\.nodes)) { Label(tr("map.nodes"), systemImage: "antenna.radiowaves.left.and.right") }
                if coverage.nodes {
                    Picker(selection: bind(\.nodeLabel)) {
                        Text(tr("map.nodes.label.name")).tag(NodeLabelMode.name)
                        Text(tr("map.nodes.label.hash")).tag(NodeLabelMode.hash)
                        Text(tr("map.nodes.label.both")).tag(NodeLabelMode.both)
                    } label: { Label(tr("map.nodes.label"), systemImage: "tag") }
                    .pickerStyle(.menu)
                    Toggle(isOn: bind(\.cluster)) { menuLabel(tr("map.cluster"), tr("map.cluster.sub"), "circle.grid.3x3.circle") }
                }
                needsNodes(Toggle(isOn: bind(\.live)) {
                    menuLabel(tr("map.livePackets"), !coverage.nodes ? tr("map.needsNodes") : coverage.live && coverage.grouped ? tr("map.live.grouped") : nil,
                              "point.3.connected.trianglepath.dotted")
                })
                needsNodes(Toggle(isOn: bind(\.neighbors)) {
                    menuLabel(tr("map.neighbors"), coverage.nodes ? tr("map.neighbors.hint") : tr("map.needsNodes"), "point.topleft.down.to.point.bottomright.curvepath")
                })
                needsNodes(Toggle(isOn: bind(\.links)) {
                    menuLabel(tr("map.links"), coverage.nodes ? nil : tr("map.needsNodes"), "point.3.filled.connected.trianglepath.dotted")
                })
                if coverage.links {
                    Picker(selection: bind(\.linkRank)) {
                        Text(tr("map.links.rank.usefulness")).tag(LinkRank.usefulness)
                        Text(tr("map.links.rank.bridge")).tag(LinkRank.bridge)
                        Text(tr("map.links.rank.redundancy")).tag(LinkRank.redundancy)
                        Text(tr("map.links.rank.traffic")).tag(LinkRank.traffic)
                        Text(tr("map.links.rank.affinity")).tag(LinkRank.affinity)
                    } label: { Label(tr("map.links.rank"), systemImage: "arrow.up.arrow.down") }
                    .pickerStyle(.menu)
                    Picker(selection: bind(\.linkTop)) {
                        ForEach([10, 20, 30, 50, 75, 100, 150, 200], id: \.self) { n in Text(tr("map.links.top.fmt", n)).tag(n) }
                    } label: { Label(tr("map.links.top"), systemImage: "number") }
                    .pickerStyle(.menu)
                }
            }
            Section(tr("map.show")) {
                MapStylePicker(model: model)
                Group {
                Toggle(isOn: show(\.peaks)) { Label(tr("map.show.peaks"), systemImage: "mountain.2") }
                Toggle(isOn: show(\.places)) { Label(tr("map.show.places"), systemImage: "character.textbox") }
                Toggle(isOn: show(\.roads)) { Label(tr("map.show.roads"), systemImage: "road.lanes") }
                Toggle(isOn: show(\.borders)) { Label(tr("map.show.borders"), systemImage: "square.dashed") }
                }
                .disabled(!now.style.hasParts)   // the topographic map comes as finished pictures
                Toggle(isOn: bind(\.infoBar)) { Label(tr("map.show.infoBar"), systemImage: "text.below.photo") }
            }
            Section {
                Button { helpOpen = true } label: { Label(tr("help.menu"), systemImage: "questionmark.circle") }
            }
        } label: {
            Image(systemName: "square.3.layers.3d")
                .font(.title3)
                .frame(width: 22, height: 22)
                .padding(10)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(tr("cov.title"))
        .sheet(isPresented: $helpOpen) { HelpSheet(topics: HelpTopic.layersMenu, title: tr("cov.title")) }
    }

    /// A menu entry with a second line (what it needs, or how to use it).
    private func menuLabel(_ title: String, _ sub: String?, _ icon: String) -> some View {
        Label {
            Text(title)
            if let sub { Text(sub) }
        } icon: { Image(systemName: icon) }
    }

    private func needsNodes<V: View>(_ v: V) -> some View { v.disabled(!coverage.nodes) }

}

extension MeshNode: @retroactive Identifiable {
    public var id: String { pubkey }
}

/// One CoreScope node: name, role in its map colour, where it is and how far.
private struct NodeSheet: View {
    let node: MeshNode
    let me: LatLon?
    @ObservedObject var coverage: CoverageLayer
    @ObservedObject var page: NodePageModel
    let predict: PredictionModel
    let is3D: Bool

    var body: some View {
        NavigationStack {
            List { RadarRows {
                // like CoreScope's node page: details, analytics, reach
                Section {
                    Picker("", selection: $page.tab) {
                        ForEach(NodePageModel.Tab.allCases, id: \.self) { t in Text(t.title).tag(t) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                switch page.tab {
                case .details: details
                case .analytics: NodeAnalyticsView(page: page)
                case .reach: NodeReachView(page: page)
                }
            }}
            .radarList().compactTop()
            .navigationTitle(node.name.isEmpty ? tr("node.unnamed") : node.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { coverage.toggleFavorite(node) } label: {
                        Image(systemName: coverage.isFavorite(node) ? "star.fill" : "star")
                            .foregroundStyle(coverage.isFavorite(node) ? Color.yellow : Theme.muted)
                    }
                    .accessibilityLabel(coverage.isFavorite(node) ? tr("fav.remove") : tr("fav.add"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let u = NodeDetails.webURL(base: coverage.webBase, pubkey: node.pubkey), !coverage.webBase.isEmpty {
                        Link(destination: u) { Image(systemName: "safari") }
                            .accessibilityLabel(tr("node.openWeb"))
                    }
                }
            }
        }
    }

    @ViewBuilder private var details: some View {
                Section {
                    LabeledContent(tr("node.role")) {
                        HStack(spacing: 6) {
                            RoleBadge(role: node.role, size: 20)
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
                PredictSection(node: node, me: me, predict: predict, close: { coverage.selectedNode = nil })
                if let d = page.detail { NodeDetailRows(d: d, base: page.webBase) } else { PageStatus(page: page) }
                if coverage.neighbors && coverage.neighborsOf == node { neighborSection }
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
                            RoleBadge(role: nb.role, size: 18)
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
    /// A list in a small sheet starts right under the title (no empty band on top).
    @ViewBuilder func compactTop() -> some View {
        if #available(iOS 17.0, *) { contentMargins(.top, 4, for: .scrollContent).listSectionSpacing(.compact) } else { self }
    }

    /// The map behind a sheet stays usable (iOS 16.4+): the neighbour lines can be seen and
    /// another node tapped without closing it (up to half the screen; a node sheet pulled up to
    /// full screen covers the map).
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
                Section {
                    ForEach(Array(cell.nodes.enumerated()), id: \.offset) { _, n in
                        // a tap opens the node on the map
                        Button { coverage.jump(to: n) } label: {
                            HStack {
                                Rectangle().fill(Theme.snr(n.snr)).frame(width: 7, height: 7)
                                Text(n.label).lineLimit(1).truncationMode(.middle)
                                if let m = coverage.node(for: n), coverage.isNeighbor(m) {
                                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.caption).foregroundStyle(Theme.accent)
                                        .accessibilityLabel(tr("cell.neighbor"))
                                }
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
                } header: {
                    Text(tr("cell.nodes"))
                } footer: {
                    if let c = coverage.neighborsOf, coverage.neighborList?.isEmpty == false,
                       cell.nodes.contains(where: { coverage.node(for: $0).map(coverage.isNeighbor) ?? false }) {
                        Label(tr("cell.neighbor.fmt", c.name.isEmpty ? c.hash : c.name), systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
            }}
            .radarList().compactTop()
            .navigationTitle(tr("cell.title"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The card for a tapped link line: both nodes (a tap opens one), the distance, what
/// CoreScope says, and in 3D whether the terrain is in the way.
private struct LinkCard: View {
    let link: CoverageLayer.LinkPick
    let is3D: Bool
    let fit: () -> Void
    let close: () -> Void
    let open: (MeshNode) -> Void
    static let pink = Color(red: 1, green: 0.24, blue: 0.94)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    nodeButton(link.a, icon: nil)
                    nodeButton(link.b, icon: "arrow.left.and.right")
                }
                Spacer(minLength: 4)
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("link.close"))
            }
            Text(facts).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            losLine
            HStack {
                Button(action: fit) { Label(tr("link.fit"), systemImage: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .tint(Self.pink)
                Text(tr("link.hint")).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(12)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Self.pink.opacity(0.7), lineWidth: 1.5))
    }

    private func nodeButton(_ n: MeshNode, icon: String?) -> some View {
        Button { open(n) } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.caption) }
                Text(n.name.isEmpty ? n.hash : n.name).font(.subheadline.bold()).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint(tr("link.open"))
    }

    @ViewBuilder private var losLine: some View {
        if !is3D {
            Label(tr("link.los.flat"), systemImage: "mountain.2").font(.caption).foregroundStyle(.secondary)
        } else if let l = link.los, !l.pending {
            if l.clear {
                Label(tr("link.los.clear.fmt", String(l.clearanceM)), systemImage: "checkmark.circle.fill")
                    .font(.caption.bold()).foregroundStyle(Theme.accent)
            } else {
                Label(tr("link.los.blocked.fmt", String(-l.clearanceM), String(format: "%.1f", l.atKm)), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.bold()).foregroundStyle(Color(red: 1, green: 0.35, blue: 0.4))
            }
        } else {
            Label(tr("link.los.pending"), systemImage: "mountain.2").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var facts: String {
        var f = [RadarGeo.formatDistance(link.distanceKm * 1000)]
        if let nb = link.neighbor { f.append(tr("link.seen.fmt", String(nb.count))) }
        if let r = link.reach { f.append(tr("link.reach.fmt", String(r.weHear), String(r.theyHear))) }
        if let sc = link.neighbor?.score ?? link.edgeScore { f.append(tr("link.affinity.fmt", String(format: "%.2f", sc))) }
        if let w = link.weight { f.append(tr("link.importance.fmt", String(Int((w * 100).rounded())))) }
        return f.joined(separator: " · ")
    }
}

/// Find a node by name or hash; a tap opens it on the map. Empty: the starred nodes.
/// Several nodes on one spot: which one is meant.
private struct NodeChoiceSheet: View {
    @ObservedObject var coverage: CoverageLayer
    let nodes: [MeshNode]

    var body: some View {
        NavigationStack {
            List { RadarRows {
                ForEach(nodes, id: \.pubkey) { n in
                    Button { coverage.choose(n) } label: {
                        HStack(spacing: 12) {
                            RoleBadge(role: n.role, size: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(n.name.isEmpty ? tr("node.unnamed") : n.name).lineLimit(1).truncationMode(.middle)
                                Text(tr(n.role.isEmpty ? "role.unknown" : "role." + n.role) + " · " + n.hash)
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            if coverage.isFavorite(n) { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.muted)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }}
            .radarList().compactTop()
            .navigationTitle(tr("choice.title.fmt", nodes.count))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { HelpButton(.nodeChoice) } }
        }
    }
}

private struct NodeSearch: View {
    @ObservedObject var coverage: CoverageLayer
    let pick: (MeshNode) -> Void
    @State private var text = ""

    private func row(_ n: MeshNode) -> some View {
        Button { pick(n) } label: {
            HStack(spacing: 8) {
                RoleBadge(role: n.role, size: 18)
                Text(n.name.isEmpty ? tr("node.unnamed") : n.name).lineLimit(1).truncationMode(.middle)
                if coverage.isFavorite(n) { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                Spacer()
                Text(n.hash).font(.caption.monospaced()).foregroundStyle(Theme.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        NavigationStack {
            List { RadarRows {
                if coverage.nodeList.isEmpty {
                    Text(coverage.nodesStatus.isEmpty ? tr("search.loading") : coverage.nodesStatus)
                        .font(.footnote).foregroundStyle(Theme.muted)
                } else if text.trimmingCharacters(in: .whitespaces).isEmpty {
                    let favs = coverage.favoriteNodes
                    if favs.isEmpty {
                        Text(tr("search.hint.fmt", coverage.nodeList.count)).font(.footnote).foregroundStyle(Theme.muted)
                        Text(tr("fav.hint")).font(.footnote).foregroundStyle(Theme.muted)
                    } else {
                        Section(tr("fav.title")) { ForEach(favs, id: \.pubkey) { row($0) } }
                    }
                } else {
                    let hits = coverage.search(text)
                    if hits.isEmpty { Text(tr("search.none")).font(.footnote).foregroundStyle(Theme.muted) }
                    ForEach(hits, id: \.pubkey) { row($0) }
                }
            }}
            .radarList()
            .compactTop()
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("search.prompt"))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle(tr("search.title"))
            .navigationBarTitleDisplayMode(.inline)
        }
        // the nodes are what is searched: they come on with the search
        .onAppear {
            if !coverage.nodes { coverage.nodes = true }
            #if DEBUG
            if let q = UserDefaults.standard.string(forKey: "mapSearch") { text = q }
            #endif
        }
    }
}
