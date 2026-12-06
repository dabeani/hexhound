// First launch: what HexHound does, the two permissions it needs and why (asked here, by
// a tap, before any system prompt surprises), and the two servers — with a connection
// test before the first drive. Can be skipped; everything is in Settings later.
import CoreLocation
import HexHoundKit
import SwiftUI

struct SetupView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var gps: LocationService
    @State private var page = 0
    @State private var form = ConnectionSettings()
    @State private var btDecided = BLETransport.decided
    @State private var btAuthorized = BLETransport.authorized

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                welcome.tag(0)
                permissions.tag(1)
                servers.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .background(Theme.bg)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("setup.skip")) { finish(save: false) } }
            }
            .onAppear { form = model.settingsDraft }
        }
        .interactiveDismissDisabled()
    }

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "hexagon.fill").font(.system(size: 56)).foregroundStyle(Theme.green)
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
                Text(tr("setup.welcome.title")).font(.largeTitle.bold())
                Text(tr("setup.welcome.body")).foregroundStyle(Theme.muted)
                bullet("antenna.radiowaves.left.and.right", tr("setup.b1"))
                bullet("location.fill", tr("setup.b2"))
                bullet("icloud.and.arrow.up", tr("setup.b3"))
                next
            }
            .padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
    }

    private var permissions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(tr("setup.perm.title")).font(.title.bold())
                permRow("antenna.radiowaves.left.and.right", tr("setup.perm.bt"), tr("setup.perm.btWhy"),
                        done: btAuthorized, decided: btDecided) {
                    model.ble.requestAuthorization()
                    Task {
                        for _ in 0..<60 where !BLETransport.decided { await sleepMs(500) }
                        btDecided = BLETransport.decided; btAuthorized = BLETransport.authorized
                    }
                }
                permRow("location.fill", tr("setup.perm.loc"), tr("setup.perm.locWhy"),
                        done: gps.authorization == .authorizedWhenInUse || gps.authorization == .authorizedAlways,
                        decided: gps.authorization != .notDetermined) { gps.requestWhenInUse() }
                Text(tr("setup.perm.later")).font(.footnote).foregroundStyle(Theme.muted)
                next
            }
            .padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
    }

    private var servers: some View {
        Form {
            Section {
                TextField("mqtts://broker.example.org:8883", text: $form.mqttUrl)
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField(tr("set.username"), text: $form.mqttUsername)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(tr("set.password"), text: $form.mqttPassword)
                Toggle(tr("set.verifyTLS"), isOn: $form.mqttVerifyTLS)
            } header: {
                Text(tr("setup.broker"))
            } footer: {
                Text(tr("setup.brokerWhy"))
            }
            Section {
                TextField("https://corescope.example.org", text: $form.corescopeUrl)
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: {
                Text("CoreScope")
            } footer: {
                Text(tr("setup.csWhy"))
            }
            Section { ConnectionTestView(settings: form) }
            Section {
                Button { finish(save: true) } label: {
                    Text(tr("setup.done")).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .disabled(form.problem() != nil)
                if let p = form.problem(), !form.mqttUrl.isEmpty { Text(p).font(.footnote).foregroundStyle(Theme.red) }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var next: some View {
        Button { withAnimation { page += 1 } } label: {
            Text(tr("setup.next")).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 8)
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.green).frame(width: 30).accessibilityHidden(true)
            Text(text)
        }
    }

    private func permRow(_ icon: String, _ title: String, _ why: String, done: Bool, decided: Bool, ask: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.green).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(why).font(.callout).foregroundStyle(Theme.muted)
                if done {
                    Label(tr("setup.perm.ok"), systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green).font(.callout)
                } else if decided {
                    Button(tr("setup.perm.openSettings")) {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                    .font(.callout)
                } else {
                    Button(tr("setup.perm.allow"), action: ask).buttonStyle(.bordered)
                }
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func finish(save: Bool) {
        model.store.setBool(AppModel.setupDoneKey, true)
        if save {
            model.settingsDraft = form
            Task {
                await model.saveSettings()
                model.showSetup = false
            }
        } else {
            model.showSetup = false
        }
    }
}
