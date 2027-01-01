import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadFoundation
@testable import PureReadStorage

private struct RegressionUncheckedSendable<T>: @unchecked Sendable {
    let value: T
}

private struct ReviewRegressionBook: PureReadBookIdentity {
    let bookUrl: String
    let name: String
    let author: String
}

private final class ReviewRegressionMockRoute: Sendable {
    struct StreamOutcome: @unchecked Sendable {
        let response: HTTPURLResponse
        let data: Data
        let chunks: [(data: Data, delaySeconds: TimeInterval)]?
        let trailingError: Error?
        let trailingDelaySeconds: TimeInterval

        init(
            response: HTTPURLResponse,
            data: Data = Data(),
            chunks: [(data: Data, delaySeconds: TimeInterval)]? = nil,
            trailingError: Error? = nil,
            trailingDelaySeconds: TimeInterval = 0.015
        ) {
            self.response = response
            self.data = data
            self.chunks = chunks
            self.trailingError = trailingError
            self.trailingDelaySeconds = trailingDelaySeconds
        }
    }

    typealias Handler = @Sendable (URLRequest, Data?, Int, @escaping @Sendable () -> Bool) throws -> (HTTPURLResponse, Data)
    typealias StreamHandler = @Sendable (URLRequest, Data?, Int, @escaping @Sendable () -> Bool) throws -> StreamOutcome

    let host: String
    let baseURL: String
    let handlerBox = LockedBox<Handler?>(nil)
    let streamHandlerBox = LockedBox<StreamHandler?>(nil)
    let requestCountBox = LockedBox<Int>(0)
    let capturedBodiesBox = LockedBox<[Data]>([])
    let capturedURLsBox = LockedBox<[String]>([])

    init(host: String) {
        self.host = host
        self.baseURL = "https://\(host)/v1"
    }

    func reset() {
        handlerBox.value = nil
        streamHandlerBox.value = nil
        requestCountBox.value = 0
        capturedBodiesBox.value = []
        capturedURLsBox.value = []
    }

    func unregister() {
        ReviewRegressionMockURLProtocol.unregister(host: host)
    }
}

private final class ReviewRegressionMockURLProtocol: URLProtocol {
    private static let routesByHost = LockedBox<[String: ReviewRegressionMockRoute]>([:])

    static func register(host: String) -> ReviewRegressionMockRoute {
        let key = host.lowercased()
        let route = ReviewRegressionMockRoute(host: key)
        routesByHost.withLock { $0[key] = route }
        return route
    }

    static func unregister(host: String) {
        let key = host.lowercased()
        _ = routesByHost.withLock { $0.removeValue(forKey: key) }
    }

    private static func route(for request: URLRequest) -> ReviewRegressionMockRoute? {
        guard let host = request.url?.host?.lowercased() else { return nil }
        return routesByHost.withLock { $0[host] }
    }

    private let stoppedBox = LockedBox<Bool>(false)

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
        let req = request
        let body = Self.readRequestBody(req)
        guard let route = Self.route(for: req) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let callIndex = route.requestCountBox.withLock { count -> Int in
            let current = count
            count += 1
            return current
        }
        if let body {
            route.capturedBodiesBox.withLock { $0.append(body) }
        }
        if let urlStr = req.url?.absoluteString {
            route.capturedURLsBox.withLock { $0.append(urlStr) }
        }

