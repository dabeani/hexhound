// The account step of the first-time setup: what the entered CoreScope says about logins,
// in one word the page can show (and the ready checklist can grade).
import Foundation

public enum AccountSetup {
    public enum Stage: Equatable, Sendable {
        case noServer      // no CoreScope address: nothing to log in to
        case checking      // asking the server
        case unreachable   // no answer: try again, or skip
        case notOffered    // the server has no accounts: nothing to do
        case optional      // accounts exist, uploads work without one
        case required      // only linked companions are accepted: log in
        case loggedIn
    }

    public static func stage(url: String, checking: Bool, discovered: Bool, enabled: Bool,
                             requireLinked: Bool, loggedIn: Bool) -> Stage {
        if url.trimmingCharacters(in: .whitespaces).isEmpty { return .noServer }
        if checking { return .checking }
        if !discovered { return .unreachable }
        if !enabled { return .notOffered }
        if loggedIn { return .loggedIn }
        return requireLinked ? .required : .optional
    }

    /// Whether setup may go on without a login: everything but a server that requires one.
    public static func canSkip(_ s: Stage) -> Bool { s != .required }
}
