// HexHound for iOS: mobile RX coverage capture for CoreScope. A MeshCore companion
// over Bluetooth, the phone's GPS, an offline queue and MQTT to the CoreScope ingestor.
import SwiftUI

@main
struct HexHoundApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.start() }
                .preferredColorScheme(.dark)
                .tint(Theme.green)
        }
        .onChange(of: scenePhase) { model.scenePhaseChanged($0) }
    }
}

enum Theme {
    static let bg = Color(red: 0.059, green: 0.067, blue: 0.082)        // #0f1115
    static let card = Color(red: 0.102, green: 0.114, blue: 0.141)      // #1a1d24
    static let muted = Color(red: 0.604, green: 0.643, blue: 0.698)     // #9aa4b2
    static let green = Color(red: 0.180, green: 0.800, blue: 0.443)     // #2ecc71
    static let amber = Color(red: 0.902, green: 0.635, blue: 0.235)     // #e6a23c
    static let red = Color(red: 1.0, green: 0.545, blue: 0.478)         // #ff8b7a
    static let blue = Color(red: 0.549, green: 0.784, blue: 1.0)        // #8cc8ff

    static func snr(_ s: Double?) -> Color { Color(uiColor: snrColor(s)) }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var hSize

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
                    .background(Color(red: 0.227, green: 0.078, blue: 0.078))
                    .accessibilityAddTraits(.isStaticText)
                    .padding(.bottom, hSize == .regular ? 0 : 50)
            }
        }
        .sheet(isPresented: $model.showDevicePicker, onDismiss: { model.ble.stopScan() }) {
            DevicePickerView(ble: model.ble)
        }
        .fullScreenCover(isPresented: $model.showSetup) { SetupView(gps: model.gps) }
        .onOpenURL { model.handleURL($0) }
        .sheet(item: $model.finishedDrive) { DriveSummarySheet(summary: $0) }
        .alert(tr("tip.title"), isPresented: $model.showBackgroundTip) {
            Button(tr("tip.ok")) { model.backgroundTipAcknowledged() }
            Button(tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(tr("tip.msg"))
        }
    }

    private var tabs: some View {
        TabView(selection: $model.tab) {
            HomeView()
                .tabItem { Label(tr("tab.home"), systemImage: "house") }
                .tag(Tab.home)
            MapScreen()
                .tabItem { Label(tr("tab.map"), systemImage: "map") }
                .tag(Tab.map)
            NerdView(ble: model.ble, gps: model.gps)
                .tabItem { Label(tr("tab.nerd"), systemImage: "waveform.path.ecg") }
                .tag(Tab.nerd)
            SettingsView()
                .tabItem { Label(tr("tab.settings"), systemImage: "gearshape") }
                .tag(Tab.settings)
        }
    }
}

/// The iPad layout: the four screens in a sidebar, with the session at a glance under them.
private struct SidebarRoot: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Tab?>(get: { model.tab }, set: { if let t = $0 { model.tab = t } })) {
                Label(tr("tab.home"), systemImage: "house").tag(Tab.home)
                Label(tr("tab.map"), systemImage: "map").tag(Tab.map)
                Label(tr("tab.nerd"), systemImage: "waveform.path.ecg").tag(Tab.nerd)
                Label(tr("tab.settings"), systemImage: "gearshape").tag(Tab.settings)
                Section {
                    LabeledContent(tr("set.companion"), value: model.companionInfo)
                    LabeledContent(tr("home.receptions"), value: "\(model.cRx)")
                    LabeledContent(tr("home.hexCells"), value: "\(model.cHex)")
                    LabeledContent(tr("la.pending"), value: "\(model.pendingCount)")
                }
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            }
            .navigationTitle("HexHound")
        } detail: {
            switch model.tab {
            case .home: HomeView()
            case .map: MapScreen()
            case .nerd: NerdView(ble: model.ble, gps: model.gps)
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
            List {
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
                                        Text(tr("picker.lastUsed")).font(.caption).foregroundStyle(Theme.green)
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
            }
            .navigationTitle(tr("picker.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { model.pickerCancelled() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
