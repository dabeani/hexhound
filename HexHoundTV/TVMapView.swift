// The Apple TV screen: a sidebar (search, layers, moving the map, favourites, the nodes in
// view, settings) beside the map. Picking a node centres it and opens its card with the
// phone's tabs (details, analytics, reach). The remote moves focus between the sidebar,
// the map (swipe to pan it) and the card.
import HexHoundKit
import MapKit
import SwiftUI

struct TVRootView: View {
    @ObservedObject var model: TVMapModel

    var body: some View {
        content.preferredColorScheme(model.appearance.scheme)
    }

    private var content: some View {
        HStack(spacing: 0) {
            // The sidebar steps aside while a node's card is open: the map gets the room.
            if model.selected == nil {
                NavigationStack { TVSidebar(model: model) }
                    .frame(width: TVMapModel.sidebarWidth)
                    .transition(.move(edge: .leading))
            }
            ZStack(alignment: .topTrailing) {
                TVMap(model: model, clock: model.clock)
                if let n = model.selected {
                    TVNodeCard(model: model, page: model.page, node: n)
                        .frame(width: TVMapModel.cardWidth)
                        .padding(.vertical, 40).padding(.trailing, 40)
                        .transition(.move(edge: .trailing))
                }
                if !model.status.isEmpty {
                    Text(model.status)
                        .font(.caption).foregroundStyle(model.statusIsError ? Theme.amber : Theme.muted)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .background(.black.opacity(0.7), in: Capsule())
                        .padding(30)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .allowsHitTesting(false)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.selected?.pubkey)
        .background(Theme.bg)
        .ignoresSafeArea()
    }
}

// MARK: Map

struct TVMap: View {
    @ObservedObject var model: TVMapModel
    @ObservedObject var clock: TVLiveClock

    var body: some View {
        Map(position: $model.camera) {
            ForEach(model.cells, id: \.cell) { c in
                MapPolygon(coordinates: c.ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                    .foregroundStyle(Theme.snr(c.hasSig ? c.bestSnr : nil).opacity(0.33))
                    .stroke(Theme.snr(c.hasSig ? c.bestSnr : nil).opacity(0.7), lineWidth: 1)
            }
            // dead spots: grey with a dashed red edge (as on the phone)
            ForEach(model.gaps, id: \.cell) { g in
                MapPolygon(coordinates: g.ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                    .foregroundStyle(Color.gray.opacity(0.18))
                    .stroke(Color(hex: "#ff2e63").opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
            }
            // important links: CoreScope's blue, stronger ones wider and brighter
            ForEach(model.importantLinks, id: \.key) { l in
                MapPolyline(coordinates: [CLLocationCoordinate2D(latitude: l.a.lat, longitude: l.a.lon),
                                          CLLocationCoordinate2D(latitude: l.b.lat, longitude: l.b.lon)])
                    .stroke(Color(hex: "#4a9eff").opacity(0.25 + 0.55 * l.weight),
                            style: StrokeStyle(lineWidth: 1.5 * (1 + 6 * l.weight), lineCap: .round))
            }
            ForEach(model.lines) { l in
                MapPolyline(coordinates: [l.a, l.b]).stroke(l.color, lineWidth: l.width)
            }
            // live routes: solid, on a dark casing like the phone's, fading out together
            ForEach(model.livePaths) { p in
                let o = TVMapModel.liveOpacity(age: clock.now.timeIntervalSince(p.at))
                MapPolyline(coordinates: p.points)
                    .stroke(Color.black.opacity(0.6 * o), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: p.points)
                    .stroke(p.color.opacity(o), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            ForEach(model.groups) { g in
                Annotation("", coordinate: g.coordinate, anchor: .center) { TVGroupPin(count: g.count) }
            }
            ForEach(model.pins, id: \.pubkey) { n in
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: n.lat, longitude: n.lon), anchor: .center) {
                    TVPin(node: n, selected: n.pubkey == model.selected?.pubkey, favorite: model.isFavorite(n),
                          label: showLabel(n) ? n.label(model.nodeLabel) : nil)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .environment(\.colorScheme, model.dark ? .dark : .light)
        .onMapCameraChange(frequency: .onEnd) { ctx in model.cameraChanged(ctx.region) }
    }

    private func showLabel(_ n: MeshNode) -> Bool {
        n.pubkey == model.selected?.pubkey || model.isFavorite(n)
            || (model.region.map { $0.span.longitudeDelta < 0.25 } ?? false && n.role == "repeater")
    }
}

struct TVPin: View {
    let node: MeshNode
    let selected: Bool
    let favorite: Bool
    let label: String?

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                if selected { Circle().stroke(Theme.accent, lineWidth: 4).frame(width: 40, height: 40) }
                Circle().fill(Theme.role(node.role)).frame(width: size, height: size)
                    .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 2))
                if favorite { Image(systemName: "star.fill").font(.system(size: 12)).foregroundStyle(.yellow).offset(x: 14, y: -14) }
            }
            if let label {
                Text(label).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 3).lineLimit(2).fixedSize()
            }
        }
    }

    private var size: CGFloat { selected ? 24 : node.role == "repeater" ? 16 : 12 }
}

extension RankedLink {
    /// The two ends (one line per pair).
    var key: String { a.pubkey + "|" + b.pubkey }
}

/// A group of nodes when zoomed out: an orange circle with their number, bigger and
/// warmer for bigger groups (the phone's colours and steps).
struct TVGroupPin: View {
    let count: Int

    var body: some View {
        let d = 2 * 1.5 * (count >= 200 ? 25.0 : count >= 50 ? 20 : count >= 10 ? 16 : 13)
        let fill = count >= 200 ? "#F04A00" : count >= 50 ? "#DD5A06" : count >= 10 ? "#C2560A" : "#9A4A0C"
        Text("\(count)")
            .font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
            .frame(width: d, height: d)
            .background(Circle().fill(Color(hex: fill).opacity(0.85)))
            .overlay(Circle().stroke(Color(red: 1, green: 0.55, blue: 0.1).opacity(0.95), lineWidth: 2))
    }
}

// MARK: Sidebar

struct TVSidebar: View {
    @ObservedObject var model: TVMapModel
    /// Settings fill the screen: a CoreScope address is too long for the sidebar.
    @State private var settings = false
    @State private var help = false
    /// Which top link has the focus: its label goes dark on the white platter.
    @FocusState private var focus: String?

    var body: some View {
        List {
            Section {
                NavigationLink { TVSearchView(model: model) } label: {
                    TVFocusLabel(title: tr("search.title"), icon: "magnifyingglass", focused: focus == "search")
                }
                .focused($focus, equals: "search")
                Button { settings = true } label: {
                    TVFocusLabel(title: tr("tab.settings"), icon: "gearshape", focused: focus == "settings")
                }
                .focused($focus, equals: "settings")
            }
            Section(tr("tv.move")) {
                HStack(spacing: 20) {
                    pad("plus.magnifyingglass") { model.zoom(0.5) }
                    pad("minus.magnifyingglass") { model.zoom(2) }
                    pad("arrow.up") { model.pan(dx: 0, dy: 0.3) }
                }
                HStack(spacing: 20) {
                    pad("arrow.left") { model.pan(dx: -0.3, dy: 0) }
                    pad("arrow.down") { model.pan(dx: 0, dy: -0.3) }
                    pad("arrow.right") { model.pan(dx: 0.3, dy: 0) }
                }
            }
            .listRowBackground(Color.clear)
            Section(tr("tv.layers")) {
                Toggle(tr("cov.title"), isOn: $model.showCoverage)
                if model.showCoverage {
                    Picker(tr("cov.period"), selection: $model.coverageDays) {
                        Text(tr("cov.days1")).tag(1); Text(tr("cov.days7")).tag(7); Text(tr("cov.days30")).tag(30)
                    }
                }
                if model.showCoverage { Toggle(tr("cov.gaps.long"), isOn: $model.showGaps) }
                Toggle(tr("map.nodes"), isOn: $model.showNodes)
                if model.showNodes {
                    Toggle(tr("map.cluster"), isOn: $model.cluster)
                    Picker(tr("map.nodes.label"), selection: $model.nodeLabel) {
                        Text(tr("map.nodes.label.name")).tag(NodeLabelMode.name)
                        Text(tr("map.nodes.label.hash")).tag(NodeLabelMode.hash)
                        Text(tr("map.nodes.label.both")).tag(NodeLabelMode.both)
                    }
                }
                Toggle(tr("map.neighbors"), isOn: $model.showNeighbors)
                Toggle(tr("map.links"), isOn: $model.showLinks)
                if model.showLinks {
                    Picker(tr("map.links.rank"), selection: $model.linkRank) {
                        Text(tr("map.links.rank.usefulness")).tag(LinkRank.usefulness)
                        Text(tr("map.links.rank.bridge")).tag(LinkRank.bridge)
                        Text(tr("map.links.rank.redundancy")).tag(LinkRank.redundancy)
                        Text(tr("map.links.rank.traffic")).tag(LinkRank.traffic)
                        Text(tr("map.links.rank.affinity")).tag(LinkRank.affinity)
                    }
                    Picker(tr("map.links.top"), selection: $model.linkTop) {
                        ForEach([10, 20, 30, 50, 75, 100, 150, 200], id: \.self) { n in Text(tr("map.links.top.fmt", n)).tag(n) }
                    }
                }
                Toggle(tr("map.livePackets"), isOn: $model.showLive)
                if model.showLive && model.grouped {
                    Text(tr("map.live.grouped")).font(.caption).foregroundStyle(.secondary)
                }
                Picker(tr("map.look"), selection: $model.dark) {
                    Text(tr("map.style.dark")).tag(true)
                    Text(tr("map.style.light")).tag(false)
                }
                Button { help = true } label: {
                    TVFocusLabel(title: tr("help.menu"), icon: "questionmark.circle", focused: focus == "help")
                }
                .focused($focus, equals: "help")
                NavigationLink {
                    LegendView(capture: false, days: model.coverageDays, columns: true)
                        .padding(.horizontal, 80)
                        .navigationTitle(tr("legend.title"))
                } label: {
                    TVFocusLabel(title: tr("legend.title"), icon: "list.bullet.rectangle", focused: focus == "legend")
                }
                .focused($focus, equals: "legend")
            }
            if !model.favoriteNodes.isEmpty {
                Section(tr("fav.title")) {
                    ForEach(model.favoriteNodes, id: \.pubkey) { n in TVNodeRow(node: n) { model.open(n) } }
                }
            }
            let inView = model.nodesInView
            if !inView.isEmpty {
                Section(tr("tv.inView.fmt", inView.count)) {
                    ForEach(inView.prefix(60), id: \.pubkey) { n in TVNodeRow(node: n) { model.open(n) } }
                }
            }
        }
        .navigationTitle("HexHound")
        #if DEBUG
        .onAppear {
            if UserDefaults.standard.bool(forKey: "tvSettings") { settings = true }
            if UserDefaults.standard.bool(forKey: "tvHelp") { help = true }   // -tvHelp YES (screenshots)
        }
        #endif
        .sheet(isPresented: $help) { HelpSheet(topics: HelpTopic.tvSidebar, title: tr("tv.layers")) }
        .fullScreenCover(isPresented: $settings) {
            NavigationStack { TVSettingsView(model: model) }.background(Theme.bg)
        }
    }

    private func pad(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 90) }.buttonStyle(.bordered)
    }
}

