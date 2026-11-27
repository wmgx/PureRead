import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadNetwork
import PureReadSearch
import PureReadModels
#endif

/// PureRead 端到端书源业务服务：
/// 串联 `PureReadNetwork`（隔离 Cookie + 流控熔断）+ `PureReadRuleEngine`（AST 缓存 + JS VM 池）+ `PureReadSearch`（域名错峰调度 + 增量聚合）。
public final class PureReadBookSourceService: Sendable {
    private let transport: any PureReadHTTPTransport
    private let ruleEngine: PureReadRuleEngine
    private let scheduler: PureReadAdaptiveSearchScheduler

    public init(
        transport: any PureReadHTTPTransport,
        ruleEngine: PureReadRuleEngine = PureReadRuleEngine(),
        scheduler: PureReadAdaptiveSearchScheduler = PureReadAdaptiveSearchScheduler()
    ) {
        self.transport = transport
        self.ruleEngine = ruleEngine
        self.scheduler = scheduler
    }

    /// 单书源搜索。
    public func search(
        keyword: String,
        page: Int = 1,
        source: PureReadBookSource
    ) async throws -> [PureReadSearchResult] {
        guard let searchUrl = source.searchUrl, !searchUrl.isEmpty,
              let rule = source.ruleSearch,
              let listRule = rule.bookList, !listRule.isEmpty else {
            return []
        }
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: searchUrl,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            key: keyword,
            page: page
        )
        request.urlRequest.timeoutInterval = 8
        request.maxRetries = 0
        let response = try await transport.send(request)
        let baseUrl = response.finalURL.absoluteString
        let ctx = PureReadJSContext(baseUrl: baseUrl, key: keyword, page: page, source: source)

        let rawItems = try await ruleEngine.evaluateList(rule: listRule, input: response.decodedText, context: ctx)
        var results: [PureReadSearchResult] = []
        results.reserveCapacity(rawItems.count)

