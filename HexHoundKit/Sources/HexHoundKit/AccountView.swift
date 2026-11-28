// Pure transform: account state (Account.swift) into what the Settings "CoreScope
// account" card shows — Swift port of src/accountview.js.
//
// Visible when the feature is on, OR when the connected companion is being held: a failed
// discovery keeps the last known hold flag, and a queue held with no visible reason reads
// exactly like a broken uplink.

public struct AccountRow: Equatable, Sendable {
    public let label: String
    public let short: String
    public let connected: Bool
}

public struct AccountViewModel: Equatable, Sendable {
    public enum Mode: String, Sendable { case `in`, out }
    public let visible: Bool
    public let mode: Mode
    public var who: String
    public let rows: [AccountRow]
    public var linkText: String
    public let showRetry: Bool
    public var holdText: String
}

public enum AccountView {
    static func shortKey(_ pk: String) -> String { String(pk.prefix(12)) + "…" }

    public static func view(enabled: Bool, loggedIn: Bool, displayName: String, companions: [LinkedCompanion],
                            connectedPubkey: String, link: LinkState?, holding: Bool, pending: Int) -> AccountViewModel {
        let pk = connectedPubkey.lowercased()
        let rows: [AccountRow] = loggedIn ? companions.map { c in
            let connected = !pk.isEmpty && c.pubkey == pk
            return AccountRow(label: (connected ? "● " : "") + (c.name.isEmpty ? shortKey(c.pubkey) : c.name),
                              short: String(c.pubkey.prefix(8)), connected: connected)
        } : []

        // A link state is shown only for the companion connected NOW.
        let current: LinkState? = (!pk.isEmpty && link?.pubkey == pk) ? link : nil
        let name = current.map { $0.name.isEmpty ? shortKey($0.pubkey) : $0.name } ?? ""
        var linkText = ""
        var showRetry = false
        if loggedIn, let cur = current {
            switch cur.status {
            case .linked: linkText = "✓ " + name + " linked"
            case .working: linkText = "Linking " + name + "…"
            case .waiting: linkText = "Linking " + name + "… (waiting for the network)"
            case .unsupported: linkText = "This companion's firmware cannot sign; update it to link."
            case .failed: linkText = "Linking failed: " + cur.reason; showRetry = true
            case .idle: break
            }
        }

        var holdText = ""
        if holding {
            let n = String(pending)
            if !loggedIn { holdText = "Log in to contribute your data – " + n + " waiting" }
            else if let cur = current, cur.status == .failed || cur.status == .unsupported { holdText = "Not linked – " + n + " waiting" }
            else {
                holdText = "Linking " + (name.isEmpty ? "this companion" : name) + "… – " + n + " waiting"
                linkText = ""
            }
        }

        return AccountViewModel(
            visible: enabled || holding,
            mode: loggedIn ? .in : .out,
            who: loggedIn ? "Logged in as " + (displayName.isEmpty ? "(no display name)" : displayName) : "",
            rows: rows, linkText: linkText, showRetry: showRetry, holdText: holdText)
    }
}
