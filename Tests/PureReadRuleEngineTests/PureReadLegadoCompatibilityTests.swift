import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadModels
@testable import PureReadNetwork
@testable import PureReadRuleEngine
@testable import PureReadStorage

private final class LegadoCompatMockTransport: PureReadHTTPTransport, @unchecked Sendable {
    struct Capture: Sendable {
        let method: String
        let url: String
        let headers: [String: String]
        let bodyData: Data?
    }

    private let handler: @Sendable (PureReadHTTPRequest) -> PureReadHTTPResponse
    let captures = LockedBox<[Capture]>([])

    init(handler: @escaping @Sendable (PureReadHTTPRequest) -> PureReadHTTPResponse) {
        self.handler = handler
    }

    func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        let req = request.urlRequest
        captures.withLock {
            $0.append(Capture(
                method: req.httpMethod ?? "GET",
                url: req.url?.absoluteString ?? "",
                headers: req.allHTTPHeaderFields ?? [:],
                bodyData: req.httpBody
            ))
        }
        return handler(request)
    }
}

final class PureReadLegadoCompatibilityTests: XCTestCase {

    // MARK: - P0: URL 模板宽容解析、GBK 编码与 Header 优先级

    func testLenientOptionsJSONGBKEncodingObjectBodyAndHeaderPrecedence() throws {
        // 1. 单引号选项 + GBK 表单编码
        let gbkPost = try PureReadURLTemplateEngine.buildRequest(
            template: "/search.php,{'method':'POST','charset':'gbk','body':'searchkey={{key}}&page={{page}}'}",
            baseUrl: "https://gbk.test#",
            key: "我的",
            page: 2,
            defaultHeaders: ["User-Agent": "SourceUA", "X-Custom": "from-source"]
        )
        XCTAssertEqual(gbkPost.urlRequest.httpMethod, "POST")
        XCTAssertEqual(gbkPost.urlRequest.url?.absoluteString, "https://gbk.test/search.php")
        XCTAssertEqual(gbkPost.requestedCharset, "gbk")
        let gbkBody = String(data: gbkPost.urlRequest.httpBody ?? Data(), encoding: .ascii)
        // GBK("我的") = CE D2 B5 C4
        XCTAssertEqual(gbkBody, "searchkey=%CE%D2%B5%C4&page=2")

        // 2. GBK GET URL 编码 + 无引号键 + 单条 headers 覆盖书源默认头
        let gbkGet = try PureReadURLTemplateEngine.buildRequest(
            template: "/s?wd={{key}},{charset:'gb2312', headers:{'User-Agent':'OverrideUA'}}",
            baseUrl: "https://gbk.test",
            key: "我的",
            defaultHeaders: ["User-Agent": "SourceUA", "X-Keep": "1"]
        )
        XCTAssertEqual(gbkGet.urlRequest.url?.absoluteString, "https://gbk.test/s?wd=%CE%D2%B5%C4")
        XCTAssertEqual(gbkGet.urlRequest.value(forHTTPHeaderField: "User-Agent"), "OverrideUA")
        XCTAssertEqual(gbkGet.urlRequest.value(forHTTPHeaderField: "X-Keep"), "1")

        // 3. 对象型 JSON body 且内部含裸 `{{key}}` / `{{page}}`
        let objBodyReq = try PureReadURLTemplateEngine.buildRequest(
            template: #"https://api.test/search,{"method":"POST","body":{"keyword":{{key}},"page_index":{{page}},"page_size":20}}"#,
            baseUrl: "https://api.test",
            key: "剑来",
            page: 3
        )
        XCTAssertEqual(objBodyReq.urlRequest.httpMethod, "POST")
        XCTAssertEqual(objBodyReq.urlRequest.value(forHTTPHeaderField: "Content-Type"), "application/json; charset=utf-8")
        let bodyJSON = try PureJSONValue.decode(data: XCTUnwrap(objBodyReq.urlRequest.httpBody))
        XCTAssertEqual(bodyJSON["keyword"]?.stringValue, "剑来")
        XCTAssertEqual(bodyJSON["page_index"]?.doubleValue, 3)
        XCTAssertEqual(bodyJSON["page_size"]?.doubleValue, 20)

        // 4. 智能中文引号配置能被正确剥离而不污染 URL
        let curlyReq = try PureReadURLTemplateEngine.buildRequest(
            template: "72332417.html,{webView:\u{201C}true\u{201D}}",
            baseUrl: "https://site.test/book/1/"
        )
        XCTAssertEqual(curlyReq.urlRequest.url?.absoluteString, "https://site.test/book/1/72332417.html")
    }

    // MARK: - P0: 规则编译器与求值器缺陷修复