        let protoBox = RegressionUncheckedSendable(value: self)
        let stoppedFlag = self.stoppedBox
        DispatchQueue.global(qos: .userInitiated).async {
            let proto = protoBox.value
            do {
                if let streamHandler = route.streamHandlerBox.value {
                    let outcome = try streamHandler(req, body, callIndex) {
                        stoppedFlag.value
                    }
                    if stoppedFlag.value {
                        proto.client?.urlProtocol(proto, didFailWithError: URLError(.cancelled))
                        return
                    }
                    proto.client?.urlProtocol(proto, didReceive: outcome.response, cacheStoragePolicy: .notAllowed)
                    if let chunks = outcome.chunks {
                        for chunk in chunks {
                            if chunk.delaySeconds > 0 {
                                Thread.sleep(forTimeInterval: chunk.delaySeconds)
                            }
                            if stoppedFlag.value {
                                proto.client?.urlProtocol(proto, didFailWithError: URLError(.cancelled))
                                return
                            }
                            if !chunk.data.isEmpty {
                                proto.client?.urlProtocol(proto, didLoad: chunk.data)
                            }
                        }
                    } else if !outcome.data.isEmpty {
                        proto.client?.urlProtocol(proto, didLoad: outcome.data)
                    }
                    if let trailingError = outcome.trailingError {
                        if outcome.trailingDelaySeconds > 0 {
                            Thread.sleep(forTimeInterval: outcome.trailingDelaySeconds)
                        }
                        if stoppedFlag.value {
                            proto.client?.urlProtocol(proto, didFailWithError: URLError(.cancelled))
                            return
                        }
                        proto.client?.urlProtocol(proto, didFailWithError: trailingError)
                    } else {
                        proto.client?.urlProtocolDidFinishLoading(proto)
                    }
                    return
                }
                guard let handler = route.handlerBox.value else {
                    proto.client?.urlProtocol(proto, didFailWithError: URLError(.badServerResponse))
                    return
                }
                let (response, data) = try handler(req, body, callIndex) {
                    stoppedFlag.value
                }
                if stoppedFlag.value {
                    proto.client?.urlProtocol(proto, didFailWithError: URLError(.cancelled))
                    return
                }
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                proto.client?.urlProtocol(proto, didLoad: data)
                proto.client?.urlProtocolDidFinishLoading(proto)
            } catch {
                proto.client?.urlProtocol(proto, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {
        stoppedBox.value = true
    }
}

final class PureReadAIReviewRegressionTests: XCTestCase {
    private struct RegressionEnv {
        let dir: URL
        let stack: PureReadStorageStack
        let session: URLSession
        let ai: PureReadAIService
        let mock: ReviewRegressionMockRoute
        let defaultsSuiteName: String

        var baseURL: String { mock.baseURL }

        func cleanup() {
            mock.unregister()
            UserDefaults(suiteName: defaultsSuiteName)?.removePersistentDomain(forName: defaultsSuiteName)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func makeEnv(
        prefix: String,
        retryBaseDelaySeconds: TimeInterval = 0.005
    ) throws -> RegressionEnv {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("main.sqlite"))

        let scopeID = UUID().uuidString.lowercased()
        let host = "mock-\(scopeID).reg.local"
        let suiteName = "pureread.reg.\(scopeID)"
        let mock = ReviewRegressionMockURLProtocol.register(host: host)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReviewRegressionMockURLProtocol.self]
        config.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: config)
        let ai = PureReadAIService(
            kvStore: stack.kv,
            session: session,
            retryBaseDelaySeconds: retryBaseDelaySeconds,
            keychainStore: PureReadKeychainStore(service: suiteName, useMemoryOnly: true),
            userDefaultsSuiteName: suiteName
        )
        return RegressionEnv(
            dir: dir,
            stack: stack,
            session: session,
            ai: ai,
            mock: mock,
            defaultsSuiteName: suiteName
        )
    }

    private static func makeHTTPResponse(
        url: URL,
        statusCode: Int = 200,
        contentType: String = "application/json",
        headers: [String: String] = [:]
    ) -> HTTPURLResponse {
        var allHeaders = headers
        allHeaders["Content-Type"] = contentType
        return HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: allHeaders
        )!
    }

    private static func makeSSEData(_ payloads: [[String: Any]], appendDone: Bool = true) throws -> Data {
        var lines: [String] = []
        for p in payloads {
            let json = try JSONSerialization.data(withJSONObject: p)
            if let str = String(data: json, encoding: .utf8) {
                lines.append("data: \(str)")
            }
        }
        if appendDone {
            lines.append("data: [DONE]")
        }
        return Data((lines.joined(separator: "\n\n") + "\n").utf8)
    }

    private static func makeJSONResponseData(content: String) throws -> Data {
        let obj: [String: Any] = [
            "choices": [
                ["message": ["role": "assistant", "content": content]]
            ],
            "usage": ["prompt_tokens": 50, "completion_tokens": 20]
        ]
        return try JSONSerialization.data(withJSONObject: obj)
    }

    private static func decodeJSON(_ data: Data?) -> [String: Any] {
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    // MARK: - 1. DeepSeek Reasoner Turn 2 保留同轮 reasoning_content（Item 7）

    // MARK: - 2. 流式 Holdback 防跨片剧透/PR_PATCH 泄露 + Studio DAG 端到端管线（Item 8）

    // MARK: - 3. God Mode consumedMaxOrd 冷启动初始化 + 5 大条件工具动态门控（Item 9 & Item 11）

    // MARK: - 4. Epoch Concurrency=2 严格有序提交 + MIN(first_ord) + 逐批 StateCard + 真实 chunk_id 共现（Item 11）

    // MARK: - 5. BookWikiMigrator 单事务原子性 + 保守别名水位 lastOrd + pr_book_ord_map 解析（Item 10）

    // MARK: - 6. BYOK 能力分档：独立于 mainModel、saveConfig 变更清理、24h TTL 与非工具 400 保护（Item 11）

    // MARK: - 7. 全路径指数退避 + 抖动重试（429/5xx/瞬态 URLError/Retry-After；绝不重试 401）

    func testFullPathAIJitterRetryOn4295xxAndTransientURLErrorNeverRetries401() async throws {
        let env = try makeEnv(prefix: "RegFullPathRetry", retryBaseDelaySeconds: 0.005)
        defer { env.cleanup() }

        try await env.ai.saveAPIKey("sk-reg-retry")
        try await env.ai.saveConfig(PureReadAIProviderConfig(
            baseURL: env.baseURL,
            model: "deepseek-chat",
            fastModel: "deepseek-chat"
        ))

        // 7.1 验证 retryDelaySeconds 上限封顶 12.0s 与 Retry-After 遵循
        let delayWithRetryAfter = PureReadAIService.retryDelaySeconds(attempt: 1, baseDelay: 0.5, retryAfterHeader: 2.5)
        XCTAssertGreaterThanOrEqual(delayWithRetryAfter, 2.5)
        XCTAssertLessThanOrEqual(delayWithRetryAfter, 12.0)
        let cappedDelay = PureReadAIService.retryDelaySeconds(attempt: 10, baseDelay: 2.0, retryAfterHeader: 30.0)
        XCTAssertEqual(cappedDelay, 12.0, accuracy: 0.001)

        // 7.2 sendRawMessages: 429(Retry-After) -> URLError.timedOut -> 200
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, callIdx, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            switch callIdx {
            case 0:
                return (Self.makeHTTPResponse(url: url, statusCode: 429, headers: ["Retry-After": "0.01"]), Data())
            case 1:
                throw URLError(.timedOut)
            default:
                return (Self.makeHTTPResponse(url: url), try Self.makeJSONResponseData(content: "raw-ok"))
            }
        }
        let rawResp = try await env.ai.sendRawMessages(system: "s", user: "u", taskKind: "t")
        XCTAssertEqual(rawResp, "raw-ok")
        XCTAssertEqual(env.mock.requestCountBox.value, 3)

        // 7.3 streamRequest: 首字节前 networkConnectionLost -> 503 -> 200 SSE
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, callIdx, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            if callIdx == 0 {
                throw URLError(.networkConnectionLost)
            } else if callIdx == 1 {
                return (Self.makeHTTPResponse(url: url, statusCode: 503), Data())
            }
            let sse = try Self.makeSSEData([
                ["choices": [["delta": ["content": "stream-ok"]]]],
                ["choices": [["delta": [:], "finish_reason": "stop"]]]
            ])
            return (Self.makeHTTPResponse(url: url, contentType: "text/event-stream"), sse)
        }
        let sReq = try await env.ai.streamCustomMessages(system: "s", user: "u", taskKind: "stream_test")
        var sText = ""
        for try await chunk in sReq { sText.append(chunk) }
        XCTAssertEqual(sText, "stream-ok")
        XCTAssertEqual(env.mock.requestCountBox.value, 3)

        // 7.4 streamCustomMessages: 408 -> 502 -> 200 SSE
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, callIdx, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            if callIdx == 0 {
                return (Self.makeHTTPResponse(url: url, statusCode: 408), Data())
            } else if callIdx == 1 {
                return (Self.makeHTTPResponse(url: url, statusCode: 502), Data())
            }
            let sse = try Self.makeSSEData([
                ["choices": [["delta": ["content": "custom-ok"]]]],
                ["choices": [["delta": [:], "finish_reason": "stop"]]]
            ])
            return (Self.makeHTTPResponse(url: url, contentType: "text/event-stream"), sse)
        }
        let sCustom = try await env.ai.streamCustomMessages(system: "s", user: "u", taskKind: "studio_test")
        var customText = ""
        for try await chunk in sCustom { customText.append(chunk) }
        XCTAssertEqual(customText, "custom-ok")
        XCTAssertEqual(env.mock.requestCountBox.value, 3)