/// A sidebar link: dark on the white focus platter, white otherwise (the sidebar's own
/// focus state says which; the environment's isFocused does not reach a link's label).
struct TVFocusLabel: View {
    let title: String
    let icon: String
    let focused: Bool

    var body: some View { Label(title, systemImage: icon).foregroundStyle(focused ? Color.black : Color.white) }
}

struct TVNodeRow: View {
    let node: MeshNode
    var note: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Circle().fill(Theme.role(node.role)).frame(width: 14, height: 14)
                Text(node.name.isEmpty ? tr("node.unnamed") : node.name).lineLimit(1)
                Spacer()
                Text(note ?? node.hash).font(.caption.monospaced()).foregroundStyle(Theme.muted)
            }
        }
    }
}

struct TVSearchView: View {
    @ObservedObject var model: TVMapModel
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            let hits = model.search(query)
            if query.isEmpty {
                Text(model.nodes.isEmpty ? tr("search.loading") : tr("search.hint.fmt", model.nodes.count)).foregroundStyle(Theme.muted)
            } else if hits.isEmpty {
                Text(tr("search.none")).foregroundStyle(Theme.muted)
            }
            ForEach(hits, id: \.pubkey) { n in TVNodeRow(node: n) { model.open(n); dismiss() } }
        }
        .searchable(text: $query, prompt: tr("search.prompt"))
        .navigationTitle(tr("search.title"))
    }
}

