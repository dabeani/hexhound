// First launch, six pages, every one skippable (everything is in Settings later):
//   1 welcome      what HexHound does
//   2 permissions  Bluetooth, Location and Notifications, each asked by a tap after saying why
//   3 server       import from a setup address (SetupImport) or enter by hand, then test
//   4 account      asks the CoreScope whether it has accounts; log in there (a must when it
//                  takes only linked companions, otherwise optional)
//   5 discover     Discover on the road: what it sends, the switch (On by default)
//   6 ready        a checklist of what is set and what is missing; save and connect the
//                  companion at once, or save and connect later
// Settings › About › "Run setup again" opens it again with the saved values.
import CoreLocation
import HexHoundKit
import SwiftUI
import UserNotifications

struct SetupView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var gps: LocationService
    @State private var page = 0
    @State private var form = ConnectionSettings()
    @State private var btDecided = BLETransport.decided
    @State private var btAuthorized = BLETransport.authorized
    @State private var notif: UNAuthorizationStatus = .notDetermined
    @State private var importAddress = ""
    @State private var importing = false
    @State private var importMsg: (ok: Bool, text: String)?
    @State private var brokerTested: Bool?   // nil = not tested with these values
    @FocusState private var focused: Bool
    // Account step: a throwaway Account for the CoreScope typed here. Its login is stored
    // per origin, so the app's own Account picks it up once the settings are saved.
    @State private var probe: Account?
    @State private var probeURL = ""
    @State private var checking = false
    @State private var email = ""
    @State private var password = ""
    @State private var loginBusy = false
    @State private var loginMsg = ""
    @State private var loggedInHere = false
    @State private var acctTick = 0   // re-reads the probe's state after it changed

    private static let pages = 6

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                welcome.tag(0)
                permissions.tag(1)
                server.tag(2)
                account.tag(3)
                discover.tag(4)
                ready.tag(5)
            }
            // No page dots: "Step N of 5" says where you are, and the dots covered the buttons.
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(Theme.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("setup.skip")) { finish(save: false, connect: false) } }
                ToolbarItem(placement: .principal) {
                    Text(tr("setup.step.fmt", page + 1, Self.pages)).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .onAppear {
                form = model.settingsDraft
                Task { notif = await Notifier.status() }
                #if DEBUG
                page = min(max(UserDefaults.standard.integer(forKey: "setupPage"), 0), Self.pages - 1)   // -setupPage N (screenshots)
                #endif
                takeSetupLink()
            }
            .onChange(of: model.setupAddress) { _ in takeSetupLink() }
            .onChange(of: form.mqttUrl) { _ in brokerTested = nil }
            .onChange(of: form.mqttUsername) { _ in brokerTested = nil }
            .onChange(of: form.mqttPassword) { _ in brokerTested = nil }
            .onChange(of: page) { p in if p == 3 { Task { await checkAccount() } } }
            .onDisappear { probe?.cancelTimers() }
        }
        .interactiveDismissDisabled()
    }

    // MARK: 1 Welcome

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "hexagon").font(.system(size: 56, weight: .light)).foregroundStyle(Theme.accent).shadow(color: Theme.accent.opacity(0.7), radius: 10)
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
                Text(tr("setup.welcome.title")).font(.largeTitle.bold())
                Text(tr("setup.welcome.body")).foregroundStyle(Theme.muted)
                bullet("antenna.radiowaves.left.and.right", tr("setup.b1"))
                bullet("location.fill", tr("setup.b2"))
                bullet("icloud.and.arrow.up", tr("setup.b3"))
                Text(tr("setup.need")).font(.footnote).foregroundStyle(Theme.muted)
                next
                Button {
                    finish(save: false, connect: false)
                    model.startDemoDrive()
                } label: {
                    Label(tr("setup.demo"), systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderless)
                .tint(Theme.blue)
            }
            .padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
    }

    // MARK: 2 Permissions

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
                        done: locationOK, decided: gps.authorization != .notDetermined) { gps.requestWhenInUse() }
                permRow("bell.badge.fill", tr("setup.perm.notif"), tr("setup.perm.notifWhy"),
                        done: notif == .authorized, decided: notif == .denied) {
                    Task { _ = await Notifier.requestFull(); notif = await Notifier.status() }
                }
                Text(tr("setup.perm.later")).font(.footnote).foregroundStyle(Theme.muted)
                next
            }
            .padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
    }

    private var locationOK: Bool { gps.authorization == .authorizedWhenInUse || gps.authorization == .authorizedAlways }

    // MARK: 3 Server

    private var server: some View {
        Form { RadarRows {
            Section {
                Text(tr("setup.server.title")).font(.title2.bold()).listRowBackground(Color.clear)
            }
            Section {
                AddressField(title: tr("setup.import.header"), help: tr("setup.import.footer"), example: "setup.yourmesh.org",
                             text: $importAddress,
                             status: importMsg.map { ($0.ok ? .good : .poor, $0.text) }, focus: $focused, topic: .importAddress)
                Button {
                    Task { await runImport() }
                } label: {
                    HStack {
                        if importing { ProgressView() }
                        Text(tr("setup.import.button"))
                    }
                }
                .buttonStyle(RadarButtonStyle())
                .disabled(importing || SetupImport.configURL(importAddress) == nil)
                .listRowBackground(Color.clear)
            } footer: {
                Text(tr("setup.orByHand"))
            }
            Section {
                AddressField.corescope($form.corescopeUrl, focus: $focused)
                CoreScopePickButton(url: $form.corescopeUrl, http: model.http)
                    .frame(maxWidth: .infinity, alignment: .leading).helpButton(.csPicker)
            }
            // What MQTT is, before its fields: the step that turns drives into coverage.
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(tr("mqtt.what"), systemImage: "arrow.up.circle")
                        .font(.headline).foregroundStyle(Theme.accent)
                    Text(tr("mqtt.what.body")).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
            Section {
                AddressField(title: tr("setup.broker"), help: tr("setup.brokerWhy"), example: "mqtts://broker.yourmesh.org:8883",
                             text: $form.mqttUrl,
                             status: form.mqttUrl.trimmingCharacters(in: .whitespaces).isEmpty ? (.fair, tr("setup.brokerNeeded")) : nil,
                             focus: $focused, topic: .broker)
                LabeledContent(tr("set.username")) {
                    TextField(tr("setup.fromOperator"), text: $form.mqttUsername)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .focused($focused)
                }
                LabeledContent(tr("set.password")) {
                    SecureField(tr("setup.fromOperator"), text: $form.mqttPassword)
                        .multilineTextAlignment(.trailing)
                        .focused($focused)
                }
                Toggle(tr("set.verifyTLS"), isOn: $form.mqttVerifyTLS).helpButton(.verifyTLS)
            }
            Section {
                ConnectionTestView(settings: form) { brokerTested = $0 }
                    .frame(maxWidth: .infinity, alignment: .leading).helpButton(.connTest)
            }
            Section {
                if let p = form.problem(), !form.mqttUrl.isEmpty { Text(p).font(.footnote).foregroundStyle(Theme.red) }
                next.listRowBackground(Color.clear)
            }
        }}
.radarList()
        .scrollDismissesKeyboard(.interactively)
    }

    /// A scanned hexhound://setup link: jump to the server step and import it.
    private func takeSetupLink() {
        guard let a = model.setupAddress else { return }
        model.setupAddress = nil
        importAddress = a
        withAnimation { page = 2 }
        Task { await runImport() }
    }

    private func runImport() async {
        focused = false
        importing = true
        defer { importing = false }
        switch await SetupImport.fetch(http: model.http, input: importAddress) {
        case .success(let s):
            form.mqttUrl = s.mqttUrl
            form.mqttUsername = s.mqttUsername
            form.mqttPassword = s.mqttPassword
            if !s.corescopeUrl.isEmpty { form.corescopeUrl = s.corescopeUrl }
            brokerTested = nil
            let host = URL(string: s.mqttUrl)?.host ?? s.mqttUrl
            importMsg = (true, tr("setup.import.ok.fmt", host))
            model.dbg("setup: imported broker " + host + " and CoreScope " + (s.corescopeUrl.isEmpty ? "-" : s.corescopeUrl), .ok)
        case .failure(let f):
            switch f {
            case .badAddress: importMsg = (false, tr("setup.import.bad"))
            case .http(let code): importMsg = (false, tr("setup.import.http.fmt", code))
            case .unreachable: importMsg = (false, tr("setup.import.unreachable"))
            case .notAConfig: importMsg = (false, tr("setup.import.notConfig"))
            }
        }
    }

    // MARK: 4 Account

    private var origin: String { ConfigLoader.webOrigin(form.corescopeUrl) }

    private var stage: AccountSetup.Stage {
        _ = acctTick
        let p = probeURL == origin ? probe : nil
        return AccountSetup.stage(url: origin, checking: checking || (p == nil && !origin.isEmpty), discovered: p?.discovered ?? false,
                                  enabled: p?.enabled ?? false, requireLinked: p?.requireLinked ?? false,
                                  loggedIn: p?.loggedIn ?? false)
    }

    private var account: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "person.badge.key").font(.system(size: 48)).foregroundStyle(Theme.accent)
                    .shadow(color: Theme.accent.opacity(0.6), radius: 8)
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
                HStack { Text(tr("setup.acct.title")).font(.title.bold()); Spacer(); HelpButton(.account) }
                Text(tr("setup.acct.body")).foregroundStyle(Theme.muted)
                accountState
                if stage == .optional || stage == .required {
                    LoginBox(email: $email, password: $password, busy: loginBusy, message: loginMsg,
                             focus: $focused) { Task { await login() } }
                    Text(tr("setup.acct.privacy")).font(.footnote).foregroundStyle(Theme.muted)
                }
                if stage == .loggedIn {
                    Button(tr("set.logout"), role: .destructive) {
                        probe?.logout(); loggedInHere = false; acctTick += 1
                    }
                    .font(.callout)
                }
                next
                if stage == .required {
                    Text(tr("setup.acct.skipWarn")).font(.footnote).foregroundStyle(Theme.amber)
                }
            }
            .padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { Task { await checkAccount() } }
    }

    private var accountState: some View {
        let (level, text): (HealthLevel, String) = {
            switch stage {
            case .noServer: return (.unknown, tr("setup.acct.noServer"))
            case .checking: return (.unknown, tr("setup.acct.checking.fmt", origin))
            case .unreachable: return (.poor, tr("setup.acct.unreachable.fmt", origin))
            case .notOffered: return (.good, tr("setup.acct.notOffered"))
            case .optional: return (.fair, tr("setup.acct.optional"))
            case .required: return (.poor, tr("setup.acct.required"))
            case .loggedIn:
                let n = probe?.displayName ?? ""
                return (.good, tr("setup.acct.loggedIn.fmt", n.isEmpty ? tr("acct.noDisplayName") : n))
            }
        }()
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if stage == .checking { ProgressView() } else {
                    Image(systemName: level == .good ? "checkmark.circle.fill" : level == .poor ? "exclamationmark.triangle.fill"
                          : level == .fair ? "person.crop.circle.badge.questionmark" : "info.circle")
                        .foregroundStyle(level == .poor ? Theme.amber : level.color).accessibilityHidden(true)
                }
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if stage == .unreachable {
                Button(tr("setup.acct.retry")) { Task { await checkAccount(force: true) } }.font(.callout)
            }
            if stage == .noServer {
                Button(tr("setup.acct.back")) { withAnimation { page = 2 } }.font(.callout)
            }
        }
        .radarPanel(padding: 14)
        .accessibilityElement(children: .combine)
    }

    /// Asks the CoreScope typed on the server page whether it has accounts (once per address).
    private func checkAccount(force: Bool = false) async {
        let o = origin
        guard !o.isEmpty, force || probeURL != o || probe == nil, !checking else { return }
        probe?.cancelTimers()
        let a = Account(baseUrl: o, http: model.http, storage: model.store,
                        log: { m, l in model.dbg("setup: " + m, l) })
        probe = a
        probeURL = o
        checking = true
        await a.discover()
        a.cancelTimers()   // a failed answer schedules a retry: the button here does that
        checking = false
        acctTick += 1
    }

    private func login() async {
        guard let a = probe else { return }
        focused = false
        loginBusy = true
        loginMsg = ""
        defer { loginBusy = false; acctTick += 1 }
        let r = await a.login(email: email.trimmingCharacters(in: .whitespaces), password: password, deviceName: AccountSupport.deviceName())
        password = ""   // sent once, never kept
        if r.ok { loggedInHere = true } else { loginMsg = model.localizedLoginMessage(r.message) }
    }

    // MARK: 5 Discover

    private var discover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 48)).foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
                Text(tr("feat.discover")).font(.title.bold())
                Text(tr("setup.disc.body")).foregroundStyle(Theme.muted)
                Toggle(tr("feat.discover"), isOn: $form.autoDiscover)
                    .radarPanel(padding: 14)
                Text(form.autoDiscover ? tr("setup.disc.on.fmt", form.discoverEveryM, form.discoverGapS) : tr("setup.disc.off"))
                    .font(.footnote).foregroundStyle(Theme.muted)
                next
            }
            .padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
    }

    // MARK: 6 Ready

    private var ready: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr("setup.ready.title")).font(.title.bold())
                check(btAuthorized ? .good : .poor, tr("setup.perm.bt"), btAuthorized ? tr("setup.perm.ok") : tr("setup.ready.btMissing"))
                check(locationOK ? .good : .poor, tr("setup.perm.loc"), locationOK ? tr("setup.perm.ok") : tr("setup.ready.locMissing"))
                check(notif == .authorized ? .good : .fair, tr("setup.perm.notif"),
                      notif == .authorized ? tr("setup.perm.ok") : tr("setup.ready.notifMissing"))
                check(brokerLevel, tr("setup.broker"), brokerText)
                check(form.corescopeUrl.isEmpty ? .fair : .good, "CoreScope",
                      form.corescopeUrl.isEmpty ? tr("setup.ready.csMissing") : ConfigLoader.webOrigin(form.corescopeUrl))
                if !origin.isEmpty { check(accountLevel, tr("set.account"), accountText) }
                check(form.autoDiscover ? .good : .unknown, tr("feat.discover"),
                      form.autoDiscover ? tr("setup.disc.on.fmt", form.discoverEveryM, form.discoverGapS) : tr("setup.disc.off"))
                Button { finish(save: true, connect: true) } label: {
                    Label(tr("setup.ready.connect"), systemImage: "antenna.radiowaves.left.and.right")
                        .font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(RadarButtonStyle()).padding(.top, 8)
                // no broker: nothing to map into CoreScope, so no drive to start (the map works)
                .disabled(form.problem() != nil || !btAuthorized || model.connected || !form.isConfigured)
                Button { finish(save: true, connect: false) } label: {
                    Text(tr("setup.ready.later")).frame(maxWidth: .infinity)
                }
                .buttonStyle(RadarButtonStyle(color: Theme.muted))
                .disabled(form.problem() != nil)
                Text(tr("setup.ready.footer")).font(.footnote).foregroundStyle(Theme.muted)
            }
            .padding(24).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .onAppear {
            btDecided = BLETransport.decided; btAuthorized = BLETransport.authorized
            Task { notif = await Notifier.status() }
            Task { await checkAccount() }
        }
    }

    private var accountLevel: HealthLevel {
        switch stage {
        case .loggedIn, .notOffered: return .good
        case .required: return .poor
        case .optional, .unreachable: return .fair
        case .noServer, .checking: return .unknown
        }
    }

    private var accountText: String {
        switch stage {
        case .loggedIn: return tr("setup.ready.acctIn.fmt", probe?.displayName.isEmpty == false ? probe!.displayName : tr("acct.noDisplayName"))
        case .notOffered: return tr("setup.ready.acctNone")
        case .required: return tr("setup.ready.acctRequired")
        case .optional: return tr("setup.ready.acctOptional")
        case .unreachable: return tr("setup.ready.acctUnreachable")
        case .noServer, .checking: return tr("setup.ready.acctUnchecked")
        }
    }

    private var brokerLevel: HealthLevel {
        if !form.isConfigured { return .fair }   // optional: coverage mapping off, the map works
        if form.problem() != nil { return .poor }
        switch brokerTested { case true?: return .good; case false?: return .poor; case nil: return .fair }
    }

    private var brokerText: String {
        if form.mqttUrl.trimmingCharacters(in: .whitespaces).isEmpty { return tr("setup.ready.noBroker") }
        if let p = form.problem() { return p }
        let host = URL(string: form.mqttUrl.trimmingCharacters(in: .whitespaces))?.host ?? form.mqttUrl
        switch brokerTested {
        case true?: return tr("setup.ready.brokerOk.fmt", host)
        case false?: return tr("setup.ready.brokerFail.fmt", host)
        case nil: return tr("setup.ready.brokerUntested.fmt", host)
        }
    }

    // MARK: Parts

    private var next: some View {
        Button { focused = false; withAnimation { page = min(page + 1, Self.pages - 1) } } label: {
            Text(tr("setup.next")).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
        }
        .buttonStyle(RadarButtonStyle()).padding(.top, 8)
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent).frame(width: 30).accessibilityHidden(true)
            Text(text)
        }
    }

    private func check(_ level: HealthLevel, _ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: level == .good ? "checkmark.circle.fill" : level == .poor ? "xmark.circle.fill"
                  : level == .fair ? "exclamationmark.circle.fill" : "circle")
                .foregroundStyle(level.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(value).font(.callout).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .radarPanel()
        .accessibilityElement(children: .combine)
    }

    private func permRow(_ icon: String, _ title: String, _ why: String, done: Bool, decided: Bool, ask: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(why).font(.callout).foregroundStyle(Theme.muted)
                if done {
                    Label(tr("setup.perm.ok"), systemImage: "checkmark.circle.fill").foregroundStyle(Theme.ok).font(.callout)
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
        .radarPanel(padding: 14)
    }

    private func finish(save: Bool, connect: Bool) {
        model.store.setBool(AppModel.setupDoneKey, true)
        guard save else { model.showSetup = false; return }
        model.settingsDraft = form
        probe?.cancelTimers()
        let reload = loggedInHere
        Task {
            await model.saveSettings()
            if reload { await model.reloadAccount() }   // the app's Account picks up the new login
            model.showSetup = false
            if connect && !model.connected {   // a running session stays as it is
                // after the cover is gone, so the picker sheet can present
                await sleepMs(600)
                model.connectButtonTapped()
            }
        }
    }
}
