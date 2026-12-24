import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadFoundation
@testable import PureReadLibrary
@testable import PureReadStorage

final class PureReadAITests: XCTestCase {
    func testUsageLedgerAggregation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadAITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("ai.sqlite"))
        let ai = PureReadAIService(kvStore: stack.kv)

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
        XCTAssertTrue((78...84).contains(snap.heatmapDays.count))
        if let firstDay = snap.heatmapDays.first {
            XCTAssertEqual(cal.component(.weekday, from: firstDay.date), 2, "热力图首日必须从周一开始对齐")
        }
        XCTAssertEqual(snap.topBooks.first?.bookTitle, "史记")
        XCTAssertEqual(snap.wordsPerMinute, 300)
    }

    func testHeatmapAlignsMondayForMidweekDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let wednesday = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))!
        let snap = PureReadReadingStatsStore.computeSnapshot(sessions: [], asOf: wednesday, calendar: cal)
        XCTAssertEqual(snap.heatmapDays.count, 11 * 7 + 3)
        XCTAssertEqual(cal.component(.weekday, from: snap.heatmapDays.first!.date), 2)
        XCTAssertEqual(snap.heatmapDays.last?.dayKey, "2026-11-25")
    }

    func testSSEDeltaExtraction() {
        let sseLine = #"data: {"choices":[{"delta":{"content":"青山行记"}}]}"#
        XCTAssertEqual(PureReadAIService.extractSSEDelta(from: sseLine), "青山行记")
        XCTAssertNil(PureReadAIService.extractSSEDelta(from: "data: [DONE]"))
        XCTAssertNil(PureReadAIService.extractSSEDelta(from: ": keepalive"))

    }

    func testReasoningSSEExtractionStrictJSONAndBackgroundBudgetGuard() async throws {
        // 1. reasoning_content 与 content 分离解析
        let reasoningLine = #"data: {"choices":[{"delta":{"reasoning_content":"先梳理时间线"}}]}"#
        let parts1 = PureReadAIService.extractSSEDeltaParts(from: reasoningLine)
        XCTAssertEqual(parts1.reasoning, "先梳理时间线")
        XCTAssertNil(parts1.content)

        let contentLine = #"data: {"choices":[{"delta":{"content":"林远抵达云川。"}}]}"#
        let parts2 = PureReadAIService.extractSSEDeltaParts(from: contentLine)
        XCTAssertNil(parts2.reasoning)
        XCTAssertEqual(parts2.content, "林远抵达云川。")

        // 3. HTTP 错误友好中文提示
        XCTAssertTrue(PureReadAIError.httpError(401, "invalid").localizedDescription.contains("API Key"))
        XCTAssertTrue(PureReadAIError.httpError(429, "limit").localizedDescription.contains("429"))

        // 4. 后台分析预算比例停跑护栏（每测试独立 UserDefaults suite + 独立内存 Keychain，杜绝并行竞态）
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadAIBudget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suiteName = "pureread.test.budget.\(UUID().uuidString)"
        let testDefaults = UserDefaults(suiteName: suiteName)!
        let testKeychain = PureReadKeychainStore(service: suiteName, useMemoryOnly: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            testDefaults.removePersistentDomain(forName: suiteName)
        }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("budget.sqlite"))
        let ai = PureReadAIService(
            kvStore: stack.kv,
            keychainStore: testKeychain,
            userDefaultsSuiteName: suiteName
        )
        try await ai.saveAPIKey("sk-test-budget-key")
        await ai.recordUsage(PureReadAIUsageRecord(
            model: "deepseek-chat",
            taskKind: "后台全书增量分析",
            promptTokens: 600,
            completionTokens: 250,
            latencyMs: 300,
            succeeded: true
        ))
        testDefaults.set(1000, forKey: "pureread.aiDailyTokenLimit")
        testDefaults.set(80, forKey: "pureread.aiBgStopPercent")

        do {
            _ = try await ai.sendRawMessages(
                system: "sys",
                user: "user",
                taskKind: "后台全书增量分析",
                isBackground: true
            )
            XCTFail("超出后台停跑阈值 80%（850/800）时应触发预算熔断")
        } catch let err as PureReadAIError {
            if case .budgetExceeded(let msg) = err {
                XCTAssertTrue(msg.contains("后台分析限额"))
            } else {
                XCTFail("期望 budgetExceeded，实际收到 \(err)")
            }
        }
    }
}
