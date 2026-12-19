// The Apple TV screen: a sidebar (live view, search, layers, moving the map, favourites,
// the nodes in view, settings) beside the map. Picking a node centres it and opens its
// card with the phone's tabs (details, analytics, reach). On the map a crosshair shows
// which node a click opens; see TVMapKitView for the remote.
import HexHoundKit
import MapKit
import SwiftUI

struct TVRootView: View {
    @ObservedObject var model: TVMapModel
    @Environment(\.scenePhase) private var phase
    @State private var mapFocused = false

    var body: some View {
        ZStack {
            content
            if model.liveViewOpen {
                TVLiveView(model: model, store: model.liveStats)
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
                    .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: model.liveViewOpen)
        .preferredColorScheme(model.appearance.scheme)
        // Several nodes under the crosshair: which one to open.
        .confirmationDialog(tr("choice.title"), isPresented: Binding(get: { !model.choices.isEmpty }, set: { if !$0 { model.choices = [] } }), titleVisibility: .visible) {
            ForEach(model.choices.prefix(12), id: \.pubkey) { n in
                Button(n.label(.name) + " · " + tr(n.role.isEmpty ? "role.unknown" : "role." + n.role)) { model.open(n) }
            }
        }
        // The lifecycle lives here, not in the App: SwiftUI may build the scene's content
        // on its render thread, and a main-actor closure there stopped the app (1.2.0).
        .onAppear { model.setActive(true); model.openLiveAtStartIfWanted() }
        .onChange(of: phase) { _, p in model.setActive(p == .active) }
    }

    private var content: some View {
        HStack(spacing: 0) {
            // The sidebar steps aside while a node's card is open: the map gets the room.
            if model.selected == nil {
                NavigationStack { TVSidebar(model: model) }
                    .frame(width: TVMapModel.sidebarWidth)
                    .background(TVStyle.sidebarFill)
                    .transition(.move(edge: .leading))
            }
            GeometryReader { geo in
                ZStack(alignment: .topTrailing) {
                    TVMapKitView(model: model,
                                 onFocus: { f in withAnimation(.easeOut(duration: 0.2)) { mapFocused = f } },
                                 onMenu: {
                                     if model.selected != nil { model.selected = nil } else { model.sidebarFocusRequest &+= 1 }
                                 })
                    if mapFocused {
                        TVCrosshair(hover: model.hover, label: model.hoverAll.count > 1 ? tr("choice.title.fmt", model.hoverAll.count) : model.hover.map { $0.label(model.nodeLabel) })
                            .position(x: model.selected != nil ? geo.size.width * TVMapModel.openMiddle : geo.size.width / 2,
                                      y: geo.size.height / 2)
                            .allowsHitTesting(false)
                        Text(tr("tv.map.hint"))
                            .font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 22).padding(.vertical, 10)
                            .background(.black.opacity(0.65), in: Capsule())
                            .overlay(Capsule().stroke(Theme.accent.opacity(0.4), lineWidth: 1))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .padding(.top, 40)
                            // with a card open: over the free part of the map, not under the card
                            .padding(.trailing, model.selected != nil ? TVMapModel.cardWidth + 40 : 0)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                    if let n = model.selected {
                        TVNodeCard(model: model, page: model.page, node: n)
                            .frame(width: TVMapModel.cardWidth)
                            .padding(.vertical, 40).padding(.trailing, 40)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                    if !model.status.isEmpty && !mapFocused {
                        TVStatusPill(text: model.status, error: model.statusIsError)
                            .padding(30)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(
                    Rectangle().stroke(Theme.accent.opacity(mapFocused ? 0.8 : 0), lineWidth: 4)
                        .shadow(color: Theme.accent.opacity(mapFocused ? 0.8 : 0), radius: 12)
                        .allowsHitTesting(false)
                )
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.selected?.pubkey)
        .background(Theme.bg)
        .ignoresSafeArea()
    }
}

/// HexHound's night-radar look on the TV.
enum TVStyle {
    static let sidebarFill = LinearGradient(colors: [Color.black, Theme.hex(0x04161C)], startPoint: .top, endPoint: .bottom)
    static let glow = Theme.hex(0x00E5FF)
    static let lime = Theme.hex(0xA6FF3D)
}

/// The middle of the map while it has the focus: a scope crosshair, with the node under it.
struct TVCrosshair: View {
    let hover: MeshNode?
    let label: String?

    var body: some View {
        let c = hover == nil ? TVStyle.glow : TVStyle.lime
        ZStack {
            Circle().stroke(c.opacity(0.9), lineWidth: 2).frame(width: 64, height: 64)
            ForEach(0..<4) { i in
                Capsule().fill(c).frame(width: 3, height: 16)
                    .offset(y: -40)
                    .rotationEffect(.degrees(Double(i) * 90))
            }
            Circle().fill(c).frame(width: 6, height: 6)
            if let label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.system(size: 26, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                    Text(tr("tv.map.open")).font(.system(size: 18, weight: .medium)).foregroundStyle(TVStyle.lime)
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(TVStyle.lime.opacity(0.6), lineWidth: 1))
                .fixedSize()
                .offset(x: 60, y: -70)
                .frame(width: 0, height: 0, alignment: .bottomLeading)
            }
        }
        .shadow(color: c.opacity(0.7), radius: 8)
        .animation(.easeOut(duration: 0.15), value: hover?.pubkey)
    }
}

struct TVStatusPill: View {
    let text: String
    let error: Bool

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(error ? Theme.amber : TVStyle.lime).frame(width: 10, height: 10)
                .shadow(color: error ? Theme.amber : TVStyle.lime, radius: 4)
            Text(text).font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.black.opacity(0.7), in: Capsule())
        .overlay(Capsule().stroke((error ? Theme.amber : Theme.accent).opacity(0.35), lineWidth: 1))
    }
}

extension RankedLink {
    /// The two ends (one line per pair).
    var key: String { a.pubkey + "|" + b.pubkey }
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
                Button { model.liveViewOpen = true } label: {
                    TVLiveButtonLabel(focused: focus == "live")
                }
                .focused($focus, equals: "live")
                NavigationLink { TVSearchView(model: model) } label: {
                    TVFocusLabel(title: tr("search.title"), icon: "magnifyingglass", focused: focus == "search")
                }
                .focused($focus, equals: "search")
                Button { settings = true } label: {
                    TVFocusLabel(title: tr("tab.settings"), icon: "gearshape", focused: focus == "settings")
                }
                .focused($focus, equals: "settings")
            } header: {
                TVBrandHeader(host: ConfigLoader.webOrigin(model.address), live: model.showLive || model.liveViewOpen)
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
        .onChange(of: model.sidebarFocusRequest) { _, _ in focus = "live" }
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

/// The name in the scope's colours, the server, and a dot while live packets run.
struct TVBrandHeader: View {
    let host: String
    let live: Bool

    var body: some View {
        HStack(spacing: 18) {
            TVHexLogo().frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text("HEXHOUND")
                    .font(.system(size: 40, weight: .heavy, design: .monospaced))
                    .foregroundStyle(TVStyle.glow)
                    .shadow(color: TVStyle.glow.opacity(0.8), radius: 10)
                HStack(spacing: 8) {
                    if live {
                        Circle().fill(TVStyle.lime).frame(width: 9, height: 9).shadow(color: TVStyle.lime, radius: 4)
                    }
                    Text(host.isEmpty ? tr("tv.noServer") : host.replacingOccurrences(of: "https://", with: ""))
                        .font(.system(size: 20, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
        }
        .textCase(nil)
        .padding(.top, 30).padding(.bottom, 16)
    }
}

/// A hexagon with a radar sweep, drawn (the app icon's mark).
struct TVHexLogo: View {
    var body: some View {
        Canvas { ctx, size in
            let r = min(size.width, size.height) / 2 - 3
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            var hex = Path()
            for i in 0..<6 {
                let a = Double.pi / 180 * (60 * Double(i) - 90)
                let p = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
                i == 0 ? hex.move(to: p) : hex.addLine(to: p)
            }
            hex.closeSubpath()
            ctx.fill(hex, with: .color(.black))
            for f in [0.35, 0.7] {
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r * f, y: c.y - r * f, width: 2 * r * f, height: 2 * r * f)),
                           with: .color(TVStyle.glow.opacity(0.35)), lineWidth: 1.5)
            }
            var wedge = Path()
            wedge.move(to: c)
            wedge.addArc(center: c, radius: r * 0.85, startAngle: .degrees(-80), endAngle: .degrees(-20), clockwise: false)
            wedge.closeSubpath()
            ctx.fill(wedge, with: .color(TVStyle.glow.opacity(0.35)))
            ctx.stroke(hex, with: .color(TVStyle.glow), lineWidth: 3)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x + r * 0.3, y: c.y - r * 0.5, width: 7, height: 7)), with: .color(TVStyle.lime))
        }
        .shadow(color: TVStyle.glow.opacity(0.7), radius: 8)
    }
}

