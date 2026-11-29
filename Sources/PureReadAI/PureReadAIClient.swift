import CryptoKit
import Foundation
import PureReadFoundation
import PureReadStorage

/// AI 伴读预设任务类型。
public enum PureReadAITaskKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case summary = "本章摘要"
    case characters = "人物关系"
    case explain = "段落精解"
    case qa = "自由提问"

    public var id: String { rawValue }
}

/// AI 按功能细粒度模型与思考深度覆盖键（严格对应 5 项独立功能子项）。
public enum PureReadAIFeatureKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case dialogue = "dialogue"
    case recap = "recap"
    case characterCard = "characterCard"
    case selectionExplain = "selectionExplain"
    case askBook = "askBook"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dialogue: return "角色分析"
        case .recap: return "前情提要"
        case .characterCard: return "人物小传"
        case .selectionExplain: return "选句释义"
        case .askBook: return "AI 问书"
        }
    }

    public var subtitle: String {
        switch self {
        case .dialogue: return "自动识别对话说话人与音色特征"
        case .recap: return "仅基于已读正文生成防剧透剧情回顾"
        case .characterCard: return "整理截至当前进度的人物关系与档案"
        case .selectionExplain: return "解释选中文言、典故、人物或背景"
        case .askBook: return "基于已读全书检索进行防剧透多轮问答"
        }
    }
}

/// AI 思考深度枚举。
public enum PureReadAIReasoningEffort: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case unspecified = ""
    case low = "low"
    case medium = "medium"
    case high = "high"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .unspecified: return "不指定"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }
}

/// 单个 AI 功能子项的模型与思考深度覆盖配置。
public struct PureReadAIFeatureOverride: Codable, Hashable, Sendable {
    public var model: String
    /// `nil` = 跟随默认；`""` = 显式不指定；`"low"` / `"medium"` / `"high"` = 覆盖思考深度。
    public var reasoningEffort: String?

    public init(model: String = "", reasoningEffort: String? = nil) {
        self.model = model
        self.reasoningEffort = reasoningEffort
    }

    public var isOverridden: Bool {
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || reasoningEffort != nil
    }
}

/// AI 服务提供方配置（支持全局默认模型/思考深度 + 5 项按功能独立模型/思考深度覆盖）。
public struct PureReadAIProviderConfig: Codable, Hashable, Sendable {
    public var baseURL: String
    public var model: String
    public var fastModel: String
    public var reasoningEffort: String
    public var featureOverrides: [String: PureReadAIFeatureOverride]
    public var temperature: Double
    public var maxContextChars: Int

    public init(
        baseURL: String = "https://api.openai.com/v1",
        model: String = "deepseek-chat",
        fastModel: String = "",
        reasoningEffort: String = "",
        featureOverrides: [String: PureReadAIFeatureOverride] = [:],
        temperature: Double = 0.4,
        maxContextChars: Int = 6000
    ) {
        self.baseURL = baseURL
        self.model = model
        self.fastModel = fastModel
        self.reasoningEffort = reasoningEffort
        self.featureOverrides = featureOverrides
        self.temperature = temperature
        self.maxContextChars = maxContextChars
    }

    private enum CodingKeys: String, CodingKey {
        case baseURL, model, fastModel, reasoningEffort, featureOverrides, temperature, maxContextChars
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = (try? c.decodeIfPresent(String.self, forKey: .baseURL)) ?? "https://api.openai.com/v1"
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? "deepseek-chat"
        fastModel = (try? c.decodeIfPresent(String.self, forKey: .fastModel)) ?? ""
        reasoningEffort = (try? c.decodeIfPresent(String.self, forKey: .reasoningEffort)) ?? ""
        featureOverrides = (try? c.decodeIfPresent([String: PureReadAIFeatureOverride].self, forKey: .featureOverrides)) ?? [:]
        temperature = (try? c.decodeIfPresent(Double.self, forKey: .temperature)) ?? 0.4
        maxContextChars = (try? c.decodeIfPresent(Int.self, forKey: .maxContextChars)) ?? 6000
    }

    public var resolvedFastModel: String {
        let trimmed = fastModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? model : trimmed
    }

    public func override(for feature: PureReadAIFeatureKind) -> PureReadAIFeatureOverride {
        featureOverrides[feature.rawValue] ?? PureReadAIFeatureOverride()
    }

    public func resolvedModel(for feature: PureReadAIFeatureKind) -> String {
        let custom = override(for: feature).model.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? model : custom
    }

    public func resolvedEffort(for feature: PureReadAIFeatureKind) -> String {
        if let custom = override(for: feature).reasoningEffort {
            return custom
        }
        return reasoningEffort
    }

    public func summaryLabel(for feature: PureReadAIFeatureKind) -> String {
        let ov = override(for: feature)
        guard ov.isOverridden else { return "跟随默认" }
        var parts: [String] = []
        let m = ov.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !m.isEmpty { parts.append(m) }
        if let e = ov.reasoningEffort {
            let eff = PureReadAIReasoningEffort(rawValue: e) ?? .unspecified
            parts.append(eff.displayName)
        }
        return parts.isEmpty ? "跟随默认" : parts.joined(separator: " · ")
    }
}

/// 单条 AI 对话消息（可携带联网考据来源角标）。
public struct PureReadAIMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let role: String
    public var content: String
    public var citations: [PureReadWebCitation]
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        role: String,
        content: String,
        citations: [PureReadWebCitation] = [],
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.citations = citations
        self.timestamp = timestamp
    }
}

/// 单次 AI 用量账本记录。
public struct PureReadAIUsageRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let model: String
    public let taskKind: String
    public let promptTokens: Int
    public let completionTokens: Int
    public let latencyMs: Int
    public let succeeded: Bool
    public let cachedTokens: Int
    public let bookUrl: String?
    public let bookTitle: String?

    public var totalTokens: Int { promptTokens + completionTokens }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        model: String,
        taskKind: String,
        promptTokens: Int,
        completionTokens: Int,
        latencyMs: Int,
        succeeded: Bool,
        cachedTokens: Int = 0,
        bookUrl: String? = nil,
        bookTitle: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.model = model
        self.taskKind = taskKind
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.latencyMs = max(0, latencyMs)
        self.succeeded = succeeded
        self.cachedTokens = max(0, cachedTokens)
        self.bookUrl = bookUrl
        self.bookTitle = bookTitle
    }

    private enum CodingKeys: String, CodingKey {
        case id, timestamp, model, taskKind, promptTokens, completionTokens, latencyMs, succeeded
        case cachedTokens, bookUrl, bookTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        timestamp = try c.decode(Date.self, forKey: .timestamp)
        model = try c.decode(String.self, forKey: .model)
        taskKind = try c.decode(String.self, forKey: .taskKind)
        promptTokens = max(0, try c.decode(Int.self, forKey: .promptTokens))
        completionTokens = max(0, try c.decode(Int.self, forKey: .completionTokens))
        latencyMs = max(0, try c.decode(Int.self, forKey: .latencyMs))
        succeeded = try c.decode(Bool.self, forKey: .succeeded)
        cachedTokens = max(0, (try c.decodeIfPresent(Int.self, forKey: .cachedTokens)) ?? 0)
        bookUrl = try c.decodeIfPresent(String.self, forKey: .bookUrl)
        bookTitle = try c.decodeIfPresent(String.self, forKey: .bookTitle)
    }
}

