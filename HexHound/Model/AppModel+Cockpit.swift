// Home's cockpit: the big next-step button and the one status line (Cockpit in the Kit
// decides; this maps the app's state in and the taps out).
import Foundation
import HexHoundKit

extension AppModel {
    var cockpitStep: Cockpit.Step {
        if showcase { return .driving }
        return Cockpit.step(configured: settings.isConfigured, connected: connected, connecting: connecting)
    }

    var cockpitStatus: Cockpit.Status {
        if showcase { return .allGood(pending: 0) }
        let up: Cockpit.Upload
        switch uploadDot {
        case .idle: up = .idle
        case .ok: up = .ok
        case .reconnecting: up = .reconnecting
        case .down: up = .down
        }
        return Cockpit.status(connected: connected, linkUp: bleLinkUp(), gpsOk: currentFix() != nil,
                              upload: up, parked: pauseChip, pending: pendingCount, account: accountNeed)
    }

    /// Only a CoreScope that takes nothing but linked companions needs a login.
    var accountNeed: Cockpit.AccountNeed {
        guard let a = account else { return .none }
        let pk = connected ? companionPubkey : ""
        return Cockpit.accountNeed(enabled: a.enabled, requireLinked: a.requireLinked, loggedIn: a.loggedIn,
                                   holding: !pk.isEmpty && a.shouldHold(pk))
    }

    /// Settings, scrolled to the CoreScope login (from Home's status line).
    func openAccountLogin() {
        tab = .settings
        settingsJump = "account"
    }

    /// The big button. Stop is confirmed by the view, so it is not handled here.
    func cockpitTapped() {
        switch cockpitStep {
        case .setUp:
            // Set up already, only the broker missing: straight to it in Settings.
            if mappingOff { tab = .settings; settingsJump = "broker" } else { showSetup = true }
        case .connect:
            // One tap to drive: straight to the companion used last, once the background
            // note has been seen; otherwise the usual Connect (note, then picker).
            if store.bool(Self.backgroundTipKey), let id = ble.rememberedCompanion() {
                dbg("Start pressed on Home: connecting the companion used last", .st)
                Task { await connectAll(id) }
            } else {
                connectButtonTapped()
            }
        case .connecting, .driving:
            break
        }
    }

    /// Set up, but without an MQTT broker: the map works, coverage mapping is off.
    var mappingOff: Bool { store.bool(Self.setupDoneKey) && !settings.isConfigured }

    /// Whether the big button will connect straight away (Home says which companion).
    var cockpitKnowsCompanion: Bool { ble.rememberedCompanion() != nil }
}
