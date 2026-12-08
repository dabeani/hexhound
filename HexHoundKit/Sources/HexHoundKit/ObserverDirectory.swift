// The CoreScope picker: meshcore.observer lists mesh analyzers by country (CoreScope, but
// also MeshLog, Beacon and other maps). The page keeps them in one script object,
//   const tree = { Austria: { logger: "https://…", … }, … }
// which parse() reads. Each address is then asked GET /api/config/client: a CoreScope
// answers JSON with its healthThresholds; anything else (another tool, a bot check, a
// 404, no answer) is not offered. clientRxCoverage says whether that CoreScope draws the
// coverage that clients like HexHound send, which the map's coverage layer needs.
import Foundation

public enum ObserverDirectory {
    public static let pageURL = "https://meshcore.observer/"
    public static let probeTimeout: TimeInterval = 6

    public struct Entry: Equatable, Sendable, Identifiable {
        public let country: String
        public let name: String
        public let url: String
        public var id: String { url }
        public init(country: String, name: String, url: String) { self.country = country; self.name = name; self.url = url }
    }

    public enum Kind: Equatable, Sendable {
        /// A CoreScope; `coverage`: it shows client receive coverage (the map's coverage layer).
        case coreScope(coverage: Bool)
        /// Not a CoreScope, or it could not be asked (bot check, offline).
        case other
    }

    public struct Found: Equatable, Sendable, Identifiable {
        public let entry: Entry
        public let kind: Kind
        public var id: String { entry.id }
        public init(entry: Entry, kind: Kind) { self.entry = entry; self.kind = kind }
    }

    /// The entries of the page's `tree`, in the page's order. Keys may be bare or quoted.
    public static func parse(html: String) -> [Entry] {
        guard let start = html.range(of: "tree")?.lowerBound,
              let open = html[start...].firstIndex(of: "{") else { return [] }
        // the whole object literal, by its braces
        var depth = 0, end = open
        for i in html[open...].indices {
            if html[i] == "{" { depth += 1 } else if html[i] == "}" { depth -= 1; if depth == 0 { end = i; break } }
        }
        guard depth == 0, end > open else { return [] }
        let body = String(html[html.index(after: open)..<end])
        let group = try! NSRegularExpression(pattern: #"["']?([A-Za-z0-9_ .\-]+)["']?\s*:\s*\{([^{}]*)\}"#)
        let item = try! NSRegularExpression(pattern: #"["']?([A-Za-z0-9_ .\-]+)["']?\s*:\s*["'](https?://[^"'\s]+)["']"#)
        func str(_ s: String, _ r: NSRange) -> String { Range(r, in: s).map { s[$0].trimmingCharacters(in: .whitespaces) } ?? "" }
        var out: [Entry] = []
        for g in group.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            let country = spaced(str(body, g.range(at: 1)))
            let inner = str(body, g.range(at: 2))
            for m in item.matches(in: inner, range: NSRange(inner.startIndex..., in: inner)) {
                var url = str(inner, m.range(at: 2))
                while url.hasSuffix("/") { url.removeLast() }
                guard !out.contains(where: { $0.url == url }) else { continue }
                out.append(Entry(country: country, name: str(inner, m.range(at: 1)), url: url))
            }
        }
        return out
    }

    /// "CzechRepublic" → "Czech Republic"; "USA" stays.
    static func spaced(_ s: String) -> String {
        var r = ""
        var prev: Character?
        for c in s {
            if let p = prev, c.isUppercase, p.isLowercase { r.append(" ") }
            r.append(c); prev = c
        }
        return r
    }

    /// What an answer to GET /api/config/client says about the server.
    public static func kind(status: Int, json: JSONValue?) -> Kind {
        guard status == 200, let j = json, j.object != nil, j["healthThresholds"]?.object != nil else { return .other }
        return .coreScope(coverage: j["clientRxCoverage"] == .bool(true))
    }

    public static func probe(http: HTTPClient, _ e: Entry) async -> Found {
        do {
            let r = try await http.send(method: "GET", url: e.url + "/api/config/client", headers: ["Accept": "application/json"],
                                        body: nil, timeout: probeTimeout)
            return Found(entry: e, kind: kind(status: r.status, json: r.json))
        } catch {
            return Found(entry: e, kind: .other)
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case unreachable
        case http(Int)
        /// The page answered, but without a list.
        case noList
    }

    /// The page, read and every entry asked at once; in the page's order.
    public static func load(http: HTTPClient) async -> Result<[Found], Failure> {
        let r: HTTPResponse
        do { r = try await http.send(method: "GET", url: pageURL, headers: [:], body: nil, timeout: 10) } catch { return .failure(.unreachable) }
        guard r.status == 200 else { return .failure(.http(r.status)) }
        let entries = parse(html: r.text)
        guard !entries.isEmpty else { return .failure(.noList) }
        let found = await withTaskGroup(of: Found.self) { g in
            for e in entries { g.addTask { await probe(http: http, e) } }
            var all: [Found] = []
            for await f in g { all.append(f) }
            return all
        }
        return .success(entries.compactMap { e in found.first { $0.entry == e } })
    }
}