        // 7.6 fetchAvailableModels & testConnection 重试
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, callIdx, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/models")!
            if callIdx == 0 {
                return (Self.makeHTTPResponse(url: url, statusCode: 429), Data())
            }
            let body = try JSONSerialization.data(withJSONObject: ["data": [["id": "deepseek-chat"], ["id": "gpt-4o"]]])
            return (Self.makeHTTPResponse(url: url), body)
        }
        let models = try await env.ai.fetchAvailableModels(baseURL: env.baseURL, apiKey: "sk-reg-retry")
        XCTAssertEqual(models, ["deepseek-chat", "gpt-4o"])
        let cachedModels = await env.ai.cachedAvailableModels()
        XCTAssertEqual(cachedModels, models)
        XCTAssertEqual(env.mock.requestCountBox.value, 2)

        env.mock.reset()
        env.mock.handlerBox.value = { req, _, callIdx, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            if callIdx == 0 {
                return (Self.makeHTTPResponse(url: url, statusCode: 500), Data())
            }
            return (Self.makeHTTPResponse(url: url), try Self.makeJSONResponseData(content: "ok"))
        }
        let latency = try await env.ai.testConnection(
            baseURL: env.baseURL,
            apiKey: "sk-reg-retry",
            model: "deepseek-chat"
        )
        XCTAssertGreaterThanOrEqual(latency, 0)
        XCTAssertEqual(env.mock.requestCountBox.value, 2)

        env.mock.reset()
        env.mock.handlerBox.value = { req, _, _, _ in
            (Self.makeHTTPResponse(url: req.url!), Data("<html>服务商登录页</html>".utf8))
        }
        do {
            _ = try await env.ai.testConnection(baseURL: env.baseURL, apiKey: "sk-reg-retry", model: "deepseek-chat")
            XCTFail("HTTP 200 没有模型回答时应判定探活失败")
        } catch PureReadAIError.invalidResponse {}

        // 7.7 绝不重试 401（1 次请求即失败抛出 httpError(401, ...)）
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, _, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            let data = Data(#"{"error":{"message":"invalid api key"}}"#.utf8)
            return (Self.makeHTTPResponse(url: url, statusCode: 401), data)
        }
        var captured401Error: Error?
        do {
            _ = try await env.ai.sendRawMessages(system: "s", user: "u", taskKind: "t")
            XCTFail("Expected HTTP 401 error")
        } catch {
            captured401Error = error
        }
        XCTAssertEqual(env.mock.requestCountBox.value, 1, "HTTP 401 绝不可触发重试")
        if let aiErr = captured401Error as? PureReadAIError, case let .httpError(code, _) = aiErr {
            XCTAssertEqual(code, 401)
        } else {
            XCTFail("Expected PureReadAIError.httpError(401, ...)")
        }
    }

    // MARK: - 8. 系统后台保活到期自动标记 wasPausedBySystem + 回前台自动续跑（Epoch + Legacy）

    // MARK: - 9. 单模型多轮工具调用清理过渡话术与 Holdback 净化器（Round 2 Fix 1）

    // MARK: - 10. 异构双模型终局综合剥离 reasoning_content + extra_forbidden 400 容错降级（Round 2 Fix 2）

    // MARK: - 11. 杜绝伪造 Int64(ord)+1 fallbackChunkID（Round 2 Fix 3）

    // MARK: - 12. L1 重跑清理过时 L1 产物并 100% 保留用户知识（Round 2 Fix 4）

    // MARK: - 13. SSE 心跳注释/空帧保活不断流重试（keep-alive + role-only delta + ECONNABORTED）

    func testSSEKeepAliveCommentsBeforePOSIXConnAbortedStillRetryAndProduceCleanAnswer() async throws {
        let env = try makeEnv(prefix: "RegSSEKeepAliveRetry", retryBaseDelaySeconds: 0.005)
        defer { env.cleanup() }

        try await env.ai.saveAPIKey("sk-reg-sse-keepalive")
        try await env.ai.saveConfig(PureReadAIProviderConfig(
            baseURL: env.baseURL,
            model: "deepseek-chat",
            fastModel: "deepseek-chat"
        ))

        env.mock.streamHandlerBox.value = { req, _, callIdx, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            if callIdx == 0 {
                let keepAliveAndRoleOnly = Data(
                    ": keep-alive\n\n: OPENROUTER PROCESSING\n\ndata: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n".utf8
                )
                return ReviewRegressionMockRoute.StreamOutcome(
                    response: Self.makeHTTPResponse(url: url, contentType: "text/event-stream"),
                    data: keepAliveAndRoleOnly,
                    trailingError: POSIXError(.ECONNABORTED),
                    trailingDelaySeconds: 0.015
                )
            }
            let sse = try Self.makeSSEData([
                ["choices": [["delta": ["content": "稳健重试成功"]]]],
                ["choices": [["delta": [:], "finish_reason": "stop"]]]
            ])
            return ReviewRegressionMockRoute.StreamOutcome(
                response: Self.makeHTTPResponse(url: url, contentType: "text/event-stream"),
                data: sse
            )
        }

        let stream = try await env.ai.streamCustomMessages(system: "s", user: "u", taskKind: "stream_test")
        var text = ""
        for try await chunk in stream {
            text.append(chunk)
        }
        XCTAssertEqual(env.mock.requestCountBox.value, 2)
        XCTAssertEqual(text, "稳健重试成功")

        env.mock.requestCountBox.value = 0
        let customStream = try await env.ai.streamCustomMessages(
            system: "sys",
            user: "usr",
            taskKind: "keepalive_test"
        )
        var customText = ""
        for try await chunk in customStream {
            customText.append(chunk)
        }
        XCTAssertEqual(env.mock.requestCountBox.value, 2)
        XCTAssertEqual(customText, "稳健重试成功")
    }

    // MARK: - 14. 嵌套 NSUnderlyingErrorKey POSIXError 重试与百科检索抖动重试

    func testWrappedUnderlyingPOSIXErrorRetriesDataRequest() async throws {
        let env = try makeEnv(prefix: "RegWrappedPOSIXAndWeb", retryBaseDelaySeconds: 0.005)
        defer { env.cleanup() }

        try await env.ai.saveAPIKey("sk-reg-wrapped-posix")
        try await env.ai.saveConfig(PureReadAIProviderConfig(
            baseURL: env.baseURL,
            model: "deepseek-chat",
            fastModel: "deepseek-chat"
        ))

        env.mock.reset()
        env.mock.handlerBox.value = { req, _, callIdx, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            if callIdx == 0 {
                let underlyingPOSIX = NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET), userInfo: nil)
                throw NSError(
                    domain: NSURLErrorDomain,
                    code: -1,
                    userInfo: [NSUnderlyingErrorKey: underlyingPOSIX]
                )
            }
            return (Self.makeHTTPResponse(url: url), try Self.makeJSONResponseData(content: "wrapped-posix-ok"))
        }

        let raw = try await env.ai.sendRawMessages(system: "s", user: "u", taskKind: "wrapped_posix")
        XCTAssertEqual(env.mock.requestCountBox.value, 2)
        XCTAssertEqual(raw, "wrapped-posix-ok")

    }

    // MARK: - 15. 后台瞬态断网自动保存断点进入可续跑 .paused 态而非死于 .failed

    // MARK: - 16. 过期后台令牌不得在回前台后误暂停正在运行的任务

    // MARK: - 17. buildAgenticURLRequest 省略推理/GPT-5 系列 temperature 并清理 Key/Model 空白

    func testBuildAgenticURLRequestOmitsTemperatureForReasoningAndGPT5Models() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://api.example.com/v1/chat/completions"))
        for model in ["gpt-5", "gpt-5-mini", "openai/gpt-5", "o1", "o3", "o4-mini", "  gpt-5-nano \n"] {
            let req = try PureReadAIService.buildAgenticURLRequest(
                endpointURL: endpoint,
                apiKey: "  sk-test-key \n",
                model: model,
                temperature: 0.7,
                reasoningEffort: nil,
                messages: [.user("hello")],
                toolsJSONData: nil,
                toolChoice: nil
            )
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-key")
            let body = try XCTUnwrap(req.httpBody)
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(obj["model"] as? String, model.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertNil(obj["temperature"], "模型 \(model) 不应携带 temperature 参数")
        }

        for model in ["deepseek-chat", "gpt-4o", "  claude-sonnet-4  "] {
            let req = try PureReadAIService.buildAgenticURLRequest(
                endpointURL: endpoint,
                apiKey: "sk-normal",
                model: model,
                temperature: 0.65,
                reasoningEffort: nil,
                messages: [.user("hello")],
                toolsJSONData: nil,
                toolChoice: nil
            )
            let body = try XCTUnwrap(req.httpBody)
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(obj["model"] as? String, model.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertEqual(obj["temperature"] as? Double ?? -1, 0.65, accuracy: 0.0001)
        }

        XCTAssertThrowsError(try PureReadAIService.buildAgenticURLRequest(
            endpointURL: endpoint,
            apiKey: "   \n\t  ",
            model: "deepseek-chat",
            temperature: 0.4,
            reasoningEffort: nil,
            messages: [.user("hello")],
            toolsJSONData: nil,
            toolChoice: nil
        )) { error in
            guard case PureReadAIError.missingAPIKey = error else {
                XCTFail("纯空白 API Key 应抛出 missingAPIKey，实际：\(error)")
                return
            }
        }
    }

    func testTrimmingAPIKeyAndModelInRawAndStreamingRequestsAndRejectingBlankKey() async throws {
        let env = try makeEnv(prefix: "RegTrimKeyModel", retryBaseDelaySeconds: 0.001)
        defer { env.cleanup() }

        // 纯空白 API Key 必须在发起网络请求前被拒绝
        try await env.ai.saveAPIKey("   \n\t ")
        try await env.ai.saveConfig(PureReadAIProviderConfig(baseURL: env.baseURL, model: " deepseek-chat "))
        env.mock.reset()
        do {
            _ = try await env.ai.sendRawMessages(system: "s", user: "u", taskKind: "trim_test")
            XCTFail("纯空白 Key 不应发起请求")
        } catch PureReadAIError.missingAPIKey {}
        do {
            _ = try await env.ai.streamCustomMessages(system: "s", user: "u", taskKind: "trim_stream")
            XCTFail("纯空白 Key 不应发起流式请求")
        } catch PureReadAIError.missingAPIKey {}
        XCTAssertEqual(env.mock.requestCountBox.value, 0)

        // 首尾带空白的 Key 与模型名在真实请求中必须被 trim
        try await env.ai.saveAPIKey("  sk-trimmed-key\n")
        try await env.ai.saveConfig(PureReadAIProviderConfig(
            baseURL: env.baseURL,
            model: "  deepseek-chat \n",
            fastModel: "  deepseek-fast  ",
            temperature: 0.85
        ))

        let capturedAuth = LockedBox<[String]>([])
        env.mock.handlerBox.value = { req, _, _, _ in
            capturedAuth.withLock { $0.append(req.value(forHTTPHeaderField: "Authorization") ?? "") }
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            return (Self.makeHTTPResponse(url: url), try Self.makeJSONResponseData(content: "ok"))
        }
        let raw = try await env.ai.sendRawMessages(system: "s", user: "u", taskKind: "trim_raw", useFastModel: false)
        XCTAssertEqual(raw, "ok")
        XCTAssertEqual(capturedAuth.value.last, "Bearer sk-trimmed-key")
        let rawPayload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(env.mock.capturedBodiesBox.value.last)) as? [String: Any]
        )
        XCTAssertEqual(rawPayload["model"] as? String, "deepseek-chat")

        // 流式问书与续读回顾也必须 trim Key/Model 并沿用用户温度滑块
        env.mock.reset()
        capturedAuth.value = []
        env.mock.streamHandlerBox.value = { req, _, _, _ in
            capturedAuth.withLock { $0.append(req.value(forHTTPHeaderField: "Authorization") ?? "") }
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            let sse = try Self.makeSSEData([
                ["choices": [["delta": ["content": "回答正文。"]]]],
                ["choices": [["delta": [:], "finish_reason": "stop"]]]
            ])
            return ReviewRegressionMockRoute.StreamOutcome(
                response: Self.makeHTTPResponse(url: url, contentType: "text/event-stream"),
                data: sse
            )
        }
        let store = PureReadInsightStore(rootURL: env.dir.appendingPathComponent("notes-temp"))
        let engine = PureReadCompanionEngine(service: env.ai, store: store)
        let source = PureReadChapterSource(bookTitle: "测试书", chapterTitles: ["第一章"]) { _ in "第一章正文。" }
        let askStream = try await engine.streamAsk(
            bookKey: "bk", question: "发生了什么？", selection: nil, source: source,
            anchor: .init(chapterIndex: 0, charOffset: 6), currentChapterText: "第一章正文。",
            history: [], allowSpeculation: false
        )
        for try await _ in askStream {}
        let recapStream = try await engine.streamRecap(
            bookKey: "bk", source: source, anchor: .init(chapterIndex: 0, charOffset: 6),
            tier: .brief, currentChapterText: "第一章正文。"
        )
        for try await _ in recapStream {}

        XCTAssertEqual(capturedAuth.value, ["Bearer sk-trimmed-key", "Bearer sk-trimmed-key"])
        XCTAssertEqual(env.mock.capturedBodiesBox.value.count, 2)
        for body in env.mock.capturedBodiesBox.value {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(obj["model"] as? String, "deepseek-chat")
            XCTAssertEqual(obj["temperature"] as? Double ?? -1, 0.85, accuracy: 0.0001)
        }
    }

    // MARK: - 18. 流式引用校验保留【追问】且联网页脚不丢失、不错渲染为追问按钮

    func testStreamingCitationVerificationPreservesFollowUpsAndWebFooter() async throws {
        let env = try makeEnv(prefix: "RegStreamCitationsFollowUpWeb", retryBaseDelaySeconds: 0.001)
        defer { env.cleanup() }

        try await env.ai.saveAPIKey("sk-stream-cite-followup")
        try await env.ai.saveConfig(PureReadAIProviderConfig(baseURL: env.baseURL, model: "deepseek-chat"))

        // Case A: 流式输出同时包含【引用】与【追问】
        env.mock.reset()
        env.mock.streamHandlerBox.value = { req, _, _, _ in
            let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
            let chunks = [
                "克莱恩晋升为占卜家[^1]。\n【引",
                "用】\n[^1] [C0] 第1章｜暴雨夜｜魔药入口微凉\n【追",
                "问】\n1. 占卜家有哪些能力？\n2. 邓恩为何推荐这条途径？"
            ]
            var payloads: [[String: Any]] = chunks.map { ["choices": [["delta": ["content": $0]]]] }
            payloads.append(["choices": [["delta": [:], "finish_reason": "stop"]]])
            return ReviewRegressionMockRoute.StreamOutcome(
                response: Self.makeHTTPResponse(url: url, contentType: "text/event-stream"),
                data: try Self.makeSSEData(payloads)
            )
        }
        let evidence: [PureReadAnchoredContext.Segment] = [
            .init(chapterIndex: 0, chapterTitle: "第1章｜暴雨夜", text: "魔药入口微凉，随后星辉浮现。")
        ]
        let streamA = try await env.ai.streamCustomMessages(
            system: "sys", user: "usr", taskKind: "问书", initialEvidence: evidence
        )
        var rawA = ""
        for try await chunk in streamA { rawA += chunk }
        let parsedA = PureReadCitedAnswer.parse(rawA, linkMarkers: true)
        XCTAssertTrue(parsedA.body.contains("克莱恩晋升为占卜家"))
        XCTAssertEqual(parsedA.citations.count, 1)
        XCTAssertEqual(parsedA.citations.first?.chapter, "第1章·暴雨夜")
        XCTAssertEqual(parsedA.citations.first?.quote, "魔药入口微凉")
        XCTAssertEqual(parsedA.followUps, ["占卜家有哪些能力？", "邓恩为何推荐这条途径？"])

        // Case B: 调用 search_web 后回答仅含【追问】（无【引用】），验证网页来源链接保留且不混入追问
        let source = PureReadChapterSource(bookTitle: "长安录", chapterTitles: ["第一章"]) { _ in "长安春试将近。" }
        let tools = PureReadCompanionTools(
            source: source, anchor: .init(chapterIndex: 0, charOffset: 7),
            currentChapterText: "长安春试将近。", insights: []
        )

        for hasWebSources in [true, false] {
            env.mock.reset()
            env.mock.streamHandlerBox.value = { req, body, _, _ in
                let url = req.url ?? URL(string: "\(env.baseURL)/chat/completions")!
                let bodyObj = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                if bodyObj["web_search_options"] != nil {
                    let payload: [String: Any]
                    if hasWebSources {
                        payload = [
                            "choices": [[
                                "message": [
                                    "role": "assistant",
                                    "content": "唐代进士科重诗赋策论。",
                                    "annotations": [[
                                        "type": "url_citation",
                                        "url_citation": ["url": "https://example.org/tang-exam"]
                                    ]]
                                ]
                            ]]
                        ]
                    } else {
                        payload = [
                            "choices": [[
                                "message": [
                                    "role": "assistant",
                                    "content": "无来源内容"
                                ]
                            ]]
                        ]
                    }
                    return ReviewRegressionMockRoute.StreamOutcome(
                        response: Self.makeHTTPResponse(url: url, contentType: "application/json"),
                        data: try JSONSerialization.data(withJSONObject: payload)
                    )
                }
                let messages = bodyObj["messages"] as? [[String: Any]] ?? []
                let alreadySearched = messages.contains { ($0["role"] as? String) == "tool" }
                if !alreadySearched {
                    let sse = try Self.makeSSEData([
                        ["choices": [["delta": [
                            "tool_calls": [[
                                "index": 0,
                                "id": "call_web_1",
                                "function": [
                                    "name": "search_web",
                                    "arguments": #"{"query":"唐代科举"}"#
                                ]
                            ]]
                        ]]]],
                        ["choices": [["delta": [:], "finish_reason": "tool_calls"]]]
                    ])
                    return ReviewRegressionMockRoute.StreamOutcome(
                        response: Self.makeHTTPResponse(url: url, contentType: "text/event-stream"),
                        data: sse
                    )
                }
                let finalSSE = try Self.makeSSEData([
                    ["choices": [["delta": ["content": "唐代科举常科以进士为重。\n【追问】\n1. 主角打算考哪一科？\n2. 放榜流程是怎样的？"]]]],
                    ["choices": [["delta": [:], "finish_reason": "stop"]]]
                ])
                return ReviewRegressionMockRoute.StreamOutcome(
                    response: Self.makeHTTPResponse(url: url, contentType: "text/event-stream"),
                    data: finalSSE
                )
            }

            let streamB = try await env.ai.streamCustomMessages(
                system: "sys", user: "唐代科举考什么？", taskKind: "问书",
                companionTools: tools, initialEvidence: [], webModel: ""
            )
            var rawB = ""
            for try await chunk in streamB { rawB += chunk }
            let parsedB = PureReadCitedAnswer.parse(rawB)
            XCTAssertEqual(parsedB.followUps, ["主角打算考哪一科？", "放榜流程是怎样的？"])
            if hasWebSources {
                XCTAssertTrue(parsedB.body.contains("网页来源　[example.org](https://example.org/tang-exam)"))
            } else {
                XCTAssertTrue(parsedB.body.contains("联网检索 · 未找到可靠来源"))
                XCTAssertFalse(parsedB.followUps.contains("联网检索 · 未找到可靠来源"))
            }
        }
    }

    // MARK: - 19. prepareSpeech / processOne 在途去重取消竞态（预取取消不得连累前台等待方）

    func testPrepareSpeechAndPreprocessPrefetchCancelDoNotAbortForegroundWaiter() async throws {
        let env = try makeEnv(prefix: "RegInFlightCancelRace", retryBaseDelaySeconds: 0.001)
        defer { env.cleanup() }

        try await env.ai.saveAPIKey("sk-inflight-race")
        try await env.ai.saveConfig(PureReadAIProviderConfig(baseURL: env.baseURL, model: "deepseek-chat"))
        let store = PureReadInsightStore(rootURL: env.dir.appendingPathComponent("notes-inflight"))
        let engine = PureReadCompanionEngine(service: env.ai, store: store)

        let chapterText = "第一段开篇交代背景。\n\n第二段角色在雨夜中推进主线并留下重要伏笔。\n\n第三段尾声收束。"
        let source = PureReadChapterSource(bookTitle: "测试书", chapterTitles: ["第一章"]) { _ in chapterText }

        // 19a. prepareSpeech：预取发起请求 -> 前台加入同一 key -> 预取取消 -> 前台必须顺利落盘且仅发 1 次请求
        let baseURL = env.baseURL
        let speechStarted = LockedBox(false)
        let releaseSpeech = LockedBox(false)
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, _, isStopped in
            speechStarted.value = true
            let deadline = Date().addingTimeInterval(2.0)
            while !releaseSpeech.value && !isStopped() && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
            if isStopped() { throw URLError(.cancelled) }
            let url = req.url ?? URL(string: "\(baseURL)/chat/completions")!
            return (Self.makeHTTPResponse(url: url), try Self.makeJSONResponseData(content: #"{"cuts":[],"polyphones":[]}"#))
        }

        let prefetchSpeech = Task {
            await engine.prepareSpeech(bookKey: "book-speech-1", source: source, chapter: 0)
        }
        let speechWaitDeadline = Date().addingTimeInterval(3.0)
        while !speechStarted.value && Date() < speechWaitDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(speechStarted.value, "预取精听请求应已启动")
        let foregroundSpeech = Task {
            await engine.prepareSpeech(bookKey: "book-speech-1", source: source, chapter: 0)
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        prefetchSpeech.cancel()
        _ = await prefetchSpeech.value
        releaseSpeech.value = true

        let fgSpeechError = await foregroundSpeech.value
        XCTAssertNil(fgSpeechError, "前台等待方不应失败，实际：\(fgSpeechError ?? "")")
        let savedSpeech = await store.speechInsight(bookKey: "book-speech-1", chapterIndex: 0)
        XCTAssertNotNil(savedSpeech, "预取取消后前台等待方仍应收到已落盘的精听标注")
        XCTAssertEqual(savedSpeech?.hasSpeechPlans(for: .full), true)
        XCTAssertEqual(env.mock.requestCountBox.value, 1, "共享在途请求应只发起 1 次网络调用")

        // 19b. prepareSpeech：预取独自取消后，紧接的前台请求应立即发起新请求并落盘
        let firstStarted = LockedBox(false)
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, callIdx, isStopped in
            if callIdx == 0 {
                firstStarted.value = true
                let deadline = Date().addingTimeInterval(2.0)
                while !isStopped() && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.005)
                }
                throw URLError(.cancelled)
            }
            let url = req.url ?? URL(string: "\(baseURL)/chat/completions")!
            return (Self.makeHTTPResponse(url: url), try Self.makeJSONResponseData(content: #"{"cuts":[],"polyphones":[]}"#))
        }

        let soloPrefetch = Task {
            await engine.prepareSpeech(bookKey: "book-speech-2", source: source, chapter: 0)
        }
        let soloWaitDeadline = Date().addingTimeInterval(3.0)
        while !firstStarted.value && Date() < soloWaitDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(firstStarted.value, "首次预取请求应已启动")
        soloPrefetch.cancel()
        _ = await soloPrefetch.value

        let immediateForeground = await engine.prepareSpeech(bookKey: "book-speech-2", source: source, chapter: 0)
        XCTAssertNil(immediateForeground)
        let savedSpeech2 = await store.speechInsight(bookKey: "book-speech-2", chapterIndex: 0)
        XCTAssertEqual(savedSpeech2?.hasSpeechPlans(for: .full), true)

        // 19c. processOne (preprocess)：预取取消不得让同章前台等待方收到 nil
        let notesStarted = LockedBox(false)
        let releaseNotes = LockedBox(false)
        env.mock.reset()
        env.mock.handlerBox.value = { req, _, _, isStopped in
            notesStarted.value = true
            let deadline = Date().addingTimeInterval(2.0)
            while !releaseNotes.value && !isStopped() && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
            if isStopped() { throw URLError(.cancelled) }
            let url = req.url ?? URL(string: "\(baseURL)/chat/completions")!
            return (Self.makeHTTPResponse(url: url), try Self.makeJSONResponseData(
                content: #"{"summary":"雨夜推进主线。","characters":[],"events":[]}"#
            ))
        }

        let prefetchNotes = Task {
            await engine.preprocess(bookKey: "book-notes-1", source: source, chapters: [0])
        }
        let notesWaitDeadline = Date().addingTimeInterval(3.0)
        while !notesStarted.value && Date() < notesWaitDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(notesStarted.value, "预取章节笔记请求应已启动")
        let foregroundNotes = Task {
            await engine.preprocess(bookKey: "book-notes-1", source: source, chapters: [0])
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        prefetchNotes.cancel()
        _ = await prefetchNotes.value
        releaseNotes.value = true

        let produced = await foregroundNotes.value
        XCTAssertEqual(produced.count, 1)
        XCTAssertEqual(produced.first?.summary, "雨夜推进主线。")
        let savedNote = await store.insight(bookKey: "book-notes-1", chapterIndex: 0)
        XCTAssertEqual(savedNote?.summary, "雨夜推进主线。")
        XCTAssertEqual(env.mock.requestCountBox.value, 1)
    }

    // MARK: - 20. prepareSpeech 流式分块增量回调、在途共享、结束后只保存一次与断流不重发

    func testPrepareSpeechStreamsPartialsSharesInFlightAndSavesOnce() async throws {
        let env = try makeEnv(prefix: "RegSpeechStream", retryBaseDelaySeconds: 0.001)
        defer { env.cleanup() }

        try await env.ai.saveAPIKey("sk-speech-stream")
        try await env.ai.saveConfig(PureReadAIProviderConfig(baseURL: env.baseURL, model: "deepseek-chat"))
        let storeDir = env.dir.appendingPathComponent("notes-speech-stream")
        let store = PureReadInsightStore(rootURL: storeDir)
        let engine = PureReadCompanionEngine(service: env.ai, store: store)

        let p2 = "路人甲点头附和着重复了刚才的客套话。"
        let p3 = "他在院中来回踱步思考了许久，对照地图上的记号反复核对，终于下定决心连夜动身前往京城去探查真相。"
        let p4 = "刘亨一行人随后离开山门。"
        let chapterText = ["开篇第一段交代时间地点。", p2, p3, p4, "尾声最后一段留下悬念。"].joined(separator: "\n")
        let source = PureReadChapterSource(bookTitle: "流式测试书", chapterTitles: ["第一章", "第二章"]) { _ in chapterText }

        func sseLine(_ payload: [String: Any]) throws -> Data {
            let json = try JSONSerialization.data(withJSONObject: payload)
            return Data("data: \(String(decoding: json, as: UTF8.self))\n\n".utf8)
        }

        let baseURL = env.baseURL
        let chunk1 = try sseLine(["choices": [["delta": ["reasoning_content": "先分析整章 {\"cuts\":[{\"p\":4,\"start\":\"刘亨一行\"}]}"]]]])
            + sseLine(["choices": [["delta": ["content": "<think>隐式思考</think>{\"cuts\":[{\"p\":2,\"start\":\"路人甲点头附和\"}]"]]]])
        let chunk2 = try sseLine(["choices": [["delta": ["content": ",\"briefs\":[{\"p\":3,\"start\":\"他在院中来回踱步\",\"text\":\"他核对地图后决定连夜去京城。\"}],\"polyphones\":[{\"word\":\"一行人\",\"reading\":\"yì xíng rén\",\"replacement\":\"一形人\"}]}"]]]])
            + sseLine(["choices": [["delta": [:] as [String: Any], "finish_reason": "stop"]], "usage": ["prompt_tokens": 120, "completion_tokens": 45]])
            + Data("data: [DONE]\n\n".utf8)

        env.mock.reset()
        env.mock.streamHandlerBox.value = { req, _, _, _ in
            let url = req.url ?? URL(string: "\(baseURL)/chat/completions")!
            let resp = Self.makeHTTPResponse(url: url, headers: ["Content-Type": "text/event-stream"])
            return ReviewRegressionMockRoute.StreamOutcome(
                response: resp,
                chunks: [
                    (data: chunk1, delaySeconds: 0.01),
                    (data: chunk2, delaySeconds: 0.60)
                ]
            )
        }

        let primaryPartials = LockedBox<[PureReadChapterInsight]>([])
        let latePartials = LockedBox<[PureReadChapterInsight]>([])
        let cancelledPartials = LockedBox<[PureReadChapterInsight]>([])

        let primaryTask = Task {
            await engine.prepareSpeech(
                bookKey: "book-stream-1",
                source: source,
                chapter: 0,
                mode: .concise
            ) { partial in
                primaryPartials.withLock { $0.append(partial) }
            }
        }

        // 等第一批 cuts 到达并触发首次 onPartial
        let firstDeadline = Date().addingTimeInterval(2.0)
        while primaryPartials.withLock({ $0.isEmpty }) && Date() < firstDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let firstSnapshot = primaryPartials.withLock { $0 }
        XCTAssertEqual(firstSnapshot.count, 1, "分块 1 到达后应立即触发一次累计回调")
        XCTAssertEqual(firstSnapshot.first?.speechCuts, [1: .padding])
        XCTAssertNil(firstSnapshot.first?.speechBriefs)
        // 累计结果绝不得提前写入 store
        let midStore = await store.speechInsight(bookKey: "book-stream-1", chapterIndex: 0)
        XCTAssertNil(midStore, "累计结果期间不得写入 store")

        // 后加入的等待方应立即拿到最新累计结果，并收到后续更新
        let lateTask = Task {
            await engine.prepareSpeech(
                bookKey: "book-stream-1",
                source: source,
                chapter: 0,
                mode: .concise
            ) { partial in
                latePartials.withLock { $0.append(partial) }
            }
        }
        // 再加入一个中途取消的等待方，取消后不得再收到后续回调
        let cancelledTask = Task {
            await engine.prepareSpeech(
                bookKey: "book-stream-1",
                source: source,
                chapter: 0,
                mode: .concise
            ) { partial in
                cancelledPartials.withLock { $0.append(partial) }
            }
        }
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(latePartials.withLock { $0.first?.speechCuts }, [1: .padding])
        let countBeforeCancel = cancelledPartials.withLock { $0.count }
        cancelledTask.cancel()
        _ = await cancelledTask.value

        let primaryErr = await primaryTask.value
        let lateErr = await lateTask.value
        XCTAssertNil(primaryErr)
        XCTAssertNil(lateErr)
        XCTAssertEqual(env.mock.requestCountBox.value, 1, "同章在途请求应共用 1 次网络请求")
        XCTAssertEqual(cancelledPartials.withLock { $0.count }, countBeforeCancel, "取消等待后不应再收到后续回调")

        // 校验请求体启用了 stream + stream_options.include_usage
        if let bodyData = env.mock.capturedBodiesBox.withLock({ $0.first }),
           let bodyObj = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
            XCTAssertEqual(bodyObj["stream"] as? Bool, true)
            let streamOpts = bodyObj["stream_options"] as? [String: Any]
            XCTAssertEqual(streamOpts?["include_usage"] as? Bool, true)
        } else {
            XCTFail("未捕获到流式请求体")
        }

        // 结束后完整结果落盘一次
        let savedOpt = await store.speechInsight(bookKey: "book-stream-1", chapterIndex: 0)
        let saved = try XCTUnwrap(savedOpt)
        XCTAssertEqual(saved.speechCuts, [1: .padding])
        XCTAssertEqual(saved.speechBriefs, [2: "他核对地图后决定连夜去京城。"])
        XCTAssertEqual(saved.polyphones.map(\.replacement), ["一形人"])
        let usage = await env.ai.loadUsageRecords().first(where: { $0.taskKind == "听书优化" })
        XCTAssertEqual(usage?.promptTokens, 120)
        XCTAssertEqual(usage?.completionTokens, 45)

        // 子场景：已收到内容后断流 -> 不重发、按失败处理、绝不把截断内容存盘
        env.mock.reset()
        env.mock.streamHandlerBox.value = { req, _, _, _ in
            let url = req.url ?? URL(string: "\(baseURL)/chat/completions")!
            let resp = Self.makeHTTPResponse(url: url, headers: ["Content-Type": "text/event-stream"])
            return ReviewRegressionMockRoute.StreamOutcome(
                response: resp,
                chunks: [(data: chunk1, delaySeconds: 0.01)],
                trailingError: URLError(.networkConnectionLost),
                trailingDelaySeconds: 0.05
            )
        }
        let brokenPartials = LockedBox<[PureReadChapterInsight]>([])
        let brokenErr = await engine.prepareSpeech(
            bookKey: "book-stream-1",
            source: source,
            chapter: 1,
            mode: .concise
        ) { partial in
            brokenPartials.withLock { $0.append(partial) }
        }
        XCTAssertNotNil(brokenErr, "收到内容后断流应按失败处理")
        XCTAssertEqual(env.mock.requestCountBox.value, 1, "已收到内容后断流不得重发")
        XCTAssertEqual(brokenPartials.withLock { $0.first?.speechCuts }, [1: .padding])
        let brokenSaved = await store.speechInsight(bookKey: "book-stream-1", chapterIndex: 1)
        XCTAssertNil(brokenSaved, "截断内容绝不得当完整结果存盘")
    }

}
