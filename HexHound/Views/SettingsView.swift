// Settings (index.html #view-settings): connect the companion, the MQTT broker and the
// CoreScope instance (the app's only two outside dependencies), the features, the
// CoreScope account, capture options and diagnostics.
import HexHoundKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var email = ""
    @State private var password = ""
    @State private var confirmSave = false
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool
    /// The uploads box on this page: shown once uploads are stuck, then kept until the page
    /// is left. It used to come and go with every record queued and sent while driving
    /// (every few seconds), and everything under it jumped up and down.
    @State private var uploadsShown = false
    private var uploadsStuck: Bool { Self.uploadsStuck(pending: model.pendingCount, brokerUp: model.brokerState == .connect) }

    /// Uploads are stuck (worth showing here): records wait and the broker is not connected.
    /// While it is connected they go out within seconds; Advanced always has the box.
    nonisolated static func uploadsStuck(pending: Int, brokerUp: Bool) -> Bool { pending > 0 && !brokerUp }

    /// Connection fields typed but not saved (the rest saves as it changes).
    private var dirty: Bool { !model.settingsDraft.sameConnection(model.settings) }
    /// mqtt:// or ws:// on a port that is normally TLS (8883, 8084, 443): almost always a
    /// missing "s", and the connection would fail without saying why.
    private var tlsPortHint: String? {
        let u = model.settingsDraft.mqttUrl.trimmingCharacters(in: .whitespaces)
        guard let c = URLComponents(string: u), let scheme = c.scheme?.lowercased(), let port = c.port else { return nil }
        if scheme == "mqtt" && port == 8883 { return tr("set.tlsPortHint.fmt", "mqtts://") }
        if scheme == "ws" && (port == 8084 || port == 443) { return tr("set.tlsPortHint.fmt", "wss://") }
        return nil
    }

    private var usesTLS: Bool {
        switch MQTTTransportKind.forURL(model.settingsDraft.mqttUrl) {
        case .tcp(let tls)?: return tls
        case .webSocket?: return model.settingsDraft.mqttUrl.lowercased().hasPrefix("wss")
        case nil: return true
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            Form { RadarRows {
                if Viewer.on {
                    viewerSection
                    corescopeSection
                    if dirty || !model.settingsMsg.isEmpty { saveSection }
                    testSection
                    lookSection
                    aboutSection
                } else {
                    // 1. the connection: radio, map, mapping (saved with one button)
                    companionSection
                    corescopeSection   // step 1: the map
                    brokerSection.id("broker")   // step 2: coverage mapping
                    if dirty || !model.settingsMsg.isEmpty { saveSection }
                    testSection
                    if let a = model.accountModel { accountSection(a).id("account") }
                    if uploadsShown { UploadsSection(model: model) }
                    // 2. while driving, 3. the look, 4. the rest one tap further
                    drivingSection
                    lookSection
                    advancedSection
                    aboutSection
                }
            }}
            .radarList()
            .onAppear { jump(proxy); uploadsShown = uploadsStuck }
            .onChange(of: uploadsStuck) { if $0 { uploadsShown = true } }
            .onDisappear { uploadsShown = false }
            .onChange(of: model.settingsJump) { _ in jump(proxy) }
            #if DEBUG
            // -demoTab discover (simulator screenshots): open at the Discover rows.
            .onAppear {
                if let id = UserDefaults.standard.string(forKey: "demoTab"), ["discover", "corescope", "broker"].contains(id) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { proxy.scrollTo(id, anchor: .top) }
                }
            }
            #endif
            }
            .autosavesFeatures(model, focused: focused)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(tr("tab.settings"))
            .confirmationDialog(tr("set.applyTitle"), isPresented: $confirmSave, titleVisibility: .visible) {
                Button(tr("set.applyButton"), role: .destructive) { Task { await model.saveConnection() } }
            } message: {
                Text(tr("set.applyMsg"))
            }
            #if DEBUG
            .navigationDestination(isPresented: .constant(UserDefaults.standard.bool(forKey: "settingsAdvanced"))) {
                AdvancedSettingsView()
            }
            #endif
        }
    }

    /// Home asked for a section (the CoreScope login): scroll there once.
    private func jump(_ proxy: ScrollViewProxy) {
        guard let id = model.settingsJump else { return }
        model.settingsJump = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { proxy.scrollTo(id, anchor: .top) } }
    }

    // MARK: Sections

    /// The Mac: what this is, and what it does not do.
    private var viewerSection: some View {
        Section {
            Label(tr("viewer.title"), systemImage: "macbook")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .helpButton(.viewer)
        }
    }

    @ViewBuilder private var companionSection: some View {
        Section {
            Button {
                model.connectButtonTapped()
            } label: {
                HStack {
                    if model.connecting { ProgressView().padding(.trailing, 4) }
                    Text(model.connected ? tr("set.disconnect") : tr("set.connect"))
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(RadarButtonStyle(color: model.connected ? Theme.red : Theme.accent))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .disabled(model.connecting)
            ForEach(model.progress) { s in
                Text(s.text)
                    .font(.footnote)
                    .foregroundStyle(s.kind == .error ? Theme.red : s.kind == .pending ? Theme.muted : .primary)
            }
            if !model.statusLine.isEmpty { Text(model.statusLine).font(.footnote).foregroundStyle(Theme.muted) }
            LabeledContent(tr("set.companion"), value: model.companionInfo).font(.footnote)
            if !model.hashInfo.isEmpty { Text(model.hashInfo).font(.footnote).foregroundStyle(Theme.muted) }
            Toggle(tr("set.autoConnect"), isOn: $model.autoConnect).helpButton(.autoConnect)
        } header: {
            HelpHeader(tr("set.companion"), .companion)
        }
    }

    private var brokerSection: some View {
        Section {
            TextField("mqtts://broker.example.org:8883", text: $model.settingsDraft.mqttUrl)
                .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused)
            TextField(tr("set.username"), text: $model.settingsDraft.mqttUsername)
                .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused)
            SecureField(tr("set.password"), text: $model.settingsDraft.mqttPassword)
                .textContentType(.password)
                .focused($focused)
            // Never disabled: a greyed-out switch with no reason read as broken. A URL without
            // TLS gets a note instead (footer below).
            Toggle(tr("set.verifyTLS"), isOn: $model.settingsDraft.mqttVerifyTLS).helpButton(.verifyTLS)
            if let r = model.multiSF { sfRows(r) }
            LabeledContent(tr("set.status"), value: model.brokerStatus).font(.footnote)
        } header: {
            HelpHeader(tr("set.step2"), .broker)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if model.settingsDraft.mqttUrl.trimmingCharacters(in: .whitespaces).isEmpty {
                    Label(tr("mqtt.off"), systemImage: "icloud.slash").foregroundStyle(Theme.amber)
                }
                if let hint = tlsPortHint {
                    Text(hint).foregroundStyle(Theme.amber)
                } else if !usesTLS {
                    Text(tr("set.noTlsNote")).foregroundStyle(Theme.amber)
                }
                if usesTLS && !model.settingsDraft.mqttVerifyTLS {
                    Text(tr("set.tlsOffWarning")).foregroundStyle(Theme.amber)
                }
            }
        }
    }

    /// Only with a radio that hears several SFs at once (LR2021): which of them are uploaded.
    @ViewBuilder private func sfRows(_ r: MultiSF.Radio) -> some View {
        let choice = model.settingsDraft.mqttSF
        Picker(tr("set.mqttSF"), selection: $model.settingsDraft.mqttSF) {
            Text(r.main.map { tr("set.mqttSF.mainSF.fmt", $0) } ?? tr("set.mqttSF.main")).tag(SFChoice.main)
            Text(tr("set.mqttSF.all")).tag(SFChoice.all)
            ForEach(r.options(choice), id: \.self) { Text(tr("set.mqttSF.only.fmt", $0)).tag(SFChoice.only($0)) }
        }
        .frame(maxWidth: .infinity)
        .helpButton(.mqttSF)
        if let h = r.heard {
            Text(tr("set.mqttSF.heard.fmt", h.map { "SF\($0)" }.joined(separator: ", "))).font(.footnote).foregroundStyle(Theme.muted)
            if let n = r.missing(choice) {
                Label(tr("set.mqttSF.missing.fmt", n), systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.amber)
            }
        } else {
            Label(tr("set.mqttSF.unknown"), systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.amber)
        }
    }

    private var corescopeSection: some View {
        Section {
            AddressField.corescope($model.settingsDraft.corescopeUrl, focus: $focused).id("corescope")
            CoreScopePickButton(url: $model.settingsDraft.corescopeUrl, http: model.http)
                .frame(maxWidth: .infinity, alignment: .leading).helpButton(.csPicker)
        } header: {
            if !Viewer.on { HelpHeader(tr("set.step1"), .corescope) }
        }
    }

    private var testSection: some View {
        Section { ConnectionTestView(settings: model.settingsDraft).frame(maxWidth: .infinity, alignment: .leading).helpButton(.connTest) }
    }

    /// Right under the connection fields: they restart a running drive, so they wait for this
    /// button. Everything else in Settings saves as it changes.
    private var saveSection: some View {
        Section {
            if dirty {
                Text(tr("set.notSaved")).font(.footnote).foregroundStyle(Theme.amber)
                Button {
                    focused = false
                    if model.connected { confirmSave = true } else { Task { await model.saveConnection() } }
                } label: {
                    Label(tr("set.saveConnection"), systemImage: "checkmark.circle.fill").font(.body.weight(.semibold))
                }
                Button(tr("set.discardChanges"), role: .destructive) { model.discardSettingsDraft() }
            }
            if !model.settingsMsg.isEmpty {
                Text(model.settingsMsg).font(.footnote).foregroundStyle(model.settingsMsgIsError ? Theme.red : Theme.ok)
            }
        }
    }

    private func accountSection(_ a: AccountViewModel) -> some View {
        Section {
            if a.mode == .out {
                Text(model.account?.requireLinked == true ? tr("acct.required") : tr("acct.optional"))
                    .font(.footnote)
                    .foregroundStyle(model.account?.requireLinked == true ? Theme.amber : Theme.muted)
                LoginBox(email: $email, password: $password, busy: model.loginBusy, message: model.acctMsg,
                         focus: $focused, login: login)
                    .listRowBackground(Color.clear)
            } else {
                Text(a.who).font(.footnote)
                if a.rows.isEmpty { Text(tr("set.noLinked")).font(.footnote).foregroundStyle(Theme.muted) }
                ForEach(a.rows, id: \.short) { r in
                    LabeledContent(r.label, value: r.short).font(.footnote)
                }
                Button(tr("set.logout"), role: .destructive) { model.logout() }
            }
            if !a.linkText.isEmpty { Text(a.linkText).font(.footnote).foregroundStyle(Theme.muted) }
            if a.showRetry { Button(tr("set.retry")) { model.linkCurrentCompanion(force: true) } }
            if !a.holdText.isEmpty { Text(a.holdText).font(.footnote).foregroundStyle(Theme.amber) }
            if a.mode != .out && !model.acctMsg.isEmpty { Text(model.acctMsg).font(.footnote).foregroundStyle(Theme.red) }
        } header: {
            HelpHeader(tr("set.account"), .account)
        }
    }

    private func login() {
        Task {
            // The password is sent once and not kept anywhere, not even in the field.
            if await model.login(email: email, password: password) { password = "" }
        }
    }

    /// What happens on the road: sounds, vibration, messages, discover.
    private var drivingSection: some View {
        Section {
            Toggle(tr("set.sound"), isOn: Binding(get: { model.soundEnabled }, set: { model.setSound($0) })).helpButton(.sound)
            Toggle(tr("set.haptics"), isOn: Binding(get: { model.haptics }, set: { model.haptics = $0; if $0 { hexHaptic.impactOccurred() } })).helpButton(.haptics)
            if model.haptics {
                // what vibrates; each tried once when switched on
                Toggle(tr("set.buzz.firstEver"), isOn: Binding(get: { model.buzzFirstEver }, set: { model.buzzFirstEver = $0; if $0 { Buzz.firstEver.play() } }))
                    .padding(.leading, 16).helpButton(.buzzFirstEver)
                Toggle(tr("set.buzz.cells"), isOn: Binding(get: { model.buzzCells }, set: { model.buzzCells = $0; if $0 { Buzz.cell.play() } }))
                    .padding(.leading, 16).helpButton(.buzzCells)
                Toggle(tr("set.buzz.nodes"), isOn: Binding(get: { model.buzzNodes }, set: { model.buzzNodes = $0; if $0 { Buzz.node.play() } }))
                    .padding(.leading, 16).helpButton(.buzzNodes)
            }
            Toggle(tr("set.autoDriveMode"), isOn: $model.autoDriveMode).helpButton(.autoDriveMode)
            LabeledContent(tr("set.watch"), value: Self.watchText(model.watchLink)).helpButton(.watchApp)
            Toggle(tr("set.msgNotify"), isOn: $model.msgNotify).helpButton(.msgNotify)
            Toggle(tr("set.msgSound"), isOn: Binding(get: { model.msgSound }, set: { model.setMsgSound($0) }))
                .disabled(!model.msgNotify)
            Toggle(tr("feat.discover"), isOn: $model.settingsDraft.autoDiscover).helpButton(.discover).id("discover")
            if model.settings.uplinkPing {
                NavigationLink { AdvancedSettingsView() } label: {
                    LabeledContent(tr("feat.uplinkPing"), value: model.settings.uplinkChannel)
                }
            }
        } header: {
            Text(tr("set.driving"))
        } footer: {
            Text(tr("set.autosaved"))
        }
    }

    /// The Apple Watch row: whether the watch app is there and talking to the phone.
    static func watchText(_ l: WatchBridge.Link) -> String {
        switch l {
        case .none: return tr("set.watch.none")
        case .notInstalled: return tr("set.watch.notInstalled")
        case .installed: return tr("set.watch.installed")
        case .open: return tr("set.watch.open")
        }
    }

    /// Everything a driver rarely needs, one tap away instead of a long list.
    private var advancedSection: some View {
        Section {
            NavigationLink { AdvancedSettingsView() } label: {
                Label(tr("set.advanced"), systemImage: "wrench.and.screwdriver")
            }
            .helpButton(.advanced)
        } footer: {
            Text(tr("set.advanced.footer"))
        }
    }

    /// The app's look and the map's.
    private var lookSection: some View {
        Section {
            Picker(selection: $model.appearance) {
                ForEach(Appearance.allCases) { a in Text(tr(a.titleKey)).tag(a) }
            } label: { Label(tr("set.appearance"), systemImage: "circle.lefthalf.filled") }
            .helpButton(.appearance)
            Picker(selection: Binding(get: { model.map3D.style }, set: { model.map3D.style = $0 })) {
                ForEach(MapStyle.allCases) { s in Text(tr(s.titleKey)).tag(s) }
            } label: { Label(tr("map.look"), systemImage: "map") }
            .helpButton(.mapLook)
            if !Viewer.on {
                Toggle(isOn: $model.radarMap) { Label(tr("set.radarMap"), systemImage: "map.circle") }
                    .helpButton(.radarMap)
            }
        } header: {
            Text(tr("set.look"))
        }
    }

    private var aboutSection: some View {
        Section {
            Button { model.showTour = true } label: { Label(tr("tour.again"), systemImage: "sparkles.rectangle.stack") }
            if !Viewer.on { Button { model.showSetup = true } label: { Label(tr("set.rerunSetup"), systemImage: "wand.and.stars") } }
            Link(destination: URL(string: "https://buymeacoffee.com/bmks")!) {
                Label(tr("set.coffee"), systemImage: "cup.and.saucer.fill")
            }
            .helpButton(.coffee)
            Link(tr("set.privacy"), destination: URL(string: "https://github.com/dabeani/hexhound/blob/main/privacy-policy.md")!)
            LabeledContent(tr("set.version"), value: model.version + " (" + model.build + ")")
        } header: {
            Text(tr("set.aboutHelp"))
        } footer: {
            Text(tr("set.credit"))
        }
    }
}

