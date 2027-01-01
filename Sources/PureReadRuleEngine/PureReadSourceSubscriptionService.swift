import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadLocalBook
import PureReadModels
import PureReadNetwork
import PureReadSearch
#endif

/// 书源订阅拉取与解析错误。
public enum PureReadSourceSubscriptionError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case httpStatus(Int)
    case emptyRemoteList
    case unrecognizedPayload(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "无效的书源链接：\(raw)"
        case .httpStatus(let code):
            return "远程服务器返回 HTTP \(code)"
        case .emptyRemoteList:
            return "远程返回了空的书源列表，已自动中止以保护本地现有书源"
        case .unrecognizedPayload(let reason):
            return "书源内容解析失败：\(reason)"
        }
    }
}

/// 远程拉取并宽容解码后的结果载荷。
public struct PureReadSourceFetchPayload: Sendable {
    public let sources: [PureReadBookSource]
    public let skippedMalformedCount: Int
    public let etag: String?
    public let lastModified: String?
    public let finalURL: URL

    public init(
        sources: [PureReadBookSource],
        skippedMalformedCount: Int,
        etag: String?,
        lastModified: String?,
        finalURL: URL
    ) {
        self.sources = sources
        self.skippedMalformedCount = skippedMalformedCount
        self.etag = etag
        self.lastModified = lastModified
        self.finalURL = finalURL
    }
}

/// 远程拉取状态（支持 HTTP 304 零写入跳过）。
public enum PureReadSourceFetchResult: Sendable {
    case notModified(etag: String?, lastModified: String?)
    case fetched(PureReadSourceFetchPayload)
}

/// 预览列表中单条候选书源的差异分类。
public struct PureReadSourcePreviewItem: Identifiable, Hashable, Sendable {
    public var id: String { source.bookSourceUrl }
    public let source: PureReadBookSource
    public let changeKind: PureReadSourceImportChangeKind

    public init(source: PureReadBookSource, changeKind: PureReadSourceImportChangeKind) {
        self.source = source
        self.changeKind = changeKind
    }
}

/// 纯函数计算出的单次订阅同步写入计划（可直接交由存储层单事务落库）。
public struct PureReadSubscriptionSyncPlan: Sendable {
    public let updatedSubscription: PureReadSourceSubscription
    public let sourcesToUpsert: [PureReadBookSource]
    public let localStatesToUpsert: [PureReadSourceLocalState]
    public let newMemberships: [PureReadSubscriptionMembership]
    public let sourceURLsToDelete: [String]
    public let summary: PureReadSubscriptionSyncSummary

    public init(
        updatedSubscription: PureReadSourceSubscription,
        sourcesToUpsert: [PureReadBookSource],
        localStatesToUpsert: [PureReadSourceLocalState],
        newMemberships: [PureReadSubscriptionMembership],
        sourceURLsToDelete: [String],
        summary: PureReadSubscriptionSyncSummary
    ) {
        self.updatedSubscription = updatedSubscription
        self.sourcesToUpsert = sourcesToUpsert
        self.localStatesToUpsert = localStatesToUpsert
        self.newMemberships = newMemberships
        self.sourceURLsToDelete = sourceURLsToDelete
        self.summary = summary
    }
}

/// 书源订阅远程拉取、宽容解码与字段级三方智能合并服务。
public final class PureReadSourceSubscriptionService: Sendable {
    private let transport: any PureReadHTTPTransport

    public init(transport: any PureReadHTTPTransport) {
        self.transport = transport
    }

    // MARK: - 远程拉取（支持 ETag / If-Modified-Since 与 JSON / ZIP）

