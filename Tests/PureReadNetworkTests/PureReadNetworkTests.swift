import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadStorage
@testable import PureReadNetwork

private final class MockHTTPTransport: PureReadHTTPTransport, @unchecked Sendable {
    private let handler: @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse
    private let callCountBox = LockedBox(0)

    init(handler: @escaping @Sendable (PureReadHTTPRequest) async throws -> PureReadHTTPResponse) {
        self.handler = handler
    }

    var callCount: Int { callCountBox.value }

    func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        callCountBox.withLock { $0 += 1 }
        return try await handler(request)
    }
}

final class PureReadNetworkTests: XCTestCase {
    func testScopedCookieJarIsolatesSourcesHandlesExpiresCommaAndPersistsToKV() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadNetworkTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let stack = try PureReadStorageStack(url: tmpDir.appendingPathComponent("net.sqlite3"), readerCount: 2)
        defer { stack.pool.close() }

        let jar = PureReadScopedCookieJar(backingStore: stack.kv)
        let url = URL(string: "https://books.example.com/read/ch1")!

        await jar.storeResponseHeaders(
            [
                "Set-Cookie": "sid=sourceA_token; Path=/; Expires=Wed, 21 Oct 2099 07:28:00 GMT; Secure, theme=sepia; Path=/read"
            ],
            for: url,
            scopeID: "source-A"
        )
        await jar.storeResponseHeaders(
            ["Set-Cookie": "sid=sourceB_token; Path=/; Max-Age=3600"],
            for: url,
            scopeID: "source-B"
        )

        let headerA = await jar.cookieHeader(for: url, scopeID: "source-A")
        let headerB = await jar.cookieHeader(for: url, scopeID: "source-B")

        XCTAssertNotNil(headerA)
        XCTAssertTrue(headerA?.contains("sid=sourceA_token") == true)
        XCTAssertTrue(headerA?.contains("theme=sepia") == true)
        XCTAssertEqual(headerB, "sid=sourceB_token")

        // Secure cookie must not be sent over plain HTTP
        let httpURL = URL(string: "http://books.example.com/read/ch1")!
        let httpHeaderA = await jar.cookieHeader(for: httpURL, scopeID: "source-A")
        XCTAssertEqual(httpHeaderA, "theme=sepia")

        // New jar instance hydrates persisted cookies from KV store
        let hydratedJar = PureReadScopedCookieJar(backingStore: stack.kv)
        let rehydratedB = await hydratedJar.cookieHeader(for: url, scopeID: "source-B")
        XCTAssertEqual(rehydratedB, "sid=sourceB_token")

