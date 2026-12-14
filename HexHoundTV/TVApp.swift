// HexHound for Apple TV: a CoreScope map viewer (TVMapModel). The same app record as the
// phone app (one bundle ID, universal purchase); nothing here captures or uploads.
import HexHoundKit
import SwiftUI

@main
struct HexHoundTVApp: App {
    var body: some Scene {
        // The scene's content is built by a closure SwiftUI may run on its render thread
        // (com.apple.SwiftUI.AsyncRenderer). As a main-actor closure (reading @State and the
        // scene phase here) Swift 6 stopped the app there: the crash of 1.2.0 on the Apple
        // TV. This one is not tied to the main actor and only makes a plain value; the
        // model and the lifecycle live in TVRootView.
        WindowGroup { @Sendable in TVAppRoot() }
    }
}

/// Holds the one model, so the App itself has no state.
@MainActor
enum TVShared {
    static let model = TVMapModel()
}

struct TVAppRoot: View {
    nonisolated init() {}
    var body: some View { TVRootView(model: TVShared.model) }
}

/// Settings: the CoreScope address, nothing else is needed.
struct TVSettingsView: View {
    @ObservedObject var model: TVMapModel
    @State private var text = ""
    @FocusState private var focus: String?
    @State private var picker = false
    @State private var helpOpen = false
    @State private var lookHelp = false
    @State private var liveHelp = false

    var body: some View {
        Form {
            Section {
                TextField("map.yourmesh.org", text: $text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { model.address = text }
                Button(tr("set.save")) { model.address = text }
                    .disabled(text.trimmingCharacters(in: .whitespaces) == model.address)
                Button { picker = true } label: {
                    TVFocusLabel(title: tr("csdir.button"), icon: "list.bullet.rectangle.portrait", focused: focus == "picker")
                }
                .focused($focus, equals: "picker")
                Button { helpOpen = true } label: {
                    TVFocusLabel(title: tr("help.menu"), icon: "questionmark.circle", focused: focus == "help")
                }
                .focused($focus, equals: "help")
            } header: {
                Text(tr("cs.title"))
            } footer: {
                Text(statusText).foregroundStyle(statusOK ? Theme.ok : Theme.amber)
            }
            Section {
                Picker(tr("set.appearance"), selection: $model.appearance) {
                    ForEach(Appearance.allCases) { a in Text(tr(a.titleKey)).tag(a) }
                }
                Picker(tr("map.look"), selection: $model.dark) {
                    Text(tr("map.style.dark")).tag(true)
                    Text(tr("map.style.light")).tag(false)
                }
                Button { lookHelp = true } label: {
                    TVFocusLabel(title: tr("help.menu"), icon: "questionmark.circle", focused: focus == "lookHelp")
                }
                .focused($focus, equals: "lookHelp")
            } header: {
                Text(tr("set.look"))
            }
            Section {
                Toggle(tr("tv.live.atStart"), isOn: $model.startInLive)
                Button { liveHelp = true } label: {
                    TVFocusLabel(title: tr("help.menu"), icon: "questionmark.circle", focused: focus == "liveHelp")
                }
                .focused($focus, equals: "liveHelp")
            } header: {
                Text(tr("tv.live.title"))
            }
            Section {
                Text(tr("tv.about"))
                LabeledContent(tr("set.version"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            } header: {
                Text(tr("set.about"))
            } footer: {
                Text(tr("set.credit"))
            }
        }
        .frame(maxWidth: 1400)
        .navigationTitle(tr("tab.settings"))
        .onAppear {
            text = model.address
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "tvPicker") { picker = true }   // -tvPicker YES (screenshots)
            #endif
        }
        .sheet(isPresented: $helpOpen) { HelpSheet(topics: [.corescope, .csPicker], title: tr("cs.title")) }
        .sheet(isPresented: $lookHelp) { HelpSheet(topics: [.appearance, .tvMapLook], title: tr("set.look")) }
        .sheet(isPresented: $liveHelp) { HelpSheet(topics: [.tvLive, .tvStartLive], title: tr("tv.live.title")) }
        .navigationDestination(isPresented: $picker) {
            TVCoreScopePicker(http: model.http, current: model.address) { url in text = url; model.address = url }
        }
    }

    private var origin: String { ConfigLoader.webOrigin(text) }
    private var statusOK: Bool { !origin.isEmpty }
    private var statusText: String {
        text.trimmingCharacters(in: .whitespaces).isEmpty ? tr("tv.noServer") : origin.isEmpty ? tr("cs.status.bad") : tr("cs.status.ok.fmt", origin)
    }
}
