import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadLibrary
@testable import PureReadStorage

final class PureReadAITests: XCTestCase {
    func testAntiSpoilerPromptAndUsageLedgerAggregation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadAITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("ai.sqlite"))
        let ai = PureReadAIService(kvStore: stack.kv)

        let prompt = PureReadAIService.buildPrompt(
            bookTitle: "大汉风云",
            chapterTitle: "第十二章",
            chapterIndex: 11,
            chapterText: "长乐宫灯火通明，群臣议事。",
            task: .characters
        )
        XCTAssertTrue(prompt.system.contains("防剧透"))
        XCTAssertTrue(prompt.system.contains("第 12 章"))
        XCTAssertTrue(prompt.user.contains("人物"))

        await ai.recordUsage(PureReadAIUsageRecord(
            model: "deepseek-chat",
            taskKind: "本章摘要",
            promptTokens: 800,
            completionTokens: 200,
            latencyMs: 1200,
            succeeded: true
        ))
        await ai.recordUsage(PureReadAIUsageRecord(
            model: "deepseek-chat",
            taskKind: "人物关系",
            promptTokens: 600,
            completionTokens: 300,
            latencyMs: 800,
            succeeded: true
        ))

        let records = await ai.loadUsageRecords()
        let summary = PureReadAIService.summarize(records: records)
        XCTAssertEqual(summary.totalRequests, 2)
        XCTAssertEqual(summary.totalTokens, 1900)
        XCTAssertEqual(summary.averageLatencyMs, 1000)
    }

    func testReadingStats25ComputesStreakHeatmapAndLeaderboard() async throws {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: now)!

        let sessions = [
            PureReadReadingSession(bookUrl: "b1", bookTitle: "史记", startedAt: twoDaysAgo, durationSeconds: 900, wordsRead: 4500),
            PureReadReadingSession(bookUrl: "b1", bookTitle: "史记", startedAt: yesterday, durationSeconds: 1800, wordsRead: 9000),
            PureReadReadingSession(bookUrl: "b2", bookTitle: "汉书", startedAt: now, durationSeconds: 1200, wordsRead: 6000)
        ]

        let snap = PureReadReadingStatsStore.computeSnapshot(sessions: sessions, asOf: now, calendar: cal)
        XCTAssertEqual(snap.totalSeconds, 3900)
        XCTAssertEqual(snap.todaySeconds, 1200)
        XCTAssertEqual(snap.currentStreakDays, 3)
        XCTAssertEqual(snap.longestStreakDays, 3)
        XCTAssertEqual(snap.heatmapDays.count, 84)
        XCTAssertEqual(snap.topBooks.first?.bookTitle, "史记")
        XCTAssertEqual(snap.wordsPerMinute, 300)
    }
}
