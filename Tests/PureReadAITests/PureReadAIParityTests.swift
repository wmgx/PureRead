import CryptoKit
import Foundation
import XCTest
@testable import PureReadAI
@testable import PureReadFoundation
@testable import PureReadStorage

private struct ParityMockBook: PureReadBookIdentity {
    var bookUrl: String
    var name: String
    var author: String
}

private final class ParityMockRoute: Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    let host: String
    let baseURL: String
    let handlerBox = LockedBox<Handler?>(nil)
    let requestCountBox = LockedBox<Int>(0)

    init(host: String) {
        self.host = host
        self.baseURL = "https://\(host)/v1"
    }

    func unregister() {
        ParityMockURLProtocol.unregister(host: host)
    }
}

private final class ParityMockURLProtocol: URLProtocol {
    private static let routesByHost = LockedBox<[String: ParityMockRoute]>([:])

    static func register(host: String) -> ParityMockRoute {
        let key = host.lowercased()
        let route = ParityMockRoute(host: key)
        routesByHost.withLock { $0[key] = route }
        return route
    }

    static func unregister(host: String) {
        let key = host.lowercased()
        _ = routesByHost.withLock { $0.removeValue(forKey: key) }
    }

    private static func route(for request: URLRequest) -> ParityMockRoute? {
        guard let host = request.url?.host?.lowercased() else { return nil }
        return routesByHost.withLock { $0[host] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let route = Self.route(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        route.requestCountBox.withLock { $0 += 1 }
        guard let handler = route.handlerBox.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class PureReadAIParityTests: XCTestCase {
    private func makeTestStack() throws -> (dir: URL, stack: PureReadStorageStack) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadAIParity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stack = try PureReadStorageStack(url: dir.appendingPathComponent("parity.sqlite"))
        return (dir, stack)
    }

    private func makeIsolatedMockEnv(stack: PureReadStorageStack) -> (
        service: PureReadAIService,
        route: ParityMockRoute,
        cleanup: () -> Void
    ) {
        let scopeID = UUID().uuidString.lowercased()
        let host = "mock-\(scopeID).parity.local"
        let suiteName = "pureread.parity.\(scopeID)"
        let route = ParityMockURLProtocol.register(host: host)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ParityMockURLProtocol.self]
        let session = URLSession(configuration: config)
        let service = PureReadAIService(
            kvStore: stack.kv,
            session: session,
            keychainStore: PureReadKeychainStore(service: suiteName, useMemoryOnly: true),
            userDefaultsSuiteName: suiteName
        )
        let defaults = UserDefaults(suiteName: suiteName)
        return (service, route, {
            route.unregister()
            defaults?.removePersistentDomain(forName: suiteName)
        })
    }

    // MARK: - Pillar 1: Canonical Book Key & Multi-Session Chat Persistence

    func testCanonicalBookKeyDeterminismNormalizationAndFallback() {
        let keyA = PureReadAIService.canonicalBookKey(
            bookName: "诡秘之主",
            author: "爱潜水的乌贼",
            fallbackBookUrl: "https://source-a.example/book/1"
        )
        let keyB = PureReadAIService.canonicalBookKey(
            bookName: "  诡秘之主 \n",
            author: " 爱潜水的乌贼 ",
            fallbackBookUrl: "https://source-b.example/book/999"
        )
        XCTAssertEqual(keyA, keyB, "同名同作者换源后规范主键必须保持一致")
        XCTAssertEqual(keyA.count, 64, "应为 64 位小写 SHA256 十六进制字符串")

        let diffAuthor = PureReadAIService.canonicalBookKey(
            bookName: "诡秘之主",
            author: "其他作者",
            fallbackBookUrl: "https://source-a.example/book/1"
        )
        XCTAssertNotEqual(keyA, diffAuthor)

        let fallback1 = PureReadAIService.canonicalBookKey(
            bookName: "   ",
            author: "爱潜水的乌贼",
            fallbackBookUrl: "https://source-a.example/book/1"
        )
        let fallback2 = PureReadAIService.canonicalBookKey(
            bookName: "",
            author: "",
            fallbackBookUrl: "https://source-b.example/book/2"
        )
        XCTAssertNotEqual(fallback1, fallback2, "书名为空时应回退至 fallbackBookUrl")
        XCTAssertEqual(
            fallback1,
            PureReadAIService.canonicalBookKey(bookName: "", author: "", fallbackBookUrl: "https://source-a.example/book/1")
        )
    }

    // MARK: - Pillar 2: Wiki Model Upgrades (Lore, Foreshadowing, Anti-Spoiler, Merge/Rename/Delete, JobManager, EnrichLore)

    // MARK: - Pillar 3: Structured Quick Explain, Streaming Formatter & Anti-Spoiler Clamp

    func testStreamingFormatterSplitReasoningPreviewAndTolerantParse() {
        // 1. splitReasoning: 闭合、未闭合、多段、普通文本
        let unclosed = "<think>正在结合前文梳理典故，不要剧透"
        let s1 = PureReadAIStreamingFormatter.splitReasoning(unclosed)
        XCTAssertEqual(s1.reasoning, "正在结合前文梳理典故，不要剧透")
        XCTAssertEqual(s1.content, "")

        let closed = "<think>先查官职</think>\n\n御史中丞掌管监察。"
        let s2 = PureReadAIStreamingFormatter.splitReasoning(closed)
        XCTAssertEqual(s2.reasoning, "先查官职")
        XCTAssertEqual(s2.content, "御史中丞掌管监察。")

        let plain = "普通正文，无思考标签"
        let s3 = PureReadAIStreamingFormatter.splitReasoning(plain)
        XCTAssertNil(s3.reasoning)
        XCTAssertEqual(s3.content, plain)

        // 2. previewExplainStream: 隐藏原始 JSON 花括号与键名，增量提取已流出字段
        let earlyJSON = "<think>分析词义</think>\n```json\n{\"bri"
        let p1 = PureReadAIStreamingFormatter.previewExplainStream(earlyJSON)
        XCTAssertEqual(p1.reasoning, "分析词义")
        XCTAssertNil(p1.brief)
        XCTAssertNil(p1.detail)
        XCTAssertNil(p1.note)

        let partialJSON = "<think>分析词义</think>\n{\"brief\":\"古代监察要职\",\"detail\":\"负责弹劾百官\\n并执掌"
        let p2 = PureReadAIStreamingFormatter.previewExplainStream(partialJSON)
        XCTAssertEqual(p2.brief, "古代监察要职")
        XCTAssertEqual(p2.detail, "负责弹劾百官\n并执掌")
        XCTAssertNil(p2.note)

        let fullStream = "{\"brief\":\"古代监察要职\",\"detail\":\"负责弹劾百官。\",\"historicalOrContextNote\":\"汉代置御史中丞\"}"
        let p3 = PureReadAIStreamingFormatter.previewExplainStream(fullStream)
        XCTAssertEqual(p3.brief, "古代监察要职")
        XCTAssertEqual(p3.detail, "负责弹劾百官。")
        XCTAssertEqual(p3.note, "汉代置御史中丞")

        // 3. parseQuickExplainResult: 标准 JSON（带 think + fence + 前后缀说明）
        let wrapped = """
        <think>校验无剧透</think>
        好的，释义如下：
        ```json
        {"brief": "指代朝廷监察长官", "detail": "御史中丞为汉唐时期的核心监察官，负责纠察百官。", "historicalOrContextNote": "见《汉书·百官公卿表》"}
        ```
        """
        let parsed = PureReadAIStreamingFormatter.parseQuickExplainResult(wrapped)
        XCTAssertEqual(parsed.brief, "指代朝廷监察长官")
        XCTAssertEqual(parsed.detail, "御史中丞为汉唐时期的核心监察官，负责纠察百官。")
        XCTAssertEqual(parsed.historicalOrContextNote, "见《汉书·百官公卿表》")
        XCTAssertEqual(parsed.reasoning, "校验无剧透")

        // 4. parseQuickExplainResult: 非 JSON 纯文本平滑降级到 detail
        let nonJSON = "<think>思考</think>这是一句化用自《左传》的委婉表达，意在试探对方立场。"
        let fallback = PureReadAIStreamingFormatter.parseQuickExplainResult(nonJSON)
        XCTAssertEqual(fallback.detail, "这是一句化用自《左传》的委婉表达，意在试探对方立场。")
        XCTAssertFalse(fallback.brief.isEmpty)
        XCTAssertNil(fallback.historicalOrContextNote)
        XCTAssertEqual(fallback.reasoning, "思考")
    }

    // MARK: - Pillar 4: Reader Text Entity Mention Matcher

    func testCJKMarkdownParserHandlesPunctuationBoldNoSpaceHeadingsTablesCodeAndLists() {
        let sample = """
        ```markdown
        ###核心矛盾
        **《庆余年》**的剧情中，*范闲*与`监察院`产生了~~旧约~~冲突，详见[百科](https://example.com)。
        ---
        > 第一行引用
        > 第二行引用
        1.紧接中文的有序列表
        - [x] 已完成伏笔
        | 人物 | 势力 |
        | --- | --- |
        | **林远** | 青云宗 |
        ```swift
        let x = 1
        ```
        ```
        """
        let blocks = PureReadAIMarkdownParser.parse(sample)
        XCTAssertTrue(blocks.contains(where: {
            if case .heading(3, let runs) = $0 { return runs.first?.text == "核心矛盾" }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .paragraph(let runs) = $0 {
                return runs.contains(where: { $0.text == "《庆余年》" && $0.style.contains(.bold) })
                    && runs.contains(where: { $0.text == "监察院" && $0.style.contains(.code) })
                    && runs.contains(where: { $0.text == "旧约" && $0.style.contains(.strikethrough) })
                    && runs.contains(where: { $0.text == "百科" && $0.linkURL == "https://example.com" })
            }
            return false
        }))
        XCTAssertTrue(blocks.contains(.divider))
        XCTAssertTrue(blocks.contains(where: {
            if case .blockquote(let paras) = $0 { return !paras.isEmpty }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .listItem(_, "1.", nil, let runs) = $0 { return runs.first?.text == "紧接中文的有序列表" }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .listItem(_, "•", true, let runs) = $0 { return runs.first?.text == "已完成伏笔" }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .table(let headers, let rows) = $0 {
                return headers.count == 2 && rows.count == 1
            }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .codeBlock("swift", let code) = $0 { return code == "let x = 1" }
            return false
        }))
    }

}
