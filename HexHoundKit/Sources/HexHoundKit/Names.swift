// On-the-fly node-name resolution — Swift port of src/names.js. Per heard prefix/pubkey,
// one request to CoreScope's resolve endpoint (config resolveUrl), cached for the
// session, so each distinct node is fetched at most once. A name comes back only when
// the prefix resolves uniquely; ambiguous/unknown → "" (the caller shows the prefix).
//
// One exception: a path hash. Only a node that forwards can put its hash in a path, and
// companions and sensors do not forward by default (companion_radio/MyMesh.cpp:486). So
// when the resolver calls a path hash ambiguous, the candidates are fetched from
// searchUrl and companions/sensors discarded; exactly one forwarder left → that node.
import Foundation

public enum NamesSupport {
    /// Roles that retransmit (simple_repeater and simple_room_server allowPacketForward).
    static let forwarderRoles: Set<String> = ["repeater", "room"]
    /// /api/nodes/search returns at most this many rows; a full page may have cut a
    /// candidate off, so it never decides anything.
    static let searchLimit = 10

    /// Keys of 4 bytes or fewer only come from a path hop (rxlog).
    public static func isPathHash(_ key: String) -> Bool { key.count <= 8 }

    /// The one forwarding node among search results whose pubkey starts with `prefix`;
    /// ("", "") when none, several, or the page was full.
    public static func pickForwarder(_ nodes: JSONValue?, prefix: String) -> (pubkey: String, name: String) {
        guard let list = nodes?.array, list.count < searchLimit else { return ("", "") }
        let hits = list.filter { n in
            guard let pk = n["public_key"]?.string, let role = n["role"]?.string else { return false }
            return pk.lowercased().hasPrefix(prefix) && forwarderRoles.contains(role)
        }
        guard hits.count == 1 else { return ("", "") }
        let name = hits[0]["name"].flatMap { $0.truthy ? $0.jsString : nil } ?? ""
        return (hits[0]["public_key"]!.string!.lowercased(), name)
    }

    /// encodeURIComponent.
    public static func encodeURIComponent(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        allowed.insert(charactersIn: "-_.!~*'()")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

@MainActor
public final class NameResolver {
    struct Hit { let pubkey: String; let name: String }
    private var cache: [String: Hit] = [:]
    private let http: HTTPClient
    private let config: @MainActor () -> Config?

    public init(http: HTTPClient, config: @escaping @MainActor () -> Config?) {
        self.http = http
        self.config = config
    }

    private func configured() -> Bool { !(config()?.resolveUrl.isEmpty ?? true) }

    /// One key → Hit. nil on a network error, which is not cached so a later call
    /// retries; every other outcome is cached.
    private func lookup(_ k: String) async -> Hit? {
        if let h = cache[k] { return h }
        guard let c = config() else { return nil }
        do {
            let r = try await http.get(c.resolveUrl + "?prefix=" + NamesSupport.encodeURIComponent(k), timeout: 10)
            var hit = Hit(pubkey: "", name: "")
            if (200..<300).contains(r.status) {
                guard let j = r.json else { throw NetworkError("resolve answered something that is not JSON") }
                if !(j["ambiguous"]?.truthy ?? false) {
                    hit = Hit(pubkey: j["pubkey"].flatMap { $0.truthy ? $0.jsString : nil } ?? "",
                              name: j["name"].flatMap { $0.truthy ? $0.jsString : nil } ?? "")
                } else if NamesSupport.isPathHash(k) && !c.searchUrl.isEmpty {
                    let s = try await http.get(c.searchUrl + "?q=" + NamesSupport.encodeURIComponent(k), timeout: 10)
                    if (200..<300).contains(s.status) {
                        guard let sj = s.json else { throw NetworkError("search answered something that is not JSON") }
                        let f = NamesSupport.pickForwarder(sj["nodes"], prefix: k)
                        hit = Hit(pubkey: f.pubkey, name: f.name)
                    }
                }
            }
            if let h = cache[k] { return h } // a concurrent lookup or rememberName won
            cache[k] = hit
            return hit
        } catch {
            return nil // transient — left uncached so it can retry
        }
    }

    /// A heard key (prefix or full pubkey) → name; "" when unconfigured, ambiguous, unknown.
    public func resolveName(_ key: String) async -> String {
        guard configured() else { return "" }
        return await lookup(key.lowercased())?.name ?? ""
    }

    /// A heard key → full 32-byte pubkey; a full 64-hex key is returned as-is with no request.
    public func resolvePubkey(_ key: String) async -> String {
        let k = key.lowercased()
        if Hex.isPubkey(k) { return k }
        guard configured() else { return "" }
        return await lookup(k)?.pubkey ?? ""
    }

    /// true only when CoreScope answered for this pubkey without a name; nil when that
    /// cannot be known (unconfigured, network error). A node is only asked on true.
    public func nameMissing(_ pubkey: String) async -> Bool? {
        guard configured() else { return nil }
        guard let h = await lookup(pubkey.lowercased()) else { return nil }
        return h.name.isEmpty
    }

    /// Files a name the node itself gave (ANON_REQ_TYPE_OWNER).
    public func rememberName(_ pubkey: String, _ name: String) {
        let k = pubkey.lowercased()
        cache[k] = Hit(pubkey: k, name: name)
    }
}