    public static func normalizeRemoteURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 兼容 legado://import/bookSource?src=... 或类似携带 src 查询参数的导入链接
        if let comps = URLComponents(string: trimmed),
           let srcParam = comps.queryItems?.first(where: { $0.name.caseInsensitiveCompare("src") == .orderedSame })?.value,
           !srcParam.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            trimmed = srcParam.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lower = trimmed.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    public func fetchRemote(
        rawURL: String,
        etag: String? = nil,
        lastModified: String? = nil,
        timeoutSeconds: TimeInterval = 20
    ) async throws -> PureReadSourceFetchResult {
        guard let url = Self.normalizeRemoteURL(rawURL) else {
            throw PureReadSourceSubscriptionError.invalidURL(rawURL)
        }

        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
        urlRequest.httpMethod = "GET"
        if let etag, !etag.isEmpty {
            urlRequest.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            urlRequest.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let request = PureReadHTTPRequest(
            urlRequest: urlRequest,
            scopeID: "subscription:\(url.host?.lowercased() ?? "remote")",
            followRedirects: true,
            maxRetries: 1,
            bypassRateLimit: true,
            timeoutOverride: timeoutSeconds
        )
        let response = try await transport.send(request)

        let nextEtag = response.headerValue(named: "ETag") ?? etag
        let nextLastModified = response.headerValue(named: "Last-Modified") ?? lastModified

        if response.statusCode == 304 {
            return .notModified(etag: nextEtag, lastModified: nextLastModified)
        }
        guard (200...299).contains(response.statusCode) else {
            throw PureReadSourceSubscriptionError.httpStatus(response.statusCode)
        }

        let decoded = try Self.decodeSourcesLenient(from: response.data, headers: response.headers)
        guard !decoded.sources.isEmpty else {
            throw PureReadSourceSubscriptionError.emptyRemoteList
        }

        return .fetched(
            PureReadSourceFetchPayload(
                sources: decoded.sources,
                skippedMalformedCount: decoded.skippedMalformedCount,
                etag: nextEtag,
                lastModified: nextLastModified,
                finalURL: response.finalURL
            )
        )
    }

    // MARK: - 宽容多格式书源解码（JSON 数组 / 单对象 / 坏条目跳过 / ZIP 归档）

    public static func decodeSourcesLenient(
        from data: Data,
        headers: [String: String] = [:]
    ) throws -> (sources: [PureReadBookSource], skippedMalformedCount: Int) {
        guard !data.isEmpty else {
            throw PureReadSourceSubscriptionError.unrecognizedPayload("内容为空")
        }

        let isPKZip = data.count >= 4
            && data[data.startIndex] == 0x50
            && data[data.startIndex + 1] == 0x4B
            && (data[data.startIndex + 2] == 0x03 || data[data.startIndex + 2] == 0x05)

        if isPKZip, let archive = try? PureReadZipArchive(data: data) {
            var merged: [PureReadBookSource] = []
            var totalSkipped = 0
            for entry in archive.entries
            where !entry.isDirectory
                && !entry.path.contains("__MACOSX")
                && (entry.path as NSString).pathExtension.lowercased() == "json" {
                if let entryData = try? archive.extract(entry),
                   let part = try? decodeJSONPayloadLenient(from: entryData, headers: [:]) {
                    merged.append(contentsOf: part.sources)
                    totalSkipped += part.skippedMalformedCount
                }
            }
            if !merged.isEmpty {
                return (deduplicateSources(merged), totalSkipped)
            }
        }

        let parsed = try decodeJSONPayloadLenient(from: data, headers: headers)
        return (deduplicateSources(parsed.sources), parsed.skippedMalformedCount)
    }

    private static func decodeJSONPayloadLenient(
        from rawData: Data,
        headers: [String: String]
    ) throws -> (sources: [PureReadBookSource], skippedMalformedCount: Int) {
        let decodedText = PureReadTextDecoder.decode(data: rawData, headers: headers)
        let trimmed = decodedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let utf8Data = trimmed.data(using: .utf8), !utf8Data.isEmpty else {
            throw PureReadSourceSubscriptionError.unrecognizedPayload("文本内容为空")
        }

        let decoder = JSONDecoder()

        // 1. 快速路径：标准数组
        if let arr = try? decoder.decode([PureReadBookSource].self, from: utf8Data) {
            let valid = arr.filter { !$0.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return (valid, max(0, arr.count - valid.count))
        }

        // 2. 快速路径：单条书源对象
        if let one = try? decoder.decode(PureReadBookSource.self, from: utf8Data) {
            if one.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return ([], 1)
            }
            return ([one], 0)
        }

        // 3. 容错路径：逐条解析数组，跳过格式异常条目
        if let rawObj = try? JSONSerialization.jsonObject(with: utf8Data) {
            if let rawArray = rawObj as? [Any] {
                var valid: [PureReadBookSource] = []
                var skipped = 0
                for element in rawArray {
                    if JSONSerialization.isValidJSONObject(element),
                       let elemData = try? JSONSerialization.data(withJSONObject: element),
                       let src = try? decoder.decode(PureReadBookSource.self, from: elemData),
                       !src.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        valid.append(src)
                    } else {
                        skipped += 1
                    }
                }
                return (valid, skipped)
            }
        }

        throw PureReadSourceSubscriptionError.unrecognizedPayload("无法识别为有效的书源 JSON")
    }

