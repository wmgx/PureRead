import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// PureRead 自研 `URLSession` 基础传输层：
/// - 默认禁用 `URLSession` 全局隐式 Cookie 注入（由上层 `PureReadScopedCookieJar` 精准隔离接管）；
/// - 内置安全重定向控制：跨源重定向自动剥离 `Authorization` 与 `Cookie`，防止凭证泄露；
/// - 完整实现 `PureReadStreamingHTTPTransport`（同步单次请求 + 异步流式响应）。
public final class PureReadURLSessionTransport: NSObject, PureReadStreamingHTTPTransport, @unchecked Sendable {
    public struct Options: Equatable, Sendable {
        public static let defaultMobileBrowserUserAgent =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

        public var timeoutSeconds: TimeInterval
        public var maxRedirects: Int
        public var allowInsecureTLS: Bool
        public var blockLoopbackAndLinkLocal: Bool
        public var defaultUserAgent: String?

        public init(
            timeoutSeconds: TimeInterval = 30,
            maxRedirects: Int = 10,
            allowInsecureTLS: Bool = false,
            blockLoopbackAndLinkLocal: Bool = true,
            defaultUserAgent: String? = nil
        ) {
            self.timeoutSeconds = max(1, timeoutSeconds)
            self.maxRedirects = min(max(0, maxRedirects), 10)
            self.allowInsecureTLS = allowInsecureTLS
            self.blockLoopbackAndLinkLocal = blockLoopbackAndLinkLocal
            self.defaultUserAgent = defaultUserAgent
        }
    }

    private let options: Options
    private let session: URLSession
    private let delegateProxy: RedirectAndTrustDelegate

    public init(
        configuration: URLSessionConfiguration = .ephemeral,
        options: Options = .init()
    ) {
        self.options = options
        self.delegateProxy = RedirectAndTrustDelegate(allowInsecureTLS: options.allowInsecureTLS)
        let config = configuration.copy() as! URLSessionConfiguration
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = options.timeoutSeconds
        self.session = URLSession(configuration: config, delegate: delegateProxy, delegateQueue: nil)
        super.init()
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        try await sendInternal(request, redirectsRemaining: request.followRedirects ? options.maxRedirects : 0)
    }

