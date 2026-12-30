import XCTest
@testable import OctopNative

/// CacheStore is a system-SQLite key-value blob store. Tests run
/// against throwaway databases in a temp directory.
final class CacheStoreTests: XCTestCase {
    private func makeStore() -> CacheStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-test-\(UUID().uuidString).sqlite3")
        return CacheStore(databaseURL: url, scope: "test")
    }

    func testSaveLoadRoundtrip() async {
        let store = makeStore()
        let payload = Data("{\"hello\":\"世界\"}".utf8)
        await store.save(key: "v1.threads.octo", data: payload)
        let loaded = await store.load(key: "v1.threads.octo")
        XCTAssertEqual(loaded, payload)
    }

    func testLoadMissingKeyReturnsNil() async {
        let store = makeStore()
        let loaded = await store.load(key: "nope")
        XCTAssertNil(loaded)
    }

    func testOverwriteSameKey() async {
        let store = makeStore()
        await store.save(key: "k", data: Data([1]))
        await store.save(key: "k", data: Data([2, 3]))
        let loaded = await store.load(key: "k")
        XCTAssertEqual(loaded, Data([2, 3]))
    }

    func testRemoveSingleKey() async {
        let store = makeStore()
        await store.save(key: "k", data: Data([1]))
        await store.remove("k")
        let loaded = await store.load(key: "k")
        XCTAssertNil(loaded)
    }

    func testRemovePrefixDeletesOnlyMatchingKeys() async {
        let store = makeStore()
        await store.save(key: "v1.history.a.t1", data: Data([1]))
        await store.save(key: "v1.history.a.t2", data: Data([2]))
        await store.save(key: "v1.threads.a", data: Data([3]))
        await store.removePrefix("v1.history.a.")
        let history1 = await store.load(key: "v1.history.a.t1")
        let history2 = await store.load(key: "v1.history.a.t2")
        let threads = await store.load(key: "v1.threads.a")
        XCTAssertNil(history1)
        XCTAssertNil(history2)
        XCTAssertEqual(threads, Data([3]))
    }

    func testRemovePrefixEscapesLikeWildcards() async {
        let store = makeStore()
        // An id containing LIKE metacharacters must match literally.
        await store.save(key: "v1.threads.bridge:co%n_1", data: Data([9]))
        await store.save(key: "v1.threads.other", data: Data([1]))
        await store.removePrefix("v1.threads.bridge:co%n_1")
        let bridged = await store.load(key: "v1.threads.bridge:co%n_1")
        let other = await store.load(key: "v1.threads.other")
        XCTAssertNil(bridged)
        XCTAssertEqual(other, Data([1]))
    }

    func testRemoveAllAndTotalBytes() async {
        let store = makeStore()
        await store.save(key: "a", data: Data(repeating: 0, count: 10))
        await store.save(key: "b", data: Data(repeating: 0, count: 5))
        let before = await store.totalBytes()
        XCTAssertEqual(before, 15)
        await store.removeAll()
        let after = await store.totalBytes()
        XCTAssertEqual(after, 0)
        let loaded = await store.load(key: "a")
        XCTAssertNil(loaded)
    }

    /// A directory as the database URL cannot be opened — the store
    /// degrades to memory so a cache failure never breaks the app.
    func testMemoryFallbackWhenDatabaseCannotOpen() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-dir-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let store = CacheStore(databaseURL: directory, scope: "test")
        let payload = Data("offline".utf8)
        await store.save(key: "k", data: payload)
        let loaded = await store.load(key: "k")
        XCTAssertEqual(loaded, payload)
        let bytes = await store.totalBytes()
        XCTAssertEqual(bytes, payload.count)
        await store.removeAll()
        let cleared = await store.load(key: "k")
        XCTAssertNil(cleared)
    }

    func testZeroLengthPayloadRoundtrip() async {
        let store = makeStore()
        // sqlite3_column_blob returns NULL for an empty blob; the
        // store must still report it as a hit (Data()).
        await store.save(key: "k", data: Data())
        let loaded = await store.load(key: "k")
        XCTAssertEqual(loaded, Data())
    }

    func testKeyComponentsCannotOverlap() {
        let a = CacheKey.historyPage(agentId: "a.b", threadId: "c")
        let b = CacheKey.historyPage(agentId: "a", threadId: "b.c")
        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(a, CacheKey.preview(agentId: "a.b", threadId: "c"))
        XCTAssertEqual(a, CacheKey.historyPage(agentId: "a.b", threadId: "c"))
        XCTAssertNotEqual(CacheKey.threads(agentId: "a"), CacheKey.agentsMine)
    }

    func testScopeUsesServerPrefixPortAndAccountIdentity() {
        let server = "https://nas.local:8040/work"
        let a = CacheKey.scope(server: server, userID: "1", username: "alice")
        XCTAssertEqual(a, CacheKey.scope(server: server, userID: "1", username: "renamed"))
        XCTAssertNotEqual(a, CacheKey.scope(server: server, userID: "2", username: "alice"))
        for other in ["https://nas.local:8040/home", "https://nas.local:8050/work", "http://nas.local:8040/work"] {
            XCTAssertNotEqual(a, CacheKey.scope(server: other, userID: "1", username: "alice"))
        }
        XCTAssertNotEqual(
            CacheKey.scope(server: server, userID: "", username: "Alice"),
            CacheKey.scope(server: server, userID: "", username: "alice"))
    }

    func testSignOutRemovesOnlyExactScopeAndRejectsLateWrites() async {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-accounts-\(UUID().uuidString).sqlite3")
        let keys = [CacheKey.agentsMine, CacheKey.threads(agentId: "octo"),
                    CacheKey.historyPage(agentId: "octo", threadId: "t1"),
                    CacheKey.preview(agentId: "octo", threadId: "t1")]
        let departing = CacheStore(databaseURL: database, scope: "nas|alice")
        let others = ["nas|alice2", "nas|Alice", "nas|alice.dev", "nas|a%_"].map {
            CacheStore(databaseURL: database, scope: $0)
        }
        for key in keys {
            await departing.save(key: key, data: Data([1]))
            for other in others { await other.save(key: key, data: Data([2, 3])) }
        }
        let before = await departing.totalBytes()
        XCTAssertEqual(before, keys.count)
        let cleared = await departing.invalidate()
        XCTAssertTrue(cleared)
        let late = await departing.save(key: keys[0], data: Data([4]))
        XCTAssertFalse(late)
        let reopened = CacheStore(databaseURL: database, scope: "nas|alice")
        for key in keys {
            let removed = await reopened.load(key: key)
            XCTAssertNil(removed)
            for other in others {
                let retained = await other.load(key: key)
                XCTAssertEqual(retained, Data([2, 3]))
            }
        }
    }

    func testPrefixRemovalIsCaseSensitive() async {
        let store = makeStore()
        await store.save(key: "Agent.1", data: Data([1]))
        await store.save(key: "agent.1", data: Data([2]))
        await store.removePrefix("agent.")
        let value = await store.load(key: "Agent.1")
        XCTAssertEqual(value, Data([1]))
    }
}
