// First-time setup: "Import from address". A CoreDrive RX deployment serves its runtime
// config.json next to index.html (coredrive-rx AGENTS.md: broker URL, login, CoreScope
// instance). The user types the deployment's address once; HexHound fetches that file and
// fills the server fields, so nobody has to copy a broker URL and password by hand.
//
// Only the server fields are taken. The deployment's feature switches are left alone: the
// transmitting features stay a choice made on this phone. The password is used, never
// shown or logged. Nothing is baked into the build: the address comes from the user.
import Foundation

public struct ImportedServers: Equatable, Sendable {
    public var mqttUrl: String
    public var mqttUsername: String
    public var mqttPassword: String
    public var corescopeUrl: String
}

public enum SetupImport {
    /// The config.json URL for what the user typed: "rx.example.org", "https://rx.example.org",
    /// "rx.example.org/beta/" or a full ".../config.json". nil when it is not a usable address.
    public static func configURL(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "https://" + s }
        guard let u = URL(string: s), let host = u.host, host.contains(".") || host == "localhost" else { return nil }
        if u.path.lowercased().hasSuffix(".json") { return s }
        // drop query / fragment, keep a sub-path deployment (".../beta/")
        var base = s
        if let i = base.firstIndex(where: { $0 == "?" || $0 == "#" }) { base = String(base[..<i]) }
        if let last = u.path.split(separator: "/").last, last.contains(".") {   // ".../index.html"
            base = String(base.dropLast(last.count))
        }
        if !base.hasSuffix("/") { base += "/" }
        return base + "config.json"
    }

    /// The server fields of a fetched config.json (the same rules as the web app's).
    public static func parse(_ text: String) throws -> ImportedServers {
        let c = try ConfigLoader.parseText(text)
        return ImportedServers(mqttUrl: c.mqttUrl, mqttUsername: c.mqttUsername, mqttPassword: c.mqttPassword,
                               corescopeUrl: c.corescopeUrl)
    }

    public enum Failure: Error, Equatable, Sendable {
        case badAddress
        case http(Int)
        case unreachable(String)
        case notAConfig(String)
    }

    public static func fetch(http: HTTPClient, input: String) async -> Result<ImportedServers, Failure> {
        guard let url = configURL(input) else { return .failure(.badAddress) }
        let r: HTTPResponse
        do { r = try await http.get(url, headers: ["Cache-Control": "no-cache"], timeout: 10) }
        catch { return .failure(.unreachable(String(describing: error))) }
        guard r.status == 200 else { return .failure(.http(r.status)) }
        do { return .success(try parse(String(decoding: r.body, as: UTF8.self))) }
        catch { return .failure(.notAConfig(String(describing: error))) }
    }
}
