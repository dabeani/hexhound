// HexHound for Apple TV: a CoreScope map viewer (TVMapModel). The same app record as the
// phone app (one bundle ID, universal purchase); nothing here captures or uploads.
import HexHoundKit
import SwiftUI

@main
struct HexHoundTVApp: App {
    @StateObject private var model = TVMapModel()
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
            } header: {
                Text(tr("cs.title"))
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(statusText).foregroundStyle(statusOK ? Theme.ok : Theme.amber)
                    Text(tr("cs.help"))
                }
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
        .onAppear { text = model.address }
    }

    private var origin: String { ConfigLoader.webOrigin(text) }
    private var statusOK: Bool { !origin.isEmpty }
    private var statusText: String {
        text.trimmingCharacters(in: .whitespaces).isEmpty ? tr("tv.noServer") : origin.isEmpty ? tr("cs.status.bad") : tr("cs.status.ok.fmt", origin)
    }
}
