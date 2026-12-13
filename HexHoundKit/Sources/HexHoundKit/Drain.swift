// Publishing the offline queue — Swift port of src/drain.js. The one path where a bug
// loses or duplicates field data.
//
// The design it replaced collected every published id and removed them only after the
// whole loop: one rejecting publish threw out of the loop, every record the broker had
// ALREADY acknowledged stayed queued and was published again, and on a link that stayed
// up about a second at a time (seen in the field) nothing could ever be committed.
// Two rules follow, and DrainTests pins both:
//   1. A record is removed if and only if the broker acknowledged it, and progress is
//      committed as it is made, so a link that dies mid-flush keeps what it earned.
//   2. One record that cannot be published never blocks the records behind it.

@MainActor
public protocol QueueLike: AnyObject {
    func takeAll() throws -> [QueuedRecord]
    func remove(_ ids: [Int64]) throws
}

@MainActor
public protocol PublisherLike: AnyObject {
    func connected() -> Bool
    /// Throws on failure (including a timeout).
    func publish(_ rxPubkey: String, _ rec: JSONObject, name: String) async throws
}

public struct QueuedRecord: Equatable, Sendable {
    public let id: Int64
    public let rec: JSONObject
    public init(id: Int64, rec: JSONObject) { self.id = id; self.rec = rec }
}

public enum DrainStop: String, Sendable {
    case done, link, error, held
}

public struct DrainResult: Equatable, Sendable {
    public var published = 0
    public var committed = 0
    public var skipped = 0
    public var waiting = 0
    public var stopped: DrainStop = .done
    public init(published: Int = 0, committed: Int = 0, skipped: Int = 0, waiting: Int = 0, stopped: DrainStop = .done) {
        self.published = published
        self.committed = committed
        self.skipped = skipped
        self.waiting = waiting
        self.stopped = stopped
    }
}

@MainActor
public enum Drain {
    public static let commitEvery = 10 // ids per queue.remove — bounds re-publishing on a crash to <10
    public static let poisonAfter = 3  // consecutive failures before a record is stepped over
    /// Observer records (adverts, /status) are expendable: nodes advertise again. A broker that
    /// refuses their topic may answer by dropping the connection, which for any other record
    /// counts as "the network" and is retried forever: the queue behind it would never move.
    /// So for them every failure counts, and after this many they are dropped from the queue.
    public static let observerGiveUpAfter = 2
    static func expendable(_ rec: JSONObject) -> Bool { rec["kind"]?.string?.hasPrefix("observer") == true }

    /// A copy of the record naming the companion that captured it (rx, rx_name), so it is
    /// published only while THAT companion is connected. Neither field is in any payload.
    public static func stampRecord(_ rec: JSONObject, pubkey: String, name: String) -> JSONObject {
        let pk = pubkey.lowercased()
        guard !pk.isEmpty else { return rec }
        var r = rec
        r["rx"] = .string(pk)
        r["rx_name"] = .string(name)
        return r
    }

    private static func errText(_ e: Error) -> String {
        if let m = e as? MQTTError { return m.message }
        return String(describing: e)
    }

    /// Publishes as much of the queue as the link allows, exactly once.
    ///
    /// - A row stamped with another companion (rec.rx) stays queued until that one is
    ///   connected: publishing it under its own pubkey is denied by the ACL, and with
    ///   EMQX's deny_action=ignore the broker still acks it — the row would be removed
    ///   and never stored.
    /// - `failures` (consecutive failures per id) is owned by the caller so a poison
    ///   record is recognised across drains.
    /// - `hold(pubkey)`: CoreScope only accepts linked companions and this one is not
    ///   linked; it would drop the data after the broker acked it, so the row stays.
    public static func drainOnce(queue: QueueLike, publisher: PublisherLike?, pubkey: String, name: String,
                                 failures: inout [Int64: Int], log: LogFn? = nil,
                                 hold: ((String) -> Bool)? = nil) async throws -> DrainResult {
        let note: LogFn = log ?? { _, _ in }
        guard let publisher, publisher.connected(), !pubkey.isEmpty else { return DrainResult(stopped: .link) }
        let rows = try queue.takeAll()
        var res = DrainResult()
        var pending: [Int64] = [] // acked ids not yet removed
        var held = 0

        func commit() throws {
            guard !pending.isEmpty else { return }
            let ids = pending
            pending = []
            try queue.remove(ids)
            res.committed += ids.count
        }

        do {
            for r in rows {
                // Re-check before every record: a mid-flush drop keeps what was delivered.
                if !publisher.connected() { res.stopped = .link; break }
                if let rx = r.rec["rx"]?.string, !rx.isEmpty, rx != pubkey { res.waiting += 1; continue }
                if let hold, hold(pubkey) { held += 1; continue }
                if expendable(r.rec), (failures[r.id] ?? 0) >= observerGiveUpAfter {
                    failures[r.id] = nil
                    pending.append(r.id)   // removed with the next commit, never sent
                    res.skipped += 1
                    note("observer record #\(r.id) refused \(observerGiveUpAfter)× — dropped (check the broker allows meshcore/<region>/… topics)", .no)
                    continue
                }
                do {
                    try await publisher.publish(pubkey, r.rec, name: name)
                } catch {
                    let left = rows.count - res.published - res.skipped
                    // A failure because the LINK went down says nothing about the record:
                    // no strike against it, stop and retry the same record later.
                    if !publisher.connected() {
                        if expendable(r.rec) { failures[r.id] = (failures[r.id] ?? 0) + 1 }
                        note("link dropped mid-publish (" + errText(error) + ") — \(left) record(s) still queued", .no)
                        res.stopped = .link
                        break
                    }
                    let n = (failures[r.id] ?? 0) + 1
                    failures[r.id] = n
                    if n < poisonAfter {
                        // Most failures are the link: stop rather than burn an 8 s timeout
                        // on every remaining row against a socket that is already gone.
                        note("publish failed (" + errText(error) + ") — \(left) record(s) still queued", .no)
                        res.stopped = .error
                        break
                    }
                    res.skipped += 1
                    note("record #\(r.id) failed \(n)× — skipping it so it cannot block the queue", .no)
                    continue
                }
                failures[r.id] = nil
                pending.append(r.id)
                res.published += 1
                if pending.count >= commitEvery { try commit() }
            }
        } catch {
            try commit()
            throw error
        }
        try commit()
        if res.stopped == .done && held > 0 { res.stopped = .held }
        return res
    }
}

/// Only ONE drain pass at a time; a caller arriving mid-pass joins the running one.
/// Four call sites (the 5 s loop, the broker connect, the network coming back, the Push
/// button) each took their own queue snapshot and published the SAME rows: "published
/// 59" followed a second later by "published 49" for a 59-record queue. The slot is
/// released on throw too, so a failed pass never wedges every later drain.
@MainActor
public final class DrainSerializer {
    private let fn: @MainActor () async throws -> Int
    private var inFlight: Task<Int, Error>?

    public init(_ fn: @escaping @MainActor () async throws -> Int) { self.fn = fn }

    public var running: Bool { inFlight != nil }

    public func run() async throws -> Int {
        if let t = inFlight { return try await t.value }
        let t = Task { @MainActor in
            defer { self.inFlight = nil }
            return try await self.fn()
        }
        inFlight = t
        return try await t.value
    }
}
