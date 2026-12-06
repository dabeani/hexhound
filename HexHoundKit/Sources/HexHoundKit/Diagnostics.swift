// The diagnostics report a tester can send with one tap (Settings › Share diagnostics):
// the debug log's header (Uplink.buildLogHeader, unchanged), a block about the phone,
// the companion and the session, then the log lines. Everything passes redact() last,
// so a password or token that ended up in a log line or URL never leaves the phone.
import Foundation

public enum Diagnostics {
    public static let mask = "•••"

    /// Removes every secret (each non-empty value of 3+ characters) and the user:password
    /// part of any URL.
    public static func redact(_ text: String, secrets: [String]) -> String {
        var s = text
        for secret in Set(secrets.map { $0.trimmingCharacters(in: .whitespaces) }) where secret.count >= 3 {
            s = s.replacingOccurrences(of: secret, with: mask)
        }
        // scheme://user:pass@host or scheme://user@host → scheme://•••@host
        if let re = try? NSRegularExpression(pattern: "([a-zA-Z][a-zA-Z0-9+.-]*://)[^/@\\s]+@") {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1" + mask + "@")
        }
        return s
    }

    /// "key       value" rows under a "--- title ---" line, aligned like the log header.
    public static func block(_ title: String, _ rows: [(String, String)]) -> String {
        let w = max(10, rows.map(\.0.count).max() ?? 0)
        let body = rows.map { $0.0.padding(toLength: w, withPad: " ", startingAt: 0) + " " + $0.1 }
        return (["--- " + title + " ---"] + body).joined(separator: "\n") + "\n"
    }
}
