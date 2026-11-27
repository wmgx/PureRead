import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadStorage
@testable import PureReadNetwork
@testable import PureReadSearch
@testable import PureReadModels
@testable import PureReadLibrary
@testable import PureReadRuleEngine

private final class StubBookTransport: PureReadHTTPTransport, @unchecked Sendable {
    private let routes: [String: String]

    init(routes: [String: String]) {
        self.routes = routes
    }

    func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        let url = request.urlRequest.url!
        let html = routes[url.absoluteString] ?? ""
        return PureReadHTTPResponse(
            data: Data(html.utf8),
            statusCode: html.isEmpty ? 404 : 200,
            headers: ["Content-Type": "text/html; charset=utf-8"],
            finalURL: url
        )
    }
}

final class PureReadRuleEngineTests: XCTestCase {
    func testRulePlanCacheReusesCompiledPlans() {
        let cache = PureReadRulePlanCache(capacity: 32)
        let plan1 = cache.compile("class.book-item@tag.a.0@text##广告##")
        let plan2 = cache.compile("class.book-item@tag.a.0@text##广告##")
        XCTAssertEqual(plan1, plan2)
        XCTAssertEqual(cache.metrics.misses, 1)
        XCTAssertEqual(cache.metrics.hits, 1)
    }

    func testPooledJSEvaluatorReusesVirtualMachinesAndBridgesVariables() async throws {
        let pool = PureReadJSVMPool(poolSize: 2)
        let evaluator = PureReadJSEvaluator(vmPool: pool)

        for i in 1...6 {
            let output = try await evaluator.evaluate(
                script: """
                java.put('last', String(result));
                java.base64Encode('item-' + result) + '|' + java.get('last');
                """,
                input: .number(Double(i))
            )
            XCTAssertTrue(output.value.stringValue.hasSuffix("|\(i)"))
            XCTAssertEqual(output.variables["last"], "\(i)")
        }

        let metrics = pool.metrics
        XCTAssertEqual(metrics.vmAllocations, 2)
        XCTAssertEqual(metrics.totalCheckouts, 6)
    }

    func testRuleEngineSupportsCSSXPathJSONPathRegexAndPostJS() async throws {
        let engine = PureReadRuleEngine()

        let html = """
        <html><body>
          <div class="card"><a href="/book/101">纯阅指南【广告】</a><span class="author">作者：林清</span></div>
          <div class="card"><a href="/book/102">架构设计</a><span class="author">作者：陈墨</span></div>
        </body></html>
        """
        let titles = try await engine.evaluateList(
            rule: "class.card@tag.a@text##【广告】##",
            input: html
        )
        XCTAssertEqual(titles, ["纯阅指南", "架构设计"])

        let xpathAuthors = try await engine.evaluateList(
            rule: "//span[@class='author']/text()##^作者：##",
            input: html
        )
        XCTAssertEqual(xpathAuthors, ["林清", "陈墨"])

        let json = #"{"data":{"books":[{"name":"第一本","id":1},{"name":"第二本","id":2}]}}"#
        let jsonNames = try await engine.evaluateList(
            rule: "$.data.books[*].name",
            input: json
        )
        XCTAssertEqual(jsonNames, ["第一本", "第二本"])

        let jsTransformed = try await engine.evaluateString(
            rule: "$.data.books[0].name@js:result + '-OK'",
            input: json
        )
        XCTAssertEqual(jsTransformed, "第一本-OK")
    }

    func testEndToEndBookSourcePipelineAndLibraryStore() async throws {
        let source = PureReadBookSource(
            bookSourceUrl: "https://demo.pureread.test",
            bookSourceName: "演示测试源",
            searchUrl: "/search?q={{key}}&p={{page}}",
            ruleSearch: PureReadSearchRule(
                bookList: "class.row",
                name: "tag.a.0@text",
                author: "class.author.0@text",
                bookUrl: "tag.a.0@href"
            ),
            ruleBookInfo: PureReadBookInfoRule(
                intro: "id.intro@text",
                tocUrl: "id.toc-link@href"
            ),
            ruleToc: PureReadTocRule(
                chapterList: "class.ch",
                chapterName: "tag.a@text",
                chapterUrl: "tag.a@href"
            ),
            ruleContent: PureReadContentRule(
                content: "id.chapter-body@text"
            )
        )

        let transport = StubBookTransport(routes: [
            "https://demo.pureread.test/search?q=%E6%B1%89%E9%AB%98%E7%A5%96&p=1": """
            <div class="row"><a href="/book/1">汉高祖传奇</a><span class="author">史官</span></div>
            """,
            "https://demo.pureread.test/book/1": """
            <div id="intro">一部波澜壮阔的历史长篇。</div>
            <a id="toc-link" href="/book/1/toc">目录</a>
            """,
            "https://demo.pureread.test/book/1/toc": """
            <div class="ch"><a href="/book/1/ch/1">第一章 沛县风起</a></div>
            <div class="ch"><a href="/book/1/ch/2">第二章 关中定鼎</a></div>
            """,
            "https://demo.pureread.test/book/1/ch/1": """
            <div id="chapter-body">大风起兮云飞扬。[推广水印]安得猛士兮守四方。</div>
            """
        ])

        let service = PureReadBookSourceService(transport: transport)
        let hits = await service.searchAll(keyword: "汉高祖", sources: [source])
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].title, "汉高祖传奇")

        let detailed = try await service.fetchBookDetail(book: hits[0].toBook(), source: source)
        XCTAssertEqual(detailed.intro, "一部波澜壮阔的历史长篇。")
        XCTAssertEqual(detailed.tocUrl, "https://demo.pureread.test/book/1/toc")

        let chapters = try await service.fetchChapters(book: detailed, source: source)
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].title, "第一章 沛县风起")

        let purifyRule = PureReadReplaceRule(name: "去水印", pattern: #"\[推广水印\]"#, replacement: "")
        let content = try await service.fetchChapterContent(
            chapter: chapters[0],
            book: detailed,
            source: source,
            replaceRules: [purifyRule]
        )
        XCTAssertEqual(content, "大风起兮云飞扬。安得猛士兮守四方。")

        // Verify structured WAL-pooled PureReadLibraryStore persistence & fine-grained progress updates
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let library = try PureReadLibraryStore(url: tmpDir.appendingPathComponent("library.sqlite3"), readerCount: 2)
        defer { library.pool.close() }

        try await library.upsertSources([source])
        try await library.upsertBook(detailed)
        try await library.replaceChapters(chapters, forBookUrl: detailed.bookUrl)
        try await library.updateReadingProgress(
            bookUrl: detailed.bookUrl,
            chapterIndex: 1,
            chapterPosition: 420,
            chapterTitle: chapters[1].title
        )

        let restoredBook = try await library.loadBook(bookUrl: detailed.bookUrl)
        XCTAssertEqual(restoredBook?.currentChapterIndex, 1)
        XCTAssertEqual(restoredBook?.currentChapterPosition, 420)
        XCTAssertEqual(restoredBook?.status, .reading)

        let restoredChapters = try await library.loadChapters(bookUrl: detailed.bookUrl)
        XCTAssertEqual(restoredChapters.count, 2)
    }
}
