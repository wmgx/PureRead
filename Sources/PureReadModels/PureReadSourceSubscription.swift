import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 书源请求头安全解析、脱敏与鉴权合并工具（同步、指纹计算与备份脱敏共用）。
public enum PureReadSourceHeaderSanitizer {
    private static let sensitiveKeyPattern = try? NSRegularExpression(
        pattern: #"(?i)(authorization|api[_-]?key|token|secret|cookie|password|passwd|pwd|auth|session)"#
    )

    public static func isSensitiveKey(_ key: String) -> Bool {
        guard let regex = sensitiveKeyPattern else { return false }
        let range = NSRange(key.startIndex..., in: key)
        return regex.firstMatch(in: key, range: range) != nil
    }

    public static func parseHeaders(_ raw: String?) -> [String: String] {
        guard let raw else { return [:] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (key, value) in obj {
            if let str = value as? String {
                out[key] = str
            } else if let num = value as? NSNumber {
                out[key] = num.stringValue
            }
        }
        return out
    }

    public static func encodeHeaders(_ dict: [String: String]) -> String? {
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// 去除敏感鉴权头，仅保留普通请求头（用于远端规则指纹与备份导出脱敏）。
    public static func removingSensitiveHeaders(from raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parsed = parseHeaders(trimmed)
        if parsed.isEmpty {
            // 非 JSON 字符串形态（极少数历史书源）仅在包含敏感关键字时清空
            return isSensitiveKey(trimmed) ? nil : trimmed
        }
        let filtered = parsed.filter { !isSensitiveKey($0.key) }
        return encodeHeaders(filtered)
    }

    /// 合并远端与本地请求头：以远端非敏感头为基础，严格保留本地已有敏感鉴权头（大小写无关覆盖）。
    public static func mergingHeaders(remoteRaw: String?, localRaw: String?) -> String? {
        let localHeaders = parseHeaders(localRaw)
        let localSensitive = localHeaders.filter {
            isSensitiveKey($0.key) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        let remoteTrimmed = remoteRaw?.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteHeaders = parseHeaders(remoteTrimmed)

        if remoteHeaders.isEmpty && localSensitive.isEmpty {
            return (remoteTrimmed?.isEmpty == false) ? remoteTrimmed : nil
        }

        var merged = remoteHeaders
        for (localKey, localVal) in localSensitive {
            let matchingKeys = merged.keys.filter { $0.caseInsensitiveCompare(localKey) == .orderedSame }
            for key in matchingKeys {
                merged.removeValue(forKey: key)
            }
            merged[localKey] = localVal
        }
        return encodeHeaders(merged)
    }
}

/// 书源订阅自动检查周期。
public enum PureReadSourceSyncInterval: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case manual
    case onOpen
    case daily
    case weekly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .manual: return "手动更新"
        case .onOpen: return "每次进入"
        case .daily: return "每天"
        case .weekly: return "每周"
        }
    }

    /// 自动检查最小时间间隔（秒）；`manual` 返回 `nil` 表示不自动触发。
    public var intervalSeconds: TimeInterval? {
        switch self {
        case .manual: return nil
        case .onOpen: return 300
        case .daily: return 86_400
        case .weekly: return 604_800
        }
    }
}

/// 远程订阅移除某条独占书源（孤儿源）时的默认处置策略。
public enum PureReadRemovedSourcePolicy: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case disable
    case keepLocal
    case delete

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .disable: return "自动停用（保留记录）"
        case .keepLocal: return "转为本地独立源"
        case .delete: return "自动删除（在用源豁免）"
        }
    }

    public var shortName: String {
        switch self {
        case .disable: return "自动停用"
        case .keepLocal: return "保留为本地"
        case .delete: return "自动删除"
        }
    }

    public var detailDescription: String {
        switch self {
        case .disable:
            return "远程下线后自动停用并保留在列表中，可随时查看或手动恢复。"
        case .keepLocal:
            return "解除订阅关联后保留为本地独立书源，维持原有启用状态。"
        case .delete:
            return "清理未在用的孤儿书源；书架中正在使用的书源将自动豁免并转为本地保留。"
        }
    }
}

