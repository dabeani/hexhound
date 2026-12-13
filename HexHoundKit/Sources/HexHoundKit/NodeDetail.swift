// What CoreScope's node page shows, for the node sheet's tabs: the details (/api/nodes/{pk}
// with /health for the packet counts), the analytics (/analytics?days=) and the reach
// (/reach?days=). Each is read when its tab is opened; nothing about the user is sent.
import Foundation

/// CoreScope's ISO dates, with or without fractional seconds.
public enum CSDate {
    // Made once: parsing a node list used to build two formatters per date (thread-safe once set up).
    private nonisolated(unsafe) static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private nonisolated(unsafe) static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    public static func parse(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        if let d = withFraction.date(from: s) { return d }
        return plain.date(from: s)
    }
}

// MARK: Details

public struct NodeDetail: Equatable, Sendable {
    public var lastHeard: Date?
    public var lastRelayed: Date?
    public var firstSeen: Date?
    public var relayActive = false
    public var relays1h: Int?
    public var relays24h: Int?
    public var usefulness: Double?
    public var usefulnessGrade: String?
    public var trafficShare: Double?
    public var bridge: Double?
    public var redundancy: Double?
    public var scopes: [String] = []
    public var hashSize: Int?
    public var multiByte: String?
    /// From /health:
    public var totalPackets: Int?
    public var totalSeen: Int?
    public var packetsToday: Int?
    public var hopsMedian: Double?
    public var hopsP90: Double?
    public var observers: [DetailObserver] = []
    /// Its own adverts, newest first (from the node record).
    public var recentAdverts: [RecentPacket] = []
    /// Packets it was in, as sender or relay, newest first (from /health).
    public var recentPackets: [RecentPacket] = []

    public init() {}

    /// Active: heard in the last 24 hours (CoreScope's own rule for the green dot).
    public func active(now: Date = Date()) -> Bool { lastHeard.map { now.timeIntervalSince($0) < 86_400 } ?? false }
}

/// One packet in the node page's lists.
public struct RecentPacket: Equatable, Sendable {
    public let hash: String
    public let at: Date?
    /// ADVERT, GRP_TXT, …
    public let type: String
    /// flood or direct (adverts), "" when not said.
    public let kind: String
    /// The observer that reported this copy.
    public let observer: String
    public let snr: Double?
    public let rssi: Double?
    /// Hops in the path it arrived with.
    public let hops: Int
    /// How many observers heard it.
    public let seen: Int
}

public struct DetailObserver: Equatable, Sendable {
    public let name: String
    public let avgSnr: Double?
    public let packets: Int
}

// MARK: Analytics

public struct NodeAnalytics: Equatable, Sendable {
    public struct Bucket: Equatable, Sendable {
        public let at: Date
        public let certain: Int
        public let total: Int
        public var uncertain: Int { max(0, total - certain) }
    }
    public struct HeardBy: Equatable, Sendable {
        public let name: String
        public let count: Int
        public let p10, median, p90: Double?
        /// The last 24 h against the earlier part of the window (nil: not enough to say).
        public let change: Double?
    }
    public var days = 7
    public var availabilityPct: Double?
    public var signalGrade: String?
    public var packetsPerDay: Double?
    public var observers: Int?
    public var relayPct: Double?
    public var longestSilenceS: Double?
    public var totalPackets: Int?
    public var timeline: [Bucket] = []
    public var heardBy: [HeardBy] = []
    public var snr: [Double] = []
    /// Packets per weekday (0 = Sunday) and hour, UTC.
    public var heatmap: [[Int]] = Array(repeating: Array(repeating: 0, count: 24), count: 7)
    public var packetTypes: [(type: String, count: Int)] = []

    public init() {}

    public static func == (a: NodeAnalytics, b: NodeAnalytics) -> Bool {
        a.days == b.days && a.timeline == b.timeline && a.heardBy == b.heardBy && a.totalPackets == b.totalPackets
            && a.packetTypes.map(\.type) == b.packetTypes.map(\.type) && a.packetTypes.map(\.count) == b.packetTypes.map(\.count)
    }
}

