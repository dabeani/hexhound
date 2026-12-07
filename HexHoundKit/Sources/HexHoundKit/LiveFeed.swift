// CoreScope's live feed, for the moving lines on the Map tab: the same WebSocket (/ws) its
// own live map listens to. Every packet an observer hears arrives as
// {"type":"packet","data":{…}} with `resolved_path` (the full key of each hop where CoreScope
// could tell which node it was, null where not), the observer, and for an advert the sender
// with its position. A route is drawn from the sender (if it says where it is) through every
// hop whose node has a position to the observer that heard it. One packet heard by several
// observers comes once per observer; each distinct route is drawn once.
import Foundation

public struct LivePacket: Equatable, Sendable {
    public let hash: String
    /// ADVERT, GRP_TXT, TXT_MSG, PATH, …
    public let type: String
    /// Full node keys per hop, lowercased; nil where CoreScope could not resolve the hop.
    public let hops: [String?]
    /// The observer's id (a key prefix), lowercased.
    public let observer: String
    /// An advert's sender and the position it announces.
    public let sender: String?
    public let senderPos: LatLon?
}

public enum LiveFeed {
    /// CoreScope's packet-type colours.
    public static let typeColors: [String: String] = [
        "ADVERT": "#22c55e", "GRP_TXT": "#3b82f6", "GRP_DATA": "#8b5cf6", "TXT_MSG": "#f59e0b",
        "ACK": "#6b7280", "REQ": "#a855f7", "RESPONSE": "#06b6d4", "TRACE": "#ec4899", "PATH": "#14b8a6",
        "ANON_REQ": "#f43f5e", "MULTIPART": "#0d9488", "CONTROL": "#b45309", "RAW_CUSTOM": "#c026d3",
    ]
    public static let otherColor = "#6b7280"
    public static func color(_ type: String) -> String { typeColors[type] ?? otherColor }

    /// wss://host/ws for an https CoreScope (ws:// for http); nil without one.
    public static func url(base: String) -> URL? {
        guard var c = URLComponents(string: base), let s = c.scheme?.lowercased(), s == "https" || s == "http" else { return nil }
        c.scheme = s == "https" ? "wss" : "ws"
        c.path = "/ws"
        c.query = nil
        return c.url
    }

    /// One message; nil for heartbeats and anything that is not a packet.
    public static func parse(_ text: String) -> LivePacket? {
        guard text.contains("\"packet\""), let j = try? JSONValue.parse(text),
              j["type"]?.string == "packet", let d = j["data"] else { return nil }
        let dec = d["decoded"]
        let type = dec?["header"]?["payloadTypeName"]?.string ?? dec?["payload"]?["type"]?.string ?? "UNKNOWN"
        let hops: [String?] = (d["resolved_path"]?.array ?? []).map { v in
            guard let s = v.string, s.count >= 16 else { return nil }
            return s.lowercased()
        }
        var sender: String?, pos: LatLon?
        if let p = dec?["payload"], let pk = p["pubKey"]?.string {
            sender = pk.lowercased()
            if let lat = p["lat"]?.double, let lon = p["lon"]?.double, RadarGeo.valid(LatLon(lat: lat, lon: lon)) {
                pos = LatLon(lat: lat, lon: lon)
            }
        }
        return LivePacket(hash: d["hash"]?.string ?? "", type: type, hops: hops,
                          observer: (d["observer_id"]?.string ?? "").lowercased(), sender: sender, senderPos: pos)
    }

    /// The route to draw: sender (when it gives a position), every hop with a known position,
    /// then the observer when it is a node with one. The same node twice in a row counts once.
    /// Fewer than two points: nothing to draw. `key` names the route (for drawing each once).
    public static func route(_ p: LivePacket, position: (String) -> LatLon?, observer: (String) -> (key: String, pos: LatLon)?)
        -> (points: [LatLon], key: String)? {
        var keys: [String] = [], pts: [LatLon] = []
        func add(_ k: String, _ pos: LatLon) {
            guard keys.last != k else { return }
            keys.append(k); pts.append(pos)
        }
        if let s = p.sender, let pos = p.senderPos ?? position(s) { add(s, pos) }
        for h in p.hops { if let h, let pos = position(h) { add(h, pos) } }
        if !p.observer.isEmpty, let o = observer(p.observer) { add(o.key, o.pos) }
        guard pts.count >= 2 else { return nil }
        return (pts, p.hash + "|" + keys.map { String($0.prefix(8)) }.joined(separator: ","))
    }
}

/// Remembers the last routes drawn, so the same one is not drawn again.
public struct LiveDeduper: Sendable {
    private var order: [String] = []
    private var seen = Set<String>()
    private let size: Int

    public init(size: Int = 400) { self.size = size }

    /// True the first time a key is offered (while it is still remembered).
    public mutating func isNew(_ key: String) -> Bool {
        guard seen.insert(key).inserted else { return false }
        order.append(key)
        if order.count > size { seen.remove(order.removeFirst()) }
        return true
    }
}
