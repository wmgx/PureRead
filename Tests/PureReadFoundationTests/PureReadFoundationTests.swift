import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadStorage

private struct TestBookIdentity: PureReadBookIdentity {
    let bookUrl: String
    let name: String
    let author: String
}

final class PureReadFoundationTests: XCTestCase {
    func testPureJSONValueRoundTripAndCoercion() throws {
        let payload = #"{"title":"纯阅","chapters":120,"ratio":0.75,"enabled":true,"tags":["a","b"],"empty":null}"#
        let decoded = try PureJSONValue.decode(string: payload)
        XCTAssertEqual(decoded["title"]?.stringValue, "纯阅")
        XCTAssertEqual(decoded["chapters"]?.stringValue, "120")
        XCTAssertEqual(decoded["ratio"]?.doubleValue, 0.75)
        XCTAssertEqual(decoded["enabled"]?.boolValue, true)
        XCTAssertEqual(decoded["tags"]?.arrayValue?.count, 2)
        XCTAssertEqual(decoded["empty"], .null)

        let reencoded = try JSONEncoder().encode(decoded)
        let roundTripped = try PureJSONValue.decode(data: reencoded)
        XCTAssertEqual(roundTripped, decoded)
    }

    func testTextDecoderHandlesCharsetAndCachesResponse() {
        let html = "<html><head><meta charset=\"gbk\"></head><body>纯阅测试</body></html>"
        let gbk = PureReadTextDecoder.encoding(named: "gbk")!
        let gbkData = html.data(using: gbk)!
        let response = PureReadHTTPResponse(
            data: gbkData,
            statusCode: 200,
            headers: ["Content-Type": "text/html"],
            finalURL: URL(string: "https://example.com/chapter/1")!
        )

        XCTAssertTrue(response.decodedText.contains("纯阅测试"))
        XCTAssertEqual(response.decodedText, response.decodedText)
        XCTAssertEqual(response.headerValue(named: "content-type"), "text/html")
    }

    func testReadingHighlightMatchesProtocolBookIdentity() {
        let highlight = ReadingHighlight(
            bookUrl: "https://example.com/book/42",
            bookName: "测试书籍",
            bookAuthor: "作者甲",
            chapterIndex: 10,
            chapterTitle: "第10章 启程",
            startOffset: 0,
            length: 4,
            quote: "测试划线"
        )
        let matching = TestBookIdentity(bookUrl: "https://example.com/book/42", name: "测试书籍", author: "作者甲")
        let fallbackByMeta = TestBookIdentity(bookUrl: "https://other.com/book/99", name: "测试书籍", author: "作者甲")
        let other = TestBookIdentity(bookUrl: "https://other.com/book/100", name: "另一本书", author: "其他作者")

        XCTAssertTrue(highlight.matches(book: matching))
        XCTAssertTrue(highlight.matches(book: fallbackByMeta))
        XCTAssertFalse(highlight.matches(book: other))
        XCTAssertTrue(highlight.matches(book: matching, chapterIndex: 10, chapterTitle: "第十章 启程"))
    }

    func testAdaptiveSourceScoringPolicyRanksFastHealthySourcesFirst() {
        let policy = PureReadDefaultSourceScoringPolicy(failureCooldownSeconds: 300)
        let now = Date()

        var fastHealthy = PureReadSourceTelemetry(sourceID: "fast")
        fastHealthy.record(succeeded: true, latencySeconds: 0.35, resultCount: 8, now: now.addingTimeInterval(-60))

        var slowHealthy = PureReadSourceTelemetry(sourceID: "slow")
        slowHealthy.record(succeeded: true, latencySeconds: 4.5, resultCount: 5, now: now.addingTimeInterval(-60))

        var failing = PureReadSourceTelemetry(sourceID: "failing")
        failing.record(succeeded: false, latencySeconds: 2.0, resultCount: 0, now: now.addingTimeInterval(-30))
        failing.record(succeeded: false, latencySeconds: 2.0, resultCount: 0, now: now.addingTimeInterval(-10))

        let fastScore = policy.priorityScore(for: "fast", telemetry: fastHealthy, isPreferred: false, now: now)
        let slowScore = policy.priorityScore(for: "slow", telemetry: slowHealthy, isPreferred: false, now: now)
        let failScore = policy.priorityScore(for: "failing", telemetry: failing, isPreferred: false, now: now)
        let preferredScore = policy.priorityScore(for: "slow", telemetry: slowHealthy, isPreferred: true, now: now)

        XCTAssertGreaterThan(fastScore, slowScore)
        XCTAssertGreaterThan(slowScore, failScore)
        XCTAssertGreaterThan(preferredScore, fastScore)
    }

