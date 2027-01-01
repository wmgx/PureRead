import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadNetwork
import PureReadSearch
import PureReadModels
#endif

/// 书源健康检查模式。
public enum PureReadSourceHealthCheckMode: String, Codable, CaseIterable, Hashable, Sendable {
    case quick
    case deep
}

/// 书源健康检查状态。
public enum PureReadSourceHealthStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case healthy
    case slow
    case fakeAliveNoTOC
    case fakeAliveEmptyBody
    case failed
    case circuitOpen
}

/// 单书源健康检测报告。
public struct PureReadSourceHealthReport: Identifiable, Codable, Hashable, Sendable {
    public var id: String { sourceID }
    public let sourceID: String
    public let mode: PureReadSourceHealthCheckMode
    public let status: PureReadSourceHealthStatus
    public let searchLatencyMs: Int
    public let tocLatencyMs: Int?
    public let bodyLatencyMs: Int?
    public let totalLatencyMs: Int
    public let hitCount: Int
    public let chapterCount: Int
    public let sampleBodyChars: Int
    public let detail: String
    public let checkedAt: Date

    public init(
        sourceID: String,
        mode: PureReadSourceHealthCheckMode,
        status: PureReadSourceHealthStatus,
        searchLatencyMs: Int,
        tocLatencyMs: Int? = nil,
        bodyLatencyMs: Int? = nil,
        totalLatencyMs: Int,
        hitCount: Int,
        chapterCount: Int = 0,
        sampleBodyChars: Int = 0,
        detail: String,
        checkedAt: Date = Date()
    ) {
        self.sourceID = sourceID
        self.mode = mode
        self.status = status
        self.searchLatencyMs = max(0, searchLatencyMs)
        self.tocLatencyMs = tocLatencyMs.map { max(0, $0) }
        self.bodyLatencyMs = bodyLatencyMs.map { max(0, $0) }
        self.totalLatencyMs = max(0, totalLatencyMs)
        self.hitCount = max(0, hitCount)
        self.chapterCount = max(0, chapterCount)
        self.sampleBodyChars = max(0, sampleBodyChars)
        self.detail = detail
        self.checkedAt = checkedAt
    }

    public var isUsable: Bool {
        status == .healthy || status == .slow
    }

    public var shortBadgeText: String {
        switch status {
        case .healthy:
            if totalLatencyMs >= 1_000 {
                return String(format: "%.1fs", Double(totalLatencyMs) / 1_000.0)
            }
            return "\(totalLatencyMs)ms"
        case .slow:
            return String(format: "偏慢 %.1fs", Double(totalLatencyMs) / 1_000.0)
        case .fakeAliveNoTOC:
            return "无目录"
        case .fakeAliveEmptyBody:
            return "无正文"
        case .circuitOpen:
            return "频繁失败"
        case .failed:
            return "不可用"
        }
    }
}

/// 单书并发目录刷新结果。
public struct PureReadBookRefreshOutcome: Sendable {
    public let book: PureReadBook
    public let chapters: [PureReadChapter]?
    public let errorDescription: String?

    public init(
        book: PureReadBook,
        chapters: [PureReadChapter]?,
        errorDescription: String? = nil
    ) {
        self.book = book
        self.chapters = chapters
        self.errorDescription = errorDescription
    }
}

/// PureRead 端到端书源业务服务：
/// 串联 `PureReadNetwork`（隔离 Cookie + 流控熔断）+ `PureReadRuleEngine`（AST 缓存 + JS VM 池）+ `PureReadSearch`（域名错峰调度 + 增量聚合）。
public final class PureReadBookSourceService: Sendable {
    private let transport: any PureReadHTTPTransport
    private let ruleEngine: PureReadRuleEngine
    private let scheduler: PureReadAdaptiveSearchScheduler
    private let webViewRenderer: (any PureReadWebViewRenderer)?
    private let authStore: PureReadSourceAuthStore
    private let chapterPageRequests = ChapterPageRequests()
    private let paraCommentCache = ParaCommentCache()

    private actor ParaCommentCache {
        private var summaries: [String: (storedAt: Date, value: PureReadParagraphCommentSummary)] = [:]
        private var pages: [String: (storedAt: Date, value: PureReadParagraphCommentPage)] = [:]

        func summary(for key: String, ttl: TimeInterval = 600) -> PureReadParagraphCommentSummary? {
            guard let entry = summaries[key], Date().timeIntervalSince(entry.storedAt) < ttl else {
                summaries.removeValue(forKey: key)
                return nil
            }
            return entry.value
        }

        func storeSummary(_ value: PureReadParagraphCommentSummary, for key: String) {
            summaries[key] = (Date(), value)
            if summaries.count > 64, let oldest = summaries.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
                summaries.removeValue(forKey: oldest)
            }
        }

        func page(for key: String, ttl: TimeInterval = 300) -> PureReadParagraphCommentPage? {
            guard let entry = pages[key], Date().timeIntervalSince(entry.storedAt) < ttl else {
                pages.removeValue(forKey: key)
                return nil
            }
            return entry.value
        }

