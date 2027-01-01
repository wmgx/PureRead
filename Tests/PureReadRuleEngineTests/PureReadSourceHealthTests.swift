import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadNetwork
@testable import PureReadSearch
@testable import PureReadModels
@testable import PureReadRuleEngine

private struct MockRouteResponse: Sendable {
    var html: String = ""
    var statusCode: Int = 200
    var delayNanoseconds: UInt64 = 0
    var error: PureReadNetworkError? = nil
}

private final class MockHealthTransport: PureReadHTTPTransport, @unchecked Sendable {
    private let routes: [String: MockRouteResponse]
    private let activeCount = LockedBox(0)
    private let peakCount = LockedBox(0)
    private let launchedHostsBox = LockedBox<[String]>([])

    init(routes: [String: MockRouteResponse]) {
        self.routes = routes
    }

    var peakConcurrentRequests: Int { peakCount.value }
    var launchedHosts: [String] { launchedHostsBox.value }

    func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        let url = request.urlRequest.url!
        if let host = url.host?.lowercased() {
            launchedHostsBox.withLock { $0.append(host) }
        }
        let cur = activeCount.withLock { c -> Int in c += 1; return c }
        peakCount.withLock { $0 = max($0, cur) }
        defer { activeCount.withLock { $0 -= 1 } }

        let route = routes[url.absoluteString] ?? MockRouteResponse(html: "", statusCode: 404)
        if route.delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: route.delayNanoseconds)
        }
        if let error = route.error {
            throw error
        }
        return PureReadHTTPResponse(
            data: Data(route.html.utf8),
            statusCode: route.statusCode,
            headers: ["Content-Type": "text/html; charset=utf-8"],
            finalURL: url
        )
    }
}

final class PureReadSourceHealthTests: XCTestCase {
    private func makeSource(
        url: String,
        name: String,
        enabled: Bool = true,
        weight: Int = 0
    ) -> PureReadBookSource {
        PureReadBookSource(
            bookSourceUrl: url,
            bookSourceName: name,
            enabled: enabled,
            weight: weight,
            searchUrl: "/search?q={{key}}&p={{page}}",
            ruleSearch: PureReadSearchRule(
                bookList: "class.row",
                name: "tag.a.0@text",
                author: "class.author.0@text",
                bookUrl: "tag.a.0@href"
            ),
            ruleToc: PureReadTocRule(
                chapterList: "class.ch",
                chapterName: "tag.a@text",
                chapterUrl: "tag.a@href"
            ),
            ruleContent: PureReadContentRule(
                content: "id.body@text"
            )
        )
    }