// MARK: Reach

public struct ReachLink: Equatable, Sendable {
    public let pubkey: String
    public let name: String
    public let role: String
    public let lat: Double?
    public let lon: Double?
    public let weHear: Int
    public let theyHear: Int
    /// The weaker direction (0 for a one-way link).
    public let bottleneck: Int
    public let twoWay: Bool
    public let distanceKm: Double?
    public var position: LatLon? { lat.flatMap { la in lon.map { LatLon(lat: la, lon: $0) } } }
    public var tier: ReachTier { ReachTier(self) }
}

/// CoreScope's bottleneck tiers.
public enum ReachTier: String, Sendable {
    case strong, medium, weak, oneWay
    public init(_ l: ReachLink) {
        if !l.twoWay || l.bottleneck <= 0 { self = .oneWay }
        else if l.bottleneck >= 300 { self = .strong }
        else if l.bottleneck >= 100 { self = .medium }
        else { self = .weak }
    }
    public var color: String {
        switch self { case .strong: "#22a34a"; case .medium: "#d4a017"; case .weak: "#dc3545"; case .oneWay: "#8a8f98" }
    }
}

public struct NodeReach: Equatable, Sendable {
    public var days = 7
    public var neighbours: Int?
    public var rank: Int?
    public var rankOf: Int?
    public var relayObservations: Int?
    public var twoWay: Int?
    public var directObservers: Int?
    /// Strongest first.
    public var links: [ReachLink] = []
    public init() {}
}

// MARK: Reading

public enum NodeDetails {
    public static let analyticsDays = [1, 7, 30, 365]
    public static let reachDays = [1, 7, 14, 30]

    static func enc(_ pk: String) -> String { pk.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pk }
    public static func nodeURL(base: String, pubkey: String) -> String { base + "/api/nodes/" + enc(pubkey) }
    public static func healthURL(base: String, pubkey: String) -> String { nodeURL(base: base, pubkey: pubkey) + "/health" }
    public static func analyticsURL(base: String, pubkey: String, days: Int) -> String { nodeURL(base: base, pubkey: pubkey) + "/analytics?days=\(days)" }
    public static func reachURL(base: String, pubkey: String, days: Int) -> String { nodeURL(base: base, pubkey: pubkey) + "/reach?days=\(days)" }

    /// The node record and (when given) its /health answer.
    public static func parseDetail(node j: JSONValue, health h: JSONValue?) -> NodeDetail {
        var d = NodeDetail()
        let n = j["node"] ?? j
        d.lastHeard = CSDate.parse(n["last_heard"]?.string ?? n["last_seen"]?.string)
        d.lastRelayed = CSDate.parse(n["last_relayed"]?.string)
        d.firstSeen = CSDate.parse(n["first_seen"]?.string)
        d.relayActive = n["relay_active"]?.bool ?? false
        d.relays1h = n["relay_count_1h"]?.int
        d.relays24h = n["relay_count_24h"]?.int
        d.usefulness = n["usefulness_score"]?.double
        d.usefulnessGrade = n["usefulness_grade"]?.string
        d.trafficShare = n["traffic_share_score"]?.double
        d.bridge = n["bridge_score"]?.double
        d.redundancy = n["redundancy_score"]?.double
        d.scopes = (n["transported_scopes"]?.array ?? []).compactMap { $0.string ?? $0["name"]?.string }
        d.hashSize = n["hash_size"]?.int ?? n["multi_byte_max_hash_size"]?.int
        d.multiByte = n["multi_byte_status"]?.string
        if let h {
            let s = h["stats"]
            d.totalPackets = s?["totalPackets"]?.int ?? s?["totalTransmissions"]?.int
            d.totalSeen = s?["totalObservations"]?.int
            d.packetsToday = s?["packetsToday"]?.int
            d.hopsMedian = s?["pathHops"]?["median"]?.double
            d.hopsP90 = s?["pathHops"]?["p90"]?.double
            if d.lastHeard == nil { d.lastHeard = CSDate.parse(s?["lastHeard"]?.string) }
            d.observers = (h["observers"]?.array ?? []).map {
                DetailObserver(name: $0["observer_name"]?.string ?? "?", avgSnr: $0["avgSnr"]?.double, packets: $0["packetCount"]?.int ?? 0)
            }.sorted { $0.packets > $1.packets }
            d.recentPackets = recent(h["recentPackets"])
        }
        d.recentAdverts = recent(j["recentAdverts"])
        return d
    }

