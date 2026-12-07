// Coverage that is already known: CoreScope's GET /api/rx-coverage (cmd/server/rx_dashboard.go
// handleRxCoverage), drawn on the Map tab under this session's live hexes.
//
//   /api/rx-coverage?bbox=minLat,minLon,maxLat,maxLon&z=<zoom>&days=<1…30>[&rx=<companion>][&gaps=1]
//
// Public (no login) whenever the operator has client RX coverage on — which a CoreScope
// that accepts this app's data has. A GeoJSON FeatureCollection of hex cells in the grid of
// ScreenHexGrid at res = z, each with its best SNR, reception count and the nodes heard
// there (strongest first, at most 25), capped at 5000 cells per answer (truncated: true).
// With gaps=1 also the cells someone drove through without hearing anything.
import Foundation

public struct CoverageNodeInfo: Equatable, Sendable {
    public let label: String   // the node's name, else its heard key
    public let snr: Double?
    public let count: Int
    /// The heard key prefix (hex, lowercased), "" when the server gives none.
    public var prefix: String = ""
    /// The node's name as the server gives it ("" when unknown).
    public var name: String = ""

    public init(label: String, snr: Double?, count: Int, prefix: String = "", name: String = "") {
        self.label = label; self.snr = snr; self.count = count; self.prefix = prefix; self.name = name
    }

    /// The node on the map this row stands for: the one whose key starts with the prefix (when
    /// only one does, and its name agrees if both have one), else the only one with that name.
    public func match(in nodes: [MeshNode]) -> MeshNode? {
        if prefix.count >= 2 {
            var hits = nodes.filter { $0.pubkey.hasPrefix(prefix) }
            if hits.count > 1, !name.isEmpty { hits = hits.filter { $0.name == name } }
            if hits.count == 1 { return hits[0] }
        }
        guard !name.isEmpty else { return nil }
        let named = nodes.filter { $0.name == name }
        return named.count == 1 ? named[0] : nil
    }
}

public struct CoverageCell: Equatable, Sendable {
    public let cell: String
    public let ring: [LatLon]
    public let count: Int
    public let bestSnr: Double?
    public let hasSig: Bool
    public let nodes: [CoverageNodeInfo]
    public let nodesTruncated: Bool
    public init(cell: String, ring: [LatLon], count: Int, bestSnr: Double?, hasSig: Bool, nodes: [CoverageNodeInfo], nodesTruncated: Bool) {
        self.cell = cell; self.ring = ring; self.count = count; self.bestSnr = bestSnr; self.hasSig = hasSig
        self.nodes = nodes; self.nodesTruncated = nodesTruncated
    }
}

public struct CoverageGapCell: Equatable, Sendable {
    public let cell: String
    public let ring: [LatLon]
    public let samples: Int
}

public struct CoverageAnswer: Equatable, Sendable {
    public let cells: [CoverageCell]
    public let gaps: [CoverageGapCell]
    public let truncated: Bool
    public init(cells: [CoverageCell], gaps: [CoverageGapCell], truncated: Bool) {
        self.cells = cells; self.gaps = gaps; self.truncated = truncated
    }
}

public struct CoverageBBox: Equatable, Sendable {
    public let minLat, minLon, maxLat, maxLon: Double
    public init(minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) {
        self.minLat = minLat; self.minLon = minLon; self.maxLat = maxLat; self.maxLon = maxLon
    }

    /// Grown by `f` of its size on every side (clamped to the map), so small pans and
    /// GPS-follow re-centring stay inside what was already loaded.
    public func padded(_ f: Double) -> CoverageBBox {
        let dLat = (maxLat - minLat) * f, dLon = (maxLon - minLon) * f
        return CoverageBBox(minLat: max(-ScreenHexGrid.maxLat, minLat - dLat), minLon: max(-180, minLon - dLon),
                            maxLat: min(ScreenHexGrid.maxLat, maxLat + dLat), maxLon: min(180, maxLon + dLon))
    }

    public func contains(_ o: CoverageBBox) -> Bool {
        o.minLat >= minLat && o.maxLat <= maxLat && o.minLon >= minLon && o.maxLon <= maxLon
    }

    public func contains(lat: Double, lon: Double) -> Bool {
        lat >= minLat && lat <= maxLat && lon >= minLon && lon <= maxLon
    }
}

