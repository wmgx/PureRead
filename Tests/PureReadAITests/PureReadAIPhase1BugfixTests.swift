import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadFoundation
@testable import PureReadStorage

private struct Phase1MockBook: PureReadBookIdentity {
    var bookUrl: String
    var name: String
    var author: String
}

private final class Phase1MockRoute: Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    let host: String
    let baseURL: String
    let handlerBox = LockedBox<Handler?>(nil)
    let requestCountBox = LockedBox<Int>(0)
    let capturedBodiesBox = LockedBox<[Data]>([])

    init(host: String) {
        self.host = host
        self.baseURL = "https://\(host)/v1"
    }

    func reset() {
        handlerBox.value = nil
        requestCountBox.value = 0
        capturedBodiesBox.value = []
    }

    func unregister() {
        Phase1MockURLProtocol.unregister(host: host)
    }
}

private final class Phase1MockURLProtocol: URLProtocol {
    private static let routesByHost = LockedBox<[String: Phase1MockRoute]>([:])

    static func register(host: String) -> Phase1MockRoute {
        let key = host.lowercased()
        let route = Phase1MockRoute(host: key)
        routesByHost.withLock { $0[key] = route }
        return route
    }

    static func unregister(host: String) {
        let key = host.lowercased()
        _ = routesByHost.withLock { $0.removeValue(forKey: key) }
    }

    private static func route(for request: URLRequest) -> Phase1MockRoute? {
        guard let host = request.url?.host?.lowercased() else { return nil }
        return routesByHost.withLock { $0[host] }
    }

    static func readRequestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        return data.isEmpty ? nil : data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let route = Self.route(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        route.requestCountBox.withLock { $0 += 1 }
        if let body = Self.readRequestBody(request) {
            route.capturedBodiesBox.withLock { $0.append(body) }
        }
        guard let handler = route.handlerBox.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class PureReadAIPhase1BugfixTests: XCTestCase {
    private func makeTempService(prefix: String) throws -> (
        dir: URL,
        stack: PureReadStorageStack,
        ai: PureReadAIService,
        mock: Phase1MockRoute,
        cleanup: () -> Void
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("ai-phase1.sqlite"))
        let scopeID = UUID().uuidString.lowercased()
        let host = "mock-\(scopeID).phase1.local"
        let suiteName = "pureread.phase1.\(scopeID)"
        let mock = Phase1MockURLProtocol.register(host: host)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Phase1MockURLProtocol.self]
        let session = URLSession(configuration: config)
        let ai = PureReadAIService(
            kvStore: stack.kv,
            session: session,
            keychainStore: PureReadKeychainStore(service: suiteName, useMemoryOnly: true),
            userDefaultsSuiteName: suiteName
        )
        let defaults = UserDefaults(suiteName: suiteName)
        return (dir, stack, ai, mock, {
            mock.unregister()
            defaults?.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        })
    }