    func testDiagnosticsSinkRoutingAndPureReadStorageStackBootstrap() async throws {
        let sink = PureReadInMemoryDiagnosticSink(maximumEntries: 10)
        let diagnostics = PureReadDiagnostics(sink: sink)
        diagnostics.record(.warning, category: "core", message: "protocol routing works")

        let events = diagnostics.recentEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.level, .warning)
        XCTAssertEqual(events.first?.category, "core")

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let stack = try PureReadStorageStack(url: tmpDir.appendingPathComponent("pureread.sqlite3"), readerCount: 2)
        defer { stack.pool.close() }

        let health = try await stack.pool.healthSnapshot()
        XCTAssertTrue(health.walEnabled)
        XCTAssertEqual(health.readerPoolSize, 2)
    }

    func testDiagnosticsRedactsBearerAndAPIKeySecrets() {
        let raw = "Authorization: Bearer sk-live-1234567890abcdef api_key=my_secret_key_999 password=\"hunter22\""
        let redacted = PureReadDiagnostics.redactSensitive(raw)
        XCTAssertFalse(redacted.contains("sk-live-1234567890abcdef"))
        XCTAssertFalse(redacted.contains("my_secret_key_999"))
        XCTAssertFalse(redacted.contains("hunter22"))
        XCTAssertTrue(redacted.contains("[REDACTED]"))
    }

    func testPersistentDiagnosticSinkSurvivesRestartToleratesTruncatedLineAndCompacts() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pr-diag-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let suiteName = "pureread.test.diag.persist.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        do {
            let sink = PureReadPersistentDiagnosticSink(directoryURL: tmpDir, maximumEntries: 15, mirrorToOSLog: false)
            let diag = PureReadDiagnostics(sink: sink, userDefaultsSuiteName: suiteName)
            for idx in 1...35 {
                diag.record(idx % 5 == 0 ? .error : .info, category: "reader", message: "step-\(idx)")
            }
            XCTAssertEqual(diag.recentEvents().count, 15)
            XCTAssertEqual(diag.recentEvents().first?.message, "step-35")
            XCTAssertEqual(diag.recentEvents().last?.message, "step-21")

            // 模拟进程崩溃瞬间写入的半行损坏 JSON
            let handle = try FileHandle(forWritingTo: sink.fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("{\"truncated_crash_line\":".utf8))
            try handle.close()
        }

        // 模拟 App 重启后重新初始化持久化日志槽
        let reloadedSink = PureReadPersistentDiagnosticSink(directoryURL: tmpDir, maximumEntries: 15, mirrorToOSLog: false)
        let reloadedEvents = reloadedSink.recentEvents()
        XCTAssertEqual(reloadedEvents.count, 15)
        XCTAssertEqual(reloadedEvents.first?.message, "step-35")
        XCTAssertEqual(reloadedEvents.last?.message, "step-21")

        let exported = PureReadDiagnostics.formatEventsForExport(reloadedEvents, header: "PureRead Header")
        XCTAssertTrue(exported.contains("PureRead Header"))
        XCTAssertTrue(exported.contains("[ERROR] [reader] step-35"))

        reloadedSink.clear()
        XCTAssertTrue(reloadedSink.recentEvents().isEmpty)
        let afterClear = PureReadPersistentDiagnosticSink(directoryURL: tmpDir, maximumEntries: 15, mirrorToOSLog: false)
        XCTAssertTrue(afterClear.recentEvents().isEmpty)
    }

    func testDiagnosticsAlwaysRecordBypassesDisabledToggle() {
        let key = "pureread.diagnosticsEnabled"
        let suiteName = "pureread.diag.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: key)

        let sink = PureReadInMemoryDiagnosticSink(maximumEntries: 10)
        let diag = PureReadDiagnostics(sink: sink, userDefaultsSuiteName: suiteName)
        diag.record(.info, category: "network", message: "routine event ignored")
        diag.record(.error, category: "crash", message: "fatal crash captured", preserveFullMessage: true, alwaysRecord: true)

        let events = diag.recentEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.category, "crash")
        XCTAssertEqual(events.first?.message, "fatal crash captured")
    }
}
