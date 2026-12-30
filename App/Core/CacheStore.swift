import Foundation
import SQLite3

/// Key builders for every cached payload. One place so writers and
/// readers can never disagree about scope — a key change plus
/// `removePrefix` is the whole migration story.
///
/// Every key embeds `scope` (server host + account name, see
/// `AppSession.cacheScope`): cached conversations are isolated per
/// login **by construction**, so even a write that races a sign-out
/// can never surface under another account. A key change plus
/// `removePrefix` is the whole migration story.
enum CacheKey {
    /// Newest history page of one thread — raw server JSON bytes.
    static func historyPage(scope: String, agentId: String, threadId: String) -> String {
        "v1.history." + scope + "." + agentId + "." + threadId
    }

    /// One expert's thread list — raw server JSON bytes.
    static func threads(scope: String, agentId: String) -> String {
        "v1.threads." + scope + "." + agentId
    }

    /// Small (limit 5) history page used for the conversation-row
    /// preview — raw server JSON bytes.
    static func preview(scope: String, agentId: String, threadId: String) -> String {
        "v1.preview." + scope + "." + agentId + "." + threadId
    }

    /// `/api/agents?scope=mine` — raw server JSON bytes.
    static func agentsMine(scope: String) -> String {
        "v1.agents.mine." + scope
    }
}

/// Local cache over the system SQLite3 library (no third-party
/// dependency): a key-value blob store for raw server JSON. Caching
/// the wire bytes — not decoded models — means every read runs
/// through the exact same decode pipeline as the network, so a
/// contract change simply makes the cache undecodable and it is
/// ignored, never misinterpreted.
///
/// Slow-network contract: callers render cached data first and let
/// the network refresh replace it. A failure with cache present
/// keeps the screen informative; with no cache it degrades to the
/// existing error paths.
///
/// Failure safety: if the database cannot be opened the store
/// degrades to an in-memory dictionary for this process — a cache
/// must never take the app down with it.
actor CacheStore {
    static let shared = CacheStore()

    private let databaseURL: URL?
    private var db: OpaquePointer?
    private var isOpen = false
    private var openFailed = false
    private var memoryFallback: [String: Data] = [:]

    /// `nil` uses the default location (Application Support).
    init(databaseURL: URL? = nil) {
        self.databaseURL = databaseURL
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    // MARK: - Public API

    func save(_ key: String, data: Data) {
        guard ensureOpen() else {
            memoryFallback[key] = data
            return
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "INSERT OR REPLACE INTO cache(key, payload, updated_at) VALUES(?1, ?2, ?3)",
            -1, &statement, nil) == SQLITE_OK
        else { return }
        defer { sqlite3_finalize(statement) }
        let now = Date().timeIntervalSince1970
        sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT)
        data.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(
                statement, 2, raw.baseAddress,
                Int32(raw.count), SQLITE_TRANSIENT)
        }
        sqlite3_bind_double(statement, 3, now)
        _ = sqlite3_step(statement)
    }

    func load(_ key: String) -> Data? {
        guard ensureOpen() else {
            return memoryFallback[key]
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "SELECT payload FROM cache WHERE key = ?1", -1,
            &statement, nil) == SQLITE_OK
        else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT)
        // sqlite3_column_blob returns NULL for a zero-length blob —
        // check the column type so an empty payload is a hit, not a
        // cache miss.
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) == SQLITE_BLOB
        else { return nil }
        let count = Int(sqlite3_column_bytes(statement, 0))
        guard count > 0, let blob = sqlite3_column_blob(statement, 0)
        else { return Data() }
        return Data(bytes: blob, count: count)
    }

    func remove(_ key: String) {
        guard ensureOpen() else {
            memoryFallback.removeValue(forKey: key)
            return
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "DELETE FROM cache WHERE key = ?1", -1,
            &statement, nil) == SQLITE_OK
        else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT)
        _ = sqlite3_step(statement)
    }

    /// Removes every key starting with `prefix`. LIKE wildcards in
    /// the prefix are escaped, so ids containing % or _ match
    /// literally.
    func removePrefix(_ prefix: String) {
        guard ensureOpen() else {
            memoryFallback = memoryFallback.filter {
                !$0.key.hasPrefix(prefix)
            }
            return
        }
        var statement: OpaquePointer?
        let pattern = Self.likeEscaped(prefix) + "%"
        guard sqlite3_prepare_v2(
            db, "DELETE FROM cache WHERE key LIKE ?1 ESCAPE '\\'", -1,
            &statement, nil) == SQLITE_OK
        else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, pattern, -1, SQLITE_TRANSIENT)
        _ = sqlite3_step(statement)
    }

    func removeAll() {
        guard ensureOpen() else {
            memoryFallback.removeAll()
            return
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "DELETE FROM cache", -1, &statement, nil) == SQLITE_OK
        else { return }
        defer { sqlite3_finalize(statement) }
        _ = sqlite3_step(statement)
    }

    /// Total payload bytes currently stored, for the settings row.
    func totalBytes() -> Int {
        guard ensureOpen() else {
            return memoryFallback.values.reduce(0) { $0 + $1.count }
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "SELECT COALESCE(SUM(LENGTH(payload)), 0) FROM cache",
            -1, &statement, nil) == SQLITE_OK
        else { return 0 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: - Database lifecycle

    /// Opens (once) and reports whether SQLite is usable; the actor
    /// serializes access so the lazy open is race-free.
    private func ensureOpen() -> Bool {
        if isOpen { return true }
        if openFailed { return false }
        openFailed = !openDatabase()
        isOpen = !openFailed
        return isOpen
    }

    private func openDatabase() -> Bool {
        let url = resolvedDatabaseURL
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
        } catch {
            return false
        }
        guard sqlite3_open_v2(
            url.path, &db,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil) == SQLITE_OK, let db
        else {
            if let db { sqlite3_close_v2(db) }
            self.db = nil
            return false
        }
        // WAL keeps readers cheap and a crash from corrupting the
        // store; a short busy timeout avoids rare lock errors.
        sqlite3_busy_timeout(db, 2_000)
        _ = sqlite3_exec(
            db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        guard sqlite3_exec(
            db,
            """
            CREATE TABLE IF NOT EXISTS cache(
                key TEXT PRIMARY KEY,
                payload BLOB NOT NULL,
                updated_at REAL NOT NULL
            ) WITHOUT ROWID;
            """,
            nil, nil, nil) == SQLITE_OK
        else {
            sqlite3_close_v2(db)
            self.db = nil
            return false
        }
        return true
    }

    private var resolvedDatabaseURL: URL {
        if let databaseURL { return databaseURL }
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("OctopCache.sqlite3")
    }

    /// Escapes LIKE wildcards so `removePrefix` matches ids literally.
    private static func likeEscaped(_ text: String) -> String {
        var escaped = ""
        for character in text {
            switch character {
            case "\\", "%", "_":
                escaped.append("\\")
            default:
                break
            }
            escaped.append(character)
        }
        return escaped
    }
}

/// Opaque pointer constant telling SQLite to copy bound values.
private let SQLITE_TRANSIENT = unsafeBitCast(
    -1, to: sqlite3_destructor_type.self)
