// Merge logic for the "recently heard nodes" list — Swift port of src/recent.js.
//
// A node can be heard under several keys: the 2-byte path hash (rxlog, path[last]) and
// its pubkey (32-byte advert, or 8-byte discover prefix). The path hash is the leading
// byte(s) of the pubkey, so one key is a prefix of the other for the same node. Such
// entries collapse into one row: the longest key kept, counts summed, newest shown.

public struct HeardEntry: Equatable, Sendable {
    public var key: String
    public var keylen: Int
    public var count: Int
    public var snr: Double?
    public var rssi: Int?
    public var src: HeardSource
    public var last: Millis
    /// Resolved name: nil = not resolved yet, "" = resolved to nothing.
    public var name: String?
    /// A name lookup is in flight (JS `_req`).
    public var requested: Bool

    public init(key: String, keylen: Int, count: Int, snr: Double?, rssi: Int?, src: HeardSource, last: Millis,
                name: String? = nil, requested: Bool = false) {
        self.key = key; self.keylen = keylen; self.count = count; self.snr = snr; self.rssi = rssi
        self.src = src; self.last = last; self.name = name; self.requested = requested
    }
}

public struct Reception: Sendable {
    public var key: String
    public var keylen: Int
    public var snr: Double?
    public var rssi: Int?
    public var src: HeardSource
    public var now: Millis
    public init(key: String, keylen: Int, snr: Double?, rssi: Int?, src: HeardSource, now: Millis) {
        self.key = key; self.keylen = keylen; self.snr = snr; self.rssi = rssi; self.src = src; self.now = now
    }
}

public enum Recent {
    /// One key is a prefix of the other (or equal), case-insensitive.
    public static func sameNode(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased(), y = b.lowercased()
        return x == y || x.hasPrefix(y) || y.hasPrefix(x)
    }

    /// The distinct nodes heard this session, prefix-related keys collapsed onto the longest.
    /// Returns true when the node is new to the list.
    @discardableResult
    public static func addNodeKey(_ keys: inout [String], _ key: String) -> Bool {
        let k = key.lowercased()
        for i in keys.indices where sameNode(keys[i], k) {
            if k.count > keys[i].count { keys[i] = k }
            return false
        }
        keys.append(k)
        return true
    }

    /// A NEW list with the reception merged in at the front, capped at `max`. Identity and
    /// count come from the merged set; snr/rssi/src/last from this reception. A resolved
    /// name / in-flight request carries over so resolution is not re-triggered.
    public static func upsertHeard(_ list: [HeardEntry], _ r: Reception, max: Int) -> [HeardEntry] {
        let matches = list.filter { sameNode($0.key, r.key) }
        let rest = list.filter { !sameNode($0.key, r.key) }
        var merged = HeardEntry(key: r.key, keylen: r.keylen, count: 0, snr: r.snr, rssi: r.rssi, src: r.src, last: r.now)
        for m in matches {
            merged.count += m.count
            if m.key.count > merged.key.count { merged.key = m.key; merged.keylen = m.keylen }
            if m.name != nil { merged.name = m.name }
            if m.requested { merged.requested = true }
        }
        merged.count += 1
        return Array(([merged] + rest).prefix(max))
    }
}
