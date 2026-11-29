import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadLibrary
@testable import PureReadModels
@testable import PureReadStorage

final class PureReadDownloadAndStorageAdversarialTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadAdversarialLib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeChapters(bookUrl: String, count: Int) -> [PureReadChapter] {
        (0..<count).map { idx in
            PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)/ch/\(idx)",
                title: "第 \(idx + 1) 章",
                index: idx
            )
        }
    }

    // MARK: - 1. 120-Chapter Sliding-Window Concurrency + onChapterSaved Hook

    func testSlidingWindow120ChaptersRespectsConcurrencyLimitAndInvokesOnChapterSaved() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads", isDirectory: true),
            tempCacheRoot: dir.appendingPathComponent("TempCache", isDirectory: true)
        )
        let manager = PureReadDownloadManager(cacheStore: cache)

        // 验证默认并发度夹紧 [1...12]
        let initialDefault = await manager.defaultConcurrency()
        XCTAssertEqual(initialDefault, 4)
        await manager.setDefaultConcurrency(0)
        let clampedLow = await manager.defaultConcurrency()
        XCTAssertEqual(clampedLow, 1)
        await manager.setDefaultConcurrency(99)
        let clampedHigh = await manager.defaultConcurrency()
        XCTAssertEqual(clampedHigh, 12)
        await manager.setDefaultConcurrency(6)
        let configured = await manager.defaultConcurrency()
        XCTAssertEqual(configured, 6)

        let bookUrl = "https://example.com/books/sliding-120"
        let chapters = makeChapters(bookUrl: bookUrl, count: 120)

        let activeInFlight = LockedBox(0)
        let peakInFlight = LockedBox(0)
        let savedIndices = LockedBox<Set<Int>>([])
        let savedPayloads = LockedBox<[Int: String]>([:])

        await manager.startDownload(
            bookUrl: bookUrl,
            bookTitle: "百二十章并发测试",
            chapters: chapters,
            scope: .wholeBook,
            maxConcurrency: 6,
            onChapterSaved: { savedBookUrl, chapter, content in
                XCTAssertEqual(savedBookUrl, bookUrl)
                savedIndices.withLock { _ = $0.insert(chapter.index) }
                savedPayloads.withLock { $0[chapter.index] = content }
            }
        ) { chapter in
            activeInFlight.withLock { current in
                current += 1
                peakInFlight.withLock { peak in
                    if current > peak { peak = current }
                }
            }
            defer {
                activeInFlight.withLock { $0 -= 1 }
            }
            try await Task.sleep(nanoseconds: 6_000_000)
            return "并发下载正文内容-第\(chapter.index)章"
        }

        await manager.waitUntilSettled(bookUrl: bookUrl)

        let rawSnap = await manager.snapshot(for: bookUrl)
        let snap = try XCTUnwrap(rawSnap)
        XCTAssertEqual(snap.state, .completed)
        XCTAssertEqual(snap.totalTargetCount, 120)
        XCTAssertEqual(snap.completedCount, 120)
        XCTAssertEqual(snap.failedCount, 0)
        XCTAssertEqual(snap.activeConcurrency, 6)
        XCTAssertGreaterThan(snap.bytesDownloaded, 0)

        let peak = peakInFlight.withLock { $0 }
        XCTAssertGreaterThan(peak, 1, "滑动窗口必须实现真正并发下载，peak=\(peak)")
        XCTAssertLessThanOrEqual(peak, 6, "并发数严禁超过上限 6，peak=\(peak)")

        let savedSet = savedIndices.withLock { $0 }
        XCTAssertEqual(savedSet.count, 120)
        XCTAssertEqual(savedSet, Set(0..<120))
        XCTAssertEqual(savedPayloads.withLock { $0[42] }, "并发下载正文内容-第42章")

        // 验证按顺序加载全部已下载章节
        let loaded = await cache.loadDownloadedChapters(bookUrl: bookUrl, chapters: chapters)
        XCTAssertEqual(loaded.count, 120)
        XCTAssertEqual(loaded.first?.chapter.index, 0)
        XCTAssertEqual(loaded.last?.chapter.index, 119)
        XCTAssertEqual(loaded[50].body, "并发下载正文内容-第50章")
    }

    // MARK: - 2. Rapid Pause -> Resume -> Cancel -> Restart Generation Race Guard

    func testRapidPauseResumeCancelRestartGenerationGuardPreventsStaleWritesAndDoubleCounting() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads", isDirectory: true),
            tempCacheRoot: dir.appendingPathComponent("TempCache", isDirectory: true)
        )
        let manager = PureReadDownloadManager(cacheStore: cache)
        let bookUrl = "https://example.com/books/race-stress"
        let chapters = makeChapters(bookUrl: bookUrl, count: 40)

        // 阶段 A：连续多次 pause -> resume，验证不丢章、不重复计数
        await manager.startDownload(
            bookUrl: bookUrl,
            bookTitle: "竞态压力测试",
            chapters: chapters,
            scope: .wholeBook,
            maxConcurrency: 5
        ) { chapter in
            try await Task.sleep(nanoseconds: 10_000_000)
            return "PHASE-A-\(chapter.index)"
        }

        for _ in 0..<4 {
            try await Task.sleep(nanoseconds: 12_000_000)
            await manager.pause(bookUrl: bookUrl)
            let pausedSnap = await manager.snapshot(for: bookUrl)
            if pausedSnap?.state == .completed { break }
            XCTAssertEqual(pausedSnap?.state, .paused)
            try await Task.sleep(nanoseconds: 8_000_000)
            await manager.resume(bookUrl: bookUrl)
        }

        await manager.waitUntilSettled(bookUrl: bookUrl)
        let rawPhaseASnap = await manager.snapshot(for: bookUrl)
        let phaseASnap = try XCTUnwrap(rawPhaseASnap)
        XCTAssertEqual(phaseASnap.state, .completed)
        XCTAssertEqual(phaseASnap.completedCount, 40)
        XCTAssertEqual(phaseASnap.failedCount, 0)
        let phaseADownloaded = await cache.downloadedIndices(bookUrl: bookUrl)
        XCTAssertEqual(phaseADownloaded.count, 40)

        // 阶段 B：使用新书模拟「慢速旧代 worker 吞掉取消」+「cancel 后立即重启新代」，验证 generation 严防旧代写入覆盖新代
        let restartBookUrl = "https://example.com/books/race-restart"
        let restartChapters = makeChapters(bookUrl: restartBookUrl, count: 24)
        let observedStatesAfterCancel = LockedBox<[PureReadDownloadState]>([])
        let cancelTriggered = LockedBox(false)
        let listenerId = await manager.addListener { snap in
            guard snap.bookUrl == restartBookUrl else { return }
            if cancelTriggered.withLock({ $0 }) {
                observedStatesAfterCancel.withLock { $0.append(snap.state) }
            }
        }
        defer { Task { await manager.removeListener(listenerId) } }

        // 旧代 GEN-1：刻意忽略取消并延迟返回 "STALE-GEN1"
        await manager.startDownload(
            bookUrl: restartBookUrl,
            bookTitle: "重启竞态测试",
            chapters: restartChapters,
            scope: .wholeBook,
            maxConcurrency: 6
        ) { chapter in
            let deadline = Date().addingTimeInterval(0.06)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return "STALE-GEN1-\(chapter.index)"
        }

        try await Task.sleep(nanoseconds: 15_000_000)
        await manager.pause(bookUrl: restartBookUrl)
        await manager.resume(bookUrl: restartBookUrl)
        try await Task.sleep(nanoseconds: 8_000_000)
        await manager.cancel(bookUrl: restartBookUrl)
        cancelTriggered.withLock { $0 = true }

        let rawCancelledSnap = await manager.snapshot(for: restartBookUrl)
        let cancelledSnap = try XCTUnwrap(rawCancelledSnap)
        XCTAssertEqual(cancelledSnap.state, .cancelled)

        // 等待超过旧代 GEN-1 延迟，确认旧代不会向磁盘写入或发射过时快照
        try await Task.sleep(nanoseconds: 90_000_000)
        let staleDownloaded = await cache.downloadedIndices(bookUrl: restartBookUrl)
        XCTAssertTrue(staleDownloaded.isEmpty, "取消后的旧代 worker 不得落盘，实际写入: \(staleDownloaded)")
        let rawAfterCancelSnap = await manager.snapshot(for: restartBookUrl)
        let afterCancelSnap = try XCTUnwrap(rawAfterCancelSnap)
        XCTAssertEqual(afterCancelSnap.state, .cancelled)
        XCTAssertTrue(observedStatesAfterCancel.withLock { $0 }.isEmpty, "取消后不得收到旧代发出的过时快照")

        // 立刻重启新代 GEN-2
        cancelTriggered.withLock { $0 = false }
        await manager.startDownload(
            bookUrl: restartBookUrl,
            bookTitle: "重启竞态测试",
            chapters: restartChapters,
            scope: .wholeBook,
            maxConcurrency: 6
        ) { chapter in
            try await Task.sleep(nanoseconds: 4_000_000)
            return "FRESH-GEN2-\(chapter.index)"
        }
        await manager.waitUntilSettled(bookUrl: restartBookUrl)

        let rawGen2Snap = await manager.snapshot(for: restartBookUrl)
        let gen2Snap = try XCTUnwrap(rawGen2Snap)
        XCTAssertEqual(gen2Snap.state, .completed)
        XCTAssertEqual(gen2Snap.completedCount, 24)
        XCTAssertEqual(gen2Snap.failedCount, 0)

        for idx in 0..<24 {
            let content = await cache.readChapter(bookUrl: restartBookUrl, chapterIndex: idx)
            XCTAssertEqual(content, "FRESH-GEN2-\(idx)")
        }
    }

    // MARK: - 3. Cross-Source Healing (healFailedChapters)

    func testCrossSourceHealFailedChaptersHeals4AndPreserves1WithUpdatedReason() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads", isDirectory: true),
            tempCacheRoot: dir.appendingPathComponent("TempCache", isDirectory: true)
        )
        let manager = PureReadDownloadManager(cacheStore: cache)
        let bookUrl = "https://example.com/books/heal-test"
        let chapters = makeChapters(bookUrl: bookUrl, count: 20)
        let primaryFailSet: Set<Int> = [2, 5, 9, 14, 18]

        await manager.startDownload(
            bookUrl: bookUrl,
            bookTitle: "跨源治愈测试",
            chapters: chapters,
            scope: .wholeBook,
            maxConcurrency: 4
        ) { chapter in
            if primaryFailSet.contains(chapter.index) {
                throw NSError(domain: "PrimarySource", code: 502, userInfo: [NSLocalizedDescriptionKey: "主源 502 网关超时"])
            }
            return "主源正文-\(chapter.index)"
        }
        await manager.waitUntilSettled(bookUrl: bookUrl)

        let rawInitialSnap = await manager.snapshot(for: bookUrl)
        let initialSnap = try XCTUnwrap(rawInitialSnap)
        XCTAssertEqual(initialSnap.state, .completedWithFailures)
        XCTAssertEqual(initialSnap.completedCount, 15)
        XCTAssertEqual(initialSnap.failedCount, 5)
        XCTAssertEqual(initialSnap.healedCount, 0)

        let fallbackRequested = LockedBox<[Int]>([])
        let healStartSnap = await manager.healFailedChapters(bookUrl: bookUrl) { chapter in
            fallbackRequested.withLock { $0.append(chapter.index) }
            if chapter.index == 18 {
                throw NSError(domain: "FallbackSource", code: 404, userInfo: [NSLocalizedDescriptionKey: "备用源 404 章节不存在"])
            }
            return "备用源治愈正文-\(chapter.index)"
        }
        XCTAssertNotNil(healStartSnap)
        XCTAssertEqual(healStartSnap?.state, .running)

        await manager.waitUntilSettled(bookUrl: bookUrl)

        // 仅针对失败的 5 章触发备用源请求，绝不重复抓取已成功的 15 章
        XCTAssertEqual(Set(fallbackRequested.withLock { $0 }), primaryFailSet)

        let rawAfterHeal = await manager.snapshot(for: bookUrl)
        let afterHeal = try XCTUnwrap(rawAfterHeal)
        XCTAssertEqual(afterHeal.state, .completedWithFailures)
        XCTAssertEqual(afterHeal.healedCount, 4)
        XCTAssertEqual(afterHeal.completedCount, 19)
        XCTAssertEqual(afterHeal.failedCount, 1)
        XCTAssertEqual(afterHeal.failedChapters[18], "备用源 404 章节不存在")

        for idx in [2, 5, 9, 14] {
            let text = await cache.readChapter(bookUrl: bookUrl, chapterIndex: idx)
            XCTAssertEqual(text, "备用源治愈正文-\(idx)")
        }
        let stillMissing = await cache.readChapter(bookUrl: bookUrl, chapterIndex: 18)
        XCTAssertNil(stillMissing)

        // 治愈剩余最后 1 章 -> 进入 completed，再次调用 healFailedChapters 应返回 nil
        _ = await manager.healFailedChapters(bookUrl: bookUrl) { chapter in
            return "最终源治愈正文-\(chapter.index)"
        }
        await manager.waitUntilSettled(bookUrl: bookUrl)
        let rawFinalSnap = await manager.snapshot(for: bookUrl)
        let finalSnap = try XCTUnwrap(rawFinalSnap)
        XCTAssertEqual(finalSnap.state, .completed)
        XCTAssertEqual(finalSnap.healedCount, 5)
        XCTAssertEqual(finalSnap.completedCount, 20)
        XCTAssertEqual(finalSnap.failedCount, 0)

        let noOpHeal = await manager.healFailedChapters(bookUrl: bookUrl) { _ in "unused" }
        XCTAssertNil(noOpHeal)
    }

    // MARK: - 4. Storage Breakdown, Orphan Removal & Safe Read-History Eviction

    func testStorageBreakdownOrphanCleanupAndSafeReadDownloadsEviction() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let downloadsRoot = dir.appendingPathComponent("Downloads", isDirectory: true)
        let tempRoot = dir.appendingPathComponent("TempCache", isDirectory: true)
        let cache = PureReadChapterCacheStore(
            downloadsRoot: downloadsRoot,
            tempCacheRoot: tempRoot
        )

        // 0 本书空存储
        let emptyBreakdown = await cache.bookStorageBreakdown(knownBookUrls: [])
        XCTAssertTrue(emptyBreakdown.isEmpty)
        let emptyOrphanRemoval = await cache.removeOrphanDirectories(knownBookUrls: [])
        XCTAssertEqual(emptyOrphanRemoval.removedCount, 0)
        XCTAssertEqual(emptyOrphanRemoval.freedBytes, 0)

        let bookA = "https://example.com/book/A"
        let bookB = "https://example.com/book/B"

        // Book A: 3 个永久章节 + 1 个临时章节（体积最大）
        let largeBody = String(repeating: "山海经正文", count: 400)
        for i in 0..<3 {
            try await cache.savePermanentDownload(bookUrl: bookA, chapterIndex: i, content: largeBody)
        }
        try await cache.saveTemporaryCache(bookUrl: bookA, chapterIndex: 10, content: String(repeating: "临时缓存", count: 50))

        // Book B: 1 个永久章节（体积较小）
        try await cache.savePermanentDownload(bookUrl: bookB, chapterIndex: 0, content: "短篇章节内容")

        // 伪造两个孤立目录：1 个在 downloadsRoot，1 个在 tempCacheRoot
        let orphanPermDir = downloadsRoot.appendingPathComponent("deadbeef00000001", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanPermDir, withIntermediateDirectories: true)
        let orphanPermData = Data(repeating: 0x41, count: 2048)
        try orphanPermData.write(to: orphanPermDir.appendingPathComponent("0.txt"))
        try orphanPermData.write(to: orphanPermDir.appendingPathComponent("1.txt"))

        let orphanTempDir = tempRoot.appendingPathComponent("deadbeef00000002", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanTempDir, withIntermediateDirectories: true)
        let orphanTempData = Data(repeating: 0x42, count: 1024)
        try orphanTempData.write(to: orphanTempDir.appendingPathComponent("5.txt"))

        let breakdown = await cache.bookStorageBreakdown(knownBookUrls: [bookA, bookB])
        XCTAssertEqual(breakdown.count, 4)

        // 验证按 totalBytes 降序排列
        for i in 0..<(breakdown.count - 1) {
            XCTAssertGreaterThanOrEqual(breakdown[i].totalBytes, breakdown[i + 1].totalBytes)
        }

        let entryA = try XCTUnwrap(breakdown.first(where: { $0.bookUrl == bookA }))
        XCTAssertFalse(entryA.isOrphan)
        XCTAssertEqual(entryA.downloadedChapterCount, 3)
        XCTAssertEqual(entryA.permanentBytes, Int64(largeBody.utf8.count * 3))
        XCTAssertGreaterThan(entryA.tempBytes, 0)

        let entryB = try XCTUnwrap(breakdown.first(where: { $0.bookUrl == bookB }))
        XCTAssertFalse(entryB.isOrphan)
        XCTAssertEqual(entryB.downloadedChapterCount, 1)

        let orphans = breakdown.filter(\.isOrphan)
        XCTAssertEqual(orphans.count, 2)
        let orphanPerm = try XCTUnwrap(orphans.first(where: { $0.directoryHash == "deadbeef00000001" }))
        XCTAssertNil(orphanPerm.bookUrl)
        XCTAssertEqual(orphanPerm.permanentBytes, 4096)
        XCTAssertEqual(orphanPerm.downloadedChapterCount, 2)

        let orphanTemp = try XCTUnwrap(orphans.first(where: { $0.directoryHash == "deadbeef00000002" }))
        XCTAssertNil(orphanTemp.bookUrl)
        XCTAssertEqual(orphanTemp.tempBytes, 1024)

        // 清理孤立目录：只删除 2 个孤立目录，已知书 A/B 完好无损
        let orphanResult = await cache.removeOrphanDirectories(knownBookUrls: [bookA, bookB])
        XCTAssertEqual(orphanResult.removedCount, 2)
        XCTAssertEqual(orphanResult.freedBytes, 4096 + 1024)

        let postOrphanBreakdown = await cache.bookStorageBreakdown(knownBookUrls: [bookA, bookB])
        XCTAssertEqual(postOrphanBreakdown.count, 2)
        XCTAssertTrue(postOrphanBreakdown.allSatisfy { !$0.isOrphan })
        let bookAIntact = await cache.readChapter(bookUrl: bookA, chapterIndex: 0)
        XCTAssertEqual(bookAIntact, largeBody)

        // 验证安全清理已读永久下载：严格保护 currentChapterIndex - 1、currentChapterIndex 与所有未读章
        let bookC = "https://example.com/book/C-eviction"
        var perChapterBytes: [Int: Int64] = [:]
        for idx in 0..<10 {
            let text = "章节\(idx)-" + String(repeating: "内容", count: 20 + idx)
            try await cache.savePermanentDownload(bookUrl: bookC, chapterIndex: idx, content: text)
            perChapterBytes[idx] = Int64(text.utf8.count)
        }

        // 已读集合包含 [0, 1, 3, 4, 5, 6, 8]；未读为 [2, 7, 9]；当前正在读第 5 章
        // 严格规则 idx < 5 - 1 (=4) && readIndices.contains(idx) -> 仅 [0, 1, 3] 可删！
        // 严禁删除：2（未读）、4（current - 1）、5（current）、6/7/8/9（当前章之后）
        let readSet: Set<Int> = [0, 1, 3, 4, 5, 6, 8]
        let expectedFreed = (perChapterBytes[0] ?? 0) + (perChapterBytes[1] ?? 0) + (perChapterBytes[3] ?? 0)

        let preview = await cache.previewReadDownloadsCleanup(
            bookUrl: bookC,
            readIndices: readSet,
            currentChapterIndex: 5
        )
        XCTAssertEqual(preview.removableCount, 3)
        XCTAssertEqual(preview.estimatedBytes, expectedFreed)
        XCTAssertEqual(preview.keptUnreadCount, 3)

        let removal = await cache.removeReadDownloads(
            bookUrl: bookC,
            readIndices: readSet,
            currentChapterIndex: 5
        )
        XCTAssertEqual(removal.removedCount, 3)
        XCTAssertEqual(removal.freedBytes, expectedFreed)

        let remaining = await cache.downloadedIndices(bookUrl: bookC)
        XCTAssertEqual(remaining, [2, 4, 5, 6, 7, 8, 9])

        // 边界：currentChapterIndex <= 1 时绝不删除任何章
        let zeroBoundary = await cache.removeReadDownloads(
            bookUrl: bookC,
            readIndices: Set(0..<10),
            currentChapterIndex: 1
        )
        XCTAssertEqual(zeroBoundary.removedCount, 0)
        XCTAssertEqual(zeroBoundary.freedBytes, 0)
    }

    // MARK: - 5. P0-8: RetryFailed & HealFailedChapters While Paused Preserve Remaining Pending Queue

    func testRetryFailedAndHealWhilePausedPreservesRemainingPendingChapters() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads", isDirectory: true),
            tempCacheRoot: dir.appendingPathComponent("TempCache", isDirectory: true)
        )
        let manager = PureReadDownloadManager(cacheStore: cache)

        // 场景 A：暂停状态下调用 retryFailed，不得清空剩余未下载章节（3..<10）
        let retryBookUrl = "https://example.com/books/retry-while-paused"
        let retryChapters = makeChapters(bookUrl: retryBookUrl, count: 10)
        let retryShouldFail = LockedBox(true)
        let retryReachedCh3 = LockedBox(false)
        let retryAllowProceed = LockedBox(false)

        await manager.startDownload(
            bookUrl: retryBookUrl,
            bookTitle: "暂停重试保队列测试",
            chapters: retryChapters,
            scope: .wholeBook,
            maxConcurrency: 1
        ) { chapter in
            if (chapter.index == 1 || chapter.index == 2) && retryShouldFail.withLock({ $0 }) {
                throw NSError(domain: "Primary", code: 503, userInfo: [NSLocalizedDescriptionKey: "主源临时失败"])
            }
            if chapter.index == 3 {
                retryReachedCh3.withLock { $0 = true }
                while !retryAllowProceed.withLock({ $0 }) {
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
            }
            return "RETRY-PRIMARY-\(chapter.index)"
        }

        let retryWaitDeadline = Date().addingTimeInterval(3.0)
        while Date() < retryWaitDeadline {
            let snap = await manager.snapshot(for: retryBookUrl)
            if snap?.failedCount == 2 && retryReachedCh3.withLock({ $0 }) { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await manager.pause(bookUrl: retryBookUrl)
        let rawPausedRetrySnap = await manager.snapshot(for: retryBookUrl)
        let pausedRetrySnap = try XCTUnwrap(rawPausedRetrySnap)
        XCTAssertEqual(pausedRetrySnap.state, .paused)
        XCTAssertEqual(Set(pausedRetrySnap.failedChapters.keys), [1, 2])
        XCTAssertEqual(pausedRetrySnap.completedCount, 1)

        retryShouldFail.withLock { $0 = false }
        retryAllowProceed.withLock { $0 = true }
        await manager.retryFailed(bookUrl: retryBookUrl)
        await manager.waitUntilSettled(bookUrl: retryBookUrl)

        let rawFinalRetrySnap = await manager.snapshot(for: retryBookUrl)
        let finalRetrySnap = try XCTUnwrap(rawFinalRetrySnap)
        XCTAssertEqual(finalRetrySnap.state, .completed)
        XCTAssertEqual(finalRetrySnap.completedCount, 10)
        XCTAssertEqual(finalRetrySnap.failedCount, 0)
        let retryDownloaded = await cache.downloadedIndices(bookUrl: retryBookUrl)
        XCTAssertEqual(retryDownloaded, Set(0..<10), "retryFailed 必须完整保留并下载暂停前剩余的 3..<10 章")

        // 场景 B：暂停状态下调用 healFailedChapters，仅失败章走备用源并累加 healedCount，其余剩余章继续走主源
        let healBookUrl = "https://example.com/books/heal-while-paused"
        let healChapters = makeChapters(bookUrl: healBookUrl, count: 10)
        let healReachedCh3 = LockedBox(false)
        let healAllowProceed = LockedBox(false)
        let primaryFetched = LockedBox<[Int]>([])
        let fallbackFetched = LockedBox<[Int]>([])
        let savedCallbacks = LockedBox<Set<Int>>([])

        await manager.startDownload(
            bookUrl: healBookUrl,
            bookTitle: "暂停治愈保队列测试",
            chapters: healChapters,
            scope: .wholeBook,
            maxConcurrency: 1,
            onChapterSaved: { _, ch, _ in
                savedCallbacks.withLock { _ = $0.insert(ch.index) }
            }
        ) { chapter in
            primaryFetched.withLock { $0.append(chapter.index) }
            if chapter.index == 1 || chapter.index == 2 {
                throw NSError(domain: "Primary", code: 502, userInfo: [NSLocalizedDescriptionKey: "主源 502"])
            }
            if chapter.index == 3 {
                healReachedCh3.withLock { $0 = true }
                while !healAllowProceed.withLock({ $0 }) {
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
            }
            return "PRIMARY-\(chapter.index)"
        }

        let healWaitDeadline = Date().addingTimeInterval(3.0)
        while Date() < healWaitDeadline {
            let snap = await manager.snapshot(for: healBookUrl)
            if snap?.failedCount == 2 && healReachedCh3.withLock({ $0 }) { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await manager.pause(bookUrl: healBookUrl)
        let rawPausedHealSnap = await manager.snapshot(for: healBookUrl)
        let pausedHealSnap = try XCTUnwrap(rawPausedHealSnap)
        XCTAssertEqual(pausedHealSnap.state, .paused)
        XCTAssertEqual(Set(pausedHealSnap.failedChapters.keys), [1, 2])

        healAllowProceed.withLock { $0 = true }
        let healStartSnap = await manager.healFailedChapters(bookUrl: healBookUrl) { chapter in
            fallbackFetched.withLock { $0.append(chapter.index) }
            return "FALLBACK-\(chapter.index)"
        }
        XCTAssertEqual(healStartSnap?.state, .running)
        await manager.waitUntilSettled(bookUrl: healBookUrl)

        let rawFinalHealSnap = await manager.snapshot(for: healBookUrl)
        let finalHealSnap = try XCTUnwrap(rawFinalHealSnap)
        XCTAssertEqual(finalHealSnap.state, .completed)
        XCTAssertEqual(finalHealSnap.completedCount, 10)
        XCTAssertEqual(finalHealSnap.failedCount, 0)
        XCTAssertEqual(finalHealSnap.healedCount, 2, "仅备用源治愈的 2 章应计入 healedCount，剩余主源章节不得误计")
        XCTAssertEqual(Set(fallbackFetched.withLock { $0 }), [1, 2], "fallbackFetcher 仅应用于失败章节")
        XCTAssertEqual(savedCallbacks.withLock { $0 }, Set(0..<10))

        for idx in [1, 2] {
            let text = await cache.readChapter(bookUrl: healBookUrl, chapterIndex: idx)
            XCTAssertEqual(text, "FALLBACK-\(idx)")
        }
        for idx in [0, 3, 4, 5, 6, 7, 8, 9] {
            let text = await cache.readChapter(bookUrl: healBookUrl, chapterIndex: idx)
            XCTAssertEqual(text, "PRIMARY-\(idx)", "剩余未下载章节 \(idx) 应保留并继续通过主源下载")
        }
    }

    // MARK: - 6. Cancel Clears FailedChapters & Duplicate Chapter Indices Are Deduplicated

    func testCancelClearsFailedChaptersAndDuplicateChapterIndicesAreDeduplicated() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads", isDirectory: true),
            tempCacheRoot: dir.appendingPathComponent("TempCache", isDirectory: true)
        )
        let manager = PureReadDownloadManager(cacheStore: cache)

        // 1. 脏目录包含重复 index（含重复正文章与同 index 卷标），应按 index 保序去重，绝不重复计数 totalTargetCount
        let dupBookUrl = "https://example.com/books/dirty-toc"
        let dirtyChapters: [PureReadChapter] = [
            PureReadChapter(bookUrl: dupBookUrl, url: "\(dupBookUrl)/v0", title: "第一卷", index: 0, isVolume: true),
            PureReadChapter(bookUrl: dupBookUrl, url: "\(dupBookUrl)/c0", title: "第1章", index: 0, isVolume: false),
            PureReadChapter(bookUrl: dupBookUrl, url: "\(dupBookUrl)/c1-a", title: "第2章", index: 1, isVolume: false),
            PureReadChapter(bookUrl: dupBookUrl, url: "\(dupBookUrl)/c1-dup", title: "第2章(重复)", index: 1, isVolume: false),
            PureReadChapter(bookUrl: dupBookUrl, url: "\(dupBookUrl)/c2-a", title: "第3章", index: 2, isVolume: false),
            PureReadChapter(bookUrl: dupBookUrl, url: "\(dupBookUrl)/c2-dup", title: "第3章(重复)", index: 2, isVolume: false),
            PureReadChapter(bookUrl: dupBookUrl, url: "\(dupBookUrl)/c3", title: "第4章", index: 3, isVolume: false)
        ]

        let selected = PureReadDownloadManager.selectTargetChapters(chapters: dirtyChapters, scope: .wholeBook)
        XCTAssertEqual(selected.map(\.index), [0, 1, 2, 3])

        let fetchedIndices = LockedBox<[Int]>([])
        await manager.startDownload(
            bookUrl: dupBookUrl,
            bookTitle: "脏目录去重测试",
            chapters: dirtyChapters,
            scope: .wholeBook,
            maxConcurrency: 2
        ) { chapter in
            fetchedIndices.withLock { $0.append(chapter.index) }
            return "正文-\(chapter.title)"
        }
        await manager.waitUntilSettled(bookUrl: dupBookUrl)

        let rawDupSnap = await manager.snapshot(for: dupBookUrl)
        let dupSnap = try XCTUnwrap(rawDupSnap)
        XCTAssertEqual(dupSnap.state, .completed)
        XCTAssertEqual(dupSnap.totalTargetCount, 4)
        XCTAssertEqual(dupSnap.completedCount, 4)
        XCTAssertEqual(fetchedIndices.withLock { $0 }.count, 4)
        XCTAssertEqual(Set(fetchedIndices.withLock { $0 }), [0, 1, 2, 3])
        let ch1Text = await cache.readChapter(bookUrl: dupBookUrl, chapterIndex: 1)
        XCTAssertEqual(ch1Text, "正文-第2章")

        // 2. cancel 后必须清空 failedChapters，防止已取消任务被误触发 healFailedChapters 或 retryFailed
        let cancelBookUrl = "https://example.com/books/cancel-clears-failures"
        let cancelChapters = makeChapters(bookUrl: cancelBookUrl, count: 6)
        let reachedCh2 = LockedBox(false)
        let primaryCallCountAfterCancel = LockedBox(0)
        let isCancelledPhase = LockedBox(false)

        await manager.startDownload(
            bookUrl: cancelBookUrl,
            bookTitle: "取消清残留测试",
            chapters: cancelChapters,
            scope: .wholeBook,
            maxConcurrency: 1
        ) { chapter in
            if isCancelledPhase.withLock({ $0 }) {
                primaryCallCountAfterCancel.withLock { $0 += 1 }
            }
            if chapter.index == 0 || chapter.index == 1 {
                throw NSError(domain: "Primary", code: 500, userInfo: [NSLocalizedDescriptionKey: "主源 500 错误"])
            }
            if chapter.index == 2 {
                reachedCh2.withLock { $0 = true }
                while true {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            return "正文-\(chapter.index)"
        }

        let waitDeadline = Date().addingTimeInterval(3.0)
        while Date() < waitDeadline {
            let snap = await manager.snapshot(for: cancelBookUrl)
            if snap?.failedCount == 2 && reachedCh2.withLock({ $0 }) { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        await manager.cancel(bookUrl: cancelBookUrl)
        isCancelledPhase.withLock { $0 = true }

        let rawCancelledSnap = await manager.snapshot(for: cancelBookUrl)
        let cancelledSnap = try XCTUnwrap(rawCancelledSnap)
        XCTAssertEqual(cancelledSnap.state, .cancelled)
        XCTAssertTrue(cancelledSnap.failedChapters.isEmpty, "cancel 后必须清空 failedChapters")
        XCTAssertEqual(cancelledSnap.failedCount, 0)

        let fallbackCalled = LockedBox(false)
        let healAttempt = await manager.healFailedChapters(bookUrl: cancelBookUrl) { _ in
            fallbackCalled.withLock { $0 = true }
            return "should-not-run"
        }
        XCTAssertNil(healAttempt, "已取消任务不得被 healFailedChapters 重新唤醒")
        XCTAssertFalse(fallbackCalled.withLock { $0 })

        await manager.retryFailed(bookUrl: cancelBookUrl)
        try await Task.sleep(nanoseconds: 25_000_000)
        let rawStillCancelled = await manager.snapshot(for: cancelBookUrl)
        let stillCancelled = try XCTUnwrap(rawStillCancelled)
        XCTAssertEqual(stillCancelled.state, .cancelled)
        XCTAssertEqual(primaryCallCountAfterCancel.withLock { $0 }, 0)
    }

    // MARK: - 7. Single-Book Temporary Cache Removal & Custom Temp Limit Isolation

    func testRemoveTemporaryCacheForSingleBookFreesOnlyTempCache() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 模拟全局 UserDefaults 配置了 512 MB，但显式传入 1 MB 上限的测试实例不得被 UserDefaults 覆盖
        let defaultsKey = "pureread.cacheLimitMB"
        let previousLimit = UserDefaults.standard.object(forKey: defaultsKey)
        UserDefaults.standard.set(512, forKey: defaultsKey)
        defer {
            if let previousLimit {
                UserDefaults.standard.set(previousLimit, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }

        let cache = PureReadChapterCacheStore(
            downloadsRoot: dir.appendingPathComponent("Downloads", isDirectory: true),
            tempCacheRoot: dir.appendingPathComponent("TempCache", isDirectory: true),
            maxTempCacheBytes: 1 * 1024 * 1024
        )

        let bookA = "https://example.com/books/temp-clear-A"
        let bookB = "https://example.com/books/temp-clear-B-only"
        let bookC = "https://example.com/books/temp-clear-C"

        let permBody = "永久下载正文内容"
        let tempBodyA = String(repeating: "A临时缓存", count: 40)
        let tempBodyB = String(repeating: "B纯临时缓存", count: 60)
        let tempBodyC = String(repeating: "C临时缓存", count: 30)

        try await cache.savePermanentDownload(bookUrl: bookA, chapterIndex: 0, content: permBody)
        try await cache.savePermanentDownload(bookUrl: bookA, chapterIndex: 1, content: permBody)
        try await cache.saveTemporaryCache(bookUrl: bookA, chapterIndex: 10, content: tempBodyA)
        try await cache.saveTemporaryCache(bookUrl: bookA, chapterIndex: 11, content: tempBodyA)

        try await cache.saveTemporaryCache(bookUrl: bookB, chapterIndex: 0, content: tempBodyB)
        try await cache.saveTemporaryCache(bookUrl: bookB, chapterIndex: 1, content: tempBodyB)
        try await cache.saveTemporaryCache(bookUrl: bookB, chapterIndex: 2, content: tempBodyB)

        try await cache.saveTemporaryCache(bookUrl: bookC, chapterIndex: 0, content: tempBodyC)

        // 1. 清理纯临时缓存书籍 B
        let expectedFreedB = Int64(tempBodyB.utf8.count * 3)
        let freedB = await cache.removeTemporaryCache(bookUrl: bookB)
        XCTAssertEqual(freedB, expectedFreedB)
        let bookBCh0 = await cache.readChapter(bookUrl: bookB, chapterIndex: 0)
        XCTAssertNil(bookBCh0)
        let freedBAgain = await cache.removeTemporaryCache(bookUrl: bookB)
        XCTAssertEqual(freedBAgain, 0)

        // 2. 清理同时拥有永久下载和临时缓存的书籍 A：仅清除临时缓存，永久章节与书籍 C 均完好无损
        let expectedFreedA = Int64(tempBodyA.utf8.count * 2)
        let freedA = await cache.removeTemporaryCache(bookUrl: bookA)
        XCTAssertEqual(freedA, expectedFreedA)

        let aPerm0 = await cache.readChapter(bookUrl: bookA, chapterIndex: 0)
        let aPerm1 = await cache.readChapter(bookUrl: bookA, chapterIndex: 1)
        let aTemp10 = await cache.readChapter(bookUrl: bookA, chapterIndex: 10)
        let cTemp0 = await cache.readChapter(bookUrl: bookC, chapterIndex: 0)
        XCTAssertEqual(aPerm0, permBody)
        XCTAssertEqual(aPerm1, permBody)
        XCTAssertNil(aTemp10)
        XCTAssertEqual(cTemp0, tempBodyC)

        // 校验单趟扫描 bookStorageBreakdown 准确性
        let breakdown = await cache.bookStorageBreakdown(knownBookUrls: [bookA, bookB, bookC])
        XCTAssertEqual(breakdown.count, 2)
        let usageA = try XCTUnwrap(breakdown.first(where: { $0.bookUrl == bookA }))
        XCTAssertEqual(usageA.downloadedChapterCount, 2)
        XCTAssertEqual(usageA.permanentBytes, Int64(permBody.utf8.count * 2))
        XCTAssertEqual(usageA.tempBytes, 0)
        let usageC = try XCTUnwrap(breakdown.first(where: { $0.bookUrl == bookC }))
        XCTAssertEqual(usageC.downloadedChapterCount, 0)
        XCTAssertEqual(usageC.tempBytes, Int64(tempBodyC.utf8.count))

        // 3. 校验显式自定义 1 MB 限额生效（不受 UserDefaults 512 MB 覆盖），超限时触发淘汰
        let bigChunk = String(repeating: "X", count: 420 * 1024)
        for idx in 0..<3 {
            try await cache.saveTemporaryCache(bookUrl: bookC, chapterIndex: 100 + idx, content: bigChunk)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let sizes = await cache.storageSizes()
        XCTAssertLessThanOrEqual(
            sizes.tempCacheBytes,
            1 * 1024 * 1024,
            "显式自定义 maxTempCacheBytes 应独立生效并触发 LRU 淘汰，实际=\(sizes.tempCacheBytes)"
        )
    }
}