public struct CoverageError: Error, CustomStringConvertible, Equatable {
    public enum Kind: Equatable, Sendable { case notEnabled, http(Int), badAnswer, network(String) }
    public let kind: Kind
    public var description: String {
        switch kind {
        case .notEnabled: return "RX coverage is not enabled on this CoreScope"
        case .http(let s): return "HTTP \(s)"
        case .badAnswer: return "not a coverage answer"
        case .network(let m): return m
        }
    }
}

public enum RxCoverage {
    public static let maxDays = 30

    /// The request URL. `rx` limits it to one companion's receptions ("mine").
    public static func url(base: String, bbox b: CoverageBBox, zoom: Int, days: Int, rx: String?, gaps: Bool) -> String {
        func n(_ d: Double) -> String { String(format: "%.5f", d) }
        var s = base + "/api/rx-coverage?bbox=" + [n(b.minLat), n(b.minLon), n(b.maxLat), n(b.maxLon)].joined(separator: ",")
        s += "&z=\(ScreenHexGrid.resForZoom(zoom))&days=\(min(maxDays, max(1, days)))"
        if let rx, Hex.isPubkey(rx) { s += "&rx=" + rx.lowercased() }
        if gaps { s += "&gaps=1" }
        return s
    }

    static func ring(_ geometry: JSONValue?) -> [LatLon]? {
        // GeoJSON Polygon: coordinates = [ [ [lon, lat], … ] ]
        guard let outer = geometry?["coordinates"]?[0]?.array else { return nil }
        var pts: [LatLon] = []
        for p in outer {
            guard let lon = p[0]?.double, let lat = p[1]?.double else { return nil }
            pts.append(LatLon(lat: lat, lon: lon))
        }
        return pts.count >= 4 ? pts : nil
    }

    public static func parse(_ json: JSONValue) throws -> CoverageAnswer {
        guard json["type"]?.string == "FeatureCollection", let feats = json["features"]?.array else {
            throw CoverageError(kind: .badAnswer)
        }
        var cells: [CoverageCell] = []
        for f in feats {
            guard let ring = ring(f["geometry"]), let p = f["properties"] else { continue }
            let nodes = (p["nodes"]?.array ?? []).map { n -> CoverageNodeInfo in
                let name = n["name"]?.string ?? ""
                let prefix = (n["prefix"]?.string ?? "").lowercased()
                return CoverageNodeInfo(label: name.isEmpty ? (n["prefix"]?.string ?? "?") : name,
                                        snr: n["snr"]?.double, count: n["count"]?.int ?? 0,
                                        prefix: prefix.allSatisfy(\.isHexDigit) ? prefix : "", name: name)
            }
            cells.append(CoverageCell(cell: p["cell"]?.string ?? "", ring: ring, count: p["count"]?.int ?? 0,
                                      bestSnr: p["best_snr"]?.double, hasSig: p["has_sig"]?.bool ?? (p["best_snr"]?.double != nil),
                                      nodes: nodes, nodesTruncated: p["nodes_truncated"]?.bool ?? false))
        }
        var gaps: [CoverageGapCell] = []
        for g in json["gaps"]?.array ?? [] {
            guard let ring = ring(g["geometry"]), let p = g["properties"] else { continue }
            gaps.append(CoverageGapCell(cell: p["cell"]?.string ?? "", ring: ring, samples: p["samples"]?.int ?? 0))
        }
        return CoverageAnswer(cells: cells, gaps: gaps, truncated: json["truncated"]?.bool ?? false)
    }

    /// Fetches and parses one view. 404 means the operator has RX coverage off.
    public static func fetch(http: HTTPClient, base: String, bbox: CoverageBBox, zoom: Int, days: Int,
                             rx: String?, gaps: Bool) async throws -> CoverageAnswer {
        let r: HTTPResponse
        do {
            r = try await http.get(url(base: base, bbox: bbox, zoom: zoom, days: days, rx: rx, gaps: gaps), timeout: 20)
        } catch {
            throw CoverageError(kind: .network("\(error)"))
        }
        if r.status == 404 { throw CoverageError(kind: .notEnabled) }
        guard r.status == 200 else { throw CoverageError(kind: .http(r.status)) }
        guard let j = r.json else { throw CoverageError(kind: .badAnswer) }
        return try parse(j)
    }
}
