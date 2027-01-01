import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 可插拔 HTTP 中间件管线（洋葱模型）：
/// 典型链路：`Diagnostics → Retry → RateLimit/CircuitBreaker → ScopedCookie → WAF → Transport`
public final class PureReadNetworkPipeline: PureReadHTTPTransport, @unchecked Sendable {
    private let baseTransport: any PureReadHTTPTransport
    private let middlewares: [any PureReadHTTPMiddleware]

    public init(
        baseTransport: any PureReadHTTPTransport,
        middlewares: [any PureReadHTTPMiddleware] = []
    ) {
        self.baseTransport = baseTransport
        self.middlewares = middlewares
    }

    public func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        var next: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse = { req in
            try await self.baseTransport.send(req)
        }
        for middleware in middlewares.reversed() {
            let downstream = next
            next = { req in
                try await middleware.intercept(req, next: downstream)
            }
        }
        return try await next(request)
    }
}

/// 作用域隔离 Cookie 中间件：自动附加当前书源作用域 Cookie 并吸收响应 `Set-Cookie`。
public struct PureReadCookieMiddleware: PureReadHTTPMiddleware, Sendable {
    private let cookieJar: any PureReadCookieJar

    public init(cookieJar: any PureReadCookieJar) {
        self.cookieJar = cookieJar
    }

    public func intercept(
        _ request: PureReadHTTPRequest,
        next: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse
    ) async throws -> PureReadHTTPResponse {
        var outbound = request
        if let url = outbound.urlRequest.url,
           outbound.urlRequest.value(forHTTPHeaderField: "Cookie") == nil,
           let cookieHeader = await cookieJar.cookieHeader(for: url, scopeID: outbound.scopeID) {
            outbound.urlRequest.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let response = try await next(outbound)
        await cookieJar.storeResponseHeaders(response.headers, for: response.finalURL, scopeID: outbound.scopeID)
        return response
    }
}

/// Per-Host 并发/速率流控与熔断中间件。
public struct PureReadRateLimitMiddleware: PureReadHTTPMiddleware, Sendable {
    private let flowController: PureReadHostFlowController

    public init(flowController: PureReadHostFlowController) {
        self.flowController = flowController
    }

    public func intercept(
        _ request: PureReadHTTPRequest,
        next: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse
    ) async throws -> PureReadHTTPResponse {
        guard !request.bypassRateLimit, let host = request.urlRequest.url?.host, !host.isEmpty else {
            return try await next(request)
        }
        try await flowController.acquirePermit(for: host)
        let started = Date()
        do {
            let response = try await next(request)
            let latency = Date().timeIntervalSince(started)
            await flowController.releasePermit(for: host)
            await flowController.recordOutcome(
                for: host,
                statusCode: response.statusCode,
                latencySeconds: latency,
                failed: false
            )
            return response
        } catch {
            let latency = Date().timeIntervalSince(started)
            await flowController.releasePermit(for: host)
            let statusCode: Int?
            if case PureReadNetworkError.httpStatus(let code, _, _) = error {
                statusCode = code
            } else {
                statusCode = nil
            }
            await flowController.recordOutcome(
                for: host,
                statusCode: statusCode,
                latencySeconds: latency,
                failed: true
            )
            throw error
        }
    }
}

/// 瞬态失败指数退避重试中间件（仅针对 429/502/503/504 与网络抖动，遵循 `request.maxRetries`）。
public struct PureReadRetryMiddleware: PureReadHTTPMiddleware, Sendable {
    private let baseDelaySeconds: TimeInterval

    public init(baseDelaySeconds: TimeInterval = 0.25) {
        self.baseDelaySeconds = max(0.01, baseDelaySeconds)
    }

    public func intercept(
        _ request: PureReadHTTPRequest,
        next: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse
    ) async throws -> PureReadHTTPResponse {
        let maxRetries = min(max(0, request.maxRetries), 5)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let response = try await next(request)
                if attempt < maxRetries, Self.isRetryableStatus(response.statusCode) {
                    attempt += 1
                    try await sleepBackoff(attempt: attempt)
                    continue
                }
                return response
            } catch {
                if attempt < maxRetries, Self.isRetryableError(error) {
                    attempt += 1
                    try await sleepBackoff(attempt: attempt)
                    continue
                }
                throw error
            }
        }
    }

    private func sleepBackoff(attempt: Int) async throws {
        let delay = min(4.0, baseDelaySeconds * pow(2.0, Double(attempt - 1)))
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }

    private static func isRetryableStatus(_ code: Int) -> Bool {
        code == 429 || code == 502 || code == 503 || code == 504
    }

    private static func isRetryableError(_ error: Error) -> Bool {
        if let netError = error as? PureReadNetworkError {
            if case .httpStatus(let code, _, _) = netError {
                return isRetryableStatus(code)
            }
            if case .timeout = netError { return true }
            return false
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet:
                return true
            default:
                return false
            }
        }
        return false
    }
}

/// 常见 WAF / Cloudflare / JS-Cookie 挑战页识别器。
public enum PureReadWAFDetector {
    private static let challengeMarkers: [String] = [
        "cf-browser-verification",
        "just a moment",
        "challenge-platform",
        "_cf_chl_",
        "attention required! | cloudflare",
        "ddos-guard",
        "checking your browser",
        "正在检查您的浏览器",
        "安全检查中",
        "__jsl_clearance",
        "acw_sc__v2",
        "cdn-cgi/challenge-platform"
    ]