/// 单次订阅同步变更摘要。
public struct PureReadSubscriptionSyncSummary: Codable, Hashable, Sendable {
    public var syncedAt: Date
    public var notModified: Bool
    public var remoteTotalCount: Int
    public var skippedMalformedCount: Int
    public var addedCount: Int
    public var updatedCount: Int
    public var unchangedCount: Int
    public var conflictCount: Int
    public var removedDisabledCount: Int
    public var removedKeptLocalCount: Int
    public var removedDeletedCount: Int
    public var protectedInUseCount: Int

    public init(
        syncedAt: Date = Date(),
        notModified: Bool = false,
        remoteTotalCount: Int = 0,
        skippedMalformedCount: Int = 0,
        addedCount: Int = 0,
        updatedCount: Int = 0,
        unchangedCount: Int = 0,
        conflictCount: Int = 0,
        removedDisabledCount: Int = 0,
        removedKeptLocalCount: Int = 0,
        removedDeletedCount: Int = 0,
        protectedInUseCount: Int = 0
    ) {
        self.syncedAt = syncedAt
        self.notModified = notModified
        self.remoteTotalCount = remoteTotalCount
        self.skippedMalformedCount = skippedMalformedCount
        self.addedCount = addedCount
        self.updatedCount = updatedCount
        self.unchangedCount = unchangedCount
        self.conflictCount = conflictCount
        self.removedDisabledCount = removedDisabledCount
        self.removedKeptLocalCount = removedKeptLocalCount
        self.removedDeletedCount = removedDeletedCount
        self.protectedInUseCount = protectedInUseCount
    }

    public var totalRemovedHandledCount: Int {
        removedDisabledCount + removedKeptLocalCount + removedDeletedCount
    }

    public var hasMeaningfulChanges: Bool {
        addedCount > 0 || updatedCount > 0 || conflictCount > 0 || totalRemovedHandledCount > 0
    }

    public var compactSummaryText: String {
        if notModified {
            return "已是最新（无变更）"
        }
        var parts: [String] = []
        if addedCount > 0 { parts.append("+\(addedCount) 新增") }
        if updatedCount > 0 { parts.append("\(updatedCount) 更新") }
        if conflictCount > 0 { parts.append("\(conflictCount) 冲突") }
        if totalRemovedHandledCount > 0 { parts.append("\(totalRemovedHandledCount) 下线") }
        if protectedInUseCount > 0 { parts.append("\(protectedInUseCount) 在用豁免") }
        if parts.isEmpty {
            return "已是最新（共 \(remoteTotalCount) 条）"
        }
        return parts.joined(separator: " · ")
    }
}

/// 远程书源仓库订阅配置。
public struct PureReadSourceSubscription: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var url: String
    public var enabled: Bool
    public var syncInterval: PureReadSourceSyncInterval
    public var wifiOnly: Bool
    public var autoEnableNewSources: Bool
    public var removedSourcePolicy: PureReadRemovedSourcePolicy
    public var etag: String?
    public var lastModified: String?
    public var lastSyncedAt: Date?
    public var lastError: String?
    public var lastSummary: PureReadSubscriptionSyncSummary?
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        url: String,
        enabled: Bool = true,
        syncInterval: PureReadSourceSyncInterval = .daily,
        wifiOnly: Bool = true,
        autoEnableNewSources: Bool = true,
        removedSourcePolicy: PureReadRemovedSourcePolicy = .disable,
        etag: String? = nil,
        lastModified: String? = nil,
        lastSyncedAt: Date? = nil,
        lastError: String? = nil,
        lastSummary: PureReadSubscriptionSyncSummary? = nil,
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.enabled = enabled
        self.syncInterval = syncInterval
        self.wifiOnly = wifiOnly
        self.autoEnableNewSources = autoEnableNewSources
        self.removedSourcePolicy = removedSourcePolicy
        self.etag = etag
        self.lastModified = lastModified
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
        self.lastSummary = lastSummary
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    public var host: String {
        URL(string: url)?.host?.lowercased() ?? url.lowercased()
    }

    public func isDueForAutoSync(now: Date = Date(), isOnWiFi: Bool) -> Bool {
        guard enabled else { return false }
        guard let interval = syncInterval.intervalSeconds else { return false }
        if wifiOnly && !isOnWiFi { return false }
        guard let lastSyncedAt else { return true }
        return now.timeIntervalSince(lastSyncedAt) >= interval
    }

    /// 根据远程 URL 推导默认可读订阅名称。
    public static func suggestedName(for rawURL: String) -> String {
        guard let parsed = URL(string: rawURL) else { return "书源订阅" }
        let file = parsed.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !file.isEmpty && file != "/" && file.lowercased() != "index" {
            return file
        }
        if let host = parsed.host, !host.isEmpty {
            return host
        }
        return "书源订阅"
    }
}

