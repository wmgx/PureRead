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
        let resolvedTemplate = try await resolveRequestTemplate(
            searchUrl,
            source: source,
            key: keyword,
            page: page
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedTemplate,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            key: keyword,
            page: page
        )
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
        Self.applyRequestTimeout(
            &request,
            defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 10
        )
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
                return (payload: hits, resultCount: hits.count, succeeded: !hits.isEmpty)
            } catch {
                return (payload: [PureReadSearchResult](), resultCount: 0, succeeded: false)
            }
        }
    }

    /// 单书源快速 / 深度三阶段健康检测（搜索 -> 目录 -> 首章正文采样）。
    public func checkSourceHealth(
        source: PureReadBookSource,
        mode: PureReadSourceHealthCheckMode,
        keyword: String = "汉",
        slowThresholdMs: Int = 3500
    ) async -> PureReadSourceHealthReport {
        let totalStart = DispatchTime.now().uptimeNanoseconds
        let searchStart = totalStart
        let hits: [PureReadSearchResult]
        do {
            hits = try await search(keyword: keyword, page: 1, source: source)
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
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .failed,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: 0,
                detail: error.localizedDescription
            )
        }

        let searchMs = Self.elapsedMilliseconds(since: searchStart)
        guard let firstHit = hits.first else {
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: .failed,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: 0,
                detail: "搜索「\(keyword)」无命中"
            )
        }

        if mode == .quick {
            let status: PureReadSourceHealthStatus = searchMs > slowThresholdMs ? .slow : .healthy
            return PureReadSourceHealthReport(
                sourceID: source.bookSourceUrl,
                mode: mode,
                status: status,
                searchLatencyMs: searchMs,
                totalLatencyMs: searchMs,
                hitCount: hits.count,
                detail: "搜索命中 \(hits.count) 本（\(searchMs)ms）"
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
                    hitCount: hits.count,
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
                hitCount: hits.count,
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
                hitCount: hits.count,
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
                hitCount: hits.count,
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
                    hitCount: hits.count,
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
                hitCount: hits.count,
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
                hitCount: hits.count,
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
                hitCount: hits.count,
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
            hitCount: hits.count,
            chapterCount: readableChapters.count,
            sampleBodyChars: trimmedChars,
            detail: "搜索 \(hits.count) 本，目录 \(readableChapters.count) 章，样本正文 \(trimmedChars) 字"
        )
    }

    /// 批量书源并发健康检查（域名交织调度 + 单源看门狗超时 + 流式返回）。
    public func checkSourcesHealthStream(
        sources: [PureReadBookSource],
        mode: PureReadSourceHealthCheckMode,
        keyword: String = "汉",
        maxConcurrency: Int = 8,
        perSourceTimeoutSeconds: TimeInterval = 12,
        slowThresholdMs: Int = 3500
    ) -> AsyncStream<PureReadSourceHealthReport> {
        let resolvedConcurrency = max(1, maxConcurrency)
        let resolvedSlow = max(1, min(scheduler.configuration.maxSlowSourceConcurrency, resolvedConcurrency))
        let resolvedTimeout = max(0, perSourceTimeoutSeconds)
        let healthScheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(
                maxConcurrency: resolvedConcurrency,
                maxSlowSourceConcurrency: resolvedSlow,
                interleaveByHost: true,
                perTaskTimeoutSeconds: resolvedTimeout
            ),
            telemetryStore: scheduler.telemetryStore,
            scoringPolicy: scheduler.scoringPolicy
        )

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
                    continuation.yield(outcome.payload)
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
        let resolvedCategoryURL = try await resolveRequestTemplate(
            categoryURL,
            source: source,
            key: "",
            page: page
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedCategoryURL,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            key: "",
            page: page
        )
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
        Self.applyRequestTimeout(
            &request,
            defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 15
        )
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
        let resolvedBookURL = try await resolveRequestTemplate(
            book.bookUrl,
            source: source,
            book: book
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedBookURL,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl
        )
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
        Self.applyRequestTimeout(
            &request,
            defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 15
        )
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

        var startURL = book.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBookURL = book.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if (startURL.isEmpty || startURL == normalizedBookURL),
           let tocRule = source.ruleBookInfo?.tocUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tocRule.isEmpty {
            if let detailed = try? await fetchBookDetail(book: book, source: source) {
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

        while !queue.isEmpty && pageCount < maxPages {
            try Task.checkCancellation()
            let currentURL = queue.removeFirst()
            pageCount += 1

            let resolvedCurrentURL = try await resolveRequestTemplate(
                currentURL,
                source: source,
                book: book
            )
            var request = try PureReadURLTemplateEngine.buildRequest(
                template: resolvedCurrentURL,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl
            )
            Self.applySourceHeaders(source.header, to: &request.urlRequest)
            Self.applyRequestTimeout(
                &request,
                defaultSeconds: Self.usesJavaScriptRules(for: source) ? 25 : 15
            )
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
            try Task.checkCancellation()
            let pageURL = queue.removeFirst()
            if let stopURL, !stopURL.isEmpty, pageURL == stopURL { break }
            guard visited.insert(pageURL).inserted else { continue }
            pageCount += 1

            let resolvedPageURL = try await resolveRequestTemplate(
                pageURL,
                source: source,
                book: book,
                chapter: chapter
            )
            var request = try PureReadURLTemplateEngine.buildRequest(
                template: resolvedPageURL,
                baseUrl: source.bookSourceUrl,
                scopeID: source.bookSourceUrl
            )
            Self.applySourceHeaders(source.header, to: &request.urlRequest)
            Self.applyRequestTimeout(
                &request,
                defaultSeconds: Self.usesJavaScriptRules(for: source) ? 35 : 15
            )
            let response = try await chapterPageRequests.send(request, through: transport)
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

    /// 判断书源是否声明了通用段评能力。
    public static func supportsParagraphComments(source: PureReadBookSource) -> Bool {
        source.ruleParaComments?.isConfigured == true
    }

    /// 拉取整章段评角标汇总（带内存缓存，书源无关）。
    public func fetchParagraphCommentSummary(
        chapter: PureReadChapter,
        book: PureReadBook,
        source: PureReadBookSource,
        forceRefresh: Bool = false
    ) async throws -> PureReadParagraphCommentSummary {
        guard let rule = source.ruleParaComments,
              let template = rule.summaryUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !template.isEmpty else {
            return PureReadParagraphCommentSummary(chapterUrl: chapter.url)
        }
        let cacheKey = "\(source.bookSourceUrl)|\(chapter.url)"
        if !forceRefresh, let cached = await paraCommentCache.summary(for: cacheKey) {
            return cached
        }

        let expanded = Self.expandParaCommentPlaceholders(
            template,
            chapterUrl: chapter.url,
            bookUrl: book.bookUrl,
            paragraphKey: nil,
            sort: nil,
            cursor: nil,
            page: 1
        )
        let resolvedTemplate = try await resolveRequestTemplate(
            expanded,
            source: source,
            book: book,
            chapter: chapter
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedTemplate,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl
        )
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
        Self.applyRequestTimeout(&request, defaultSeconds: 25)
        let response = try await transport.send(request)

        var jsonText = response.decodedText
        if let parser = rule.summaryParser?.trimmingCharacters(in: .whitespacesAndNewlines), !parser.isEmpty {
            let ctx = PureReadJSContext(
                baseUrl: response.finalURL.absoluteString,
                source: source,
                book: book,
                chapter: chapter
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

    /// 拉取单个段落的分页段评列表（支持热门/最新切换与游标分页，带内存缓存，书源无关）。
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
        guard let rule = source.ruleParaComments,
              let template = rule.listUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !template.isEmpty else {
            return PureReadParagraphCommentPage(paragraphKey: paragraphKey, sort: sort)
        }
        let normalizedCursor = cursor ?? ""
        let cacheKey = "\(source.bookSourceUrl)|\(chapter.url)|\(paragraphKey)|\(sort.rawValue)|\(normalizedCursor)|\(page)"
        if !forceRefresh, let cached = await paraCommentCache.page(for: cacheKey) {
            return cached
        }

        let expanded = Self.expandParaCommentPlaceholders(
            template,
            chapterUrl: chapter.url,
            bookUrl: book.bookUrl,
            paragraphKey: paragraphKey,
            sort: sort.rawValue,
            cursor: normalizedCursor,
            page: page
        )
        let resolvedTemplate = try await resolveRequestTemplate(
            expanded,
            source: source,
            page: page,
            book: book,
            chapter: chapter,
            extraVariables: [
                "paragraphKey": paragraphKey,
                "sort": sort.rawValue,
                "cursor": normalizedCursor
            ]
        )
        var request = try PureReadURLTemplateEngine.buildRequest(
            template: resolvedTemplate,
            baseUrl: source.bookSourceUrl,
            scopeID: source.bookSourceUrl,
            page: page
        )
        Self.applySourceHeaders(source.header, to: &request.urlRequest)
        Self.applyRequestTimeout(&request, defaultSeconds: 25)
        let response = try await transport.send(request)

        var jsonText = response.decodedText
        if let parser = rule.listParser?.trimmingCharacters(in: .whitespacesAndNewlines), !parser.isEmpty {
            let ctx = PureReadJSContext(
                baseUrl: response.finalURL.absoluteString,
                page: page,
                source: source,
                book: book,
                chapter: chapter,
                variables: [
                    "paragraphKey": paragraphKey,
                    "sort": sort.rawValue,
                    "cursor": normalizedCursor
                ]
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
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let lower = trimmed.lowercased()
        let hasJS = lower.hasPrefix("@js:") || (lower.contains("<js>") && lower.contains("</js>"))
        guard hasJS else { return trimmed }

        let ctx = PureReadJSContext(
            baseUrl: baseUrl ?? source.bookSourceUrl,
            key: key,
            page: page,
            source: source,
            book: book,
            chapter: chapter,
            variables: extraVariables
        )
        let evaluated = try await ruleEngine.evaluateString(rule: trimmed, input: "", context: ctx)
        return evaluated.trimmingCharacters(in: .whitespacesAndNewlines)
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
        context: PureReadJSContext
    ) async throws -> String? {
        guard let rule, !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let value = try await ruleEngine.evaluateString(rule: rule, input: input, context: context)
        return value.isEmpty ? nil : value
    }
}