        // Clearing scope A does not affect scope B
        await hydratedJar.clear(scopeID: "source-A")
        let clearedA = await hydratedJar.cookieHeader(for: url, scopeID: "source-A")
        let intactB = await hydratedJar.cookieHeader(for: url, scopeID: "source-B")
        XCTAssertNil(clearedA)
        XCTAssertEqual(intactB, "sid=sourceB_token")
    }

    func testHostFlowControllerCapsConcurrencyAndOpensCircuitBreaker() async throws {
        let currentTime = LockedBox(Date())
        let controller = PureReadHostFlowController(
            configuration: .init(
                maxConcurrentPerHost: 2,
                minIntervalSeconds: 0,
                circuitFailureThreshold: 3,
                circuitOpenSeconds: 15
            ),
            nowProvider: { currentTime.value }
        )

        let active = LockedBox(0)
        let peak = LockedBox(0)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await controller.acquirePermit(for: "novel.example.com")
                    let nowActive = active.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    peak.withLock { $0 = max($0, nowActive) }
                    try await Task.sleep(nanoseconds: 25_000_000)
                    active.withLock { $0 -= 1 }
                    await controller.releasePermit(for: "novel.example.com")
                }
            }
            try await group.waitForAll()
        }
        XCTAssertLessThanOrEqual(peak.value, 2)

        // Record 3 consecutive 503 failures to open circuit
        for _ in 0..<3 {
            await controller.recordOutcome(for: "novel.example.com", statusCode: 503, latencySeconds: 0.4, failed: false)
        }
        do {
            try await controller.acquirePermit(for: "novel.example.com")
            XCTFail("Expected circuitOpen error")
        } catch let error as PureReadNetworkError {
            if case .circuitOpen(let host, _) = error {
                XCTAssertEqual(host, "novel.example.com")
            } else {
                XCTFail("Unexpected network error: \(error)")
            }
        }

        // Advance clock past circuitOpenSeconds -> half-open probe succeeds
        currentTime.withLock { $0 = $0.addingTimeInterval(20) }
        try await controller.acquirePermit(for: "novel.example.com")
        await controller.releasePermit(for: "novel.example.com")
    }

    func testMiddlewarePipelineComposesRetryCookieWAFAndDiagnostics() async throws {
        let url = URL(string: "https://waf.example.com/book/1")!
        let jar = PureReadScopedCookieJar()
        let flow = PureReadHostFlowController()
        let sink = PureReadInMemoryDiagnosticSink(maximumEntries: 20)
        let diagnostics = PureReadDiagnostics(sink: sink)

        let transport = MockHTTPTransport { req in
            let attemptCookie = req.urlRequest.value(forHTTPHeaderField: "Cookie") ?? ""
            if attemptCookie.contains("waf_pass=1") {
                return PureReadHTTPResponse(
                    data: Data("chapter-body-ok".utf8),
                    statusCode: 200,
                    headers: ["Content-Type": "text/plain; charset=utf-8"],
                    finalURL: url
                )
            }
            return PureReadHTTPResponse(
                data: Data("cf-challenge".utf8),
                statusCode: 403,
                headers: ["X-WAF": "challenge"],
                finalURL: url
            )
        }

        let wafMiddleware = PureReadWAFMiddleware(
            isChallenge: { $0.statusCode == 403 && $0.headers["X-WAF"] == "challenge" },
            resolveChallenge: { req, _ in
                await jar.setManualCookieHeader("waf_pass=1", for: url, scopeID: req.scopeID)
                var retried = req
                retried.urlRequest.setValue("waf_pass=1", forHTTPHeaderField: "Cookie")
                return try await transport.send(retried)
            }
        )

        let pipeline = PureReadNetworkPipeline(
            baseTransport: transport,
            middlewares: [
                PureReadDiagnosticsMiddleware(diagnostics: diagnostics),
                PureReadRetryMiddleware(baseDelaySeconds: 0.01),
                PureReadRateLimitMiddleware(flowController: flow),
                PureReadCookieMiddleware(cookieJar: jar),
                wafMiddleware
            ]
        )

        let request = PureReadHTTPRequest(urlRequest: URLRequest(url: url), scopeID: "waf-source", maxRetries: 1)
        let response = try await pipeline.send(request)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.decodedText, "chapter-body-ok")
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertFalse(diagnostics.recentEvents().isEmpty)

        // Verify PureReadSyncHTTPBridge works synchronously over async pipeline
        let bridge = PureReadSyncHTTPBridge(transport: pipeline)
        let syncResponse = try bridge.executeSync(request)
        XCTAssertEqual(syncResponse.statusCode, 200)
        XCTAssertEqual(syncResponse.decodedText, "chapter-body-ok")
    }

    func testLoopbackAndLinkLocalSSRFGuard() async {
        XCTAssertTrue(PureReadURLSessionTransport.isLoopbackOrLinkLocalHost("127.0.0.1"))
        XCTAssertTrue(PureReadURLSessionTransport.isLoopbackOrLinkLocalHost("localhost"))
        XCTAssertTrue(PureReadURLSessionTransport.isLoopbackOrLinkLocalHost("::1"))
        XCTAssertTrue(PureReadURLSessionTransport.isLoopbackOrLinkLocalHost("169.254.169.254"))
        XCTAssertFalse(PureReadURLSessionTransport.isLoopbackOrLinkLocalHost("example.com"))

        let transport = PureReadURLSessionTransport()
        let req = PureReadHTTPRequest(urlRequest: URLRequest(url: URL(string: "http://127.0.0.1:18765/upload")!))
        do {
            _ = try await transport.send(req)
            XCTFail("Expected SSRF loopback target to be blocked")
        } catch PureReadNetworkError.blockedDestination {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
