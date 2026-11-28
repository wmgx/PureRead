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
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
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

    /// 返回未合并的原始多书源命中列表，用于多源选择器按书名/作者展开全部可选来源。
    public func searchAllRaw(
        keyword: String,
        page: Int = 1,
        sources: [PureReadBookSource],
        preferredSourceIDs: Set<String> = []
    ) async -> [PureReadSearchResult] {
        let enabled = sources.filter { $0.enabled && !($0.searchUrl ?? "").isEmpty }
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
        var collected: [PureReadSearchResult] = []
        for await outcome in stream {
            collected.append(contentsOf: outcome.payload)
        }
        return collected
    }

    /// 书源发现分类条目。
    public struct ExploreCategory: Identifiable, Hashable, Sendable {
        public let id: String
        public let title: String
        public let url: String

        public init(title: String, url: String) {
            self.id = "\(title)|\(url)"
            self.title = title
            self.url = url
        }
    }

    /// 解析书源 `exploreUrl`（兼容 JSON 数组与 `标题::链接` 换行/`&&` 格式）。
    public static func exploreCategories(for source: PureReadBookSource) -> [ExploreCategory] {
        guard let raw = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        if raw.hasPrefix("["),
           let data = raw.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            var list: [ExploreCategory] = []
            for item in arr {
                let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let url = (item["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !title.isEmpty && !url.isEmpty {
                    list.append(ExploreCategory(title: title, url: url))
                }
            }
            if !list.isEmpty { return list }
        }
        let normalized = raw.replacingOccurrences(of: "&&", with: "\n")
        var list: [ExploreCategory] = []
        for line in normalized.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let range = trimmed.range(of: "::") else { continue }
            let title = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let url = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty && !url.isEmpty {
                list.append(ExploreCategory(title: title, url: url))
            }
        }
        return list
    }

    /// 拉取单个发现分类频道的书籍列表（支持 `{{page}}` 分页）。
    public func fetchExploreBooks(
        categoryURL: String,
        page: Int = 1,
        source: PureReadBookSource
    ) async throws -> [PureReadSearchResult] {
        guard let rule = source.ruleExplore ?? source.ruleSearch,
              let listRule = rule.bookList, !listRule.isEmpty else {
            return []
        }
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: categoryURL,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            key: "",
            page: page
        )
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
        request.urlRequest.timeoutInterval = 12
        request.maxRetries = 1
        let response = try await transport.send(request)
        let baseUrl = response.finalURL.absoluteString
        let ctx = PureReadJSContext(baseUrl: baseUrl, key: "", page: page, source: source)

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

    /// 拉取并解析书籍详情。
    public func fetchBookDetail(book: PureReadBook, source: PureReadBookSource) async throws -> PureReadBook {
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: book.bookUrl,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl
        )
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
        let response = try await transport.send(request)
        let baseUrl = response.finalURL.absoluteString
        let ctx = PureReadJSContext(baseUrl: baseUrl, source: source, book: book)

        var updated = book
        guard let rule = source.ruleBookInfo else { return updated }
        var detailInput = response.decodedText
        if let initRule = rule.initializeRule?.trimmingCharacters(in: .whitespacesAndNewlines), !initRule.isEmpty {
            if let firstInit = try? await ruleEngine.evaluateList(rule: initRule, input: detailInput, context: ctx).first,
               !firstInit.isEmpty {
                detailInput = firstInit
            }
        }
        if let name = try await evaluateOptional(rule.name, input: detailInput, context: ctx), !name.isEmpty {
            updated.name = name
        }
        if let author = try await evaluateOptional(rule.author, input: detailInput, context: ctx), !author.isEmpty {
            updated.author = author
        }
        if let intro = try await evaluateOptional(rule.intro, input: detailInput, context: ctx), !intro.isEmpty {
            updated.intro = Self.cleanHTMLContentIfNeeded(intro)
        }
        if let cover = try await evaluateOptional(rule.coverUrl, input: detailInput, context: ctx), !cover.isEmpty {
            updated.coverUrl = PureReadURLTemplateEngine.resolveURL(cover, relativeTo: baseUrl)
        }
        if let tocUrl = try await evaluateOptional(rule.tocUrl, input: detailInput, context: ctx), !tocUrl.isEmpty {
            updated.tocUrl = PureReadURLTemplateEngine.resolveURL(tocUrl, relativeTo: baseUrl)
        }
        return updated
    }

    /// 拉取并解析目录列表（支持多页目录 `nextTocUrl`、卷标题 `isVolume`、去重与稳定重排索引）。
    public func fetchChapters(book: PureReadBook, source: PureReadBookSource) async throws -> [PureReadChapter] {
        guard let rule = source.ruleToc, let rawListRule = rule.chapterList, !rawListRule.isEmpty else {
            return []
        }
        let trimmedRule = rawListRule.trimmingCharacters(in: .whitespacesAndNewlines)
        let reverseChapters = trimmedRule.hasPrefix("-") && !trimmedRule.hasPrefix("--")
        let listRule = (reverseChapters || trimmedRule.hasPrefix("+"))
            ? String(trimmedRule.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmedRule

        let startURL = book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl
        var queue: [String] = [startURL]
        var requested: Set<String> = [startURL]
        var visited: Set<String> = []
        var chapters: [PureReadChapter] = []
        var seenChapterURLs: Set<String> = []
        let maxPages = 20
        var pageCount = 0

        while !queue.isEmpty && pageCount < maxPages {
            let currentURL = queue.removeFirst()
            pageCount += 1

            var request = try PureReadURLTemplateEngine.buildRequest(
                template: currentURL,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl
            )
            Self.applySourceHeaders(source.header, to: &request.urlRequest)
            let response = try await transport.send(request)
            let finalURL = response.finalURL.absoluteString
            guard visited.insert(finalURL).inserted else { continue }

            let ctx = PureReadJSContext(baseUrl: finalURL, source: source, book: book)
            let rawItems = try await ruleEngine.evaluateList(rule: listRule, input: response.decodedText, context: ctx)

            for itemHTML in rawItems {
                let title = try await evaluateOptional(rule.chapterName, input: itemHTML, context: ctx) ?? ""
                guard !title.isEmpty else { continue }
                let rawUrl = try await evaluateOptional(rule.chapterUrl, input: itemHTML, context: ctx) ?? ""
                let isVolumeFlag: Bool
                if let volRule = rule.isVolume, !volRule.isEmpty,
                   let volVal = try await evaluateOptional(volRule, input: itemHTML, context: ctx)?.lowercased() {
                    isVolumeFlag = !["", "0", "false", "no", "否"].contains(volVal)
                } else {
                    isVolumeFlag = rawUrl.isEmpty
                }
                let resolvedUrl: String
                if rawUrl.isEmpty || rawUrl.lowercased().hasPrefix("javascript:") {
                    resolvedUrl = "\(finalURL)#vol-\(chapters.count)"
                } else {
                    resolvedUrl = PureReadURLTemplateEngine.resolveURL(rawUrl, relativeTo: finalURL)
                }
                guard seenChapterURLs.insert(resolvedUrl).inserted else { continue }
                chapters.append(PureReadChapter(
                    bookUrl: book.bookUrl,
                    url: resolvedUrl,
                    title: title,
                    index: chapters.count,
                    isVolume: isVolumeFlag
                ))
            }

            if let nextRule = rule.nextTocUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !nextRule.isEmpty {
                let nextRaw = (try? await ruleEngine.evaluateList(rule: nextRule, input: response.decodedText, context: ctx)) ?? []
                for candidate in nextRaw {
                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("javascript:") else { continue }
                    let resolved = PureReadURLTemplateEngine.resolveURL(trimmed, relativeTo: finalURL)
                    if !resolved.isEmpty && !requested.contains(resolved) && !visited.contains(resolved) {
                        requested.insert(resolved)
                        queue.append(resolved)
                    }
                }
            }
        }

        if reverseChapters {
            chapters.reverse()
        }
        return chapters.enumerated().map { idx, ch in
            PureReadChapter(
                bookUrl: ch.bookUrl,
                url: ch.url,
                title: ch.title,
                index: idx,
                isVolume: ch.isVolume
            )
        }
    }

    /// 拉取并解析章节正文（支持 `nextContentUrl` 多页章节续页拼接 + 净化替换规则链）。
    public func fetchChapterContent(
        chapter: PureReadChapter,
        book: PureReadBook,
        source: PureReadBookSource,
        replaceRules: [PureReadReplaceRule] = [],
        nextChapterUrl: String? = nil
    ) async throws -> String {
        guard let rule = source.ruleContent, let contentRule = rule.content, !contentRule.isEmpty else {
            return ""
        }

        let stopURL = nextChapterUrl.map { PureReadURLTemplateEngine.resolveURL($0, relativeTo: chapter.url) }
        var queue: [String] = [chapter.url]
        var visited: Set<String> = []
        var pageTexts: [String] = []
        let maxPages = 10
        var pageCount = 0

        while !queue.isEmpty && pageCount < maxPages {
            let pageURL = queue.removeFirst()
            if let stopURL, !stopURL.isEmpty, pageURL == stopURL { break }
            guard visited.insert(pageURL).inserted else { continue }
            pageCount += 1

            var request = try PureReadURLTemplateEngine.buildRequest(
                template: pageURL,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl
            )
            Self.applySourceHeaders(source.header, to: &request.urlRequest)
            let response = try await transport.send(request)
            let finalURL = response.finalURL.absoluteString
            if finalURL != pageURL {
                if let stopURL, !stopURL.isEmpty, finalURL == stopURL { break }
                visited.insert(finalURL)
            }

            let ctx = PureReadJSContext(
                baseUrl: finalURL,
                source: source,
                book: book,
                chapter: chapter
            )
            let rawPage = try await ruleEngine.evaluateString(rule: contentRule, input: response.decodedText, context: ctx)
            let cleanedPage = Self.cleanHTMLContentIfNeeded(rawPage)
            if !cleanedPage.isEmpty {
                pageTexts.append(cleanedPage)
            }

            if let nextRule = rule.nextContentUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !nextRule.isEmpty {
                let nextRaw = (try? await ruleEngine.evaluateList(rule: nextRule, input: response.decodedText, context: ctx)) ?? []
                for candidate in nextRaw {
                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("javascript:") else { continue }
                    let resolved = PureReadURLTemplateEngine.resolveURL(trimmed, relativeTo: finalURL)
                    guard !resolved.isEmpty, !visited.contains(resolved) else { continue }
                    if let stopURL, !stopURL.isEmpty, resolved == stopURL { continue }
                    // 仅当下一页 URL 与当前章属同章节分页（含 `_2` / `-2` / `page=` 或同一路径前缀），避免误跨入下一章或目录页
                    if Self.isLikelySameChapterNextPage(current: finalURL, next: resolved) {
                        queue.append(resolved)
                        break
                    }
                }
            }
        }

        var text = pageTexts.joined(separator: "\n")
        if let regexRule = rule.replaceRegex, !regexRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = Self.applyContentReplaceRegex(regexRule, to: text)
        }
        for replaceRule in replaceRules where replaceRule.isEnabled && replaceRule.scopeContent {
            if replaceRule.matchesScope(bookName: book.name, sourceUrl: source.bookSourceUrl) {
                text = replaceRule.apply(to: text)
            }
        }
        return text
    }

    private static func isLikelySameChapterNextPage(current: String, next: String) -> Bool {
        guard let curURL = URL(string: current), let nextURL = URL(string: next) else { return false }
        guard curURL.host?.lowercased() == nextURL.host?.lowercased() else { return false }
        let curStem = curURL.deletingPathExtension().lastPathComponent
        let nextStem = nextURL.deletingPathExtension().lastPathComponent
        if nextStem.hasPrefix(curStem + "_") || nextStem.hasPrefix(curStem + "-") {
            return true
        }
        if let q = nextURL.query?.lowercased(), q.contains("page=") || q.contains("p=") {
            return curURL.path == nextURL.path
        }
        return false
    }

    private static func applySourceHeaders(_ rawHeader: String?, to request: inout URLRequest) {
        guard let rawHeader else { return }
        let trimmed = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("@js:") else { return }
        let normalized = trimmed.replacingOccurrences(of: "'", with: "\"")
        if let data = normalized.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in dict {
                if let str = v as? String, !str.isEmpty {
                    request.setValue(str, forHTTPHeaderField: k)
                }
            }
        }
    }

    /// 将 `@html` 提取的正文自动转换为干净的自然段纯文本（保留段落换行，剥离脚本与冗余标签，解码常见 HTML 实体）。
    public static func cleanHTMLContentIfNeeded(_ raw: String) -> String {
        guard raw.contains("<") || raw.contains("&") else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var s = raw
        s = s.replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</(p|div|li|h[1-6]|tr)>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<(p|div)(\s+[^>]*)?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
        s = s.replacingOccurrences(of: "&emsp;", with: "\u{3000}")
        s = s.replacingOccurrences(of: "&ensp;", with: " ")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&apos;", with: "'")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        s = s.replacingOccurrences(of: "&amp;", with: "&")

        let lines = s
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    private static func applyContentReplaceRegex(_ rule: String, to text: String) -> String {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("##") else { return text }
        let parts = trimmed.dropFirst(2).components(separatedBy: "##")
        guard let pattern = parts.first, !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let replacement = parts.count > 1 ? parts[1] : ""
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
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