// MARK: Node card

struct TVNodeCard: View {
    @ObservedObject var model: TVMapModel
    @ObservedObject var page: NodePageModel
    let node: MeshNode

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Circle().fill(Theme.role(node.role)).frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name.isEmpty ? tr("node.unnamed") : node.name).font(.title3.bold()).lineLimit(1)
                    Text(tr(node.role.isEmpty ? "role.unknown" : "role." + node.role) + " · " + node.hash)
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button { model.toggleFavorite(node) } label: {
                    Image(systemName: model.isFavorite(node) ? "star.fill" : "star")
                        .foregroundStyle(model.isFavorite(node) ? Color.yellow : Theme.muted)
                }
                .accessibilityLabel(model.isFavorite(node) ? tr("fav.remove") : tr("fav.add"))
                Button { model.selected = nil } label: { Image(systemName: "xmark") }
                    .accessibilityLabel(tr("tv.close"))
            }
            Picker("", selection: $page.tab) {
                ForEach(NodePageModel.Tab.allCases, id: \.self) { t in Text(t.title).tag(t) }
            }
            .pickerStyle(.segmented)
            List {
                switch page.tab {
                case .details: details
                case .analytics: NodeAnalyticsView(page: page)
                case .reach: NodeReachView(page: page)
                }
            }
        }
        .padding(30)
        .background(Theme.card.opacity(0.96), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Theme.line, lineWidth: 1))
        .onExitCommand { model.selected = nil }
    }

    @ViewBuilder private var details: some View {
        Section {
            LabeledContent(tr("node.position"), value: String(format: "%.5f, %.5f", node.lat, node.lon))
            LabeledContent(tr("node.hash"), value: node.hash + (node.hashSize.map { "  (" + ($0 == 1 ? tr("node.hash.byte") : tr("node.hash.bytes.fmt", $0)) + ")" } ?? ""))
            LabeledContent(tr("node.key"), value: String(node.pubkey.prefix(16)) + "…")
        }
        if let d = page.detail { NodeDetailRows(d: d) } else { PageStatus(page: page) }
        if model.showNeighbors, let list = model.neighbors, !list.isEmpty {
            Section(tr("map.neighbors")) {
                ForEach(list.prefix(30), id: \.pubkey) { nb in
                    if let n = model.node(nb.pubkey) {
                        TVNodeRow(node: n, note: nb.distanceKm.map { String(format: "%.1f km", $0) }) { model.open(n) }
                    } else {
                        LabeledContent(nb.name.isEmpty ? String(nb.pubkey.prefix(8)) : nb.name, value: "×\(nb.count)")
                    }
                }
            }
        }
    }
}
