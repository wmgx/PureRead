import Foundation
import PureReadFoundation
import PureReadLibrary
import PureReadModels
import PureReadRuleEngine
import PureReadSearch
import SwiftUI

/// 全局书源状态编排器：
/// - 统一管理书源订阅、成员关系、本地状态覆盖与冲突待决快照；
/// - 脱离具体视图生命周期运行后台体检队列（退出管理页不中断）；
/// - 融合主动体检报告与 `PureReadTelemetryStore` 真实搜索遥测，输出综合可用度与智能推荐评分；
/// - 维护书架在用索引（含私密书架计数脱敏），守卫自动治理与删除操作防误伤；
/// - 承接前台惰性自动同步与外部深链可视化确认入口。
@MainActor
final class PureReadSourceManager: ObservableObject {
    private static let sourceHealthNamespace = "source_health"
    private static let sourceHealthKey = "reports_v1"

    private let libraryStore: PureReadLibraryStore
    private let sourceService: PureReadBookSourceService
    private let subscriptionService: PureReadSourceSubscriptionService
    private let telemetryStore: PureReadTelemetryStore
    private let scoringPolicy = PureReadDefaultSourceScoringPolicy()
    var onReloadContainer: (@MainActor () async -> Void)?

    @Published private(set) var sources: [PureReadBookSource] = []
    @Published private(set) var subscriptions: [PureReadSourceSubscription] = []
    @Published private(set) var memberships: [PureReadSubscriptionMembership] = []
    @Published private(set) var localStates: [String: PureReadSourceLocalState] = [:]
    @Published private(set) var telemetryProfiles: [String: PureReadSourceTelemetry] = [:]
    @Published private(set) var healthReports: [String: PureReadSourceHealthReport] = [:]
    @Published private(set) var healthSummaries: [String: PureReadSourceHealthSummary] = [:]

    /// 公开书架正在使用某书源的书籍列表（不包含私密书架书籍，保护隐私）。
    @Published private(set) var publicBooksBySourceURL: [String: [PureReadBook]] = [:]
    /// 私密书架正在使用某书源的书籍计数（仅展示数量，绝不泄露书名）。
    @Published private(set) var privateBookCountBySourceURL: [String: Int] = [:]
    /// 全部书架（公开 + 私密）正在使用的书源 URL 集合，用于自动清理与删除护栏。
    @Published private(set) var inUseSourceURLs: Set<String> = []

    /// 派生索引缓存
    @Published private(set) var membershipsBySubscriptionID: [String: [PureReadSubscriptionMembership]] = [:]
    @Published private(set) var subscriptionIDsBySourceURL: [String: [String]] = [:]
    @Published private(set) var duplicateNameCountBySourceURL: [String: Int] = [:]

    /// 后台体检状态（独立于页面生命周期）
    @Published private(set) var isHealthChecking: Bool = false
    @Published var healthCheckMode: PureReadSourceHealthCheckMode = .quick
    @Published var healthCheckConcurrency: Int = 8
    @Published private(set) var healthCheckProgress: (done: Int, total: Int) = (0, 0)

    /// 订阅同步状态
    @Published private(set) var syncingSubscriptionIDs: Set<String> = []
    @Published private(set) var isSyncingAll: Bool = false

    /// 外部深链触发的待确认远程书源链接（交由根视图弹出统一添加确认页）
    @Published var pendingIncomingSourceURL: String? = nil

    private var healthCheckTask: Task<Void, Never>?
    private var healthCheckGeneration = UUID()
    private var lastAutoSyncCheckAt: Date = .distantPast
    private var isAutoSyncRunning = false

    init(
        libraryStore: PureReadLibraryStore,
        sourceService: PureReadBookSourceService,
        subscriptionService: PureReadSourceSubscriptionService,
        telemetryStore: PureReadTelemetryStore,
        onReloadContainer: (@MainActor () async -> Void)? = nil
    ) {
        self.libraryStore = libraryStore
        self.sourceService = sourceService
        self.subscriptionService = subscriptionService
        self.telemetryStore = telemetryStore
        self.onReloadContainer = onReloadContainer
    }

    private func notifyReloadContainer() async {
        await onReloadContainer?()
    }

    // MARK: - 启动加载与状态刷新

    func loadPersistedHealthReports() async {
        guard let data = try? await libraryStore.kv.readValue(
            forKey: Self.sourceHealthKey,
            namespace: Self.sourceHealthNamespace
        ),
              let decoded = try? JSONDecoder().decode([String: PureReadSourceHealthReport].self, from: data) else {
            return
        }
        healthReports = decoded
        rebuildHealthSummaries()
    }

    func saveHealthReports(_ reports: [String: PureReadSourceHealthReport]) async {
        healthReports = reports
        rebuildHealthSummaries()
        if let data = try? JSONEncoder().encode(reports) {
            try? await libraryStore.kv.writeValue(
                data,
                forKey: Self.sourceHealthKey,
                namespace: Self.sourceHealthNamespace
            )
        }
    }

