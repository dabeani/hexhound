// "Who hears me?" — the discover sweep's results, both directions.
//
// A sweep is a zero-hop CONTROL/NODE_DISCOVER_REQ with a random 4-byte tag. Every
// repeater in direct range that hears it answers (simple_repeater MyMesh.cpp
// onControlDataRecv) with [0x9|type][snr×4][tag][pubkey 8|32]: the SNR at which IT heard
// US (uplink) and our tag. The companion measures the reply itself (downlink, the 0x88
// frame's SNR). So one sweep tells, per repeater, how well each side hears the other.
//
// Only a reply whose tag matches one of our own sweeps carries OUR uplink. A reply to
// someone else's sweep is still a node we heard directly (downlink counts), but its SNR
// byte is how well the repeater heard THEM, so it is never shown as ours.
//
// Sending (DiscoverTrigger, user 2026-12-06): Off by default. When On, one sweep after the
// phone has moved a set distance (100-5000 m, default 500 m) since the last sweep, never
// sooner than a set time after it (15-3600 s, default 60 s), and never while parked, without
// a GPS fix, with capture stopped or the companion link down. A repeater answers at most 4
// discover requests per 2 minutes, counted over everyone around it (discover_limiter(4, 120)),
// so below 60 s answers go missing and Settings says so.
//
// One clock for every sweep: the automatic one and "Ask now" both go through noteSent, and
// each sweep re-anchors the distance at its own place, so one move never sends two requests.
//
// Every answer is a coverage record too: a 0-hop DISCOVER_RESP names the responder by its
// own key (MeshPacket.deriveHeardKey src .discover; CoreScope stores it as a `discover` row),
// so the capture path queues it like any reception. noteRecorded counts those per sweep, so
// Home can show that the answers reached the map.
import Foundation

public struct DiscoverNode: Equatable, Sendable {
    public let key: String          // lowercase hex, 8- or 32-byte as replied
    public var down: Double?        // dB: we heard its reply
    public var up: Double?          // dB: it heard our request (own sweeps only)
    public var bestUp: Double?
    public var lastAt: Millis
    public var lastSweepAt: Millis? // the last of OUR sweeps it answered
    public var answers: Int         // our sweeps it answered
}

public struct DiscoverSweep: Equatable, Sendable {
    public let tag: UInt32
    public let at: Millis
    public var replies: Int
    public let manual: Bool
    public var place: LatLon? = nil  // where it went out (re-anchors the distance trigger)
    public var recorded = 0          // answers to it that became coverage records
}

public struct DiscoverBook: Equatable, Sendable {
    /// Repeaters answer after a random delay (getRetransmitDelay × 4): a few seconds.
    public static let replyWindowMs: Millis = 20_000
    /// Who counts as "in range" on Home.
    public static let inRangeMs: Millis = 10 * 60_000
    static let maxSweeps = 50

    public private(set) var sweeps: [DiscoverSweep] = []
    public private(set) var nodes: [String: DiscoverNode] = [:]
    public private(set) var sent = 0
    public private(set) var matched = 0      // replies to our sweeps
    public private(set) var foreign = 0      // replies to someone else's sweep
    public init() {}

    public mutating func noteSent(tag: UInt32, at: Millis, manual: Bool = false, place: LatLon? = nil) {
        sent += 1
        sweeps.append(DiscoverSweep(tag: tag, at: at, replies: 0, manual: manual, place: place))
        if sweeps.count > Self.maxSweeps { sweeps.removeFirst(sweeps.count - Self.maxSweeps) }
    }

    public var lastSweep: DiscoverSweep? { sweeps.last }

    /// A DISCOVER_RESP heard. Returns true when it answered one of our sweeps.
    @discardableResult
    public mutating func noteReply(key rawKey: String, tag: UInt32?, up: Double?, down: Double?, at: Millis) -> Bool {
        let key = rawKey.lowercased()
        var n = nodes[key] ?? DiscoverNode(key: key, down: nil, up: nil, bestUp: nil, lastAt: at, lastSweepAt: nil, answers: 0)
        n.lastAt = at
        if let down { n.down = down }
        var ours = false
        if let tag, let i = sweeps.lastIndex(where: { $0.tag == tag }), at - sweeps[i].at <= Self.replyWindowMs, at >= sweeps[i].at {
            ours = true
            // One answer per node per sweep (a repeated reply must not double count).
            if n.lastSweepAt != sweeps[i].at {
                sweeps[i].replies += 1
                n.answers += 1
                matched += 1
            }
            n.lastSweepAt = sweeps[i].at
            if let up {
                n.up = up
                n.bestUp = max(n.bestUp ?? up, up)
            }
        } else {
            foreign += 1
        }
        nodes[key] = n
        return ours
    }

