import Testing
import Foundation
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
}
