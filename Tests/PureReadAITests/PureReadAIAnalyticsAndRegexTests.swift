import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadFoundation
@testable import PureReadStorage

final class PureReadAIAnalyticsAndRegexTests: XCTestCase {
    private func makeTempStack(prefix: String) throws -> (dir: URL, stack: PureReadStorageStack) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("ai.sqlite"))
        return (dir, stack)
    }

    func testCompanionToolCallsReplayParallelBatchThenStreamWithoutTools() async throws {
        let (dir, stack) = try makeTempStack(prefix: "PureReadCompanionToolLoop")
        let host = "mock-\(UUID().uuidString.lowercased()).pureread.local"
        defer {
            MockAIURLProtocol.removeHandler(forHost: host)
            try? FileManager.default.removeItem(at: dir)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAIURLProtocol.self]
        let ai = PureReadAIService(
            kvStore: stack.kv, session: URLSession(configuration: config),
            keychainStore: PureReadKeychainStore(service: host, useMemoryOnly: true)
        )
        try await ai.saveConfig(.init(baseURL: "https://\(host)/v1"))
        try await ai.saveAPIKey("sk-mock-key")
        MockAIURLProtocol.setHandler(forHost: host) { request in
            let data = try XCTUnwrap(request.httpBody ?? Self.readStreamBody(request.httpBodyStream))
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
            let replies = messages.filter { $0["role"] as? String == "tool" }
            let isRecap = messages.first?["content"] as? String == "回顾"
            for (index, reply) in replies.enumerated() {
                XCTAssertEqual(reply["tool_call_id"] as? String, "c\(index)")
                XCTAssertTrue((reply["content"] as? String)?.contains("已读原文") ?? false)
            }
            XCTAssertEqual(payload["stream"] as? Bool, true)
            let body: String
            if payload["tools"] == nil {
                XCTAssertNil(payload["tool_choice"])
                XCTAssertNil(payload["parallel_tool_calls"])
                XCTAssertEqual(replies.count, isRecap ? 0 : 2)
                body = """
                data: {"choices":[{"delta":{"content":"流式答案[^^1][^2][^3]\\n【引"}}]}

                data: {"choices":[{"delta":{"content":"用】\\n[^^1] 第一章｜已读原文\\n[^2] 第一章｜不存在\\n[^3] 第一章｜“首轮信息”"}}]}

                data: [DONE]

                """
            } else {
                XCTAssertTrue(replies.isEmpty)
                XCTAssertEqual(payload["parallel_tool_calls"] as? Bool, true)
                XCTAssertEqual((payload["tools"] as? [[String: Any]])?.count, 6)
                body = #"""
                data: {"choices":[{"delta":{"content":"查找中"}}]}

                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c0","function":{"name":"read_passage","arguments":"{\"chapter_index\":0,\"offset\":0}"}},{"index":1,"id":"c1","function":{"name":"search_text","arguments":"{\"query\":\"已读\"}"}}]},"finish_reason":"tool_calls"}]}

                data: [DONE]

                """#
            }
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"]
            ))
            return (response, Data(body.utf8))
        }
        let source = PureReadChapterSource(bookTitle: "测试", chapterTitles: ["第一章"]) { _ in "已读原文" }
        let tools = PureReadCompanionTools(
            source: source, anchor: .init(chapterIndex: 0, charOffset: 4),
            currentChapterText: nil, insights: []
        )
        let stream = try await ai.streamCustomMessages(
            system: "查书", user: "查第一章。首轮信息", taskKind: "测试", companionTools: tools,
            initialEvidence: [.init(chapterIndex: 0, chapterTitle: "第一章", text: "首轮信息")]
        )
        var result = ""
        for try await chunk in stream { result += chunk }
        let answer = PureReadCitedAnswer.parse(result)
        XCTAssertEqual(answer.body, "流式答案¹³")
        XCTAssertEqual(answer.citations.map(\.quote), ["已读原文", "首轮信息"])

        let recap = try await ai.streamCustomMessages(
            system: "回顾", user: "首轮信息", taskKind: "回顾",
            initialEvidence: [.init(chapterIndex: 0, chapterTitle: "第一章", text: "首轮信息")]
        )
        var recapResult = ""
        for try await chunk in recap { recapResult += chunk }
        XCTAssertEqual(PureReadCitedAnswer.parse(recapResult).citations.map(\.quote), ["首轮信息"])
    }

    // MARK: - 1. Empty State (0 Records)

    func testEmptyStateAnalyticsReturnsZeroedSnapshotWithoutNaN() async throws {
        let (dir, stack) = try makeTempStack(prefix: "PureReadAIEmpty")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ai = PureReadAIService(kvStore: stack.kv)
        let fixedNow = Date(timeIntervalSince1970: 1_764_374_400) // 2025-11-29 00:00:00 UTC

        for period in PureReadAIAnalyticsPeriod.allCases {
            let snap = await ai.loadAnalytics(period: period, now: fixedNow)
            XCTAssertEqual(snap.period, period)
            XCTAssertEqual(snap.totalRequests, 0)
            XCTAssertEqual(snap.succeededRequests, 0)
            XCTAssertEqual(snap.totalPromptTokens, 0)
            XCTAssertEqual(snap.totalCompletionTokens, 0)
            XCTAssertEqual(snap.totalCachedTokens, 0)
            XCTAssertEqual(snap.totalTokens, 0)
            XCTAssertEqual(snap.averageLatencyMs, 0)
            XCTAssertEqual(snap.todayTokens, 0)
            XCTAssertEqual(snap.monthTokens, 0)
            XCTAssertEqual(snap.successRate, 0)
            XCTAssertFalse(snap.successRate.isNaN)
            XCTAssertEqual(snap.cacheHitRate, 0)
            XCTAssertFalse(snap.cacheHitRate.isNaN)
            XCTAssertNil(snap.estimatedCostYuan)
            XCTAssertNil(snap.estimatedCacheSavingsYuan)
            XCTAssertTrue(snap.topBooks.isEmpty)
            XCTAssertTrue(snap.byFeature.isEmpty)
            XCTAssertTrue(snap.byModel.isEmpty)

            switch period {
            case .week:
                XCTAssertEqual(snap.buckets.count, 7)
                XCTAssertEqual(snap.buckets.filter(\.isHighlight).count, 1)
            case .month:
                XCTAssertEqual(snap.buckets.count, 30)
                XCTAssertEqual(snap.buckets.filter(\.isHighlight).count, 1)
            case .year:
                XCTAssertEqual(snap.buckets.count, 12)
                XCTAssertEqual(snap.buckets.filter(\.isHighlight).count, 1)
            case .all:
                XCTAssertTrue(snap.buckets.isEmpty)
            }

            // Pricing configured on 0 records must still be finite 0 (no NaN)
            let priced = await ai.loadAnalytics(
                period: period,
                inputPricePerM: 2.0,
                outputPricePerM: 8.0,
                now: fixedNow
            )
            XCTAssertEqual(priced.estimatedCostYuan, 0)
            XCTAssertEqual(priced.estimatedCacheSavingsYuan, 0)

            let csv = snap.buildCSVReport()
            XCTAssertTrue(csv.contains("section,key,label"))
            XCTAssertTrue(csv.contains("summary,"))
            let text = snap.buildTextSummary()
            XCTAssertTrue(text.contains(period.rawValue))
        }
    }

    // MARK: - 2. Backward-Compatible Decoding of Legacy UsageRecord JSON

    func testLegacyUsageRecordDecodingDefaultsNewFields() throws {
        let legacyJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "timestamp": 1700000000,
          "model": "deepseek-chat",
          "taskKind": "本章摘要",
          "promptTokens": 1200,
          "completionTokens": 300,
          "latencyMs": 950,
          "succeeded": true
        }
        """
        let decoded = try JSONDecoder().decode(PureReadAIUsageRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        XCTAssertEqual(decoded.model, "deepseek-chat")
        XCTAssertEqual(decoded.taskKind, "本章摘要")
        XCTAssertEqual(decoded.promptTokens, 1200)
        XCTAssertEqual(decoded.completionTokens, 300)
        XCTAssertEqual(decoded.totalTokens, 1500)
        XCTAssertEqual(decoded.latencyMs, 950)
        XCTAssertTrue(decoded.succeeded)
        XCTAssertEqual(decoded.cachedTokens, 0)
        XCTAssertNil(decoded.bookUrl)
        XCTAssertNil(decoded.bookTitle)

        // Extended record round-trip
        let extended = PureReadAIUsageRecord(
            model: "gpt-4o-mini",
            taskKind: "段落精解",
            promptTokens: 2000,
            completionTokens: 400,
            latencyMs: 620,
            succeeded: true,
            cachedTokens: 800,
            bookUrl: "book://santi",
            bookTitle: "三体"
        )
        let encoded = try JSONEncoder().encode(extended)
        let roundTrip = try JSONDecoder().decode(PureReadAIUsageRecord.self, from: encoded)
        XCTAssertEqual(roundTrip, extended)
        XCTAssertEqual(roundTrip.cachedTokens, 800)
        XCTAssertEqual(roundTrip.bookUrl, "book://santi")
        XCTAssertEqual(roundTrip.bookTitle, "三体")
    }

    // MARK: - 3. Legacy KV Migration (Idempotent & Unbounded)

    func testLegacyKVMigrationMovesRecordsToSQLiteAndClearsBlob() async throws {
        let (dir, stack) = try makeTempStack(prefix: "PureReadAIMigration")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let legacyArrayJSON = """
        [
          {
            "id": "AAAAAAAA-1111-1111-1111-111111111111",
            "timestamp": \(now.timeIntervalSinceReferenceDate - 120),
            "model": "deepseek-chat",
            "taskKind": "本章摘要",
            "promptTokens": 1000,
            "completionTokens": 250,
            "latencyMs": 800,
            "succeeded": true
          },
          {
            "id": "BBBBBBBB-2222-2222-2222-222222222222",
            "timestamp": \(now.timeIntervalSinceReferenceDate - 60),
            "model": "gpt-4o",
            "taskKind": "人物关系",
            "promptTokens": 1800,
            "completionTokens": 450,
            "latencyMs": 1200,
            "succeeded": false
          }
        ]
        """
        try await stack.kv.writeValue(
            Data(legacyArrayJSON.utf8),
            forKey: "usage_ledger",
            namespace: "ai_companion"
        )

        let ai = PureReadAIService(kvStore: stack.kv)
        let records = await ai.loadUsageRecords()
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first?.model, "gpt-4o")
        XCTAssertEqual(records.last?.model, "deepseek-chat")
        XCTAssertEqual(records.first?.cachedTokens, 0)

        // Legacy KV blob must be cleared after successful migration
        let remainingBlob = try await stack.kv.readValue(forKey: "usage_ledger", namespace: "ai_companion")
        XCTAssertNil(remainingBlob)

        // Analytics must reflect migrated records
        let analytics = await ai.loadAnalytics(period: .all, now: now)
        XCTAssertEqual(analytics.totalRequests, 2)
        XCTAssertEqual(analytics.succeededRequests, 1)
        XCTAssertEqual(analytics.totalPromptTokens, 2800)
        XCTAssertEqual(analytics.totalCompletionTokens, 700)
        XCTAssertEqual(analytics.averageLatencyMs, 1000)

        // Idempotency check: re-seeding identical legacy blob on a new service must NOT duplicate rows
        try await stack.kv.writeValue(
            Data(legacyArrayJSON.utf8),
            forKey: "usage_ledger",
            namespace: "ai_companion"
        )
        let ai2 = PureReadAIService(kvStore: stack.kv)
        let afterSecondMigration = await ai2.loadUsageRecords()
        XCTAssertEqual(afterSecondMigration.count, 2)
    }

    // MARK: - 4. Prompt Cache Token Capture (OpenAI + DeepSeek + SSE + Book Context)

    func testPromptCacheTokenParsingAndRequestLedgerCapture() async throws {
        // Direct parser checks
        let openAIUsage: [String: Any] = [
            "prompt_tokens": 1500,
            "completion_tokens": 200,
            "prompt_tokens_details": ["cached_tokens": 900]
        ]
        XCTAssertEqual(PureReadAIService.parseCachedTokens(from: openAIUsage), 900)

        let deepSeekUsage: [String: Any] = [
            "prompt_tokens": 1200,
            "completion_tokens": 180,
            "prompt_cache_hit_tokens": 750,
            "prompt_cache_miss_tokens": 450
        ]
        XCTAssertEqual(PureReadAIService.parseCachedTokens(from: deepSeekUsage), 750)
        XCTAssertEqual(PureReadAIService.parseCachedTokens(from: nil), 0)

        let openAISSELine = #"data: {"choices":[],"usage":{"prompt_tokens":1500,"completion_tokens":200,"prompt_tokens_details":{"cached_tokens":900}}}"#
        let parsedOpenAI = try XCTUnwrap(PureReadAIService.extractSSEUsage(from: openAISSELine))
        XCTAssertEqual(parsedOpenAI.promptTokens, 1500)
        XCTAssertEqual(parsedOpenAI.completionTokens, 200)
        XCTAssertEqual(parsedOpenAI.cachedTokens, 900)

        let deepSeekSSELine = #"data: {"choices":[],"usage":{"prompt_tokens":1200,"completion_tokens":180,"prompt_cache_hit_tokens":750}}"#
        let parsedDeepSeek = try XCTUnwrap(PureReadAIService.extractSSEUsage(from: deepSeekSSELine))
        XCTAssertEqual(parsedDeepSeek.promptTokens, 1200)
        XCTAssertEqual(parsedDeepSeek.completionTokens, 180)
        XCTAssertEqual(parsedDeepSeek.cachedTokens, 750)

        // End-to-end URLProtocol test for sendRawMessages + streamRequest
        let (dir, stack) = try makeTempStack(prefix: "PureReadAICacheCapture")
        let mockHost = "mock-\(UUID().uuidString.lowercased()).pureread.local"
        let mockSuite = "pureread.test.\(mockHost)"
        let mockDefaults = UserDefaults(suiteName: mockSuite)
        defer {
            try? FileManager.default.removeItem(at: dir)
            MockAIURLProtocol.removeHandler(forHost: mockHost)
            mockDefaults?.removePersistentDomain(forName: mockSuite)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAIURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        let ai = PureReadAIService(
            kvStore: stack.kv,
            session: mockSession,
            keychainStore: PureReadKeychainStore(service: mockSuite, useMemoryOnly: true),
            userDefaultsSuiteName: mockSuite
        )
        try await ai.saveConfig(PureReadAIProviderConfig(
            baseURL: "https://\(mockHost)/v1",
            model: "deepseek-chat",
            fastModel: "deepseek-fast"
        ))
        try await ai.saveAPIKey("sk-mock-key")

        // 4a. Non-streaming OpenAI cached_tokens
        MockAIURLProtocol.setHandler(forHost: mockHost) { req in
            let body = """
            {
              "choices": [{"message": {"role": "assistant", "content": "结构化输出"}}],
              "usage": {
                "prompt_tokens": 1600,
                "completion_tokens": 240,
                "prompt_tokens_details": {"cached_tokens": 1000}
              }
            }
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(body.utf8))
        }

        let rawOut = try await ai.sendRawMessages(
            system: "sys",
            user: "usr",
            taskKind: "人物关系",
            bookUrl: "book://han-dynasty",
            bookTitle: "大汉风云"
        )
        XCTAssertEqual(rawOut, "结构化输出")

        // 4b. Streaming DeepSeek prompt_cache_hit_tokens
        MockAIURLProtocol.setHandler(forHost: mockHost) { req in
            let sse = """
            data: {"choices":[{"delta":{"content":"流式"}}]}

            data: {"choices":[{"delta":{"content":"回答"}}]}

            data: {"choices":[],"usage":{"prompt_tokens":2200,"completion_tokens":310,"prompt_cache_hit_tokens":1400}}

            data: [DONE]

            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            return (resp, Data(sse.utf8))
        }

        let stream = try await ai.streamCustomMessages(
            system: "s", user: "u", taskKind: "本章摘要", bookUrl: "book://changan", bookTitle: "长安十二时辰"
        )
        var collected = ""
        for try await chunk in stream {
            collected += chunk
        }
        XCTAssertEqual(collected, "流式回答")

        let records = await ai.loadUsageRecords(limit: 10)
        XCTAssertEqual(records.count, 2)
        let streamRec = try XCTUnwrap(records.first(where: { $0.bookUrl == "book://changan" }))
        XCTAssertEqual(streamRec.bookTitle, "长安十二时辰")
        XCTAssertEqual(streamRec.promptTokens, 2200)
        XCTAssertEqual(streamRec.completionTokens, 310)
        XCTAssertEqual(streamRec.cachedTokens, 1400)

        let rawRec = try XCTUnwrap(records.first(where: { $0.bookUrl == "book://han-dynasty" }))
        XCTAssertEqual(rawRec.bookTitle, "大汉风云")
        XCTAssertEqual(rawRec.promptTokens, 1600)
        XCTAssertEqual(rawRec.completionTokens, 240)
        XCTAssertEqual(rawRec.cachedTokens, 1000)
    }

    // MARK: - 5. 10,000-Record SQL Stress Test Across All Periods

    func testTenThousandRecordSQLStressAggregationAccuracyAndSpeed() async throws {
        let (dir, stack) = try makeTempStack(prefix: "PureReadAIStress10k")
        defer { try? FileManager.default.removeItem(at: dir) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 15, minute: 30))!
        let startOfToday = cal.startOfDay(for: now)
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday)!
        let startOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: now))!
        let startOfNextMonth = cal.date(byAdding: .month, value: 1, to: startOfMonth)!
        let weekStart = cal.date(byAdding: .day, value: -6, to: startOfToday)!
        let monthWindowStart = cal.date(byAdding: .day, value: -29, to: startOfToday)!
        let yearWindowStart = cal.date(byAdding: .month, value: -11, to: startOfMonth)!

        let books: [(url: String, title: String)] = [
            ("book://santi", "三体"),
            ("book://guimi", "诡秘之主"),
            ("book://shiji", "史记"),
            ("book://honglou", "红楼梦"),
            ("book://changan", "长安十二时辰")
        ]
        let models = ["deepseek-chat", "deepseek-reasoner", "gpt-4o-mini", "claude-sonnet"]
        let features = ["本章摘要", "人物关系", "段落精解", "自由提问", "后台全书增量分析"]

        let totalCount = 10_000
        var records: [PureReadAIUsageRecord] = []
        records.reserveCapacity(totalCount)

        struct GroundTruth {
            var requests = 0
            var succeeded = 0
            var prompt = 0
            var completion = 0
            var cached = 0
            var latencySum = 0
        }

        var gtAll = GroundTruth()
        var gtYear = GroundTruth()
        var gtMonth = GroundTruth()
        var gtWeek = GroundTruth()
        var gtTodayTokens = 0
        var gtCurrentMonthTokens = 0
        var gtBookTokensAll: [String: Int] = [:]
        var gtModelTokensAll: [String: Int] = [:]
        var gtFeatureTokensAll: [String: Int] = [:]

        for i in 0..<totalCount {
            // Spread across 420 days so records fall cleanly across week / month / year / >1yr
            let dayOffset = i % 420
            let secondInDay = (i * 137) % 50_000 // stays within day before 14:00 so dayOffset==0 is strictly in today
            let baseDay = cal.date(byAdding: .day, value: -dayOffset, to: startOfToday)!
            let ts = baseDay.addingTimeInterval(TimeInterval(secondInDay))

            // Skew book weights so book[0] is clearly #1
            let bookIdx: Int
            if i % 10 < 4 {
                bookIdx = 0
            } else {
                bookIdx = 1 + (i % (books.count - 1))
            }
            let book = books[bookIdx]
            let model = models[i % models.count]
            let feature = features[i % features.count]
            let prompt = 400 + (i % 7) * 100
            let completion = 100 + (i % 5) * 50
            let cached = (i % 3 == 0) ? (prompt / 2) : 0
            let latency = 300 + (i % 10) * 100
            let ok = (i % 20) != 0

            records.append(PureReadAIUsageRecord(
                timestamp: ts,
                model: model,
                taskKind: feature,
                promptTokens: prompt,
                completionTokens: completion,
                latencyMs: latency,
                succeeded: ok,
                cachedTokens: cached,
                bookUrl: book.url,
                bookTitle: book.title
            ))

            func accumulate(_ gt: inout GroundTruth) {
                gt.requests += 1
                if ok { gt.succeeded += 1 }
                gt.prompt += prompt
                gt.completion += completion
                gt.cached += cached
                gt.latencySum += latency
            }

            accumulate(&gtAll)
            if ts >= yearWindowStart && ts < startOfNextMonth { accumulate(&gtYear) }
            if ts >= monthWindowStart && ts < startOfTomorrow { accumulate(&gtMonth) }
            if ts >= weekStart && ts < startOfTomorrow { accumulate(&gtWeek) }
            if ts >= startOfToday && ts < startOfTomorrow { gtTodayTokens += prompt + completion }
            if ts >= startOfMonth && ts < startOfNextMonth { gtCurrentMonthTokens += prompt + completion }

            gtBookTokensAll[book.url, default: 0] += prompt + completion
            gtModelTokensAll[model, default: 0] += prompt + completion
            gtFeatureTokensAll[feature, default: 0] += prompt + completion
        }

        let ledger = PureReadAIUsageLedgerStore(kvStore: stack.kv)
        try await ledger.insertBatch(records)

        // Ensure records are NOT truncated at 500
        let defaultBatch = try await ledger.loadRecords(limit: 500)
        XCTAssertEqual(defaultBatch.count, 500)
        let fullBatch = try await ledger.loadRecords(limit: -1)
        XCTAssertEqual(fullBatch.count, totalCount)

        let inputPrice = 2.0
        let outputPrice = 8.0
        let t0 = CFAbsoluteTimeGetCurrent()
        let snapWeek = try await ledger.loadAnalytics(period: .week, inputPricePerM: inputPrice, outputPricePerM: outputPrice, now: now, calendar: cal)
        let snapMonth = try await ledger.loadAnalytics(period: .month, inputPricePerM: inputPrice, outputPricePerM: outputPrice, now: now, calendar: cal)
        let snapYear = try await ledger.loadAnalytics(period: .year, inputPricePerM: inputPrice, outputPricePerM: outputPrice, now: now, calendar: cal)
        let snapAll = try await ledger.loadAnalytics(period: .all, inputPricePerM: inputPrice, outputPricePerM: outputPrice, now: now, calendar: cal)
        let elapsedSeconds = CFAbsoluteTimeGetCurrent() - t0

        // Must execute very fast (4 full SQL analytics snapshots over 10,000 rows well under 1.0s)
        XCTAssertLessThan(elapsedSeconds, 1.0, "10,000-record analytics across 4 periods took \(elapsedSeconds)s")

        func assertMatches(_ snap: PureReadAIAnalyticsSnapshot, _ gt: GroundTruth, label: String) {
            XCTAssertEqual(snap.totalRequests, gt.requests, "\(label) requests")
            XCTAssertEqual(snap.succeededRequests, gt.succeeded, "\(label) succeeded")
            XCTAssertEqual(snap.totalPromptTokens, gt.prompt, "\(label) prompt")
            XCTAssertEqual(snap.totalCompletionTokens, gt.completion, "\(label) completion")
            XCTAssertEqual(snap.totalCachedTokens, gt.cached, "\(label) cached")
            XCTAssertEqual(snap.todayTokens, gtTodayTokens, "\(label) todayTokens")
            XCTAssertEqual(snap.monthTokens, gtCurrentMonthTokens, "\(label) monthTokens")

            let expectedAvgLat = gt.requests > 0 ? Int((Double(gt.latencySum) / Double(gt.requests)).rounded()) : 0
            XCTAssertEqual(snap.averageLatencyMs, expectedAvgLat, "\(label) avgLatency")

            let expectedSavings = Double(gt.cached) * inputPrice / 1_000_000.0 * 0.5
            let expectedNetCost = (Double(gt.prompt) * inputPrice + Double(gt.completion) * outputPrice) / 1_000_000.0 - expectedSavings
            XCTAssertEqual(snap.estimatedCacheSavingsYuan ?? -1, expectedSavings, accuracy: 1e-6, "\(label) cacheSavings")
            XCTAssertEqual(snap.estimatedCostYuan ?? -1, expectedNetCost, accuracy: 1e-6, "\(label) netCost")

            // Buckets must sum exactly to period totals
            XCTAssertEqual(snap.buckets.reduce(0) { $0 + $1.requests }, gt.requests, "\(label) bucket requests sum")
            XCTAssertEqual(snap.buckets.reduce(0) { $0 + $1.totalTokens }, gt.prompt + gt.completion, "\(label) bucket tokens sum")
            XCTAssertEqual(snap.buckets.reduce(0) { $0 + $1.cachedTokens }, gt.cached, "\(label) bucket cached sum")
        }

        assertMatches(snapWeek, gtWeek, label: "week")
        assertMatches(snapMonth, gtMonth, label: "month")
        assertMatches(snapYear, gtYear, label: "year")
        assertMatches(snapAll, gtAll, label: "all")

        // Strict nesting across windows
        XCTAssertLessThan(snapWeek.totalRequests, snapMonth.totalRequests)
        XCTAssertLessThan(snapMonth.totalRequests, snapYear.totalRequests)
        XCTAssertLessThan(snapYear.totalRequests, snapAll.totalRequests)

        // Dimension rankings
        XCTAssertEqual(snapAll.topBooks.count, 5)
        XCTAssertEqual(snapAll.topBooks.first?.bookUrl, "book://santi")
        XCTAssertEqual(snapAll.topBooks.first?.bookTitle, "三体")
        XCTAssertEqual(snapAll.topBooks.first?.totalTokens, gtBookTokensAll["book://santi"])

        XCTAssertEqual(snapAll.byModel.count, 4)
        XCTAssertEqual(snapAll.byModel.reduce(0) { $0 + $1.totalTokens }, gtAll.prompt + gtAll.completion)
        for item in snapAll.byModel {
            XCTAssertEqual(item.totalTokens, gtModelTokensAll[item.model])
        }

        XCTAssertEqual(snapAll.byFeature.count, 5)
        XCTAssertEqual(snapAll.byFeature.reduce(0) { $0 + $1.totalTokens }, gtAll.prompt + gtAll.completion)
        for item in snapAll.byFeature {
            XCTAssertEqual(item.totalTokens, gtFeatureTokensAll[item.taskKind])
            XCTAssertEqual(item.successRate, Double(item.succeededRequests) / Double(item.requests), accuracy: 1e-9)
        }

        // Export helpers
        let csv = snapAll.buildCSVReport()
        XCTAssertTrue(csv.contains("三体"))
        XCTAssertTrue(csv.contains("deepseek-chat"))
        let summary = snapAll.buildTextSummary()
        XCTAssertTrue(summary.contains("Prompt Cache 节省"))
        XCTAssertTrue(summary.contains("《三体》"))
    }

    // MARK: - 6. Adversarial Regex Safety Guard & AI Suggestion Flow

    func testRegexValidatorAdversarialCasesAndSafeWatermarkMatch() {
        let paragraph = "长安城暮色四合，西市灯笼渐次亮起，石板路上车马声不绝于耳，茶肆里的说书人拍案惊堂，讲起前朝旧事，满座宾客无不屏息凝神。"
        let chapterText = """
        \(paragraph)
        【请记住本站域名：www.biquge99.cc，无弹窗阅读】
        \(paragraph)
        \(paragraph)
        【请记住本站域名：m.biquge88.com，无弹窗阅读】
        \(paragraph)
        \(paragraph)
        \(paragraph)
        【请记住本站域名：www.biquge77.net，无弹窗阅读】
        \(paragraph)
        \(paragraph)
        """

        // 1. Empty pattern rejected
        let emptyRes = PureReadAIRegexValidator.evaluate(pattern: "   ", replacement: "", sampleText: chapterText)
        XCTAssertTrue(emptyRes.isHighRisk)
        XCTAssertNotNil(emptyRes.validationWarning)
        XCTAssertEqual(emptyRes.matchCount, 0)

        // 2. Overly broad `.*` wipes >30% body -> flagged high risk
        let wipeRes = PureReadAIRegexValidator.evaluate(pattern: ".*", replacement: "", sampleText: chapterText)
        XCTAssertTrue(wipeRes.isHighRisk)
        XCTAssertGreaterThan(wipeRes.removedRatio, 0.30)
        XCTAssertNotNil(wipeRes.validationWarning)

        let plusRes = PureReadAIRegexValidator.evaluate(pattern: ".+", replacement: "", sampleText: chapterText)
        XCTAssertTrue(plusRes.isHighRisk)
        XCTAssertGreaterThan(plusRes.removedRatio, 0.30)

        // 3. Invalid syntax `[unclosed` caught cleanly
        let syntaxRes = PureReadAIRegexValidator.evaluate(pattern: "[unclosed", replacement: "", sampleText: chapterText)
        XCTAssertTrue(syntaxRes.isHighRisk)
        XCTAssertEqual(syntaxRes.matchCount, 0)
        XCTAssertNotNil(syntaxRes.validationWarning)

        // 4. Nested-quantifier ReDoS patterns blocked immediately before running
        let evilInput = String(repeating: "a", count: 60) + "!"
        let redosPatterns = ["(a+)+", "(.+)+", "(.*)*", "(\\w+)+", "(a|aa)+", "((a+))+"]
        for badPattern in redosPatterns {
            let t0 = CFAbsoluteTimeGetCurrent()
            let res = PureReadAIRegexValidator.evaluate(pattern: badPattern, replacement: "", sampleText: evilInput)
            let dt = CFAbsoluteTimeGetCurrent() - t0
            XCTAssertTrue(res.isHighRisk, "Expected \(badPattern) to be flagged high risk")
            XCTAssertEqual(res.matchCount, 0, "Expected \(badPattern) to be blocked before execution")
            XCTAssertNotNil(res.validationWarning, "Expected warning for \(badPattern)")
            XCTAssertLessThan(dt, 0.05, "ReDoS guard for \(badPattern) should return instantaneously")
        }

        // 5. Real watermark regex hits 3 dirty occurrences cleanly (<5% removed, safe)
        let watermarkPattern = "【请记住本站域名：[a-zA-Z0-9.-]+，无弹窗阅读】"
        let cleanRes = PureReadAIRegexValidator.evaluate(
            pattern: watermarkPattern,
            replacement: "",
            sampleText: chapterText,
            name: "去除笔趣阁域名水印",
            explanation: "清除章节内插播的站点域名提示"
        )
        XCTAssertEqual(cleanRes.name, "去除笔趣阁域名水印")
        XCTAssertEqual(cleanRes.matchCount, 3)
        XCTAssertEqual(cleanRes.matchedSamples.count, 3)
        XCTAssertGreaterThan(cleanRes.removedChars, 0)
        XCTAssertLessThan(cleanRes.removedRatio, 0.20)
        XCTAssertFalse(cleanRes.isHighRisk)
        XCTAssertNil(cleanRes.validationWarning)

        // Verify <5% removed on larger realistic chapter body
        let longChapter = Array(repeating: paragraph, count: 25).joined(separator: "\n")
            + "\n【请记住本站域名：www.biquge99.cc，无弹窗阅读】\n"
            + Array(repeating: paragraph, count: 25).joined(separator: "\n")
            + "\n【请记住本站域名：m.biquge88.com，无弹窗阅读】\n"
            + Array(repeating: paragraph, count: 25).joined(separator: "\n")
            + "\n【请记住本站域名：www.biquge77.net，无弹窗阅读】\n"
        let longRes = PureReadAIRegexValidator.evaluate(
            pattern: watermarkPattern,
            replacement: "",
            sampleText: longChapter
        )
        XCTAssertEqual(longRes.matchCount, 3)
        XCTAssertLessThan(longRes.removedRatio, 0.05)
        XCTAssertFalse(longRes.isHighRisk)
        XCTAssertNil(longRes.validationWarning)
    }

    func testSuggestPurificationRegexUsesFastModelLowTempAndValidatesOutput() async throws {
        let (dir, stack) = try makeTempStack(prefix: "PureReadAIRegexFlow")
        let mockHost = "mock-\(UUID().uuidString.lowercased()).pureread.local"
        let mockSuite = "pureread.test.\(mockHost)"
        let mockDefaults = UserDefaults(suiteName: mockSuite)
        defer {
            try? FileManager.default.removeItem(at: dir)
            MockAIURLProtocol.removeHandler(forHost: mockHost)
            mockDefaults?.removePersistentDomain(forName: mockSuite)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAIURLProtocol.self]
        let ai = PureReadAIService(
            kvStore: stack.kv,
            session: URLSession(configuration: config),
            keychainStore: PureReadKeychainStore(service: mockSuite, useMemoryOnly: true),
            userDefaultsSuiteName: mockSuite
        )
        try await ai.saveConfig(PureReadAIProviderConfig(
            baseURL: "https://\(mockHost)/v1",
            model: "gpt-4o",
            fastModel: "gpt-4o-mini"
        ))
        try await ai.saveAPIKey("sk-mock-regex")

        let capturedBox = CapturedRequestBox()
        MockAIURLProtocol.setHandler(forHost: mockHost) { req in
            let bodyData = req.httpBody ?? Self.readStreamBody(req.httpBodyStream)
            capturedBox.record(bodyData)
            let responseJSON = """
            {
              "choices": [{
                "message": {
                  "role": "assistant",
                  "content": "```json\\n{\\"name\\": \\"清除盗版站提示\\", \\"pattern\\": \\"（本站域名：[a-z0-9.]+）\\", \\"replacement\\": \\"\\", \\"explanation\\": \\"删除插播域名水印\\"}\\n```"
                }
              }],
              "usage": {
                "prompt_tokens": 500,
                "completion_tokens": 80,
                "prompt_tokens_details": {"cached_tokens": 200}
              }
            }
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(responseJSON.utf8))
        }

        let bodyParagraph = String(repeating: "山风掠过竹林，远处钟声悠悠回荡在峡谷之间。", count: 25)
        let chapter = """
        \(bodyParagraph)（本站域名：abc123.cc）
        \(bodyParagraph)（本站域名：xyz999.net）
        \(bodyParagraph)（本站域名：read88.org）
        """

        let suggestion = try await ai.suggestPurificationRegex(
            selectedText: "（本站域名：abc123.cc）",
            chapterText: chapter,
            bookTitle: "竹林夜话",
            bookUrl: "book://bamboo"
        )

        XCTAssertEqual(suggestion.name, "清除盗版站提示")
        XCTAssertEqual(suggestion.pattern, "（本站域名：[a-z0-9.]+）")
        XCTAssertEqual(suggestion.replacement, "")
        XCTAssertEqual(suggestion.matchCount, 3)
        XCTAssertLessThan(suggestion.removedRatio, 0.05)
        XCTAssertFalse(suggestion.isHighRisk)
        XCTAssertNil(suggestion.validationWarning)

        // Verify request used fastModel + temperature 0.1
        let reqData = try XCTUnwrap(capturedBox.lastBody)
        let reqObj = try XCTUnwrap(JSONSerialization.jsonObject(with: reqData) as? [String: Any])
        XCTAssertEqual(reqObj["model"] as? String, "gpt-4o-mini")
        XCTAssertEqual(reqObj["temperature"] as? Double ?? -1, 0.1, accuracy: 1e-6)

        // Verify usage ledger captured bookUrl, bookTitle, cachedTokens
        let ledgerRecords = await ai.loadUsageRecords(limit: 5)
        XCTAssertEqual(ledgerRecords.count, 1)
        XCTAssertEqual(ledgerRecords.first?.bookUrl, "book://bamboo")
        XCTAssertEqual(ledgerRecords.first?.bookTitle, "竹林夜话")
        XCTAssertEqual(ledgerRecords.first?.cachedTokens, 200)
        XCTAssertEqual(ledgerRecords.first?.model, "gpt-4o-mini")
    }

    // MARK: - 7. Red-Team Regression Tests (Single-Flight Migration, ReDoS Progress Abort, Non-Finite Prices)

    func testConcurrentFirstRunLedgerEnsureReadyMigrationIsSingleFlight() async throws {
        let (dir, stack) = try makeTempStack(prefix: "PureReadAIConcurrentMigration")
        defer { try? FileManager.default.removeItem(at: dir) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 14, minute: 0))!

        // Seed 5 legacy KV records prior to any ledger store access
        let legacyRecords: [PureReadAIUsageRecord] = (0..<5).map { idx in
            PureReadAIUsageRecord(
                id: UUID(),
                timestamp: now.addingTimeInterval(TimeInterval(-600 + idx * 30)),
                model: "deepseek-chat",
                taskKind: "本章摘要",
                promptTokens: 500 + idx * 100,
                completionTokens: 100 + idx * 20,
                latencyMs: 600,
                succeeded: true,
                cachedTokens: 100,
                bookUrl: "book://legacy",
                bookTitle: "旧账本书籍"
            )
        }
        let legacyBlob = try JSONEncoder().encode(legacyRecords)
        try await stack.kv.writeValue(legacyBlob, forKey: "usage_ledger", namespace: "ai_companion")

        let ledger = PureReadAIUsageLedgerStore(kvStore: stack.kv)

        // Prepare 8 concurrent inserts + 6 analytics reads + 6 todayAndMonthTokens reads = 20 concurrent cold-start tasks
        let newRecords: [PureReadAIUsageRecord] = (0..<8).map { idx in
            PureReadAIUsageRecord(
                id: UUID(),
                timestamp: now.addingTimeInterval(TimeInterval(-120 + idx * 10)),
                model: "gpt-4o-mini",
                taskKind: "段落精解",
                promptTokens: 800,
                completionTokens: 200,
                latencyMs: 400,
                succeeded: true,
                cachedTokens: 200,
                bookUrl: "book://concurrent",
                bookTitle: "并发书籍"
            )
        }

        let capturedCal = cal
        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<20 {
                if idx < newRecords.count {
                    let record = newRecords[idx]
                    group.addTask {
                        try await ledger.insert(record)
                    }
                } else if idx < 14 {
                    group.addTask {
                        _ = try await ledger.loadAnalytics(
                            period: .all,
                            inputPricePerM: 2.0,
                            outputPricePerM: 8.0,
                            now: now,
                            calendar: capturedCal
                        )
                    }
                } else {
                    group.addTask {
                        _ = try await ledger.todayAndMonthTokens(now: now, calendar: capturedCal)
                    }
                }
            }
            try await group.waitForAll()
        }

        // Cold-start schema setup & legacy KV migration must have executed strictly once
        let initCount = await ledger.initializationCount
        let migrationCount = await ledger.migrationExecutionCount
        XCTAssertEqual(initCount, 1, "ensureReady() must be single-flight across 20 concurrent cold-start calls")
        XCTAssertEqual(migrationCount, 1, "Legacy KV migration must execute strictly once")

        // Legacy blob must be cleared after single migration
        let remainingBlob = try await stack.kv.readValue(forKey: "usage_ledger", namespace: "ai_companion")
        XCTAssertNil(remainingBlob)

        // Exact record & token totals (5 legacy + 8 concurrent inserts = 13)
        let allRecords = try await ledger.loadRecords(limit: -1)
        XCTAssertEqual(allRecords.count, 13)

        let expectedPrompt = legacyRecords.reduce(0) { $0 + $1.promptTokens }
            + newRecords.reduce(0) { $0 + $1.promptTokens }
        let expectedCompletion = legacyRecords.reduce(0) { $0 + $1.completionTokens }
            + newRecords.reduce(0) { $0 + $1.completionTokens }
        let expectedCached = legacyRecords.reduce(0) { $0 + $1.cachedTokens }
            + newRecords.reduce(0) { $0 + $1.cachedTokens }

        let analytics = try await ledger.loadAnalytics(period: .all, now: now, calendar: cal)
        XCTAssertEqual(analytics.totalRequests, 13)
        XCTAssertEqual(analytics.succeededRequests, 13)
        XCTAssertEqual(analytics.totalPromptTokens, expectedPrompt)
        XCTAssertEqual(analytics.totalCompletionTokens, expectedCompletion)
        XCTAssertEqual(analytics.totalCachedTokens, expectedCached)

        let tm = try await ledger.todayAndMonthTokens(now: now, calendar: cal)
        XCTAssertEqual(tm.today, expectedPrompt + expectedCompletion)
        XCTAssertEqual(tm.month, expectedPrompt + expectedCompletion)
    }

    func testRegexValidatorBlocksOverlappingClassReDoSZeroWidthInsertionAndEnforcesProgressBudget() {
        let tenKBNonMatchingA = String(repeating: "a", count: 10_240)

        // 1. Overlapping character-class alternations & polynomial repeated unbounded quantifiers
        let staticReDoSPatterns = [
            "(\\w|\\d)+!",
            "([a-z]|[a-z0-9])+!",
            "(\\s|\\S)+",
            "\\w+\\w+!",
            ".*.*!",
            "a*a*a*a*b"
        ]
        for pattern in staticReDoSPatterns {
            let t0 = CFAbsoluteTimeGetCurrent()
            let res = PureReadAIRegexValidator.evaluate(
                pattern: pattern,
                replacement: "",
                sampleText: tenKBNonMatchingA
            )
            let dt = CFAbsoluteTimeGetCurrent() - t0
            XCTAssertLessThan(dt, 0.25, "Pattern \(pattern) exceeded 0.25s budget (\(dt)s)")
            XCTAssertTrue(res.isHighRisk, "Expected \(pattern) to be flagged high risk")
            XCTAssertNotNil(res.validationWarning, "Expected warning for \(pattern)")
        }

        // 2. Live `.reportProgress` runtime 40ms budget abort on non-adjacent polynomial backtracking
        let tenKBNonMatchingX = String(repeating: "x", count: 10_240)
        let tProgressStart = CFAbsoluteTimeGetCurrent()
        let progressRes = PureReadAIRegexValidator.evaluate(
            pattern: ".*x.*x.*x.*y",
            replacement: "",
            sampleText: tenKBNonMatchingX
        )
        let dtProgress = CFAbsoluteTimeGetCurrent() - tProgressStart
        XCTAssertLessThan(dtProgress, 0.25, "Live .reportProgress abort should finish well under 0.25s (took \(dtProgress)s)")
        XCTAssertTrue(progressRes.isHighRisk, "Expected timed-out polynomial pattern to be flagged high risk")
        XCTAssertTrue(
            progressRes.validationWarning?.contains("40ms") == true,
            "Expected 40ms timeout warning, got: \(progressRes.validationWarning ?? "nil")"
        )

        // 3. Zero-width insertion guard (`^` with non-empty replacement `"X"`)
        let zeroWidthRes = PureReadAIRegexValidator.evaluate(
            pattern: "^",
            replacement: "X",
            sampleText: "第一行正文\n第二行正文\n第三行正文"
        )
        XCTAssertTrue(zeroWidthRes.isHighRisk, "Expected zero-width pattern `^` with replacement `X` to be high risk")
        XCTAssertTrue(
            zeroWidthRes.validationWarning?.contains("空位置") == true,
            "Expected zero-width insertion warning, got: \(zeroWidthRes.validationWarning ?? "nil")"
        )

        // 4. Disjoint non-overlapping alternation remains safe (no false positive)
        let safeSample = String(repeating: "长安城暮色四合，西市灯笼渐次亮起。", count: 30) + "【广告88】"
        let safeAltRes = PureReadAIRegexValidator.evaluate(
            pattern: "【(?:广告|水印)[0-9]+】",
            replacement: "",
            sampleText: safeSample
        )
        XCTAssertFalse(safeAltRes.isHighRisk)
        XCTAssertEqual(safeAltRes.matchCount, 1)
    }

    func testAnalyticsHandlesNonFinitePricesSafely() async throws {
        let (dir, stack) = try makeTempStack(prefix: "PureReadAINonFinitePrice")
        defer { try? FileManager.default.removeItem(at: dir) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 12, minute: 0))!

        let ledger = PureReadAIUsageLedgerStore(kvStore: stack.kv)
        try await ledger.insert(PureReadAIUsageRecord(
            timestamp: now,
            model: "deepseek-chat",
            taskKind: "本章摘要",
            promptTokens: 10_000,
            completionTokens: 2_000,
            latencyMs: 500,
            succeeded: true,
            cachedTokens: 4_000,
            bookUrl: "book://price-test",
            bookTitle: "计费测试"
        ))

        let invalidPricePairs: [(Double, Double)] = [
            (.nan, 8.0),
            (2.0, .nan),
            (.nan, .nan),
            (.infinity, 8.0),
            (2.0, .infinity),
            (-.infinity, 8.0),
            (2.0, -.infinity),
            (-5.0, 8.0),
            (2.0, -5.0),
            (-5.0, -5.0)
        ]

        for (inPrice, outPrice) in invalidPricePairs {
            let direct = PureReadAIUsageLedgerStore.estimateCostYuan(
                promptTokens: 10_000,
                completionTokens: 2_000,
                cachedTokens: 4_000,
                inputPricePerM: inPrice,
                outputPricePerM: outPrice
            )
            XCTAssertNil(direct.costYuan, "Direct helper must return nil cost for (\(inPrice), \(outPrice))")
            XCTAssertNil(direct.cacheSavingsYuan, "Direct helper must return nil savings for (\(inPrice), \(outPrice))")

            let snap = try await ledger.loadAnalytics(
                period: .all,
                inputPricePerM: inPrice,
                outputPricePerM: outPrice,
                now: now,
                calendar: cal
            )
            XCTAssertNil(snap.estimatedCostYuan, "Snapshot must return nil cost for (\(inPrice), \(outPrice))")
            XCTAssertNil(snap.estimatedCacheSavingsYuan, "Snapshot must return nil savings for (\(inPrice), \(outPrice))")

            let csv = snap.buildCSVReport().lowercased()
            let summary = snap.buildTextSummary().lowercased()
            XCTAssertFalse(csv.contains("nan"), "CSV must never contain NaN")
            XCTAssertFalse(csv.contains("inf"), "CSV must never contain Inf")
            XCTAssertFalse(summary.contains("nan"), "Text summary must never contain NaN")
            XCTAssertFalse(summary.contains("inf"), "Text summary must never contain Inf")
        }

        // Valid finite prices continue to compute exact net cost & cache savings
        let validSnap = try await ledger.loadAnalytics(
            period: .all,
            inputPricePerM: 2.0,
            outputPricePerM: 8.0,
            cacheDiscountRate: .nan, // non-finite discount falls back cleanly to 0.5
            now: now,
            calendar: cal
        )
        let expectedSavings = 4_000.0 / 1_000_000.0 * 2.0 * 0.5
        let expectedNet = (10_000.0 * 2.0 + 2_000.0 * 8.0) / 1_000_000.0 - expectedSavings
        XCTAssertEqual(validSnap.estimatedCacheSavingsYuan ?? -1, expectedSavings, accuracy: 1e-9)
        XCTAssertEqual(validSnap.estimatedCostYuan ?? -1, expectedNet, accuracy: 1e-9)

        // Guard `.all` buckets against zero / negative / infinite timestamps (never produces empty "" keys)
        try await stack.kv.sqlitePool.write { conn in
            try conn.run(
                """
                INSERT INTO pr_ai_usage_ledger (
                    id, timestamp, model, task_kind,
                    prompt_tokens, completion_tokens, cached_tokens,
                    latency_ms, succeeded, book_url, book_title
                ) VALUES
                    ('bad-zero', 0, 'm', 'k', 10, 10, 0, 100, 1, NULL, NULL),
                    ('bad-neg', -500, 'm', 'k', 10, 10, 0, 100, 1, NULL, NULL),
                    ('bad-inf', 9e999, 'm', 'k', 10, 10, 0, 100, 1, NULL, NULL)
                """
            )
        }
        let guardedSnap = try await ledger.loadAnalytics(period: .all, now: now, calendar: cal)
        XCTAssertEqual(guardedSnap.buckets.count, 1)
        XCTAssertEqual(guardedSnap.buckets.first?.id, "2026-11")
        XCTAssertFalse(guardedSnap.buckets.contains { $0.id.isEmpty || $0.label.isEmpty })
    }

    private static func readStreamBody(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

// MARK: - Swift 6 Sendable Mock URLProtocol

private final class CapturedRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var body: Data?

    func record(_ data: Data?) {
        lock.lock()
        defer { lock.unlock() }
        body = data
    }

    var lastBody: Data? {
        lock.lock()
        defer { lock.unlock() }
        return body
    }
}

private final class MockAIURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let handlersByHost = LockedBox<[String: Handler]>([:])

    static func setHandler(forHost host: String, _ block: @escaping Handler) {
        let key = host.lowercased()
        handlersByHost.withLock { $0[key] = block }
    }

    static func removeHandler(forHost host: String) {
        let key = host.lowercased()
        _ = handlersByHost.withLock { $0.removeValue(forKey: key) }
    }

    private static func currentHandler(for request: URLRequest) -> Handler? {
        guard let host = request.url?.host?.lowercased() else { return nil }
        return handlersByHost.withLock { $0[host] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let block = Self.currentHandler(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try block(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