    static func recent(_ v: JSONValue?) -> [RecentPacket] {
        (v?.array ?? []).map { p in
            let hops = (p["path_json"]?.string).flatMap { try? JSONValue.parse($0) }?.array?.count ?? p["_parsedPath"]?.array?.count ?? 0
            let kind = p["advert_kind"]?.string ?? (p["route_type"]?.int).map { $0 == 2 || $0 == 3 ? "direct" : "flood" } ?? ""
            return RecentPacket(hash: p["hash"]?.string ?? "", at: CSDate.parse(p["timestamp"]?.string ?? p["first_seen"]?.string),
                                type: p["payload_type"]?.int.map(payloadName) ?? "?", kind: kind,
                                observer: p["observer_name"]?.string ?? "", snr: p["snr"]?.double, rssi: p["rssi"]?.double,
                                hops: hops, seen: p["observation_count"]?.int ?? 1)
        }.sorted { ($0.at ?? .distantPast) > ($1.at ?? .distantPast) }
    }

    /// CoreScope's own pages for a node and a packet (opened in the browser).
    public static func webURL(base: String, pubkey: String) -> URL? { URL(string: base + "/#/nodes/" + enc(pubkey)) }
    public static func webURL(base: String, packet hash: String) -> URL? { URL(string: base + "/#/packets/" + enc(hash)) }

    public static func parseAnalytics(_ j: JSONValue, days: Int) -> NodeAnalytics {
        var a = NodeAnalytics()
        a.days = days
        let c = j["computedStats"]
        a.availabilityPct = c?["availabilityPct"]?.double
        a.signalGrade = c?["signalGrade"]?.string
        a.packetsPerDay = c?["avgPacketsPerDay"]?.double
        a.observers = c?["uniqueObservers"]?.int
        a.relayPct = c?["relayPct"]?.double
        a.longestSilenceS = c?["longestSilenceMs"]?.double.map { $0 / 1000 }
        a.totalPackets = c?["totalPackets"]?.int
        a.timeline = (j["activityTimeline"]?.array ?? []).compactMap { b in
            guard let at = CSDate.parse(b["bucket"]?.string) else { return nil }
            let total = b["count"]?.int ?? 0
            return NodeAnalytics.Bucket(at: at, certain: min(total, b["certain"]?.int ?? total), total: total)
        }
        a.heardBy = (j["heardBy"]?.array ?? []).map { h in
            let recent = h["recentMedianSnr"]?.double, earlier = h["earlierMedianSnr"]?.double
            return NodeAnalytics.HeardBy(name: h["observer_name"]?.string ?? "?", count: h["count"]?.int ?? 0,
                                         p10: h["p10Snr"]?.double, median: h["medianSnr"]?.double, p90: h["p90Snr"]?.double,
                                         change: recent.flatMap { r in earlier.map { r - $0 } })
        }
        a.snr = (j["snrTrend"]?.array ?? []).compactMap { $0["snr"]?.double }
        for cell in j["uptimeHeatmap"]?.array ?? [] {
            if let d = cell["dayOfWeek"]?.int, let h = cell["hour"]?.int, (0..<7).contains(d), (0..<24).contains(h) {
                a.heatmap[d][h] = cell["count"]?.int ?? 0
            }
        }
        a.packetTypes = (j["packetTypeBreakdown"]?.array ?? []).compactMap { p in
            guard let t = p["payload_type"]?.int, let n = p["count"]?.int, n > 0 else { return nil }
            return (payloadName(t), n)
        }.sorted { $0.count > $1.count }
        return a
    }

