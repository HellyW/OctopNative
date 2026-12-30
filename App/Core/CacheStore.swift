import Foundation
import OSLog
import SQLite3

/// Encode each component separately: dots in IDs are data, not separators.
enum CacheKey {
    private static func component(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
    }

    static func scope(server: String, userID: String, username: String) -> String {
        let identity = userID.isEmpty ? "name:" + username : "id:" + userID
        return component(server) + "." + component(identity)
    }

    static let agentsMine = "agents.mine"

    static func threads(agentId: String) -> String {
        "threads." + component(agentId)
    }

    static func historyPage(agentId: String, threadId: String) -> String {
        "history." + component(agentId) + "." + component(threadId)
    }

    static func preview(agentId: String, threadId: String) -> String {
        "preview." + component(agentId) + "." + component(threadId)
    }
}

/// A login owns one actor. Old requests retain the departing actor, not a
/// reference to the next account. Invalidation and deletion run in one turn.
actor CacheStore {
    private static let logger = Logger(subsystem: "com.hellyw.octopnative", category: "CacheStore")
    private static let busyTimeoutMS: Int32 = 2_000
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let databaseURL: URL?
    nonisolated let scope: String
    private var db: OpaquePointer?
    private var openFailed = false
    private var invalidated = false
    private var memoryFallback: [String: Data] = [:]

    init(databaseURL: URL? = nil, scope: String) {
        self.databaseURL = databaseURL
        self.scope = scope
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
    }

    @discardableResult
    func save(key: String, data: Data) -> Bool {
        guard !invalidated, !Task.isCancelled else { return false }
        guard ensureOpen() else {
            memoryFallback[key] = data
            return true
        }
        guard let length = Int32(exactly: data.count) else {
            return failure("size", code: SQLITE_TOOBIG)
        }
        let sql = "INSERT OR REPLACE INTO cache_v2(scope, key, payload) VALUES(?1, ?2, ?3)"
        guard let statement = prepare(sql, key: key) else { return false }
        defer { sqlite3_finalize(statement) }
        let result: Int32
        if data.isEmpty {
            // A nil pointer passed to bind_blob would bind SQL NULL.
            result = sqlite3_bind_zeroblob(statement, 3, 0)
        } else {
            result = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                sqlite3_bind_blob(statement, 3, raw.baseAddress, length, Self.transient)
            }
        }
        guard result == SQLITE_OK else { return failure("bind payload", code: result) }
        return execute(statement, operation: "save")
    }

    func load(key: String) -> Data? {
        guard !invalidated else { return nil }
        guard ensureOpen() else { return memoryFallback[key] }
        let sql = "SELECT payload FROM cache_v2 WHERE scope = ?1 AND key = ?2"
        guard let statement = prepare(sql, key: key) else { return nil }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else {
            failure("read", code: result)
            return nil
        }
        guard sqlite3_column_type(statement, 0) == SQLITE_BLOB else { return nil }
        let count = Int(sqlite3_column_bytes(statement, 0))
        if count == 0 { return Data() }
        guard let blob = sqlite3_column_blob(statement, 0) else {
            failure("read payload", code: sqlite3_errcode(db))
            return nil
        }
        return Data(bytes: blob, count: count)
    }

    @discardableResult
    func remove(_ key: String) -> Bool {
        guard !invalidated else { return false }
        guard ensureOpen() else {
            memoryFallback.removeValue(forKey: key)
            return true
        }
        return delete("DELETE FROM cache_v2 WHERE scope = ?1 AND key = ?2", key: key)
    }

    @discardableResult
    func removePrefix(_ prefix: String) -> Bool {
        guard !invalidated else { return false }
        guard ensureOpen() else {
            memoryFallback = memoryFallback.filter { !$0.key.hasPrefix(prefix) }
            return true
        }
        // LIKE would match other case variants of an ID, even with escaping.
        return delete(
            "DELETE FROM cache_v2 WHERE scope = ?1 AND substr(key, 1, length(?2)) = ?2",
            key: prefix)
    }

    /// Settings clears only the signed-in user's entries, just like logout.
    @discardableResult
    func removeAll() -> Bool {
        guard !invalidated else { return false }
        guard ensureOpen() else {
            memoryFallback.removeAll()
            // The memory cache is gone but we could not clear the disk.
            return false
        }
        return delete("DELETE FROM cache_v2 WHERE scope = ?1")
    }

    @discardableResult
    func invalidate() -> Bool {
        guard !invalidated else { return false }
        let cleared = removeAll()
        invalidated = true
        return cleared
    }

    /// A failed query is not an empty cache.
    func totalBytes() -> Int? {
        guard !invalidated else { return nil }
        guard ensureOpen() else {
            return memoryFallback.values.reduce(0) { $0 + $1.count }
        }
        let sql = "SELECT COALESCE(SUM(length(payload)), 0) FROM cache_v2 WHERE scope = ?1"
        guard let statement = prepare(sql) else { return nil }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else {
            failure("size", code: result)
            return nil
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func prepare(_ sql: String, key: String? = nil) -> OpaquePointer? {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            failure("prepare", code: result)
            return nil
        }
        var binding = sqlite3_bind_text(statement, 1, scope, -1, Self.transient)
        if binding == SQLITE_OK, let key {
            binding = sqlite3_bind_text(statement, 2, key, -1, Self.transient)
        }
        guard binding == SQLITE_OK else {
            sqlite3_finalize(statement)
            failure("bind key", code: binding)
            return nil
        }
        return statement
    }

    private func delete(_ sql: String, key: String? = nil) -> Bool {
        guard let statement = prepare(sql, key: key) else { return false }
        defer { sqlite3_finalize(statement) }
        return execute(statement, operation: "delete")
    }

    private func execute(_ statement: OpaquePointer, operation: String) -> Bool {
        let result = sqlite3_step(statement)
        return result == SQLITE_DONE || failure(operation, code: result)
    }

    /// Never log a server, username, key, or message body.
    @discardableResult
    private func failure(_ operation: String, code: Int32) -> Bool {
        Self.logger.error("Cache \(operation, privacy: .public) failed (code \(code))")
        return false
    }

    private func ensureOpen() -> Bool {
        if db != nil { return true }
        if openFailed { return false }
        openFailed = !openDatabase()
        return !openFailed
    }

    private func openDatabase() -> Bool {
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let url = databaseURL ?? directory.appendingPathComponent("OctopCache.sqlite3")
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return failure("create directory", code: SQLITE_CANTOPEN)
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            return failure("open", code: result)
        }
        sqlite3_busy_timeout(handle, Self.busyTimeoutMS)
        // Legacy host|username keys cannot distinguish servers sharing a
        // host. Never attribute those snapshots to a new login.
        let setup = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS cache_v2(
                scope TEXT NOT NULL,
                key TEXT NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY(scope, key)
            ) WITHOUT ROWID;
            """
        let status = sqlite3_exec(handle, setup, nil, nil, nil)
        guard status == SQLITE_OK else {
            sqlite3_close_v2(handle)
            return failure("setup", code: status)
        }
        db = handle
        return true
    }
}