    func testLeadingJSStageOrderCombinatorHashCustomAttrPseudoAndMetaDOM() async throws {
        let engine = PureReadRuleEngine()

        // 1. `<js>...</js>li a` 必须先执行 `<js>` 再执行 `li a`
        let embeddedHTML = #"<script>var Html = "%3Cul%3E%3Cli%3E%3Ca%20href%3D%22/c1%22%3E%E7%AC%AC%E4%B8%80%E7%AB%A0%3C/a%3E%3C/li%3E%3C/ul%3E";</script>"#
        let extracted = try await engine.evaluateList(
            rule: #"<js>decodeURIComponent(result.match(/Html = "(.*?)"/)[1])</js>li a@text"#,
            input: embeddedHTML
        )
        XCTAssertEqual(extracted, ["第一章"])

        // 2. `a##r1||b` 拆分 `||` 优先于 `##`，不得吞掉兜底分支 `b`
        let fallbackHTML = #"<div class="b">备用书名</div>"#
        let fallbackVal = try await engine.evaluateString(
            rule: ".a@text##广告##||.b@text",
            input: fallbackHTML
        )
        XCTAssertEqual(fallbackVal, "备用书名")

        // 3. `:contains(下一页)@href` 不得误判为正则
        let pagerHTML = #"<a href="/p1">上一页</a><a href="/p2">下一页</a>"#
        let nextHref = try await engine.evaluateString(rule: ":contains(下一页)@href", input: pagerHTML)
        XCTAssertEqual(nextHref, "/p2")

        // 4. 自定义 HTML 属性：`data-href`、`@onclick`、`div@data-bookid`
        let attrCard = #"<div class="book" data-href="/book/99" onclick="openBook('/book/88', '', '')" data-bookid="77">书</div>"#
        let dataHrefVal = try await engine.evaluateString(rule: "data-href", input: attrCard)
        let onclickVal = try await engine.evaluateString(rule: "@onclick@js:result.match(/\\('(.*?)', '', ''\\)/)[1]", input: attrCard)
        let dataBookIDVal = try await engine.evaluateString(rule: "div@data-bookid", input: attrCard)
        XCTAssertEqual(dataHrefVal, "/book/99")
        XCTAssertEqual(onclickVal, "/book/88")
        XCTAssertEqual(dataBookIDVal, "77")

        // 5. 完整 HTML 文档保留 `<head>` / `<meta>` / `<html>`
        let fullDoc = """
        <!DOCTYPE html>
        <html>
        <head><meta property="og:novel:book_name" content="深海余烬"></head>
        <body><h1>正文标题</h1></body>
        </html>
        """
        let metaName = try await engine.evaluateString(rule: #"meta[property="og:novel:book_name"]@content"#, input: fullDoc)
        XCTAssertEqual(metaName, "深海余烬")
        let htmlNode = try await engine.evaluateList(rule: "tag.html", input: fullDoc)
        XCTAssertEqual(htmlNode.count, 1)

        // 6. XPath 列表返回元素 HTML，`/text()` 与 `/@href` 返回纯文本
        let xpathHTML = #"<div id="alistbox"><a href="/b1">书一</a></div><div id="alistbox"><a href="/b2">书二</a></div>"#
        let xpCards = try await engine.evaluateList(rule: "//div[@id='alistbox']", input: xpathHTML)
        XCTAssertEqual(xpCards.count, 2)
        XCTAssertTrue(xpCards[0].contains("href=\"/b1\""))
        let xpHref = try await engine.evaluateString(rule: "//a/@href", input: xpCards[0])
        let xpText = try await engine.evaluateString(rule: "//a/text()", input: xpCards[0])
        XCTAssertEqual(xpHref, "/b1")
        XCTAssertEqual(xpText, "书一")
    }

    // MARK: - P0 + P1: JSONPath 数组自动展开、单/双大括号内联插值与 `@put` / `@get`

    func testJSONArrayUnwrappingInlineMustachesSingleBraceJSONPathAndPutGet() async throws {
        let engine = PureReadRuleEngine()

        // 1. 不带 `[*]` 的 JSONPath 与裸 JSON 路径自动拆分为元素列表
        let payload = #"{"data":{"books":[{"id":101,"name":"星辰变","tags":["仙侠","完结"]},{"id":102,"name":"雪中悍刀行","tags":["武侠"]}]}}"#
        let listA = try await engine.evaluateList(rule: "$.data.books", input: payload)
        let listB = try await engine.evaluateList(rule: "data.books", input: payload)
        XCTAssertEqual(listA.count, 2)
        XCTAssertEqual(listB.count, 2)
        let indexedBookName = try await engine.evaluateString(rule: "data.books[1].name", input: payload)
        XCTAssertEqual(indexedBookName, "雪中悍刀行")

        // JSONPath 切片与过滤表达式
        let filtered = try await engine.evaluateList(rule: "$.data.books[?(@.id==102)].name", input: payload)
        XCTAssertEqual(filtered, ["雪中悍刀行"])

        // 2. 单大括号 `{$.id}` 与双大括号 `{{$.name}}` 模板插值
        let firstBook = listA[0]
        let singleBraceURL = try await engine.evaluateString(rule: "https://api.test/toc?bookId={$.id}", input: firstBook)
        XCTAssertEqual(singleBraceURL, "https://api.test/toc?bookId=101")
        let doubleBraceText = try await engine.evaluateString(rule: "书名：{{$.name}}（{{$.tags}}）", input: firstBook)
        XCTAssertEqual(doubleBraceText, "书名：星辰变（仙侠,完结）")

        // 3. `@js:` 内嵌 `{{$.id}}` 预展开
        let jsWithMustache = try await engine.evaluateString(
            rule: "@js: var p = {'id': {{$.id}}}; 'book-' + p.id",
            input: firstBook
        )
        XCTAssertEqual(jsWithMustache, "book-101")

        // 4. `@put:{...}` 写入并在后续 `@get:{...}` / 纯 `@get:{l}\n<js>...` 中读取
        let (title, vars) = try await engine.evaluateListWithVariables(
            rule: "name@put:{'bid':'$.id'}",
            input: firstBook
        )
        XCTAssertEqual(title, ["星辰变"])
        XCTAssertEqual(vars["bid"], "101")

        let ctx = PureReadJSContext(variables: vars)
        let fromGet = try await engine.evaluateString(rule: "@get:{bid}\n<js>'ID=' + result</js>", input: firstBook, context: ctx)
        XCTAssertEqual(fromGet, "ID=101")
    }

    // MARK: - P0 + P1: 端到端多链接 `%0A` 修复、单页无 `chapterUrl`、跨详情/目录变量传递与 JS Header/URL

    func testEndToEndMultiLinkFirstURLSinglePageTocAndVariablePropagation() async throws {
        // 1. 卡片含多个 <a> 链接时 `bookUrl: "a@href"` 仅取首个链接，绝不拼 `%0A`
        let multiLinkSource = PureReadBookSource(
            bookSourceUrl: "https://multi.test",
            bookSourceName: "多链接站",
            header: #"@js:JSON.stringify({"X-Dynamic-Header": source.getKey()})"#,
            searchUrl: "{{cookie.removeCookie(source.getKey())}}/search?q={{key}}&p={{page-1}}",
            ruleSearch: .init(bookList: ".card", name: "a.0@text", bookUrl: "a@href"),
            ruleToc: .init(chapterList: ".ch a", chapterName: "text", chapterUrl: "href"),
            ruleContent: .init(
                content: "#body@html",
                replaceRegex: "@js:result.replace('【广告】', '')"
            )
        )

        let transport = LegadoCompatMockTransport { req in
            let url = req.urlRequest.url!
            let path = url.path + (url.query.map { "?\($0)" } ?? "")
            let html: String
            switch path {
            case "/search?q=%E5%89%91%E6%9D%A5&p=0":
                html = """
                <div class="card">
                  <a href="/book/100">剑来</a>
                  <a href="/author/fenghuo">烽火戏诸侯</a>
                  <a href="/book/100/latest">最新章</a>
                </div>
                """
            case "/book/100":
                html = #"<div class="ch"><a href="/book/100/c1">第一章 惊蛰</a></div>"#
            case "/book/100/c1":
                html = #"<div id="body"><p>二月二龙抬头。【广告】</p><p>少年陈平安走出泥瓶巷，踏上万里远游之路。</p></div>"#
            default:
                html = ""
            }
            return PureReadHTTPResponse(
                data: Data(html.utf8),
                statusCode: html.isEmpty ? 404 : 200,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                finalURL: url
            )
        }

        let service = PureReadBookSourceService(transport: transport)
        let hits = try await service.search(keyword: "剑来", page: 1, source: multiLinkSource)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].bookUrl, "https://multi.test/book/100")