    public static func deduplicateSources(_ list: [PureReadBookSource]) -> [PureReadBookSource] {
        var order: [String] = []
        var latestByURL: [String: PureReadBookSource] = [:]
        for item in list {
            let normalizedURL = item.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedURL.isEmpty else { continue }
            var copy = item
            copy.bookSourceUrl = normalizedURL
            if latestByURL[normalizedURL] == nil {
                order.append(normalizedURL)
            }
            latestByURL[normalizedURL] = copy
        }
        return order.compactMap { latestByURL[$0] }
    }

    // MARK: - 预览变更分类

    public static func previewChanges(
        candidates: [PureReadBookSource],
        existingSourcesByURL: [String: PureReadBookSource],
        existingLocalStates: [String: PureReadSourceLocalState]
    ) -> [PureReadSourcePreviewItem] {
        let deduped = deduplicateSources(candidates)
        return deduped.map { candidate in
            guard let existing = existingSourcesByURL[candidate.bookSourceUrl] else {
                return PureReadSourcePreviewItem(source: candidate, changeKind: .added)
            }
            let state = existingLocalStates[candidate.bookSourceUrl]
            let baselineHash = state?.lastSyncedRuleHash ?? existing.remoteSyncFingerprint()
            let incomingHash = candidate.remoteSyncFingerprint()
            if incomingHash == baselineHash {
                return PureReadSourcePreviewItem(source: candidate, changeKind: .unchanged)
            }
            if state?.isRuleLocallyModified == true {
                return PureReadSourcePreviewItem(source: candidate, changeKind: .conflict)
            }
            return PureReadSourcePreviewItem(source: candidate, changeKind: .updated)
        }
    }

    // MARK: - 字段级三方智能合并计算（纯函数，无 IO 副作用）

