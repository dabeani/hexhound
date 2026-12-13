// HexHound for Apple TV: a CoreScope map viewer (TVMapModel). The same app record as the
// phone app (one bundle ID, universal purchase); nothing here captures or uploads.
import HexHoundKit
import SwiftUI

@main
struct HexHoundTVApp: App {
    // Held, not observed (@State does not subscribe): as a @StateObject every live packet and
    // camera move rebuilt the whole window from here, as it did on the phone (open menus
    // reset). TVRootView observes the model and sets the look itself.
    @State private var model = TVMapModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            TVRootView(model: model)
                .onAppear { model.setActive(true) }
                .onChange(of: phase) { _, p in model.setActive(p == .active) }
        }
    }
}

/// Settings: the CoreScope address, nothing else is needed.
struct TVSettingsView: View {
    @ObservedObject var model: TVMapModel
    @State private var text = ""
    @FocusState private var focus: String?
    @State private var picker = false
    @State private var helpOpen = false
    @State private var lookHelp = false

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
