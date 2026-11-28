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

    func testSSEDeltaExtractionAndWikipediaCitationParsing() {
        let sseLine = #"data: {"choices":[{"delta":{"content":"青山行记"}}]}"#
        XCTAssertEqual(PureReadAIService.extractSSEDelta(from: sseLine), "青山行记")
        XCTAssertNil(PureReadAIService.extractSSEDelta(from: "data: [DONE]"))
        XCTAssertNil(PureReadAIService.extractSSEDelta(from: ": keepalive"))

        let wikiJSON = """
        {
          "query": {
            "search": [
              {
                "title": "云川古道",
                "snippet": "<span class=\\"searchmatch\\">云川古道</span>绵延百里，&quot;石桥听雨&quot;一景最为闻名。"
              }
            ]
          }
        }
        """.data(using: .utf8)!
        let citations = PureReadWebSearchService.parseWikipediaSearchResponse(wikiJSON)
        XCTAssertEqual(citations.count, 1)
        XCTAssertEqual(citations.first?.title, "云川古道")
        XCTAssertFalse(citations.first?.snippet.contains("<span") ?? true)
        XCTAssertTrue(citations.first?.snippet.contains("\"石桥听雨\"") ?? false)
        XCTAssertTrue(citations.first?.url.hasPrefix("https://zh.wikipedia.org/wiki/") ?? false)
    }

    func testBackgroundWikiExtractionAndIncrementalMerge() {
        let batch1JSON = """
        ```json
        {
          "digests": [
            {"chapterIndex": 0, "chapterTitle": "第一章 山门初行", "summary": "林远离开青山小镇，踏上远游之路。"}
          ],
          "characters": [
            {
              "name": "林远",
              "aliases": ["阿远"],
              "roleTitle": "游历书生",
              "faction": "青山社",
              "summary": "性格沉稳的年轻旅人。",
              "chapterIndices": [0],
              "relations": [{"targetName": "沈墨", "label": "同行好友"}]
            }
          ]
        }
        ```
        """
        let batch2JSON = """
        {
          "digests": [
            {"chapterIndex": 2, "chapterTitle": "第三章 云川夜谈", "summary": "抵达云川城后结识掌柜与画师。"}
          ],
          "characters": [
            {
              "name": "林远",
              "aliases": ["青衫客"],
              "roleTitle": "云川客卿",
              "faction": "青山社",
              "summary": "在云川城中协助整理古籍图录。",
              "chapterIndices": [2],
              "relations": [{"targetName": "苏晴", "label": "旧识"}]
            }
          ]
        }
        """

        let p1 = PureReadAIJobManager.parseExtractionJSON(batch1JSON, chapterIndices: [0])
        let p2 = PureReadAIJobManager.parseExtractionJSON(batch2JSON, chapterIndices: [2])

        var wiki = PureReadBookWiki(bookUrl: "book://sample-journey")
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: p1)
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: p2)

        XCTAssertEqual(wiki.digests.count, 2)
        XCTAssertEqual(wiki.characters.count, 1)
        let hero = try! XCTUnwrap(wiki.characters.first)
        XCTAssertEqual(hero.name, "林远")
        XCTAssertEqual(hero.roleTitle, "云川客卿")
        XCTAssertEqual(hero.aliases, ["阿远", "青衫客"])
        XCTAssertEqual(hero.firstSeenChapterIndex, 0)
        XCTAssertEqual(hero.appearanceChapterIndices, [0, 2])
        XCTAssertEqual(hero.relations.count, 2)

        // 验证同关联对象关系去重（避免出现「沈墨 · 同行好友」「沈墨 · 挚友合伙」重复堆叠）与老版本 Wiki 向后兼容解码
        let dupBatchJSON = """
        {
          "digests": [],
          "characters": [
            {
              "name": "林远",
              "relations": [
                {"targetName": "沈墨", "label": "挚友与搭档"},
                {"targetName": "林远", "label": "自己"}
              ]
            }
          ]
        }
        """
        let p3 = PureReadAIJobManager.parseExtractionJSON(dupBatchJSON, chapterIndices: [3])
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: p3)
        let mergedHero = try! XCTUnwrap(wiki.characters.first)
        XCTAssertEqual(mergedHero.relations.count, 2)
        XCTAssertEqual(mergedHero.relations.first(where: { $0.targetName == "沈墨" })?.label, "挚友与搭档")

        let legacyWikiJSON = #"{"bookUrl":"book://legacy","analyzedChapterIndices":[0],"characters":[],"digests":[],"updatedAt":0}"#
        let decodedLegacy = try! JSONDecoder().decode(PureReadBookWiki.self, from: Data(legacyWikiJSON.utf8))
        XCTAssertEqual(decodedLegacy.bookUrl, "book://legacy")
        XCTAssertEqual(decodedLegacy.overallRecap, "")
        XCTAssertNil(decodedLegacy.overallRecapChapterIndex)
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

        // 2. 畸形 JSON 必须抛错，避免后台分析静默跳过章节
        XCTAssertThrowsError(try PureReadAIJobManager.parseExtractionJSONStrict("抱歉，我无法完成该请求", chapterIndices: [0, 1]))
        XCTAssertThrowsError(try PureReadAIJobManager.parseExtractionJSONStrict(#"{"unrelated": true}"#, chapterIndices: [0]))

        // 3. HTTP 错误友好中文提示
        XCTAssertTrue(PureReadAIError.httpError(401, "invalid").localizedDescription.contains("API Key"))
        XCTAssertTrue(PureReadAIError.httpError(429, "limit").localizedDescription.contains("429"))

        // 4. 后台分析预算比例停跑护栏
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadAIBudget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removeObject(forKey: "pureread.aiDailyTokenLimit")
            UserDefaults.standard.removeObject(forKey: "pureread.aiBgStopPercent")
        }

        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("budget.sqlite"))
        let ai = PureReadAIService(kvStore: stack.kv)
        try await ai.saveAPIKey("sk-test-budget-key")
        await ai.recordUsage(PureReadAIUsageRecord(
            model: "deepseek-chat",
            taskKind: "后台全书增量分析",
            promptTokens: 600,
            completionTokens: 250,
            latencyMs: 300,
            succeeded: true
        ))
        UserDefaults.standard.set(1000, forKey: "pureread.aiDailyTokenLimit")
        UserDefaults.standard.set(80, forKey: "pureread.aiBgStopPercent")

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