    /// 随 `PureReadAppContainer.reloadAll()` 同步书源、订阅、成员、本地状态、遥测与书架在用索引。
    func refreshSnapshot(
        sources: [PureReadBookSource],
        publicBooks: [PureReadBook],
        privateBooks: [PureReadBook]
    ) async {
        self.sources = sources
        rebuildBookshelfUsageIndex(publicBooks: publicBooks, privateBooks: privateBooks)
        rebuildDuplicateIndexes()

        let library = libraryStore
        let telemetry = telemetryStore

        let loaded: (
            subs: [PureReadSourceSubscription]?,
            memberships: [PureReadSubscriptionMembership]?,
            states: [String: PureReadSourceLocalState]?,
            profiles: [String: PureReadSourceTelemetry]
        ) = await Task.detached(priority: .userInitiated) {
            async let subs = try? library.loadSubscriptions()
            async let mems = try? library.loadSubscriptionMemberships()
            async let st = try? library.loadSourceLocalStates()
            async let prof = telemetry.allTelemetry()
            return await (subs, mems, st, prof)
        }.value

        if let subs = loaded.subs {
            self.subscriptions = subs
        }
        if let mems = loaded.memberships {
            self.memberships = mems
            rebuildMembershipIndexes()
        }
        if let st = loaded.states {
            self.localStates = st
        }
        self.telemetryProfiles = loaded.profiles
        rebuildHealthSummaries()
    }

    /// 轻量刷新实时搜索遥测（每次进入书源管理页时调用）。
    func refreshTelemetry() async {
        telemetryProfiles = await telemetryStore.allTelemetry()
        rebuildHealthSummaries()
    }

    private func rebuildBookshelfUsageIndex(
        publicBooks: [PureReadBook],
        privateBooks: [PureReadBook]
    ) {
        var pubMap: [String: [PureReadBook]] = [:]
        var privCountMap: [String: Int] = [:]
        var allInUse = Set<String>()

        for book in publicBooks where !book.isLocal && !book.origin.isEmpty {
            pubMap[book.origin, default: []].append(book)
            allInUse.insert(book.origin)
        }
        for book in privateBooks where !book.isLocal && !book.origin.isEmpty {
            privCountMap[book.origin, default: 0] += 1
            allInUse.insert(book.origin)
        }
        publicBooksBySourceURL = pubMap
        privateBookCountBySourceURL = privCountMap
        inUseSourceURLs = allInUse
    }

    private func rebuildMembershipIndexes() {
        var bySub: [String: [PureReadSubscriptionMembership]] = [:]
        var bySource: [String: [String]] = [:]
        for m in memberships {
            bySub[m.subscriptionID, default: []].append(m)
            bySource[m.sourceURL, default: []].append(m.subscriptionID)
        }
        membershipsBySubscriptionID = bySub
        subscriptionIDsBySourceURL = bySource
    }

    private func rebuildDuplicateIndexes() {
        duplicateNameCountBySourceURL = PureReadSourceDeduplication.duplicateNameCounts(
            for: sources,
            mode: .smartNormalized
        )
    }

    private func rebuildHealthSummaries() {
        let now = Date()
        var next: [String: PureReadSourceHealthSummary] = [:]
        next.reserveCapacity(sources.count)
        for src in sources {
            let url = src.bookSourceUrl
            next[url] = PureReadSourceSubscriptionService.evaluateHealthSummary(
                report: healthReports[url],
                telemetry: telemetryProfiles[url],
                now: now
            )
        }
        healthSummaries = next
    }

    // MARK: - 查询辅助

    func subscriptions(for sourceURL: String) -> [PureReadSourceSubscription] {
        guard let ids = subscriptionIDsBySourceURL[sourceURL], !ids.isEmpty else { return [] }
        let idSet = Set(ids)
        return subscriptions.filter { idSet.contains($0.id) }
    }

    func localState(for sourceURL: String) -> PureReadSourceLocalState? {
        localStates[sourceURL]
    }

    func isStandaloneLocal(sourceURL: String) -> Bool {
        if let state = localStates[sourceURL] {
            return state.isStandaloneLocal
        }
        return (subscriptionIDsBySourceURL[sourceURL] ?? []).isEmpty
    }

    /// 判断书源是否因“所属订阅全部停用”而处于静音态（用户自身开关为开，但无启用的订阅或本地独立标记）。
    func isMutedByDisabledSubscription(sourceURL: String) -> Bool {
        guard let state = localStates[sourceURL] else { return false }
        guard state.userEnabled && !state.isStandaloneLocal else { return false }
        let ownerSubs = subscriptions(for: sourceURL)
        return !ownerSubs.isEmpty && !ownerSubs.contains(where: \.enabled)
    }