    public static func computeSyncPlan(
        subscription: PureReadSourceSubscription,
        remoteSources: [PureReadBookSource],
        skippedMalformedCount: Int = 0,
        etag: String? = nil,
        lastModified: String? = nil,
        existingSourcesByURL: [String: PureReadBookSource],
        existingLocalStates: [String: PureReadSourceLocalState],
        allMemberships: [PureReadSubscriptionMembership],
        inUseBookSourceURLs: Set<String>,
        now: Date = Date()
    ) throws -> PureReadSubscriptionSyncPlan {
        let dedupedRemote = deduplicateSources(remoteSources)
        guard !dedupedRemote.isEmpty else {
            throw PureReadSourceSubscriptionError.emptyRemoteList
        }

        var previousMembersOfThisSub: [String: PureReadSubscriptionMembership] = [:]
        var otherSubReferencedURLs = Set<String>()
        for m in allMemberships {
            if m.subscriptionID == subscription.id {
                previousMembersOfThisSub[m.sourceURL] = m
            } else {
                otherSubReferencedURLs.insert(m.sourceURL)
            }
        }

        var sourcesToUpsert: [PureReadBookSource] = []
        var localStatesToUpsert: [PureReadSourceLocalState] = []
        var newMemberships: [PureReadSubscriptionMembership] = []
        var sourceURLsToDelete: [String] = []

        var addedCount = 0
        var updatedCount = 0
        var unchangedCount = 0
        var conflictCount = 0
        var removedDisabledCount = 0
        var removedKeptLocalCount = 0
        var removedDeletedCount = 0
        var protectedInUseCount = 0

        let remoteURLSet = Set(dedupedRemote.map(\.bookSourceUrl))

        for remote in dedupedRemote {
            let url = remote.bookSourceUrl
            let remoteHash = remote.remoteSyncFingerprint()

            newMemberships.append(
                PureReadSubscriptionMembership(
                    subscriptionID: subscription.id,
                    sourceURL: url,
                    remoteRuleHash: remoteHash,
                    lastSeenAt: now
                )
            )

            guard let existing = existingSourcesByURL[url] else {
                // 全新书源
                var inserted = remote
                inserted.enabled = subscription.autoEnableNewSources && subscription.enabled
                let state = PureReadSourceLocalState(
                    sourceURL: url,
                    isStandaloneLocal: false,
                    userEnabled: subscription.autoEnableNewSources,
                    customGroupOverride: nil,
                    isWeightLocked: false,
                    isRuleLocallyModified: false,
                    lastSyncedRuleHash: remoteHash,
                    pendingRemoteSource: nil,
                    pendingRemoteSubscriptionID: nil,
                    updatedAt: now
                )
                sourcesToUpsert.append(inserted)
                localStatesToUpsert.append(state)
                addedCount += 1
                continue
            }

            var state = existingLocalStates[url] ?? PureReadSourceLocalState(
                sourceURL: url,
                isStandaloneLocal: true,
                userEnabled: existing.enabled
            )

            let baselineHash = state.lastSyncedRuleHash
                ?? previousMembersOfThisSub[url]?.remoteRuleHash
                ?? existing.remoteSyncFingerprint()

            if remoteHash == baselineHash {
                // 远端未变更：即使本地手改过规则，也不误报冲突
                if state.lastSyncedRuleHash != remoteHash {
                    state.lastSyncedRuleHash = remoteHash
                    state.updatedAt = now
                    localStatesToUpsert.append(state)
                }
                unchangedCount += 1
            } else if state.isRuleLocallyModified {
                // 真实三方冲突：保留本地规则，缓存远端新版待决
                state.pendingRemoteSource = remote
                state.pendingRemoteSubscriptionID = subscription.id
                state.updatedAt = now
                localStatesToUpsert.append(state)
                conflictCount += 1
            } else {
                // 安全快进更新：更新远端规则，严格保留本地偏好与敏感 Header（如 Cookie）
                var merged = remote
                merged.enabled = state.userEnabled
                merged.enabledExplore = existing.enabledExplore
                merged.customOrder = existing.customOrder
                if state.isWeightLocked {
                    merged.weight = existing.weight
                }
                merged.header = PureReadSourceHeaderSanitizer.mergingHeaders(
                    remoteRaw: remote.header,
                    localRaw: existing.header
                )

                state.lastSyncedRuleHash = remoteHash
                state.pendingRemoteSource = nil
                state.pendingRemoteSubscriptionID = nil
                state.updatedAt = now

                sourcesToUpsert.append(merged)
                localStatesToUpsert.append(state)
                updatedCount += 1
            }
        }

        // 处理远程已移除的成员源
        for removedURL in previousMembersOfThisSub.keys where !remoteURLSet.contains(removedURL) {
            // 仍被其他订阅引用：非孤儿，交由事务物化有效启用态即可
            if otherSubReferencedURLs.contains(removedURL) {
                continue
            }
            // 本身已是本地独立源：非孤儿，不动
            let existingState = existingLocalStates[removedURL]
            if existingState?.isStandaloneLocal == true {
                continue
            }
            // 本地书源已被用户手动删除
            guard let existingSource = existingSourcesByURL[removedURL] else {
                continue
            }

            var state = existingState ?? PureReadSourceLocalState(
                sourceURL: removedURL,
                isStandaloneLocal: false,
                userEnabled: existingSource.enabled
            )
            state.pendingRemoteSource = nil
            state.pendingRemoteSubscriptionID = nil
            state.updatedAt = now

            switch subscription.removedSourcePolicy {
            case .disable:
                // 转为停用的本地保留记录，不丢失数据且用户随时可恢复
                state.isStandaloneLocal = true
                state.userEnabled = false
                localStatesToUpsert.append(state)
                removedDisabledCount += 1

            case .keepLocal:
                state.isStandaloneLocal = true
                localStatesToUpsert.append(state)
                removedKeptLocalCount += 1

            case .delete:
                if inUseBookSourceURLs.contains(removedURL) {
                    // 书架在用保护不变量：强制豁免并转为本地独立源保留
                    state.isStandaloneLocal = true
                    localStatesToUpsert.append(state)
                    protectedInUseCount += 1
                    removedKeptLocalCount += 1
                } else {
                    sourceURLsToDelete.append(removedURL)
                    removedDeletedCount += 1
                }
            }
        }

        let summary = PureReadSubscriptionSyncSummary(
            syncedAt: now,
            notModified: false,
            remoteTotalCount: dedupedRemote.count,
            skippedMalformedCount: skippedMalformedCount,
            addedCount: addedCount,
            updatedCount: updatedCount,
            unchangedCount: unchangedCount,
            conflictCount: conflictCount,
            removedDisabledCount: removedDisabledCount,
            removedKeptLocalCount: removedKeptLocalCount,
            removedDeletedCount: removedDeletedCount,
            protectedInUseCount: protectedInUseCount
        )

        var updatedSub = subscription
        updatedSub.etag = etag ?? subscription.etag
        updatedSub.lastModified = lastModified ?? subscription.lastModified
        updatedSub.lastSyncedAt = now
        updatedSub.lastError = nil
        updatedSub.lastSummary = summary

        return PureReadSubscriptionSyncPlan(
            updatedSubscription: updatedSub,
            sourcesToUpsert: sourcesToUpsert,
            localStatesToUpsert: localStatesToUpsert,
            newMemberships: newMemberships,
            sourceURLsToDelete: sourceURLsToDelete,
            summary: summary
        )
    }

