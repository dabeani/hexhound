// The rules of src/drain.js and test/drain.test.mjs, against an in-memory queue and a
// scripted publisher.
import Testing
@testable import HexHoundKit

@MainActor
final class MemQueue: QueueLike {
    var rows: [QueuedRecord] = []
    var removeCalls: [[Int64]] = []
    init(_ n: Int, rx: String? = nil) {
        for i in 1...max(n, 1) where n > 0 {
            var r = JSONObject([("raw", .string("r\(i)"))])
            if let rx { r["rx"] = .string(rx) }
            rows.append(QueuedRecord(id: Int64(i), rec: r))
        }
    }
    func takeAll() throws -> [QueuedRecord] { rows }
    func remove(_ ids: [Int64]) throws {
        removeCalls.append(ids)
        rows.removeAll { ids.contains($0.id) }
    }
    var ids: [Int64] { rows.map(\.id) }
}

@MainActor
final class ScriptPub: PublisherLike {
    var up = true
    var sent: [Int64] = []
    /// Called before each publish with the record id; throw to fail it.
    var behaviour: (Int64, ScriptPub) throws -> Void = { _, _ in }
    func connected() -> Bool { up }
    func publish(_ rxPubkey: String, _ rec: JSONObject, name: String) async throws {
        let id = Int64(rec["raw"]!.string!.dropFirst())!
        try behaviour(id, self)
        sent.append(id)
    }
}

struct Boom: Error {}

@MainActor
func drain(_ q: MemQueue, _ p: ScriptPub?, pubkey: String = "me", failures: inout [Int64: Int],
           hold: ((String) -> Bool)? = nil) async throws -> DrainResult {
    try await Drain.drainOnce(queue: q, publisher: p, pubkey: pubkey, name: "n", failures: &failures, log: nil, hold: hold)
}

@Suite("Drain")
@MainActor
struct DrainTests {
    /// A broker that drops the link on the observer topic must not stall the queue: the
    /// advert is dropped after two tries, coverage records behind it go out.
    @Test func observerRecordThatKillsTheLinkIsDropped() async throws {
        let q = MemQueue(3), p = ScriptPub()
        q.rows[0] = QueuedRecord(id: 1, rec: JSONObject([("raw", .string("r1")), ("kind", .string("observer"))]))
        p.behaviour = { id, me in if id == 1 { me.up = false; throw Boom() } }
        var f: [Int64: Int] = [:]
        for _ in 0..<2 {
            let r = try await drain(q, p, failures: &f)
            #expect(r.stopped == .link && q.ids == [1, 2, 3])
            p.up = true
        }
        let r = try await drain(q, p, failures: &f)
        #expect(r.skipped == 1 && r.published == 2)
        #expect(q.rows.isEmpty && p.sent == [2, 3])
    }

    /// A coverage record is never dropped for a link drop, however often.
    @Test func coverageRecordIsKeptThroughLinkDrops() async throws {
        let q = MemQueue(2), p = ScriptPub()
        p.behaviour = { id, me in if id == 1 { me.up = false; throw Boom() } }
        var f: [Int64: Int] = [:]
        for _ in 0..<5 { _ = try await drain(q, p, failures: &f); p.up = true }
        #expect(q.ids == [1, 2] && f[1] == nil)
    }

    @Test func cleanRunPublishesAndRemovesEverything() async throws {
        let q = MemQueue(5), p = ScriptPub()
        var f: [Int64: Int] = [:]
        let r = try await drain(q, p, failures: &f)
        #expect(r == DrainResult(published: 5, committed: 5, stopped: .done))
        #expect(q.rows.isEmpty)
    }

    @Test func linkDyingMidFlushKeepsWhatWasDelivered() async throws {
        let q = MemQueue(25), p = ScriptPub()
        p.behaviour = { id, me in if id == 13 { me.up = false; throw Boom() } }
        var f: [Int64: Int] = [:]
        let r = try await drain(q, p, failures: &f)
        #expect(r.published == 12)
        #expect(r.committed == 12)
        #expect(r.stopped == .link)
        #expect(q.ids == Array(13...25))
        #expect(f.isEmpty) // a link drop is no strike against the record
    }

    @Test func progressIsCommittedInBatches() async throws {
        let q = MemQueue(25), p = ScriptPub()
        var f: [Int64: Int] = [:]
        _ = try await drain(q, p, failures: &f)
        #expect(q.removeCalls.map(\.count) == [10, 10, 5])
    }

    @Test func droppedLinkStopsThePass() async throws {
        let q = MemQueue(5), p = ScriptPub()
        p.behaviour = { id, me in if id == 2 { me.up = false } }
        var f: [Int64: Int] = [:]
        let r = try await drain(q, p, failures: &f)
        #expect(r.stopped == .link)
        #expect(p.sent == [1, 2])
        #expect(q.ids == [3, 4, 5])
    }