    /// 判断书源若仅打开 `userEnabled` 而不提升为本地独立源时，是否仍会被停用订阅静音。
    func wouldBeMutedByDisabledSubscriptions(sourceURL: String) -> Bool {
        if localStates[sourceURL]?.isStandaloneLocal == true { return false }
        let ownerSubs = subscriptions(for: sourceURL)
        return !ownerSubs.isEmpty && !ownerSubs.contains(where: \.enabled)
    }

    func healthSummary(for sourceURL: String) -> PureReadSourceHealthSummary {
        healthSummaries[sourceURL] ?? PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: healthReports[sourceURL],
            telemetry: telemetryProfiles[sourceURL]
        )
    }

    func publicBooksUsing(sourceURL: String) -> [PureReadBook] {
        publicBooksBySourceURL[sourceURL] ?? []
    }

    func privateBookCountUsing(sourceURL: String) -> Int {
        privateBookCountBySourceURL[sourceURL] ?? 0
    }

    func totalBookCountUsing(sourceURL: String) -> Int {
        publicBooksUsing(sourceURL: sourceURL).count + privateBookCountUsing(sourceURL: sourceURL)
    }

    func isSourceInUse(_ sourceURL: String) -> Bool {
        inUseSourceURLs.contains(sourceURL)
    }

    func effectiveGroupText(for source: PureReadBookSource) -> String? {
        if let custom = localStates[source.bookSourceUrl]?.customGroupOverride,
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return custom
        }
        return source.bookSourceGroup
    }

    func hasCustomGroupOverride(for sourceURL: String) -> Bool {
        guard let custom = localStates[sourceURL]?.customGroupOverride else { return false }
        return !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func customGroupCounts() -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        let validURLs = Set(sources.map(\.bookSourceUrl))
        for (url, state) in localStates where validURLs.contains(url) {
            if let custom = state.customGroupOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
               !custom.isEmpty {
                counts[custom, default: 0] += 1
            }
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func rawGroupCounts() -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for src in sources {
            for token in Self.parseGroupTokens(from: src.bookSourceGroup) {
                counts[token, default: 0] += 1
            }
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    static func parseGroupTokens(from raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .components(separatedBy: CharacterSet(charactersIn: ",，;；/、"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func conflictCount(for subscriptionID: String? = nil) -> Int {
        let validURLs = Set(sources.map(\.bookSourceUrl))
        if let subscriptionID {
            let memberURLs = Set((membershipsBySubscriptionID[subscriptionID] ?? []).map(\.sourceURL))
            return localStates.values.filter {
                validURLs.contains($0.sourceURL)
                    && memberURLs.contains($0.sourceURL)
                    && $0.hasPendingConflict
            }.count
        }
        return localStates.values.filter { validURLs.contains($0.sourceURL) && $0.hasPendingConflict }.count
    }

    func enabledCount(for subscriptionID: String) -> Int {
        let memberURLs = Set((membershipsBySubscriptionID[subscriptionID] ?? []).map(\.sourceURL))
        return sources.reduce(0) { acc, src in
            acc + (memberURLs.contains(src.bookSourceUrl) && src.enabled ? 1 : 0)
        }
    }

    func totalMemberCount(for subscriptionID: String) -> Int {
        let validURLs = Set(sources.map(\.bookSourceUrl))
        return (membershipsBySubscriptionID[subscriptionID] ?? []).filter { validURLs.contains($0.sourceURL) }.count
    }

    func standaloneOnlySourceCount() -> Int {
        sources.filter { src in
            isStandaloneLocal(sourceURL: src.bookSourceUrl)
                || (subscriptionIDsBySourceURL[src.bookSourceUrl] ?? []).isEmpty
        }.count
    }

    func displayHost(for source: PureReadBookSource) -> String {
        PureReadSourceDeduplication.displayHost(for: source)
    }

    func normalizedSiteKey(for source: PureReadBookSource) -> String {
        PureReadSourceDeduplication.normalizedSiteKey(for: source)
    }

    func normalizedNameKey(for source: PureReadBookSource) -> String {
        PureReadSourceDeduplication.normalizedNameKey(for: source.bookSourceName, mode: .smartNormalized)
    }

    func sameNameCount(for sourceURL: String) -> Int {
        duplicateNameCountBySourceURL[sourceURL] ?? 1
    }

    private func buildDuplicateEvaluations(now: Date = Date()) -> [String: PureReadSourceDuplicateEvaluation] {
        var evals: [String: PureReadSourceDuplicateEvaluation] = [:]
        evals.reserveCapacity(sources.count)
        for src in sources {
            let url = src.bookSourceUrl
            evals[url] = PureReadSourceDuplicateEvaluation(
                sourceURL: url,
                healthGrade: healthSummary(for: url).grade,
                priorityScore: smartPriorityScore(for: src, now: now),
                isInUse: inUseSourceURLs.contains(url),
                customOrder: src.customOrder
            )
        }
        return evals
    }

    func duplicateEnabledHostGroups() -> [PureReadSourceDuplicateGroup] {
        PureReadSourceDeduplication.duplicateGroups(
            sources: sources,
            kind: .sameSite,
            enabledOnly: true,
            evaluations: buildDuplicateEvaluations()
        )
    }

    func duplicateEnabledHostURLs() -> Set<String> {
        var result = Set<String>()
        for group in duplicateEnabledHostGroups() {
            result.formUnion(group.sourceURLs)
        }
        return result
    }

    func duplicateEnabledNameGroups() -> [PureReadSourceDuplicateGroup] {
        PureReadSourceDeduplication.duplicateGroups(
            sources: sources,
            kind: .sameName,
            enabledOnly: true,
            nameMode: .smartNormalized,
            evaluations: buildDuplicateEvaluations()
        )
    }

    func duplicateEnabledNameURLs() -> Set<String> {
        var result = Set<String>()
        for group in duplicateEnabledNameGroups() {
            result.formUnion(group.sourceURLs)
        }
        return result
    }

    /// 融合搜索调度策略评分与健康等级，输出「智能推荐」排序分值。
    func smartPriorityScore(for source: PureReadBookSource, now: Date = Date()) -> Double {
        let url = source.bookSourceUrl
        let telemetry = telemetryProfiles[url]
        var score = scoringPolicy.priorityScore(
            for: url,
            telemetry: telemetry,
            isPreferred: isSourceInUse(url),
            qualityBonus: source.weight,
            now: now
        )
        let summary = healthSummary(for: url)
        switch summary.grade {
        case .healthy: score += 120
        case .slow: score -= 30
        case .flaky: score -= 120
        case .unhealthy: score -= 350
        case .unassessed: break
        }
        if source.enabled { score += 200 }
        return score
    }

    // MARK: - 远程预览、订阅创建与增量同步

    func previewRemoteURL(_ rawURL: String) async throws -> (
        payload: PureReadSourceFetchPayload,
        items: [PureReadSourcePreviewItem],
        existingSubscription: PureReadSourceSubscription?
    ) {
        guard let normalized = PureReadSourceSubscriptionService.normalizeRemoteURL(rawURL) else {
            throw PureReadSourceSubscriptionError.invalidURL(rawURL)
        }
        let existingSub = subscriptions.first {
            $0.url.caseInsensitiveCompare(normalized.absoluteString) == .orderedSame
        }
        let fetchRes = try await subscriptionService.fetchRemote(rawURL: normalized.absoluteString)
        guard case .fetched(let payload) = fetchRes else {
            throw PureReadSourceSubscriptionError.emptyRemoteList
        }
        let existingMap = Dictionary(uniqueKeysWithValues: sources.map { ($0.bookSourceUrl, $0) })
        let items = PureReadSourceSubscriptionService.previewChanges(
            candidates: payload.sources,
            existingSourcesByURL: existingMap,
            existingLocalStates: localStates
        )
        return (payload, items, existingSub)
    }

    func previewRawCandidates(_ candidates: [PureReadBookSource]) -> [PureReadSourcePreviewItem] {
        let existingMap = Dictionary(uniqueKeysWithValues: sources.map { ($0.bookSourceUrl, $0) })
        return PureReadSourceSubscriptionService.previewChanges(
            candidates: candidates,
            existingSourcesByURL: existingMap,
            existingLocalStates: localStates
        )
    }

    @discardableResult
    func addOrSyncSubscription(
        name: String,
        rawURL: String,
        syncInterval: PureReadSourceSyncInterval,
        wifiOnly: Bool,
        autoEnableNewSources: Bool,
        removedSourcePolicy: PureReadRemovedSourcePolicy,
        preloadedPayload: PureReadSourceFetchPayload? = nil
    ) async throws -> (subscription: PureReadSourceSubscription, summary: PureReadSubscriptionSyncSummary) {
        guard let normalized = PureReadSourceSubscriptionService.normalizeRemoteURL(rawURL) else {
            throw PureReadSourceSubscriptionError.invalidURL(rawURL)
        }
        let urlString = normalized.absoluteString
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty
            ? PureReadSourceSubscription.suggestedName(for: urlString)
            : trimmedName

        var targetSub: PureReadSourceSubscription
        if var existing = subscriptions.first(where: { $0.url.caseInsensitiveCompare(urlString) == .orderedSame }) {
            existing.name = resolvedName
            existing.syncInterval = syncInterval
            existing.wifiOnly = wifiOnly
            existing.autoEnableNewSources = autoEnableNewSources
            existing.removedSourcePolicy = removedSourcePolicy
            existing.enabled = true
            targetSub = existing
        } else {
            let nextOrder = (subscriptions.map(\.sortOrder).max() ?? -1) + 1
            targetSub = PureReadSourceSubscription(
                name: resolvedName,
                url: urlString,
                enabled: true,
                syncInterval: syncInterval,
                wifiOnly: wifiOnly,
                autoEnableNewSources: autoEnableNewSources,
                removedSourcePolicy: removedSourcePolicy,
                sortOrder: nextOrder
            )
        }

        let payload: PureReadSourceFetchPayload
        if let preloadedPayload {
            payload = preloadedPayload
        } else {
            let result = try await subscriptionService.fetchRemote(rawURL: urlString)
            guard case .fetched(let fetched) = result else {
                throw PureReadSourceSubscriptionError.emptyRemoteList
            }
            payload = fetched
        }

        let existingMap = Dictionary(uniqueKeysWithValues: sources.map { ($0.bookSourceUrl, $0) })
        let plan = try PureReadSourceSubscriptionService.computeSyncPlan(
            subscription: targetSub,
            remoteSources: payload.sources,
            skippedMalformedCount: payload.skippedMalformedCount,
            etag: payload.etag,
            lastModified: payload.lastModified,
            existingSourcesByURL: existingMap,
            existingLocalStates: localStates,
            allMemberships: memberships,
            inUseBookSourceURLs: inUseSourceURLs
        )

        try await libraryStore.applySubscriptionSync(
            subscription: plan.updatedSubscription,
            sourcesToUpsert: plan.sourcesToUpsert,
            localStatesToUpsert: plan.localStatesToUpsert,
            newMemberships: plan.newMemberships,
            sourceURLsToDelete: plan.sourceURLsToDelete
        )
        if !plan.sourceURLsToDelete.isEmpty {
            await pruneHealthReports(removing: Set(plan.sourceURLsToDelete))
        }
        await notifyReloadContainer()
        PureReadDiagnostics.shared.record(
            .info,
            category: "sources",
            message: "订阅「\(plan.updatedSubscription.name)」已同步：\(plan.summary.compactSummaryText)"
        )
        return (plan.updatedSubscription, plan.summary)
    }

    @discardableResult
    func syncSubscription(
        id: String,
        forceIgnoreCache: Bool = false
    ) async throws -> PureReadSubscriptionSyncSummary {
        guard var sub = subscriptions.first(where: { $0.id == id }) else {
            throw PureReadSourceSubscriptionError.invalidURL("未找到对应订阅")
        }
        guard !syncingSubscriptionIDs.contains(id) else {
            return sub.lastSummary ?? PureReadSubscriptionSyncSummary(notModified: true)
        }

        syncingSubscriptionIDs.insert(id)
        defer { syncingSubscriptionIDs.remove(id) }

        do {
            let result = try await subscriptionService.fetchRemote(
                rawURL: sub.url,
                etag: forceIgnoreCache ? nil : sub.etag,
                lastModified: forceIgnoreCache ? nil : sub.lastModified
            )

            switch result {
            case .notModified(let etag, let lastModified):
                let now = Date()
                let summary = PureReadSubscriptionSyncSummary(
                    syncedAt: now,
                    notModified: true,
                    remoteTotalCount: totalMemberCount(for: sub.id)
                )
                sub.etag = etag
                sub.lastModified = lastModified
                sub.lastSyncedAt = now
                sub.lastError = nil
                sub.lastSummary = summary
                try await libraryStore.upsertSubscription(sub)
                await notifyReloadContainer()
                return summary

            case .fetched(let payload):
                let existingMap = Dictionary(uniqueKeysWithValues: sources.map { ($0.bookSourceUrl, $0) })
                let plan = try PureReadSourceSubscriptionService.computeSyncPlan(
                    subscription: sub,
                    remoteSources: payload.sources,
                    skippedMalformedCount: payload.skippedMalformedCount,
                    etag: payload.etag,
                    lastModified: payload.lastModified,
                    existingSourcesByURL: existingMap,
                    existingLocalStates: localStates,
                    allMemberships: memberships,
                    inUseBookSourceURLs: inUseSourceURLs
                )
                try await libraryStore.applySubscriptionSync(
                    subscription: plan.updatedSubscription,
                    sourcesToUpsert: plan.sourcesToUpsert,
                    localStatesToUpsert: plan.localStatesToUpsert,
                    newMemberships: plan.newMemberships,
                    sourceURLsToDelete: plan.sourceURLsToDelete
                )
                if !plan.sourceURLsToDelete.isEmpty {
                    await pruneHealthReports(removing: Set(plan.sourceURLsToDelete))
                }
                await notifyReloadContainer()
                PureReadDiagnostics.shared.record(
                    .info,
                    category: "sources",
                    message: "订阅「\(sub.name)」同步完成：\(plan.summary.compactSummaryText)"
                )
                return plan.summary
            }
        } catch {
            sub.lastError = error.localizedDescription
            try? await libraryStore.upsertSubscription(sub)
            await notifyReloadContainer()
            PureReadDiagnostics.shared.record(
                .warning,
                category: "sources",
                message: "订阅「\(sub.name)」同步失败：\(error.localizedDescription)"
            )
            throw error
        }
    }

    /// 同步全部订阅（`forceAll = false` 时仅执行前台惰性到期检查，遵守 Wi-Fi 约束）。
    @discardableResult
    func syncSubscriptions(
        isOnWiFi: Bool,
        forceAll: Bool
    ) async -> (attempted: Int, changed: Int, failed: Int) {
        let now = Date()
        if !forceAll {
            guard !isAutoSyncRunning, now.timeIntervalSince(lastAutoSyncCheckAt) >= 60 else {
                return (0, 0, 0)
            }
            isAutoSyncRunning = true
            lastAutoSyncCheckAt = now
        } else {
            guard !isSyncingAll else { return (0, 0, 0) }
            isSyncingAll = true
        }
        defer {
            if forceAll {
                isSyncingAll = false
            } else {
                isAutoSyncRunning = false
            }
        }

        let targets = subscriptions.filter { sub in
            if forceAll { return sub.enabled }
            return sub.isDueForAutoSync(now: now, isOnWiFi: isOnWiFi)
        }
        guard !targets.isEmpty else { return (0, 0, 0) }

        var attempted = 0
        var changed = 0
        var failed = 0
        for sub in targets {
            attempted += 1
            do {
                let summary = try await syncSubscription(id: sub.id, forceIgnoreCache: forceAll)
                if summary.hasMeaningfulChanges {
                    changed += 1
                }
            } catch {
                failed += 1
            }
        }
        return (attempted, changed, failed)
    }

    func updateSubscriptionSettings(_ subscription: PureReadSourceSubscription) async throws {
        try await libraryStore.upsertSubscription(subscription)
        await notifyReloadContainer()
    }

    func setSubscriptionEnabled(id: String, enabled: Bool) async throws {
        try await libraryStore.setSubscriptionEnabled(id: id, enabled: enabled)
        await notifyReloadContainer()
    }

    @discardableResult
    func deleteSubscription(
        id: String,
        cleanupExclusiveSources: Bool
    ) async throws -> (deletedCount: Int, protectedCount: Int, keptLocalCount: Int) {
        let beforeURLs = Set(sources.map(\.bookSourceUrl))
        let outcome = try await libraryStore.deleteSubscription(
            id: id,
            cleanupExclusiveSources: cleanupExclusiveSources,
            protectedSourceURLs: inUseSourceURLs
        )
        await notifyReloadContainer()
        let afterURLs = Set(sources.map(\.bookSourceUrl))
        let removed = beforeURLs.subtracting(afterURLs)
        if !removed.isEmpty {
            await pruneHealthReports(removing: removed)
        }
        return outcome
    }

    // MARK: - 书源单条与批量变更

    func setSourceUserEnabled(
        sourceURL: String,
        enabled: Bool,
        promoteToStandaloneIfMuted: Bool = false
    ) async throws {
        try await libraryStore.setSourceUserEnabled(
            sourceURL: sourceURL,
            enabled: enabled,
            promoteToStandaloneIfMuted: promoteToStandaloneIfMuted
        )
        await notifyReloadContainer()
    }

    func batchSetSourcesUserEnabled(
        sourceURLs: [String],
        enabled: Bool,
        promoteToStandaloneIfMuted: Bool = false
    ) async throws {
        if enabled && promoteToStandaloneIfMuted {
            // 仅将确实处于「所属订阅全部停用」的源提升为本地独立源，避免误改变已启用订阅内书源的归属属性
            var mutedURLs: [String] = []
            var normalURLs: [String] = []
            for url in sourceURLs {
                if wouldBeMutedByDisabledSubscriptions(sourceURL: url) {
                    mutedURLs.append(url)
                } else {
                    normalURLs.append(url)
                }
            }
            if !normalURLs.isEmpty {
                try await libraryStore.batchSetSourcesUserEnabled(
                    sourceURLs: normalURLs,
                    enabled: true,
                    promoteToStandaloneIfMuted: false
                )
            }
            if !mutedURLs.isEmpty {
                try await libraryStore.batchSetSourcesUserEnabled(
                    sourceURLs: mutedURLs,
                    enabled: true,
                    promoteToStandaloneIfMuted: true
                )
            }
        } else {
            try await libraryStore.batchSetSourcesUserEnabled(
                sourceURLs: sourceURLs,
                enabled: enabled,
                promoteToStandaloneIfMuted: promoteToStandaloneIfMuted
            )
        }
        await notifyReloadContainer()
    }

    func batchSetCustomGroup(sourceURLs: [String], groupName: String?) async throws {
        try await libraryStore.batchSetCustomGroupOverride(sourceURLs: sourceURLs, groupName: groupName)
        await notifyReloadContainer()
    }

    @discardableResult
    func renameOrClearCustomGroup(from oldName: String, to newName: String?) async throws -> Int {
        let matched = localStates.values
            .filter { $0.customGroupOverride?.trimmingCharacters(in: .whitespacesAndNewlines) == oldName }
            .map(\.sourceURL)
        guard !matched.isEmpty else { return 0 }
        try await libraryStore.batchSetCustomGroupOverride(sourceURLs: matched, groupName: newName)
        await notifyReloadContainer()
        return matched.count
    }

    func saveEditedSource(
        _ source: PureReadBookSource,
        previousSourceURL: String? = nil,
        isNew: Bool = false,
        customGroupOverride: String? = nil,
        updateCustomGroupOverride: Bool = false,
        lockWeight: Bool? = nil
    ) async throws {
        try await libraryStore.saveEditedSource(
            source,
            previousSourceURL: previousSourceURL,
            isNew: isNew,
            customGroupOverride: customGroupOverride,
            updateCustomGroupOverride: updateCustomGroupOverride,
            lockWeight: lockWeight
        )
        await notifyReloadContainer()
    }

    func resolveConflict(sourceURL: String, adoptRemote: Bool) async throws {
        try await libraryStore.resolveSourceConflict(sourceURL: sourceURL, adoptRemote: adoptRemote)
        await notifyReloadContainer()
    }

    func importStandaloneSources(_ incoming: [PureReadBookSource]) async throws {
        try await libraryStore.importStandaloneSources(incoming)
        await notifyReloadContainer()
    }

    func deleteSources(urls: [String]) async {
        let unique = Set(urls)
        guard !unique.isEmpty else { return }
        try? await libraryStore.deleteSourcesCompletely(urls: Array(unique))
        await pruneHealthReports(removing: unique)
        await notifyReloadContainer()
    }

    private func pruneHealthReports(removing removedURLs: Set<String>) async {
        guard !removedURLs.isEmpty else { return }
        let filtered = healthReports.filter { !removedURLs.contains($0.key) }
        if filtered.count != healthReports.count {
            await saveHealthReports(filtered)
        }
    }

    // MARK: - 全局后台体检（脱离 View 生命周期，离开页面不中断）

    func startHealthCheck(
        targets: [PureReadBookSource],
        mode: PureReadSourceHealthCheckMode,
        concurrency: Int? = nil
    ) {
        let searchableTargets = targets.filter { src in
            !(src.searchUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !searchableTargets.isEmpty else {
            Toast.show("当前范围内没有支持搜索的书源", kind: .information)
            return
        }

        healthCheckTask?.cancel()
        let gen = UUID()
        healthCheckGeneration = gen
        healthCheckMode = mode
        if let concurrency {
            healthCheckConcurrency = concurrency
        }
        isHealthChecking = true
        healthCheckProgress = (0, searchableTargets.count)

        let service = sourceService
        let initialReports = healthReports
        let baseConc = healthCheckConcurrency

        healthCheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.healthCheckGeneration == gen {
                    self.isHealthChecking = false
                }
            }

            var merged = initialReports
            var doneCount = 0
            var usableCount = 0
            var hasPendingFlush = false
            var lastFlushTime = Date.distantPast
            let flushInterval: TimeInterval = PureReadPowerPolicy.shouldThrottleHeavyWork ? 0.6 : 0.4
            let effectiveConcurrency = PureReadPowerPolicy.adjustedConcurrency(base: baseConc, minimum: 2)

            let stream = service.checkSourcesHealthStream(
                sources: searchableTargets,
                mode: mode,
                maxConcurrency: effectiveConcurrency,
                perSourceTimeoutSeconds: 12
            )

            for await report in stream {
                if Task.isCancelled || self.healthCheckGeneration != gen { break }
                merged[report.sourceID] = report
                doneCount += 1
                if report.isUsable { usableCount += 1 }
                hasPendingFlush = true

                let now = Date()
                if now.timeIntervalSince(lastFlushTime) >= flushInterval {
                    guard self.healthCheckGeneration == gen else { break }
                    self.healthReports = merged
                    self.rebuildHealthSummaries()
                    self.healthCheckProgress = (doneCount, searchableTargets.count)
                    hasPendingFlush = false
                    lastFlushTime = now
                }
            }

            guard self.healthCheckGeneration == gen else { return }
            if hasPendingFlush {
                self.healthReports = merged
                self.rebuildHealthSummaries()
                self.healthCheckProgress = (doneCount, searchableTargets.count)
            }
            if doneCount > 0 {
                guard self.healthCheckGeneration == gen else { return }
                await self.saveHealthReports(merged)
                guard self.healthCheckGeneration == gen else { return }
                await self.refreshTelemetry()
            }
            if !Task.isCancelled && self.healthCheckGeneration == gen {
                let modeLabel = mode == .deep ? "完整体检" : "快速检测"
                Toast.show("\(modeLabel)完成：\(usableCount) / \(searchableTargets.count) 条书源可用")
            }
        }
    }

    func stopHealthCheck() {
        guard isHealthChecking else { return }
        healthCheckTask?.cancel()
        isHealthChecking = false
    }

    func clearHealthReports() async {
        // 必须先轮换 generation 再取消在途体检任务，防止旧任务退出循环后将残留结果写回复活已清空的报告
        healthCheckGeneration = UUID()
        stopHealthCheck()
        healthCheckTask?.cancel()
        healthCheckTask = nil
        healthCheckProgress = (0, 0)
        await saveHealthReports([:])
    }

    // MARK: - 一键治理（含书架在用保护）

    @discardableResult
    func applyHealthWeights() async -> Int {
        var updated: [PureReadBookSource] = []
        for var src in sources {
            guard let rep = healthReports[src.bookSourceUrl] else { continue }
            if localStates[src.bookSourceUrl]?.isWeightLocked == true { continue }
            let nextWeight = PureReadBookSourceService.recommendedWeight(for: rep, currentWeight: src.weight)
            if nextWeight != src.weight {
                src.weight = nextWeight
                updated.append(src)
            }
        }
        guard !updated.isEmpty else { return 0 }
        try? await libraryStore.upsertSources(updated)
        await notifyReloadContainer()
        return updated.count
    }

    @discardableResult
    func demoteSlowSources() async -> Int {
        var updated: [PureReadBookSource] = []
        for var src in sources {
            let grade = healthSummary(for: src.bookSourceUrl).grade
            guard grade == .slow else { continue }
            if localStates[src.bookSourceUrl]?.isWeightLocked == true { continue }
            let next = min(src.weight, -15)
            if next != src.weight {
                src.weight = next
                updated.append(src)
            }
        }
        guard !updated.isEmpty else { return 0 }
        try? await libraryStore.upsertSources(updated)
        await notifyReloadContainer()
        return updated.count
    }

    func unhealthyEnabledSourceURLs() -> (all: [String], inUse: [String]) {
        var all: [String] = []
        var inUse: [String] = []
        for src in sources where src.enabled {
            if healthSummary(for: src.bookSourceUrl).grade == .unhealthy {
                all.append(src.bookSourceUrl)
                if inUseSourceURLs.contains(src.bookSourceUrl) {
                    inUse.append(src.bookSourceUrl)
                }
            }
        }
        return (all, inUse)
    }

    @discardableResult
    func disableUnhealthySources(skipInUse: Bool) async -> (disabledCount: Int, skippedInUseCount: Int) {
        let candidates = unhealthyEnabledSourceURLs()
        let targets: [String]
        let skipped: Int
        if skipInUse {
            let inUseSet = Set(candidates.inUse)
            targets = candidates.all.filter { !inUseSet.contains($0) }
            skipped = candidates.inUse.count
        } else {
            targets = candidates.all
            skipped = 0
        }
        guard !targets.isEmpty else { return (0, skipped) }
        try? await libraryStore.batchSetSourcesUserEnabled(sourceURLs: targets, enabled: false)
        await notifyReloadContainer()
        return (targets.count, skipped)
    }

    func planDuplicateSiteDisable(skipInUse: Bool = true) -> PureReadSourceDuplicatePlan {
        PureReadSourceDeduplication.planDuplicateDisable(
            sources: sources,
            kind: .sameSite,
            keepPerGroup: 1,
            skipInUse: skipInUse,
            requireAssessedAnchor: false,
            evaluations: buildDuplicateEvaluations()
        )
    }

    func planDuplicateNameDisable(
        keepPerGroup: Int = 1,
        skipInUse: Bool = true,
        requireAssessedAnchor: Bool = true
    ) -> PureReadSourceDuplicatePlan {
        PureReadSourceDeduplication.planDuplicateDisable(
            sources: sources,
            kind: .sameName,
            keepPerGroup: keepPerGroup,
            skipInUse: skipInUse,
            requireAssessedAnchor: requireAssessedAnchor,
            nameMode: .smartNormalized,
            evaluations: buildDuplicateEvaluations()
        )
    }

    @discardableResult
    func applyDuplicateDisablePlan(
        _ plan: PureReadSourceDuplicatePlan
    ) async -> (disabledCount: Int, skippedInUseCount: Int, skippedUnassessedGroupCount: Int) {
        guard !plan.urlsToDisable.isEmpty else {
            return (0, plan.skippedInUseCount, plan.skippedUnassessedGroupCount)
        }
        try? await libraryStore.batchSetSourcesUserEnabled(sourceURLs: plan.urlsToDisable, enabled: false)
        await notifyReloadContainer()
        return (plan.urlsToDisable.count, plan.skippedInUseCount, plan.skippedUnassessedGroupCount)
    }

    @discardableResult
    func disableDuplicateHostSources(skipInUse: Bool = true) async -> (disabledCount: Int, skippedInUseCount: Int) {
        let plan = planDuplicateSiteDisable(skipInUse: skipInUse)
        let res = await applyDuplicateDisablePlan(plan)
        return (res.disabledCount, res.skippedInUseCount)
    }
}
