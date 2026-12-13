// HexHound for iOS: mobile RX coverage capture for CoreScope. A MeshCore companion
// over Bluetooth, the phone's GPS, an offline queue and MQTT to the CoreScope ingestor.
import HexHoundKit
import SwiftUI
import UIKit

@main
struct HexHoundApp: App {
    // Held, not observed: as a @StateObject every GPS fix and packet rebuilt the whole window
    // from here, which reset an open menu (the map's layers) and made Settings jump.
    // The screens observe the model themselves.
    private let model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() { Theme.applyBars() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.start() }
                .tint(Theme.accent)
                .radarType()
                #if DEBUG
                // -csPicker YES (screenshots): the CoreScope picker at once.
                .sheet(isPresented: .constant(UserDefaults.standard.bool(forKey: "csPicker"))) {
                    CoreScopePicker(http: model.http, current: "https://logger-at.meshcore.observer") { _ in }
                }
                // -helpLayers YES (screenshots): the layers menu's help overlay.
                .sheet(isPresented: .constant(UserDefaults.standard.bool(forKey: "helpLayers"))) {
                    HelpSheet(topics: HelpTopic.layersMenu, title: tr("cov.title"))
                }
                #endif
        }
        .onChange(of: scenePhase) { model.scenePhaseChanged($0) }
    }
}

/// HexHound's look: a radar scope at night. Pure black, thin cyan outlines, monospaced type.

/// A scope panel: near-black fill, a hairline cyan outline and corner ticks.
struct RadarPanel: ViewModifier {
    var padding: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.card)
            .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
            .overlay(CornerTicks().stroke(Theme.accent, lineWidth: 2))
    }
}

/// Short cyan brackets at the four corners, like a targeting frame.
struct CornerTicks: Shape {
    var len: CGFloat = 10
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
            p.move(to: CGPoint(x: x + dx * len, y: y)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + dy * len))
        }
        return p
    }
}

extension View {
    func radarPanel(padding: CGFloat = 12) -> some View { modifier(RadarPanel(padding: padding)) }

    /// Forms and lists on black, rows as dark panels with cyan separators.
    func radarList() -> some View {
        scrollContentBackground(.hidden).background(Theme.bg)
    }

    /// Monospaced type everywhere (iOS 16.1+; 16.0 keeps the system font).
    @ViewBuilder func radarType() -> some View {
        if #available(iOS 16.1, *) { fontDesign(.monospaced) } else { self }
    }
}

/// The rows of a Form/List in the panel style; wrap a list's sections in it.
struct RadarRows<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        Group { content }
            .listRowBackground(Theme.card)
            .listRowSeparatorTint(Theme.line)
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    /// The frame (tabs, banner, sheets) is redrawn only when one of these changes. Redrawn
    /// with every GPS fix and packet, it reset a menu that was open on the map back to its top.
    struct Shown: Equatable {
        var tab: Tab, linkChip: String, devicePicker: Bool, setup: Bool, driveMode: Bool, tour: Bool
        var drive: DriveSummary.ID?, backgroundTip: Bool
        @MainActor init(_ m: AppModel) {
            tab = m.tab; linkChip = m.linkChip; devicePicker = m.showDevicePicker; setup = m.showSetup
            driveMode = m.showDriveMode; tour = m.showTour; drive = m.finishedDrive?.id; backgroundTip = m.showBackgroundTip
        }
    }

    var body: some View { RootFrame(model: model, shown: Shown(model)).equatable() }
}

private struct RootFrame: View, Equatable {
    let model: AppModel
    let shown: RootView.Shown
    @Environment(\.horizontalSizeClass) private var hSize

    nonisolated static func == (a: Self, b: Self) -> Bool { a.shown == b.shown }

    private func bind<T>(_ k: ReferenceWritableKeyPath<AppModel, T>) -> Binding<T> {
        Binding(get: { model[keyPath: k] }, set: { model[keyPath: k] = $0 })
    }