    /// An answer that the capture path queued as a coverage record. Counted for the sweep
    /// whose tag it carries (only our own sweeps; another node's sweep is still recorded, it
    /// just is not ours to count).
    @discardableResult
    public mutating func noteRecorded(tag: UInt32?, at: Millis) -> Bool {
        guard let tag, let i = sweeps.lastIndex(where: { $0.tag == tag }), at >= sweeps[i].at,
              at - sweeps[i].at <= Self.replyWindowMs else { return false }
        sweeps[i].recorded += 1
        return true
    }

    /// Repeaters heard by discover in the last `withinMs`, the ones that hear us best first
    /// (answered our sweep), then by how well we hear them.
    public func inRange(now: Millis, withinMs: Millis = inRangeMs) -> [DiscoverNode] {
        nodes.values.filter { now - $0.lastAt <= withinMs }.sorted { a, b in
            switch (a.up, b.up) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                if (a.down ?? -99) != (b.down ?? -99) { return (a.down ?? -99) > (b.down ?? -99) }
                return a.key < b.key
            }
        }
    }

    /// Share of our sweeps that got at least one answer.
    public var answeredShare: Double? {
        let done = sweeps.count
        return done == 0 ? nil : Double(sweeps.filter { $0.replies > 0 }.count) / Double(done)
    }
}

public enum DiscoverPlan {
    public static let defaultEveryM = 500, minEveryM = 100, maxEveryM = 5000
    public static let defaultGapS = 60, minGapS = 15, maxGapS = 3600
    /// Below this Settings warns: answers go missing (4 answers per 2 min per repeater).
    public static let warnBelowS = 60

    public static func everyMValid(_ v: Int) -> Bool { (minEveryM...maxEveryM).contains(v) }
    public static func gapSValid(_ v: Int) -> Bool { (minGapS...maxGapS).contains(v) }

    /// Seconds until the next sweep may go out (automatic or tapped), 0 = now.
    public static func waitS(now: Millis, lastSentAt: Millis?, gapS: Int) -> Int {
        guard let last = lastSentAt else { return 0 }
        let left = Millis(gapS) * 1000 - (now - last)
        return left <= 0 ? 0 : Int((left / 1000).rounded(.up))
    }

    /// The request's tag as the reply carries it (the same 4 bytes, read little-endian).
    public static func tag(_ b: Bytes) -> UInt32 { b.count >= 4 ? b.u32LE(0) : 0 }
}

/// Why the automatic sweep sends now, or why not (Home's status line).
public enum DiscoverWhy: Equatable, Sendable {
    case send
    case off            // Discover Off in Settings
    case notCapturing   // no capture session
    case linkDown       // companion link down
    case noFix          // no GPS fix
    case parked         // the idle gate holds capture (Motion): parked
    case moved(Int, Int)   // moved N of M metres since the last sweep
    case waiting(Int)      // far enough, the shortest time has N s left
}

/// The distance trigger. Its anchor is the place of the last sweep (automatic or tapped),
/// or the first fix after it could not run. Kept while parked, waiting or the link is down,
/// so the request goes out as soon as it may; forgotten when Discover is off, capture stops
/// or the fix is lost (a move made meanwhile sends nothing).
public struct DiscoverTrigger: Equatable, Sendable {
    public private(set) var anchor: LatLon?
    private var seenSent = 0
    public init() {}

    public struct Input: Equatable, Sendable {
        public var on: Bool, capturing: Bool, linkUp: Bool, parked: Bool
        public var fix: LatLon?
        public var everyM: Int, gapS: Int
        public var now: Millis
        public init(on: Bool, capturing: Bool, linkUp: Bool, parked: Bool, fix: LatLon?, everyM: Int, gapS: Int, now: Millis) {
            self.on = on; self.capturing = capturing; self.linkUp = linkUp; self.parked = parked
            self.fix = fix; self.everyM = everyM; self.gapS = gapS; self.now = now
        }
    }

    public mutating func decide(_ i: Input, book: DiscoverBook) -> DiscoverWhy {
        func stop(_ w: DiscoverWhy) -> DiscoverWhy { anchor = nil; seenSent = book.sent; return w }
        if !i.on { return stop(.off) }
        if !i.capturing { return stop(.notCapturing) }
        guard let fix = i.fix else { return stop(.noFix) }
        if book.sent != seenSent {   // a sweep since the last look (ours or tapped): it covered this move
            seenSent = book.sent
            if let p = book.lastSweep?.place { anchor = p }
        }
        if !i.linkUp { return .linkDown }
        guard let a = anchor else { anchor = fix; return .moved(0, i.everyM) }
        let d = Motion.distanceM(a, fix)
        if i.parked { return .parked }
        if d < Double(i.everyM) { return .moved(Int(d), i.everyM) }
        let w = DiscoverPlan.waitS(now: i.now, lastSentAt: book.lastSweep?.at, gapS: i.gapS)
        if w > 0 { return .waiting(w) }
        return .send
    }
}
