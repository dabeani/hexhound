// Shortcuts / Siri: "Start capture" and "Stop capture". With an iOS automation such as
// "When my car's Bluetooth connects → Start capture with HexHound", a drive needs no tap.
// Start opens the app: iOS lets an app with "While Using" location start GPS only on screen.
import AppIntents
import Foundation

struct StartCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "intent.start.title"
    static let description = IntentDescription("intent.start.desc")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        switch await AppModel.shared.startCaptureExternally() {
        case .started: return .result(dialog: IntentDialog(stringLiteral: tr("intent.started")))
        case .already: return .result(dialog: IntentDialog(stringLiteral: tr("intent.already")))
        case .needsCompanion: return .result(dialog: IntentDialog(stringLiteral: tr("intent.needsCompanion")))
        case .failed(let m): return .result(dialog: IntentDialog(stringLiteral: tr("intent.failed.fmt", m)))
        }
    }
}

struct StopCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "intent.stop.title"
    static let description = IntentDescription("intent.stop.desc")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let stopped = await AppModel.shared.stopCaptureExternally()
        return .result(dialog: IntentDialog(stringLiteral: stopped ? tr("intent.stopped") : tr("intent.notRunning")))
    }
}

struct HexHoundShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartCaptureIntent(),
                    phrases: ["Start capture with \(.applicationName)", "Start \(.applicationName)"])
        AppShortcut(intent: StopCaptureIntent(),
                    phrases: ["Stop capture with \(.applicationName)", "Stop \(.applicationName)"])
    }
}