/// Settings › Advanced & troubleshooting: the transmitting features and their tuning, the
/// recording options, the upload queue and the logs. Saved as they change, like Settings.
struct AdvancedSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var shareURL: URL?
    @FocusState private var focused: Bool

    var body: some View {
        Form { RadarRows {
            transmitSection
            recordSection
            observerSection
            connectionSection
            UploadsSection(model: model)
            troubleSection
        }}
        .radarList()
        .autosavesFeatures(model, focused: focused)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(tr("set.advanced"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareURL) { url in ShareSheet(items: [LogShareItem(url: url)]) }
    }

    /// The features that send on the mesh and use other people's airtime.
    private var transmitSection: some View {
        Section {
            Toggle(tr("feat.uplinkPing"), isOn: $model.settingsDraft.uplinkPing).helpButton(.uplinkPing)
            if model.settingsDraft.uplinkPing {
                LabeledContent {
                    TextField("#hexhound", text: $model.settingsDraft.uplinkChannel)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .foregroundStyle(Theme.accent)
                        .focused($focused)
                } label: {
                    Text(tr("feat.pingChannel")).fixedSize()
                }
                .helpButton(.pingChannel)
                if !ConnectionSettings.pingChannelValid(model.settingsDraft.uplinkChannel) {
                    Label(tr("set.err.pingChannel"), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.amber)
                }
                LabeledContent {
                    TextField(tr("feat.scopeShort"), text: $model.settingsDraft.uplinkScope)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .foregroundStyle(Theme.accent)
                        .focused($focused)
                } label: {
                    Text(tr("feat.pingScope")).fixedSize()
                }
                .helpButton(.pingScope)
            }
            Toggle(tr("feat.regionDiscovery"), isOn: $model.settingsDraft.regionDiscovery).helpButton(.regionDiscovery)
            Toggle(tr("feat.nodeNames"), isOn: $model.settingsDraft.nodeNames).helpButton(.nodeNames)
            Toggle(tr("feat.discover"), isOn: $model.settingsDraft.autoDiscover).helpButton(.discover)
            if model.settingsDraft.autoDiscover {
                numberRow(tr("feat.discoverEvery"), value: $model.settingsDraft.discoverEveryM, unit: "m")
                numberRow(tr("feat.discoverGap"), value: $model.settingsDraft.discoverGapS, unit: "s").helpButton(.discoverTiming)
                if model.settingsDraft.discoverGapS < DiscoverPlan.warnBelowS {
                    Label(tr("feat.discoverWarn"), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.amber)
                }
                Text(tr("feat.discoverHelp.fmt", DiscoverPlan.minEveryM, DiscoverPlan.maxEveryM, DiscoverPlan.minGapS, DiscoverPlan.maxGapS))
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
        } header: {
            Text(tr("set.transmit"))
        } footer: {
            Text(tr("feat.footer"))
        }
    }

    private var recordSection: some View {
        Section {
            Toggle(tr("feat.fullRfLog"), isOn: $model.settingsDraft.fullRfLog).helpButton(.fullRfLog)
            Toggle(tr("feat.rfSampler"), isOn: $model.settingsDraft.rfSampler).helpButton(.rfSampler)
            Toggle(tr("feat.verifyAdverts"), isOn: $model.settingsDraft.verifyAdverts).helpButton(.verifyAdverts)
        } header: {
            Text(tr("set.recording"))
        }
    }

    /// Adverts as a MeshCore observer: the companion is the observer, under a region code.
    private var observerSection: some View {
        Section {
            Toggle(tr("set.observer"), isOn: $model.settingsDraft.observerAdverts).helpButton(.observer)
            if model.settingsDraft.observerAdverts {
                LabeledContent {
                    TextField("VIE", text: $model.settingsDraft.observerRegion)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .foregroundStyle(Theme.accent)
                        .focused($focused)
                } label: {
                    Text(tr("set.observerRegion")).fixedSize()
                }
                .helpButton(.observerRegion)
                if !Observer.regionValid(model.settingsDraft.observerRegion) {
                    Label(tr("set.err.observerRegion"), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.amber)
                } else if model.connected {
                    Text(tr("set.observerSent.fmt", model.observerSent)).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
        } header: {
            Text(tr("set.observerHeader"))
        }
    }

    private var connectionSection: some View {
        Section {
            Picker(tr("set.linkLoss"), selection: $model.linkLossStopMin) {
                Text(tr("set.linkLoss.immediately")).tag(0)
                ForEach([2, 5, 10, 30], id: \.self) { Text(tr("set.linkLoss.min.fmt", $0)).tag($0) }
                Text(tr("set.linkLoss.never")).tag(-1)
            }
            .helpButton(.linkLoss)
            BackgroundGPSRow(gps: model.gps).helpButton(.bgGps)
        } header: {
            Text(tr("set.companion"))
        }
    }

    private var troubleSection: some View {
        Section {
            if model.fullRfLogInfo { Text(tr("set.fullRfLogOn")).font(.footnote).foregroundStyle(Theme.muted) }
            if let rf = model.rfSamplerInfo, !rf.isEmpty { Text(rf).font(.footnote).foregroundStyle(Theme.muted) }
            if let r = model.regionsInfo { Text(r).font(.footnote).foregroundStyle(Theme.muted) }
            Button(tr("set.shareLog")) {
                shareURL = try? writeShareFile(model.buildShareText())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .helpButton(.shareLog)
            Toggle(tr("set.verbose"), isOn: $model.verbose).helpButton(.verbose)
            LogLink(log: model.logStore).helpButton(.debugLog)
            if model.pingNowVisible { Button(tr("set.pingNow")) { model.pingNow() } }
        } header: {
            Text(tr("set.troubleshooting"))
        }
    }

    /// A free whole-number field (Discover distance and shortest time); out of range, the
    /// last good value stays saved and the row says the range below.
    private func numberRow(_ title: String, value: Binding<Int>, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: value, format: .number.grouping(.never))
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 90)
                    .focused($focused)
                Text(unit).foregroundStyle(Theme.muted)
            }
        }
    }
}