    var body: some View {
        Group {
            // iPad (and large iPhones in landscape): a sidebar instead of a stretched tab bar.
            if hSize == .regular { SidebarRoot() } else { tabs }
        }
        // Red banner on every screen while the companion link is down.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.linkChip.isEmpty {
                Text(model.linkChip)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Theme.bg)
                    .overlay(alignment: .top) { Rectangle().fill(Theme.red).frame(height: 1) }
                    .accessibilityAddTraits(.isStaticText)
                    .padding(.bottom, hSize == .regular ? 0 : 50)
            }
        }
        .sheet(isPresented: bind(\.showDevicePicker), onDismiss: { model.ble.stopScan() }) {
            DevicePickerView(ble: model.ble)
        }
        .fullScreenCover(isPresented: bind(\.showSetup)) { SetupView(gps: model.gps) }
        .background {
            // A second full-screen cover needs its own anchor view.
            Color.clear.fullScreenCover(isPresented: bind(\.showDriveMode)) { DriveModeView().environmentObject(model) }
        }
        .background {
            Color.clear.fullScreenCover(isPresented: bind(\.showTour)) { TourView().environmentObject(model) }
        }
        .onOpenURL { model.handleURL($0) }
        .onAppear { model.applyAppearance() }
        .sheet(item: bind(\.finishedDrive)) { DriveSummarySheet(summary: $0) }
        .alert(tr("tip.title"), isPresented: bind(\.showBackgroundTip)) {
            Button(tr("tip.ok")) { model.backgroundTipAcknowledged() }
            Button(tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(tr("tip.msg"))
        }
    }

    private var tabs: some View {
        TabView(selection: bind(\.tab)) {
            if Viewer.on {
                // The Mac: the map and the CoreScope settings only.
                MapScreen()
                    .tabItem { Label(tr("tab.map"), systemImage: "hexagon") }
                    .tag(Tab.map)
                SettingsView()
                    .tabItem { Label(tr("tab.settings"), systemImage: "slider.horizontal.3") }
                    .tag(Tab.settings)
            } else {
            HomeView()
                .tabItem { Label(tr("tab.home"), systemImage: "scope") }
                .tag(Tab.home)
            MapScreen()
                .tabItem { Label(tr("tab.map"), systemImage: "hexagon") }
                .tag(Tab.map)
            // Built only while it is the tab on screen: hidden, its charts would redraw with
            // every frame and its timer would keep reading the companion's RSSI.
            Group {
                if model.tab == .nerd { NerdView(ble: model.ble, gps: model.gps, stats: model.nerdStore) } else { Color.clear }
            }
                .tabItem { Label(tr("tab.nerd"), systemImage: "chart.xyaxis.line") }
                .tag(Tab.nerd)
            SettingsView()
                .tabItem { Label(tr("tab.settings"), systemImage: "slider.horizontal.3") }
                .tag(Tab.settings)
            }
        }
    }
}

/// The iPad layout: the four screens in a sidebar, with the session at a glance under them.
private struct SidebarRoot: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Tab?>(get: { model.tab }, set: { if let t = $0 { model.tab = t } })) {
                if !Viewer.on { Label(tr("tab.home"), systemImage: "scope").tag(Tab.home) }
                Label(tr("tab.map"), systemImage: "hexagon").tag(Tab.map)
                if !Viewer.on { Label(tr("tab.nerd"), systemImage: "chart.xyaxis.line").tag(Tab.nerd) }
                Label(tr("tab.settings"), systemImage: "slider.horizontal.3").tag(Tab.settings)
                if Viewer.on {
                    Section { Text(tr("viewer.sidebar")).font(.footnote).foregroundStyle(Theme.muted) }
                } else {
                Section {
                    LabeledContent(tr("set.companion"), value: model.companionInfo)
                    LabeledContent(tr("home.receptions"), value: "\(model.cRx)")
                    LabeledContent(tr("home.hexCells"), value: "\(model.cHex)")
                    LabeledContent(tr("la.pending"), value: "\(model.pendingCount)")
                }
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                }
            }
            .navigationTitle("HexHound")
        } detail: {
            switch model.tab {
            case .home: HomeView()
            case .map: MapScreen()
            case .nerd: NerdView(ble: model.ble, gps: model.gps, stats: model.nerdStore)
            case .settings: SettingsView()
            }
        }
    }
}

struct DevicePickerView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var ble: BLETransport

    var body: some View {
        NavigationStack {
            List { RadarRows {
                Section {
                    if ble.discovered.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(tr("picker.searching"))
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                    ForEach(ble.discovered) { d in
                        Button { model.pickCompanion(d.id) } label: {
                            HStack {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                VStack(alignment: .leading) {
                                    Text(d.name).font(.body.weight(.semibold))
                                    if d.id == ble.rememberedCompanion() {
                                        Text(tr("picker.lastUsed")).font(.caption).foregroundStyle(Theme.ok)
                                    }
                                }
                                Spacer()
                                if d.rssi != 0 { Text("\(d.rssi) dBm").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }
                            }
                        }
                    }
                } footer: {
                    Text(tr("picker.footer"))
                }
            }}
.radarList()
            .navigationTitle(tr("picker.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { model.pickerCancelled() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
