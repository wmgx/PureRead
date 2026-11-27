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