    public func stream(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPStreamResponse {
        try Task.checkCancellation()
        let urlRequest = prepareURLRequest(request.urlRequest)
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse,
              let finalURL = http.url ?? urlRequest.url else {
            throw PureReadNetworkError.nonHTTPResponse
        }
        let headers = Self.normalizeHeaders(http.allHeaderFields)
        let expectedLength = http.expectedContentLength >= 0 ? http.expectedContentLength : nil
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    var buffer = Data()
                    buffer.reserveCapacity(16_384)
                    for try await byte in bytes {
                        buffer.append(byte)
                        if buffer.count >= 16_384 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty {
                        continuation.yield(buffer)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return PureReadHTTPStreamResponse(
            statusCode: http.statusCode,
            headers: headers,
            finalURL: finalURL,
            expectedContentLength: expectedLength,
            chunks: stream
        )
    }

    private func sendInternal(_ request: PureReadHTTPRequest, redirectsRemaining: Int) async throws -> PureReadHTTPResponse {
        try Task.checkCancellation()
        if let targetURL = request.urlRequest.url {
            try validateDestination(targetURL)
        }
        let urlRequest = prepareURLRequest(request.urlRequest)
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse,
              let finalURL = http.url ?? urlRequest.url else {
            throw PureReadNetworkError.nonHTTPResponse
        }
        let headers = Self.normalizeHeaders(http.allHeaderFields)

        if request.followRedirects,
           [301, 302, 303, 307, 308].contains(http.statusCode),
           let location = headers.first(where: { $0.key.caseInsensitiveCompare("Location") == .orderedSame })?.value,
           let nextURL = URL(string: location, relativeTo: finalURL)?.absoluteURL {
            guard redirectsRemaining > 0 else {
                throw PureReadNetworkError.tooManyRedirects(maxRedirects: options.maxRedirects)
            }
            var nextRequest = request
            var nextURLRequest = urlRequest
            nextURLRequest.url = nextURL
            if http.statusCode == 303 || ([301, 302].contains(http.statusCode) && nextURLRequest.httpMethod == "POST") {
                nextURLRequest.httpMethod = "GET"
                nextURLRequest.httpBody = nil
                nextURLRequest.setValue(nil, forHTTPHeaderField: "Content-Length")
                nextURLRequest.setValue(nil, forHTTPHeaderField: "Content-Type")
            }
            let sameOrigin = nextURL.host?.lowercased() == finalURL.host?.lowercased()
                && nextURL.scheme?.lowercased() == finalURL.scheme?.lowercased()
                && nextURL.port == finalURL.port
            if !sameOrigin {
                nextURLRequest.setValue(nil, forHTTPHeaderField: "Authorization")
                nextURLRequest.setValue(nil, forHTTPHeaderField: "Cookie")
            }
            nextURLRequest.setValue(nil, forHTTPHeaderField: "Host")
            nextRequest.urlRequest = nextURLRequest
            return try await sendInternal(nextRequest, redirectsRemaining: redirectsRemaining - 1)
        }

        return PureReadHTTPResponse(
            data: data,
            statusCode: http.statusCode,
            headers: headers,
            finalURL: finalURL,
            requestedCharset: request.requestedCharset,
            requestVariables: request.variables
        )
    }

    /// 校验目标 URL 协议合法性并默认拦截回环与链路本地 SSRF 地址。
    public static func isLoopbackOrLinkLocalHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if lower == "localhost" || lower.hasSuffix(".localhost") || lower == "::1" || lower == "0.0.0.0" || lower == "::" {
            return true
        }
        if lower.hasPrefix("127.") || lower.hasPrefix("169.254.") || lower.hasPrefix("fe80:") || lower.hasPrefix("::ffff:127.") || lower.hasPrefix("::ffff:169.254.") {
            return true
        }
        return false
    }

    private func validateDestination(_ url: URL) throws {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            throw PureReadNetworkError.invalidURL(url.absoluteString)
        }
        if options.blockLoopbackAndLinkLocal, let host = url.host, Self.isLoopbackOrLinkLocalHost(host) {
            throw PureReadNetworkError.blockedDestination(host)
        }
    }

    private func prepareURLRequest(_ original: URLRequest) -> URLRequest {
        var prepared = original
        if prepared.timeoutInterval <= 0 {
            prepared.timeoutInterval = options.timeoutSeconds
        }
        if let defaultUA = options.defaultUserAgent,
           prepared.value(forHTTPHeaderField: "User-Agent") == nil {
            prepared.setValue(defaultUA, forHTTPHeaderField: "User-Agent")
        }
        return prepared
    }

    private static func normalizeHeaders(_ raw: [AnyHashable: Any]) -> [String: String] {
        var headers: [String: String] = [:]
        headers.reserveCapacity(raw.count)
        for (key, value) in raw {
            headers[String(describing: key)] = String(describing: value)
        }
        return headers
    }
}

private final class RedirectAndTrustDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowInsecureTLS: Bool

    init(allowInsecureTLS: Bool) {
        self.allowInsecureTLS = allowInsecureTLS
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // 交由 PureReadURLSessionTransport 统一手动处理重定向（剥离跨源敏感头 & 保持作用域 Cookie）
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if allowInsecureTLS,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.performDefaultHandling, nil)
    }
}

/// 将任意异步 `PureReadHTTPTransport` 适配为同步 `PureReadSyncHTTPExecutor`（供 JS 规则桥接调用，避免阻塞协作线程池）。
public final class PureReadSyncHTTPBridge: PureReadSyncHTTPExecutor, Sendable {
    private let transport: any PureReadHTTPTransport
    private let defaultTimeoutSeconds: TimeInterval

    public init(
        transport: any PureReadHTTPTransport,
        defaultTimeoutSeconds: TimeInterval = 30
    ) {
        self.transport = transport
        self.defaultTimeoutSeconds = max(1, defaultTimeoutSeconds)
    }

