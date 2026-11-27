import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadStorage

final class PureReadStorageTests: XCTestCase {
    private func makeTempDBURL(name: String = "pureread-test.sqlite3") -> (dir: URL, db: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadStorageTests-\(UUID().uuidString)", isDirectory: true)
        return (dir, dir.appendingPathComponent(name))
    }

    func testWALReadsDoNotBlockDuringActiveWriterTransaction() async throws {
        let (dir, dbURL) = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let migration = PureReadSQLiteMigration(version: 1, name: "create_items") { conn in
            try conn.execute("CREATE TABLE items(id INTEGER PRIMARY KEY, label TEXT NOT NULL)")
        }
        let pool = try PureReadSQLitePool(url: dbURL, readerCount: 3, migrations: [migration])
        defer { pool.close() }

        try await pool.writeTransaction { conn in
            for i in 1...10 {
                try conn.run("INSERT INTO items(id, label) VALUES(?, ?)", bindings: [.int(i), .text("item-\(i)")])
            }
        }

        let writerStarted = DispatchSemaphore(value: 0)
        let releaseWriter = DispatchSemaphore(value: 0)

        let writerTask = Task {
            try await pool.writeTransaction { conn in
                try conn.run("INSERT INTO items(id, label) VALUES(?, ?)", bindings: [.int(999), .text("in-flight")])
                writerStarted.signal()
                _ = releaseWriter.wait(timeout: .now() + 5)
            }
        }

        XCTAssertEqual(writerStarted.wait(timeout: .now() + 2), .success, "Writer transaction should start promptly")

        // While the writer holds an open uncommitted BEGIN IMMEDIATE transaction,
        // concurrent reads MUST still complete immediately on the WAL reader pool and see the committed snapshot (10 rows).
        let counts = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try await pool.read { conn in
                        (try conn.queryOne("SELECT COUNT(*) FROM items") { $0.int(at: 0) }) ?? -1
                    }
                }
            }
            var values: [Int] = []
            for try await value in group {
                values.append(value)
            }
            return values
        }

        XCTAssertEqual(counts, Array(repeating: 10, count: 8))

        releaseWriter.signal()
        try await writerTask.value

        let afterCommit = try await pool.read { conn in
            (try conn.queryOne("SELECT COUNT(*) FROM items") { $0.int(at: 0) }) ?? -1
        }
        XCTAssertEqual(afterCommit, 11)

        let health = try await pool.healthSnapshot()
        XCTAssertTrue(health.walEnabled)
        XCTAssertEqual(health.readerPoolSize, 3)
        XCTAssertEqual(health.schemaVersion, 1)
    }

    func testPreparedStatementCacheHitsAndEviction() throws {
        let (dir, dbURL) = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let conn = try PureReadSQLiteConnection(url: dbURL, accessMode: .readWrite, statementCacheCapacity: 2)
        try conn.execute("CREATE TABLE kv(k TEXT PRIMARY KEY, v INTEGER NOT NULL)")

        for i in 1...5 {
            try conn.run("INSERT INTO kv(k, v) VALUES(?, ?)", bindings: [.text("k\(i)"), .int(i)])
        }
        let afterInserts = conn.statementCacheStats
        XCTAssertEqual(afterInserts.misses, 1)
        XCTAssertEqual(afterInserts.hits, 4)
        XCTAssertEqual(afterInserts.cachedCount, 1)

        // Trigger LRU eviction beyond capacity 2
        _ = try conn.query("SELECT k FROM kv") { $0.string(at: 0) }
        _ = try conn.query("SELECT v FROM kv") { $0.int(at: 0) }
        XCTAssertEqual(conn.statementCacheStats.cachedCount, 2)
    }

    func testFTSStoreSupportsCJKBigramTraditionalAntiSpoilerAndBM25() async throws {
        let (dir, dbURL) = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dbURL, readerCount: 2)
        defer { stack.pool.close() }

        try await stack.fts.indexChapterContent(
            bookUrl: "book://han",
            chapterUrl: "ch://1",
            chapterIndex: 0,
            title: "第一章 沛县起兵",
            content: "刘邦与萧何商议大计，准备进军咸阳。"
        )
        try await stack.fts.indexChapterContent(
            bookUrl: "book://han",
            chapterUrl: "ch://2",
            chapterIndex: 1,
            title: "第二章 鸿门宴",
            content: "项羽设宴款待刘邦，范增屡次示意，张良暗中化解危机。"
        )
        try await stack.fts.indexChapterContent(
            bookUrl: "book://han",
            chapterUrl: "ch://3",
            chapterIndex: 2,
            title: "第三章 萧何筹粮",
            content: "韩信明修栈道暗度陈仓，直取关中。萧何连夜筹措粮草，萧何坐镇后方，萧何功不可没。"
        )

        // Traditional Chinese query matches simplified indexed content
        let tradHits = try await stack.fts.searchChapterURLs(
            bookUrl: "book://han",
            query: "劉邦",
            limit: 20,
            maxChapterIndex: nil,
            orderByRelevance: false
        )
        XCTAssertEqual(tradHits, ["ch://1", "ch://2"])

        // Anti-spoiler ceiling excludes chapter index 2
        let antiSpoilerHits = try await stack.fts.searchChapterURLs(
            bookUrl: "book://han",
            query: "萧何",
            limit: 20,
            maxChapterIndex: 1,
            orderByRelevance: false
        )
        XCTAssertEqual(antiSpoilerHits, ["ch://1"])

        // BM25 relevance ranks chapter with higher frequency first
        let relevanceHits = try await stack.fts.searchChapterURLs(
            bookUrl: "book://han",
            query: "萧何",
            limit: 20,
            maxChapterIndex: nil,
            orderByRelevance: true
        )
        XCTAssertEqual(relevanceHits.first, "ch://3")
        XCTAssertEqual(Set(relevanceHits), Set(["ch://1", "ch://3"]))

        // Single-character query works
        let singleCharHits = try await stack.fts.searchChapterURLs(
            bookUrl: "book://han",
            query: "韩",
            limit: 10,
            maxChapterIndex: nil,
            orderByRelevance: false
        )
        XCTAssertEqual(singleCharHits, ["ch://3"])

        try await stack.fts.removeIndexes(forBookUrl: "book://han")
        let afterRemove = try await stack.fts.searchChapterURLs(
            bookUrl: "book://han",
            query: "刘邦",
            limit: 10,
            maxChapterIndex: nil,
            orderByRelevance: false
        )
        XCTAssertTrue(afterRemove.isEmpty)
    }

    func testKeyValueEngineSupportsNamespacesTTLAndCompact() async throws {
        let (dir, dbURL) = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dbURL, readerCount: 2)
        defer { stack.pool.close() }

        let payload = Data("hello-pureread".utf8)
        try await stack.kv.writeValue(payload, forKey: "token", namespace: "auth", expiresAt: nil)
        try await stack.kv.writeValue(
            Data("expired".utf8),
            forKey: "temp",
            namespace: "auth",
            expiresAt: Date().addingTimeInterval(-10)
        )

        let live = try await stack.kv.readValue(forKey: "token", namespace: "auth")
        let expired = try await stack.kv.readValue(forKey: "temp", namespace: "auth")
        XCTAssertEqual(live, payload)
        XCTAssertNil(expired)

        let purged = try await stack.kv.purgeExpired()
        XCTAssertEqual(purged, 1)

        try await stack.pool.compact()

        let stillLive = try await stack.kv.readValue(forKey: "token", namespace: "auth")
        XCTAssertEqual(stillLive, payload)

        try await stack.kv.removeNamespace("auth")
        let afterClear = try await stack.kv.readValue(forKey: "token", namespace: "auth")
        XCTAssertNil(afterClear)
    }
}