/// Receptions waiting for upload: send now or throw away.
private struct UploadsSection: View {
    @ObservedObject var model: AppModel
    @State private var confirmDiscard = false

    var body: some View {
        Section {
            LabeledContent(tr("set.pending"), value: tr("set.pendingSize.fmt", model.pendingCount,
                                                        ByteCountFormatter.string(fromByteCount: Int64(model.queueBytes), countStyle: .file)))
            Button(tr("set.push")) { Task { await model.pushNow() } }
                .disabled(!model.connected || model.pendingCount == 0)
            Button(tr("set.discard"), role: .destructive) { confirmDiscard = true }
                .disabled(model.pendingCount == 0)
        } header: {
            HelpHeader(tr("set.uploads"), .uploads)
        } footer: {
            if !model.connected { Text(tr("set.queueNextConnect")) }
        }
        .confirmationDialog(tr("set.discardConfirm.fmt", model.pendingCount), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(tr("set.discard"), role: .destructive) { Task { await model.discardQueue() } }
        }
    }
}

private extension View {
    /// Settings save as they change: switches at once, a text or number field when it is
    /// left (focus gone) or the page closes. The connection fields wait for their button.
    func autosavesFeatures(_ model: AppModel, focused: Bool) -> some View {
        onChange(of: model.settingsDraft) { _ in model.saveFeatures(typing: focused) }
            .onChange(of: focused) { f in if !f { model.saveFeatures() } }
            .onDisappear { model.saveFeatures() }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

/// The debug log's row in Settings: its count follows the log without redrawing Settings.
private struct LogLink: View {
    @ObservedObject var log: LogStore
    var body: some View { NavigationLink(tr("set.debugLog.fmt", log.lines.count)) { LogView(log: log) } }
}

struct LogView: View {
    @ObservedObject var log: LogStore

    var body: some View {
        List(log.lines) { l in
            Text(l.text)
                .font(.caption.monospaced())
                .foregroundStyle(color(l.level))
                .textSelection(.enabled)
                .listRowBackground(Theme.bg)
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top) {
            Text(tr("log.note")).font(.caption2).foregroundStyle(Theme.muted).padding(.horizontal).padding(.vertical, 4)
        }
        .navigationTitle(tr("log.title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button(tr("log.clear"), role: .destructive) { log.lines = [] } }
        }
    }

    private func color(_ l: LogLevel) -> Color {
        switch l {
        case .ok: return Theme.ok
        case .no: return Theme.red
        case .tx: return Theme.amber
        case .st: return Theme.muted
        }
    }
}

/// Optional "Always" location: lets GPS start again from the background when the companion
/// reconnects. Shows the current permission; the tap asks iOS once, then opens Settings.
private struct BackgroundGPSRow: View {
    @ObservedObject var gps: LocationService

    var body: some View {
        Button {
            if !gps.requestAlways(), let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
        } label: {
            LabeledContent(tr("set.bgGps")) {
                Text(gps.authorization == .authorizedAlways ? tr("set.bgGps.always") : tr("set.bgGps.whileUsing"))
                    .foregroundStyle(gps.authorization == .authorizedAlways ? Theme.ok : Theme.muted)
            }
        }
        .accessibilityHint(tr("set.bgGps.hint"))
    }
}