        for itemHTML in rawItems {
            let title = try await evaluateOptional(rule.name, input: itemHTML, context: ctx) ?? ""
            let rawBookUrl = try await evaluateOptional(rule.bookUrl, input: itemHTML, context: ctx) ?? ""
            let resolvedBookUrl = PureReadURLTemplateEngine.resolveURL(rawBookUrl, relativeTo: baseUrl)
            guard !title.isEmpty, !resolvedBookUrl.isEmpty else { continue }

            let author = try await evaluateOptional(rule.author, input: itemHTML, context: ctx) ?? ""
            let rawCover = try await evaluateOptional(rule.coverUrl, input: itemHTML, context: ctx)
            let cover = rawCover.map { PureReadURLTemplateEngine.resolveURL($0, relativeTo: baseUrl) }
            let intro = try await evaluateOptional(rule.intro, input: itemHTML, context: ctx)
            let latest = try await evaluateOptional(rule.lastChapter, input: itemHTML, context: ctx)
            let category = try await evaluateOptional(rule.kind, input: itemHTML, context: ctx)
            let wordCount = try await evaluateOptional(rule.wordCount, input: itemHTML, context: ctx)

            results.append(PureReadSearchResult(
                bookUrl: resolvedBookUrl,
                title: title,
                author: author,
                sourceID: source.bookSourceUrl,
                sourceName: source.bookSourceName,
                category: category,
                wordCount: wordCount,
                coverURL: cover,
                intro: intro,
                latestChapter: latest
            ))
        }
        return results
    }

    /// 多书源自适应并发搜索与增量聚合。
    public func searchAll(
        keyword: String,
        page: Int = 1,
        sources: [PureReadBookSource],
        preferredSourceIDs: Set<String> = []
    ) async -> [PureReadSearchResult] {
        let enabled = sources.filter { $0.enabled && !($0.searchUrl ?? "").isEmpty }
        var aggregator = PureReadSearchAggregator<PureReadSearchResult>(
            qualityScores: Dictionary(uniqueKeysWithValues: enabled.map { ($0.bookSourceUrl, $0.weight) })
        )

        let stream = scheduler.runStream(
            items: enabled,
            descriptor: { source in
                PureReadSearchTaskDescriptor(
                    sourceID: source.bookSourceUrl,
                    host: source.host,
                    isComplexOrSlow: source.usesJavaScriptInSearch,
                    qualityBonus: source.weight
                )
            },
            preferredSourceIDs: preferredSourceIDs
        ) { source in
            do {
                let hits = try await self.search(keyword: keyword, page: page, source: source)
                return (payload: hits, resultCount: hits.count, succeeded: !hits.isEmpty)
            } catch {
                return (payload: [PureReadSearchResult](), resultCount: 0, succeeded: false)
            }
        }

        for await outcome in stream {
            aggregator.ingest(outcome.payload)
        }
        return aggregator.rankedResults(for: keyword)
    }

    /// 拉取并解析书籍详情。
    public func fetchBookDetail(book: PureReadBook, source: PureReadBookSource) async throws -> PureReadBook {
        let request = try PureReadURLTemplateEngine.buildRequest(
            template: book.bookUrl,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl
        )
        let response = try await transport.send(request)
        let baseUrl = response.finalURL.absoluteString
        let ctx = PureReadJSContext(baseUrl: baseUrl, source: source, book: book)

        var updated = book
        guard let rule = source.ruleBookInfo else { return updated }
        if let name = try await evaluateOptional(rule.name, input: response.decodedText, context: ctx), !name.isEmpty {
            updated.name = name
        }
        if let author = try await evaluateOptional(rule.author, input: response.decodedText, context: ctx), !author.isEmpty {
            updated.author = author
        }
        if let intro = try await evaluateOptional(rule.intro, input: response.decodedText, context: ctx), !intro.isEmpty {
            updated.intro = intro
        }
        if let cover = try await evaluateOptional(rule.coverUrl, input: response.decodedText, context: ctx), !cover.isEmpty {
            updated.coverUrl = PureReadURLTemplateEngine.resolveURL(cover, relativeTo: baseUrl)
        }
        if let tocUrl = try await evaluateOptional(rule.tocUrl, input: response.decodedText, context: ctx), !tocUrl.isEmpty {
            updated.tocUrl = PureReadURLTemplateEngine.resolveURL(tocUrl, relativeTo: baseUrl)
        }
        return updated
    }

    /// 拉取并解析目录列表。
    public func fetchChapters(book: PureReadBook, source: PureReadBookSource) async throws -> [PureReadChapter] {
        guard let rule = source.ruleToc, let listRule = rule.chapterList, !listRule.isEmpty else {
            return []
        }
        let targetUrl = book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl
        let request = try PureReadURLTemplateEngine.buildRequest(
            template: targetUrl,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl
        )
        let response = try await transport.send(request)
        let baseUrl = response.finalURL.absoluteString
        let ctx = PureReadJSContext(baseUrl: baseUrl, source: source, book: book)

        let rawItems = try await ruleEngine.evaluateList(rule: listRule, input: response.decodedText, context: ctx)
        var chapters: [PureReadChapter] = []
        chapters.reserveCapacity(rawItems.count)

        for (index, itemHTML) in rawItems.enumerated() {
            let title = try await evaluateOptional(rule.chapterName, input: itemHTML, context: ctx) ?? ""
            let rawUrl = try await evaluateOptional(rule.chapterUrl, input: itemHTML, context: ctx) ?? ""
            guard !title.isEmpty else { continue }
            let resolvedUrl = rawUrl.isEmpty ? "\(targetUrl)#\(index)" : PureReadURLTemplateEngine.resolveURL(rawUrl, relativeTo: baseUrl)
            chapters.append(PureReadChapter(
                bookUrl: book.bookUrl,
                url: resolvedUrl,
                title: title,
                index: index,
                isVolume: rawUrl.isEmpty
            ))
        }
        return chapters
    }

    /// 拉取并解析章节正文（支持净化替换规则链）。
    public func fetchChapterContent(
        chapter: PureReadChapter,
        book: PureReadBook,
        source: PureReadBookSource,
        replaceRules: [PureReadReplaceRule] = []
    ) async throws -> String {
        guard let rule = source.ruleContent, let contentRule = rule.content, !contentRule.isEmpty else {
            return ""
        }
        let request = try PureReadURLTemplateEngine.buildRequest(
            template: chapter.url,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl
        )
        let response = try await transport.send(request)
        let ctx = PureReadJSContext(
            baseUrl: response.finalURL.absoluteString,
            source: source,
            book: book,
            chapter: chapter
        )
        var text = try await ruleEngine.evaluateString(rule: contentRule, input: response.decodedText, context: ctx)
        for replaceRule in replaceRules where replaceRule.isEnabled && replaceRule.scopeContent {
            if replaceRule.matchesScope(bookName: book.name, sourceUrl: source.bookSourceUrl) {
                text = replaceRule.apply(to: text)
            }
        }
        return text
    }

    private func evaluateOptional(
        _ rule: String?,
        input: String,
        context: PureReadJSContext
    ) async throws -> String? {
        guard let rule, !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let value = try await ruleEngine.evaluateString(rule: rule, input: input, context: context)
        return value.isEmpty ? nil : value
    }
}