/// AI 用量汇总。
public struct PureReadAIUsageSummary: Sendable, Hashable {
    public let totalRequests: Int
    public let succeededRequests: Int
    public let totalPromptTokens: Int
    public let totalCompletionTokens: Int
    public let averageLatencyMs: Int

    public var totalTokens: Int { totalPromptTokens + totalCompletionTokens }
}

public enum PureReadAIError: Error, LocalizedError, Sendable {
    case missingAPIKey
    case invalidEndpoint
    case httpError(Int, String)
    case invalidResponse
    case budgetExceeded(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "请先在「我的 → AI」填写 API Key"
        case .invalidEndpoint: return "AI 接口地址无效，请检查是否填写完整"
        case .httpError(let code, let msg):
            switch code {
            case 401: return "API Key 无效或已过期（HTTP 401），请检查密钥配置"
            case 402: return "账户余额不足（HTTP 402），请检查服务商额度"
            case 404: return "接口路径或模型名称不存在（HTTP 404）：\(msg)"
            case 429: return "请求过于频繁或额度已满（HTTP 429），请稍后再试"
            default: return "AI 服务响应异常（HTTP \(code)）：\(msg)"
            }
        case .invalidResponse: return "AI 返回内容格式异常，请稍后重试"
        case .budgetExceeded(let reason): return reason
        }
    }
}

