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
            "https://demo.pureread.test/search?q=%E9%9D%92%E5%B1%B1&p=1": """
            <div class="row"><a href="/book/1">青山行记</a><span class="author">云川散人</span></div>
            """,
            "https://demo.pureread.test/book/1": """
            <div id="intro">一部轻松悠然的山川行纪长篇。</div>
            <a id="toc-link" href="/book/1/toc">目录</a>
            """,
            "https://demo.pureread.test/book/1/toc": """
            <div class="ch"><a href="/book/1/ch/1">第一章 山门初行</a></div>
            <div class="ch"><a href="/book/1/ch/2">第二章 雾渡云川</a></div>
            """,
            "https://demo.pureread.test/book/1/ch/1": """
            <div id="chapter-body">山风穿林而过。[推广水印]远方石桥隐在晨雾之中。</div>
            """
        ])

        let service = PureReadBookSourceService(transport: transport)
        let hits = await service.searchAll(keyword: "青山", sources: [source])
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].title, "青山行记")

        let detailed = try await service.fetchBookDetail(book: hits[0].toBook(), source: source)
        XCTAssertEqual(detailed.intro, "一部轻松悠然的山川行纪长篇。")
        XCTAssertEqual(detailed.tocUrl, "https://demo.pureread.test/book/1/toc")

        let chapters = try await service.fetchChapters(book: detailed, source: source)
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].title, "第一章 山门初行")

        let purifyRule = PureReadReplaceRule(name: "去水印", pattern: #"\[推广水印\]"#, replacement: "")
        let content = try await service.fetchChapterContent(
            chapter: chapters[0],
            book: detailed,
            source: source,
            replaceRules: [purifyRule]
        )
        XCTAssertEqual(content, "山风穿林而过。远方石桥隐在晨雾之中。")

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

    func testFlexibleBookSourceDecodingHandlesWildJSONVariations() throws {
        let wildJSON = """
        [
          {
            "bookSourceUrl": "https://wild.example.com",
            "bookSourceName": "野生容错源",
            "bookSourceType": "0",
            "enabled": 1,
            "customOrder": "12",
            "concurrentRate": 500,
            "ruleExplore": [],
            "ruleSearch": {
              "bookList": ".item",
              "name": "a@text",
              "bookUrl": "a@href"
            }
          }
        ]
        """
        let decoded = try JSONDecoder().decode([PureReadBookSource].self, from: Data(wildJSON.utf8))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].bookSourceType, .text)
        XCTAssertTrue(decoded[0].enabled)
        XCTAssertEqual(decoded[0].customOrder, 12)
        XCTAssertEqual(decoded[0].concurrentRate, "500")
        XCTAssertNil(decoded[0].ruleExplore)
        XCTAssertEqual(decoded[0].ruleSearch?.bookList, ".item")
    }

    func testStandardBookSourceSyntaxCompatibilityAndNestedDOMDeduplication() async throws {
        let engine = PureReadRuleEngine()

        // 1. `!0:1:2` 下标排除（模拟真实书源跳过最新章节占位项）
        let tocHTML = """
        <div id="list"><dl>
          <dd><a href="/new1">最新1</a></dd>
          <dd><a href="/new2">最新2</a></dd>
          <dd><a href="/ch1">第一章 山风</a></dd>
          <dd><a href="/ch2">第二章 云川</a></dd>
        </dl></div>
        """
        let ddItems = try await engine.evaluateList(rule: "id.list@tag.dl@tag.dd!0:1", input: tocHTML)
        XCTAssertEqual(ddItems.count, 2)
        let firstTitle = try await engine.evaluateString(rule: "tag.a@text", input: ddItems[0])
        let firstHref = try await engine.evaluateString(rule: "tag.a@href", input: ddItems[0])
        XCTAssertEqual(firstTitle, "第一章 山风")
        XCTAssertEqual(firstHref, "/ch1")

        // 2. 多层嵌套 div 的 `id.all-chapter@div@a` 不得产生重复章节，且裸属性 `text`/`href` 可直接提取
        let nestedHTML = """
        <div id="all-chapter">
          <div class="outer"><div class="inner">
            <a href="/c1">正文卷 第一章</a>
            <a href="/c2">第二章</a>
          </div></div>
        </div>
        """
        let links = try await engine.evaluateList(rule: "id.all-chapter@div@a", input: nestedHTML)
        XCTAssertEqual(links.count, 2)
        let bareText = try await engine.evaluateString(rule: "text##正文卷\\s*", input: links[0])
        let bareHref = try await engine.evaluateString(rule: "href", input: links[0])
        XCTAssertEqual(bareText, "第一章")
        XCTAssertEqual(bareHref, "/c1")

        // 3. 普通选择器带下标 `a.1`、方括号切片 `[0:1]`、`<tr>` 表格片段与 HTML 清洗
        let infoHTML = "<div class='media-body'><a href='/x'>书名</a><a href='/author'>云川散人</a></div>"
        let author = try await engine.evaluateString(rule: ".media-body@a.1@text", input: infoHTML)
        XCTAssertEqual(author, "云川散人")

        let trFragment = "<tr><td>书名A</td><td>作者A</td></tr>"
        let tdAuthor = try await engine.evaluateString(rule: "tag.td.1@text", input: trFragment)
        XCTAssertEqual(tdAuthor, "作者A")

        let cleaned = PureReadBookSourceService.cleanHTMLContentIfNeeded("<p>第一段&nbsp;测试</p><script>bad()</script><br/>第二段&quot;引文&quot;")
        XCTAssertEqual(cleaned, "第一段 测试\n第二段\"引文\"")
    }

    /// 端到端真实书源联调测试（仅在 `PUREREAD_LIVE_TEST=1` 时执行）。
    func testLiveRealBookSourceSearchDetailTocAndContent() async throws {
        guard ProcessInfo.processInfo.environment["PUREREAD_LIVE_TEST"] == "1" else {
            return
        }
        let query = ProcessInfo.processInfo.environment["PUREREAD_LIVE_KEYWORD"] ?? "凡人修仙传"
        let path = ProcessInfo.processInfo.environment["PUREREAD_LIVE_SOURCES_PATH"]
            ?? "/Users/bytedance/code/PureRead/artifacts/test-data/full.json"
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let allSources = try JSONDecoder().decode([PureReadBookSource].self, from: data)
        print("[LIVE] Decoded real sources from full.json: \(allSources.count)")
        XCTAssertGreaterThan(allSources.count, 300)

        let candidates = allSources.filter { src in
            src.enabled
                && src.bookSourceType == .text
                && (src.searchUrl?.isEmpty == false)
                && !src.usesJavaScriptInSearch
                && (src.ruleSearch?.bookList?.isEmpty == false)
                && (src.ruleToc?.chapterList?.isEmpty == false)
                && (src.ruleContent?.content?.isEmpty == false)
        }
        print("[LIVE] Eligible real non-JS text sources: \(candidates.count)")

        let stack = PureReadNetworkStack()
        let scheduler = PureReadAdaptiveSearchScheduler()
        let service = PureReadBookSourceService(
            transport: stack.pipeline,
            ruleEngine: PureReadRuleEngine(),
            scheduler: scheduler
        )

        let subset = Array(candidates.prefix(40))
        let hits = await service.searchAll(keyword: query, page: 1, sources: subset)
        print("[LIVE] Search hits for 《\(query)》: \(hits.count)")
        for h in hits.prefix(6) {
            print("  - hit: \(h.title) / \(h.author) | source=\(h.sourceName) | origins=\(h.originCount) | url=\(h.bookUrl)")
        }

        let targetHits = hits.filter { $0.title.contains(query) }
        XCTAssertFalse(targetHits.isEmpty, "应从真实书源搜到《\(query)》")

        var fetchedBody: String?
        var fetchedChapterTitle: String?
        var fetchedSourceName: String?
        var chapterTotal = 0

        for hit in targetHits.prefix(8) {
            guard let source = allSources.first(where: { $0.bookSourceUrl == hit.sourceID }) else { continue }
            var book = hit.toBook()
            if let detailed = try? await service.fetchBookDetail(book: book, source: source) {
                book = detailed
            }
            if let chapters = try? await service.fetchChapters(book: book, source: source),
               let firstChapter = chapters.first(where: { !$0.isVolume }) {
                if let body = try? await service.fetchChapterContent(chapter: firstChapter, book: book, source: source),
                   body.count >= 200 {
                    fetchedBody = body
                    fetchedChapterTitle = firstChapter.title
                    fetchedSourceName = source.bookSourceName
                    chapterTotal = chapters.count
                    break
                }
            }
        }

        print("[LIVE] Chapter fetch result: source=\(fetchedSourceName ?? "none"), chapters=\(chapterTotal), first=\(fetchedChapterTitle ?? "none"), chars=\(fetchedBody?.count ?? 0)")
        XCTAssertNotNil(fetchedBody, "应成功拉取《\(query)》真实章节正文")
        XCTAssertGreaterThanOrEqual(fetchedBody?.count ?? 0, 200)
    }
}