    @Test func transientFailureRetriesTheSameRecord() async throws {
        let q = MemQueue(3), p = ScriptPub()
        p.behaviour = { id, _ in if id == 2 { throw Boom() } }
        var f: [Int64: Int] = [:]
        let r = try await drain(q, p, failures: &f)
        #expect(r.stopped == .error)
        #expect(r.committed == 1)
        #expect(q.ids == [2, 3])
        #expect(f[2] == 1)
    }

    @Test func poisonRecordIsSteppedOver() async throws {
        let q = MemQueue(3), p = ScriptPub()
        p.behaviour = { id, _ in if id == 2 { throw Boom() } }
        var f: [Int64: Int] = [:]
        _ = try await drain(q, p, failures: &f)
        _ = try await drain(q, p, failures: &f)
        let r = try await drain(q, p, failures: &f)
        #expect(r.skipped == 1)
        #expect(r.published == 1)
        #expect(q.ids == [2]) // still kept, just not blocking
        #expect(f[2] == 3)
    }

    @Test func recoveredRecordClearsItsFailureCount() async throws {
        let q = MemQueue(1), p = ScriptPub()
        var fail = true
        p.behaviour = { _, _ in if fail { throw Boom() } }
        var f: [Int64: Int] = [:]
        _ = try await drain(q, p, failures: &f)
        #expect(f[1] == 1)
        fail = false
        _ = try await drain(q, p, failures: &f)
        #expect(f[1] == nil)
        #expect(q.rows.isEmpty)
    }

    @Test func noPublisherConnectionOrPubkeyIsANoOp() async throws {
        let q = MemQueue(2)
        var f: [Int64: Int] = [:]
        #expect(try await drain(q, nil, failures: &f).stopped == .link)
        let down = ScriptPub(); down.up = false
        #expect(try await drain(q, down, failures: &f).stopped == .link)
        #expect(try await drain(q, ScriptPub(), pubkey: "", failures: &f).stopped == .link)
        #expect(q.ids == [1, 2])
    }

    @Test func emptyQueue() async throws {
        let q = MemQueue(0)
        var f: [Int64: Int] = [:]
        #expect(try await drain(q, ScriptPub(), failures: &f) == DrainResult())
        #expect(q.removeCalls.isEmpty)
    }

    @Test func repeatedLinkDropsNeverQuarantine() async throws {
        let q = MemQueue(2), p = ScriptPub()
        p.behaviour = { id, me in if id == 1 { me.up = false; throw Boom() } }
        var f: [Int64: Int] = [:]
        for _ in 0..<5 { p.up = true; _ = try await drain(q, p, failures: &f) }
        #expect(f.isEmpty)
        #expect(q.ids == [1, 2])
    }

    @Test func heldPassLeavesTheQueueAlone() async throws {
        let q = MemQueue(3), p = ScriptPub()
        var f: [Int64: Int] = [:]
        let r = try await drain(q, p, failures: &f, hold: { _ in true })
        #expect(r == DrainResult(stopped: .held))
        #expect(q.ids == [1, 2, 3])
        let r2 = try await drain(q, p, failures: &f, hold: { _ in false })
        #expect(r2.committed == 3)
    }

    @Test func downLinkReportsLinkNotHeld() async throws {
        let q = MemQueue(1), p = ScriptPub()
        p.up = false
        var f: [Int64: Int] = [:]
        #expect(try await drain(q, p, failures: &f, hold: { _ in true }).stopped == .link)
    }

    @Test func otherCompanionsRowsWait() async throws {
        let q = MemQueue(2, rx: "other")
        q.rows.append(QueuedRecord(id: 3, rec: JSONObject([("raw", "r3"), ("rx", "me")])))
        q.rows.append(QueuedRecord(id: 4, rec: JSONObject([("raw", "r4")]))) // unstamped: goes out as "me"
        let p = ScriptPub()
        var f: [Int64: Int] = [:]
        var asked: [String] = []
        let r = try await drain(q, p, failures: &f, hold: { asked.append($0); return false })
        #expect(r.waiting == 2)
        #expect(p.sent == [3, 4])
        #expect(q.ids == [1, 2])
        #expect(asked == ["me", "me"]) // never asked for a waiting row
        let r2 = try await drain(q, p, pubkey: "other", failures: &f)
        #expect(r2.committed == 2)
        #expect(q.rows.isEmpty)
    }

    @Test func serializerJoinsAConcurrentCaller() async throws {
        var calls = 0
        let s = DrainSerializer {
            calls += 1
            await sleepMs(30)
            return 7
        }
        async let a = s.run()
        async let b = s.run()
        let (x, y) = try await (a, b)
        #expect(x == 7 && y == 7)
        #expect(calls == 1)
        _ = try await s.run()
        #expect(calls == 2) // a new pass once the previous finished
    }

    @Test func serializerReleasesTheSlotAfterAThrow() async throws {
        var n = 0
        let s = DrainSerializer {
            n += 1
            if n == 1 { throw Boom() }
            return 1
        }
        await #expect(throws: Boom.self) { _ = try await s.run() }
        #expect(try await s.run() == 1)
    }
}
