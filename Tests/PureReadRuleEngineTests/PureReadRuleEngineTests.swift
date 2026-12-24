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
    private let delay: UInt64
    let requestCount = LockedBox(0)

    init(routes: [String: String], delay: UInt64 = 0) {
        self.routes = routes
        self.delay = delay
    }

    func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        requestCount.withLock { $0 += 1 }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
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
    func testScriptReplacementMapsEachMatchWithoutInsertingRuleText() {
        let rule = PureReadReplaceRule(name: "字符转换", pattern: #"\.asxs\.|[０-９Ａ-Ｚ]"#, replacement: """
            @js:R=result;
            R=="０"?"0":
            R=="Ａ"?"A":
            R==".asxs."?"起点":R
            """)
        XCTAssertEqual(rule.apply(to: "因为.asxs.低。\n０ＡＢ"), "因为起点低。\n0AＢ")
    }

    func testBrokenScriptReplacementKeepsMatchedText() {
        let rule = PureReadReplaceRule(name: "不完整的规则", pattern: "０", replacement: #"@js:R=result;R=="０"?"0":"#)
        XCTAssertEqual(rule.apply(to: "第０章"), "第０章")
    }

    func testReplaceRuleCacheSupportsConcurrentRepeatedApplication() async {
        let regexRule = PureReadReplaceRule(name: "去广告", pattern: #"\[广告\d+\]"#, replacement: "")
        let invalidRule = PureReadReplaceRule(name: "非法正则", pattern: "[未闭合", replacement: "")
        let scriptRule = PureReadReplaceRule(name: "全角转半角", pattern: #"[０-２]"#, replacement: #"@js:R=result;R=="０"?"0":R=="１"?"1":R=="２"?"2":R"#)

        let outputs = await withTaskGroup(of: String.self) { group in
            for idx in 0..<24 {
                group.addTask {
                    let s1 = regexRule.apply(to: "正文[广告\(idx)]第０１２章")
                    let s2 = invalidRule.apply(to: s1)
                    return scriptRule.apply(to: s2)
                }
            }
            var collected: [String] = []
            for await item in group { collected.append(item) }
            return collected
        }
        XCTAssertEqual(outputs.count, 24)
        XCTAssertTrue(outputs.allSatisfy { $0 == "正文第012章" })
    }

    func testConcurrentChapterReadsShareOnlyTheInFlightRequest() async throws {
        let base = "https://demo.pureread.test"
        let url = base + "/chapter/1"
        let source = PureReadBookSource(bookSourceUrl: base, bookSourceName: "书源", ruleContent: .init(content: "id.body@text"))
        let book = PureReadBook(bookUrl: base + "/book", origin: base, name: "测试书")
        let chapter = PureReadChapter(bookUrl: book.bookUrl, url: url, title: "第一章", index: 0)
        let transport = StubBookTransport(routes: [url: "<div id='body'>同一章</div>"], delay: 200_000_000)
        let service = PureReadBookSourceService(transport: transport)

        let results = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 1...12 {
                group.addTask { try await service.fetchChapterContent(chapter: chapter, book: book, source: source) }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(results, Array(repeating: "同一章", count: 12))
        XCTAssertEqual(transport.requestCount.withLock { $0 }, 1)

        let later = try await service.fetchChapterContent(chapter: chapter, book: book, source: source)
        XCTAssertEqual(later, "同一章")
        XCTAssertEqual(transport.requestCount.withLock { $0 }, 2)
    }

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
        guard let path = ProcessInfo.processInfo.environment["PUREREAD_LIVE_SOURCES_PATH"],
              !path.isEmpty else {
            return
        }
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

    func testURLTemplateEngineTimeoutAndOptionsResolution() throws {
        let reqSec = try PureReadURLTemplateEngine.buildRequest(
            template: "https://bridge.test/search?key={{key}}&tags=a,b&page={{page}},{\"headers\":{\"Authorization\":\"Bearer tok\"},\"timeout\":28}",
            baseUrl: "https://bridge.test/#id",
            key: "蛮荒",
            page: 2
        )
        XCTAssertEqual(reqSec.urlRequest.url?.absoluteString, "https://bridge.test/search?key=%E8%9B%AE%E8%8D%92&tags=a,b&page=2")
        XCTAssertEqual(reqSec.urlRequest.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(reqSec.timeoutOverride, 28)
        XCTAssertEqual(reqSec.urlRequest.timeoutInterval, 28)

        let reqMs = try PureReadURLTemplateEngine.buildRequest(
            template: "/chapter?id=1,{\"timeout\":30000}",
            baseUrl: "https://bridge.test/#id"
        )
        XCTAssertEqual(reqMs.urlRequest.url?.absoluteString, "https://bridge.test/chapter?id=1")
        XCTAssertEqual(reqMs.timeoutOverride, 30)

        let resolvedRel = PureReadURLTemplateEngine.resolveURL(
            "/book?book_id=42,{\"headers\":{\"Authorization\":\"Bearer tok\"}}",
            relativeTo: "https://bridge.test/search?key=a"
        )
        XCTAssertEqual(resolvedRel, "https://bridge.test/book?book_id=42,{\"headers\":{\"Authorization\":\"Bearer tok\"}}")
    }

    func testBareJSONFieldFallbackIncludesKnownAttributeNamesWithoutBreakingHTML() async throws {
        let engine = PureReadRuleEngine()
        let jsonItem = #"{"name":"蛮荒","title":"第一章","content":"正文内容","meta":{"author":"丧狐"}}"#
        let name = try await engine.evaluateString(rule: "name", input: jsonItem)
        let title = try await engine.evaluateString(rule: "title", input: jsonItem)
        let content = try await engine.evaluateString(rule: "content", input: jsonItem)
        let author = try await engine.evaluateString(rule: "meta.author", input: jsonItem)
        XCTAssertEqual(name, "蛮荒")
        XCTAssertEqual(title, "第一章")
        XCTAssertEqual(content, "正文内容")
        XCTAssertEqual(author, "丧狐")

        let html = #"<div title="标题"><span class="name">HTML书名</span></div>"#
        let htmlName = try await engine.evaluateString(rule: "class.name@text", input: html)
        XCTAssertEqual(htmlName, "HTML书名")
    }

    func testBridgeSourceWithJSSearchUrlBareJSONKeysAndTimeouts() async throws {
        final class CapturingTransport: PureReadHTTPTransport, @unchecked Sendable {
            let routes: [String: String]
            let captured = LockedBox<[(url: String, auth: String?, timeout: TimeInterval)]>([])

            init(routes: [String: String]) { self.routes = routes }

            func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
                let url = request.urlRequest.url!
                let auth = request.urlRequest.value(forHTTPHeaderField: "Authorization")
                let timeout = request.urlRequest.timeoutInterval
                captured.withLock { $0.append((url.absoluteString, auth, timeout)) }
                guard auth == "Bearer secret-token" else {
                    return PureReadHTTPResponse(
                        data: Data(#"{"ok":false,"error":{"code":"AUTH","message":"bad token"}}"#.utf8),
                        statusCode: 401,
                        headers: ["Content-Type": "application/json"],
                        finalURL: url
                    )
                }
                let body = routes[url.absoluteString] ?? ""
                return PureReadHTTPResponse(
                    data: Data(body.utf8),
                    statusCode: body.isEmpty ? 404 : 200,
                    headers: ["Content-Type": "application/json; charset=utf-8"],
                    finalURL: url
                )
            }
        }

        let base = "https://bridge.test"
        let jsLib = """
        var BRIDGE_BASE = "https://bridge.test";
        var BRIDGE_TOKEN = "secret-token";
        function bridgeUrl(path, values) {
            var fields = [];
            for (var k in values) {
                fields.push(encodeURIComponent(k) + "=" + encodeURIComponent(String(values[k])));
            }
            return BRIDGE_BASE + path + "?" + fields.join("&") + "," + JSON.stringify({
                headers: { Accept: "application/json", Authorization: "Bearer " + BRIDGE_TOKEN }
            });
        }
        function bridgeSearchUrl(key, page) { return bridgeUrl("/search", { key: String(key), page: String(page) }); }
        function bridgeBook(b) {
            return {
                name: b.name, author: b.author, intro: b.intro,
                bookUrl: bridgeUrl("/book", { book_id: b.book_id }),
                tocUrl: bridgeUrl("/toc", { book_id: b.book_id })
            };
        }
        function bridgeSearch(raw) { return JSON.parse(raw).data.books.map(bridgeBook); }
        function bridgeInfo(raw) { return bridgeBook(JSON.parse(raw).data); }
        function bridgeToc(raw) {
            var d = JSON.parse(raw).data;
            return d.chapters.map(function(c) {
                return {
                    chapterName: c.title,
                    chapterUrl: bridgeUrl("/chapter", { book_id: d.book_id, item_id: c.item_id }),
                    isVolume: "false"
                };
            });
        }
        function bridgeContent(raw) {
            return JSON.parse(raw).data.paragraphs.map(function(p) { return "<p>" + p + "</p>"; }).join("\\n");
        }
        """

        let source = PureReadBookSource(
            bookSourceUrl: base + "/#bridge",
            bookSourceName: "桥接书源测试",
            jsLib: jsLib,
            searchUrl: "@js: bridgeSearchUrl(key, page)",
            exploreUrl: #"[{"title":"玄幻","url":"@js: bridgeSearchUrl('玄幻', page)"}]"#,
            ruleSearch: .init(bookList: "@js: bridgeSearch(result)", name: "name", author: "author", intro: "intro", bookUrl: "bookUrl"),
            ruleBookInfo: .init(initializeRule: "@js: bridgeInfo(result)", name: "name", author: "author", intro: "intro", tocUrl: "tocUrl"),
            ruleToc: .init(chapterList: "@js: bridgeToc(result)", chapterName: "chapterName", chapterUrl: "chapterUrl", isVolume: "isVolume"),
            ruleContent: .init(content: "@js: bridgeContent(result)")
        )

        let searchJSON = #"{"ok":true,"data":{"books":[{"book_id":"1001","name":"蛮荒纪","author":"丧狐","intro":"简介"}]}}"#
        let bookJSON = #"{"ok":true,"data":{"book_id":"1001","name":"蛮荒纪","author":"丧狐","intro":"详细简介"}}"#
        let tocJSON = #"{"ok":true,"data":{"book_id":"1001","chapters":[{"item_id":"2001","title":"第1章 开篇"}]}}"#
        let chapterJSON = #"{"ok":true,"data":{"paragraphs":["第一段内容。","第二段内容。"]}}"#

        let transport = CapturingTransport(routes: [
            "\(base)/search?key=%E8%9B%AE%E8%8D%92&page=1": searchJSON,
            "\(base)/search?key=%E7%8E%84%E5%B9%BB&page=1": searchJSON,
            "\(base)/book?book_id=1001": bookJSON,
            "\(base)/toc?book_id=1001": tocJSON,
            "\(base)/chapter?book_id=1001&item_id=2001": chapterJSON
        ])
        let service = PureReadBookSourceService(transport: transport)

        let hits = try await service.search(keyword: "蛮荒", page: 1, source: source)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].title, "蛮荒纪")
        XCTAssertEqual(hits[0].author, "丧狐")

        let cats = PureReadBookSourceService.exploreCategories(for: source)
        XCTAssertEqual(cats.count, 1)
        let exploreHits = try await service.fetchExploreBooks(categoryURL: cats[0].url, page: 1, source: source)
        XCTAssertEqual(exploreHits.count, 1)
        XCTAssertEqual(exploreHits[0].title, "蛮荒纪")

        let detail = try await service.fetchBookDetail(book: hits[0].toBook(), source: source)
        XCTAssertEqual(detail.intro, "详细简介")
        XCTAssertTrue(detail.tocUrl.hasPrefix("\(base)/toc?book_id=1001,"))

        // Also verify direct fetchChapters without pre-populated tocUrl automatically resolves tocUrl via fetchBookDetail
        let directChapters = try await service.fetchChapters(book: hits[0].toBook(), source: source)
        XCTAssertEqual(directChapters.count, 1)
        XCTAssertEqual(directChapters[0].title, "第1章 开篇")

        let chapters = try await service.fetchChapters(book: detail, source: source)
        XCTAssertEqual(chapters.count, 1)
        XCTAssertEqual(chapters[0].title, "第1章 开篇")
        XCTAssertFalse(chapters[0].isVolume)

        let content = try await service.fetchChapterContent(chapter: chapters[0], book: detail, source: source)
        XCTAssertTrue(content.contains("第一段内容。"))
        XCTAssertTrue(content.contains("第二段内容。"))

        let recorded = transport.captured.withLock { $0 }
        XCTAssertEqual(recorded.count, 7)
        XCTAssertTrue(recorded.allSatisfy { $0.auth == "Bearer secret-token" })
        XCTAssertEqual(recorded[0].timeout, 25)
        XCTAssertEqual(recorded[6].timeout, 35)
    }

    /// 针对单个外部书源（本地文件或 URL）的真实 PureRead 引擎全链路验证（仅在设置环境变量时执行）。
    func testLiveSingleBookSourceEndToEnd() async throws {
        let env = ProcessInfo.processInfo.environment
        let data: Data
        if let urlStr = env["PUREREAD_LIVE_SINGLE_SOURCE_URL"], let url = URL(string: urlStr) {
            let (fetched, _) = try await URLSession.shared.data(from: url)
            data = fetched
        } else if let path = env["PUREREAD_LIVE_SINGLE_SOURCE_PATH"] {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } else {
            return
        }

        let sources = try JSONDecoder().decode([PureReadBookSource].self, from: data)
        let source = try XCTUnwrap(sources.first)
        let keyword = env["PUREREAD_LIVE_KEYWORD"] ?? "蛮荒"

        let stack = PureReadNetworkStack()
        let service = PureReadBookSourceService(transport: stack.pipeline)

        // 1. 搜索
        let hits = try await service.search(keyword: keyword, page: 1, source: source)
        XCTAssertFalse(hits.isEmpty, "搜索应返回书籍")
        let firstHit = hits[0]
        print("[LIVE-SINGLE] search hits=\(hits.count), first=《\(firstHit.title)》/\(firstHit.author), bookUrl=\(firstHit.bookUrl)")

        // 2. 发现
        let categories = PureReadBookSourceService.exploreCategories(for: source)
        XCTAssertFalse(categories.isEmpty, "应解析出发现分类")
        let exploreHits = try await service.fetchExploreBooks(categoryURL: categories[0].url, page: 1, source: source)
        XCTAssertFalse(exploreHits.isEmpty, "发现分类应返回书籍")
        print("[LIVE-SINGLE] explore categories=\(categories.count), firstCat=\(categories[0].title), hits=\(exploreHits.count)")

        // 3. 模拟 PureReadBookDetailView 直接拉目录（book.tocUrl 为空）
        let directChapters = try await service.fetchChapters(book: firstHit.toBook(), source: source)
        XCTAssertFalse(directChapters.isEmpty, "直接拉目录应返回完整章节列表")
        print("[LIVE-SINGLE] direct fetchChapters count=\(directChapters.count), first=\(directChapters[0].title)")

        // 4. 模拟 PureReadSourcesView 调试路径（先 fetchBookDetail 再 fetchChapters）
        let detailed = try await service.fetchBookDetail(book: firstHit.toBook(), source: source)
        let detailChapters = try await service.fetchChapters(book: detailed, source: source)
        XCTAssertEqual(detailChapters.count, directChapters.count)
        print("[LIVE-SINGLE] detail+toc count=\(detailChapters.count), tocUrl=\(detailed.tocUrl)")

        // 5. 拉取首章正文
        let firstChapter = try XCTUnwrap(directChapters.first(where: { !$0.isVolume }))
        let body = try await service.fetchChapterContent(chapter: firstChapter, book: detailed, source: source)
        XCTAssertGreaterThanOrEqual(body.count, 500, "正文应为完整章节内容")
        XCTAssertFalse(body.contains("<p>"), "正文应已清洗 HTML 标签")
        print("[LIVE-SINGLE] chapter=\(firstChapter.title), chars=\(body.count)")

        // 6. 深度三阶段健康检测
        let report = await service.checkSourceHealth(source: source, mode: .deep, keyword: keyword)
        print("[LIVE-SINGLE] health status=\(report.status), detail=\(report.detail)")
        XCTAssertTrue(report.status == .healthy || report.status == .slow, "深度健康检测应通过，实际：\(report.status) / \(report.detail)")

        // 7. 通用段评协议（如书源声明了 ruleParaComments）
        if PureReadBookSourceService.supportsParagraphComments(source: source) {
            let summary = try await service.fetchParagraphCommentSummary(chapter: firstChapter, book: detailed, source: source)
            XCTAssertFalse(summary.items.isEmpty, "段评汇总应返回有评论的段落")
            let firstBadge = summary.items[0]
            let page = try await service.fetchParagraphComments(
                chapter: firstChapter,
                book: detailed,
                source: source,
                paragraphKey: firstBadge.paragraphKey,
                sort: .hot
            )
            XCTAssertFalse(page.comments.isEmpty, "单段段评列表应返回真实评论")
            print("[LIVE-SINGLE] paraComments total=\(summary.totalComments), badged=\(summary.items.count), p[\(firstBadge.paragraphIndex)]=\(firstBadge.count)c, firstComment=\(page.comments[0].authorName)")
        }
    }

    func testGenericParagraphCommentsProtocolAndCache() async throws {
        final class ParaTransport: PureReadHTTPTransport, @unchecked Sendable {
            let routes: [String: String]
            let hits = LockedBox<[String]>([])
            init(routes: [String: String]) { self.routes = routes }

            func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
                let url = request.urlRequest.url!
                hits.withLock { $0.append(url.absoluteString) }
                XCTAssertEqual(request.urlRequest.value(forHTTPHeaderField: "Authorization"), "Bearer tok-1")
                let body = routes[url.absoluteString] ?? ""
                return PureReadHTTPResponse(
                    data: Data(body.utf8),
                    statusCode: body.isEmpty ? 404 : 200,
                    headers: ["Content-Type": "application/json; charset=utf-8"],
                    finalURL: url
                )
            }
        }

        let badge1 = PureReadParagraphCommentBadge(paragraphIndex: 0, paragraphKey: "0", count: 1989, isHot: true)
        let badge2 = PureReadParagraphCommentBadge(paragraphIndex: 1, paragraphKey: "1", count: 12500)
        XCTAssertEqual(badge1.compactCountText, "2k")
        XCTAssertEqual(badge2.compactCountText, "1.2w")

        let sourceJSON = """
        {
          "bookSourceUrl": "https://demo.bridge.test/#v1",
          "bookSourceName": "通用段评源",
          "header": "{\\"Accept\\":\\"application/json\\",\\"Authorization\\":\\"Bearer tok-1\\"}",
          "ruleParaComments": {
            "summaryUrl": "@js: String(chapterUrl).replace('/chapter?', '/para-comments/summary?')",
            "listUrl": "@js: String(chapterUrl).replace('/chapter?', '/para-comments/list?') + '&paragraph_key=' + encodeURIComponent(paragraphKey) + '&sort=' + encodeURIComponent(sort) + '&cursor=' + encodeURIComponent(cursor || '0')",
            "supportedSorts": ["hot", "latest"]
          }
        }
        """
        let source = try JSONDecoder().decode(PureReadBookSource.self, from: Data(sourceJSON.utf8))
        XCTAssertTrue(PureReadBookSourceService.supportsParagraphComments(source: source))

        let book = PureReadBook(bookUrl: "https://demo.bridge.test/toc?book_id=1", origin: source.bookSourceUrl, name: "测试")
        let chapter = PureReadChapter(bookUrl: book.bookUrl, url: "https://demo.bridge.test/chapter?book_id=1&item_id=2", title: "第1章", index: 0)

        let summaryResp = #"{"ok":true,"data":{"totalComments":45,"items":[{"paragraphIndex":0,"paragraphKey":"0","count":45,"isHot":true,"hasAuthorComment":true,"quotePreview":"第一段"}]}}"#
        let listResp = #"{"ok":true,"data":{"paragraphKey":"0","paragraphQuote":"第一段全文","totalCount":45,"sort":"hot","hasMore":true,"nextCursor":"20","comments":[{"id":"c1","authorName":"书友甲","authorBadges":["作者"],"content":"写得好","likeCount":88,"replyCount":2,"hasAuthorLike":true,"createdAt":1734557968,"topReplies":[{"id":"r1","authorName":"书友乙","content":"确实","likeCount":3}],"imageURLs":[]}]}}"#

        let transport = ParaTransport(routes: [
            "https://demo.bridge.test/para-comments/summary?book_id=1&item_id=2": summaryResp,
            "https://demo.bridge.test/para-comments/list?book_id=1&item_id=2&paragraph_key=0&sort=hot&cursor=0": listResp
        ])
        let service = PureReadBookSourceService(transport: transport)

        let summary1 = try await service.fetchParagraphCommentSummary(chapter: chapter, book: book, source: source)
        let summary2 = try await service.fetchParagraphCommentSummary(chapter: chapter, book: book, source: source)
        XCTAssertEqual(summary1, summary2)
        XCTAssertEqual(summary1.items.count, 1)
        XCTAssertEqual(summary1.items[0].hasAuthorComment, true)

        let page1 = try await service.fetchParagraphComments(chapter: chapter, book: book, source: source, paragraphKey: "0", sort: .hot)
        XCTAssertEqual(page1.totalCount, 45)
        XCTAssertEqual(page1.nextCursor, "20")
        XCTAssertEqual(page1.comments.first?.authorName, "书友甲")
        XCTAssertEqual(page1.comments.first?.topReplies.first?.authorName, "书友乙")
        // Second summary call hit cache, so total HTTP requests == 2
        XCTAssertEqual(transport.hits.withLock { $0.count }, 2)
    }
}
