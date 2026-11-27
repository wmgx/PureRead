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

    func testSSEDeltaExtractionAndWikipediaCitationParsing() {
        let sseLine = #"data: {"choices":[{"delta":{"content":"汉高祖刘邦"}}]}"#
        XCTAssertEqual(PureReadAIService.extractSSEDelta(from: sseLine), "汉高祖刘邦")
        XCTAssertNil(PureReadAIService.extractSSEDelta(from: "data: [DONE]"))
        XCTAssertNil(PureReadAIService.extractSSEDelta(from: ": keepalive"))

        let wikiJSON = """
        {
          "query": {
            "search": [
              {
                "title": "鸿门宴",
                "snippet": "<span class=\\"searchmatch\\">鸿门宴</span>发生于秦末楚汉之际，&quot;项庄舞剑&quot;典出于此。"
              }
            ]
          }
        }
        """.data(using: .utf8)!
        let citations = PureReadWebSearchService.parseWikipediaSearchResponse(wikiJSON)
        XCTAssertEqual(citations.count, 1)
        XCTAssertEqual(citations.first?.title, "鸿门宴")
        XCTAssertFalse(citations.first?.snippet.contains("<span") ?? true)
        XCTAssertTrue(citations.first?.snippet.contains("\"项庄舞剑\"") ?? false)
        XCTAssertTrue(citations.first?.url.hasPrefix("https://zh.wikipedia.org/wiki/") ?? false)
    }

    func testBackgroundWikiExtractionAndIncrementalMerge() {
        let batch1JSON = """
        ```json
        {
          "digests": [
            {"chapterIndex": 0, "chapterTitle": "第一章 沛县起兵", "summary": "刘邦于沛县聚众起事。"}
          ],
          "characters": [
            {
              "name": "刘邦",
              "aliases": ["刘季"],
              "roleTitle": "沛公",
              "faction": "汉营",
              "summary": "起兵反秦的沛县首领。",
              "chapterIndices": [0],
              "relations": [{"targetName": "萧何", "label": "股肱之臣"}]
            }
          ]
        }
        ```
        """
        let batch2JSON = """
        {
          "digests": [
            {"chapterIndex": 2, "chapterTitle": "第三章 约法三章", "summary": "入关中后与百姓约法三章。"}
          ],
          "characters": [
            {
              "name": "刘邦",
              "aliases": ["汉王"],
              "roleTitle": "汉王",
              "faction": "汉营",
              "summary": "率军先入关中，深得民心。",
              "chapterIndices": [2],
              "relations": [{"targetName": "张良", "label": "谋主"}]
            }
          ]
        }
        """

        let p1 = PureReadAIJobManager.parseExtractionJSON(batch1JSON, chapterIndices: [0])
        let p2 = PureReadAIJobManager.parseExtractionJSON(batch2JSON, chapterIndices: [2])

        var wiki = PureReadBookWiki(bookUrl: "book://han")
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: p1)
        wiki = PureReadAIJobManager.merge(wiki: wiki, with: p2)

        XCTAssertEqual(wiki.digests.count, 2)
        XCTAssertEqual(wiki.characters.count, 1)
        let liu = try! XCTUnwrap(wiki.characters.first)
        XCTAssertEqual(liu.name, "刘邦")
        XCTAssertEqual(liu.roleTitle, "汉王")
        XCTAssertEqual(liu.aliases, ["刘季", "汉王"])
        XCTAssertEqual(liu.firstSeenChapterIndex, 0)
        XCTAssertEqual(liu.appearanceChapterIndices, [0, 2])
        XCTAssertEqual(liu.relations.count, 2)
    }
}