/// 订阅与书源的多对多成员关系记录。
public struct PureReadSubscriptionMembership: Codable, Hashable, Sendable {
    public var subscriptionID: String
    public var sourceURL: String
    public var remoteRuleHash: String
    public var lastSeenAt: Date

    public init(
        subscriptionID: String,
        sourceURL: String,
        remoteRuleHash: String,
        lastSeenAt: Date = Date()
    ) {
        self.subscriptionID = subscriptionID
        self.sourceURL = sourceURL
        self.remoteRuleHash = remoteRuleHash
        self.lastSeenAt = lastSeenAt
    }
}

/// 书源本地覆盖状态与冲突待决快照。
public struct PureReadSourceLocalState: Identifiable, Codable, Hashable, Sendable {
    public var id: String { sourceURL }
    public var sourceURL: String
    public var isStandaloneLocal: Bool
    public var userEnabled: Bool
    public var customGroupOverride: String?
    public var isWeightLocked: Bool
    public var isRuleLocallyModified: Bool
    public var lastSyncedRuleHash: String?
    public var pendingRemoteSource: PureReadBookSource?
    public var pendingRemoteSubscriptionID: String?
    public var updatedAt: Date

    public init(
        sourceURL: String,
        isStandaloneLocal: Bool = true,
        userEnabled: Bool = true,
        customGroupOverride: String? = nil,
        isWeightLocked: Bool = false,
        isRuleLocallyModified: Bool = false,
        lastSyncedRuleHash: String? = nil,
        pendingRemoteSource: PureReadBookSource? = nil,
        pendingRemoteSubscriptionID: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.sourceURL = sourceURL
        self.isStandaloneLocal = isStandaloneLocal
        self.userEnabled = userEnabled
        self.customGroupOverride = customGroupOverride
        self.isWeightLocked = isWeightLocked
        self.isRuleLocallyModified = isRuleLocallyModified
        self.lastSyncedRuleHash = lastSyncedRuleHash
        self.pendingRemoteSource = pendingRemoteSource
        self.pendingRemoteSubscriptionID = pendingRemoteSubscriptionID
        self.updatedAt = updatedAt
    }

    public var hasPendingConflict: Bool {
        pendingRemoteSource != nil
    }
}

/// 融合主动体检与真实搜索遥测后的综合可用度等级。
public enum PureReadSourceEffectiveHealthGrade: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case healthy
    case slow
    case flaky
    case unhealthy
    case unassessed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .healthy: return "健康"
        case .slow: return "偏慢"
        case .flaky: return "近期波动"
        case .unhealthy: return "不可用"
        case .unassessed: return "未评估"
        }
    }
}

/// 单条书源的综合可用度视图快照（融合主动体检 + 真实搜索遥测）。
public struct PureReadSourceHealthSummary: Hashable, Sendable {
    public var grade: PureReadSourceEffectiveHealthGrade
    public var shortLabel: String
    public var latencyMs: Int?
    public var successRate: Double?
    public var totalSamples: Int
    public var consecutiveFailures: Int
    public var lastCheckedAt: Date?
    public var detailText: String

    public init(
        grade: PureReadSourceEffectiveHealthGrade,
        shortLabel: String,
        latencyMs: Int? = nil,
        successRate: Double? = nil,
        totalSamples: Int = 0,
        consecutiveFailures: Int = 0,
        lastCheckedAt: Date? = nil,
        detailText: String = ""
    ) {
        self.grade = grade
        self.shortLabel = shortLabel
        self.latencyMs = latencyMs
        self.successRate = successRate
        self.totalSamples = totalSamples
        self.consecutiveFailures = consecutiveFailures
        self.lastCheckedAt = lastCheckedAt
        self.detailText = detailText
    }
}

/// 书源归属与冲突变更分类（用于导入/同步预览）。
public enum PureReadSourceImportChangeKind: String, Codable, Hashable, Sendable {
    case added
    case updated
    case conflict
    case unchanged
}