        let chapters = try await service.fetchChapters(book: hits[0].toBook(), source: multiLinkSource)
        XCTAssertEqual(chapters.count, 1)
        let content = try await service.fetchChapterContent(chapter: chapters[0], book: hits[0].toBook(), source: multiLinkSource)
        XCTAssertEqual(content, "二月二龙抬头。\n少年陈平安走出泥瓶巷，踏上万里远游之路。")

        // 验证 `@js:` header 与 `{{page-1}}` 生效
        let firstCap = try XCTUnwrap(transport.captures.value.first)
        XCTAssertEqual(firstCap.headers["X-Dynamic-Header"], "https://multi.test")
        XCTAssertEqual(firstCap.url, "https://multi.test/search?q=%E5%89%91%E6%9D%A5&p=0")

        // 2. 单页诗词源（`ruleToc.chapterUrl == nil`）不得被误标为 `isVolume = true`
        let poemSource = PureReadBookSource(
            bookSourceUrl: "https://poem.test",
            bookSourceName: "古诗词单页源",
            searchUrl: "/s?q={{key}}",
            ruleSearch: .init(bookList: ".r", name: "a@text", bookUrl: "a@href"),
            ruleToc: .init(chapterList: "tag.html", chapterName: "h1@text", chapterUrl: nil),
            ruleContent: .init(content: ".poem-body@text")
        )
        let poemTransport = LegadoCompatMockTransport { req in
            let url = req.urlRequest.url!
            let html = url.path == "/s"
                ? #"<div class="r"><a href="/show/1.html">蝶恋花</a></div>"#
                : #"<!DOCTYPE html><html><head><title>蝶恋花</title></head><body><h1>蝶恋花</h1><div class="poem-body">槛菊愁烟兰泣露，罗幕轻寒，燕子双飞去。明月不谙离恨苦，斜光到晓穿朱户。</div></body></html>"#
            return PureReadHTTPResponse(data: Data(html.utf8), statusCode: 200, headers: [:], finalURL: url)
        }
        let poemService = PureReadBookSourceService(transport: poemTransport)
        let report = await poemService.checkSourceHealth(source: poemSource, mode: .deep, keyword: "蝶恋花")
        XCTAssertTrue(report.isUsable, "单页文章源应健康通过深度检查，实际：\(report.status) / \(report.detail)")
        XCTAssertEqual(report.chapterCount, 1)
        XCTAssertGreaterThanOrEqual(report.sampleBodyChars, 30)
    }

    func testBookDetailTocUrlVariablePropagationIntoChapterUrl() async throws {
        // 模拟 `爱下电子（繁）` 模式：详情页 `tocUrl` 中 `java.put("url", baseUrl)`，目录页 `chapterUrl` 用 `@get:{url}`
        let source = PureReadBookSource(
            bookSourceUrl: "https://ix.test",
            bookSourceName: "跨阶段变量源",
            ruleBookInfo: .init(
                tocUrl: #"{{java.put("url", baseUrl); "https://ix.test/novel/clist/"}},{"method":"POST","body":"bid=560271"}"#
            ),
            ruleToc: .init(
                chapterList: "$.data",
                chapterName: "title",
                chapterUrl: "@get:{url}p{{$.ordernum}}.html"
            )
        )
        let transport = LegadoCompatMockTransport { req in
            let url = req.urlRequest.url!
            if url.path.hasPrefix("/read/560271") {
                return PureReadHTTPResponse(data: Data("<html><body>详情页</body></html>".utf8), statusCode: 200, headers: [:], finalURL: url)
            }
            if url.path.hasPrefix("/novel/clist") {
                let json = #"{"data":[{"title":"第1章","ordernum":1},{"title":"第2章","ordernum":2}]}"#
                return PureReadHTTPResponse(data: Data(json.utf8), statusCode: 200, headers: [:], finalURL: url)
            }
            return PureReadHTTPResponse(data: Data(), statusCode: 404, headers: [:], finalURL: url)
        }
        let service = PureReadBookSourceService(transport: transport)
        let book = PureReadBook(bookUrl: "https://ix.test/read/560271/", origin: source.bookSourceUrl, name: "测试")
        let chapters = try await service.fetchChapters(book: book, source: source)
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].url, "https://ix.test/read/560271/p1.html")
        XCTAssertEqual(chapters[1].url, "https://ix.test/read/560271/p2.html")
    }

    // MARK: - P1: JS 宿主桥接全集验证（java / source / book / cookie / cache / org.jsoup）

    func testExpandedLegadoJSBridgeAPIs() async throws {
        let transport = LegadoCompatMockTransport { req in
            let url = req.urlRequest.url!
            if url.path == "/echo" {
                let body = req.urlRequest.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                return PureReadHTTPResponse(
                    data: Data("METHOD=\(req.urlRequest.httpMethod ?? "GET")|BODY=\(body)".utf8),
                    statusCode: 200,
                    headers: ["Location": "https://redirected.test/final"],
                    finalURL: url
                )
            }
            return PureReadHTTPResponse(data: Data("OK".utf8), statusCode: 200, headers: [:], finalURL: url)
        }
        let syncBridge = PureReadSyncHTTPBridge(transport: transport)
        let cookieJar = PureReadScopedCookieJar()
        let cacheStore = PureReadJSCacheStore()
        let evaluator = PureReadJSEvaluator(syncHTTPExecutor: syncBridge, cookieJar: cookieJar, cacheStore: cacheStore)

        let source = PureReadBookSource(bookSourceUrl: "https://bridge-js.test#tag", bookSourceName: "桥接测试")
        let book = PureReadBook(bookUrl: "https://bridge-js.test/b/1", origin: source.bookSourceUrl, name: "测试书")
        let ctx = PureReadJSContext(baseUrl: "https://bridge-js.test", key: "我的", page: 2, source: source, book: book)
        let sampleHTML = #"<table><tbody><tr><td><a href="/c/1">繁體書名</a></td></tr></tbody></table>"#

        let script = """
        java.log('testing');
        java.toast('hi');
        source.setVariable('sv1');
        book.putVariable('bv1', 'hello');
        cache.put('ck1', 'cv1', 60);
        cookie.setCookie('https://bridge-js.test', 'sid=abc123; theme=dark');

        var linkHref = java.getString('a@href', true);
        var els = java.getElements('td a');
        var jsoupHref = org.jsoup.Jsoup.parse(result).select('a').attr('href');
        var postResp = java.post('/echo', 'k=1', {'X-Test': 'yes'});
        var getResp = java.get('/echo', {});
        var crypto = java.createSymmetricCrypto('AES/CBC/PKCS5Padding', '1234567890123456', '6543210987654321');
        var enc = crypto.encryptBase64('PureReadSecret');
        var dec = crypto.decryptStr(enc);

        JSON.stringify({
          srcKey: source.getKey(),
          srcVar: source.getVariable(),
          bookVar: book.getVariable('bv1'),
          cacheVal: cache.get('ck1'),
          cookieSid: cookie.getKey('https://bridge-js.test', 'sid'),
          linkHref: linkHref,
          elCount: els.size(),
          elText: els.get(0).text(),
          jsoupHref: jsoupHref,
          t2s: java.t2s('繁體書名'),
          numCh: java.toNumChapter('第十二章 启程'),
          gbkUri: java.encodeURI('我的', 'gbk'),
          hmacLen: java.HMacHex('msg', 'HmacSHA256', 'secret').length,
          md516Len: java.md5Encode16('abc').length,
          hexRt: java.hexDecodeToString(java.hexEncodeToString('pure')),
          timeFmt: java.timeFormatUTC(1700000000000, 'yyyy-MM-dd', 0),
          postBody: postResp.body(),
          getLoc: getResp.headers('Location')[0],
          aesRt: dec,
          uaHasSafari: java.getWebViewUA().indexOf('Safari') >= 0
        });
        """

        let out = try await evaluator.evaluate(script: script, input: .string(sampleHTML), context: ctx)
        let json = try PureJSONValue.decode(string: out.value.stringValue)

        XCTAssertEqual(json["srcKey"]?.stringValue, "https://bridge-js.test#tag")
        XCTAssertEqual(json["srcVar"]?.stringValue, "sv1")
        XCTAssertEqual(json["bookVar"]?.stringValue, "hello")
        XCTAssertEqual(json["cacheVal"]?.stringValue, "cv1")
        XCTAssertEqual(json["cookieSid"]?.stringValue, "abc123")
        XCTAssertEqual(json["linkHref"]?.stringValue, "https://bridge-js.test/c/1")
        XCTAssertEqual(json["elCount"]?.doubleValue, 1)
        XCTAssertEqual(json["elText"]?.stringValue, "繁體書名")
        XCTAssertEqual(json["jsoupHref"]?.stringValue, "/c/1")
        XCTAssertEqual(json["t2s"]?.stringValue, "繁体书名")
        XCTAssertEqual(json["numCh"]?.stringValue, "第12章 启程")
        XCTAssertEqual(json["gbkUri"]?.stringValue, "%CE%D2%B5%C4")
        XCTAssertEqual(json["hmacLen"]?.doubleValue, 64)
        XCTAssertEqual(json["md516Len"]?.doubleValue, 16)
        XCTAssertEqual(json["hexRt"]?.stringValue, "pure")
        XCTAssertEqual(json["timeFmt"]?.stringValue, "2023-11-14")
        XCTAssertEqual(json["postBody"]?.stringValue, "METHOD=POST|BODY=k=1")
        XCTAssertEqual(json["getLoc"]?.stringValue, "https://redirected.test/final")
        XCTAssertEqual(json["aesRt"]?.stringValue, "PureReadSecret")
        XCTAssertEqual(json["uaHasSafari"]?.boolValue, true)
    }

    func testExploreCategoriesAsyncAndSearchRedirectToBookDetail() async throws {
        let source = PureReadBookSource(
            bookSourceUrl: "https://redir.test",
            bookSourceName: "直跳详情源",
            searchUrl: "/search?q={{key}}",
            exploreUrl: "@js: '玄幻::/cat/1\\n都市::/cat/2'",
            bookUrlPattern: #"https://redir\.test/book/\d+"#,
            ruleSearch: .init(bookList: ".none", name: "a@text", bookUrl: "a@href"),
            ruleBookInfo: .init(name: "h1@text", author: ".author@text", intro: ".intro@text")
        )
        let transport = LegadoCompatMockTransport { _ in
            PureReadHTTPResponse(
                data: Data(#"<h1>诡秘之主</h1><span class="author">爱潜水的乌贼</span><div class="intro">蒸汽与机械的浪潮中</div>"#.utf8),
                statusCode: 200,
                headers: [:],
                finalURL: URL(string: "https://redir.test/book/42")!
            )
        }
        let service = PureReadBookSourceService(transport: transport)

        let cats = await service.exploreCategoriesAsync(for: source)
        XCTAssertEqual(cats.count, 2)
        XCTAssertEqual(cats[0].title, "玄幻")

        let hits = try await service.search(keyword: "诡秘之主", source: source)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].title, "诡秘之主")
        XCTAssertEqual(hits[0].author, "爱潜水的乌贼")
        XCTAssertEqual(hits[0].bookUrl, "https://redir.test/book/42")
    }

    func testPolishEdgeCasesPaginationAngleBracketsCombinatorMustacheBareJSONFilterBookKindAndResultToArray() async throws {
        // 1. Legado `<page1,page2>` 分页语法
        let page1Req = try PureReadURLTemplateEngine.buildRequest(
            template: "https://blog.test/<,page/{{page}}/>?s={{key}}",
            baseUrl: "https://blog.test",
            key: "剑",
            page: 1
        )
        let page2Req = try PureReadURLTemplateEngine.buildRequest(
            template: "https://blog.test/<,page/{{page}}/>?s={{key}}",
            baseUrl: "https://blog.test",
            key: "剑",
            page: 2
        )
        XCTAssertEqual(page1Req.urlRequest.url?.absoluteString, "https://blog.test/?s=%E5%89%91")
        XCTAssertEqual(page2Req.urlRequest.url?.absoluteString, "https://blog.test/page/2/?s=%E5%89%91")

        let engine = PureReadRuleEngine()

        // 2. `||` 组合符与 `{{...}}` 内联模板混用（模拟 `若初文学`）
        let jsonCard = #"{"id":143}"#
        let fallbackURL = try await engine.evaluateString(
            rule: ".title@href||https://www.ruochu.com/book/{{$.id}}",
            input: jsonCard
        )
        XCTAssertEqual(fallbackURL, "https://www.ruochu.com/book/143")

        // 3. 裸 JSONPath 过滤表达式（模拟 `磨铁中文`）
        let motieTOC = #"{"data":{"data":[{"volume":true,"name":"第一卷"},{"volume":false,"name":"第1章 开始"}]}}"#
        let chaptersOnly = try await engine.evaluateList(rule: "data.data[?(@.volume == false)]", input: motieTOC)
        XCTAssertEqual(chaptersOnly.count, 1)
        let firstChapterJSON = try XCTUnwrap(chaptersOnly.first)
        let chTitle = try await engine.evaluateString(rule: "name", input: firstChapterJSON)
        XCTAssertEqual(chTitle, "第1章 开始")

        // 4. `attr` 自定义属性（模拟 `古典文学`）
        let attrAnchor = #"<a attr="/article/99&name=foo">正文</a>"#
        let attrHref = try await engine.evaluateString(rule: "attr##&name=.+", input: attrAnchor)
        XCTAssertEqual(attrHref, "/article/99")

        // 5. `book.kind` 透传到 `{{book.kind}}` 模板（模拟 `企鹅浏览`）
        let bookWithKind = PureReadBook(bookUrl: "https://qq.test/b", origin: "https://qq.test", name: "测试", category: "987654")
        let ctxKind = PureReadJSContext(baseUrl: "https://qq.test", book: bookWithKind)
        let qqTocURL = try await engine.evaluateString(
            rule: "https://novel.qq.test/all-chapter?bookId={{book.kind}}",
            input: "",
            context: ctxKind
        )
        XCTAssertEqual(qqTocURL, "https://novel.qq.test/all-chapter?bookId=987654")

        // 6. 上游 CSS 列表传给 `<js>` 时支持 `result.toArray().map(el => el.select(...))`
        let listHTML = #"<ul><li><a href="/a1">一</a></li><li><a href="/a2">二</a></li></ul>"#
        let mapped = try await engine.evaluateList(
            rule: "li<js>result.toArray().map(function(el){ return el.select('a').attr('href'); })</js>",
            input: listHTML
        )
        XCTAssertEqual(mapped, ["/a1", "/a2"])
    }

    // MARK: - P1.5: 裸 JSONPath 通配符、`&&` 进 JS 字符串合并、`@js:` 尾随 `##` 与跨阶段书籍变量持久化

    func testP15BareWildcardJSONPathMultiItemStringJSTrailingHashAfterJSAndCrossStageBookVars() async throws {
        let engine = PureReadRuleEngine()

        // 1. 裸 `data[*].directory[*]` 自动路由 JSONPath（模拟 `鲸云轻说`）
        let jyJSON = #"{"data":[{"directory":[{"title":"第1章"},{"title":"第2章"}]}]}"#
        let jyItems = try await engine.evaluateList(rule: "data[*].directory[*]", input: jyJSON)
        XCTAssertEqual(jyItems.count, 2)
        let jyFirstTitle = try await engine.evaluateString(rule: "title", input: jyItems[0])
        XCTAssertEqual(jyFirstTitle, "第1章")

        // 2. 字符串规则 `i@html&&a@text\n<js>result.replace(...)</js>` 合并为 String 传入 JS（模拟 `飞卢小说`）
        let falooLI = #"<li><i class="icon_close"></i><a href="/c1">第一章(求收藏)</a></li>"#
        let falooTitle = try await engine.evaluateString(
            rule: "i@html&&a@text##\\([^)]*\\)\n<js>result.replace(/\\s*\\n\\s*/, '').replace(/<i[^>]*><\\/i>/, '✿·')</js>",
            input: falooLI
        )
        XCTAssertEqual(falooTitle, "第一章")

        let falooWithIcon = #"<li><i class="icon_close">VIP</i><a href="/c1">第一章</a></li>"#
        let falooTitle2 = try await engine.evaluateString(
            rule: "i@html&&a@text\n<js>result.replace('VIP', '🔒').replace(/\\n/, ' ')</js>",
            input: falooWithIcon
        )
        XCTAssertEqual(falooTitle2, "🔒 第一章")

        // 3. `@js:` 后紧跟顶层 `##pattern##replacement` 正则替换（模拟 `磨铁中文`）
        let motieItem = #"{"free":false,"name":"正文 第一章 起始"}"#
        let motieTitle = try await engine.evaluateString(
            rule: "{$.free}{$.name}@js:result.replace('false', '✿·').replace('true', '')##正文\\s*",
            input: motieItem
        )
        XCTAssertEqual(motieTitle, "✿·第一章 起始")

        // 3b. 无引号 `@put:{bid:id}` 变量写入（模拟 `鲸云轻说` / `趣悦小说`）与前置筛选后 `<js>` 内 `java.getString` 回溯原始页面（模拟 `阿巴小说`）
        let unquotedPutJSON = #"{"id":426,"name":"测试轻小说"}"#
        let (putItems, putVars) = try await engine.evaluateListWithVariables(
            rule: "name@put:{bid:id}",
            input: unquotedPutJSON
        )
        XCTAssertEqual(putItems, ["测试轻小说"])
        XCTAssertEqual(putVars["bid"], "426")

        let abaTocJSON = #"{"data":{"freeContUrlPrefix":"https://cdn.aba.test/ch","chapterList":[{"volumeList":[{"chapterName":"第一章","contUrlSuffix":"/1.json"}]}]}}"#
        let (abaItems, abaVars) = try await engine.evaluateListWithVariables(
            rule: "$.data.chapterList[0].volumeList<js>java.put('freeUrlPre', java.getString('$.data.freeContUrlPrefix')); result</js>",
            input: abaTocJSON
        )
        XCTAssertEqual(abaItems.count, 1)
        XCTAssertEqual(abaVars["freeUrlPre"], "https://cdn.aba.test/ch")

        // 4. `search()` 中 `java.put('bid', ...)` 持久化到书籍上下文，供后续 `fetchChapters` / `fetchChapterContent` 读取（模拟 `阿巴小说` / `趣悦小说`）
        let crossStageSource = PureReadBookSource(
            bookSourceUrl: "https://aba.test",
            bookSourceName: "跨阶段变量测试源",
            searchUrl: "/search?q={{key}}",
            ruleSearch: .init(
                bookList: "$.data",
                name: "title",
                bookUrl: "$.bid<js>java.put('bid', result); '/book/' + result</js>"
            ),
            ruleBookInfo: .init(
                tocUrl: "/api/toc?bookId={{java.get('bid')}}"
            ),
            ruleToc: .init(
                chapterList: "$.chapters",
                chapterName: "name",
                chapterUrl: "/api/content?bookId={{java.get('bid')}}&cid={{$.cid}}"
            ),
            ruleContent: .init(content: "$.text")
        )
        let transport = LegadoCompatMockTransport { req in
            let url = req.urlRequest.url!
            let full = url.path + (url.query.map { "?\($0)" } ?? "")
            let body: String
            switch full {
            case "/search?q=%E6%B5%8B%E8%AF%95":
                body = #"{"data":[{"bid":"8369484","title":"测试星海纪元"}]}"#
            case "/book/8369484":
                body = #"<html><body>book detail</body></html>"#
            case "/api/toc?bookId=8369484":
                body = #"{"chapters":[{"cid":"1","name":"第1章 启航"}]}"#
            case "/api/content?bookId=8369484&cid=1":
                body = #"{"text":"群星璀璨，舰队正穿越跃迁门驶向未知星域，远方灯塔在黑暗中熠熠生辉。"}"#
            default:
                body = ""
            }
            return PureReadHTTPResponse(
                data: Data(body.utf8),
                statusCode: body.isEmpty ? 404 : 200,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                finalURL: url
            )
        }
        let service = PureReadBookSourceService(transport: transport)
        let report = await service.checkSourceHealth(source: crossStageSource, mode: .deep, keyword: "测试")
        XCTAssertTrue(report.isUsable, "跨阶段变量持久化源应健康通过，实际：\(report.status) / \(report.detail)")
        XCTAssertEqual(report.chapterCount, 1)
        XCTAssertGreaterThanOrEqual(report.sampleBodyChars, 30)
    }

    // MARK: - P2: 无头 WebView 渲染、WAF 自动过盾与 `java.webView` 桥接

    func testP2WebViewOptionWAFOverShieldAndJavaWebViewBridge() async throws {
        final class MockWebViewRenderer: PureReadWebViewRenderer, @unchecked Sendable {
            let received = LockedBox<[PureReadWebViewRenderRequest]>([])
            let handler: @Sendable (PureReadWebViewRenderRequest) -> PureReadWebViewRenderResult

            init(handler: @escaping @Sendable (PureReadWebViewRenderRequest) -> PureReadWebViewRenderResult) {
                self.handler = handler
            }

            func render(_ request: PureReadWebViewRenderRequest) async throws -> PureReadWebViewRenderResult {
                received.withLock { $0.append(request) }
                return handler(request)
            }
        }

        // 1. URL 配置 `webView: true` + `ruleContent.webJs` 自动路由至 WebViewRenderer
        let req = try PureReadURLTemplateEngine.buildRequest(
            template: "https://spa.test/search?q={{key}},{'webView':true,'webViewDelayTime':1200}",
            baseUrl: "https://spa.test",
            key: "星海"
        )
        XCTAssertTrue(req.useWebView)
        XCTAssertEqual(req.webViewDelaySeconds ?? 0, 1.2, accuracy: 0.01)

        let renderer = MockWebViewRenderer { r in
            if r.url.path == "/search" {
                return PureReadWebViewRenderResult(
                    html: #"<div class="item"><a href="/book/1">星海动态渲染书</a></div>"#,
                    finalURL: r.url,
                    cookieHeader: "cf_clearance=ok123"
                )
            }
            if r.url.path == "/book/1/c1" {
                return PureReadWebViewRenderResult(
                    html: #"<div id="txt">离屏 WebView 执行 webJs 后成功解锁的完整章节正文内容，超过三十个字。</div>"#,
                    finalURL: r.url,
                    jsResult: "done"
                )
            }
            return PureReadWebViewRenderResult(
                html: #"<div class="unlocked">过盾成功页面</div>"#,
                finalURL: r.url,
                jsResult: "wv_cookie=passed",
                cookieHeader: "cf_clearance=passed999"
            )
        }

        let plainTransport = LegadoCompatMockTransport { req in
            let url = req.urlRequest.url!
            if url.path == "/book/1" {
                return PureReadHTTPResponse(
                    data: Data(#"<div class="ch"><a href="/book/1/c1">第1章</a></div>"#.utf8),
                    statusCode: 200,
                    headers: [:],
                    finalURL: url
                )
            }
            // 若未走 WebView，返回 403 Cloudflare 挑战页
            return PureReadHTTPResponse(
                data: Data("<html><title>Just a moment...</title><script>cf-browser-verification</script></html>".utf8),
                statusCode: 403,
                headers: ["Content-Type": "text/html"],
                finalURL: url
            )
        }

        let cookieJar = PureReadScopedCookieJar()
        let wafMiddleware = PureReadWAFMiddleware.webViewOverShield(renderer: renderer, cookieJar: cookieJar)
        let pipeline = PureReadNetworkPipeline(baseTransport: plainTransport, middlewares: [wafMiddleware])

        // 验证 WAF 中间件识别挑战页并通过 WebView 过盾 + 写入 CookieJar
        let wafReq = PureReadHTTPRequest(
            urlRequest: URLRequest(url: URL(string: "https://spa.test/protected")!),
            scopeID: "https://spa.test"
        )
        let wafResp = try await pipeline.send(wafReq)
        XCTAssertEqual(wafResp.statusCode, 200)
        XCTAssertTrue(wafResp.decodedText.contains("过盾成功页面"))
        let savedCookie = await cookieJar.cookieHeader(for: URL(string: "https://spa.test/protected")!, scopeID: "https://spa.test")
        XCTAssertTrue(savedCookie?.contains("cf_clearance=passed999") == true)

        // 验证端到端 `webView: true` 搜索 + `ruleContent.webJs` 正文
        let wvSource = PureReadBookSource(
            bookSourceUrl: "https://spa.test",
            bookSourceName: "WebView 测试源",
            searchUrl: "/search?q={{key}},{'webView':true}",
            ruleSearch: .init(bookList: ".item", name: "a@text", bookUrl: "a@href"),
            ruleToc: .init(chapterList: ".ch a", chapterName: "text", chapterUrl: "href"),
            ruleContent: .init(content: "#txt@text", webJs: "window.unlock && window.unlock()")
        )
        let wvService = PureReadBookSourceService(
            transport: plainTransport,
            webViewRenderer: renderer
        )
        let report = await wvService.checkSourceHealth(source: wvSource, mode: .deep, keyword: "星海")
        XCTAssertTrue(report.isUsable, "WebView 书源应通过深度体检，实际：\(report.status) / \(report.detail)")

        // 验证 `java.webView(null, url, js)` 同步桥接
        let jsEval = PureReadJSEvaluator(cookieJar: cookieJar, webViewRenderer: renderer)
        let ctx = PureReadJSContext(baseUrl: "https://spa.test", source: wvSource)
        let jsOut = try await jsEval.evaluate(
            script: "java.webView(null, 'https://spa.test/challenge', 'document.cookie')",
            input: .string(""),
            context: ctx
        )
        XCTAssertEqual(jsOut.value.stringValue, "wv_cookie=passed")
    }

    // MARK: - P2: `loginUi` 动态表单解析、`PureReadSourceAuthStore` 持久化与兼容能力分析器

    func testP2SourceAuthStoreLoginUIParsingExecutionAndCompatibilityAnalyzer() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let storage = try PureReadStorageStack(url: tmpDir.appendingPathComponent("auth.sqlite3"), readerCount: 1)
        let kv = storage.kv

        let authStore = PureReadSourceAuthStore(backingStore: kv)
        let jsEval = PureReadJSEvaluator(authStore: authStore)
        let engine = PureReadRuleEngine(jsEvaluator: jsEval)

        let tokenSource = PureReadBookSource(
            bookSourceUrl: "https://member.test",
            bookSourceName: "会员 Token 源",
            loginUrl: """
            function login() {
              var info = source.getLoginInfoMap();
              var tok = info["Token"] || "";
              source.putLoginHeader(JSON.stringify({"Authorization": "Bearer " + tok}));
              return "登录成功:" + tok;
            }
            """,
            searchUrl: "/api/search?q={{key}}",
            ruleSearch: .init(bookList: "$.books", name: "name", bookUrl: "url"),
            extraFields: [
                "loginUi": .string("""
                [
                  { name: "Token", type: "password" },
                  { name: "登录", type: "button", action: "login()" }
                ]
                """)
            ]
        )

        // 1. 宽容解析无引号 `loginUi`
        let fields = await PureReadSourceAuthStore.parseLoginUI(for: tokenSource, ruleEngine: engine)
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(fields[0].name, "Token")
        XCTAssertEqual(fields[0].type, .password)
        XCTAssertEqual(fields[1].type, .button)
        XCTAssertEqual(fields[1].action, "login()")

        // 2. 执行登录脚本并验证 `source.putLoginHeader` 写入 + 后续搜索自动注入 Authorization 头
        let actionResult = try await PureReadSourceAuthStore.executeLoginAction(
            action: "login()",
            source: tokenSource,
            formValues: ["Token": "secret-9988"],
            ruleEngine: engine,
            authStore: authStore
        )
        XCTAssertEqual(actionResult, "登录成功:secret-9988")
        XCTAssertEqual(authStore.loginHeaderMap(for: tokenSource.bookSourceUrl)["Authorization"], "Bearer secret-9988")

        let authTransport = LegadoCompatMockTransport { req in
            let auth = req.urlRequest.value(forHTTPHeaderField: "Authorization")
            let body = (auth == "Bearer secret-9988")
                ? #"{"books":[{"name":"认证专属书","url":"/b/1"}]}"#
                : #"{"books":[]}"#
            return PureReadHTTPResponse(data: Data(body.utf8), statusCode: 200, headers: [:], finalURL: req.urlRequest.url!)
        }
        let service = PureReadBookSourceService(transport: authTransport, ruleEngine: engine, authStore: authStore)
        let hits = try await service.search(keyword: "测试", source: tokenSource)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].title, "认证专属书")

        // 3. 等待异步落盘后新建 Store 校验持久化恢复
        try await Task.sleep(nanoseconds: 150_000_000)
        let reloadedStore = PureReadSourceAuthStore(backingStore: kv)
        await reloadedStore.hydrateAll()
        XCTAssertEqual(reloadedStore.loginInfoMap(for: tokenSource.bookSourceUrl)["Token"], "secret-9988")
        XCTAssertEqual(reloadedStore.loginHeaderMap(for: tokenSource.bookSourceUrl)["Authorization"], "Bearer secret-9988")

        // 4. 兼容能力分析器：正确识别 Rhino JVM / LoginUI / WebView，且不误报 `org.jsoup.Jsoup`
        let loginCompat = PureReadSourceCompatibilityAnalyzer.analyze(tokenSource)
        XCTAssertEqual(loginCompat.tier, .requiresLogin)
        XCTAssertTrue(loginCompat.hasLoginUI)
        XCTAssertFalse(loginCompat.usesRhinoJVM)

        let rhinoSource = PureReadBookSource(
            bookSourceUrl: "https://rhino.test",
            bookSourceName: "Rhino 加密源",
            searchUrl: "/s?q={{key}}",
            ruleSearch: .init(bookList: "@js: var imp = new JavaImporter(Packages.javax.crypto.Cipher); imp"),
            ruleContent: .init(content: "@js: Packages.java.lang.String(result)")
        )
        let rhinoCompat = PureReadSourceCompatibilityAnalyzer.analyze(rhinoSource)
        XCTAssertEqual(rhinoCompat.tier, .unsupportedRhinoJVM)
        XCTAssertTrue(rhinoCompat.usesRhinoJVM)
        XCTAssertTrue(rhinoCompat.summaryText.contains("Rhino JVM"))

        let jsoupOnlySource = PureReadBookSource(
            bookSourceUrl: "https://jsoup.test",
            bookSourceName: "Jsoup 桥接源",
            searchUrl: "/s?q={{key}}",
            ruleSearch: .init(bookList: "@js: org.jsoup.Jsoup.parse(result).select('.book')")
        )
        let jsoupCompat = PureReadSourceCompatibilityAnalyzer.analyze(jsoupOnlySource)
        XCTAssertEqual(jsoupCompat.tier, .fullySupported)
        XCTAssertFalse(jsoupCompat.usesRhinoJVM)
    }

    func testLoginInfoJavaMapBridgeJSFieldInferenceLoginCheckAndRuleReview() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PureReadLoginReview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pool = try PureReadSQLitePool(url: dir.appendingPathComponent("auth.sqlite"), readerCount: 1)
        let kv = PureReadKeyValueEngine(pool: pool)
        let authStore = PureReadSourceAuthStore(backingStore: kv)

        // 1. 占位空 `loginUrl: {"url":"null"}` 不应被误判为需登录
        let nullLoginSource = PureReadBookSource(
            bookSourceUrl: "https://nulllogin.test",
            bookSourceName: "空登录占位源",
            loginUrl: "{\n  \"url\": \"null\"\n}",
            searchUrl: "/s?q={{key}}",
            ruleSearch: .init(bookList: "$.books[*]", name: "$.name", bookUrl: "$.url")
        )
        XCTAssertTrue(PureReadSourceAuthStore.isPlaceholderNullLoginURL(nullLoginSource.loginUrl))
        XCTAssertNil(PureReadSourceAuthStore.webLoginURL(for: nullLoginSource))
        XCTAssertEqual(PureReadSourceCompatibilityAnalyzer.analyze(nullLoginSource).tier, .fullySupported)

        // 2. 无 `loginUi` 的纯 JS `login()` 脚本自动提取字段 + `getLoginInfoMap().get(...)` Java Map 兼容
        let jsOnlySource = PureReadBookSource(
            bookSourceUrl: "https://jslogin.test",
            bookSourceName: "纯脚本登录源",
            loginUrl: """
            function login() {
                let info = source.getLoginInfoMap();
                let u = info.get("登录邮箱");
                let p = source.getLoginInfoMap().get("登录密码");
                if (u && p) {
                    source.putLoginHeader(JSON.stringify({"X-Auth": u + ":" + p}));
                }
            }
            """,
            loginCheckJs: """
            if (source.getLoginHeaderMap().get("X-Auth") === "reader@test.com:123456") {
                result = String(result).replace("LOCKED", "UNLOCKED");
            }
            result
            """,
            searchUrl: "/s?q={{key}}",
            exploreUrl: """
            [
              {"title":"男生频道","url":"","style":{"layout_flexBasisPercent":1}},
              {"title":"玄幻奇幻","url":"/cat/1","style":{"layout_flexGrow":1,"layout_flexBasisPercent":0.25}},
              {"title":"历史军事","url":"/cat/2","style":{"layout_flexGrow":1,"layout_flexBasisPercent":0.25}}
            ]
            """,
            ruleSearch: .init(bookList: "$.books[*]", name: "$.name", bookUrl: "$.url"),
            ruleContent: .init(content: "id.content@html"),
            ruleReview: .init(
                reviewUrl: "/reviews/summary?ch={{chapterUrl}}",
                reviewQuoteUrl: "/reviews/list?ch={{chapterUrl}}&p={{paragraphKey}}"
            )
        )

        let inferredFields = await PureReadSourceAuthStore.parseLoginUI(for: jsOnlySource)
        XCTAssertEqual(inferredFields.map(\.name), ["登录邮箱", "登录密码", "执行登录脚本"])
        XCTAssertEqual(inferredFields[0].type, .text)
        XCTAssertEqual(inferredFields[1].type, .password)
        XCTAssertEqual(inferredFields[2].type, .button)

        let jsEvaluator = PureReadJSEvaluator(authStore: authStore)
        let engine = PureReadRuleEngine(jsEvaluator: jsEvaluator)
        _ = try await PureReadSourceAuthStore.executeLoginAction(
            action: inferredFields[2].action,
            source: jsOnlySource,
            formValues: ["登录邮箱": "reader@test.com", "登录密码": "123456"],
            ruleEngine: engine,
            authStore: authStore
        )
        XCTAssertEqual(authStore.loginHeaderMap(for: jsOnlySource.bookSourceUrl)["X-Auth"], "reader@test.com:123456")

        // 3. Flexbox 发现布局解析（保留无 URL 分组标题与列宽比例，同时 `exploreCategories` 仅返回可点击项）
        let layoutItems = PureReadBookSourceService.exploreLayoutItems(for: jsOnlySource)
        XCTAssertEqual(layoutItems.count, 3)
        XCTAssertTrue(layoutItems[0].isGroupHeader)
        XCTAssertEqual(layoutItems[1].flexBasisPercent, 0.25)
        XCTAssertEqual(PureReadBookSourceService.exploreCategories(for: jsOnlySource).count, 2)

        // 4. 验证 `loginCheckJs` 改写响应、在线正文 `<img>` 内联标记提取与 Legado `ruleReview` 段评兼容（含动态鉴权头）
        let transport = LegadoCompatMockTransport { req in
            let urlStr = req.urlRequest.url?.absoluteString ?? ""
            let xAuth = req.urlRequest.value(forHTTPHeaderField: "X-Auth") ?? ""
            if urlStr.contains("/s?q=") {
                let payload = #"{"books":[{"name":"LOCKED神作","url":"/book/1"}]}"#
                return PureReadHTTPResponse(data: Data(payload.utf8), statusCode: 200, headers: [:], finalURL: req.urlRequest.url!)
            }
            if urlStr.contains("/reviews/summary") {
                let payload = xAuth == "reader@test.com:123456"
                    ? #"{"data":[{"paragraphIndex":0,"quoteId":"q-0","count":25,"topCommentPreview":"神来之笔"}]}"#
                    : #"{"data":[]}"#
                return PureReadHTTPResponse(data: Data(payload.utf8), statusCode: 200, headers: [:], finalURL: req.urlRequest.url!)
            }
            if urlStr.contains("/reviews/list") {
                let payload = #"{"comments":[{"id":"c1","nickName":"剑客","content":"这段伏笔绝了","voteCount":42}]}"#
                return PureReadHTTPResponse(data: Data(payload.utf8), statusCode: 200, headers: [:], finalURL: req.urlRequest.url!)
            }
            let html = #"<div id="content"><p>风雪夜归人。</p><img data-original="/assets/map.jpg" alt="北境地图"/><p>剑气纵横。</p></div>"#
            return PureReadHTTPResponse(data: Data(html.utf8), statusCode: 200, headers: [:], finalURL: req.urlRequest.url!)
        }

        let service = PureReadBookSourceService(transport: transport, ruleEngine: engine, authStore: authStore)
        let searchHits = try await service.search(keyword: "神作", source: jsOnlySource)
        XCTAssertEqual(searchHits.first?.title, "UNLOCKED神作")

        let book = PureReadBook(bookUrl: "https://jslogin.test/book/1", origin: jsOnlySource.bookSourceUrl, name: "测试书")
        let chapter = PureReadChapter(bookUrl: book.bookUrl, url: "https://jslogin.test/book/1/ch1.html", title: "第一章", index: 0)
        let content = try await service.fetchChapterContent(chapter: chapter, book: book, source: jsOnlySource)
        XCTAssertTrue(content.contains("[[IMG:https://jslogin.test/assets/map.jpg|北境地图]]"))

        XCTAssertTrue(PureReadBookSourceService.supportsParagraphComments(source: jsOnlySource))
        let summary = try await service.fetchParagraphCommentSummary(chapter: chapter, book: book, source: jsOnlySource)
        XCTAssertEqual(summary.items.count, 1)
        XCTAssertEqual(summary.items.first?.paragraphKey, "q-0")
        XCTAssertEqual(summary.items.first?.count, 25)

        let page = try await service.fetchParagraphComments(
            chapter: chapter,
            book: book,
            source: jsOnlySource,
            paragraphKey: "q-0"
        )
        XCTAssertEqual(page.comments.count, 1)
        XCTAssertEqual(page.comments.first?.authorName, "剑客")
        XCTAssertEqual(page.comments.first?.likeCount, 42)
    }
}