        func storePage(_ value: PureReadParagraphCommentPage, for key: String) {
            pages[key] = (Date(), value)
            if pages.count > 128, let oldest = pages.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
                pages.removeValue(forKey: oldest)
            }
        }
    }

    private actor ChapterPageRequests {
        struct Key: Hashable, Sendable {
            var request: URLRequest
            var headers: [String: String]?
            var timeout: TimeInterval
            var scope: String?
            var charset: String?
            var allowRedirects: Bool
            var retries: Int
            var bypassRateLimit: Bool
            var variables: [String: String]

            init(_ request: PureReadHTTPRequest) {
                self.request = request.urlRequest
                headers = request.urlRequest.allHTTPHeaderFields
                timeout = request.urlRequest.timeoutInterval
                scope = request.scopeID
                charset = request.requestedCharset
                allowRedirects = request.followRedirects
                retries = request.maxRetries
                bypassRateLimit = request.bypassRateLimit
                variables = request.variables
            }
        }

        private struct Pending {
            let id: UUID
            let task: Task<Void, Never>
            var waiters: [UUID: CheckedContinuation<PureReadHTTPResponse, Error>]
        }

        private var pending: [Key: Pending] = [:]

        func send(_ request: PureReadHTTPRequest, through transport: any PureReadHTTPTransport) async throws -> PureReadHTTPResponse {
            guard request.urlRequest.httpMethod == "GET", request.urlRequest.httpBody == nil,
                  request.urlRequest.httpBodyStream == nil else {
                return try await transport.send(request)
            }

            let key = Key(request)
            let id = UUID()
            let response: PureReadHTTPResponse = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    if pending[key] != nil {
                        pending[key]?.waiters[id] = continuation
                        return
                    }
                    let task = Task {
                        let result: Result<PureReadHTTPResponse, Error>
                        do { result = .success(try await transport.send(request)) }
                        catch { result = .failure(error) }
                        guard let finished = pending[key], finished.id == id else { return }
                        pending.removeValue(forKey: key)
                        for waiter in finished.waiters.values {
                            waiter.resume(with: result)
                        }
                    }
                    pending[key] = Pending(id: id, task: task, waiters: [id: continuation])
                }
            } onCancel: {
                Task { await self.cancel(key, waiter: id) }
            }
            try Task.checkCancellation()
            return response
        }

        private func cancel(_ key: Key, waiter id: UUID) {
            pending[key]?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            if pending[key]?.waiters.isEmpty == true {
                pending.removeValue(forKey: key)?.task.cancel()
            }
        }
    }

    public init(
        transport: any PureReadHTTPTransport,
        ruleEngine: PureReadRuleEngine = PureReadRuleEngine(),
        scheduler: PureReadAdaptiveSearchScheduler = PureReadAdaptiveSearchScheduler(),
        webViewRenderer: (any PureReadWebViewRenderer)? = nil,
        authStore: PureReadSourceAuthStore = .shared
    ) {
        self.transport = transport
        self.ruleEngine = ruleEngine
        self.scheduler = scheduler
        self.webViewRenderer = webViewRenderer
        self.authStore = authStore
    }

    private func sendOrRender(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        let needsWebView = request.useWebView
            || !(request.webJs?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(request.sourceRegex?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if needsWebView,
           let renderer = self.webViewRenderer ?? PureReadNetworkRegistry.shared.webViewRenderer,
           let url = request.urlRequest.url {
            let renderReq = PureReadWebViewRenderRequest(
                url: url,
                headers: request.urlRequest.allHTTPHeaderFields ?? [:],
                js: request.webJs,
                sourceRegex: request.sourceRegex,
                delaySeconds: request.webViewDelaySeconds ?? 0,
                timeoutSeconds: min(max(request.timeoutOverride ?? 18, 8), 30),
                scopeID: request.scopeID,
                waitForChallengeClearance: true
            )
            let rendered = try await renderer.render(renderReq)
            let payloadText: String
            if let regex = request.sourceRegex, !regex.isEmpty, let matched = rendered.matchedResourceURL, !matched.isEmpty {
                payloadText = matched
            } else if let webJs = request.webJs, !webJs.isEmpty, let jsRes = rendered.jsResult, !jsRes.isEmpty, rendered.html.isEmpty {
                payloadText = jsRes
            } else {
                payloadText = rendered.html
            }
            return PureReadHTTPResponse(
                data: Data(payloadText.utf8),
                statusCode: 200,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                finalURL: rendered.finalURL,
                requestedCharset: "utf-8",
                requestVariables: request.variables
            )
        }
        return try await transport.send(request)
    }

    private func applyLoginCheckIfNeeded(
        _ response: PureReadHTTPResponse,
        source: PureReadBookSource,
        key: String? = nil,
        page: Int = 1,
        book: PureReadBook? = nil,
        chapter: PureReadChapter? = nil,
        variables: [String: String] = [:]
    ) async -> PureReadHTTPResponse {
        guard let rawCheck = source.loginCheckJs?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCheck.isEmpty else {
            return response
        }
        let lower = rawCheck.lowercased()
        let scriptRule: String
        if lower.hasPrefix("@js:") || (lower.contains("<js>") && lower.contains("</js>")) {
            scriptRule = rawCheck
        } else {
            scriptRule = "@js:\n" + rawCheck
        }
        let originalBody = response.decodedText
        let ctx = PureReadJSContext(
            baseUrl: response.finalURL.absoluteString,
            key: key,
            page: page,
            source: source,
            book: book,
            chapter: chapter,
            variables: variables,
            originalContent: originalBody
        )
        guard let checked = try? await ruleEngine.evaluateString(
            rule: scriptRule,
            input: originalBody,
            context: ctx
        ) else {
            return response
        }
        if checked.isEmpty || checked == "[object Object]" || checked == originalBody {
            return response
        }
        return PureReadHTTPResponse(
            data: Data(checked.utf8),
            statusCode: response.statusCode,
            headers: response.headers,
            finalURL: response.finalURL,
            requestedCharset: "utf-8",
            requestVariables: response.requestVariables
        )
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
        let (resolvedTemplate, templateVars) = try await resolveRequestTemplateWithVariables(
            searchUrl,
            source: source,
            key: keyword,
            page: page
        )
        let sourceHeaders = await resolveSourceHeaders(
            source.header,
            source: source,
            baseUrl: source.bookSourceUrl,
            key: keyword,
            page: page,
            variables: templateVars
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedTemplate,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            key: keyword,
            page: page,
            defaultHeaders: sourceHeaders
        )
        Self.applyRequestTimeout(
            &request,
            defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 10
        )
        request.maxRetries = 0
        let rawResponse = try await sendOrRender(request)
        let response = await applyLoginCheckIfNeeded(
            rawResponse,
            source: source,
            key: keyword,
            page: page,
            variables: templateVars
        )
        let baseUrl = response.finalURL.absoluteString
        var ctx = PureReadJSContext(baseUrl: baseUrl, key: keyword, page: page, source: source, variables: templateVars)

        let (rawItems, afterListVars) = try await ruleEngine.evaluateListWithVariables(
            rule: listRule,
            input: response.decodedText,
            context: ctx
        )
        ctx.variables = afterListVars
        var results: [PureReadSearchResult] = []
        results.reserveCapacity(rawItems.count)

        for itemHTML in rawItems {
            var itemCtx = ctx
            let title = try await evaluateOptional(rule.name, input: itemHTML, context: &itemCtx) ?? ""
            let rawBookUrl = try await evaluateFirstOptional(rule.bookUrl, input: itemHTML, context: &itemCtx) ?? ""
            let resolvedBookUrl = PureReadURLTemplateEngine.resolveURL(rawBookUrl, relativeTo: baseUrl)
            guard !title.isEmpty, !resolvedBookUrl.isEmpty else { continue }

            let author = try await evaluateOptional(rule.author, input: itemHTML, context: &itemCtx) ?? ""
            let rawCover = try await evaluateFirstOptional(rule.coverUrl, input: itemHTML, context: &itemCtx)
            let cover = rawCover.map { PureReadURLTemplateEngine.resolveURL($0, relativeTo: baseUrl) }
            let intro = try await evaluateOptional(rule.intro, input: itemHTML, context: &itemCtx)
            let latest = try await evaluateOptional(rule.lastChapter, input: itemHTML, context: &itemCtx)
            let category = try await evaluateOptional(rule.kind, input: itemHTML, context: &itemCtx)
            let wordCount = try await evaluateOptional(rule.wordCount, input: itemHTML, context: &itemCtx)

            // 持久化搜索阶段通过 `java.put` / `@put` 写入的书籍上下文变量，供后续详情/目录/正文阶段读取
            if !itemCtx.variables.isEmpty {
                PureReadJSCacheStore.shared.mergeBookVariables(itemCtx.variables, for: resolvedBookUrl)
            }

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

        // 精确搜索直接跳转到书籍详情页时的兜底解析（兼容 Legado `bookUrlPattern` 与单书直跳站点）
        if results.isEmpty,
           let infoRule = source.ruleBookInfo,
           let redirectedHit = try await tryParseDirectBookPage(
               html: response.decodedText,
               finalURL: baseUrl,
               originalURL: request.urlRequest.url?.absoluteString,
               source: source,
               infoRule: infoRule,
               context: ctx
           ) {
            results.append(redirectedHit)
        }
        return results
    }

    private static let defaultHealthCheckKeyword = "汉"

    private static func resolvedHealthCheckKeyword(
        explicitKeyword: String?,
        source: PureReadBookSource
    ) -> String {
        if let explicit = explicitKeyword?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return explicit
        }
        if let checkKeyWord = source.ruleSearch?.checkKeyWord?.trimmingCharacters(in: .whitespacesAndNewlines),
           !checkKeyWord.isEmpty {
            return checkKeyWord
        }
        return defaultHealthCheckKeyword
    }

    private static func filterRelevantHits(
        _ hits: [PureReadSearchResult],
        query: PureReadSearchQuery
    ) -> [PureReadSearchResult] {
        guard !query.normalized.isEmpty else { return hits }
        return hits.filter { hit in
            PureReadSearchAggregator<PureReadSearchResult>.evaluateRelevance(hit: hit, query: query).isRelevant
        }
    }

    private static func countRelevantHits(
        _ hits: [PureReadSearchResult],
        query: PureReadSearchQuery
    ) -> Int {
        guard !query.normalized.isEmpty else { return hits.count }
        return hits.reduce(0) { acc, hit in
            let rel = PureReadSearchAggregator<PureReadSearchResult>.evaluateRelevance(hit: hit, query: query)
            return acc + (rel.isRelevant ? 1 : 0)
        }
    }

    /// 多书源自适应并发搜索与增量聚合。
    public func searchAll(
        keyword: String,
        page: Int = 1,
        sources: [PureReadBookSource],
        preferredSourceIDs: Set<String> = []
    ) async -> [PureReadSearchResult] {
        let enabled = sources.filter { $0.enabled && !($0.searchUrl ?? "").isEmpty }
        let preparedQuery = PureReadSearchQuery(keyword: keyword)
        var aggregator = PureReadSearchAggregator<PureReadSearchResult>(
            qualityScores: Dictionary(
                enabled.map { ($0.bookSourceUrl, $0.weight) },
                uniquingKeysWith: { first, _ in first }
            )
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
                let relevantCount = Self.countRelevantHits(hits, query: preparedQuery)
                return (payload: hits, resultCount: relevantCount, succeeded: relevantCount > 0)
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
        let preparedQuery = PureReadSearchQuery(keyword: keyword)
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
                let relevantCount = Self.countRelevantHits(hits, query: preparedQuery)
                return (payload: hits, resultCount: relevantCount, succeeded: relevantCount > 0)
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

    /// 流式多书源自适应并发搜索：每完成一个书源立即通过 `AsyncStream` 产出，支持自定义并发上限与单源超时看门狗。
    public func searchStream(
        keyword: String,
        page: Int = 1,
        sources: [PureReadBookSource],
        preferredSourceIDs: Set<String> = [],
        maxConcurrency: Int? = nil,
        perSourceTimeoutSeconds: TimeInterval = 25
    ) -> AsyncStream<PureReadScheduledOutcome<[PureReadSearchResult]>> {
        let enabled = sources.filter { $0.enabled && !($0.searchUrl ?? "").isEmpty }
        let preparedQuery = PureReadSearchQuery(keyword: keyword)
        let baseConfig = scheduler.configuration
        let resolvedConcurrency = maxConcurrency.map { max(1, $0) } ?? baseConfig.maxConcurrency
        let resolvedTimeout = max(0, perSourceTimeoutSeconds)

        let activeScheduler: PureReadAdaptiveSearchScheduler
        if resolvedConcurrency != baseConfig.maxConcurrency || resolvedTimeout != baseConfig.perTaskTimeoutSeconds {
            let resolvedSlow = max(1, min(baseConfig.maxSlowSourceConcurrency, resolvedConcurrency))
            activeScheduler = PureReadAdaptiveSearchScheduler(
                configuration: .init(
                    maxConcurrency: resolvedConcurrency,
                    maxSlowSourceConcurrency: resolvedSlow,
                    interleaveByHost: baseConfig.interleaveByHost,
                    perTaskTimeoutSeconds: resolvedTimeout
                ),
                telemetryStore: scheduler.telemetryStore,
                scoringPolicy: scheduler.scoringPolicy
            )
        } else {
            activeScheduler = scheduler
        }

        return activeScheduler.runStream(
            items: enabled,
            descriptor: { source in
                PureReadSearchTaskDescriptor(
                    sourceID: source.bookSourceUrl,
                    host: source.host,
                    isComplexOrSlow: source.usesJavaScriptInSearch,
                    qualityBonus: source.weight
                )
            },
            preferredSourceIDs: preferredSourceIDs,
            timeoutPayload: { _ in [] }
        ) { source in
            do {
                let hits = try await self.search(keyword: keyword, page: page, source: source)
                let relevantCount = Self.countRelevantHits(hits, query: preparedQuery)
                return (payload: hits, resultCount: relevantCount, succeeded: relevantCount > 0)
            } catch {
                return (payload: [PureReadSearchResult](), resultCount: 0, succeeded: false)
            }
        }
    }

    /// 单书源快速 / 深度三阶段健康检测（搜索 -> 目录 -> 首章正文采样）。
    public func checkSourceHealth(
        source: PureReadBookSource,
        mode: PureReadSourceHealthCheckMode,
        keyword: String? = nil,
        slowThresholdMs: Int = 3500
    ) async -> PureReadSourceHealthReport {
        let effectiveKeyword = Self.resolvedHealthCheckKeyword(explicitKeyword: keyword, source: source)
        let preparedQuery = PureReadSearchQuery(keyword: effectiveKeyword)
        let totalStart = DispatchTime.now().uptimeNanoseconds
        let searchStart = totalStart
        let hits: [PureReadSearchResult]
        do {
            hits = try await search(keyword: effectiveKeyword, page: 1, source: source)
        } catch let netError as PureReadNetworkError {
            let searchMs = Self.elapsedMilliseconds(since: searchStart)
            if case .circuitOpen = netError {
                return PureReadSourceHealthReport(
                    sourceID: source.bookSourceUrl,
                    mode: mode,
                    status: .circuitOpen,
                    searchLatencyMs: searchMs,
                    totalLatencyMs: searchMs,
                    hitCount: 0,
                    detail: netError.localizedDescription
                )
            }
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .failed,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: 0,
                detail: netError.localizedDescription
            )
        } catch {
            let searchMs = Self.elapsedMilliseconds(since: searchStart)
            let detail = Self.enrichedFailureDetail(error: error, source: source)
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .failed,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: 0,
                detail: detail
            )
        }

        let searchMs = Self.elapsedMilliseconds(since: searchStart)
        guard !hits.isEmpty else {
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .failed,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: 0,
                detail: "搜索「\(effectiveKeyword)」无命中"
            )
        }

        let relevantHits = Self.filterRelevantHits(hits, query: preparedQuery)
        guard let firstHit = relevantHits.first else {
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .failed,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: 0,
                detail: "搜索「\(effectiveKeyword)」仅返回 \(hits.count) 条无关结果，疑似搜索失效"
            )
        }
        let relevantHitCount = relevantHits.count

        if mode == .quick {
            let status: PureReadSourceHealthStatus = searchMs > slowThresholdMs ? .slow : .healthy
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: status,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: relevantHitCount,
                detail: "搜索命中 \(relevantHitCount) 本（\(searchMs)ms）"
            )
        }

        // Stage 2: TOC probe
        let tocStart = DispatchTime.now().uptimeNanoseconds
        var sampleBook = firstHit.toBook()
        var chapters: [PureReadChapter] = []
        do {
            chapters = try await fetchChapters(book: sampleBook, source: source)
            if chapters.allSatisfy(\.isVolume),
               let tocUrlRule = source.ruleBookInfo?.tocUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tocUrlRule.isEmpty {
                let detailed = try await fetchBookDetail(book: sampleBook, source: source)
                if detailed.tocUrl != sampleBook.tocUrl {
                    sampleBook = detailed
                    chapters = try await fetchChapters(book: sampleBook, source: source)
                }
            }
        } catch let netError as PureReadNetworkError {
            let tocMs = Self.elapsedMilliseconds(since: tocStart)
            let totalMs = max(Self.elapsedMilliseconds(since: totalStart), searchMs + tocMs)
            if case .circuitOpen = netError {
                return PureReadSourceHealthReport(
                    sourceID: source.bookSourceUrl,
                    mode: mode,
                    status: .circuitOpen,
                    searchLatencyMs: searchMs,
                    tocLatencyMs: tocMs,
                    totalLatencyMs: totalMs,
                    hitCount: relevantHitCount,
                    detail: netError.localizedDescription
                )
            }
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .fakeAliveNoTOC,
                searchLatencyMs: searchMs,
                tocLatencyMs: tocMs,
                totalLatencyMs: totalMs,
                hitCount: relevantHitCount,
                detail: "目录获取失败：\(netError.localizedDescription)"
            )
        } catch {
            let tocMs = Self.elapsedMilliseconds(since: tocStart)
            let totalMs = max(Self.elapsedMilliseconds(since: totalStart), searchMs + tocMs)
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .fakeAliveNoTOC,
                searchLatencyMs: searchMs,
                tocLatencyMs: tocMs,
                totalLatencyMs: totalMs,
                hitCount: relevantHitCount,
                detail: "目录解析失败：\(error.localizedDescription)"
            )
        }

        let tocMs = Self.elapsedMilliseconds(since: tocStart)
        let readableChapters = chapters.filter { !$0.isVolume }
        guard let firstChapter = readableChapters.first else {
            let totalMs = max(Self.elapsedMilliseconds(since: totalStart), searchMs + tocMs)
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .fakeAliveNoTOC,
                searchLatencyMs: searchMs,
                tocLatencyMs: tocMs,
                totalLatencyMs: totalMs,
                hitCount: relevantHitCount,
                chapterCount: 0,
                detail: "搜索命中但目录为空（无可读章节）"
            )
        }

        // Stage 3: Chapter body probe
        let bodyStart = DispatchTime.now().uptimeNanoseconds
        let nextChapterUrl = readableChapters.count > 1 ? readableChapters[1].url : nil
        let rawBody: String
        do {
            rawBody = try await fetchChapterContent(
                chapter: firstChapter,
                book: sampleBook,
                source: source,
                nextChapterUrl: nextChapterUrl
            )
        } catch let netError as PureReadNetworkError {
            let bodyMs = Self.elapsedMilliseconds(since: bodyStart)
            let totalMs = max(Self.elapsedMilliseconds(since: totalStart), searchMs + tocMs + bodyMs)
            if case .circuitOpen = netError {
                return PureReadSourceHealthReport(
                    sourceID: source.bookSourceUrl,
                    mode: mode,
                    status: .circuitOpen,
                    searchLatencyMs: searchMs,
                    tocLatencyMs: tocMs,
                    bodyLatencyMs: bodyMs,
                    totalLatencyMs: totalMs,
                    hitCount: relevantHitCount,
                    chapterCount: readableChapters.count,
                    detail: netError.localizedDescription
                )
            }
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .fakeAliveEmptyBody,
                searchLatencyMs: searchMs,
                tocLatencyMs: tocMs,
                bodyLatencyMs: bodyMs,
                totalLatencyMs: totalMs,
                hitCount: relevantHitCount,
                chapterCount: readableChapters.count,
                detail: "正文获取失败：\(netError.localizedDescription)"
            )
        } catch {
            let bodyMs = Self.elapsedMilliseconds(since: bodyStart)
            let totalMs = max(Self.elapsedMilliseconds(since: totalStart), searchMs + tocMs + bodyMs)
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .fakeAliveEmptyBody,
                searchLatencyMs: searchMs,
                tocLatencyMs: tocMs,
                bodyLatencyMs: bodyMs,
                totalLatencyMs: totalMs,
                hitCount: relevantHitCount,
                chapterCount: readableChapters.count,
                detail: "正文解析失败：\(error.localizedDescription)"
            )
        }

        let bodyMs = Self.elapsedMilliseconds(since: bodyStart)
        let totalMs = max(Self.elapsedMilliseconds(since: totalStart), searchMs + tocMs + bodyMs)
        let trimmedChars = rawBody.trimmingCharacters(in: .whitespacesAndNewlines).count
        if trimmedChars < 30 {
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .fakeAliveEmptyBody,
                searchLatencyMs: searchMs,
                tocLatencyMs: tocMs,
                bodyLatencyMs: bodyMs,
                totalLatencyMs: totalMs,
                hitCount: relevantHitCount,
                chapterCount: readableChapters.count,
                sampleBodyChars: trimmedChars,
                detail: "正文过短或为空（仅 \(trimmedChars) 字）"
            )
        }

        let status: PureReadSourceHealthStatus = totalMs > slowThresholdMs ? .slow : .healthy
        return PureReadSourceHealthReport(
            sourceID: source.bookSourceUrl,
            mode: mode,
            status: status,
            searchLatencyMs: searchMs,
            tocLatencyMs: tocMs,
            bodyLatencyMs: bodyMs,
            totalLatencyMs: totalMs,
            hitCount: relevantHitCount,
            chapterCount: readableChapters.count,
            sampleBodyChars: trimmedChars,
            detail: "搜索 \(relevantHitCount) 本，目录 \(readableChapters.count) 章，样本正文 \(trimmedChars) 字"
        )
    }

    /// 批量书源并发健康检查（域名交织调度 + 单源看门狗超时 + 流式返回）。
    public func checkSourcesHealthStream(
        sources: [PureReadBookSource],
        mode: PureReadSourceHealthCheckMode,
        keyword: String? = nil,
        maxConcurrency: Int = 8,
        perSourceTimeoutSeconds: TimeInterval = 12,
        slowThresholdMs: Int = 3500
    ) -> AsyncStream<PureReadSourceHealthReport> {
        let resolvedConcurrency = max(1, maxConcurrency)
        let resolvedSlow = max(1, min(scheduler.configuration.maxSlowSourceConcurrency, resolvedConcurrency))
        let resolvedTimeout = max(0, perSourceTimeoutSeconds)
        // 不向 healthScheduler 透传 telemetryStore，防止 `.deep` 三阶段总耗时污染搜索延迟 EWMA；
        // 改为在下方的流转发阶段仅回写搜索阶段耗时（searchLatencyMs）。
        let healthScheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(
                maxConcurrency: resolvedConcurrency,
                maxSlowSourceConcurrency: resolvedSlow,
                interleaveByHost: true,
                perTaskTimeoutSeconds: resolvedTimeout
            ),
            telemetryStore: nil,
            scoringPolicy: scheduler.scoringPolicy
        )
        let telemetryStore = scheduler.telemetryStore

        let outcomeStream = healthScheduler.runStream(
            items: sources,
            descriptor: { source in
                PureReadSearchTaskDescriptor(
                    sourceID: source.bookSourceUrl,
                    host: source.host,
                    isComplexOrSlow: source.usesJavaScriptInSearch,
                    qualityBonus: source.weight
                )
            },
            timeoutPayload: { source in
                let timeoutMs = Int((resolvedTimeout * 1_000.0).rounded())
                return PureReadSourceHealthReport(
                    sourceID: source.bookSourceUrl,
                    mode: mode,
                    status: .failed,
                    searchLatencyMs: timeoutMs,
                    totalLatencyMs: timeoutMs,
                    hitCount: 0,
                    detail: "校验超时（>\(String(format: "%.1f", resolvedTimeout))s）"
                )
            }
        ) { source in
            let report = await self.checkSourceHealth(
                source: source,
                mode: mode,
                keyword: keyword,
                slowThresholdMs: slowThresholdMs
            )
            return (payload: report, resultCount: report.hitCount, succeeded: report.isUsable)
        }

        return AsyncStream { continuation in
            let forwarder = Task {
                for await outcome in outcomeStream {
                    let report = outcome.payload
                    if let telemetryStore {
                        let searchLatencySeconds = Double(report.searchLatencyMs) / 1_000.0
                        await telemetryStore.record(
                            sourceID: report.sourceID,
                            succeeded: report.isUsable,
                            latencySeconds: searchLatencySeconds,
                            resultCount: report.hitCount
                        )
                    }
                    continuation.yield(report)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                forwarder.cancel()
            }
        }
    }

    /// 根据健康检查报告推荐书源权重（健康快源最高 100；慢源温和降权不禁用；失联/假活置 -100）。
    public static func recommendedWeight(
        for report: PureReadSourceHealthReport,
        currentWeight: Int
    ) -> Int {
        switch report.status {
        case .healthy:
            let excessMs = max(0, report.totalLatencyMs - 300)
            let computed = 100 - Int(Double(excessMs) / 45.0)
            return max(30, min(100, computed))
        case .slow:
            return max(-50, min(currentWeight, 0) - 20)
        case .circuitOpen:
            return max(-80, min(currentWeight, -40))
        case .failed, .fakeAliveNoTOC, .fakeAliveEmptyBody:
            return -100
        }
    }

    /// 书架多本书籍并发目录刷新（按域名交织错峰 + 单书超时看门狗 + 逐本流式回传）。
    public func refreshBookChaptersStream(
        books: [PureReadBook],
        sourcesByUrl: [String: PureReadBookSource],
        maxConcurrency: Int = 6,
        perBookTimeoutSeconds: TimeInterval = 12
    ) -> AsyncStream<PureReadBookRefreshOutcome> {
        let resolvedConcurrency = max(1, maxConcurrency)
        let resolvedTimeout = max(0, perBookTimeoutSeconds)
        let refreshScheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(
                maxConcurrency: resolvedConcurrency,
                maxSlowSourceConcurrency: max(1, min(2, resolvedConcurrency)),
                interleaveByHost: true,
                perTaskTimeoutSeconds: resolvedTimeout
            ),
            telemetryStore: nil
        )

        let outcomeStream = refreshScheduler.runStream(
            items: books,
            descriptor: { book in
                let source = sourcesByUrl[book.origin]
                let host = source?.host
                    ?? URL(string: book.bookUrl)?.host?.lowercased()
                    ?? book.origin.lowercased()
                let isSlow: Bool = {
                    guard let toc = source?.ruleToc else { return false }
                    let fields = [toc.chapterList, toc.chapterName, toc.chapterUrl, toc.nextTocUrl]
                        .compactMap { $0?.lowercased() }
                    return fields.contains { $0.contains("@js:") || $0.contains("<js>") }
                }()
                return PureReadSearchTaskDescriptor(
                    sourceID: book.bookUrl,
                    host: host,
                    isComplexOrSlow: isSlow,
                    qualityBonus: source?.weight ?? 0
                )
            },
            timeoutPayload: { book in
                PureReadBookRefreshOutcome(
                    book: book,
                    chapters: nil,
                    errorDescription: "刷新目录超时（>\(String(format: "%.1f", resolvedTimeout))s）"
                )
            }
        ) { book in
            guard !book.isLocal else {
                let outcome = PureReadBookRefreshOutcome(
                    book: book,
                    chapters: nil,
                    errorDescription: "本地书籍无需在线刷新目录"
                )
                return (payload: outcome, resultCount: 0, succeeded: false)
            }
            guard let source = sourcesByUrl[book.origin] else {
                let outcome = PureReadBookRefreshOutcome(
                    book: book,
                    chapters: nil,
                    errorDescription: "未找到对应书源：\(book.origin)"
                )
                return (payload: outcome, resultCount: 0, succeeded: false)
            }
            do {
                let chapters = try await self.fetchChapters(book: book, source: source)
                let outcome = PureReadBookRefreshOutcome(
                    book: book,
                    chapters: chapters,
                    errorDescription: nil
                )
                return (payload: outcome, resultCount: chapters.count, succeeded: !chapters.isEmpty)
            } catch {
                let outcome = PureReadBookRefreshOutcome(
                    book: book,
                    chapters: nil,
                    errorDescription: error.localizedDescription
                )
                return (payload: outcome, resultCount: 0, succeeded: false)
            }
        }

        return AsyncStream { continuation in
            let forwarder = Task {
                for await outcome in outcomeStream {
                    continuation.yield(outcome.payload)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                forwarder.cancel()
            }
        }
    }

    private static func elapsedMilliseconds(since startUptimeNs: UInt64) -> Int {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= startUptimeNs else { return 0 }
        return Int((now - startUptimeNs) / 1_000_000)
    }

    /// 书源发现分类条目（兼容 Legado JSON 布局元数据 `style.layout_flexBasisPercent` / `layout_flexGrow` 及无链接分组标题）。
    public struct ExploreCategory: Identifiable, Hashable, Sendable {
        public let id: String
        public let title: String
        public let url: String
        public let flexBasisPercent: Double?
        public let flexGrow: Double?

        public var isGroupHeader: Bool {
            url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        public init(
            title: String,
            url: String,
            flexBasisPercent: Double? = nil,
            flexGrow: Double? = nil,
            ordinal: Int? = nil
        ) {
            if let ordinal {
                self.id = "\(ordinal)|\(title)|\(url)"
            } else {
                self.id = "\(title)|\(url)"
            }
            self.title = title
            self.url = url
            self.flexBasisPercent = flexBasisPercent
            self.flexGrow = flexGrow
        }
    }

    /// 判断书源是否启用了发现功能且配置了有效 `exploreUrl`（含静态分类与 `@js:`/`<js>` 动态发现）。
    public static func supportsExplore(for source: PureReadBookSource) -> Bool {
        guard source.enabledExplore,
              let raw = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        if hasDynamicExploreCategories(for: source) {
            return true
        }
        return !parseExploreCategoriesText(raw, includeGroupHeaders: false).isEmpty
    }

    /// 判断书源的 `exploreUrl` 是否依赖 JS 动态生成发现分类。
    public static func hasDynamicExploreCategories(for source: PureReadBookSource) -> Bool {
        guard source.enabledExplore,
              let raw = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        return lower.hasPrefix("@js:") || (lower.contains("<js>") && lower.contains("</js>"))
    }

    /// 解析书源 `exploreUrl` 可点击分类列表（兼容 JSON 数组与 `标题::链接` 换行/`&&` 格式；若 `enabledExplore == false` 返回空）。
    public static func exploreCategories(for source: PureReadBookSource) -> [ExploreCategory] {
        guard source.enabledExplore,
              let raw = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return []
        }
        return parseExploreCategoriesText(raw, includeGroupHeaders: false)
    }

    /// 解析书源 `exploreUrl` 完整布局项（包含无 URL 的分组标题与 Flexbox 宽度比例）。
    public static func exploreLayoutItems(for source: PureReadBookSource) -> [ExploreCategory] {
        guard source.enabledExplore,
              let raw = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return []
        }
        return parseExploreCategoriesText(raw, includeGroupHeaders: true)
    }

    /// 异步解析书源 `exploreUrl`（额外支持 `@js:` / `<js>` 动态生成发现频道列表；若 `enabledExplore == false` 返回空）。
    public func exploreCategoriesAsync(for source: PureReadBookSource) async -> [ExploreCategory] {
        let all = await exploreLayoutItemsAsync(for: source)
        return all.filter { !$0.isGroupHeader }
    }

    /// 异步解析书源 `exploreUrl` 完整布局项（含动态 JS 生成、分组标题与 Flexbox 比例）。
    public func exploreLayoutItemsAsync(for source: PureReadBookSource) async -> [ExploreCategory] {
        guard source.enabledExplore,
              let raw = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return []
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("@js:") || (lower.contains("<js>") && lower.contains("</js>")) {
            let ctx = PureReadJSContext(baseUrl: source.bookSourceUrl, source: source)
            if let evaluated = try? await ruleEngine.evaluateString(rule: raw, input: "", context: ctx),
               !evaluated.isEmpty {
                return Self.parseExploreCategoriesText(evaluated, includeGroupHeaders: true)
            }
            return []
        }
        return Self.parseExploreCategoriesText(raw, includeGroupHeaders: true)
    }

    private static func parseExploreCategoriesText(_ raw: String, includeGroupHeaders: Bool) -> [ExploreCategory] {
        if raw.hasPrefix("["),
           let data = raw.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            var list: [ExploreCategory] = []
            for (idx, item) in arr.enumerated() {
                let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let url = (item["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !title.isEmpty else { continue }
                let style = item["style"] as? [String: Any]
                let basis = Self.flexibleDouble(style?["layout_flexBasisPercent"])
                let grow = Self.flexibleDouble(style?["layout_flexGrow"])
                if !url.isEmpty {
                    list.append(ExploreCategory(
                        title: title,
                        url: url,
                        flexBasisPercent: basis,
                        flexGrow: grow
                    ))
                } else if includeGroupHeaders {
                    list.append(ExploreCategory(
                        title: title,
                        url: "",
                        flexBasisPercent: basis ?? 1.0,
                        flexGrow: grow,
                        ordinal: idx
                    ))
                }
            }
            if list.contains(where: { !$0.isGroupHeader }) {
                return list
            }
        }
        let normalized = raw.replacingOccurrences(of: "&&", with: "\n")
        var list: [ExploreCategory] = []
        for (idx, line) in normalized.components(separatedBy: .newlines).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let range = trimmed.range(of: "::") {
                let title = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let url = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty && !url.isEmpty {
                    list.append(ExploreCategory(title: title, url: url))
                } else if !title.isEmpty && url.isEmpty && includeGroupHeaders {
                    list.append(ExploreCategory(title: title, url: "", flexBasisPercent: 1.0, ordinal: idx))
                }
            } else if includeGroupHeaders {
                list.append(ExploreCategory(title: trimmed, url: "", flexBasisPercent: 1.0, ordinal: idx))
            }
        }
        return list.contains(where: { !$0.isGroupHeader }) ? list : []
    }

    private static func flexibleDouble(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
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
        let (resolvedCategoryURL, templateVars) = try await resolveRequestTemplateWithVariables(
            categoryURL,
            source: source,
            key: "",
            page: page
        )
        let sourceHeaders = await resolveSourceHeaders(
            source.header,
            source: source,
            baseUrl: source.bookSourceUrl,
            key: "",
            page: page,
            variables: templateVars
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedCategoryURL,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            key: "",
            page: page,
            defaultHeaders: sourceHeaders
        )
        Self.applyRequestTimeout(
            &request,
            defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 15
        )
        request.maxRetries = 1
        let rawExploreResponse = try await sendOrRender(request)
        let response = await applyLoginCheckIfNeeded(
            rawExploreResponse,
            source: source,
            page: page,
            variables: templateVars
        )
        let baseUrl = response.finalURL.absoluteString
        var ctx = PureReadJSContext(baseUrl: baseUrl, key: "", page: page, source: source, variables: templateVars)

        let (rawItems, afterListVars) = try await ruleEngine.evaluateListWithVariables(
            rule: listRule,
            input: response.decodedText,
            context: ctx
        )
        ctx.variables = afterListVars
        var results: [PureReadSearchResult] = []
        results.reserveCapacity(rawItems.count)
        for itemHTML in rawItems {
            var itemCtx = ctx
            let title = try await evaluateOptional(rule.name, input: itemHTML, context: &itemCtx) ?? ""
            let rawBookUrl = try await evaluateFirstOptional(rule.bookUrl, input: itemHTML, context: &itemCtx) ?? ""
            let resolvedBookUrl = PureReadURLTemplateEngine.resolveURL(rawBookUrl, relativeTo: baseUrl)
            guard !title.isEmpty, !resolvedBookUrl.isEmpty else { continue }

            let author = try await evaluateOptional(rule.author, input: itemHTML, context: &itemCtx) ?? ""
            let rawCover = try await evaluateFirstOptional(rule.coverUrl, input: itemHTML, context: &itemCtx)
            let cover = rawCover.map { PureReadURLTemplateEngine.resolveURL($0, relativeTo: baseUrl) }
            let intro = try await evaluateOptional(rule.intro, input: itemHTML, context: &itemCtx)
            let latest = try await evaluateOptional(rule.lastChapter, input: itemHTML, context: &itemCtx)
            let category = try await evaluateOptional(rule.kind, input: itemHTML, context: &itemCtx)
            let wordCount = try await evaluateOptional(rule.wordCount, input: itemHTML, context: &itemCtx)

            if !itemCtx.variables.isEmpty {
                PureReadJSCacheStore.shared.mergeBookVariables(itemCtx.variables, for: resolvedBookUrl)
            }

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
        let (updated, _) = try await fetchBookDetailWithVariables(book: book, source: source)
        return updated
    }

    private func fetchBookDetailWithVariables(
        book: PureReadBook,
        source: PureReadBookSource
    ) async throws -> (PureReadBook, [String: String]) {
        let persistedBookVars = PureReadJSCacheStore.shared.getBookVariables(bookUrl: book.bookUrl)
        let (resolvedBookURL, templateVars) = try await resolveRequestTemplateWithVariables(
            book.bookUrl,
            source: source,
            book: book,
            extraVariables: persistedBookVars
        )
        let sourceHeaders = await resolveSourceHeaders(
            source.header,
            source: source,
            baseUrl: source.bookSourceUrl,
            book: book,
            variables: templateVars
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedBookURL,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            defaultHeaders: sourceHeaders
        )
        Self.applyRequestTimeout(
            &request,
            defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 15
        )
        let rawDetailResponse = try await sendOrRender(request)
        let response = await applyLoginCheckIfNeeded(
            rawDetailResponse,
            source: source,
            book: book,
            variables: templateVars
        )
        let baseUrl = response.finalURL.absoluteString
        var ctx = PureReadJSContext(baseUrl: baseUrl, source: source, book: book, variables: templateVars)

        var updated = book
        guard let rule = source.ruleBookInfo else { return (updated, ctx.variables) }
        var detailInput = response.decodedText
        if let initRule = rule.initializeRule?.trimmingCharacters(in: .whitespacesAndNewlines), !initRule.isEmpty {
            if let (initItems, initVars) = try? await ruleEngine.evaluateListWithVariables(rule: initRule, input: detailInput, context: ctx) {
                ctx.variables = initVars
                if let firstInit = initItems.first, !firstInit.isEmpty {
                    detailInput = firstInit
                }
            }
        }
        if let name = try await evaluateOptional(rule.name, input: detailInput, context: &ctx), !name.isEmpty {
            updated.name = name
        }
        if let author = try await evaluateOptional(rule.author, input: detailInput, context: &ctx), !author.isEmpty {
            updated.author = author
        }
        if let kind = try await evaluateOptional(rule.kind, input: detailInput, context: &ctx), !kind.isEmpty {
            updated.category = kind
            ctx.book = updated
        }
        if let wordCount = try await evaluateOptional(rule.wordCount, input: detailInput, context: &ctx), !wordCount.isEmpty {
            updated.wordCount = wordCount
            ctx.book = updated
        }
        if let lastChapter = try await evaluateOptional(rule.lastChapter, input: detailInput, context: &ctx), !lastChapter.isEmpty {
            updated.latestChapterTitle = lastChapter
            ctx.book = updated
        }
        if let intro = try await evaluateOptional(rule.intro, input: detailInput, context: &ctx), !intro.isEmpty {
            updated.intro = Self.cleanHTMLContentIfNeeded(intro)
        }
        if let cover = try await evaluateFirstOptional(rule.coverUrl, input: detailInput, context: &ctx), !cover.isEmpty {
            updated.coverUrl = PureReadURLTemplateEngine.resolveURL(cover, relativeTo: baseUrl)
        }
        if let tocUrl = try await evaluateFirstOptional(rule.tocUrl, input: detailInput, context: &ctx), !tocUrl.isEmpty {
            updated.tocUrl = PureReadURLTemplateEngine.resolveURL(tocUrl, relativeTo: baseUrl)
        }
        if !ctx.variables.isEmpty {
            PureReadJSCacheStore.shared.mergeBookVariables(ctx.variables, for: book.bookUrl)
        }
        return (updated, ctx.variables)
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

        var startURL = book.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBookURL = book.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        var inheritedVariables: [String: String] = PureReadJSCacheStore.shared.getBookVariables(bookUrl: book.bookUrl)
        if (startURL.isEmpty || startURL == normalizedBookURL),
           let tocRule = source.ruleBookInfo?.tocUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tocRule.isEmpty {
            if let (detailed, detailVars) = try? await fetchBookDetailWithVariables(book: book, source: source) {
                for (k, v) in detailVars { inheritedVariables[k] = v }
                let resolvedToc = detailed.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                if !resolvedToc.isEmpty {
                    startURL = resolvedToc
                }
            }
        }
        if startURL.isEmpty {
            startURL = normalizedBookURL
        }
        var queue: [String] = [startURL]
        var requested: Set<String> = [startURL]
        var visited: Set<String> = []
        var chapters: [PureReadChapter] = []
        var seenChapterURLs: Set<String> = []
        let maxPages = 20
        var pageCount = 0
        let hasChapterUrlRule = !(rule.chapterUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        while !queue.isEmpty && pageCount < maxPages {
            try Task.checkCancellation()
            let currentURL = queue.removeFirst()
            pageCount += 1

            let (resolvedCurrentURL, pageVars) = try await resolveRequestTemplateWithVariables(
                currentURL,
                source: source,
                book: book,
                extraVariables: inheritedVariables
            )
            inheritedVariables = pageVars
            let sourceHeaders = await resolveSourceHeaders(
                source.header,
                source: source,
                baseUrl: source.bookSourceUrl,
                book: book,
                variables: inheritedVariables
            )
            var request = try PureReadURLTemplateEngine.buildRequest(
                template: resolvedCurrentURL,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl,
                defaultHeaders: sourceHeaders
            )
            Self.applyRequestTimeout(
                &request,
                defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 15
            )
            let rawTocResponse = try await sendOrRender(request)
            let response = await applyLoginCheckIfNeeded(
                rawTocResponse,
                source: source,
                book: book,
                variables: inheritedVariables
            )
            let finalURL = response.finalURL.absoluteString
            guard visited.insert(finalURL).inserted else { continue }

            var ctx = PureReadJSContext(baseUrl: finalURL, source: source, book: book, variables: inheritedVariables)
            let (rawItems, afterListVars) = try await ruleEngine.evaluateListWithVariables(
                rule: listRule,
                input: response.decodedText,
                context: ctx
            )
            ctx.variables = afterListVars
            if !afterListVars.isEmpty {
                PureReadJSCacheStore.shared.mergeBookVariables(afterListVars, for: book.bookUrl)
            }

            for itemHTML in rawItems {
                var itemCtx = ctx
                let title = try await evaluateOptional(rule.chapterName, input: itemHTML, context: &itemCtx) ?? ""
                guard !title.isEmpty else { continue }
                let rawUrl = try await evaluateFirstOptional(rule.chapterUrl, input: itemHTML, context: &itemCtx) ?? ""
                let isVolumeFlag: Bool
                if let volRule = rule.isVolume, !volRule.isEmpty,
                   let volVal = try await evaluateOptional(volRule, input: itemHTML, context: &itemCtx)?.lowercased() {
                    isVolumeFlag = !["", "0", "false", "no", "否"].contains(volVal)
                } else if hasChapterUrlRule {
                    isVolumeFlag = rawUrl.isEmpty
                } else {
                    // 未声明 `chapterUrl` 的单页文章/诗词源，章节即当前页本身，不得误标为不可读卷标题
                    isVolumeFlag = false
                }
                let resolvedUrl: String
                if !hasChapterUrlRule {
                    resolvedUrl = chapters.isEmpty ? finalURL : "\(finalURL)#ch-\(chapters.count)"
                } else if rawUrl.isEmpty || rawUrl.lowercased().hasPrefix("javascript:") {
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
            try Task.checkCancellation()
            let pageURL = queue.removeFirst()
            if let stopURL, !stopURL.isEmpty, pageURL == stopURL { break }
            guard visited.insert(pageURL).inserted else { continue }
            pageCount += 1

            let persistedBookVars = PureReadJSCacheStore.shared.getBookVariables(bookUrl: book.bookUrl)
            let (resolvedPageURL, pageVars) = try await resolveRequestTemplateWithVariables(
                pageURL,
                source: source,
                book: book,
                chapter: chapter,
                extraVariables: persistedBookVars
            )
            let sourceHeaders = await resolveSourceHeaders(
                source.header,
                source: source,
                baseUrl: source.bookSourceUrl,
                book: book,
                chapter: chapter,
                variables: pageVars
            )
            var request = try PureReadURLTemplateEngine.buildRequest(
                template: resolvedPageURL,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl,
                defaultHeaders: sourceHeaders
            )
            if let ruleWebJs = rule.webJs?.trimmingCharacters(in: .whitespacesAndNewlines), !ruleWebJs.isEmpty {
                request.webJs = ruleWebJs
                request.useWebView = true
            }
            if let ruleSourceRegex = rule.sourceRegex?.trimmingCharacters(in: .whitespacesAndNewlines), !ruleSourceRegex.isEmpty {
                request.sourceRegex = ruleSourceRegex
                request.useWebView = true
            }
            Self.applyRequestTimeout(
                &request,
                defaultSeconds: Self.usesJavaScriptRules(for: source) ? 35 : 15
            )
            let rawChapterResponse: PureReadHTTPResponse
            if request.useWebView || request.webJs != nil || request.sourceRegex != nil {
                rawChapterResponse = try await sendOrRender(request)
            } else {
                rawChapterResponse = try await chapterPageRequests.send(request, through: transport)
            }
            let response = await applyLoginCheckIfNeeded(
                rawChapterResponse,
                source: source,
                book: book,
                chapter: chapter,
                variables: pageVars
            )
            let finalURL = response.finalURL.absoluteString
            if finalURL != pageURL {
                if let stopURL, !stopURL.isEmpty, finalURL == stopURL { break }
                visited.insert(finalURL)
            }

            let ctx = PureReadJSContext(
                baseUrl: finalURL,
                source: source,
                book: book,
                chapter: chapter,
                variables: pageVars
            )
            let rawPage = try await ruleEngine.evaluateString(rule: contentRule, input: response.decodedText, context: ctx)
            let cleanedPage = Self.cleanHTMLContentIfNeeded(rawPage, baseURL: finalURL)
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
            let trimmedReplace = regexRule.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerReplace = trimmedReplace.lowercased()
            if lowerReplace.hasPrefix("@js:") || (lowerReplace.contains("<js>") && lowerReplace.contains("</js>")) {
                let ctx = PureReadJSContext(baseUrl: chapter.url, source: source, book: book, chapter: chapter)
                if let replaced = try? await ruleEngine.evaluateString(rule: trimmedReplace, input: text, context: ctx),
                   !replaced.isEmpty {
                    text = replaced
                }
            } else {
                text = Self.applyContentReplaceRegex(trimmedReplace, to: text)
            }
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

    private func resolveSourceHeaders(
        _ rawHeader: String?,
        source: PureReadBookSource,
        baseUrl: String? = nil,
        key: String? = nil,
        page: Int = 1,
        book: PureReadBook? = nil,
        chapter: PureReadChapter? = nil,
        variables: [String: String] = [:]
    ) async -> [String: String] {
        var headers: [String: String] = [:]
        if let rawHeader {
            var trimmed = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let lower = trimmed.lowercased()
                if lower.hasPrefix("@js:") || (lower.contains("<js>") && lower.contains("</js>")) || trimmed.contains("{{") {
                    let ctx = PureReadJSContext(
                        baseUrl: baseUrl ?? source.bookSourceUrl,
                        key: key,
                        page: page,
                        source: source,
                        book: book,
                        chapter: chapter,
                        variables: variables
                    )
                    if let evaluated = try? await ruleEngine.evaluateString(rule: trimmed, input: "", context: ctx),
                       !evaluated.isEmpty {
                        trimmed = evaluated
                    } else {
                        trimmed = ""
                    }
                }
                if !trimmed.isEmpty, let dict = PureReadURLTemplateEngine.parseLenientJSONObject(trimmed) {
                    for (k, v) in dict {
                        let s = v.stringValue
                        if !s.isEmpty { headers[k] = s }
                    }
                }
            }
        }
        // 自动叠加通过 `source.putLoginHeader(...)` 或登录弹窗持久化的认证头（优先级高于书源静态默认头）
        let authHeaders = authStore.loginHeaderMap(for: source.bookSourceUrl)
        for (k, v) in authHeaders where !v.isEmpty {
            headers[k] = v
        }
        return headers
    }

    private static func enrichedFailureDetail(error: Error, source: PureReadBookSource) -> String {
        let raw = error.localizedDescription
        let lower = raw.lowercased()
        if lower.contains("packages") || lower.contains("javaimporter") || lower.contains("javax") {
            return "依赖 Android Rhino JVM 扩展，iOS 暂不支持（\(raw)）"
        }
        if lower.contains("脚本执行失败") {
            let compat = PureReadSourceCompatibilityAnalyzer.analyze(source)
            if compat.usesRhinoJVM {
                return "\(compat.summaryText)（\(raw)）"
            }
        }
        return raw
    }

    private static func applySourceHeaders(_ rawHeader: String?, to request: inout URLRequest) {
        guard let rawHeader else { return }
        let trimmed = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("@js:") else { return }
        if let dict = PureReadURLTemplateEngine.parseLenientJSONObject(trimmed) {
            for (k, v) in dict {
                let str = v.stringValue
                if !str.isEmpty, request.value(forHTTPHeaderField: k) == nil {
                    request.setValue(str, forHTTPHeaderField: k)
                }
            }
        }
    }

    private static let htmlImgTagRegex = try? NSRegularExpression(
        pattern: #"(?is)<img\b[^>]*>"#
    )
    private static let htmlImgSrcAttrRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(?:data-original|data-src|data-lazy-src|src)\s*=\s*["']([^"']+)["']"#
    )
    private static let htmlImgAltAttrRegex = try? NSRegularExpression(
        pattern: #"(?i)\balt\s*=\s*["']([^"']*)["']"#
    )

    /// 将 `@html` 提取的正文自动转换为干净的自然段纯文本（保留段落换行与可选章节内联插图 `[[IMG:url|alt]]`，剥离脚本与冗余标签，解码常见 HTML 实体）。
    public static func cleanHTMLContentIfNeeded(_ raw: String, baseURL: String? = nil) -> String {
        guard raw.contains("<") || raw.contains("&") else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var s = raw
        s = s.replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        if let baseURL, !baseURL.isEmpty, s.range(of: "<img", options: .caseInsensitive) != nil,
           let imgRegex = htmlImgTagRegex, let srcRegex = htmlImgSrcAttrRegex {
            let ns = s as NSString
            let matches = imgRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let tag = ns.substring(with: m.range)
                let tagNS = tag as NSString
                let fullTagRange = NSRange(location: 0, length: tagNS.length)
                guard let srcMatch = srcRegex.firstMatch(in: tag, range: fullTagRange),
                      srcMatch.numberOfRanges > 1 else { continue }
                let rawSrc = tagNS.substring(with: srcMatch.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawSrc.isEmpty, !rawSrc.lowercased().hasPrefix("data:") else { continue }
                let resolved = PureReadURLTemplateEngine.resolveURL(rawSrc, relativeTo: baseURL)
                guard resolved.lowercased().hasPrefix("http://") || resolved.lowercased().hasPrefix("https://") else { continue }
                var alt = ""
                if let altMatch = htmlImgAltAttrRegex?.firstMatch(in: tag, range: fullTagRange),
                   altMatch.numberOfRanges > 1 {
                    alt = tagNS.substring(with: altMatch.range(at: 1))
                        .replacingOccurrences(of: "]", with: "")
                        .replacingOccurrences(of: "|", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                s = (s as NSString).replacingCharacters(in: m.range, with: "\n[[IMG:\(resolved)|\(alt)]]\n")
            }
        }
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
        var result = text
        let lines = rule.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for line in lines {
            guard line.hasPrefix("##") else { continue }
            let parts = line.dropFirst(2).components(separatedBy: "##")
            guard let pattern = parts.first, !pattern.isEmpty,
                  let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
                continue
            }
            let replacement = parts.count > 1 ? parts[1] : ""
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: replacement)
        }
        return result
    }

    /// 判断书源是否声明了通用段评能力。
    public static func supportsParagraphComments(source: PureReadBookSource) -> Bool {
        source.ruleParaComments?.isConfigured == true || source.ruleReview?.isConfigured == true
    }

    /// 拉取整章段评角标汇总（带内存缓存，原生支持 `ruleParaComments` 并兼容社区 Legado `ruleReview`）。
    public func fetchParagraphCommentSummary(
        chapter: PureReadChapter,
        book: PureReadBook,
        source: PureReadBookSource,
        forceRefresh: Bool = false
    ) async throws -> PureReadParagraphCommentSummary {
        let cacheKey = "\(source.bookSourceUrl)|\(chapter.url)"
        if !forceRefresh, let cached = await paraCommentCache.summary(for: cacheKey) {
            return cached
        }

        if let rule = source.ruleParaComments,
           let template = rule.summaryUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !template.isEmpty {
            let expanded = Self.expandParaCommentPlaceholders(
                template,
                chapterUrl: chapter.url,
                bookUrl: book.bookUrl,
                paragraphKey: nil,
                sort: nil,
                cursor: nil,
                page: 1
            )
            let (resolvedTemplate, templateVars) = try await resolveRequestTemplateWithVariables(
                expanded,
                source: source,
                book: book,
                chapter: chapter
            )
            let sourceHeaders = await resolveSourceHeaders(
                source.header,
                source: source,
                baseUrl: source.bookSourceUrl,
                book: book,
                chapter: chapter,
                variables: templateVars
            )
            var request = try PureReadURLTemplateEngine.buildRequest(
                template: resolvedTemplate,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl,
                defaultHeaders: sourceHeaders
            )
            Self.applyRequestTimeout(&request, defaultSeconds: 25)
            let rawResponse = try await sendOrRender(request)
            let response = await applyLoginCheckIfNeeded(
                rawResponse,
                source: source,
                book: book,
                chapter: chapter,
                variables: templateVars
            )

            var jsonText = response.decodedText
            if let parser = rule.summaryParser?.trimmingCharacters(in: .whitespacesAndNewlines), !parser.isEmpty {
                let ctx = PureReadJSContext(
                    baseUrl: response.finalURL.absoluteString,
                    source: source,
                    book: book,
                    chapter: chapter,
                    variables: templateVars
                )
                jsonText = try await ruleEngine.evaluateString(rule: parser, input: jsonText, context: ctx)
            }

            let payloadData = try Self.unwrapGenericJSONEnvelope(jsonText)
            struct WireSummary: Decodable {
                let items: [PureReadParagraphCommentBadge]?
                let totalComments: Int?
            }
            let decoded = try JSONDecoder().decode(WireSummary.self, from: payloadData)
            let summary = PureReadParagraphCommentSummary(
                chapterUrl: chapter.url,
                items: (decoded.items ?? []).filter { $0.count > 0 },
                totalComments: decoded.totalComments
            )
            await paraCommentCache.storeSummary(summary, for: cacheKey)
            return summary
        }

        if let reviewRule = source.ruleReview, reviewRule.isConfigured {
            let summary = try await fetchLegadoReviewSummary(
                reviewRule: reviewRule,
                chapter: chapter,
                book: book,
                source: source
            )
            await paraCommentCache.storeSummary(summary, for: cacheKey)
            return summary
        }

        return PureReadParagraphCommentSummary(chapterUrl: chapter.url)
    }

    /// 拉取单个段落（或 `"__chapter__"` 整章）的分页段评列表（支持热门/最新切换、游标分页及 Legado `ruleReview` 兼容）。
    public func fetchParagraphComments(
        chapter: PureReadChapter,
        book: PureReadBook,
        source: PureReadBookSource,
        paragraphKey: String,
        sort: PureReadParagraphCommentSort = .hot,
        cursor: String? = nil,
        page: Int = 1,
        forceRefresh: Bool = false
    ) async throws -> PureReadParagraphCommentPage {
        let normalizedCursor = cursor ?? ""
        let cacheKey = "\(source.bookSourceUrl)|\(chapter.url)|\(paragraphKey)|\(sort.rawValue)|\(normalizedCursor)|\(page)"
        if !forceRefresh, let cached = await paraCommentCache.page(for: cacheKey) {
            return cached
        }

        if let rule = source.ruleParaComments,
           let template = rule.listUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !template.isEmpty {
            let effectiveParagraphKey = (paragraphKey == "__chapter__") ? "" : paragraphKey
            let extraVars: [String: String] = [
                "paragraphKey": effectiveParagraphKey,
                "sort": sort.rawValue,
                "cursor": normalizedCursor
            ]
            let expanded = Self.expandParaCommentPlaceholders(
                template,
                chapterUrl: chapter.url,
                bookUrl: book.bookUrl,
                paragraphKey: effectiveParagraphKey,
                sort: sort.rawValue,
                cursor: normalizedCursor,
                page: page
            )
            let (resolvedTemplate, templateVars) = try await resolveRequestTemplateWithVariables(
                expanded,
                source: source,
                page: page,
                book: book,
                chapter: chapter,
                extraVariables: extraVars
            )
            let sourceHeaders = await resolveSourceHeaders(
                source.header,
                source: source,
                baseUrl: source.bookSourceUrl,
                page: page,
                book: book,
                chapter: chapter,
                variables: templateVars
            )
            var request = try PureReadURLTemplateEngine.buildRequest(
                template: resolvedTemplate,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl,
                page: page,
                defaultHeaders: sourceHeaders
            )
            Self.applyRequestTimeout(&request, defaultSeconds: 25)
            let rawResponse = try await sendOrRender(request)
            let response = await applyLoginCheckIfNeeded(
                rawResponse,
                source: source,
                page: page,
                book: book,
                chapter: chapter,
                variables: templateVars
            )

            var jsonText = response.decodedText
            if let parser = rule.listParser?.trimmingCharacters(in: .whitespacesAndNewlines), !parser.isEmpty {
                let ctx = PureReadJSContext(
                    baseUrl: response.finalURL.absoluteString,
                    page: page,
                    source: source,
                    book: book,
                    chapter: chapter,
                    variables: templateVars
                )
                jsonText = try await ruleEngine.evaluateString(rule: parser, input: jsonText, context: ctx)
            }

            let payloadData = try Self.unwrapGenericJSONEnvelope(jsonText)
            var decoded = try JSONDecoder().decode(PureReadParagraphCommentPage.self, from: payloadData)
            if decoded.paragraphKey.isEmpty {
                decoded.paragraphKey = paragraphKey
            }
            await paraCommentCache.storePage(decoded, for: cacheKey)
            return decoded
        }

        if let reviewRule = source.ruleReview, reviewRule.isConfigured {
            let decoded = try await fetchLegadoReviewComments(
                reviewRule: reviewRule,
                chapter: chapter,
                book: book,
                source: source,
                paragraphKey: paragraphKey,
                sort: sort,
                cursor: normalizedCursor,
                page: page
            )
            await paraCommentCache.storePage(decoded, for: cacheKey)
            return decoded
        }

        return PureReadParagraphCommentPage(paragraphKey: paragraphKey, sort: sort)
    }

    private func fetchLegadoReviewSummary(
        reviewRule: PureReadLegadoReviewRule,
        chapter: PureReadChapter,
        book: PureReadBook,
        source: PureReadBookSource
    ) async throws -> PureReadParagraphCommentSummary {
        guard let rawTemplate = reviewRule.reviewUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTemplate.isEmpty else {
            return PureReadParagraphCommentSummary(chapterUrl: chapter.url)
        }
        let expanded = Self.expandParaCommentPlaceholders(
            rawTemplate,
            chapterUrl: chapter.url,
            bookUrl: book.bookUrl,
            paragraphKey: nil,
            sort: nil,
            cursor: nil,
            page: 1
        )
        let (resolvedTemplate, templateVars) = try await resolveRequestTemplateWithVariables(
            expanded,
            source: source,
            book: book,
            chapter: chapter
        )
        let sourceHeaders = await resolveSourceHeaders(
            source.header,
            source: source,
            baseUrl: source.bookSourceUrl,
            book: book,
            chapter: chapter,
            variables: templateVars
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedTemplate,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            defaultHeaders: sourceHeaders
        )
        Self.applyRequestTimeout(&request, defaultSeconds: 25)
        let rawResponse = try await sendOrRender(request)
        let response = await applyLoginCheckIfNeeded(
            rawResponse,
            source: source,
            book: book,
            chapter: chapter,
            variables: templateVars
        )
        let body = response.decodedText
        let ctx = PureReadJSContext(
            baseUrl: response.finalURL.absoluteString,
            source: source,
            book: book,
            chapter: chapter,
            variables: templateVars
        )

        var badges: [PureReadParagraphCommentBadge] = []
        if let listRule = reviewRule.listRule?.trimmingCharacters(in: .whitespacesAndNewlines), !listRule.isEmpty {
            let items = (try? await ruleEngine.evaluateList(rule: listRule, input: body, context: ctx)) ?? []
            for (idx, itemRaw) in items.enumerated() {
                var itemCtx = ctx
                let idxStr = try? await evaluateOptional(reviewRule.paragraphIndexRule, input: itemRaw, context: &itemCtx)
                let cntStr = try? await evaluateOptional(reviewRule.countRule, input: itemRaw, context: &itemCtx)
                let pIdx = idxStr.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? idx
                let count = cntStr.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 1
                if count > 0, pIdx >= 0 {
                    badges.append(PureReadParagraphCommentBadge(
                        paragraphIndex: pIdx,
                        paragraphKey: String(pIdx),
                        count: count,
                        isHot: count >= 20
                    ))
                }
            }
        } else if let arrayObjects = Self.extractCandidateJSONObjectArray(from: body) {
            for (fallbackIdx, dict) in arrayObjects.enumerated() {
                let pIdx = Self.flexibleInt(dict["paragraphIndex"] ?? dict["idx"] ?? dict["index"] ?? dict["paragraph_id"] ?? dict["segmentId"])
                let pKey = (dict["paragraphKey"] as? String)
                    ?? (dict["quoteId"] as? String)
                    ?? (dict["reviewId"] as? String)
                    ?? pIdx.map(String.init)
                    ?? String(fallbackIdx)
                let count = Self.flexibleInt(dict["count"] ?? dict["commentCount"] ?? dict["reviewCount"] ?? dict["num"]) ?? 1
                if let resolvedIdx = pIdx, resolvedIdx >= 0, count > 0 {
                    badges.append(PureReadParagraphCommentBadge(
                        paragraphIndex: resolvedIdx,
                        paragraphKey: pKey,
                        count: count,
                        isHot: (dict["isHot"] as? Bool) ?? (count >= 20),
                        hasAuthorComment: (dict["hasAuthorComment"] as? Bool) ?? false,
                        quotePreview: (dict["quotePreview"] as? String) ?? (dict["quote"] as? String),
                        topCommentPreview: (dict["topCommentPreview"] as? String) ?? (dict["content"] as? String)
                    ))
                }
            }
            if badges.isEmpty && !arrayObjects.isEmpty {
                return PureReadParagraphCommentSummary(
                    chapterUrl: chapter.url,
                    items: [],
                    totalComments: arrayObjects.count
                )
            }
        } else if let contentRule = reviewRule.contentRule, !contentRule.isEmpty {
            let contents = (try? await ruleEngine.evaluateList(rule: contentRule, input: body, context: ctx)) ?? []
            if !contents.isEmpty {
                return PureReadParagraphCommentSummary(
                    chapterUrl: chapter.url,
                    items: [],
                    totalComments: contents.count
                )
            }
        }

        let total = badges.reduce(0) { $0 + $1.count }
        return PureReadParagraphCommentSummary(
            chapterUrl: chapter.url,
            items: badges,
            totalComments: total > 0 ? total : nil
        )
    }

    private func fetchLegadoReviewComments(
        reviewRule: PureReadLegadoReviewRule,
        chapter: PureReadChapter,
        book: PureReadBook,
        source: PureReadBookSource,
        paragraphKey: String,
        sort: PureReadParagraphCommentSort,
        cursor: String,
        page: Int
    ) async throws -> PureReadParagraphCommentPage {
        let rawTemplate: String? = {
            if paragraphKey == "__chapter__" {
                let r = reviewRule.reviewUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
                let q = reviewRule.reviewQuoteUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (r?.isEmpty == false) ? r : q
            } else {
                let q = reviewRule.reviewQuoteUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
                let r = reviewRule.reviewUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (q?.isEmpty == false) ? q : r
            }
        }()
        guard let template = rawTemplate, !template.isEmpty else {
            return PureReadParagraphCommentPage(paragraphKey: paragraphKey, sort: sort)
        }
        let effectiveKey = (paragraphKey == "__chapter__") ? "" : paragraphKey
        let extraVars: [String: String] = [
            "paragraphKey": effectiveKey,
            "quoteId": effectiveKey,
            "sort": sort.rawValue,
            "cursor": cursor
        ]
        let expanded = Self.expandParaCommentPlaceholders(
            template,
            chapterUrl: chapter.url,
            bookUrl: book.bookUrl,
            paragraphKey: effectiveKey,
            sort: sort.rawValue,
            cursor: cursor,
            page: page
        )
        .replacingOccurrences(of: "{{quoteId}}", with: effectiveKey)
        let (resolvedTemplate, templateVars) = try await resolveRequestTemplateWithVariables(
            expanded,
            source: source,
            page: page,
            book: book,
            chapter: chapter,
            extraVariables: extraVars
        )
        let sourceHeaders = await resolveSourceHeaders(
            source.header,
            source: source,
            baseUrl: source.bookSourceUrl,
            page: page,
            book: book,
            chapter: chapter,
            variables: templateVars
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedTemplate,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            page: page,
            defaultHeaders: sourceHeaders
        )
        Self.applyRequestTimeout(&request, defaultSeconds: 25)
        let rawResponse = try await sendOrRender(request)
        let response = await applyLoginCheckIfNeeded(
            rawResponse,
            source: source,
            page: page,
            book: book,
            chapter: chapter,
            variables: templateVars
        )
        let body = response.decodedText
        let baseUrl = response.finalURL.absoluteString
        let ctx = PureReadJSContext(
            baseUrl: baseUrl,
            page: page,
            source: source,
            book: book,
            chapter: chapter,
            variables: templateVars
        )

        var comments: [PureReadParagraphComment] = []
        if let listRule = reviewRule.listRule?.trimmingCharacters(in: .whitespacesAndNewlines), !listRule.isEmpty {
            let items = (try? await ruleEngine.evaluateList(rule: listRule, input: body, context: ctx)) ?? []
            for (idx, itemRaw) in items.enumerated() {
                var itemCtx = ctx
                guard let content = try? await evaluateOptional(reviewRule.contentRule, input: itemRaw, context: &itemCtx),
                      !content.isEmpty else { continue }
                let author = (try? await evaluateOptional(reviewRule.authorRule, input: itemRaw, context: &itemCtx)) ?? "书友"
                let avatarRaw = try? await evaluateFirstOptional(reviewRule.avatarRule, input: itemRaw, context: &itemCtx)
                let avatar = avatarRaw.map { PureReadURLTemplateEngine.resolveURL($0, relativeTo: baseUrl) }
                let postTime = try? await evaluateOptional(reviewRule.postTimeRule, input: itemRaw, context: &itemCtx)
                let likeCount = (try? await evaluateOptional(reviewRule.likeCountRule, input: itemRaw, context: &itemCtx))
                    .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
                let replyCount = (try? await evaluateOptional(reviewRule.replyCountRule, input: itemRaw, context: &itemCtx))
                    .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
                comments.append(PureReadParagraphComment(
                    id: "\(page)-\(idx)-\(content.hashValue)",
                    authorName: author,
                    authorAvatarURL: avatar,
                    content: content,
                    likeCount: likeCount,
                    replyCount: replyCount,
                    timeDisplay: postTime
                ))
            }
        } else if let arrayObjects = Self.extractCandidateJSONObjectArray(from: body) {
            for (idx, dict) in arrayObjects.enumerated() {
                let content = ((dict["content"] as? String)
                    ?? (dict["text"] as? String)
                    ?? (dict["body"] as? String)
                    ?? (dict["review"] as? String)
                    ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else { continue }
                let id = (dict["id"] as? String)
                    ?? Self.flexibleInt(dict["id"] ?? dict["reviewId"] ?? dict["commentId"]).map(String.init)
                    ?? "\(page)-\(idx)-\(content.hashValue)"
                let userDict = dict["user"] as? [String: Any] ?? dict["author"] as? [String: Any]
                let author = (dict["authorName"] as? String)
                    ?? (dict["nickName"] as? String)
                    ?? (dict["nickname"] as? String)
                    ?? (dict["userName"] as? String)
                    ?? (userDict?["name"] as? String)
                    ?? (userDict?["nickname"] as? String)
                    ?? "书友"
                let avatar = (dict["avatarURL"] as? String)
                    ?? (dict["avatarUrl"] as? String)
                    ?? (dict["avatar"] as? String)
                    ?? (userDict?["avatar"] as? String)
                let likeCount = Self.flexibleInt(dict["likeCount"] ?? dict["voteCount"] ?? dict["upCount"] ?? dict["likes"]) ?? 0
                let replyCount = Self.flexibleInt(dict["replyCount"] ?? dict["subCommentCount"] ?? dict["repliesCount"]) ?? 0
                let timeDisplay = (dict["timeDisplay"] as? String)
                    ?? (dict["postTime"] as? String)
                    ?? (dict["createTime"] as? String)
                let badges = ((dict["isAuthor"] as? Bool) == true) ? ["作者"] : []
                comments.append(PureReadParagraphComment(
                    id: id,
                    authorName: author,
                    authorAvatarURL: avatar,
                    authorBadges: badges,
                    content: content,
                    likeCount: likeCount,
                    replyCount: replyCount,
                    timeDisplay: timeDisplay
                ))
            }
        } else if let contentRule = reviewRule.contentRule, !contentRule.isEmpty {
            let contents = (try? await ruleEngine.evaluateList(rule: contentRule, input: body, context: ctx)) ?? []
            let authors: [String] = if let r = reviewRule.authorRule, !r.isEmpty {
                (try? await ruleEngine.evaluateList(rule: r, input: body, context: ctx)) ?? []
            } else { [] }
            let avatars: [String] = if let r = reviewRule.avatarRule, !r.isEmpty {
                (try? await ruleEngine.evaluateList(rule: r, input: body, context: ctx)) ?? []
            } else { [] }
            let times: [String] = if let r = reviewRule.postTimeRule, !r.isEmpty {
                (try? await ruleEngine.evaluateList(rule: r, input: body, context: ctx)) ?? []
            } else { [] }
            for (idx, text) in contents.enumerated() {
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                comments.append(PureReadParagraphComment(
                    id: "\(page)-\(idx)-\(cleaned.hashValue)",
                    authorName: idx < authors.count && !authors[idx].isEmpty ? authors[idx] : "书友",
                    authorAvatarURL: idx < avatars.count && !avatars[idx].isEmpty ? PureReadURLTemplateEngine.resolveURL(avatars[idx], relativeTo: baseUrl) : nil,
                    content: cleaned,
                    timeDisplay: idx < times.count ? times[idx] : nil
                ))
            }
        }

        return PureReadParagraphCommentPage(
            paragraphKey: paragraphKey,
            totalCount: comments.count,
            sort: sort,
            hasMore: false,
            comments: comments
        )
    }

    private static func extractCandidateJSONObjectArray(from raw: String) -> [[String: Any]]? {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        if let arr = json as? [[String: Any]] {
            return arr
        }
        if let dict = json as? [String: Any] {
            for key in ["items", "comments", "reviews", "list", "data", "records", "rows"] {
                if let arr = dict[key] as? [[String: Any]] {
                    return arr
                }
                if let inner = dict[key] as? [String: Any] {
                    for subKey in ["items", "comments", "reviews", "list", "records", "rows"] {
                        if let arr = inner[subKey] as? [[String: Any]] {
                            return arr
                        }
                    }
                }
            }
        }
        return nil
    }

    private static func flexibleInt(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func expandParaCommentPlaceholders(
        _ template: String,
        chapterUrl: String,
        bookUrl: String,
        paragraphKey: String?,
        sort: String?,
        cursor: String?,
        page: Int
    ) -> String {
        let lower = template.lowercased()
        if lower.hasPrefix("@js:") || (lower.contains("<js>") && lower.contains("</js>")) {
            return template
        }
        let enc: (String) -> String = { raw in
            raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
        }
        var out = template
            .replacingOccurrences(of: "{{chapterUrl}}", with: enc(chapterUrl))
            .replacingOccurrences(of: "{{bookUrl}}", with: enc(bookUrl))
            .replacingOccurrences(of: "{{page}}", with: String(page))
        if let paragraphKey {
            out = out.replacingOccurrences(of: "{{paragraphKey}}", with: enc(paragraphKey))
        }
        if let sort {
            out = out.replacingOccurrences(of: "{{sort}}", with: enc(sort))
        }
        if let cursor {
            out = out.replacingOccurrences(of: "{{cursor}}", with: enc(cursor))
        }
        return out
    }

    private static func unwrapGenericJSONEnvelope(_ rawJSON: String) throws -> Data {
        let rawData = Data(rawJSON.utf8)
        guard let obj = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw PureReadRuleError.malformedRule("段评接口未返回有效 JSON 对象")
        }
        if let ok = obj["ok"] as? Bool, !ok {
            let errObj = obj["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? "段评加载失败"
            throw PureReadRuleError.scriptFailed(msg)
        }
        if let inner = obj["data"] as? [String: Any] {
            return try JSONSerialization.data(withJSONObject: inner)
        }
        return rawData
    }

    private func resolveRequestTemplate(
        _ template: String,
        source: PureReadBookSource,
        baseUrl: String? = nil,
        key: String? = nil,
        page: Int = 1,
        book: PureReadBook? = nil,
        chapter: PureReadChapter? = nil,
        extraVariables: [String: String] = [:]
    ) async throws -> String {
        let (resolved, _) = try await resolveRequestTemplateWithVariables(
            template,
            source: source,
            baseUrl: baseUrl,
            key: key,
            page: page,
            book: book,
            chapter: chapter,
            extraVariables: extraVariables
        )
        return resolved
    }

    private func resolveRequestTemplateWithVariables(
        _ template: String,
        source: PureReadBookSource,
        baseUrl: String? = nil,
        key: String? = nil,
        page: Int = 1,
        book: PureReadBook? = nil,
        chapter: PureReadChapter? = nil,
        extraVariables: [String: String] = [:]
    ) async throws -> (String, [String: String]) {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (trimmed, extraVariables) }

        var ctx = PureReadJSContext(
            baseUrl: baseUrl ?? source.bookSourceUrl,
            key: key,
            page: page,
            source: source,
            book: book,
            chapter: chapter,
            variables: extraVariables
        )

        let lower = trimmed.lowercased()

        // 1. 纯脚本模板（以 `@js:` 或 `<js>` 开头）
        if lower.hasPrefix("@js:") || lower.hasPrefix("<js>") {
            let (items, vars) = try await ruleEngine.evaluateListWithVariables(
                rule: trimmed,
                input: "",
                context: ctx,
                preferStringJSInput: true
            )
            return (items.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), vars)
        }

        // 2. 尾随 `@js:` 或 `<js>...</js>` 的 URL 模板（如 `https://host/search?q={{key}}\n@js:java.put('k',key);result`）
        if let atJSRange = trimmed.range(of: "@js:", options: .caseInsensitive) {
            let prefixURL = String(trimmed[..<atJSRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let script = String(trimmed[atJSRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let (expandedPrefix, prefixVars) = try await expandDynamicMustachesInURL(prefixURL, context: ctx)
            ctx.variables = prefixVars
            let (items, vars) = try await ruleEngine.evaluateListWithVariables(
                rule: "@js:" + script,
                input: expandedPrefix,
                context: ctx,
                preferStringJSInput: true
            )
            return (items.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), vars)
        }
        if let jsOpen = trimmed.range(of: "<js>", options: .caseInsensitive),
           let jsClose = trimmed.range(of: "</js>", options: .caseInsensitive, range: jsOpen.upperBound..<trimmed.endIndex) {
            let prefixURL = String(trimmed[..<jsOpen.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let script = String(trimmed[jsOpen.upperBound..<jsClose.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = String(trimmed[jsClose.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let (expandedPrefix, prefixVars) = try await expandDynamicMustachesInURL(prefixURL, context: ctx)
            ctx.variables = prefixVars
            let (items, vars) = try await ruleEngine.evaluateListWithVariables(
                rule: "@js:" + script,
                input: expandedPrefix,
                context: ctx,
                preferStringJSInput: true
            )
            let evaluated = items.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return (suffix.isEmpty ? evaluated : evaluated + suffix, vars)
        }

        // 3. URL 模板中的动态 `{{...}}`（保留 `{{key}}` 和 `{{page}}` 交给 URLTemplateEngine 按目标字符集编码）
        return try await expandDynamicMustachesInURL(trimmed, context: ctx)
    }

    private func expandDynamicMustachesInURL(
        _ urlTemplate: String,
        context: PureReadJSContext
    ) async throws -> (String, [String: String]) {
        guard urlTemplate.contains("{{") && urlTemplate.contains("}}") else {
            return (urlTemplate, context.variables)
        }
        var mutableContext = context
        var out = ""
        var cursor = urlTemplate.startIndex
        while cursor < urlTemplate.endIndex {
            guard let open = urlTemplate.range(of: "{{", range: cursor..<urlTemplate.endIndex),
                  let close = urlTemplate.range(of: "}}", range: open.upperBound..<urlTemplate.endIndex) else {
                out.append(contentsOf: urlTemplate[cursor...])
                break
            }
            out.append(contentsOf: urlTemplate[cursor..<open.lowerBound])
            let expr = String(urlTemplate[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if expr == "key" || expr == "page" {
                out.append("{{\(expr)}}")
            } else {
                let (items, vars) = try await ruleEngine.evaluateListWithVariables(
                    rule: "@js:" + expr,
                    input: "",
                    context: mutableContext,
                    preferStringJSInput: true
                )
                mutableContext.variables = vars
                out.append(items.joined(separator: "\n"))
            }
            cursor = close.upperBound
        }
        return (out.trimmingCharacters(in: .whitespacesAndNewlines), mutableContext.variables)
    }

    private func tryParseDirectBookPage(
        html: String,
        finalURL: String,
        originalURL: String?,
        source: PureReadBookSource,
        infoRule: PureReadBookInfoRule,
        context: PureReadJSContext
    ) async throws -> PureReadSearchResult? {
        let redirected = (originalURL != nil && finalURL != originalURL)
        let matchesPattern: Bool = {
            guard let pattern = source.bookUrlPattern?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !pattern.isEmpty,
                  let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
                return false
            }
            let range = NSRange(finalURL.startIndex..., in: finalURL)
            return regex.firstMatch(in: finalURL, range: range) != nil
        }()
        guard redirected || matchesPattern else { return nil }

        var ctx = context
        var detailInput = html
        if let initRule = infoRule.initializeRule?.trimmingCharacters(in: .whitespacesAndNewlines), !initRule.isEmpty,
           let (initItems, initVars) = try? await ruleEngine.evaluateListWithVariables(rule: initRule, input: detailInput, context: ctx),
           let first = initItems.first, !first.isEmpty {
            ctx.variables = initVars
            detailInput = first
        }
        guard let title = try await evaluateOptional(infoRule.name, input: detailInput, context: &ctx),
              !title.isEmpty else {
            return nil
        }
        let author = try await evaluateOptional(infoRule.author, input: detailInput, context: &ctx) ?? ""
        let rawCover = try await evaluateFirstOptional(infoRule.coverUrl, input: detailInput, context: &ctx)
        let cover = rawCover.map { PureReadURLTemplateEngine.resolveURL($0, relativeTo: finalURL) }
        let intro = try await evaluateOptional(infoRule.intro, input: detailInput, context: &ctx)
            .map { Self.cleanHTMLContentIfNeeded($0) }
        let latest = try await evaluateOptional(infoRule.lastChapter, input: detailInput, context: &ctx)
        let category = try await evaluateOptional(infoRule.kind, input: detailInput, context: &ctx)
        let wordCount = try await evaluateOptional(infoRule.wordCount, input: detailInput, context: &ctx)

        return PureReadSearchResult(
            bookUrl: finalURL,
            title: title,
            author: author,
            sourceID: source.bookSourceUrl,
            sourceName: source.bookSourceName,
            category: category,
            wordCount: wordCount,
            coverURL: cover,
            intro: intro,
            latestChapter: latest
        )
    }

    private static func usesJavaScriptRules(for source: PureReadBookSource) -> Bool {
        if let jsLib = source.jsLib?.trimmingCharacters(in: .whitespacesAndNewlines), !jsLib.isEmpty {
            return true
        }
        if source.usesJavaScriptInSearch { return true }
        let fields = [
            source.exploreUrl,
            source.ruleExplore?.bookList,
            source.ruleBookInfo?.initializeRule,
            source.ruleToc?.chapterList,
            source.ruleContent?.content
        ].compactMap { $0?.lowercased() }
        return fields.contains { $0.contains("@js:") || $0.contains("<js>") }
    }

    private static func applyRequestTimeout(
        _ request: inout PureReadHTTPRequest,
        defaultSeconds: TimeInterval,
        maxOverrideSeconds: TimeInterval = 45
    ) {
        if let override = request.timeoutOverride, override > 0 {
            request.urlRequest.timeoutInterval = min(max(1, override), maxOverrideSeconds)
        } else {
            request.urlRequest.timeoutInterval = defaultSeconds
        }
    }

    private func evaluateOptional(
        _ rule: String?,
        input: String,
        context: inout PureReadJSContext
    ) async throws -> String? {
        guard let rule, !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let (items, vars) = try await ruleEngine.evaluateListWithVariables(
            rule: rule,
            input: input,
            context: context,
            preferStringJSInput: true
        )
        context.variables = vars
        let value = items.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// URL 字段专用求值：取首个非空结果，避免多链接匹配时用 `\n` 拼接成含 `%0A` 的畸形 URL。
    private func evaluateFirstOptional(
        _ rule: String?,
        input: String,
        context: inout PureReadJSContext
    ) async throws -> String? {
        guard let rule, !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let (items, vars) = try await ruleEngine.evaluateListWithVariables(
            rule: rule,
            input: input,
            context: context,
            preferStringJSInput: true
        )
        context.variables = vars
        for item in items {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}
