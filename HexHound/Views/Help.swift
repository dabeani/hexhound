// The "?" everywhere: a small button beside a setting, a section or a menu that opens an
// overlay saying what that function does, when to use it and what it costs. The texts are
// `help.<id>` in l10n/strings.py (six languages); the title is the function's own label.
// Shared with the Apple TV app.
import SwiftUI

/// One explained function.
struct HelpTopic: Identifiable, Hashable {
    let id: String
    /// The function's own label key (the title in the overlay).
    let titleKey: String

    init(_ id: String, _ titleKey: String) { self.id = id; self.titleKey = titleKey }

    var title: String { tr(titleKey) }
    /// help.<id> (built, so l10n/build.py does not take "help." for a key of its own)
    var text: String { let key = "help." + id; return tr(key) }
}

/// The "?" button. One topic, or several (a whole menu or section explained at once).
struct HelpButton: View {
    let topics: [HelpTopic]
    var title: String?
    @State private var open = false

    init(_ topic: HelpTopic) { topics = [topic] }
    init(_ topics: [HelpTopic], title: String? = nil) { self.topics = topics; self.title = title }

    var body: some View {
        Button { open = true } label: {
            Image(systemName: "questionmark.circle")
                .imageScale(.large)
                .foregroundStyle(Theme.accent)
                #if !os(tvOS)
                .frame(minWidth: 30, minHeight: 30)
                .contentShape(Rectangle())
                #endif
        }
        #if os(tvOS)
        .buttonStyle(.plain)
        #else
        .buttonStyle(.borderless)
        #endif
        .accessibilityLabel(tr("help.button.fmt", title ?? topics.first?.title ?? ""))
        .sheet(isPresented: $open) { HelpSheet(topics: topics, title: title) }
    }
}

/// The overlay: each topic's title and text; "Done" closes it. Set off from the page behind
/// it (a raised surface with a cyan edge), in a plain, larger type that is easy to read.
struct HelpSheet: View {
    let topics: [HelpTopic]
    var title: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(topics) { t in
                        VStack(alignment: .leading, spacing: 8) {
                            if topics.count > 1 || title != nil {
                                Text(t.title)
                                    .font(.headline)
                                    .foregroundStyle(Theme.accent)
                            }
                            Text(t.text)
                                .font(.system(.body, design: .default))
                                .lineSpacing(4)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
                        #if os(tvOS)
                        .focusable()   // the remote scrolls a long text by moving through it
                        #endif
                    }
                }
                .padding()
            }
            .background(Theme.raised)
            .navigationTitle(title ?? topics.first?.title ?? "")
            #if !os(tvOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Label(title ?? topics.first?.title ?? "", systemImage: "questionmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .foregroundStyle(Theme.accent)
                }
                ToolbarItem(placement: .confirmationAction) { Button(tr("help.done")) { dismiss() }.fontWeight(.semibold) }
            }
        }
        #if !os(tvOS)
        .overlay(alignment: .top) { Rectangle().fill(Theme.accent).frame(height: 3).ignoresSafeArea() }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .modifier(RaisedSheet())
        #endif
    }
}

#if !os(tvOS)
/// The sheet's own colour (iOS 16.4+), so it stands off the page behind it.
private struct RaisedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) { content.presentationBackground(Theme.raised).presentationCornerRadius(22) } else { content }
    }
}
#endif

extension View {
    /// This row with a "?" at its end.
    func helpButton(_ topic: HelpTopic) -> some View {
        HStack(spacing: 8) {
            self
            HelpButton(topic)
        }
    }
}

/// A section header with a "?" at its end.
struct HelpHeader: View {
    let title: String
    let topics: [HelpTopic]

    init(_ title: String, _ topic: HelpTopic) { self.title = title; topics = [topic] }
    init(_ title: String, _ topics: [HelpTopic]) { self.title = title; self.topics = topics }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            HelpButton(topics, title: topics.count > 1 ? title : nil).textCase(nil)
        }
    }
}