    private func decodeJSONObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testNotesModelDefaultsToQuestionModelForLegacyConfig() throws {
        let data = Data(#"{"model":"question-model","fastModel":"legacy-fast-model"}"#.utf8)
        var config = try JSONDecoder().decode(PureReadAIProviderConfig.self, from: data)
        XCTAssertEqual(config.notesModel, "")
        XCTAssertEqual(config.resolvedNotesModel, "question-model")
        config.notesModel = " notes-model "
        XCTAssertEqual(config.resolvedNotesModel, "notes-model")
    }

    func testBackfillRetryLoadsOnlyFailedChaptersInRange() async throws {
        let (dir, _, ai, _, cleanup) = try makeTempService(prefix: "PureReadBackfillRetry")
        defer { cleanup() }
        let store = PureReadInsightStore(rootURL: dir.appendingPathComponent("notes"))
        let engine = PureReadCompanionEngine(service: ai, store: store)
        let text = "第一章的正文"
        await store.save(.init(
            chapterIndex: 0, chapterTitle: "第一章", summary: "已完成",
            sourceFingerprint: PureReadTextFingerprint.of(text)
        ), bookKey: "book")
        let loaded = LockedBox<[Int]>([])
        let source = PureReadChapterSource(bookTitle: "测试书", chapterTitles: ["第一章", "第二章", "第三章"]) { index in
            loaded.withLock { $0.append(index) }
            return index == 0 ? text : nil
        }
        let starts = LockedBox(0)
        await engine.preprocess(bookKey: "book", source: source, chapters: [0, 1, 2], onAnalysisStarted: {
            starts.withLock { $0 += 1 }
        })
        XCTAssertEqual(starts.value, 0, "缓存和缺失正文不应显示网络分析状态")
        let progress = await engine.backfillProgress(bookKey: "book", through: 1)
        XCTAssertEqual(progress.analyzed, 1)
        XCTAssertEqual(progress.failed, 1)

        loaded.value = []
        await engine.retryFailedChapters(bookKey: "book", source: source, through: 1)
        XCTAssertEqual(loaded.value, [1])
    }

    func testNotesBackfillFillsReadChaptersAndStopsWhenFailing() async throws {
        let (dir, _, ai, mock, cleanup) = try makeTempService(prefix: "PureReadNotesBackfill")
        defer { cleanup() }
        try await ai.saveConfig(.init(baseURL: mock.baseURL))
        try await ai.saveAPIKey(UUID().uuidString)
        let store = PureReadInsightStore(rootURL: dir.appendingPathComponent("notes"))
        let engine = PureReadCompanionEngine(service: ai, store: store)
        let titles = (0..<30).map { "第\($0 + 1)章" }
        // 第 2 章跳读，第 3 章正文不在本机。
        var source = PureReadChapterSource(bookTitle: "测试书", chapterTitles: titles) { $0 == 2 ? nil : "正文\($0)" }
        source.readChapters = Set(0..<30).subtracting([1])
        let anchor = PureReadReadingAnchor(chapterIndex: 20, charOffset: 1)
        let requests = LockedBox(0)
        let status = LockedBox(401)
        mock.handlerBox.value = { req in
            requests.withLock { $0 += 1 }
            let body = #"{"choices":[{"message":{"content":"{\"summary\":\"摘要\"}"}}]}"#
            return (HTTPURLResponse(url: req.url!, statusCode: status.value, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        func finish() async throws -> PureReadNotesBackfill {
            for _ in 0..<500 {
                if let job = await engine.notesBackfill(bookKey: "book"), !job.isRunning { return job }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw URLError(.timedOut)
        }

        let plan = await engine.planNotesBackfill(bookKey: "book", source: source, anchor: anchor)
        XCTAssertEqual(plan.chapters, [0] + Array(3..<20))
        XCTAssertEqual(plan.unavailable, 1)
        await engine.startNotesBackfill(bookKey: "book", source: source, chapters: plan.chapters)
        let stopped = try await finish()
        XCTAssertNotNil(stopped.stopReason)
        XCTAssertLessThan(requests.value, 8, "连续失败后不应继续发请求")

        status.value = 200
        await engine.startNotesBackfill(bookKey: "book", source: source, chapters: plan.chapters)
        let job = try await finish()
        XCTAssertEqual(job.done, plan.chapters.count)
        XCTAssertNil(job.stopReason)
        let missing = await engine.chaptersMissingNotes(bookKey: "book", source: source, anchor: anchor)
        XCTAssertEqual(missing, [2])
    }

    func testWebSearchRequiresProviderCitations() async throws {
        let (_, _, ai, mock, cleanup) = try makeTempService(prefix: "PureReadWebSearch")
        defer { cleanup() }
        try await ai.saveConfig(.init(baseURL: mock.baseURL))
        try await ai.saveAPIKey(UUID().uuidString)
        mock.handlerBox.value = { req in
            let body = #"{"choices":[{"message":{"content":"说明","annotations":[{"type":"url_citation","url_citation":{"url":"https://example.org/history"}}]}}]}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let answer = try await ai.sendRawMessages(system: "查资料", user: "官制", taskKind: "联网查资料", webSearch: true)
        let payload = try decodeJSONObject(try XCTUnwrap(mock.capturedBodiesBox.value.last))
        XCTAssertNotNil(payload["web_search_options"])
        XCTAssertTrue(answer.contains("[example.org](https://example.org/history)"))
        mock.handlerBox.value = { req in
            let body = #"{"choices":[{"message":{"content":"没有来源"}}]}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        do {
            _ = try await ai.sendRawMessages(system: "查资料", user: "官制", taskKind: "联网查资料", webSearch: true)
            XCTFail("不应展示没有网页来源的联网回答")
        } catch PureReadAIError.missingWebSources {}
    }

    // MARK: - 1. D-01: sendRawMessages respects fastModel, explicit overrides, reasoningEffortOverride, and transient retry

    func testD01SendRawMessagesRoutesFastModelIgnoresLegacyOverrideAndEffort() async throws {
        let (_, _, ai, mock, cleanup) = try makeTempService(prefix: "PureReadD01Routing")
        defer { cleanup() }

        try await ai.saveAPIKey("sk-phase1-d01")

        // 1a. No explicit feature override: useFastModel: true + feature: .characterCard MUST use fastModel
        try await ai.saveConfig(PureReadAIProviderConfig(
            baseURL: mock.baseURL,
            model: "deepseek-reasoner",
            fastModel: "deepseek-chat",
            reasoningEffort: "high",
            featureOverrides: [:]
        ))

        mock.reset()
        mock.handlerBox.value = { req in
            let body = #"{"choices":[{"message":{"role":"assistant","content":"ok"}}],"usage":{"prompt_tokens":100,"completion_tokens":20}}"#
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(body.utf8))
        }

        _ = try await ai.sendRawMessages(
            system: "sys",
            user: "usr",
            taskKind: "后台全书增量分析",
            useFastModel: true,
            feature: .characterCard,
            isBackground: true,
            reasoningEffortOverride: "low"
        )

        let firstPayload = try decodeJSONObject(try XCTUnwrap(mock.capturedBodiesBox.value.last))
        XCTAssertEqual(firstPayload["model"] as? String, "deepseek-chat", "未配置按功能覆盖时 useFastModel: true 必须路由至 fastModel")
        XCTAssertEqual(firstPayload["reasoning_effort"] as? String, "low", "显式 reasoningEffortOverride 必须生效")

        // 1b. 旧版按功能覆盖配置必须被忽略
        try await ai.saveConfig(PureReadAIProviderConfig(
            baseURL: mock.baseURL,
            model: "deepseek-reasoner",
            fastModel: "deepseek-chat",
            reasoningEffort: "high",
            featureOverrides: [
                PureReadAIFeatureKind.characterCard.rawValue: PureReadAIFeatureOverride(
                    model: "gpt-4.1-mini",
                    reasoningEffort: "medium"
                )
            ]
        ))

        _ = try await ai.sendRawMessages(
            system: "sys",
            user: "usr",
            taskKind: "后台全书增量分析",
            useFastModel: true,
            feature: .characterCard,
            isBackground: true
        )

        let secondPayload = try decodeJSONObject(try XCTUnwrap(mock.capturedBodiesBox.value.last))
        // 已取消按功能单独配置模型：旧数据中的覆盖项被忽略，仍按 useFastModel 路由并沿用全局推理强度。
        XCTAssertEqual(secondPayload["model"] as? String, "deepseek-chat")
        XCTAssertEqual(secondPayload["reasoning_effort"] as? String, "high")

        // 1c. useFastModel: false + no explicit override MUST use main model
        try await ai.saveConfig(PureReadAIProviderConfig(
            baseURL: mock.baseURL,
            model: "deepseek-reasoner",
            fastModel: "deepseek-chat",
            reasoningEffort: "high",
            featureOverrides: [:]
        ))

        _ = try await ai.sendRawMessages(
            system: "sys",
            user: "usr",
            taskKind: "全书已读回顾汇总",
            useFastModel: false,
            feature: .recap,
            isBackground: true
        )

        let thirdPayload = try decodeJSONObject(try XCTUnwrap(mock.capturedBodiesBox.value.last))
        XCTAssertEqual(thirdPayload["model"] as? String, "deepseek-reasoner")
        XCTAssertEqual(thirdPayload["reasoning_effort"] as? String, "high")
    }

    func testD01SendRawMessagesRetriesTransient429And5xxButNever4xxAuthErrors() async throws {
        let (_, _, ai, mock, cleanup) = try makeTempService(prefix: "PureReadD01Retry")
        defer { cleanup() }

        try await ai.saveAPIKey("sk-phase1-retry")

        try await ai.saveConfig(PureReadAIProviderConfig(
            baseURL: mock.baseURL,
            model: "deepseek-chat",
            fastModel: "deepseek-fast"
        ))

        // 1. Succeeds on 3rd attempt after 429 -> 503 -> 200
        let attemptCounter = LockedBox(0)
        mock.reset()
        mock.handlerBox.value = { req in
            let current = attemptCounter.withLock { value -> Int in
                value += 1
                return value
            }
            let status: Int
            let body: String
            switch current {
            case 1:
                status = 429
                body = #"{"error":{"message":"rate limit"}}"#
            case 2:
                status = 503
                body = #"{"error":{"message":"service unavailable"}}"#
            default:
                status = 200
                body = #"{"choices":[{"message":{"role":"assistant","content":"recovered"}}],"usage":{"prompt_tokens":60,"completion_tokens":15}}"#
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(body.utf8))
        }

        let output = try await ai.sendRawMessages(
            system: "sys",
            user: "usr",
            taskKind: "重试验证",
            retryBaseDelaySeconds: 0.01
        )
        XCTAssertEqual(output, "recovered")
        XCTAssertEqual(mock.requestCountBox.value, 3)

        // 2. Non-retryable 401 MUST fail immediately on 1st attempt without retrying
        mock.reset()
        mock.handlerBox.value = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(#"{"error":{"message":"invalid api key"}}"#.utf8))
        }

        do {
            _ = try await ai.sendRawMessages(
                system: "sys",
                user: "usr",
                taskKind: "鉴权失败不重试",
                retryBaseDelaySeconds: 0.01
            )
            XCTFail("HTTP 401 应立即抛错")
        } catch let err as PureReadAIError {
            if case .httpError(let code, _) = err {
                XCTAssertEqual(code, 401)
            } else {
                XCTFail("期望 httpError(401)，实际收到 \(err)")
            }
        }
        XCTAssertEqual(mock.requestCountBox.value, 1, "HTTP 401 绝不允许重试")
    }

    // MARK: - 2. D-11: PureReadAIJobManager attributes usage ledger to bookUrl & bookTitle for batch + recap

    // MARK: - 3. D-06: pauseForSystemExpiration gracefully pauses without data loss or .failed overwrite

    // MARK: - 4. D-05: deleteBookData / loadLegacyWikiIfPresent / deleteLegacyWiki clean KV namespaces

    // MARK: - 5. D-15: Static CJK Folder preserves UTF-16 length, matches ICU, and runs rapidly

    func testD15CJKFolderPreservesUTF16LengthMatchesICUAndRunsFast() {
        let samples = [
            "",
            "简体中文与ASCII123保持原样不变。",
            "「這是一段繁體漢字測試：國學圖書館、歷史記錄、電腦網路、開門見山、風雲際會、萬歲戰劍、紅樓夢與三國演義！」",
            "長安十二時辰：飛鳥、游魚、龍馬精神、黃金閣樓、聽說讀寫與點線面😀🚀ABC-09"
        ]

        let icuTransform = StringTransform(rawValue: "Traditional-Simplified")
        func icuLengthPreservingFold(_ raw: String) -> String {
            var output = ""
            output.reserveCapacity(raw.utf8.count)
            for ch in raw {
                let s = String(ch)
                if s.unicodeScalars.first?.isASCII == true {
                    output.append(ch)
                    continue
                }
                if let mapped = s.applyingTransform(icuTransform, reverse: false),
                   mapped.utf16.count == s.utf16.count {
                    output += mapped
                } else {
                    output.append(ch)
                }
            }
            return output
        }

        for sample in samples {
            let folderOut = PureReadCJKFolder.foldSimplifiedLengthPreserving(sample)
            let highlightOut = ReadingHighlight.foldSimplifiedLengthPreserving(sample)
            let icuOut = icuLengthPreservingFold(sample)

            XCTAssertEqual(folderOut.utf16.count, sample.utf16.count, "PureReadCJKFolder 必须严格保持 UTF-16 长度不变")
            XCTAssertEqual(highlightOut.utf16.count, sample.utf16.count, "ReadingHighlight 必须严格保持 UTF-16 长度不变")
            XCTAssertEqual(highlightOut, folderOut)
            XCTAssertEqual(folderOut, icuOut, "静态查表输出应与逐字 ICU 繁转简结果一致")
        }

        // Explicit Traditional -> Simplified sanity checks
        XCTAssertEqual(PureReadCJKFolder.foldSimplifiedLengthPreserving("圖書館歷史記錄"), "图书馆历史记录")
        XCTAssertEqual(ReadingHighlight.foldSimplifiedLengthPreserving("紅樓夢與三國演義"), "红楼梦与三国演义")

        // Throughput check on ~60,000 CJK characters (must finish well under 0.5s; typically < 5ms)
        let block = "這是一段用於壓力測試的繁體長篇章節內容，涵蓋國學圖書館、歷史典故、風雲際會、開門見山與龍馬精神。"
        let largeText = String(repeating: block, count: 1200)
        let start = CFAbsoluteTimeGetCurrent()
        let foldedLarge = PureReadCJKFolder.foldSimplifiedLengthPreserving(largeText)
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        XCTAssertEqual(foldedLarge.utf16.count, largeText.utf16.count)
        XCTAssertTrue(foldedLarge.hasPrefix("这是一段用于压力测试的繁体长篇章节内容"))
        XCTAssertLessThan(elapsed, 0.5, "静态 1-to-1 繁简查表处理 ~6 万字耗时应远低于 0.5s，实际耗时 \(elapsed)s")
    }
}