    public func executeSync(_ request: PureReadHTTPRequest) throws -> PureReadHTTPResponse {
        if Task.isCancelled {
            throw CancellationError()
        }
        let semaphore = DispatchSemaphore(value: 0)
        let box = LockedBox<Result<PureReadHTTPResponse, Error>?>(nil)
        let transport = self.transport
        let task = Task.detached(priority: .userInitiated) {
            let outcome: Result<PureReadHTTPResponse, Error>
            do {
                outcome = .success(try await transport.send(request))
            } catch {
                outcome = .failure(error)
            }
            box.value = outcome
            semaphore.signal()
        }
        let timeout = max(1, request.urlRequest.timeoutInterval > 0 ? request.urlRequest.timeoutInterval : defaultTimeoutSeconds)
        let deadline = Date().addingTimeInterval(timeout + 1)
        // 分片等待以便响应 Task 取消，避免取消搜书后同步 JS 桥继续占死线程 31 秒。
        while true {
            if Task.isCancelled {
                task.cancel()
                throw CancellationError()
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                task.cancel()
                throw PureReadNetworkError.timeout(seconds: timeout)
            }
            let slice = min(0.25, remaining)
            if semaphore.wait(timeout: .now() + slice) == .success {
                break
            }
        }
        guard let result = box.value else {
            throw PureReadNetworkError.nonHTTPResponse
        }
        return try result.get()
    }
}

/// PureRead 标准网络栈装配器：一键组装 隔离 CookieJar + Per-Host 流控熔断 + 退避重试 + 可选无头 WebView 自动过盾 + 诊断日志。
public final class PureReadNetworkStack: Sendable {
    public let cookieJar: PureReadScopedCookieJar
    public let flowController: PureReadHostFlowController
    public let baseTransport: PureReadURLSessionTransport
    public let webViewRenderer: (any PureReadWebViewRenderer)?
    public let pipeline: PureReadNetworkPipeline
    public let syncExecutor: PureReadSyncHTTPBridge

    public init(
        cookieStore: (any PureReadKeyValueStore)? = nil,
        flowConfiguration: PureReadHostFlowController.Configuration = .init(),
        transportOptions: PureReadURLSessionTransport.Options = .init(),
        webViewRenderer: (any PureReadWebViewRenderer)? = nil,
        enableWebViewOverShield: Bool = false,
        extraMiddlewares: [any PureReadHTTPMiddleware] = []
    ) {
        let cookieJar = PureReadScopedCookieJar(backingStore: cookieStore)
        let flowController = PureReadHostFlowController(configuration: flowConfiguration)
        let baseTransport = PureReadURLSessionTransport(options: transportOptions)

        let resolvedRenderer: (any PureReadWebViewRenderer)?
        if let webViewRenderer {
            resolvedRenderer = webViewRenderer
        } else if enableWebViewOverShield {
            #if canImport(WebKit)
            resolvedRenderer = PureReadWKWebViewRenderer(
                cookieJar: cookieJar,
                defaultUserAgent: transportOptions.defaultUserAgent ?? PureReadURLSessionTransport.Options.defaultMobileBrowserUserAgent
            )
            #else
            resolvedRenderer = nil
            #endif
        } else {
            resolvedRenderer = nil
        }

        var middlewares: [any PureReadHTTPMiddleware] = [
            PureReadDiagnosticsMiddleware(),
            PureReadRetryMiddleware(),
            PureReadRateLimitMiddleware(flowController: flowController),
            PureReadCookieMiddleware(cookieJar: cookieJar)
        ]
        if let resolvedRenderer, enableWebViewOverShield {
            middlewares.append(PureReadWAFMiddleware.webViewOverShield(renderer: resolvedRenderer, cookieJar: cookieJar))
        }
        middlewares.append(contentsOf: extraMiddlewares)
        let pipeline = PureReadNetworkPipeline(baseTransport: baseTransport, middlewares: middlewares)

        self.cookieJar = cookieJar
        self.flowController = flowController
        self.baseTransport = baseTransport
        self.webViewRenderer = resolvedRenderer
        self.pipeline = pipeline
        self.syncExecutor = PureReadSyncHTTPBridge(transport: pipeline)
    }

    public func registerAsDefault() {
        PureReadNetworkRegistry.shared.register(
            transport: pipeline,
            streamingTransport: baseTransport,
            syncExecutor: syncExecutor,
            cookieJar: cookieJar,
            rateLimiter: flowController,
            webViewRenderer: webViewRenderer
        )
    }
}