    public static func parseReach(_ j: JSONValue, days: Int) -> NodeReach {
        var r = NodeReach()
        r.days = days
        let i = j["importance"]
        r.neighbours = i?["neighbor_degree"]?.int
        r.rank = i?["degree_rank"]?.int
        r.rankOf = i?["nodes_with_edges"]?.int
        r.relayObservations = i?["relay_observations"]?.int
        r.twoWay = i?["bidirectional_links"]?.int
        r.directObservers = i?["direct_observers"]?.int ?? j["direct_observers"]?.array?.count
        r.links = (j["links"]?.array ?? []).compactMap { l in
            guard let pk = l["pubkey"]?.string else { return nil }
            let lat = l["lat"]?.double, lon = l["lon"]?.double
            let pos = lat.flatMap { la in lon.map { LatLon(lat: la, lon: $0) } }
            return ReachLink(pubkey: pk.lowercased(), name: l["name"]?.string ?? "", role: (l["role"]?.string ?? "").lowercased(),
                             lat: pos.flatMap { RadarGeo.valid($0) ? $0.lat : nil }, lon: pos.flatMap { RadarGeo.valid($0) ? $0.lon : nil },
                             weHear: l["we_hear"]?.int ?? 0, theyHear: l["they_hear"]?.int ?? 0,
                             bottleneck: l["bottleneck"]?.int ?? 0, twoWay: l["bidir"]?.bool ?? false, distanceKm: l["distance_km"]?.double)
        }.sorted { ($0.bottleneck, $0.weHear + $0.theyHear) > ($1.bottleneck, $1.weHear + $1.theyHear) }
        return r
    }

    /// MeshCore's payload type names (CoreScope's labels).
    public static func payloadName(_ t: Int) -> String {
        let names = [0: "REQ", 1: "RESPONSE", 2: "TXT_MSG", 3: "ACK", 4: "ADVERT", 5: "GRP_TXT", 6: "GRP_DATA",
                     7: "ANON_REQ", 8: "PATH", 9: "TRACE", 10: "MULTIPART", 11: "CONTROL", 15: "RAW_CUSTOM"]
        return names[t] ?? "TYPE \(t)"
    }

    // MARK: Fetching (errors as CoverageError, like the other CoreScope reads)

    public static func fetchDetail(http: HTTPClient, base: String, pubkey: String) async throws -> NodeDetail {
        async let node = getJSON(http, nodeURL(base: base, pubkey: pubkey), timeout: 20)
        // the counts are a bonus: the details still show without them
        let health = try? await getJSON(http, healthURL(base: base, pubkey: pubkey), timeout: 20)
        return parseDetail(node: try await node, health: health)
    }

    public static func fetchAnalytics(http: HTTPClient, base: String, pubkey: String, days: Int) async throws -> NodeAnalytics {
        parseAnalytics(try await getJSON(http, analyticsURL(base: base, pubkey: pubkey, days: days), timeout: 30), days: days)
    }

    public static func fetchReach(http: HTTPClient, base: String, pubkey: String, days: Int) async throws -> NodeReach {
        parseReach(try await getJSON(http, reachURL(base: base, pubkey: pubkey, days: days), timeout: 30), days: days)
    }

    private static func getJSON(_ http: HTTPClient, _ url: String, timeout: TimeInterval) async throws -> JSONValue {
        let r: HTTPResponse
        do { r = try await http.get(url, timeout: timeout) } catch { throw CoverageError(kind: .network("\(error)")) }
        guard r.status == 200 else { throw CoverageError(kind: .http(r.status)) }
        guard let j = r.json else { throw CoverageError(kind: .badAnswer) }
        return j
    }
}
