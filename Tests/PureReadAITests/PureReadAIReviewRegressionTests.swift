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
        let trailingError: Error?
        let trailingDelaySeconds: TimeInterval

        init(
            response: HTTPURLResponse,
            data: Data,
            trailingError: Error? = nil,
            trailingDelaySeconds: TimeInterval = 0.015
        ) {
            self.response = response
            self.data = data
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
                    if !outcome.data.isEmpty {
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

}
