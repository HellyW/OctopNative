import XCTest
@testable import OctopNative

/// CacheStore is a system-SQLite key-value blob store. Tests run
/// against throwaway databases in a temp directory.
final class CacheStoreTests: XCTestCase {
    private func makeStore() -> CacheStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-test-\(UUID().uuidString).sqlite3")
        return CacheStore(databaseURL: url)
    }

    func testSaveLoadRoundtrip() async {
        let store = makeStore()
        let payload = Data("{\"hello\":\"世界\"}".utf8)
        await store.save(key: "v1.threads.octo", data: payload)
        let loaded = await store.load("v1.threads.octo")
        XCTAssertEqual(loaded, payload)
    }

    func testLoadMissingKeyReturnsNil() async {
        let store = makeStore()
        let loaded = await store.load("nope")
        XCTAssertNil(loaded)
    }

    func testOverwriteSameKey() async {
        let store = makeStore()
        await store.save(key: "k", data: Data([1]))
        await store.save(key: "k", data: Data([2, 3]))
        let loaded = await store.load("k")
        XCTAssertEqual(loaded, Data([2, 3]))
    }

    func testRemoveSingleKey() async {
        let store = makeStore()
        await store.save(key: "k", data: Data([1]))
        await store.remove("k")
        let loaded = await store.load("k")
        XCTAssertNil(loaded)
    }

    func testRemovePrefixDeletesOnlyMatchingKeys() async {
        let store = makeStore()
        await store.save(key: "v1.history.a.t1", data: Data([1]))
        await store.save(key: "v1.history.a.t2", data: Data([2]))
        await store.save(key: "v1.threads.a", data: Data([3]))
        await store.removePrefix("v1.history.a.")
        let history1 = await store.load("v1.history.a.t1")
        let history2 = await store.load("v1.history.a.t2")
        let threads = await store.load("v1.threads.a")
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
        let bridged = await store.load("v1.threads.bridge:co%n_1")
        let other = await store.load("v1.threads.other")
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
        let loaded = await store.load("a")
        XCTAssertNil(loaded)
    }

    /// A directory as the database URL cannot be opened — the store
    /// degrades to memory so a cache failure never breaks the app.
    func testMemoryFallbackWhenDatabaseCannotOpen() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-dir-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let store = CacheStore(databaseURL: directory)
        let payload = Data("offline".utf8)
        await store.save(key: "k", data: payload)
        let loaded = await store.load("k")
        XCTAssertEqual(loaded, payload)
        let bytes = await store.totalBytes()
        XCTAssertEqual(bytes, payload.count)
        await store.removeAll()
        let cleared = await store.load("k")
        XCTAssertNil(cleared)
    }

    func testZeroLengthPayloadRoundtrip() async {
        let store = makeStore()
        // sqlite3_column_blob returns NULL for an empty blob; the
        // store must still report it as a hit (Data()).
        await store.save(key: "k", data: Data())
        let loaded = await store.load("k")
        XCTAssertEqual(loaded, Data())
    }

    func testCacheKeyBuildersAreStableAndPrefixed() {
        // Scope isolates caches per server + account; see
        // AppSession.cacheScope.
        XCTAssertEqual(
            CacheKey.historyPage(
                scope: "nas.local|alice", agentId: "octo", threadId: "t1"),
            "v1.history.nas.local|alice.octo.t1")
        XCTAssertEqual(
            CacheKey.threads(scope: "nas.local|alice", agentId: "octo"),
            "v1.threads.nas.local|alice.octo")
        XCTAssertEqual(
            CacheKey.preview(
                scope: "nas.local|alice", agentId: "octo", threadId: "t1"),
            "v1.preview.nas.local|alice.octo.t1")
        XCTAssertEqual(
            CacheKey.agentsMine(scope: "nas.local|alice"),
            "v1.agents.mine.nas.local|alice")
    }

    /// Two accounts on the same server must never share cache
    /// entries: the scope in the key isolates them by construction.
    func testScopeIsolatesAccounts() async {
        let store = makeStore()
        let aliceThreads = Data("[{\"thread_id\":\"a1\"}]".utf8)
        await store.save(
            key: CacheKey.threads(scope: "nas.local|alice", agentId: "octo"),
            data: aliceThreads)
        let bobSees = await store.load(
            key: CacheKey.threads(scope: "nas.local|bob", agentId: "octo"))
        XCTAssertNil(bobSees)
        let aliceSees = await store.load(
            key: CacheKey.threads(scope: "nas.local|alice", agentId: "octo"))
        XCTAssertEqual(aliceSees, aliceThreads)
    }
}
