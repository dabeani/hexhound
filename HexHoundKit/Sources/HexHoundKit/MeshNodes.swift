// The nodes CoreScope knows, for the Map tab: every node with a position, heard in the
// last 30 days (what CoreScope's own map shows by default). /api/nodes has no area filter,
// so the whole list is read in pages of 500, the way CoreScope's map does it: `has_more`
// says whether another page follows (the server decides it before it filters a page, so a
// short page does not mean the end); an empty page always ends it.
import Foundation

public struct MeshNode: Equatable, Sendable {
    public let pubkey: String
    public let name: String
    /// repeater, companion, room, sensor, or "" when CoreScope does not know it.
    public let role: String
    public let lat: Double
    public let lon: Double
    /// Bytes of the key this node puts in a path (1–3), nil when CoreScope does not know.
    public let hashSize: Int?
    /// CoreScope's repeater scores (0–1), for ranking the important links.
    public let scores: NodeScores

    public init(pubkey: String, name: String, role: String, lat: Double, lon: Double, hashSize: Int? = nil,
                scores: NodeScores = NodeScores()) {
        self.pubkey = pubkey; self.name = name; self.role = role; self.lat = lat; self.lon = lon
        self.hashSize = hashSize.map { min(3, max(1, $0)) }
        self.scores = scores
    }

    public var position: LatLon { LatLon(lat: lat, lon: lon) }

    /// The path hash: the first 1–3 key bytes in hex ("A6", "A670", "A6703A"), one byte when
    /// the size is unknown.
    public var hash: String { String(pubkey.prefix(2 * (hashSize ?? 1))).uppercased() }

    /// The map label for a choice: name, hash, or both (the hash on a line under the name).
    /// A node without a name shows its hash.
    public func label(_ mode: NodeLabelMode) -> String {
        switch mode {
        case .hash: return hash
        case .name: return name.isEmpty ? hash : name
        case .both: return name.isEmpty ? hash : name + "\n" + hash
        }
    }
}

/// How useful CoreScope rates a repeater, on each of its axes (0 where it gives none).
public struct NodeScores: Equatable, Sendable {
    public var usefulness = 0.0, bridge = 0.0, redundancy = 0.0, traffic = 0.0
    public init(usefulness: Double = 0, bridge: Double = 0, redundancy: Double = 0, traffic: Double = 0) {
        self.usefulness = usefulness; self.bridge = bridge; self.redundancy = redundancy; self.traffic = traffic
    }
}

public enum NodeLabelMode: String, CaseIterable, Sendable {
    case name, hash, both
}

public enum MeshNodes {
    public static let pageSize = 500
    /// Never more than this many nodes (20 pages), whatever the server says.
    public static let cap = 10_000
    public static let lastHeard = "30d"
    static let roles: Set<String> = ["repeater", "companion", "room", "sensor"]

    public static func url(base: String, offset: Int) -> String {
        base + "/api/nodes?limit=\(pageSize)&offset=\(offset)&lastHeard=\(lastHeard)"
    }

    /// One page: its nodes that have a position, how many rows it had, and whether more follow
    /// (nil from a server too old to say).
    public static func parse(_ j: JSONValue) -> (nodes: [MeshNode], rows: Int, more: Bool?) {
        let rows = j["nodes"]?.array ?? j.array ?? []
        var out: [MeshNode] = []
        for n in rows {
            guard let pk = n["public_key"]?.string, let lat = n["lat"]?.double, let lon = n["lon"]?.double,
                  RadarGeo.valid(LatLon(lat: lat, lon: lon)) else { continue }
            let role = (n["role"]?.string ?? "").lowercased()
            out.append(MeshNode(pubkey: pk.lowercased(), name: n["name"]?.string ?? "",
                                role: roles.contains(role) ? role : "", lat: lat, lon: lon, hashSize: n["hash_size"]?.int,
                                scores: NodeScores(usefulness: n["usefulness_score"]?.double ?? 0, bridge: n["bridge_score"]?.double ?? 0,
                                                   redundancy: n["redundancy_score"]?.double ?? 0, traffic: n["traffic_share_score"]?.double ?? 0)))
        }
        return (out, rows.count, j["has_more"]?.bool)
    }

    /// Every page. Throws CoverageError like the coverage fetch (network, HTTP status).
    public static func fetchAll(http: HTTPClient, base: String) async throws -> [MeshNode] {
        var all: [MeshNode] = []
        var seen = Set<String>()
        var offset = 0
        while offset < cap {
            let r: HTTPResponse
            do { r = try await http.get(url(base: base, offset: offset), timeout: 20) } catch {
                throw CoverageError(kind: .network("\(error)"))
            }
            guard r.status == 200 else { throw CoverageError(kind: .http(r.status)) }
            guard let j = r.json else { throw CoverageError(kind: .badAnswer) }
            let page = parse(j)
            // Pages can shift while the list changes: a node seen twice is kept once.
            for n in page.nodes where seen.insert(n.pubkey).inserted { all.append(n) }
            if page.rows == 0 || page.more == false { break }
            if page.more == nil && page.rows < pageSize { break }
            offset += pageSize
        }
        return all
    }
}