/// The sidebar's first row: the way into the live view.
struct TVLiveButtonLabel: View {
    let focused: Bool

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(focused ? Color.black : TVStyle.lime)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("tv.live.title")).font(.system(size: 30, weight: .bold))
                Text(tr("tv.live.sub")).font(.system(size: 20)).opacity(0.75)
            }
            .foregroundStyle(focused ? Color.black : Color.white)
        }
        .padding(.vertical, 6)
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
                RoleBadge(role: node.role, size: 30)
                    .shadow(color: Theme.role(node.role).opacity(0.8), radius: 4)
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
            HStack(spacing: 18) {
                ZStack {
                    Circle().fill(Theme.role(node.role).opacity(0.25)).frame(width: 52, height: 52)
                    RoleBadge(role: node.role, size: 38)
                        .shadow(color: Theme.role(node.role), radius: 8)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name.isEmpty ? tr("node.unnamed") : node.name).font(.system(size: 38, weight: .bold)).lineLimit(1)
                    Text(tr(node.role.isEmpty ? "role.unknown" : "role." + node.role) + " · " + node.hash)
                        .font(.system(size: 22, weight: .medium, design: .monospaced)).foregroundStyle(Theme.muted)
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
        .background(
            RoundedRectangle(cornerRadius: 28)
                .fill(LinearGradient(colors: [Theme.card.opacity(0.97), Color.black.opacity(0.95)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: 28).stroke(Theme.accent.opacity(0.45), lineWidth: 1.5))
        .shadow(color: Theme.accent.opacity(0.25), radius: 30)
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
