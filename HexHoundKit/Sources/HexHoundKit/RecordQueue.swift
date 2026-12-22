// Offline-first capture buffer — Swift port of src/queue.js (IndexedDB there, SQLite
// here). The field often has no cellular, so every record is kept on disk until the
// broker has acknowledged it (Drain.swift decides when to remove).
//
// One row per record: the JSON text of the record (JSONValue.stringify, key order kept).
// AUTOINCREMENT, so an id is never reused and a stale failure count can never attach to
// a newer record. Every write is its own transaction under WAL, so a crash mid-write
// leaves the store as it was before that write.
//
// Each row also keeps when it was queued (`created`, Unix ms): records older than
// maxAgeMs (12 h) are dropped by prune(), so a phone that stays offline for days does not
// fill up with receptions CoreScope would no longer want.
import Foundation
import SQLite3

public struct RecordQueueError: Error, CustomStringConvertible {
    public let message: String
    /// SQLite's result code (0: not from SQLite).
    public let code: Int32
    public init(_ m: String, code: Int32 = 0) { message = m; self.code = code }
    /// The file itself is broken: opening it again fails the same way every time.
    public var damaged: Bool { [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xff) }
    public var description: String { message }
}

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

@MainActor
public final class RecordQueue: QueueLike {
    public static let maxAgeMs: Double = 12 * 3600 * 1000
    nonisolated(unsafe) private var db: OpaquePointer? // only touched on the main actor, and by deinit
    /// Rows waiting, kept up to date by every change here, so count() is free. COUNT(*)
    /// scans the whole table: ~7 ms at 50,000 records, and it ran on every reception.
    private var cachedCount: Int?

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
            let code = h.map { sqlite3_errcode($0) } ?? 0
            sqlite3_close(h)
            throw RecordQueueError("queue: cannot open \(path): \(msg)", code: code)
        }
        db = h
        sqlite3_busy_timeout(h, 2000)
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=NORMAL")
        try exec("CREATE TABLE IF NOT EXISTS pending (id INTEGER PRIMARY KEY AUTOINCREMENT, rec TEXT NOT NULL)")
        // Added in 1.1: rows from before get "now" as their age, so nothing is dropped at once.
        try? exec("ALTER TABLE pending ADD COLUMN created INTEGER NOT NULL DEFAULT 0")
        try exec("UPDATE pending SET created = \(Int64(Date().timeIntervalSince1970 * 1000)) WHERE created = 0")
        #if os(iOS)
        // Writable while the phone is locked in a pocket mid-drive (after the first unlock).
        if path != ":memory:" {
            for p in [path, path + "-wal", path + "-shm"] where FileManager.default.fileExists(atPath: p) {
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: p)
            }
        }
        #endif
    }

    /// Opens the queue; a damaged file is put aside (kept, not deleted) and a new one started.
    /// Any other failure throws: the file may be fine and open next time.
    public static func openOrReplace(path: String) throws -> (queue: RecordQueue, setAside: String?) {
        do { return (try RecordQueue(path: path), nil) } catch let e as RecordQueueError where e.damaged {
            let bad = path + ".damaged"
            for ext in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: bad + ext)
                if FileManager.default.fileExists(atPath: path + ext) { try FileManager.default.moveItem(atPath: path + ext, toPath: bad + ext) }
            }
            return (try RecordQueue(path: path), (bad as NSString).lastPathComponent)
        }
    }

    deinit { sqlite3_close(db) }

    private func err(_ what: String) -> RecordQueueError {
        RecordQueueError("queue: \(what): " + (db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed"), code: db.map { sqlite3_errcode($0) } ?? 0)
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
        try add(rec, at: Date().timeIntervalSince1970 * 1000)
    }

    public func add(_ rec: JSONObject, at createdMs: Double) throws {
        let st = try prepare("INSERT INTO pending (rec, created) VALUES (?, ?)")
        defer { sqlite3_finalize(st) }
        sqlite3_bind_text(st, 1, JSONValue.object(rec).stringify(), -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_int64(st, 2, Int64(createdMs))
        guard sqlite3_step(st) == SQLITE_DONE else { throw err("add") }
        if let c = cachedCount { cachedCount = c + 1 }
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
            var gone = 0
            for id in ids {
                sqlite3_reset(st)
                sqlite3_bind_int64(st, 1, id)
                guard sqlite3_step(st) == SQLITE_DONE else { throw err("remove") }
                gone += Int(sqlite3_changes(db))
            }
            try exec("COMMIT")
            if let c = cachedCount { cachedCount = max(0, c - gone) }
        } catch {
            try? exec("ROLLBACK")
            cachedCount = nil   // recount next time
            throw error
        }
    }

    public func count() throws -> Int {
        if let c = cachedCount { return c }
        let st = try prepare("SELECT COUNT(*) FROM pending")
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_ROW else { throw err("count") }
        let c = Int(sqlite3_column_int64(st, 0))
        cachedCount = c
        return c
    }

    /// Drops records queued more than `maxAgeMs` before `now`. Returns how many.
    @discardableResult
    public func prune(now: Double = Date().timeIntervalSince1970 * 1000, maxAgeMs: Double = RecordQueue.maxAgeMs) throws -> Int {
        let st = try prepare("DELETE FROM pending WHERE created < ?")
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, Int64(now - maxAgeMs))
        guard sqlite3_step(st) == SQLITE_DONE else { throw err("prune") }
        let n = Int(sqlite3_changes(db))
        if let c = cachedCount { cachedCount = max(0, c - n) }
        return n
    }

    /// Bytes of record text waiting (what Settings shows as the queue size).
    public func sizeBytes() throws -> Int {
        let st = try prepare("SELECT COALESCE(SUM(LENGTH(rec)), 0) FROM pending")
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_ROW else { throw err("size") }
        return Int(sqlite3_column_int64(st, 0))
    }

    /// Discards everything waiting (Settings › Discard, confirmed by the user).
    @discardableResult
    public func clear() throws -> Int {
        try exec("DELETE FROM pending")
        let n = Int(sqlite3_changes(db))
        cachedCount = 0
        return n
    }
}