    func testSearchStreamDeliversFastSourceBeforeSlowSourceFinishesAndEnforcesTimeout() async {
        let fast = makeSource(url: "https://fast.test", name: "快源")
        let slow = makeSource(url: "https://slow.test", name: "慢源")
        let disabled = makeSource(url: "https://disabled.test", name: "禁用源", enabled: false)

        let transport = MockHealthTransport(routes: [
            "https://fast.test/search?q=%E9%9D%92%E5%B1%B1&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/b/1">青山快讯</a><span class="author">甲</span></div>"#,
                delayNanoseconds: 10_000_000
            ),
            "https://slow.test/search?q=%E9%9D%92%E5%B1%B1&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/b/2">青山慢录</a><span class="author">乙</span></div>"#,
                delayNanoseconds: 220_000_000
            )
        ])

        let telemetryStore = PureReadTelemetryStore()
        let scheduler = PureReadAdaptiveSearchScheduler(telemetryStore: telemetryStore)
        let service = PureReadBookSourceService(transport: transport, scheduler: scheduler)

        let started = Date()
        var arrivalOrder: [String] = []
        var firstArrivalSeconds: TimeInterval = 0
        var totalHits = 0

        let stream = service.searchStream(
            keyword: "青山",
            sources: [slow, fast, disabled],
            maxConcurrency: 4,
            perSourceTimeoutSeconds: 5
        )
        for await outcome in stream {
            if arrivalOrder.isEmpty {
                firstArrivalSeconds = Date().timeIntervalSince(started)
            }
            arrivalOrder.append(outcome.sourceID)
            totalHits += outcome.payload.count
        }
        let totalElapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(arrivalOrder, ["https://fast.test", "https://slow.test"], "Fast source must arrive incrementally before slow source completes")
        XCTAssertEqual(totalHits, 2)
        XCTAssertLessThan(firstArrivalSeconds, totalElapsed - 0.10, "First stream result should arrive noticeably before slow tail completes")

        // Verify telemetryStore was preserved and updated even when custom maxConcurrency/timeout overrides were passed
        let fastTelemetry = await telemetryStore.telemetry(for: "https://fast.test")
        XCTAssertEqual(fastTelemetry?.successCount, 1)

        // Verify perSourceTimeoutSeconds cancels hanging search source promptly
        let hang = makeSource(url: "https://hang.test", name: "卡死源")
        let hangTransport = MockHealthTransport(routes: [
            "https://hang.test/search?q=%E9%9D%92%E5%B1%B1&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/b/9">不会到达</a></div>"#,
                delayNanoseconds: 20_000_000_000
            )
        ])
        let hangService = PureReadBookSourceService(transport: hangTransport)
        let timeoutStart = Date()
        var hangOutcomes: [PureReadScheduledOutcome<[PureReadSearchResult]>] = []
        for await outcome in hangService.searchStream(keyword: "青山", sources: [hang], perSourceTimeoutSeconds: 0.15) {
            hangOutcomes.append(outcome)
        }
        XCTAssertLessThan(Date().timeIntervalSince(timeoutStart), 0.5)
        XCTAssertEqual(hangOutcomes.count, 1)
        XCTAssertEqual(hangOutcomes.first?.succeeded, false)
        XCTAssertTrue(hangOutcomes.first?.payload.isEmpty == true)
    }

    func testDeepHealthCheckDetectsFakeAliveNoTOCAndFakeAliveEmptyBody() async {
        let noTocSource = makeSource(url: "https://notoc.test", name: "无目录假活源")
        let emptyBodySource = makeSource(url: "https://emptybody.test", name: "短正文假活源")
        let circuitSource = makeSource(url: "https://circuit.test", name: "熔断源")
        let deadSource = makeSource(url: "https://dead.test", name: "无命中源")

        // Encoded "汉" is %E6%B1%89
        let transport = MockHealthTransport(routes: [
            "https://notoc.test/search?q=%E6%B1%89&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/book/1">汉风志</a><span class="author">作者一</span></div>"#
            ),
            "https://notoc.test/book/1": MockRouteResponse(
                html: #"<div class="empty">目录已下架</div>"#
            ),
            "https://emptybody.test/search?q=%E6%B1%89&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/book/2">汉书简注</a><span class="author">作者二</span></div>"#
            ),
            "https://emptybody.test/book/2": MockRouteResponse(
                html: """
                <div class="ch"><a href="/book/2/ch1">第一章 起卷</a></div>
                <div class="ch"><a href="/book/2/ch2">第二章 续卷</a></div>
                """
            ),
            "https://emptybody.test/book/2/ch1": MockRouteResponse(
                html: #"<div id="body">请登录VIP查看</div>"#
            ),
            "https://circuit.test/search?q=%E6%B1%89&p=1": MockRouteResponse(
                error: .circuitOpen(host: "circuit.test", retryAfterSeconds: 45)
            ),
            "https://dead.test/search?q=%E6%B1%89&p=1": MockRouteResponse(
                html: #"<div class="none">未找到相关书籍</div>"#
            )
        ])

        let service = PureReadBookSourceService(transport: transport)

        // Quick mode only tests search, so fake-alive no-TOC appears healthy in quick mode...
        let quickNoToc = await service.checkSourceHealth(source: noTocSource, mode: .quick)
        XCTAssertEqual(quickNoToc.status, .healthy)
        XCTAssertTrue(quickNoToc.isUsable)

        // ...but deep mode catches fakeAliveNoTOC!
        let deepNoToc = await service.checkSourceHealth(source: noTocSource, mode: .deep)
        XCTAssertEqual(deepNoToc.status, .fakeAliveNoTOC)
        XCTAssertEqual(deepNoToc.hitCount, 1)
        XCTAssertEqual(deepNoToc.chapterCount, 0)
        XCTAssertFalse(deepNoToc.isUsable)
        XCTAssertEqual(deepNoToc.shortBadgeText, "无目录")
        XCTAssertEqual(PureReadBookSourceService.recommendedWeight(for: deepNoToc, currentWeight: 50), -100)

        // Deep mode catches fakeAliveEmptyBody (< 30 trimmed chars)!
        let deepEmptyBody = await service.checkSourceHealth(source: emptyBodySource, mode: .deep)
        XCTAssertEqual(deepEmptyBody.status, .fakeAliveEmptyBody)
        XCTAssertEqual(deepEmptyBody.hitCount, 1)
        XCTAssertEqual(deepEmptyBody.chapterCount, 2)
        XCTAssertLessThan(deepEmptyBody.sampleBodyChars, 30)
        XCTAssertFalse(deepEmptyBody.isUsable)
        XCTAssertEqual(deepEmptyBody.shortBadgeText, "无正文")
        XCTAssertEqual(PureReadBookSourceService.recommendedWeight(for: deepEmptyBody, currentWeight: 50), -100)

        // Circuit open & failed classification
        let circuitReport = await service.checkSourceHealth(source: circuitSource, mode: .deep)
        XCTAssertEqual(circuitReport.status, .circuitOpen)
        XCTAssertFalse(circuitReport.isUsable)
        XCTAssertEqual(circuitReport.shortBadgeText, "频繁失败")

        let deadReport = await service.checkSourceHealth(source: deadSource, mode: .deep)
        XCTAssertEqual(deadReport.status, .failed)
        XCTAssertFalse(deadReport.isUsable)
        XCTAssertEqual(deadReport.shortBadgeText, "不可用")
        XCTAssertEqual(PureReadBookSourceService.recommendedWeight(for: deadReport, currentWeight: 20), -100)
    }

    func testHealthCheckDistinguishesHealthyFastVsSlowAndStreamsWithWatchdog() async {
        let fastSource = makeSource(url: "https://healthy-fast.test", name: "极速好源")
        let slowSource = makeSource(url: "https://healthy-slow.test", name: "慢速可用源")
        let hungSource = makeSource(url: "https://healthy-hung.test", name: "超时僵死源")

        let validBody = String(repeating: "晨雾漫过远山石阶，松风清越，书声朗朗不绝。", count: 3)

        let transport = MockHealthTransport(routes: [
            "https://healthy-fast.test/search?q=%E6%B1%89&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/b/1">大汉长歌</a><span class="author">陈平</span></div>"#,
                delayNanoseconds: 5_000_000
            ),
            "https://healthy-fast.test/b/1": MockRouteResponse(
                html: #"<div class="ch"><a href="/b/1/c1">第一章 关中雪</a></div><div class="ch"><a href="/b/1/c2">第二章 长安灯</a></div>"#,
                delayNanoseconds: 5_000_000
            ),
            "https://healthy-fast.test/b/1/c1": MockRouteResponse(
                html: "<div id=\"body\">\(validBody)</div>",
                delayNanoseconds: 5_000_000
            ),
            "https://healthy-slow.test/search?q=%E6%B1%89&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/b/2">汉江烟雨</a><span class="author">周墨</span></div>"#,
                delayNanoseconds: 60_000_000
            ),
            "https://healthy-slow.test/b/2": MockRouteResponse(
                html: #"<div class="ch"><a href="/b/2/c1">第一章 渡口</a></div>"#,
                delayNanoseconds: 60_000_000
            ),
            "https://healthy-slow.test/b/2/c1": MockRouteResponse(
                html: "<div id=\"body\">\(validBody)</div>",
                delayNanoseconds: 60_000_000
            ),
            "https://healthy-hung.test/search?q=%E6%B1%89&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/b/3">超时书</a></div>"#,
                delayNanoseconds: 25_000_000_000
            )
        ])

        let service = PureReadBookSourceService(transport: transport)

        let fastReport = await service.checkSourceHealth(source: fastSource, mode: .deep, slowThresholdMs: 120)
        XCTAssertEqual(fastReport.status, .healthy)
        XCTAssertTrue(fastReport.isUsable)
        XCTAssertNotNil(fastReport.tocLatencyMs)
        XCTAssertNotNil(fastReport.bodyLatencyMs)
        XCTAssertEqual(fastReport.chapterCount, 2)
        XCTAssertGreaterThanOrEqual(fastReport.sampleBodyChars, 30)
        XCTAssertTrue(fastReport.shortBadgeText.hasSuffix("ms"))

        let slowReport = await service.checkSourceHealth(source: slowSource, mode: .deep, slowThresholdMs: 120)
        XCTAssertEqual(slowReport.status, .slow)
        XCTAssertTrue(slowReport.isUsable)
        XCTAssertGreaterThan(slowReport.totalLatencyMs, 120)
        XCTAssertTrue(slowReport.shortBadgeText.hasPrefix("偏慢 "))
        XCTAssertTrue(slowReport.shortBadgeText.hasSuffix("s"))

        let fastWeight = PureReadBookSourceService.recommendedWeight(for: fastReport, currentWeight: 0)
        let slowWeight = PureReadBookSourceService.recommendedWeight(for: slowReport, currentWeight: 60)
        XCTAssertGreaterThanOrEqual(fastWeight, 80)
        XCTAssertLessThanOrEqual(fastWeight, 100)
        XCTAssertLessThanOrEqual(slowWeight, -20)
        XCTAssertGreaterThan(slowWeight, -100)

        // Batch stream with watchdog should complete promptly even with a 25s hanging source
        let batchStart = Date()
        var reportsByID: [String: PureReadSourceHealthReport] = [:]
        for await report in service.checkSourcesHealthStream(
            sources: [fastSource, slowSource, hungSource],
            mode: .deep,
            maxConcurrency: 3,
            perSourceTimeoutSeconds: 0.30,
            slowThresholdMs: 120
        ) {
            reportsByID[report.sourceID] = report
        }
        XCTAssertLessThan(Date().timeIntervalSince(batchStart), 0.9)
        XCTAssertEqual(reportsByID.count, 3)
        XCTAssertEqual(reportsByID[fastSource.bookSourceUrl]?.status, .healthy)
        XCTAssertEqual(reportsByID[slowSource.bookSourceUrl]?.status, .slow)
        XCTAssertEqual(reportsByID[hungSource.bookSourceUrl]?.status, .failed)
    }

    func testRefreshBookChaptersStreamRunsConcurrentlyWithHostInterleaving() async {
        let s1 = makeSource(url: "https://h1.test", name: "源1")
        let s2 = makeSource(url: "https://h2.test", name: "源2")
        let s3 = makeSource(url: "https://h3.test", name: "源3")
        let sourcesByUrl = [
            s1.bookSourceUrl: s1,
            s2.bookSourceUrl: s2,
            s3.bookSourceUrl: s3
        ]

        // Arrange books grouped consecutively by host to verify host-interleaving
        let books: [PureReadBook] = [
            PureReadBook(bookUrl: "https://h1.test/book/a", origin: s1.bookSourceUrl, name: "H1-A"),
            PureReadBook(bookUrl: "https://h1.test/book/b", origin: s1.bookSourceUrl, name: "H1-B"),
            PureReadBook(bookUrl: "https://h2.test/book/a", origin: s2.bookSourceUrl, name: "H2-A"),
            PureReadBook(bookUrl: "https://h2.test/book/b", origin: s2.bookSourceUrl, name: "H2-B"),
            PureReadBook(bookUrl: "https://h3.test/book/a", origin: s3.bookSourceUrl, name: "H3-A"),
            PureReadBook(bookUrl: "https://h3.test/book/b", origin: s3.bookSourceUrl, name: "H3-B"),
            PureReadBook(bookUrl: "https://missing.test/book/x", origin: "https://missing.test", name: "Missing")
        ]

        var routes: [String: MockRouteResponse] = [:]
        for book in books.prefix(6) {
            routes[book.bookUrl] = MockRouteResponse(
                html: """
                <div class="ch"><a href="\(book.bookUrl)/ch1">第一章</a></div>
                <div class="ch"><a href="\(book.bookUrl)/ch2">第二章</a></div>
                """,
                delayNanoseconds: 40_000_000
            )
        }

        let transport = MockHealthTransport(routes: routes)
        let service = PureReadBookSourceService(transport: transport)

        var outcomes: [String: PureReadBookRefreshOutcome] = [:]
        for await outcome in service.refreshBookChaptersStream(
            books: books,
            sourcesByUrl: sourcesByUrl,
            maxConcurrency: 3,
            perBookTimeoutSeconds: 5
        ) {
            outcomes[outcome.book.bookUrl] = outcome
        }

        XCTAssertEqual(outcomes.count, 7)
        for book in books.prefix(6) {
            let outcome = outcomes[book.bookUrl]
            XCTAssertNil(outcome?.errorDescription)
            XCTAssertEqual(outcome?.chapters?.count, 2)
        }
        let missingOutcome = outcomes["https://missing.test/book/x"]
        XCTAssertNil(missingOutcome?.chapters)
        XCTAssertNotNil(missingOutcome?.errorDescription)

        // Verify concurrency cap and true concurrent execution
        XCTAssertGreaterThanOrEqual(transport.peakConcurrentRequests, 2)
        XCTAssertLessThanOrEqual(transport.peakConcurrentRequests, 3)

        // First 3 dispatched HTTP requests should interleave across all 3 distinct hosts
        let firstThreeHosts = Array(transport.launchedHosts.prefix(3))
        XCTAssertEqual(Set(firstThreeHosts), Set(["h1.test", "h2.test", "h3.test"]))
    }

    func testDuplicateSourceURLsInSearchAllDoesNotCrash() async {
        let dupA = makeSource(url: "https://dup.test", name: "重复源A", weight: 80)
        let dupB = makeSource(url: "https://dup.test", name: "重复源B", weight: 20)

        let transport = MockHealthTransport(routes: [
            "https://dup.test/search?q=%E9%9D%92%E5%B1%B1&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/book/dup-1">青山独归</a><span class="author">沈括</span></div>"#
            )
        ])
        let service = PureReadBookSourceService(transport: transport)

        let results = await service.searchAll(keyword: "青山", sources: [dupA, dupB])
        XCTAssertFalse(results.isEmpty, "searchAll with duplicate bookSourceUrl should return valid results without crashing")
        XCTAssertEqual(results.first?.title, "青山独归")
        XCTAssertEqual(results.first?.author, "沈括")
        XCTAssertEqual(results.first?.sourceID, "https://dup.test")

        var streamOutcomes: [PureReadScheduledOutcome<[PureReadSearchResult]>] = []
        for await outcome in service.searchStream(
            keyword: "青山",
            sources: [dupA, dupB],
            maxConcurrency: 2,
            perSourceTimeoutSeconds: 5
        ) {
            streamOutcomes.append(outcome)
        }
        XCTAssertEqual(streamOutcomes.count, 2)
        XCTAssertTrue(streamOutcomes.allSatisfy { $0.succeeded && $0.payload.first?.title == "青山独归" })
    }

    func testIrrelevantHomepageDumpDoesNotPolluteTelemetryOrPassHealthCheck() async {
        let junkSource = makeSource(url: "https://junk-dump.test", name: "首页乱吐源")
        let junkHTML = """
        <div class="row"><a href="/book/101">霸道总裁甜宠妻</a><span class="author">张三</span></div>
        <div class="row"><a href="/book/102">都市神医下山</a><span class="author">李四</span></div>
        """

        let transport = MockHealthTransport(routes: [
            "https://junk-dump.test/search?q=%E9%9D%92%E5%B1%B1&p=1": MockRouteResponse(html: junkHTML),
            "https://junk-dump.test/search?q=%E6%B1%89&p=1": MockRouteResponse(html: junkHTML)
        ])
        let telemetryStore = PureReadTelemetryStore()
        let scheduler = PureReadAdaptiveSearchScheduler(telemetryStore: telemetryStore)
        let service = PureReadBookSourceService(transport: transport, scheduler: scheduler)

        // 1. 流式搜索收到无关首页推荐时：仍可返回原始 payload 供 UI 提示过滤数，但遥测必须记为失败（resultCount=0, succeeded=false）
        var outcomes: [PureReadScheduledOutcome<[PureReadSearchResult]>] = []
        for await outcome in service.searchStream(keyword: "青山", sources: [junkSource], maxConcurrency: 2, perSourceTimeoutSeconds: 5) {
            outcomes.append(outcome)
        }
        XCTAssertEqual(outcomes.count, 1)
        XCTAssertEqual(outcomes[0].payload.count, 2)
        XCTAssertEqual(outcomes[0].resultCount, 0)
        XCTAssertFalse(outcomes[0].succeeded)

        let telemetryAfterStream = await telemetryStore.telemetry(for: junkSource.bookSourceUrl)
        XCTAssertEqual(telemetryAfterStream?.successCount, 0)
        XCTAssertEqual(telemetryAfterStream?.failureCount, 1)
        XCTAssertEqual(telemetryAfterStream?.consecutiveFailures, 1)

        // 2. searchAll 同样不得给无关推荐源加成功分
        let aggregated = await service.searchAll(keyword: "青山", sources: [junkSource])
        XCTAssertTrue(aggregated.isEmpty)
        let telemetryAfterAll = await telemetryStore.telemetry(for: junkSource.bookSourceUrl)
        XCTAssertEqual(telemetryAfterAll?.successCount, 0)
        XCTAssertEqual(telemetryAfterAll?.failureCount, 2)

        // 3. 体检必须将仅返回无关结果的源判定为 .failed 而非 .healthy
        let quickReport = await service.checkSourceHealth(source: junkSource, mode: .quick)
        XCTAssertEqual(quickReport.status, .failed)
        XCTAssertFalse(quickReport.isUsable)
        XCTAssertEqual(quickReport.hitCount, 0)

        let deepReport = await service.checkSourceHealth(source: junkSource, mode: .deep)
        XCTAssertEqual(deepReport.status, .failed)
        XCTAssertFalse(deepReport.isUsable)
        XCTAssertEqual(deepReport.hitCount, 0)
    }

    func testCheckSourceHealthPrefersCheckKeyWordAndDeepCheckDoesNotPoisonSearchLatencyEWMA() async {
        var customKeySource = makeSource(url: "https://custom-key.test", name: "自定义校验词源")
        customKeySource.ruleSearch?.checkKeyWord = "诡秘"

        let validBody = String(repeating: "雾气在蒸汽路灯下缓缓流动，钟楼传来低沉的报时声。", count: 3)
        // "诡秘" -> %E8%AF%A1%E7%A7%98, "青山" -> %E9%9D%92%E5%B1%B1
        let transport = MockHealthTransport(routes: [
            "https://custom-key.test/search?q=%E8%AF%A1%E7%A7%98&p=1": MockRouteResponse(
                html: #"<div class="row"><a href="/b/1">诡秘之主</a><span class="author">爱潜水的乌贼</span></div>"#,
                delayNanoseconds: 10_000_000
            ),
            "https://custom-key.test/b/1": MockRouteResponse(
                html: #"<div class="ch"><a href="/b/1/c1">第一章 绯红</a></div>"#,
                delayNanoseconds: 180_000_000
            ),
            "https://custom-key.test/b/1/c1": MockRouteResponse(
                html: "<div id=\"body\">\(validBody)</div>",
                delayNanoseconds: 180_000_000
            )
        ])

        let telemetryStore = PureReadTelemetryStore()
        let scheduler = PureReadAdaptiveSearchScheduler(telemetryStore: telemetryStore)
        let service = PureReadBookSourceService(transport: transport, scheduler: scheduler)

        // 默认调用（未显式指定 keyword）应优先采用 ruleSearch.checkKeyWord = "诡秘"
        var reports: [PureReadSourceHealthReport] = []
        for await report in service.checkSourcesHealthStream(
            sources: [customKeySource],
            mode: .deep,
            maxConcurrency: 2,
            perSourceTimeoutSeconds: 5,
            slowThresholdMs: 2_000
        ) {
            reports.append(report)
        }
        XCTAssertEqual(reports.count, 1)
        let deepReport = reports[0]
        XCTAssertEqual(deepReport.status, .healthy)
        XCTAssertTrue(deepReport.isUsable)
        XCTAssertGreaterThanOrEqual(deepReport.totalLatencyMs, 320)
        XCTAssertLessThan(deepReport.searchLatencyMs, 150)

        // 遥测 EWMA 必须仅记录搜索阶段耗时，而非三阶段累计耗时
        let telemetry = await telemetryStore.telemetry(for: customKeySource.bookSourceUrl)
        XCTAssertEqual(telemetry?.successCount, 1)
        XCTAssertLessThan(telemetry?.ewmaLatencySeconds ?? 99, 0.18)

        // 显式传入 keyword 时应覆盖 checkKeyWord（此处 "青山" 无路由返回 404，应失败）
        let explicitReport = await service.checkSourceHealth(
            source: customKeySource,
            mode: .quick,
            keyword: "青山"
        )
        XCTAssertEqual(explicitReport.status, .failed)
    }

    func testExploreCategoriesAndSupportsExploreRespectEnabledExploreFlag() async {
        let staticSourceOn = PureReadBookSource(
            bookSourceUrl: "https://static-on.test",
            bookSourceName: "静态发现开",
            enabledExplore: true,
            exploreUrl: "玄幻::/cat/1\n都市::/cat/2"
        )
        var staticSourceOff = staticSourceOn
        staticSourceOff.enabledExplore = false

        let jsSourceOn = PureReadBookSource(
            bookSourceUrl: "https://js-on.test",
            bookSourceName: "动态发现开",
            enabledExplore: true,
            exploreUrl: "@js: '玄幻::/cat/1\\n仙侠::/cat/2'"
        )
        var jsSourceOff = jsSourceOn
        jsSourceOff.enabledExplore = false

        let service = PureReadBookSourceService(transport: MockHealthTransport(routes: [:]))

        XCTAssertTrue(PureReadBookSourceService.supportsExplore(for: staticSourceOn))
        XCTAssertEqual(PureReadBookSourceService.exploreCategories(for: staticSourceOn).count, 2)
        let staticAsyncOn = await service.exploreCategoriesAsync(for: staticSourceOn)
        XCTAssertEqual(staticAsyncOn.count, 2)

        XCTAssertFalse(PureReadBookSourceService.supportsExplore(for: staticSourceOff))
        XCTAssertTrue(PureReadBookSourceService.exploreCategories(for: staticSourceOff).isEmpty)
        let staticAsyncOff = await service.exploreCategoriesAsync(for: staticSourceOff)
        XCTAssertTrue(staticAsyncOff.isEmpty)

        XCTAssertTrue(PureReadBookSourceService.supportsExplore(for: jsSourceOn))
        XCTAssertTrue(PureReadBookSourceService.hasDynamicExploreCategories(for: jsSourceOn))
        let jsAsyncOn = await service.exploreCategoriesAsync(for: jsSourceOn)
        XCTAssertEqual(jsAsyncOn.count, 2)

        XCTAssertFalse(PureReadBookSourceService.supportsExplore(for: jsSourceOff))
        XCTAssertFalse(PureReadBookSourceService.hasDynamicExploreCategories(for: jsSourceOff))
        let jsAsyncOff = await service.exploreCategoriesAsync(for: jsSourceOff)
        XCTAssertTrue(jsAsyncOff.isEmpty)
    }
}
