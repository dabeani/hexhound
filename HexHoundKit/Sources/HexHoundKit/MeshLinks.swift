// The links between CoreScope's nodes, for two switches on the Map tab, as on CoreScope's
// own map:
// - Direct neighbours: tap a node and lines run to the nodes it hears directly. CoreScope
//   works them out from the paths it saw (/api/nodes/{key}/neighbors, at least 3 sightings);
//   where a hop's short hash fits several nodes it lists them all as candidates, and all are
//   shown (better an extra line than a missing one).
// - Important links: the top N links of the whole network (/api/analytics/neighbor-graph),
//   ranked the way CoreScope ranks them: the link's affinity times the mean of its two
//   nodes' score on the chosen axis (usefulness, bridge, redundancy, traffic share), or the
//   affinity alone. Links with an end that has no position, or that rank 0, are left out.
import Foundation

public struct MeshNeighbor: Equatable, Sendable {
    public let pubkey: String
    public let name: String
    public let role: String
    /// How often CoreScope saw the two next to each other.
    public let count: Int
    /// CoreScope's affinity, 0–1.
    public let score: Double
    public let distanceKm: Double?
    /// One of several nodes the hop's hash fits.
    public let ambiguous: Bool
}

public struct MeshEdge: Equatable, Sendable {
    public let a: String
    public let b: String
    /// Affinity, 0–1.
    public let score: Double
    public init(a: String, b: String, score: Double) { self.a = a; self.b = b; self.score = score }
}

/// What "important" means: CoreScope's "Rank by".
public enum LinkRank: String, CaseIterable, Sendable {
    case usefulness, bridge, redundancy, traffic, affinity

    func score(_ s: NodeScores) -> Double {
        switch self {
        case .usefulness: return s.usefulness
        case .bridge: return s.bridge
        case .redundancy: return s.redundancy
        case .traffic: return s.traffic
        case .affinity: return 1
        }
    }
}

public struct RankedLink: Equatable, Sendable {
    public let a: MeshNode
    public let b: MeshNode
    public let importance: Double
    /// Importance relative to the top link, 0–1 (the line's weight).
    public let weight: Double
}

public enum MeshLinks {
    public static let minCount = 3
    /// CoreScope's slider: 10–200 in steps of 10, 50 to start.
    public static let topRange = 10...200
    public static let topDefault = 50

    public static func neighborsURL(base: String, pubkey: String) -> String {
        base + "/api/nodes/\(pubkey)/neighbors?min_count=\(minCount)"
    }

    public static func graphURL(base: String) -> String {
        base + "/api/analytics/neighbor-graph?min_count=1&min_score=0"
    }

    /// A node's neighbours, strongest first; an ambiguous hop gives each candidate.
    public static func parseNeighbors(_ j: JSONValue) -> [MeshNeighbor] {
        var out: [MeshNeighbor] = []
        var seen = Set<String>()
        for n in j["neighbors"]?.array ?? [] {
            let count = n["count"]?.int ?? 0, score = n["score"]?.double ?? 0, km = n["distance_km"]?.double
            func add(_ pk: String?, _ name: String?, _ role: String?, ambiguous: Bool) {
                guard let pk = pk?.lowercased(), !pk.isEmpty, seen.insert(pk).inserted else { return }
                out.append(MeshNeighbor(pubkey: pk, name: name ?? "", role: (role ?? "").lowercased(), count: count,
                                        score: score, distanceKm: km, ambiguous: ambiguous))
            }
            if let pk = n["pubkey"]?.string {
                add(pk, n["name"]?.string, n["role"]?.string, ambiguous: n["ambiguous"]?.bool ?? false)
            }
            for c in n["candidates"]?.array ?? [] {
                add(c["pubkey"]?.string, c["name"]?.string, c["role"]?.string, ambiguous: true)
            }
        }
        return out.sorted { $0.score > $1.score }
    }

    public static func parseGraph(_ j: JSONValue) -> [MeshEdge] {
        (j["edges"]?.array ?? []).compactMap { e in
            guard let a = e["source"]?.string, let b = e["target"]?.string else { return nil }
            return MeshEdge(a: a.lowercased(), b: b.lowercased(), score: e["score"]?.double ?? 0)
        }
    }

    public static func fetchNeighbors(http: HTTPClient, base: String, pubkey: String) async throws -> [MeshNeighbor] {
        parseNeighbors(try await getJSON(http, neighborsURL(base: base, pubkey: pubkey), timeout: 15))
    }

    /// The whole graph (a few MB on a big network): fetched when the switch goes on, then
    /// kept for a while.
    public static func fetchGraph(http: HTTPClient, base: String) async throws -> [MeshEdge] {
        parseGraph(try await getJSON(http, graphURL(base: base), timeout: 40))
    }

    private static func getJSON(_ http: HTTPClient, _ url: String, timeout: TimeInterval) async throws -> JSONValue {
        let r: HTTPResponse
        do { r = try await http.get(url, timeout: timeout) } catch { throw CoverageError(kind: .network("\(error)")) }
        guard r.status == 200 else { throw CoverageError(kind: .http(r.status)) }
        guard let j = r.json else { throw CoverageError(kind: .badAnswer) }
        return j
    }

    /// The `top` most important links whose two ends are on the map.
    public static func top(_ edges: [MeshEdge], nodes: [String: MeshNode], rank: LinkRank, top: Int) -> [RankedLink] {
        var scored: [(a: MeshNode, b: MeshNode, imp: Double)] = []
        for e in edges {
            guard let a = nodes[e.a], let b = nodes[e.b] else { continue }
            let imp = rank == .affinity ? e.score : e.score * (rank.score(a.scores) + rank.score(b.scores)) / 2
            if imp > 0 { scored.append((a, b, imp)) }
        }
        scored.sort { $0.imp > $1.imp }
        let best = scored.prefix(max(0, top))
        let maxImp = best.first?.imp ?? 1
        return best.map { RankedLink(a: $0.a, b: $0.b, importance: $0.imp, weight: maxImp > 0 ? $0.imp / maxImp : 0) }
    }
}