/// AI 3.5 伴读核心服务：
/// - 支持真 SSE 流式打字机输出（`streamRequest`）与非流式结构化输出（`sendRawMessages`）；
/// - 注入本地 FTS5 防剧透前文记忆片段与可选现实世界联网考据来源；
/// - 持久化随读人物/剧情 Wiki（供人物卡片联动与后台断点分析共享）；
/// - Keychain 隔离存储 API Key 与持久化 Token 用量账本。
public actor PureReadAIService {
    private struct CachedQuickExplainEntry: Codable, Sendable {
        var result: PureReadQuickExplainResult
        var updatedAt: Date
    }

    private let kvStore: PureReadKeyValueEngine
    private let session: URLSession
    private let namespace = "ai_companion"
    private let wikiNamespace = "ai_book_wiki"
    private let chatSessionsNamespace = "ai_chat_sessions"
    private let explainCacheNamespace = "ai_explain_cache"
    private let maxChatSessionsPerBook = 30
    private let maxMessagesPerChatSession = 60
    private let maxExplainCacheEntriesPerBook = 60
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    internal let usageLedger: PureReadAIUsageLedgerStore

    public init(kvStore: PureReadKeyValueEngine, session: URLSession = .shared) {
        self.kvStore = kvStore
        self.session = session
        self.usageLedger = PureReadAIUsageLedgerStore(
            kvStore: kvStore,
            legacyNamespace: "ai_companion",
            legacyKey: "usage_ledger"
        )
    }

    // MARK: - 规范书籍主键（跨换源/跨设备统一标识）

    /// 计算规范书籍主键：书名非空时对 `name + "\0" + author` 做标准化 SHA256；书名为空时回退至 `fallbackBookUrl`。
    public nonisolated static func canonicalBookKey(
        bookName: String,
        author: String,
        fallbackBookUrl: String
    ) -> String {
        PureReadBookWiki.canonicalBookKey(
            bookName: bookName,
            author: author,
            fallbackBookUrl: fallbackBookUrl
        )
    }

    private nonisolated static func legacyBookUrlKey(_ bookUrl: String) -> String {
        let cleaned = bookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256.hash(data: Data(cleaned.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func legacyCandidateKeys(for bookUrl: String, excluding targetKey: String) -> [String] {
        let trimmedUrl = bookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return [] }
        let rawCandidates = [
            Self.legacyBookUrlKey(trimmedUrl),
            wikiKey(for: trimmedUrl),
            trimmedUrl
        ]
        var seen = Set<String>([targetKey, ""])
        var result: [String] = []
        for candidate in rawCandidates where seen.insert(candidate).inserted {
            result.append(candidate)
        }
        return result
    }

    // MARK: - 配置与密钥

    public func loadConfig() async -> PureReadAIProviderConfig {
        guard let data = try? await kvStore.readValue(forKey: "config", namespace: namespace),
              let cfg = try? decoder.decode(PureReadAIProviderConfig.self, from: data) else {
            return PureReadAIProviderConfig()
        }
        return cfg
    }

    public func saveConfig(_ config: PureReadAIProviderConfig) async throws {
        let data = try encoder.encode(config)
        try await kvStore.writeValue(data, forKey: "config", namespace: namespace)
    }

    public func loadAPIKey() async -> String {
        PureReadKeychainStore.shared.loadSecret(namespace: namespace, account: "api_key") ?? ""
    }

    public func saveAPIKey(_ key: String) async throws {
        PureReadKeychainStore.shared.saveSecret(key, namespace: namespace, account: "api_key")
    }

    // MARK: - 书籍随读 Wiki 持久化

    public func loadWiki(bookUrl: String) async -> PureReadBookWiki {
        let key = wikiKey(for: bookUrl)
        guard let data = try? await kvStore.readValue(forKey: key, namespace: wikiNamespace),
              var wiki = try? decoder.decode(PureReadBookWiki.self, from: data) else {
            return PureReadBookWiki(bookUrl: bookUrl)
        }
        wiki.normalizeAllCharacterRelations()
        return wiki
    }

    public func saveWiki(_ wiki: PureReadBookWiki) async {
        var copy = wiki
        copy.normalizeAllCharacterRelations()
        copy.updatedAt = Date()
        if let data = try? encoder.encode(copy) {
            try? await kvStore.writeValue(data, forKey: wikiKey(for: wiki.bookUrl), namespace: wikiNamespace)
        }
    }

    private func wikiKey(for bookUrl: String) -> String {
        SHA256.hash(data: Data(bookUrl.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 多会话对话持久化（SQLite KV + 旧 bookUrl 透明迁移）

    /// 读取书籍的多轮对话会话列表：优先按规范主键读取；若为空则自动回退读取旧 `bookUrl` 键并透明迁移落盘。
    public func loadChatSessions(
        bookName: String,
        author: String,
        bookUrl: String
    ) async -> [PureReadAIChatSession] {
        let canonicalKey = Self.canonicalBookKey(bookName: bookName, author: author, fallbackBookUrl: bookUrl)
        if let data = try? await kvStore.readValue(forKey: canonicalKey, namespace: chatSessionsNamespace),
           let decoded = try? decoder.decode([PureReadAIChatSession].self, from: data),
           !decoded.isEmpty {
            return normalizeChatSessions(decoded, canonicalKey: canonicalKey)
        }

        for legacyKey in legacyCandidateKeys(for: bookUrl, excluding: canonicalKey) {
            if let data = try? await kvStore.readValue(forKey: legacyKey, namespace: chatSessionsNamespace),
               let decoded = try? decoder.decode([PureReadAIChatSession].self, from: data),
               !decoded.isEmpty {
                let migrated = normalizeChatSessions(decoded, canonicalKey: canonicalKey)
                if let encoded = try? encoder.encode(migrated) {
                    try? await kvStore.writeValue(encoded, forKey: canonicalKey, namespace: chatSessionsNamespace)
                    try? await kvStore.writeValue(nil, forKey: legacyKey, namespace: chatSessionsNamespace)
                }
                return migrated
            }
        }
        return []
    }

    /// 持久化书籍对话会话列表（按更新时间倒序最多保留最新 30 个会话，每个会话最多保留最新 60 条消息）。
    public func saveChatSessions(
        _ sessions: [PureReadAIChatSession],
        bookName: String,
        author: String,
        bookUrl: String
    ) async throws {
        let canonicalKey = Self.canonicalBookKey(bookName: bookName, author: author, fallbackBookUrl: bookUrl)
        let normalized = normalizeChatSessions(sessions, canonicalKey: canonicalKey)
        let data = try encoder.encode(normalized)
        try await kvStore.writeValue(data, forKey: canonicalKey, namespace: chatSessionsNamespace)

        // 清理可能残留的旧 bookUrl 键，防止删除全部会话后旧记录重新浮现。
        for legacyKey in legacyCandidateKeys(for: bookUrl, excluding: canonicalKey) {
            try? await kvStore.writeValue(nil, forKey: legacyKey, namespace: chatSessionsNamespace)
        }
    }

    /// 删除指定 ID 的对话会话。
    public func deleteChatSession(
        id: UUID,
        bookName: String,
        author: String,
        bookUrl: String
    ) async throws {
        var existing = await loadChatSessions(bookName: bookName, author: author, bookUrl: bookUrl)
        existing.removeAll { $0.id == id }
        try await saveChatSessions(existing, bookName: bookName, author: author, bookUrl: bookUrl)
    }

    /// 换源或变更 bookUrl 时，将旧键下的多会话记录与选句释义缓存合并迁移至规范主键。
    public func migrateChatAndExplainCache(
        fromBookUrl: String,
        toBookUrl: String,
        bookName: String,
        author: String
    ) async {
        let targetKey = Self.canonicalBookKey(bookName: bookName, author: author, fallbackBookUrl: toBookUrl)
        var sourceKeys = legacyCandidateKeys(for: fromBookUrl, excluding: targetKey)
        for extra in legacyCandidateKeys(for: toBookUrl, excluding: targetKey) where !sourceKeys.contains(extra) {
            sourceKeys.append(extra)
        }
        guard !sourceKeys.isEmpty else { return }

        // 1. 迁移多会话记录
        var mergedSessionsByID: [UUID: PureReadAIChatSession] = [:]
        if let targetData = try? await kvStore.readValue(forKey: targetKey, namespace: chatSessionsNamespace),
           let targetDecoded = try? decoder.decode([PureReadAIChatSession].self, from: targetData) {
            for session in targetDecoded {
                mergedSessionsByID[session.id] = session
            }
        }
        var didMigrateSessions = false
        for srcKey in sourceKeys {
            guard let srcData = try? await kvStore.readValue(forKey: srcKey, namespace: chatSessionsNamespace),
                  let srcDecoded = try? decoder.decode([PureReadAIChatSession].self, from: srcData),
                  !srcDecoded.isEmpty else {
                continue
            }
            didMigrateSessions = true
            for session in srcDecoded {
                if let existing = mergedSessionsByID[session.id] {
                    if session.updatedAt > existing.updatedAt || session.messages.count > existing.messages.count {
                        mergedSessionsByID[session.id] = session
                    }
                } else {
                    mergedSessionsByID[session.id] = session
                }
            }
            try? await kvStore.writeValue(nil, forKey: srcKey, namespace: chatSessionsNamespace)
        }
        if didMigrateSessions {
            let normalized = normalizeChatSessions(Array(mergedSessionsByID.values), canonicalKey: targetKey)
            if let encoded = try? encoder.encode(normalized) {
                try? await kvStore.writeValue(encoded, forKey: targetKey, namespace: chatSessionsNamespace)
            }
        }

        // 2. 迁移选句释义缓存
        var mergedExplain: [String: CachedQuickExplainEntry] = [:]
        if let targetData = try? await kvStore.readValue(forKey: targetKey, namespace: explainCacheNamespace),
           let targetDecoded = try? decoder.decode([String: CachedQuickExplainEntry].self, from: targetData) {
            mergedExplain = targetDecoded
        }
        var didMigrateExplain = false
        for srcKey in sourceKeys {
            guard let srcData = try? await kvStore.readValue(forKey: srcKey, namespace: explainCacheNamespace),
                  let srcDecoded = try? decoder.decode([String: CachedQuickExplainEntry].self, from: srcData),
                  !srcDecoded.isEmpty else {
                continue
            }
            didMigrateExplain = true
            for (entryKey, entry) in srcDecoded {
                if let existing = mergedExplain[entryKey] {
                    if entry.updatedAt > existing.updatedAt {
                        mergedExplain[entryKey] = entry
                    }
                } else {
                    mergedExplain[entryKey] = entry
                }
            }
            try? await kvStore.writeValue(nil, forKey: srcKey, namespace: explainCacheNamespace)
        }
        if didMigrateExplain {
            let capped = capExplainCache(mergedExplain)
            if let encoded = try? encoder.encode(capped) {
                try? await kvStore.writeValue(encoded, forKey: targetKey, namespace: explainCacheNamespace)
            }
        }
    }

    private func normalizeChatSessions(
        _ sessions: [PureReadAIChatSession],
        canonicalKey: String
    ) -> [PureReadAIChatSession] {
        var dedupByID: [UUID: PureReadAIChatSession] = [:]
        for session in sessions {
            if let existing = dedupByID[session.id] {
                if session.updatedAt >= existing.updatedAt {
                    dedupByID[session.id] = session
                }
            } else {
                dedupByID[session.id] = session
            }
        }
        let sorted = dedupByID.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return Array(sorted.prefix(maxChatSessionsPerBook)).map { session in
            var copy = session
            copy.bookKey = canonicalKey
            if copy.messages.count > maxMessagesPerChatSession {
                let ordered = copy.messages.sorted { $0.createdAt < $1.createdAt }
                copy.messages = Array(ordered.suffix(maxMessagesPerChatSession))
            }
            return copy
        }
    }

    private func capExplainCache(_ entries: [String: CachedQuickExplainEntry]) -> [String: CachedQuickExplainEntry] {
        guard entries.count > maxExplainCacheEntriesPerBook else { return entries }
        let kept = entries.sorted { lhs, rhs in
            if lhs.value.updatedAt != rhs.value.updatedAt {
                return lhs.value.updatedAt > rhs.value.updatedAt
            }
            return lhs.key < rhs.key
        }.prefix(maxExplainCacheEntriesPerBook)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    // MARK: - 用量账本（Indexed SQLite 持久化 + 自动迁移旧 KV）

    public func loadUsageRecords(limit: Int = 500) async -> [PureReadAIUsageRecord] {
        (try? await usageLedger.loadRecords(limit: limit)) ?? []
    }

    public func recordUsage(_ record: PureReadAIUsageRecord) async {
        try? await usageLedger.insert(record)
    }

    public func clearUsageRecords() async {
        try? await usageLedger.clear()
        try? await kvStore.writeValue(nil, forKey: "usage_ledger", namespace: namespace)
    }

    public nonisolated static func summarize(records: [PureReadAIUsageRecord]) -> PureReadAIUsageSummary {
        let total = records.count
        let ok = records.filter(\.succeeded).count
        let prompt = records.reduce(0) { $0 + $1.promptTokens }
        let completion = records.reduce(0) { $0 + $1.completionTokens }
        let avgLatency = total > 0 ? records.reduce(0) { $0 + $1.latencyMs } / total : 0
        return PureReadAIUsageSummary(
            totalRequests: total,
            succeededRequests: ok,
            totalPromptTokens: prompt,
            totalCompletionTokens: completion,
            averageLatencyMs: avgLatency
        )
    }

    // MARK: - 防剧透提示词构建（融合本地 FTS5 RAG + 可选现实联网考据）

    public nonisolated static func buildPrompt(
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        chapterText: String,
        task: PureReadAITaskKind,
        userQuestion: String? = nil,
        ragSnippets: [String] = [],
        webCitations: [PureReadWebCitation] = [],
        maxChars: Int = 6000
    ) -> (system: String, user: String) {
        var system = """
        你是纯阅（PureRead）内置的中文阅读伴读助手。
        严格遵守防剧透原则：读者当前仅读到《\(bookTitle)》第 \(chapterIndex + 1) 章「\(chapterTitle)」，绝对不要透露或暗示任何后续章节的小说剧情。
        回答简洁克制、重点突出、避免冗长铺垫，使用中文输出。
        """
        if !webCitations.isEmpty {
            system += "\n已附带现实世界百科考据资料，仅用于解释真实历史/地理/典故/术语背景，严禁据此泄露原小说后续虚构情节。"
        }

        let excerpt = String(chapterText.prefix(max(500, maxChars)))
        let instruction: String
        switch task {
        case .summary:
            instruction = "请用 3~4 条极简要点提炼本章核心推进与伏笔（严格不剧透后续）。"
        case .characters:
            instruction = "请梳理本章出场的主要人物、身份立场及关系变化。"
        case .explain:
            instruction = "请结合当前语境简明解释选段中的人名、典故、术语或潜台词（控制在 150 字以内）：\(userQuestion ?? "")"
        case .qa:
            instruction = userQuestion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? userQuestion!
                : "请点评本章的叙事亮点与关键转折。"
        }

        var parts: [String] = [
            "【当前章节】\(chapterTitle)",
            "【正文节选】\n\(excerpt)"
        ]
        if !ragSnippets.isEmpty {
            parts.append("【前文已读检索证据（防剧透锁定至第 \(chapterIndex + 1) 章）】\n" + ragSnippets.joined(separator: "\n---\n"))
        }
        if !webCitations.isEmpty {
            let webBlock = webCitations.enumerated().map { idx, c in
                "[\(idx + 1)] \(c.title)：\(c.snippet)"
            }.joined(separator: "\n")
            parts.append("【现实百科考据参考】\n\(webBlock)")
        }
        parts.append("【任务要求】\n\(instruction)")
        return (system, parts.joined(separator: "\n\n"))
    }

    /// 检查本地设置的每日/每月/单批 Token 预算上限（后台任务额外受停跑阈值约束）。
    private func enforceTokenBudgetIfNeeded(isBackground: Bool = false, estimatedBatchTokens: Int = 0) async throws {
        let dailyLimit = UserDefaults.standard.integer(forKey: "pureread.aiDailyTokenLimit")
        let monthlyLimit = UserDefaults.standard.integer(forKey: "pureread.aiMonthlyTokenLimit")
        let batchLimit = UserDefaults.standard.integer(forKey: "pureread.aiBatchTokenLimit")
        let bgPercentRaw = UserDefaults.standard.integer(forKey: "pureread.aiBgStopPercent")
        let bgStopRatio = Double(bgPercentRaw > 0 ? min(100, bgPercentRaw) : 80) / 100.0

        if isBackground && batchLimit > 0 && estimatedBatchTokens > batchLimit {
            throw PureReadAIError.budgetExceeded("单次批量请求估算用量（\(estimatedBatchTokens)）超出单批限额（\(batchLimit)），可在「AI → 用量统计」中调整。")
        }
        guard dailyLimit > 0 || monthlyLimit > 0 else { return }
        let totals = (try? await usageLedger.todayAndMonthTokens(now: Date())) ?? (today: 0, month: 0)
        if dailyLimit > 0 {
            let todayTotal = totals.today
            let effectiveDaily = isBackground ? Int(Double(dailyLimit) * bgStopRatio) : dailyLimit
            if todayTotal >= effectiveDaily {
                let label = isBackground ? "今日后台分析限额" : "今日 AI 用量上限"
                throw PureReadAIError.budgetExceeded("已达到\(label)（\(todayTotal)/\(effectiveDaily)），可在「AI → 用量统计」中调整。")
            }
        }
        if monthlyLimit > 0 {
            let monthTotal = totals.month
            let effectiveMonthly = isBackground ? Int(Double(monthlyLimit) * bgStopRatio) : monthlyLimit
            if monthTotal >= effectiveMonthly {
                let label = isBackground ? "本月后台分析限额" : "本月 AI 用量上限"
                throw PureReadAIError.budgetExceeded("已达到\(label)（\(monthTotal)/\(effectiveMonthly)），可在「AI → 用量统计」中调整。")
            }
        }
    }

    // MARK: - 真 SSE 流式输出（首字秒现 + 随时取消 + 多轮上下文 + reasoning_content 兼容）

    public func streamRequest(
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        chapterText: String,
        task: PureReadAITaskKind,
        userQuestion: String? = nil,
        ragSnippets: [String] = [],
        webCitations: [PureReadWebCitation] = [],
        history: [PureReadAIMessage] = [],
        useFastModel: Bool = false,
        feature: PureReadAIFeatureKind? = nil,
        bookUrl: String? = nil
    ) async throws -> AsyncThrowingStream<String, Error> {
        let cfg = await loadConfig()
        let key = await loadAPIKey()
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }
        try await enforceTokenBudgetIfNeeded(isBackground: false)

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let resolvedFeature: PureReadAIFeatureKind = feature ?? {
            switch task {
            case .summary: return .recap
            case .characters: return .characterCard
            case .explain: return .selectionExplain
            case .qa: return .askBook
            }
        }()
        let hasExplicitOverride = !(cfg.featureOverrides[resolvedFeature.rawValue]?.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let activeModel: String
        if hasExplicitOverride {
            activeModel = cfg.resolvedModel(for: resolvedFeature)
        } else {
            activeModel = useFastModel ? cfg.resolvedFastModel : cfg.resolvedModel(for: resolvedFeature)
        }
        let effort = cfg.resolvedEffort(for: resolvedFeature).trimmingCharacters(in: .whitespacesAndNewlines)
        let prompts = Self.buildPrompt(
            bookTitle: bookTitle,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            chapterText: chapterText,
            task: task,
            userQuestion: userQuestion,
            ragSnippets: ragSnippets,
            webCitations: webCitations,
            maxChars: cfg.maxContextChars
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        var apiMessages: [[String: String]] = [
            ["role": "system", "content": prompts.system]
        ]
        for msg in history.suffix(8) {
            let clean = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, msg.role == "user" || msg.role == "assistant" else { continue }
            apiMessages.append(["role": msg.role, "content": String(clean.prefix(1200))])
        }
        apiMessages.append(["role": "user", "content": prompts.user])

        var payload: [String: Any] = [
            "model": activeModel,
            "temperature": cfg.temperature,
            "stream": true,
            "stream_options": ["include_usage": true],
            "messages": apiMessages
        ]
        if !effort.isEmpty {
            payload["reasoning_effort"] = effort
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let start = Date()
        let session = self.session
        let taskLabel = task.rawValue
        let promptEst = max(1, (prompts.system.count + prompts.user.count) / 2)
        let normalizedBookUrl = Self.normalizedOptionalText(bookUrl)
        let normalizedBookTitle = Self.normalizedOptionalText(bookTitle)

        return AsyncThrowingStream<String, Error> { continuation in
            let runner = Task {
                var emittedChars = 0
                var inReasoningBlock = false
                var reportedPromptTokens: Int?
                var reportedCompletionTokens: Int?
                var reportedCachedTokens = 0
                do {
                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw PureReadAIError.invalidResponse
                    }
                    guard (200...299).contains(http.statusCode) else {
                        var errBuf = Data()
                        for try await b in bytes {
                            errBuf.append(b)
                            if errBuf.count > 2048 { break }
                        }
                        let msg = Self.extractErrorMessage(from: errBuf) ?? "请求失败"
                        await self.recordUsage(PureReadAIUsageRecord(
                            model: activeModel,
                            taskKind: taskLabel,
                            promptTokens: 0,
                            completionTokens: 0,
                            latencyMs: Int(Date().timeIntervalSince(start) * 1000),
                            succeeded: false,
                            cachedTokens: 0,
                            bookUrl: normalizedBookUrl,
                            bookTitle: normalizedBookTitle
                        ))
                        throw PureReadAIError.httpError(http.statusCode, msg)
                    }

                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        if trimmed == "data: [DONE]" || trimmed == "[DONE]" { break }
                        if let sseUsage = Self.extractSSEUsage(from: trimmed) {
                            if let p = sseUsage.promptTokens { reportedPromptTokens = p }
                            if let c = sseUsage.completionTokens { reportedCompletionTokens = c }
                            if sseUsage.cachedTokens > 0 { reportedCachedTokens = sseUsage.cachedTokens }
                        }
                        let parts = Self.extractSSEDeltaParts(from: trimmed)
                        if let reasoning = parts.reasoning, !reasoning.isEmpty {
                            if !inReasoningBlock {
                                inReasoningBlock = true
                                continuation.yield("<think>")
                            }
                            emittedChars += reasoning.count
                            continuation.yield(reasoning)
                        }
                        if let content = parts.content, !content.isEmpty {
                            if inReasoningBlock {
                                inReasoningBlock = false
                                continuation.yield("</think>")
                            }
                            emittedChars += content.count
                            continuation.yield(content)
                        }
                    }
                    if inReasoningBlock {
                        continuation.yield("</think>")
                    }

                    await self.recordUsage(PureReadAIUsageRecord(
                        model: activeModel,
                        taskKind: taskLabel,
                        promptTokens: reportedPromptTokens ?? promptEst,
                        completionTokens: reportedCompletionTokens ?? max(1, emittedChars / 2),
                        latencyMs: Int(Date().timeIntervalSince(start) * 1000),
                        succeeded: true,
                        cachedTokens: reportedCachedTokens,
                        bookUrl: normalizedBookUrl,
                        bookTitle: normalizedBookTitle
                    ))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                runner.cancel()
            }
        }
    }

    public nonisolated static func extractSSEDeltaParts(from line: String) -> (reasoning: String?, content: String?) {
        let jsonStr = line.hasPrefix("data:") ? String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) : line
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else { return (nil, nil) }
        if let delta = first["delta"] as? [String: Any] {
            let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
            let content = delta["content"] as? String
            return (reasoning, content)
        }
        if let message = first["message"] as? [String: Any] {
            let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String)
            let content = message["content"] as? String
            return (reasoning, content)
        }
        return (nil, nil)
    }

    public nonisolated static func extractSSEDelta(from line: String) -> String? {
        let parts = extractSSEDeltaParts(from: line)
        if let content = parts.content, !content.isEmpty { return content }
        if let reasoning = parts.reasoning, !reasoning.isEmpty { return reasoning }
        return nil
    }

    /// 解析 SSE 行中的 `usage` 字段（兼容 OpenAI `prompt_tokens_details.cached_tokens` 与 DeepSeek `prompt_cache_hit_tokens`）。
    public nonisolated static func extractSSEUsage(
        from line: String
    ) -> (promptTokens: Int?, completionTokens: Int?, cachedTokens: Int)? {
        let jsonStr = line.hasPrefix("data:") ? String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) : line
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = obj["usage"] as? [String: Any] else {
            return nil
        }
        let prompt = intValue(usage["prompt_tokens"])
        let completion = intValue(usage["completion_tokens"])
        let cached = parseCachedTokens(from: usage)
        guard prompt != nil || completion != nil || cached > 0 else { return nil }
        return (prompt, completion, cached)
    }

    /// 解析 Prompt Cache 命中 token 数：
    /// - OpenAI / 兼容网关：`usage.prompt_tokens_details.cached_tokens`
    /// - DeepSeek：`usage.prompt_cache_hit_tokens`
    /// - 其它兼容字段：`usage.cache_read_input_tokens` / `usage.cached_tokens`
    public nonisolated static func parseCachedTokens(from usage: [String: Any]?) -> Int {
        guard let usage else { return 0 }
        if let details = usage["prompt_tokens_details"] as? [String: Any],
           let cached = intValue(details["cached_tokens"]) {
            return max(0, cached)
        }
        if let cached = intValue(usage["prompt_cache_hit_tokens"]) {
            return max(0, cached)
        }
        if let cached = intValue(usage["cache_read_input_tokens"]) {
            return max(0, cached)
        }
        if let cached = intValue(usage["cached_tokens"]) {
            return max(0, cached)
        }
        return 0
    }

    private nonisolated static func intValue(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int { return intVal }
        if let num = raw as? NSNumber, !(raw is Bool) { return num.intValue }
        return nil
    }

    private nonisolated static func normalizedOptionalText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - 非流式结构化请求（供后台全书 Map-Reduce 增量分析使用）

    public func sendRequest(
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        chapterText: String,
        task: PureReadAITaskKind,
        userQuestion: String? = nil,
        bookUrl: String? = nil
    ) async throws -> String {
        let prompts = Self.buildPrompt(
            bookTitle: bookTitle,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            chapterText: chapterText,
            task: task,
            userQuestion: userQuestion
        )
        return try await sendRawMessages(
            system: prompts.system,
            user: prompts.user,
            taskKind: task.rawValue,
            useFastModel: false,
            bookUrl: bookUrl,
            bookTitle: bookTitle
        )
    }

    public func sendRawMessages(
        system: String,
        user: String,
        taskKind: String,
        useFastModel: Bool = true,
        feature: PureReadAIFeatureKind? = nil,
        isBackground: Bool = false,
        temperature: Double? = nil,
        bookUrl: String? = nil,
        bookTitle: String? = nil
    ) async throws -> String {
        let cfg = await loadConfig()
        let key = await loadAPIKey()
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }
        let estTokens = max(1, (system.count + user.count) / 2)
        try await enforceTokenBudgetIfNeeded(isBackground: isBackground, estimatedBatchTokens: estTokens)

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let activeModel: String
        let effort: String
        if let feature {
            activeModel = cfg.resolvedModel(for: feature)
            effort = cfg.resolvedEffort(for: feature).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            activeModel = useFastModel ? cfg.resolvedFastModel : cfg.model
            effort = cfg.reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "model": activeModel,
            "temperature": temperature ?? 0.2,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        if !effort.isEmpty {
            payload["reasoning_effort"] = effort
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let normalizedBookUrl = Self.normalizedOptionalText(bookUrl)
        let normalizedBookTitle = Self.normalizedOptionalText(bookTitle)
        let start = Date()
        let (data, response) = try await session.data(for: req)
        let latencyMs = Int(Date().timeIntervalSince(start) * 1000)
        guard let http = response as? HTTPURLResponse else {
            throw PureReadAIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errMsg = Self.extractErrorMessage(from: data) ?? "请求失败"
            await recordUsage(PureReadAIUsageRecord(
                model: activeModel,
                taskKind: taskKind,
                promptTokens: 0,
                completionTokens: 0,
                latencyMs: latencyMs,
                succeeded: false,
                cachedTokens: 0,
                bookUrl: normalizedBookUrl,
                bookTitle: normalizedBookTitle
            ))
            throw PureReadAIError.httpError(http.statusCode, errMsg)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw PureReadAIError.invalidResponse
        }
        let usage = obj["usage"] as? [String: Any]
        let promptTokens = Self.intValue(usage?["prompt_tokens"]) ?? max(1, user.count / 2)
        let completionTokens = Self.intValue(usage?["completion_tokens"]) ?? max(1, content.count / 2)
        let cachedTokens = Self.parseCachedTokens(from: usage)
        await recordUsage(PureReadAIUsageRecord(
            model: activeModel,
            taskKind: taskKind,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            latencyMs: latencyMs,
            succeeded: true,
            cachedTokens: cachedTokens,
            bookUrl: normalizedBookUrl,
            bookTitle: normalizedBookTitle
        ))
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 拉取远端可用模型列表（GET /models）

    public func fetchAvailableModels(baseURL: String, apiKey: String) async throws -> [String] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw PureReadAIError.missingAPIKey }
        let url = try resolveModelsURL(baseURL: baseURL)

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw PureReadAIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractErrorMessage(from: data) ?? "拉取模型列表失败"
            throw PureReadAIError.httpError(http.statusCode, msg)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["data"] as? [[String: Any]] else {
            throw PureReadAIError.invalidResponse
        }
        let excludedFragments = [
            "embedding", "whisper", "tts", "dall-e", "moderation",
            "rerank", "bge-", "text-similarity", "davinci-002", "babbage-002"
        ]
        var seen = Set<String>()
        var ids: [String] = []
        for item in items {
            guard let id = item["id"] as? String else { continue }
            let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            let lower = clean.lowercased()
            if excludedFragments.contains(where: { lower.contains($0) }) { continue }
            ids.append(clean)
        }
        return ids.sorted()
    }

    // MARK: - 连接探活测试

    public func testConnection(
        baseURL: String,
        apiKey: String,
        model: String,
        reasoningEffort: String = ""
    ) async throws -> Int {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw PureReadAIError.missingAPIKey }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { throw PureReadAIError.httpError(400, "请先填写模型名称") }
        let url = try resolveCompletionsURL(baseURL: baseURL)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "model": cleanModel,
            "max_tokens": 8,
            "temperature": 0,
            "messages": [
                ["role": "user", "content": "回复 ok"]
            ]
        ]
        let cleanEffort = reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanEffort.isEmpty {
            payload["reasoning_effort"] = cleanEffort
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let start = Date()
        let (data, response) = try await session.data(for: req)
        let latencyMs = Int(Date().timeIntervalSince(start) * 1000)
        guard let http = response as? HTTPURLResponse else {
            throw PureReadAIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractErrorMessage(from: data) ?? "连接测试失败"
            await recordUsage(PureReadAIUsageRecord(
                model: cleanModel,
                taskKind: "连接测试",
                promptTokens: 0,
                completionTokens: 0,
                latencyMs: latencyMs,
                succeeded: false
            ))
            throw PureReadAIError.httpError(http.statusCode, msg)
        }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let usage = obj?["usage"] as? [String: Any]
        let promptTokens = Self.intValue(usage?["prompt_tokens"]) ?? 4
        let completionTokens = Self.intValue(usage?["completion_tokens"]) ?? 2
        let cachedTokens = Self.parseCachedTokens(from: usage)
        await recordUsage(PureReadAIUsageRecord(
            model: cleanModel,
            taskKind: "连接测试",
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            latencyMs: latencyMs,
            succeeded: true,
            cachedTokens: cachedTokens
        ))
        return latencyMs
    }

    // MARK: - 世界观设定词条 AI 补全

    /// 基于截至 `chapterIndex` 的已读正文摘录，生成或丰富单张世界观设定百科卡（严格防剧透）。
    public func enrichLoreCard(
        book: some PureReadBookIdentity,
        loreName: String,
        category: PureReadWorldLoreCategory,
        excerpts: [String],
        chapterIndex: Int
    ) async throws -> PureReadWorldLoreCard {
        let trimmedName = loreName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw PureReadAIError.invalidResponse
        }
        let cfg = await loadConfig()
        let cleanedExcerpts = excerpts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n---\n")
        let boundedExcerpts = String(cleanedExcerpts.prefix(max(800, cfg.maxContextChars)))

        let systemPrompt = """
        你是纯阅（PureRead）内置的零剧透中文小说世界观设定百科助手。
        请严格仅基于截至当前阅读进度的已读正文材料，精准归纳并丰富指定设定词条；严禁剧透后续未读情节，严禁虚构书外信息。
        只输出合法 JSON 对象（不要输出 Markdown 代码块或其他说明文字）：
        {"name":"规范词条名","aliases":["别称或简称"],"category":"势力|地点|体系|器物|设定","summary":"截至当前进度的清晰释义与作用（40~140字，严格防剧透）"}
        """
        let userPrompt = """
        书名：《\(book.name)》
        当前阅读进度：第 \(max(0, chapterIndex) + 1) 章
        目标词条：\(trimmedName)
        参考分类：\(category.rawValue)

        相关已读正文摘录：
        \(boundedExcerpts.isEmpty ? "（暂无正文摘录，请结合词条名称与已有信息作极简防剧透说明）" : boundedExcerpts)

        请输出该设定的防剧透百科词条 JSON。
        """

        let raw = try await sendRawMessages(
            system: systemPrompt,
            user: userPrompt,
            taskKind: "世界设定词条补全",
            useFastModel: false,
            feature: .characterCard,
            isBackground: false,
            temperature: 0.3,
            bookUrl: book.bookUrl,
            bookTitle: book.name
        )

        let split = PureReadAIStreamingFormatter.splitReasoning(raw)
        let stripped = PureReadAIStreamingFormatter.stripMarkdownCodeFences(split.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let jsonSub = PureReadAIStreamingFormatter.extractBalancedJSONObject(from: stripped),
           let data = jsonSub.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let item: [String: Any]
            if let loreArray = (obj["lore"] as? [[String: Any]]) ?? (obj["worldLore"] as? [[String: Any]]),
               let matched = loreArray.first(where: { (($0["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)) == trimmedName })
                   ?? loreArray.first {
                item = matched
            } else {
                item = obj
            }

            let parsedName = ((item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? trimmedName
            let parsedAliases = (item["aliases"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != parsedName }
            let rawCat = (item["category"] as? String) ?? (item["type"] as? String)
            let parsedCategory = rawCat.map { PureReadWorldLoreCategory.normalize($0) } ?? category
            let parsedSummary = ((item["summary"] as? String) ?? (item["description"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            return PureReadWorldLoreCard(
                name: parsedName,
                aliases: Array(Set(parsedAliases)).sorted(),
                category: parsedCategory,
                summary: parsedSummary.isEmpty ? stripped : parsedSummary,
                firstSeenChapterIndex: max(0, chapterIndex),
                lastUpdatedChapterIndex: max(0, chapterIndex),
                appearanceChapterIndices: [max(0, chapterIndex)]
            )
        }

        // 非 JSON 回退：直接将清理后的正文作为词条释义
        return PureReadWorldLoreCard(
            name: trimmedName,
            aliases: [],
            category: category,
            summary: stripped,
            firstSeenChapterIndex: max(0, chapterIndex),
            lastUpdatedChapterIndex: max(0, chapterIndex),
            appearanceChapterIndices: [max(0, chapterIndex)]
        )
    }

    // MARK: - 结构化多段选句释义（流式预览 + SQLite KV 持久化缓存 + 防剧透上下文裁剪）

    /// 防剧透上下文裁剪：先在 `visibleEndUTF16Offset` 处截断正文（严防后续剧透），再围绕 `selection` 截取前约 600 字符与后不超过 200 字符的语境窗口。
    public nonisolated static func clampContextForAntiSpoiler(
        chapterBody: String,
        selection: String,
        visibleEndUTF16Offset: Int?
    ) -> String {
        let trimmedSelection = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chapterBody.isEmpty else { return trimmedSelection }

        let fullNS = chapterBody as NSString
        let allowedLength: Int
        if let offset = visibleEndUTF16Offset {
            let clamped = max(0, min(offset, fullNS.length))
            if clamped > 0 && clamped < fullNS.length {
                let seq = fullNS.rangeOfComposedCharacterSequence(at: clamped)
                allowedLength = seq.location < clamped ? seq.location : clamped
            } else {
                allowedLength = clamped
            }
        } else {
            allowedLength = fullNS.length
        }

        guard allowedLength > 0 else { return trimmedSelection }
        let allowedNS = fullNS.substring(to: allowedLength) as NSString

        let maxBefore = 600
        let maxAfter = 200

        if !trimmedSelection.isEmpty {
            let found = allowedNS.range(of: trimmedSelection, options: .backwards)
            if found.location != NSNotFound {
                let rawStart = max(0, found.location - maxBefore)
                let safeStart = allowedNS.rangeOfComposedCharacterSequence(at: rawStart).location
                let rawEnd = min(allowedNS.length, NSMaxRange(found) + maxAfter)
                let safeEnd: Int
                if rawEnd < allowedNS.length {
                    let seq = allowedNS.rangeOfComposedCharacterSequence(at: rawEnd)
                    safeEnd = seq.location < rawEnd ? seq.location : rawEnd
                } else {
                    safeEnd = allowedNS.length
                }
                if safeEnd > safeStart {
                    return allowedNS
                        .substring(with: NSRange(location: safeStart, length: safeEnd - safeStart))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        // 未能在可见范围内定位到选区时，仅返回可见文本末尾最多 600 UTF-16 字符，绝对不越界读取未读内容。
        let tailStart = max(0, allowedNS.length - maxBefore)
        let safeTailStart = allowedNS.rangeOfComposedCharacterSequence(at: tailStart).location
        return allowedNS
            .substring(with: NSRange(location: safeTailStart, length: allowedNS.length - safeTailStart))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 结构化选句释义：支持流式实时增量回调 `onPartial` 与按规范书籍主键落盘的 SQLite KV 缓存（每书最多 60 条）。
    public func explainSelectionStructured(
        book: some PureReadBookIdentity,
        chapterTitle: String,
        selection: String,
        surroundingContext: String,
        webContext: String? = nil,
        forceRefresh: Bool = false,
        onPartial: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> PureReadQuickExplainResult {
        let trimmedSelection = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelection.isEmpty else {
            throw PureReadAIError.invalidResponse
        }

        let bookKey = Self.canonicalBookKey(bookName: book.name, author: book.author, fallbackBookUrl: book.bookUrl)
        let cleanChapter = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let entryKey = "\(cleanChapter)\u{0}\(trimmedSelection)"

        if !forceRefresh, let cached = await loadCachedQuickExplain(entryKey: entryKey, bookKey: bookKey, bookUrl: book.bookUrl) {
            return cached
        }

        let cfg = await loadConfig()
        let key = await loadAPIKey()
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }
        try await enforceTokenBudgetIfNeeded(isBackground: false)

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let activeModel = cfg.resolvedModel(for: .selectionExplain)
        let effort = cfg.resolvedEffort(for: .selectionExplain).trimmingCharacters(in: .whitespacesAndNewlines)

        let systemPrompt = """
        你是纯阅（PureRead）内置的零剧透中文阅读释义助手。请针对读者在阅读中选中的词句，结合当前章节上下文给出准确、简明的释义（涵盖文言词义、历史典故、古代官职称谓、成语修辞或当前语境下的人物指代）。严禁剧透后文情节或尚未揭示的身份反转。
        只输出合法 JSON 对象（不要输出 Markdown 代码块或其他多余说明）：
        {"brief":"一句话核心释义（15到45字）","detail":"清晰易懂的详细解读（40到160字）","historicalOrContextNote":"可选的历史典故、文化常识或上下文注记，无则输出null"}
        """

        let trimmedContext = String(surroundingContext.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max(600, cfg.maxContextChars)))
        var userParts: [String] = [
            "书名：《\(book.name)》",
            "章节：\(cleanChapter.isEmpty ? "当前章节" : cleanChapter)",
            "当前上下文（截至当前阅读位置）：\n\(trimmedContext.isEmpty ? trimmedSelection : trimmedContext)"
        ]
        if let webContext {
            let trimmedWeb = webContext.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedWeb.isEmpty {
                userParts.append("【现实百科考据参考】\n\(trimmedWeb)")
            }
        }
        userParts.append("选中词句：「\(trimmedSelection)」")
        let userPrompt = userParts.joined(separator: "\n\n")

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "model": activeModel,
            "temperature": cfg.temperature,
            "stream": true,
            "stream_options": ["include_usage": true],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]
        if !effort.isEmpty {
            payload["reasoning_effort"] = effort
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let start = Date()
        let promptEst = max(1, (systemPrompt.count + userPrompt.count) / 2)
        let normalizedBookUrl = Self.normalizedOptionalText(book.bookUrl)
        let normalizedBookTitle = Self.normalizedOptionalText(book.name)

        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw PureReadAIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            var errBuf = Data()
            for try await b in bytes {
                errBuf.append(b)
                if errBuf.count > 2048 { break }
            }
            let msg = Self.extractErrorMessage(from: errBuf) ?? "请求失败"
            await recordUsage(PureReadAIUsageRecord(
                model: activeModel,
                taskKind: PureReadAIFeatureKind.selectionExplain.title,
                promptTokens: 0,
                completionTokens: 0,
                latencyMs: Int(Date().timeIntervalSince(start) * 1000),
                succeeded: false,
                cachedTokens: 0,
                bookUrl: normalizedBookUrl,
                bookTitle: normalizedBookTitle
            ))
            throw PureReadAIError.httpError(http.statusCode, msg)
        }

        var accumulated = ""
        var rawFallbackLines: [String] = []
        var emittedChars = 0
        var inReasoningBlock = false
        var reportedPromptTokens: Int?
        var reportedCompletionTokens: Int?
        var reportedCachedTokens = 0

        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            rawFallbackLines.append(trimmed)
            if trimmed == "data: [DONE]" || trimmed == "[DONE]" { break }
            if let sseUsage = Self.extractSSEUsage(from: trimmed) {
                if let p = sseUsage.promptTokens { reportedPromptTokens = p }
                if let c = sseUsage.completionTokens { reportedCompletionTokens = c }
                if sseUsage.cachedTokens > 0 { reportedCachedTokens = sseUsage.cachedTokens }
            }
            let parts = Self.extractSSEDeltaParts(from: trimmed)
            var didAppend = false
            if let reasoning = parts.reasoning, !reasoning.isEmpty {
                if !inReasoningBlock {
                    inReasoningBlock = true
                    accumulated += "<think>"
                }
                emittedChars += reasoning.count
                accumulated += reasoning
                didAppend = true
            }
            if let content = parts.content, !content.isEmpty {
                if inReasoningBlock {
                    inReasoningBlock = false
                    accumulated += "</think>"
                }
                emittedChars += content.count
                accumulated += content
                didAppend = true
            }
            if didAppend {
                onPartial(accumulated)
            }
        }
        if inReasoningBlock {
            accumulated += "</think>"
            onPartial(accumulated)
        }

        // 兼容部分未返回 SSE 分块而是直接返回完整 JSON 响应体的网关
        if accumulated.isEmpty && !rawFallbackLines.isEmpty {
            let joined = rawFallbackLines.joined(separator: "\n")
            if let data = joined.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = obj["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any] {
                let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String) ?? ""
                let content = (message["content"] as? String) ?? ""
                if !reasoning.isEmpty {
                    accumulated += "<think>\(reasoning)</think>"
                }
                accumulated += content
                emittedChars = accumulated.count
                if let usage = obj["usage"] as? [String: Any] {
                    reportedPromptTokens = Self.intValue(usage["prompt_tokens"]) ?? reportedPromptTokens
                    reportedCompletionTokens = Self.intValue(usage["completion_tokens"]) ?? reportedCompletionTokens
                    reportedCachedTokens = max(reportedCachedTokens, Self.parseCachedTokens(from: usage))
                }
                if !accumulated.isEmpty {
                    onPartial(accumulated)
                }
            }
        }

        await recordUsage(PureReadAIUsageRecord(
            model: activeModel,
            taskKind: PureReadAIFeatureKind.selectionExplain.title,
            promptTokens: reportedPromptTokens ?? promptEst,
            completionTokens: reportedCompletionTokens ?? max(1, emittedChars / 2),
            latencyMs: Int(Date().timeIntervalSince(start) * 1000),
            succeeded: true,
            cachedTokens: reportedCachedTokens,
            bookUrl: normalizedBookUrl,
            bookTitle: normalizedBookTitle
        ))

        let result = PureReadAIStreamingFormatter.parseQuickExplainResult(accumulated)
        await saveCachedQuickExplain(result, entryKey: entryKey, bookKey: bookKey)
        return result
    }

    private func loadCachedQuickExplain(
        entryKey: String,
        bookKey: String,
        bookUrl: String
    ) async -> PureReadQuickExplainResult? {
        var primaryEntries: [String: CachedQuickExplainEntry] = [:]
        if let data = try? await kvStore.readValue(forKey: bookKey, namespace: explainCacheNamespace),
           let decoded = try? decoder.decode([String: CachedQuickExplainEntry].self, from: data) {
            primaryEntries = decoded
            if let hit = decoded[entryKey] {
                return hit.result
            }
        }

        for legacyKey in legacyCandidateKeys(for: bookUrl, excluding: bookKey) {
            guard let data = try? await kvStore.readValue(forKey: legacyKey, namespace: explainCacheNamespace),
                  let decoded = try? decoder.decode([String: CachedQuickExplainEntry].self, from: data),
                  !decoded.isEmpty else {
                continue
            }
            for (k, v) in decoded where primaryEntries[k] == nil {
                primaryEntries[k] = v
            }
            let capped = capExplainCache(primaryEntries)
            if let encoded = try? encoder.encode(capped) {
                try? await kvStore.writeValue(encoded, forKey: bookKey, namespace: explainCacheNamespace)
                try? await kvStore.writeValue(nil, forKey: legacyKey, namespace: explainCacheNamespace)
            }
            if let hit = capped[entryKey] {
                return hit.result
            }
        }
        return nil
    }

    private func saveCachedQuickExplain(
        _ result: PureReadQuickExplainResult,
        entryKey: String,
        bookKey: String
    ) async {
        var entries: [String: CachedQuickExplainEntry] = [:]
        if let data = try? await kvStore.readValue(forKey: bookKey, namespace: explainCacheNamespace),
           let decoded = try? decoder.decode([String: CachedQuickExplainEntry].self, from: data) {
            entries = decoded
        }
        entries[entryKey] = CachedQuickExplainEntry(result: result, updatedAt: Date())
        let capped = capExplainCache(entries)
        if let encoded = try? encoder.encode(capped) {
            try? await kvStore.writeValue(encoded, forKey: bookKey, namespace: explainCacheNamespace)
        }
    }

    private func resolveCompletionsURL(baseURL: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.lowercased().hasPrefix("http://") && !base.lowercased().hasPrefix("https://") {
            base = "https://\(base)"
        }
        while base.hasSuffix("/") { base.removeLast() }
        let endpointStr = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpointStr) else { throw PureReadAIError.invalidEndpoint }
        return url
    }

    private func resolveModelsURL(baseURL: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.lowercased().hasPrefix("http://") && !base.lowercased().hasPrefix("https://") {
            base = "https://\(base)"
        }
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") {
            base = String(base.dropLast("/chat/completions".count))
        }
        let endpointStr = base.hasSuffix("/models") ? base : "\(base)/models"
        guard let url = URL(string: endpointStr) else { throw PureReadAIError.invalidEndpoint }
        return url
    }

    private nonisolated static func extractErrorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            return String(msg.prefix(80))
        }
        if let msg = obj["message"] as? String {
            return String(msg.prefix(80))
        }
        return nil
    }
}
