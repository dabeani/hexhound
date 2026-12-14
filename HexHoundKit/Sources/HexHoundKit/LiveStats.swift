// The numbers of the Apple TV's live view: what CoreScope's live feed carried lately.
// Packets per minute, the packet types of the last ten minutes, the nodes that took part,
// the busiest repeater, and the last packets as a list. Bounded: old entries go, so the
// memory stays the same however long the screen runs.
import Foundation

public struct LiveStats: Sendable {
    public struct Recent: Equatable, Sendable, Identifiable {
        public let id: Int
        public let type: String
        /// The sender (adverts) or the first known hop; the observer that heard it.
        public let from: String?
        public let heardBy: String?
        public let hops: Int
        public let at: Double
    }

    /// The window the type counts, active nodes and busiest node cover (seconds).
    public static let windowS: Double = 600
    public static let recentMax = 12

    private var times: [Double] = []                    // every packet in the window
    private var typed: [(at: Double, type: String)] = []
    private var seen: [(at: Double, key: String)] = []
    private(set) public var recent: [Recent] = []
    private(set) public var total = 0
    private var seq = 0

    public init() {}

    /// One packet: its type, the node keys that carried it (sender, hops, observer; any
    /// unknown left out) and display names for the list.
    public mutating func add(type: String, keys: [String], from: String?, heardBy: String?, hops: Int, now: Double) {
        total += 1
        seq += 1
        times.append(now)
        typed.append((now, type))
        for k in Set(keys) { seen.append((now, k)) }
        recent.insert(Recent(id: seq, type: type, from: from, heardBy: heardBy, hops: hops, at: now), at: 0)
        if recent.count > Self.recentMax { recent.removeLast(recent.count - Self.recentMax) }
        prune(now)
    }

    /// Drops what left the window (also called by the screen's clock when nothing arrives).
    public mutating func prune(_ now: Double) {
        let cut = now - Self.windowS
        if let i = times.firstIndex(where: { $0 >= cut }) { times.removeFirst(i) } else { times.removeAll() }
        if let i = typed.firstIndex(where: { $0.at >= cut }) { typed.removeFirst(i) } else { typed.removeAll() }
        if let i = seen.firstIndex(where: { $0.at >= cut }) { seen.removeFirst(i) } else { seen.removeAll() }
    }

    /// Packets in the last 60 seconds.
    public func perMinute(now: Double) -> Int { times.reversed().prefix { $0 >= now - 60 }.count }

    /// Packets per minute for each of the last `minutes` minutes, oldest first (the sparkline).
    public func perMinuteHistory(now: Double, minutes: Int = 10) -> [Int] {
        var out = Array(repeating: 0, count: minutes)
        for t in times {
            let m = Int((now - t) / 60)
            if m >= 0 && m < minutes { out[minutes - 1 - m] += 1 }
        }
        return out
    }

    /// The packet types of the window, most first.
    public var types: [(type: String, count: Int)] {
        var c: [String: Int] = [:]
        for t in typed { c[t.type, default: 0] += 1 }
        return c.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.type < $1.type }
    }

    /// Different nodes that took part in the window.
    public var activeNodes: Int { Set(seen.map(\.key)).count }

    /// The node in the most packets of the window, with its count.
    public var busiest: (key: String, count: Int)? {
        var c: [String: Int] = [:]
        for s in seen { c[s.key, default: 0] += 1 }
        return c.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }.map { ($0.key, $0.value) }
    }
}