/// Every explained function, by where it is.
extension HelpTopic {
    // Settings and setup
    static let companion = HelpTopic("companion", "set.companion")
    static let autoConnect = HelpTopic("autoConnect", "set.autoConnect")
    static let broker = HelpTopic("broker", "set.broker")
    static let verifyTLS = HelpTopic("verifyTLS", "set.verifyTLS")
    static let corescope = HelpTopic("corescope", "cs.title")
    static let csPicker = HelpTopic("csPicker", "csdir.button")
    static let connTest = HelpTopic("connTest", "test.button")
    static let importAddress = HelpTopic("importAddress", "setup.import.header")
    static let account = HelpTopic("account", "set.account")
    static let fullRfLog = HelpTopic("fullRfLog", "feat.fullRfLog")
    static let rfSampler = HelpTopic("rfSampler", "feat.rfSampler")
    static let regionDiscovery = HelpTopic("regionDiscovery", "feat.regionDiscovery")
    static let nodeNames = HelpTopic("nodeNames", "feat.nodeNames")
    static let verifyAdverts = HelpTopic("verifyAdverts", "feat.verifyAdverts")
    static let discover = HelpTopic("discover", "feat.discover")
    static let discoverTiming = HelpTopic("discoverTiming", "feat.discoverEvery")
    static let uplinkPing = HelpTopic("uplinkPing", "feat.uplinkPing")
    static let pingChannel = HelpTopic("pingChannel", "feat.pingChannel")
    static let pingScope = HelpTopic("pingScope", "feat.pingScope")
    static let uploads = HelpTopic("uploads", "set.uploads")
    static let sound = HelpTopic("sound", "set.sound")
    static let autoDriveMode = HelpTopic("autoDriveMode", "set.autoDriveMode")
    static let haptics = HelpTopic("haptics", "set.haptics")
    static let buzzFirstEver = HelpTopic("buzzFirstEver", "set.buzz.firstEver")
    static let buzzCells = HelpTopic("buzzCells", "set.buzz.cells")
    static let buzzNodes = HelpTopic("buzzNodes", "set.buzz.nodes")
    static let msgNotify = HelpTopic("msgNotify", "set.msgNotify")
    static let linkLoss = HelpTopic("linkLoss", "set.linkLoss")
    static let bgGps = HelpTopic("bgGps", "set.bgGps")
    static let verbose = HelpTopic("verbose", "set.verbose")
    static let shareLog = HelpTopic("shareLog", "set.shareLog")
    static let debugLog = HelpTopic("debugLog", "log.title")
    static let advanced = HelpTopic("advanced", "set.advanced")
    static let viewer = HelpTopic("viewer", "viewer.title")
    static let appearance = HelpTopic("appearance", "set.appearance")
    static let coffee = HelpTopic("coffee", "set.coffee")
    static let radarMap = HelpTopic("radarMap", "set.radarMap")
    static let observer = HelpTopic("observer", "set.observer")
    static let observerRegion = HelpTopic("observerRegion", "set.observerRegion")
    static let mqttSF = HelpTopic("mqttSF", "set.mqttSF")
    static let watchApp = HelpTopic("watchApp", "set.watch")
    // Map
    static let covSource = HelpTopic("covSource", "cov.src")
    static let covPeriod = HelpTopic("covPeriod", "cov.period")
    static let gaps = HelpTopic("gaps", "cov.gaps.long")
    static let nodes = HelpTopic("nodes", "map.nodes")
    static let nodeChoice = HelpTopic("nodeChoice", "choice.title")
    static let nodeLabel = HelpTopic("nodeLabel", "map.nodes.label")
    static let cluster = HelpTopic("cluster", "map.cluster")
    static let livePackets = HelpTopic("livePackets", "map.livePackets")
    static let neighbors = HelpTopic("neighbors", "map.neighbors")
    static let links = HelpTopic("links", "map.links")
    static let showOnMap = HelpTopic("showOnMap", "map.show")
    static let map3d = HelpTopic("map3d", "map.3d")
    static let mapLook = HelpTopic("mapLook", "map.look")
    static let follow = HelpTopic("follow", "map.follow")
    static let headingUp = HelpTopic("headingUp", "map.headingUp")
    static let search = HelpTopic("search", "search.title")
    static let tvMove = HelpTopic("tvMove", "tv.move")
    static let tvMapLook = HelpTopic("tvMapLook", "map.look")
    static let tvLive = HelpTopic("tvLive", "tv.live.title")
    static let tvStartLive = HelpTopic("tvStartLive", "tv.live.atStart")
    static let legend = HelpTopic("legend", "legend.title")
    // Coverage prediction (PredictViews)
    static let predict = HelpTopic("predict", "pred.title")
    static let predRadio = HelpTopic("predRadio", "pred.settings")
    static let predProfile = HelpTopic("predProfile", "pred.profile")
    static let predCompare = HelpTopic("predCompare", "pred.compare")

    /// Every topic (tests: each has a title and a text in every language).
    static let all: [HelpTopic] = [companion, autoConnect, broker, verifyTLS, corescope, csPicker, connTest, importAddress, account,
                                   fullRfLog, rfSampler, regionDiscovery, nodeNames, verifyAdverts, discover, discoverTiming, uplinkPing, pingChannel, pingScope,
                                   uploads, sound, autoDriveMode, haptics, buzzFirstEver, buzzCells, buzzNodes, msgNotify, linkLoss, bgGps, verbose, shareLog, debugLog, advanced,
                                   viewer, appearance, coffee, radarMap, observer, observerRegion, mqttSF, watchApp, covSource, covPeriod, gaps, nodes, nodeChoice, nodeLabel, cluster, livePackets, neighbors, links, showOnMap,
                                   map3d, mapLook, follow, headingUp, search, tvMove, tvMapLook, tvLive, tvStartLive, legend,
                                   predict, predRadio, predProfile, predCompare]

    /// The phone's layers menu, explained at once.
    static let layersMenu: [HelpTopic] = [covSource, covPeriod, gaps, nodes, nodeChoice, nodeLabel, cluster, livePackets, neighbors, links, mapLook, showOnMap]
    /// The Apple TV's sidebar (its own layers, and moving the map with the remote).
    static let tvSidebar: [HelpTopic] = [tvLive, tvMove, legend, covPeriod, gaps, nodes, nodeChoice, cluster, nodeLabel, neighbors, links, livePackets, tvMapLook, search]
    /// The 3D menu and the map's buttons (the Mac viewer has no GPS to follow or turn by).
    static let mapButtons: [HelpTopic] = [follow, headingUp, search, legend, map3d, mapLook]
    static func mapButtons(viewer: Bool) -> [HelpTopic] { viewer ? mapButtons.filter { $0 != follow && $0 != headingUp } : mapButtons }
}
