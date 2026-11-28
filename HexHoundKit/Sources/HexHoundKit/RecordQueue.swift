// Offline-first capture buffer — Swift port of src/queue.js (IndexedDB there, SQLite
// here). The field often has no cellular, so every record is kept on disk until the
// broker has acknowledged it (Drain.swift decides when to remove).
//
// One row per record: the JSON text of the record (JSONValue.stringify, key order kept).
// AUTOINCREMENT, so an id is never reused and a stale failure count can never attach to
// a newer record. Every write is its own transaction under WAL, so a crash mid-write
// leaves the store as it was before that write.
import Foundation
import SQLite3

public struct RecordQueueError: Error, CustomStringConvertible {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

@MainActor
public final class RecordQueue: QueueLike {
    nonisolated(unsafe) private var db: OpaquePointer? // only touched on the main actor, and by deinit

    /// `path` is the database file (":memory:" for tests). The directory is created.
    public init(path: String) throws {
        if path != ":memory:" {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }
        var h: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &h, flags, nil) == SQLITE_OK, let h else {
            let msg = h.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(h)
            throw RecordQueueError("queue: cannot open \(path): \(msg)")
        }
        db = h
        sqlite3_busy_timeout(h, 2000)
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=NORMAL")
        try exec("CREATE TABLE IF NOT EXISTS pending (id INTEGER PRIMARY KEY AUTOINCREMENT, rec TEXT NOT NULL)")
        #if os(iOS)
        // Writable while the phone is locked in a pocket mid-drive (after the first unlock).
        if path != ":memory:" {
            for p in [path, path + "-wal", path + "-shm"] where FileManager.default.fileExists(atPath: p) {
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: p)
            }
        }
        #endif
    }

    deinit { sqlite3_close(db) }

    private func err(_ what: String) -> RecordQueueError {
        RecordQueueError("queue: \(what): " + (db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed"))
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw err(sql) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { throw err("prepare") }
        return st
    }

    public func add(_ rec: JSONObject) throws {
        let st = try prepare("INSERT INTO pending (rec) VALUES (?)")
        defer { sqlite3_finalize(st) }
        sqlite3_bind_text(st, 1, JSONValue.object(rec).stringify(), -1, SQLITE_TRANSIENT_DESTRUCTOR)
        guard sqlite3_step(st) == SQLITE_DONE else { throw err("add") }
    }

    /// Every pending record with its id, oldest first. A row that no longer parses is
    /// skipped rather than failing the whole read (it can never be published anyway).
    public func takeAll() throws -> [QueuedRecord] {
        let st = try prepare("SELECT id, rec FROM pending ORDER BY id")
        defer { sqlite3_finalize(st) }
        var out: [QueuedRecord] = []
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw err("read") }
            let id = sqlite3_column_int64(st, 0)
            guard let c = sqlite3_column_text(st, 1) else { continue }
            if case .object(let o)? = try? JSONValue.parse(String(cString: c)) { out.append(QueuedRecord(id: id, rec: o)) }
        }
        return out
    }

    /// Deletes records once they are confirmed published, all in one transaction.
    public func remove(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try exec("BEGIN IMMEDIATE")
        do {
            let st = try prepare("DELETE FROM pending WHERE id = ?")
            defer { sqlite3_finalize(st) }
            for id in ids {
                sqlite3_reset(st)
                sqlite3_bind_int64(st, 1, id)
                guard sqlite3_step(st) == SQLITE_DONE else { throw err("remove") }
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    public func count() throws -> Int {
        let st = try prepare("SELECT COUNT(*) FROM pending")
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_ROW else { throw err("count") }
        return Int(sqlite3_column_int64(st, 0))
    }
}
