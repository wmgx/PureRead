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

    func testSoftDeleteRestoreAndPurgeRecentlyDeletedBooks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try PureReadLibraryStore(url: dir.appendingPathComponent("trash.sqlite"))
        var book = PureReadBook(
            bookUrl: "book://trash-demo",
            origin: "https://example.com",
            originName: "示例源",
            name: "三体",
            author: "刘慈欣",
            totalChapters: 2,
            currentChapterIndex: 1,
            currentChapterPosition: 42,
            status: .reading
        )
        book.isPrivate = false
        try await store.upsertBook(book)
        try await store.replaceChapters([
            PureReadChapter(bookUrl: book.bookUrl, url: "c://0", title: "第一章", index: 0),
            PureReadChapter(bookUrl: book.bookUrl, url: "c://1", title: "第二章", index: 1)
        ], forBookUrl: book.bookUrl)
        let bm = PureReadBookmark(
            bookUrl: book.bookUrl,
            bookName: book.name,
            bookAuthor: book.author,
            chapterIndex: 1,
            chapterPosition: 42,
            chapterTitle: "第二章",
            excerpt: "给岁月以文明"
        )
        try await store.upsertBookmark(bm)

        // 软删除 -> 书架清空，回收站保留完整快照
        let moved = try await store.softDeleteBook(bookUrl: book.bookUrl)
        XCTAssertTrue(moved)
        let activeBooksAfterDelete = try await store.loadBooks(includePrivate: true)
        XCTAssertTrue(activeBooksAfterDelete.isEmpty)
        let trashed = try await store.loadDeletedBooks()
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(trashed.first?.book.name, "三体")
        XCTAssertEqual(trashed.first?.chapterCount, 2)
        XCTAssertEqual(trashed.first?.bookmarkCount, 1)
        XCTAssertEqual(trashed.first?.remainingDays(), 30)

        // 无损恢复 -> 书籍、进度、章节与书签全部回到书架
        let restored = try await store.restoreDeletedBook(bookUrl: book.bookUrl)
        XCTAssertEqual(restored?.currentChapterIndex, 1)
        XCTAssertEqual(restored?.currentChapterPosition, 42)
        let restoredBooks = try await store.loadBooks(includePrivate: true)
        let restoredChapters = try await store.loadChapters(bookUrl: book.bookUrl)
        let restoredBookmarks = try await store.loadBookmarks(bookUrl: book.bookUrl)
        let trashedAfterRestore = try await store.loadDeletedBooks()
        XCTAssertEqual(restoredBooks.count, 1)
        XCTAssertEqual(restoredChapters.count, 2)
        XCTAssertEqual(restoredBookmarks.count, 1)
        XCTAssertTrue(trashedAfterRestore.isEmpty)

        // 过期自动清理验证
        let oldDate = Date().addingTimeInterval(-35 * 86_400)
        _ = try await store.softDeleteBook(bookUrl: book.bookUrl, deletedAt: oldDate)
        let expired = try await store.purgeExpiredDeletedBooks(olderThan: Date().addingTimeInterval(-30 * 86_400))
        XCTAssertEqual(expired.map(\.bookUrl), [book.bookUrl])
        let remainingTrash = try await store.loadDeletedBooks()
        XCTAssertTrue(remainingTrash.isEmpty)
    }

    func testReadingAchievementsEvaluationUnlocksExpectedMilestones() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseDay = cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 23, minute: 30))!

        // 连续 7 天每日 1 条深夜阅读记录，其中第 1 天单日累计 2 小时，且带听书 5 小时
        var sessions: [PureReadReadingSession] = []
        for offset in 0..<7 {
            let start = cal.date(byAdding: .day, value: offset, to: baseDay)!
            let isAudio = offset >= 5
            let duration = (offset == 0) ? 7200 : (isAudio ? 9000 : 1200)
            sessions.append(
                PureReadReadingSession(
                    bookUrl: "book://a",
                    bookTitle: "深度阅读",
                    startedAt: start,
                    durationSeconds: duration,
                    wordsRead: 25_000,
                    isListening: isAudio
                )
            )
        }
        let snapshot = PureReadReadingStatsStore.computeSnapshot(
            sessions: sessions,
            asOf: cal.date(byAdding: .day, value: 6, to: baseDay)!,
            calendar: cal
        )

        let books: [PureReadBook] = [
            PureReadBook(bookUrl: "book://a", kind: .localEPUB, name: "EPUB书", status: .finished),
            PureReadBook(bookUrl: "book://b", kind: .localPDF, name: "PDF书", status: .reading),
            PureReadBook(bookUrl: "book://c", kind: .localTXT, name: "TXT书", status: .reading)
        ]

        let badges = PureReadReadingAchievement.evaluate(
            snapshot: snapshot,
            sessions: sessions,
            books: books,
            highlightCount: 22,
            calendar: cal
        )
        XCTAssertEqual(badges.count, 13)
        let byID = Dictionary(uniqueKeysWithValues: badges.map { ($0.id, $0) })

        XCTAssertEqual(byID["first_read"]?.unlocked, true)
        XCTAssertEqual(byID["streak_7"]?.unlocked, true)
        XCTAssertEqual(byID["finish_1"]?.unlocked, true)
        XCTAssertEqual(byID["deep_2h"]?.unlocked, true)
        XCTAssertEqual(byID["night_owl"]?.unlocked, true)
        XCTAssertEqual(byID["audio_5h"]?.unlocked, true)
        XCTAssertEqual(byID["notes_20"]?.unlocked, true)
        XCTAssertEqual(byID["multi_format"]?.unlocked, true)

        XCTAssertEqual(byID["streak_100"]?.unlocked, false)
        XCTAssertEqual(byID["finish_50"]?.unlocked, false)
        XCTAssertEqual(byID["words_1m"]?.unlocked, false)
    }

    func testUpsertBookmarkUpdatesBookUrlDuringSourceSwitchMigration() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try PureReadLibraryStore(url: dir.appendingPathComponent("bm-migrate.sqlite"))
        let oldBook = PureReadBook(bookUrl: "https://old.example/book/1", name: "雪中悍刀行", author: "烽火戏诸侯")
        let newBook = PureReadBook(bookUrl: "https://new.example/book/99", name: "雪中悍刀行", author: "烽火戏诸侯")
        try await store.upsertBook(oldBook)
        try await store.upsertBook(newBook)

        var bm = PureReadBookmark(
            bookUrl: oldBook.bookUrl,
            bookName: oldBook.name,
            bookAuthor: oldBook.author,
            chapterIndex: 10,
            chapterPosition: 50,
            chapterTitle: "第十一章",
            excerpt: "天不生我李淳罡"
        )
        try await store.upsertBookmark(bm)

        // 模拟换源迁移：更新同 id 书签的 bookUrl 并删除旧源书籍
        bm.bookUrl = newBook.bookUrl
        bm.chapterIndex = 12
        try await store.upsertBookmark(bm)
        try await store.deleteBook(bookUrl: oldBook.bookUrl)

        let oldList = try await store.loadBookmarks(bookUrl: oldBook.bookUrl)
        let newList = try await store.loadBookmarks(bookUrl: newBook.bookUrl)
        XCTAssertTrue(oldList.isEmpty)
        XCTAssertEqual(newList.count, 1)
        XCTAssertEqual(newList.first?.id, bm.id)
        XCTAssertEqual(newList.first?.chapterIndex, 12)
    }

    func testClearGroupMaskBitRemovesDeletedGroupFromAllBooks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try PureReadLibraryStore(url: dir.appendingPathComponent("groups.sqlite"))
        var publicBook = PureReadBook(bookUrl: "book://pub", name: "公开书")
        publicBook.groupMask = (1 << 0) | (1 << 1)
        var privateBook = PureReadBook(bookUrl: "book://priv", name: "私密书")
        privateBook.isPrivate = true
        privateBook.groupMask = (1 << 0) | (1 << 2)
        try await store.upsertBook(publicBook)
        try await store.upsertBook(privateBook)

        try await store.clearGroupMaskBit(1 << 0)

        let loadedPub = try await store.loadBook(bookUrl: publicBook.bookUrl)
        let loadedPriv = try await store.loadBook(bookUrl: privateBook.bookUrl)
        XCTAssertEqual(loadedPub?.groupMask, 1 << 1)
        XCTAssertEqual(loadedPriv?.groupMask, 1 << 2)
    }

    func testImportStandaloneSourcesRespectsLocalModificationsByDefault() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try PureReadLibraryStore(url: dir.appendingPathComponent("standalone-conflict.sqlite"))
        let original = PureReadBookSource(bookSourceUrl: "https://src.example", bookSourceName: "本地手动改版")
        try await store.importStandaloneSources([original])

        var localState = PureReadSourceLocalState(
            sourceURL: original.bookSourceUrl,
            isStandaloneLocal: true,
            userEnabled: true,
            isRuleLocallyModified: true
        )
        localState.updatedAt = Date()
        try await store.upsertSourceLocalStates([localState])

        let incoming = PureReadBookSource(bookSourceUrl: "https://src.example", bookSourceName: "远端覆盖版")
        try await store.importStandaloneSources([incoming])
        let afterDefaultImport = try await store.loadSources(enabledOnly: false)
        XCTAssertEqual(afterDefaultImport.first?.bookSourceName, "本地手动改版")

        // 全量备份恢复显式关闭本地冲突保护后可正常覆写
        try await store.importStandaloneSources([incoming], respectLocalModifications: false)
        let afterForceImport = try await store.loadSources(enabledOnly: false)
        XCTAssertEqual(afterForceImport.first?.bookSourceName, "远端覆盖版")
    }

    func testReadingStatsWPMExcludesZeroWordListeningDuration() {
        let now = Date()
        let sessions = [
            PureReadReadingSession(
                bookUrl: "book://1",
                bookTitle: "测试书",
                startedAt: now,
                durationSeconds: 600,
                wordsRead: 3000,
                isListening: false
            ),
            PureReadReadingSession(
                bookUrl: "book://1",
                bookTitle: "测试书",
                startedAt: now,
                durationSeconds: 3600,
                wordsRead: 0,
                isListening: true
            )
        ]
        let snap = PureReadReadingStatsStore.computeSnapshot(sessions: sessions, asOf: now)
        XCTAssertEqual(snap.totalSeconds, 4200)
        XCTAssertEqual(snap.totalListeningSeconds, 3600)
        XCTAssertEqual(snap.wordsPerMinute, 300)

        let listenOnly = PureReadReadingStatsStore.computeSnapshot(
            sessions: [
                PureReadReadingSession(
                    bookUrl: "book://1",
                    bookTitle: "测试书",
                    startedAt: now,
                    durationSeconds: 1800,
                    wordsRead: 0,
                    isListening: true
                )
            ],
            asOf: now
        )
        XCTAssertEqual(listenOnly.wordsPerMinute, 0)
    }
}
