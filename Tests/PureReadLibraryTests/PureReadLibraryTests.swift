import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadLibrary
@testable import PureReadModels
@testable import PureReadStorage

private final class CountingTouchFileManager: FileManager, @unchecked Sendable {
    let mtimeWrites = LockedBox(0)

    override func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        try super.setAttributes(attributes, ofItemAtPath: path)
        if attributes[.modificationDate] != nil {
            mtimeWrites.withLock { $0 += 1 }
        }
    }
}

final class PureReadLibraryTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadLibTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testRepeatedTemporaryChapterReadsDoNotRewriteRecency() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = CountingTouchFileManager()
        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads"),
            tempCacheRoot: dir.appendingPathComponent("Cache"),
            fileManager: files
        )
        try await cache.saveTemporaryCache(bookUrl: "book://demo", chapterIndex: 0, content: "章节正文")
        for _ in 1...12 {
            let body = await cache.readChapter(bookUrl: "book://demo", chapterIndex: 0)
            XCTAssertEqual(body, "章节正文")
        }
        XCTAssertEqual(files.mtimeWrites.withLock { $0 }, 1)
    }

    func testPermanentDownloadsSurviveTempCacheClearAndPromoteWithoutRefetch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("lib.sqlite"))
        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads", isDirectory: true),
            tempCacheRoot: dir.appendingPathComponent("TempCache", isDirectory: true),
            kvStore: stack.kv
        )
        let manager = PureReadDownloadManager(cacheStore: cache)
        let bookUrl = "https://example.com/book/1"

        // 预先将第 1 章放入临时阅读缓存
        try await cache.saveTemporaryCache(bookUrl: bookUrl, chapterIndex: 1, content: "临时缓存正文内容")

        let chapters = [
            PureReadChapter(bookUrl: bookUrl, url: "v0", title: "第一卷 卷名", index: 0, isVolume: true),
            PureReadChapter(bookUrl: bookUrl, url: "c1", title: "第一章", index: 1, isVolume: false),
            PureReadChapter(bookUrl: bookUrl, url: "c2", title: "第二章", index: 2, isVolume: false),
            PureReadChapter(bookUrl: bookUrl, url: "c3", title: "第三章", index: 3, isVolume: false)
        ]

        let fetchCount = LockedBox<[Int]>([])
        let shouldFailChapter2 = LockedBox(true)

        await manager.startDownload(
            bookUrl: bookUrl,
            bookTitle: "测试书",
            chapters: chapters,
            scope: .wholeBook
        ) { chapter in
            fetchCount.withLock { $0.append(chapter.index) }
            if chapter.index == 2 && shouldFailChapter2.withLock({ $0 }) {
                throw NSError(domain: "HTTP", code: 400, userInfo: [NSLocalizedDescriptionKey: "HTTP 400 错误"])
            }
            return "网络抓取正文-\(chapter.index)"
        }
        await manager.waitUntilSettled(bookUrl: bookUrl)

        let snap = await manager.snapshot(for: bookUrl)
        // 卷标题被跳过，共 3 个有效章节；第 1 章直接从缓存转永久，第 2 章失败不计入成功数
        XCTAssertEqual(snap?.totalTargetCount, 3)
        XCTAssertEqual(snap?.completedCount, 2)
        XCTAssertEqual(snap?.promotedFromCacheCount, 1)
        XCTAssertEqual(snap?.failedCount, 1)
        XCTAssertEqual(snap?.state, .completedWithFailures)
        // 第 1 章不应触发网络请求
        XCTAssertEqual(fetchCount.withLock({ $0 }), [2, 3])

        // 清理临时缓存后，已下载章节仍可离线读取
        await cache.clearTemporaryCache()
        let ch1 = await cache.readChapter(bookUrl: bookUrl, chapterIndex: 1)
        let ch3 = await cache.readChapter(bookUrl: bookUrl, chapterIndex: 3)
        XCTAssertEqual(ch1, "临时缓存正文内容")
        XCTAssertEqual(ch3, "网络抓取正文-3")

        // 重试失败章节 -> 全部完成
        shouldFailChapter2.withLock { $0 = false }
        await manager.retryFailed(bookUrl: bookUrl)
        await manager.waitUntilSettled(bookUrl: bookUrl)
        let afterRetry = await manager.snapshot(for: bookUrl)
        XCTAssertEqual(afterRetry?.completedCount, 3)
        XCTAssertEqual(afterRetry?.failedCount, 0)
        XCTAssertEqual(afterRetry?.state, .completed)

        // 阅读状态与离线状态完全独立：只标记第 3 章已读，第 1/2 章虽已下载但不视为已读
        await cache.markChapterRead(bookUrl: bookUrl, chapterIndex: 3)
        let readSet = await cache.readIndices(bookUrl: bookUrl)
        let downloadedSet = await cache.downloadedIndices(bookUrl: bookUrl)
        XCTAssertEqual(readSet, [3])
        XCTAssertEqual(downloadedSet, [1, 2, 3])
    }

    func testHighlightStoreCRUDAndMarkdownExport() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("hl.sqlite"))
        let store = PureReadHighlightStore(kvStore: stack.kv)
        let hl = ReadingHighlight(
            bookUrl: "book://demo",
            bookName: "史记选读",
            bookAuthor: "司马迁",
            chapterIndex: 0,
            chapterTitle: "第一回",
            startOffset: 10,
            length: 8,
            quote: "究天人之际，通古今之变",
            note: "千古绝唱",
            tags: ["历史", "金句"],
            color: .amber,
            style: .marker
        )
        try await store.upsert(hl)

        let hits = try await store.search(query: "千古")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.quote, "究天人之际，通古今之变")

        let md = await store.exportMarkdown(for: hits)
        XCTAssertTrue(md.contains("## 史记选读"))
        XCTAssertTrue(md.contains("> 究天人之际，通古今之变"))
        XCTAssertTrue(md.contains("#历史"))

        try await store.delete(id: hl.id, bookUrl: hl.bookUrl)
        let empty = try await store.allHighlights()
        XCTAssertTrue(empty.isEmpty)
    }

    func testDiagnosticsToggleRespectsUserDefaultsAndAlwaysRecord() {
        let suiteName = "pureread.test.diag.toggle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)
        defer { defaults?.removePersistentDomain(forName: suiteName) }

        let sink = PureReadInMemoryDiagnosticSink()
        let diag = PureReadDiagnostics(sink: sink, userDefaultsSuiteName: suiteName)

        defaults?.set(false, forKey: "pureread.diagnosticsEnabled")
        diag.record(.info, category: "Test", message: "普通日志应被忽略")
        XCTAssertTrue(diag.recentEvents().isEmpty)

        diag.record(.error, category: "Test", message: "关键日志始终记录", alwaysRecord: true)
        XCTAssertEqual(diag.recentEvents().count, 1)

        defaults?.set(true, forKey: "pureread.diagnosticsEnabled")
        diag.record(.info, category: "Test", message: "开启后恢复记录")
        XCTAssertEqual(diag.recentEvents().count, 2)
    }
}