    public static func isChallengeHTML(_ html: String) -> Bool {
        let preview = String(html.prefix(6_000)).lowercased()
        if challengeMarkers.contains(where: { preview.contains($0) }) {
            return true
        }
        // 典型小型 JS Cookie 跳转挑战页（体积小、含 script 设置 document.cookie 并刷新/跳转）
        if html.utf8.count < 8_192,
           preview.contains("<script"),
           preview.contains("document.cookie"),
           (preview.contains("location.reload") || preview.contains("location.href") || preview.contains("window.location")) {
            return true
        }
        return false
    }

    public static func isChallengeResponse(_ response: PureReadHTTPResponse) -> Bool {
        let contentType = response.headerValue(named: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("application/json") || contentType.contains("image/") {
            return false
        }
        let code = response.statusCode
        let text = response.decodedText
        if code == 521 || code == 202 {
            let preview = String(text.prefix(4_000)).lowercased()
            if preview.contains("web server is down") {
                return false
            }
            return isChallengeHTML(text) || preview.contains("<script")
        }
        if code == 403 || code == 429 || code == 503 {
            return isChallengeHTML(text)
        }
        if code == 200 {
            return isChallengeHTML(text)
        }
        return false
    }
}

/// 可插拔 WAF / 反爬挑战拦截中间件（将过盾能力解耦为标准网络层插件）。
public struct PureReadWAFMiddleware: PureReadHTTPMiddleware, Sendable {
    public typealias Detector = @Sendable (PureReadHTTPResponse) -> Bool
    public typealias Resolver = @Sendable (PureReadHTTPRequest, PureReadHTTPResponse) async throws -> PureReadHTTPResponse?

    private let isChallenge: Detector
    private let resolveChallenge: Resolver

    public init(
        isChallenge: @escaping Detector,
        resolveChallenge: @escaping Resolver
    ) {
        self.isChallenge = isChallenge
        self.resolveChallenge = resolveChallenge
    }

    /// 标准无头 WebView 自动过盾工厂：识别到挑战页后静默拉起 `renderer` 执行 JS 校验并回写 Cookie，随后返回解锁后的响应。
    public static func webViewOverShield(
        renderer: any PureReadWebViewRenderer,
        cookieJar: (any PureReadCookieJar)? = nil
    ) -> PureReadWAFMiddleware {
        PureReadWAFMiddleware(
            isChallenge: { response in
                PureReadWAFDetector.isChallengeResponse(response)
            },
            resolveChallenge: { request, response in
                guard let url = request.urlRequest.url else { return nil }
                let method = (request.urlRequest.httpMethod ?? "GET").uppercased()
                let headers = request.urlRequest.allHTTPHeaderFields ?? [:]
                let renderReq = PureReadWebViewRenderRequest(
                    url: url,
                    headers: headers,
                    timeoutSeconds: min(max(request.timeoutOverride ?? 15, 8), 20),
                    scopeID: request.scopeID,
                    waitForChallengeClearance: true
                )
                guard let rendered = try? await renderer.render(renderReq) else {
                    return nil
                }
                if let jar = cookieJar ?? PureReadNetworkRegistry.shared.cookieJar,
                   let cookieHeader = rendered.cookieHeader,
                   !cookieHeader.isEmpty {
                    await jar.setManualCookieHeader(cookieHeader, for: rendered.finalURL, scopeID: request.scopeID)
                }
                // 若原请求是 GET 且渲染结果已摆脱挑战页，直接返回解锁后的 DOM；否则交回调用方重试或保留原响应
                if method == "GET", !rendered.html.isEmpty, !PureReadWAFDetector.isChallengeHTML(rendered.html) {
                    var respHeaders = response.headers
                    respHeaders["Content-Type"] = "text/html; charset=utf-8"
                    return PureReadHTTPResponse(
                        data: Data(rendered.html.utf8),
                        statusCode: 200,
                        headers: respHeaders,
                        finalURL: rendered.finalURL,
                        requestedCharset: "utf-8",
                        requestVariables: request.variables
                    )
                }
                return nil
            }
        )
    }

    public func intercept(
        _ request: PureReadHTTPRequest,
        next: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse
    ) async throws -> PureReadHTTPResponse {
        let response = try await next(request)
        guard isChallenge(response) else { return response }
        if let resolved = try await resolveChallenge(request, response) {
            return resolved
        }
        return response
    }
}

/// 诊断日志中间件：零耦合记录网络请求耗时、状态码和失败原因至 `PureReadDiagnostics`。
public struct PureReadDiagnosticsMiddleware: PureReadHTTPMiddleware, Sendable {
    private let diagnostics: PureReadDiagnostics

    public init(diagnostics: PureReadDiagnostics = .shared) {
        self.diagnostics = diagnostics
    }

    public func intercept(
        _ request: PureReadHTTPRequest,
        next: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse
    ) async throws -> PureReadHTTPResponse {
        let started = Date()
        let method = request.urlRequest.httpMethod ?? "GET"
        let host = request.urlRequest.url?.host ?? "unknown"
        do {
            let response = try await next(request)
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            diagnostics.record(
                response.statusCode >= 400 ? .warning : .info,
                category: "network",
                message: "\(method) \(host) -> HTTP \(response.statusCode) (\(elapsedMs)ms)"
            )
            return response
        } catch {
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            diagnostics.record(
                .error,
                category: "network",
                message: "\(method) \(host) -> \(error.localizedDescription) (\(elapsedMs)ms)"
            )
            throw error
        }
    }
}