    // MARK: - 综合可用度融合评估（主动体检 + 真实搜索遥测）

    /// 将主动体检报告与日常真实搜索遥测融合为统一的综合可用度快照。
    /// 阈值对齐现有搜索调度器（5 次连续失败僵尸惩罚）与体检慢源基准（3.5 秒）。
    public static func evaluateHealthSummary(
        report: PureReadSourceHealthReport?,
        telemetry: PureReadSourceTelemetry?,
        now: Date = Date(),
        slowThresholdMs: Int = 3_500
    ) -> PureReadSourceHealthSummary {
        let totalSamples = telemetry?.totalRequests ?? 0
        let successCount = telemetry?.successCount ?? 0
        let successRate: Double? = totalSamples > 0 ? telemetry?.successRate : nil
        let consecutiveFailures = telemetry?.consecutiveFailures ?? 0
        let telemetryLatencyMs: Int? = {
            guard let t = telemetry, t.ewmaLatencySeconds > 0 else { return nil }
            return Int((t.ewmaLatencySeconds * 1_000.0).rounded())
        }()
        let displayLatencyMs = report?.totalLatencyMs ?? telemetryLatencyMs

        let recentFailureWindow: TimeInterval = 7 * 86_400
        let hasRecentFailure = (telemetry?.lastFailureAt).map { now.timeIntervalSince($0) <= recentFailureWindow } ?? false
        let failureIsNewerThanCheck: Bool = {
            guard let failAt = telemetry?.lastFailureAt else { return false }
            guard let checkedAt = report?.checkedAt else { return true }
            return failAt > checkedAt
        }()

        // 1. 主动体检明确判定不可用
        if let report, !report.isUsable {
            return PureReadSourceHealthSummary(
                grade: .unhealthy,
                shortLabel: report.shortBadgeText,
                latencyMs: displayLatencyMs,
                successRate: successRate,
                totalSamples: totalSamples,
                consecutiveFailures: consecutiveFailures,
                lastCheckedAt: report.checkedAt,
                detailText: report.detail
            )
        }

        // 2. 日常真实搜索连续失败 >= 5 次（与调度器僵尸惩罚一致）且较新
        if consecutiveFailures >= 5 && hasRecentFailure && failureIsNewerThanCheck {
            return PureReadSourceHealthSummary(
                grade: .unhealthy,
                shortLabel: "连败 \(consecutiveFailures) 次",
                latencyMs: displayLatencyMs,
                successRate: successRate,
                totalSamples: totalSamples,
                consecutiveFailures: consecutiveFailures,
                lastCheckedAt: report?.checkedAt,
                detailText: "近期真实搜索已连续失败 \(consecutiveFailures) 次"
            )
        }

        // 2b. 无主动体检报告但已有遥测样本且成功次数为 0（0% 成功率绝不可标为「健康」）
        if report == nil && totalSamples > 0 && successCount == 0 {
            if totalSamples >= 2 {
                return PureReadSourceHealthSummary(
                    grade: .unhealthy,
                    shortLabel: consecutiveFailures >= 2 ? "连败 \(consecutiveFailures) 次" : "0% 成功",
                    latencyMs: displayLatencyMs,
                    successRate: 0.0,
                    totalSamples: totalSamples,
                    consecutiveFailures: consecutiveFailures,
                    lastCheckedAt: nil,
                    detailText: "近期搜索 0/\(totalSamples) 成功（无有效命中）"
                )
            } else {
                return PureReadSourceHealthSummary(
                    grade: .flaky,
                    shortLabel: "近期失败",
                    latencyMs: displayLatencyMs,
                    successRate: 0.0,
                    totalSamples: totalSamples,
                    consecutiveFailures: consecutiveFailures,
                    lastCheckedAt: nil,
                    detailText: "近期搜索失败（0/1），暂未有成功记录"
                )
            }
        }

        // 3. 近期波动（连续失败 2~4 次，或无体检报告时真实成功率低于 50%）
        if (consecutiveFailures >= 2 && hasRecentFailure && failureIsNewerThanCheck)
            || (report == nil && totalSamples > 0 && (successRate ?? 1.0) < 0.5) {
            return PureReadSourceHealthSummary(
                grade: .flaky,
                shortLabel: consecutiveFailures >= 2 ? "波动(\(consecutiveFailures)败)" : "近期波动",
                latencyMs: displayLatencyMs,
                successRate: successRate,
                totalSamples: totalSamples,
                consecutiveFailures: consecutiveFailures,
                lastCheckedAt: report?.checkedAt,
                detailText: totalSamples > 0
                    ? "近期搜索成功率 \(Int(((successRate ?? 0) * 100).rounded()))%（\(totalSamples) 次）"
                    : "近期搜索出现连续失败"
            )
        }

        // 4. 偏慢
        if report?.status == .slow || (report == nil && (telemetryLatencyMs ?? 0) >= slowThresholdMs) {
            let ms = displayLatencyMs ?? slowThresholdMs
            return PureReadSourceHealthSummary(
                grade: .slow,
                shortLabel: String(format: "偏慢 %.1fs", Double(ms) / 1_000.0),
                latencyMs: ms,
                successRate: successRate,
                totalSamples: totalSamples,
                consecutiveFailures: consecutiveFailures,
                lastCheckedAt: report?.checkedAt,
                detailText: report?.detail ?? "历史平均响应偏慢"
            )
        }

        // 5. 健康（主动体检通过，或有良好真实搜索成功样本）
        if let report, report.status == .healthy {
            return PureReadSourceHealthSummary(
                grade: .healthy,
                shortLabel: report.shortBadgeText,
                latencyMs: report.totalLatencyMs,
                successRate: successRate,
                totalSamples: totalSamples,
                consecutiveFailures: consecutiveFailures,
                lastCheckedAt: report.checkedAt,
                detailText: report.detail
            )
        }
        if totalSamples > 0 && successCount > 0 {
            let ms = telemetryLatencyMs
            let label: String = {
                if let ms {
                    return ms >= 1_000 ? String(format: "%.1fs", Double(ms) / 1_000.0) : "\(ms)ms"
                }
                return "健康"
            }()
            return PureReadSourceHealthSummary(
                grade: .healthy,
                shortLabel: label,
                latencyMs: ms,
                successRate: successRate,
                totalSamples: totalSamples,
                consecutiveFailures: consecutiveFailures,
                lastCheckedAt: nil,
                detailText: "近期搜索成功率 \(Int(((successRate ?? 1.0) * 100).rounded()))%（\(totalSamples) 次）"
            )
        }

        // 6. 未评估
        return PureReadSourceHealthSummary(
            grade: .unassessed,
            shortLabel: "未评估",
            latencyMs: nil,
            successRate: nil,
            totalSamples: 0,
            consecutiveFailures: 0,
            lastCheckedAt: nil,
            detailText: "尚未体检且暂无搜索记录"
        )
    }
}
