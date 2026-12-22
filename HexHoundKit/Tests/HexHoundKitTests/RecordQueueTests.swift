import Testing
import Foundation
import SQLite3
@testable import HexHoundKit

@Suite("RecordQueue")
@MainActor
struct RecordQueueTests {
    @Test func addTakeRemoveCount() throws {
        let q = try RecordQueue(path: ":memory:")
        #expect(try q.count() == 0)
        try q.add(JSONObject([("raw", "aa"), ("snr", 1.25)]))
        try q.add(JSONObject([("kind", "rf"), ("at", "t")]))
        try q.add(JSONObject([("kind", "names"), ("name", "ü \"x\"")]))
        let all = try q.takeAll()
        #expect(all.count == 3)
        #expect(all.map(\.id) == all.map(\.id).sorted())
        #expect(all[0].rec.keys == ["raw", "snr"]) // key order survives the round trip
        #expect(all[2].rec["name"] == "ü \"x\"")
        try q.remove([all[0].id, all[2].id])
        #expect(try q.count() == 1)
        #expect(try q.takeAll().map(\.id) == [all[1].id])
        try q.remove([])
    }

    @Test func idsAreNeverReused() throws {
        let q = try RecordQueue(path: ":memory:")
        try q.add(JSONObject([("a", 1)]))
        let first = try q.takeAll()[0].id
        try q.remove([first])
        try q.add(JSONObject([("a", 2)]))
        #expect(try q.takeAll()[0].id > first)
    }

    @Test func persistsAcrossReopen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rq-\(UUID().uuidString)")
        let path = dir.appendingPathComponent("queue.sqlite").path
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let q = try RecordQueue(path: path)
            try q.add(JSONObject([("raw", "bb")]))
        }
        let q2 = try RecordQueue(path: path)
        #expect(try q2.count() == 1)
        #expect(try q2.takeAll()[0].rec["raw"] == "bb")
    }

    @Test func pruneDropsRecordsOlderThanTwelveHours() throws {
        let q = try RecordQueue(path: ":memory:")
        let now = 1_800_000_000_000.0
        try q.add(JSONObject([("n", 1)]), at: now - RecordQueue.maxAgeMs - 1)   // 12 h + 1 ms
        try q.add(JSONObject([("n", 2)]), at: now - RecordQueue.maxAgeMs + 60_000)
        try q.add(JSONObject([("n", 3)]), at: now)
        #expect(try q.prune(now: now) == 1)
        #expect(try q.takeAll().map { $0.rec["n"]?.int } == [2, 3])
        #expect(try q.prune(now: now) == 0)
    }

    @Test func sizeAndClear() throws {
        let q = try RecordQueue(path: ":memory:")
        #expect(try q.sizeBytes() == 0)
        try q.add(JSONObject([("raw", "abcd")]))   // {"raw":"abcd"} = 14 bytes
        try q.add(JSONObject([("raw", "ab")]))     // 12
        #expect(try q.sizeBytes() == 26)
        #expect(try q.clear() == 2)
        #expect(try q.count() == 0)
    }

    @Test func rowsFromBeforeTheAgeColumnStartTheirClockAtUpgrade() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("hh-q-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        // The 1.0 schema, one row in it.
        var db: OpaquePointer?
        sqlite3_open(path, &db)
        sqlite3_exec(db, "CREATE TABLE pending (id INTEGER PRIMARY KEY AUTOINCREMENT, rec TEXT NOT NULL); INSERT INTO pending (rec) VALUES ('{\"old\":1}')", nil, nil, nil)
        sqlite3_close(db)
        let q = try RecordQueue(path: path)
        #expect(try q.count() == 1)
        #expect(try q.prune() == 0) // not "1970": aged from now
        try q.add(JSONObject([("new", 1)]))
        #expect(try q.count() == 2)
    }

    @Test func runningCountMatchesTheTable() throws {
        let q = try RecordQueue(path: ":memory:")
        let r = JSONObject([("raw", "aa")])
        #expect(try q.count() == 0)
        for _ in 0..<5 { try q.add(r) }
        #expect(try q.count() == 5)
        let ids = try q.takeAll().map(\.id)
        try q.remove([ids[0], ids[1], 9_999])        // an unknown id removes nothing
        #expect(try q.count() == 3)
        try q.add(r, at: 0)                           // ancient: pruned
        #expect(try q.prune(now: 1e13) == 4)
        #expect(try q.count() == 0)
        for _ in 0..<2 { try q.add(r) }
        #expect(try q.clear() == 2)
        #expect(try q.count() == 0)
    }

    /// A damaged file is put aside and a new queue started; before, every launch fell back
    /// to memory and lost what was not uploaded.
    @Test func aDamagedQueueIsPutAside() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hh-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("queue.sqlite").path
        try Data(repeating: 0x41, count: 8192).write(to: URL(fileURLWithPath: path))
        let q = try RecordQueue.openOrReplace(path: path)
        #expect(q.setAside == "queue.sqlite.damaged")
        try q.queue.add(JSONObject([("raw", "aa")]))
        #expect(try RecordQueue.openOrReplace(path: path).queue.count() == 1)   // and it lasts
        #expect(FileManager.default.fileExists(atPath: path + ".damaged"))
    }
}
