import CryptoKit
import Foundation
import PureReadFoundation
import PureReadStorage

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
        case .characterCard: return "人物速查"
        case .selectionExplain: return "选句释义"
        case .askBook: return "AI 问书"
        }
    }

    public var subtitle: String {
        switch self {
        case .dialogue: return "自动识别对话说话人与音色特征"
        case .recap: return "仅基于已读正文生成防剧透剧情回顾"
        case .characterCard: return "从已读章节笔记补充一句人物身份"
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
    public var notesModel: String
    public var reasoningEffort: String
    public var featureOverrides: [String: PureReadAIFeatureOverride]
    public var temperature: Double
    public var maxContextChars: Int

    public init(
        baseURL: String = "https://api.openai.com/v1",
        model: String = "deepseek-chat",
        fastModel: String = "",
        notesModel: String = "",
        reasoningEffort: String = "",
        featureOverrides: [String: PureReadAIFeatureOverride] = [:],
        temperature: Double = 0.4,
        maxContextChars: Int = 6000
    ) {
        self.baseURL = baseURL
        self.model = model
        self.fastModel = fastModel
        self.notesModel = notesModel
        self.reasoningEffort = reasoningEffort
        self.featureOverrides = featureOverrides
        self.temperature = temperature
        self.maxContextChars = maxContextChars
    }

    private enum CodingKeys: String, CodingKey {
        case baseURL, model, fastModel, notesModel, reasoningEffort, featureOverrides, temperature, maxContextChars
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = (try? c.decodeIfPresent(String.self, forKey: .baseURL)) ?? "https://api.openai.com/v1"
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? "deepseek-chat"
        fastModel = (try? c.decodeIfPresent(String.self, forKey: .fastModel)) ?? ""
        notesModel = (try? c.decodeIfPresent(String.self, forKey: .notesModel)) ?? ""
        reasoningEffort = (try? c.decodeIfPresent(String.self, forKey: .reasoningEffort)) ?? ""
        featureOverrides = (try? c.decodeIfPresent([String: PureReadAIFeatureOverride].self, forKey: .featureOverrides)) ?? [:]
        temperature = (try? c.decodeIfPresent(Double.self, forKey: .temperature)) ?? 0.4
        maxContextChars = (try? c.decodeIfPresent(Int.self, forKey: .maxContextChars)) ?? 6000
    }

    public var resolvedFastModel: String {
        let trimmed = fastModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? model.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    public var resolvedNotesModel: String {
        let trimmed = notesModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? model.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    /// 已取消"按功能单独配置模型"：所有功能统一使用默认模型（旧数据中的覆盖项被忽略）。
    public func resolvedModel(for feature: PureReadAIFeatureKind) -> String {
        model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func resolvedEffort(for feature: PureReadAIFeatureKind) -> String { reasoningEffort }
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
    case missingWebSources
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
        case .missingWebSources: return "没有返回可核对的网页来源。请换个查法，或选择支持联网搜索的模型。"
        case .budgetExceeded(let reason): return reason
        }
    }
}

public enum PureReadAIRequestStatus: Equatable, Sendable {
    case unconfigured
    case unverified
    case succeeded
    case failed(String)
}

/// AI 3.5 伴读核心服务：
/// - 支持真 SSE 流式打字机输出（`streamRequest`）与非流式结构化输出（`sendRawMessages`）；
/// - 注入本地 FTS5 防剧透前文记忆片段与可选现实世界联网考据来源；
/// - 持久化随读人物/剧情 Wiki（供人物卡片联动与后台断点分析共享）；
/// - Keychain 隔离存储 API Key 与持久化 Token 用量账本。
public actor PureReadAIService {
    public nonisolated static let defaultResilientSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        return URLSession(configuration: config)
    }()

    private let kvStore: PureReadKeyValueEngine
    private let session: URLSession
    private let defaultRetryBaseDelaySeconds: TimeInterval
    private let keychainStore: PureReadKeychainStore
    private let userDefaultsSuiteName: String?
    private struct RequestEndpoint: Hashable {
        let url: URL
        let keyDigest: SHA256.Digest

        init(url: URL, key: String) {
            self.url = url
            keyDigest = SHA256.hash(data: Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        }
    }

    private var fetchedModels: [RequestEndpoint: [String]] = [:]
    private var requestStatuses: [RequestEndpoint: PureReadAIRequestStatus] = [:]
    private let namespace = "ai_companion"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    internal let usageLedger: PureReadAIUsageLedgerStore

    public init(
        kvStore: PureReadKeyValueEngine,
        session: URLSession = PureReadAIService.defaultResilientSession,
        retryBaseDelaySeconds: TimeInterval = 0.5,
        keychainStore: PureReadKeychainStore = .shared,
        userDefaultsSuiteName: String? = nil
    ) {
        self.kvStore = kvStore
        self.session = session
        self.defaultRetryBaseDelaySeconds = max(0, retryBaseDelaySeconds)
        self.keychainStore = keychainStore
        self.userDefaultsSuiteName = userDefaultsSuiteName
        self.usageLedger = PureReadAIUsageLedgerStore(
            kvStore: kvStore,
            legacyNamespace: "ai_companion",
            legacyKey: "usage_ledger"
        )
    }

    private func resolvedUserDefaults() -> UserDefaults {
        if let suiteName = userDefaultsSuiteName,
           let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }

    // MARK: - 规范书籍主键（跨换源/跨设备统一标识）

    /// 计算规范书籍主键：书名非空时对 `name + "\0" + author` 做标准化 SHA256；书名为空时回退至 `fallbackBookUrl`。
    public nonisolated static func canonicalBookKey(
        bookName: String,
        author: String,
        fallbackBookUrl: String
    ) -> String {
        let cleanName = bookName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let cleanAuthor = author
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let seed = cleanName.isEmpty
            ? fallbackBookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            : cleanName + "\u{0}" + cleanAuthor
        return SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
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

    private nonisolated static func normalizedConfigURLField(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }

    public func loadAPIKey() async -> String {
        keychainStore.loadSecret(namespace: namespace, account: "api_key") ?? ""
    }

    public func saveAPIKey(_ key: String) async throws {
        guard keychainStore.saveSecret(key, namespace: namespace, account: "api_key") else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    public func requestStatus() async -> (config: PureReadAIProviderConfig, status: PureReadAIRequestStatus) {
        let config = await loadConfig()
        let key = await loadAPIKey()
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (config, .unconfigured)
        }
        guard let url = try? resolveCompletionsURL(baseURL: config.baseURL) else {
            return (config, .failed("接口地址无效"))
        }
        return (config, requestStatuses[.init(url: url, key: key)] ?? .unverified)
    }

    public func cachedAvailableModels() async -> [String] {
        let config = await loadConfig()
        let key = await loadAPIKey()
        guard let endpoint = try? resolveCompletionsURL(baseURL: config.baseURL) else { return [] }
        return fetchedModels[.init(url: endpoint, key: key)] ?? []
    }

    private func trackRequest<Result: Sendable>(
        endpoint: URL, key: String, operation: () async throws -> Result
    ) async throws -> Result {
        let target = RequestEndpoint(url: endpoint, key: key)
        do {
            let result = try await operation()
            if !Task.isCancelled { requestStatuses[target] = .succeeded }
            return result
        } catch {
            if !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                requestStatuses[target] = .failed(Self.shortRequestError(error))
            }
            throw error
        }
    }

    private static func shortRequestError(_ error: Error) -> String {
        let httpCode: Int?
        if let failure = error as? AgentHTTPFailure {
            httpCode = failure.statusCode
        } else if let failure = error as? PureReadAIError, case .httpError(let code, _) = failure {
            httpCode = code
        } else {
            httpCode = nil
        }
        switch httpCode {
        case 401: return "Key 无效"
        case 403: return "访问被拒绝"
        case 402: return "余额不足"
        case 404: return "接口或模型不存在"
        case 429: return "请求受限"
        case let code?: return "请求失败（\(code)）"
        case nil:
            if error is URLError { return "网络错误" }
            if let failure = error as? PureReadAIError, case .invalidResponse = failure { return "返回格式异常" }
            if let failure = error as? PureReadAIError, case .missingWebSources = failure { return "未返回网页来源" }
            return "请求失败"
        }
    }

    // MARK: - 旧版伴读数据清理

    /// 一次性清除旧版 AI 伴读（Wiki、多会话对话、选句释义缓存、模型能力分档）在主库 KV 中的全部命名空间。
    public func purgeLegacyCompanionData() async {
        for ns in ["ai_book_wiki", "ai_chat_sessions", "ai_explain_cache", "ai_capability_tiers"] {
            try? await kvStore.removeNamespace(ns)
        }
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

    private func enforceTokenBudgetIfNeeded(isBackground: Bool = false, estimatedBatchTokens: Int = 0) async throws {
        let defaults = resolvedUserDefaults()
        let dailyLimit = defaults.integer(forKey: "pureread.aiDailyTokenLimit")
        let monthlyLimit = defaults.integer(forKey: "pureread.aiMonthlyTokenLimit")
        let batchLimit = defaults.integer(forKey: "pureread.aiBatchTokenLimit")
        let bgPercentRaw = defaults.integer(forKey: "pureread.aiBgStopPercent")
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

    public nonisolated static func parseSSELine(
        _ line: String
    ) -> (parts: (reasoning: String?, content: String?), usage: (promptTokens: Int?, completionTokens: Int?, cachedTokens: Int)?) {
        let jsonStr = line.hasPrefix("data:") ? String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) : line
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ((nil, nil), nil)
        }
        return (extractSSEDeltaParts(fromObject: obj), extractSSEUsage(fromObject: obj))
    }

    private nonisolated static func extractSSEDeltaParts(fromObject obj: [String: Any]) -> (reasoning: String?, content: String?) {
        guard let choices = obj["choices"] as? [[String: Any]],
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

    private nonisolated static func extractSSEUsage(
        fromObject obj: [String: Any]
    ) -> (promptTokens: Int?, completionTokens: Int?, cachedTokens: Int)? {
        guard let usage = obj["usage"] as? [String: Any] else {
            return nil
        }
        let prompt = intValue(usage["prompt_tokens"])
        let completion = intValue(usage["completion_tokens"])
        let cached = parseCachedTokens(from: usage)
        guard prompt != nil || completion != nil || cached > 0 else { return nil }
        return (prompt, completion, cached)
    }

    public nonisolated static func extractSSEDeltaParts(from line: String) -> (reasoning: String?, content: String?) {
        parseSSELine(line).parts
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
        parseSSELine(line).usage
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

    internal nonisolated static func omitsTemperature(forModel model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = lower.split(separator: "/").last.map(String.init) ?? lower
        return name.hasPrefix("gpt-5") || name.hasPrefix("o1") || name.hasPrefix("o3") || name.hasPrefix("o4")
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
        bookTitle: String? = nil,
        reasoningEffortOverride: String? = nil,
        retryBaseDelaySeconds: TimeInterval? = nil,
        modelOverride: String? = nil,
        useNotesModel: Bool = false,
        webSearch: Bool = false
    ) async throws -> String {
        let cfg = await loadConfig()
        let key = (await loadAPIKey()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }
        let estTokens = max(1, (system.count + user.count) / 2)
        try await enforceTokenBudgetIfNeeded(isBackground: isBackground, estimatedBatchTokens: estTokens)

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let defaultModel = feature.map { cfg.resolvedModel(for: $0) } ?? cfg.model
        let configuredModel = useNotesModel ? cfg.resolvedNotesModel : (useFastModel ? cfg.resolvedFastModel : defaultModel)
        let trimmedOverride = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeModel = (trimmedOverride?.isEmpty == false ? trimmedOverride! : configuredModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !activeModel.isEmpty else { throw PureReadAIError.httpError(400, "请先填写模型名称") }
        let resolvedEffort = (feature.map { cfg.resolvedEffort(for: $0) } ?? cfg.reasoningEffort)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effort: String
        if let reasoningEffortOverride {
            effort = reasoningEffortOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            effort = resolvedEffort
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = useNotesModel ? 120 : 45
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "model": activeModel,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        if !webSearch && !Self.omitsTemperature(forModel: activeModel) {
            payload["temperature"] = temperature ?? 0.2
        }
        if webSearch {
            payload["web_search_options"] = [:] as [String: Any]
        } else if !effort.isEmpty {
            payload["reasoning_effort"] = effort
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let normalizedBookUrl = Self.normalizedOptionalText(bookUrl)
        let normalizedBookTitle = Self.normalizedOptionalText(bookTitle)
        let baseDelay = max(0, retryBaseDelaySeconds ?? defaultRetryBaseDelaySeconds)
        if useNotesModel {
            PureReadLocalUsage.track(.notesRequest, book: normalizedBookUrl, model: activeModel)
        }

        return try await trackRequest(endpoint: url, key: key) {
            let (data, http, latencyMs) = try await Self.performDataRequestWithRetry(
                req,
                session: session,
                baseDelay: baseDelay, maxAttempts: useNotesModel ? 2 : 4
            )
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
            let answer = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard webSearch else { return answer }
            // 兼容接口可能静默忽略搜索参数。只接受服务商返回了网页标注的结果。
            let annotations = message["annotations"] as? [[String: Any]] ?? []
            var sources = annotations.compactMap { annotation -> String? in
                if let citation = annotation["url_citation"] as? [String: Any] { return citation["url"] as? String }
                return annotation["type"] as? String == "url_citation" ? annotation["url"] as? String : nil
            }
            // 部分兼容服务将链接单独放在 citations。正文里由模型撰写的 URL 不算来源。
            for citation in (obj["citations"] ?? message["citations"]) as? [Any] ?? [] {
                if let raw = citation as? String ?? (citation as? [String: Any])?["url"] as? String { sources.append(raw) }
            }
            var seen = Set<URL>()
            let links = sources.compactMap { raw -> String? in
                guard let url = URL(string: raw),
                      ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                      let host = url.host, seen.insert(url).inserted else { return nil }
                let target = url.absoluteString.replacingOccurrences(of: ")", with: "%29")
                return "[\(host)](\(target))"
            }
            guard !links.isEmpty, !answer.isEmpty else { throw PureReadAIError.missingWebSources }
            return "【联网资料】\n\(answer)\n\n网页来源　" + links.joined(separator: "　")
        }
    }

    /// 复用现有 SSE 通道的流式原始消息请求：与 `sendRawMessages` 保持一致的预算、模型、温度、推理强度、
    /// 超时、重试与用量统计；过滤思考过程（`reasoning` / `<think>`）使其不混入正文；兼容非 SSE 普通 JSON 回退；
    /// 已收到内容后断流不重发并按失败抛出。
    public func streamRawMessages(
        system: String,
        user: String,
        taskKind: String,
        useFastModel: Bool = true,
        feature: PureReadAIFeatureKind? = nil,
        isBackground: Bool = false,
        temperature: Double? = nil,
        bookUrl: String? = nil,
        bookTitle: String? = nil,
        reasoningEffortOverride: String? = nil,
        retryBaseDelaySeconds: TimeInterval? = nil,
        modelOverride: String? = nil,
        useNotesModel: Bool = false,
        onContentDelta: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let cfg = await loadConfig()
        let key = (await loadAPIKey()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }
        let estTokens = max(1, (system.count + user.count) / 2)
        try await enforceTokenBudgetIfNeeded(isBackground: isBackground, estimatedBatchTokens: estTokens)

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let defaultModel = feature.map { cfg.resolvedModel(for: $0) } ?? cfg.model
        let configuredModel = useNotesModel ? cfg.resolvedNotesModel : (useFastModel ? cfg.resolvedFastModel : defaultModel)
        let trimmedOverride = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeModel = (trimmedOverride?.isEmpty == false ? trimmedOverride! : configuredModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !activeModel.isEmpty else { throw PureReadAIError.httpError(400, "请先填写模型名称") }
        let resolvedEffort = (feature.map { cfg.resolvedEffort(for: $0) } ?? cfg.reasoningEffort)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effort: String
        if let reasoningEffortOverride {
            effort = reasoningEffortOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            effort = resolvedEffort
        }

        let normalizedBookUrl = Self.normalizedOptionalText(bookUrl)
        let normalizedBookTitle = Self.normalizedOptionalText(bookTitle)
        if useNotesModel {
            PureReadLocalUsage.track(.notesRequest, book: normalizedBookUrl, model: activeModel)
        }

        let thinkFilter = LockedBox(StreamingThinkFilter())
        let emitFilteredContent: @Sendable (String) -> Void = { delta in
            let clean = thinkFilter.withLock { $0.push(delta) }
            if !clean.isEmpty {
                onContentDelta?(clean)
            }
        }

        return try await trackRequest(endpoint: url, key: key) {
            let outcome: AgentTurnOutcome
            do {
                outcome = try await self.executeAgenticTurn(
                    endpointURL: url,
                    apiKey: key,
                    model: activeModel,
                    temperature: temperature ?? 0.2,
                    reasoningEffort: effort.isEmpty ? nil : effort,
                    messages: [.system(system), .user(user)],
                    toolsJSONData: nil,
                    toolChoice: nil,
                    taskKind: taskKind,
                    bookUrl: normalizedBookUrl,
                    bookTitle: normalizedBookTitle,
                    retryBaseDelaySeconds: retryBaseDelaySeconds,
                    timeoutInterval: useNotesModel ? 120 : 45,
                    maxAttempts: useNotesModel ? 2 : 4,
                    onResetBeforeRetry: {
                        thinkFilter.withLock { $0 = StreamingThinkFilter() }
                    },
                    onReasoningDelta: nil,
                    onContentDelta: emitFilteredContent
                )
            } catch let httpFailure as AgentHTTPFailure {
                throw PureReadAIError.httpError(httpFailure.statusCode, httpFailure.message)
            }
            let tail = thinkFilter.withLock { $0.finish() }
            if !tail.isEmpty {
                onContentDelta?(tail)
            }
            let cleanFinal = PureReadAIStreamingFormatter.splitReasoning(outcome.content)
                .content
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanFinal.isEmpty else { throw PureReadAIError.invalidResponse }
            return cleanFinal
        }
    }

    // MARK: - 拉取远端可用模型列表（GET /models）

    public func fetchAvailableModels(
        baseURL: String,
        apiKey: String,
        retryBaseDelaySeconds: TimeInterval? = nil
    ) async throws -> [String] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw PureReadAIError.missingAPIKey }
        let url = try resolveModelsURL(baseURL: baseURL)

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let baseDelay = max(0, retryBaseDelaySeconds ?? defaultRetryBaseDelaySeconds)
        let (data, http, _) = try await Self.performDataRequestWithRetry(
            req,
            session: session,
            baseDelay: baseDelay
        )
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractErrorMessage(from: data) ?? "拉取模型列表失败"
            let error = PureReadAIError.httpError(http.statusCode, msg)
            if [401, 403].contains(http.statusCode), let endpoint = try? resolveCompletionsURL(baseURL: baseURL) {
                requestStatuses[.init(url: endpoint, key: trimmedKey)] = .failed(Self.shortRequestError(error))
            }
            throw error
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
        let models = ids.sorted()
        if let endpoint = try? resolveCompletionsURL(baseURL: baseURL) {
            fetchedModels[.init(url: endpoint, key: trimmedKey)] = models
        }
        return models
    }

    // MARK: - 连接探活测试

    public func testConnection(
        baseURL: String,
        apiKey: String,
        model: String,
        reasoningEffort: String = "",
        temperature: Double = 0,
        retryBaseDelaySeconds: TimeInterval? = nil
    ) async throws -> Int {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw PureReadAIError.missingAPIKey }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { throw PureReadAIError.httpError(400, "请先填写模型名称") }
        let url = try resolveCompletionsURL(baseURL: baseURL)

        let start = Date()
        do {
            _ = try await trackRequest(endpoint: url, key: trimmedKey) {
                try await executeAgenticTurn(
                    endpointURL: url, apiKey: trimmedKey, model: cleanModel, temperature: temperature,
                    reasoningEffort: reasoningEffort, messages: [.user("只回复 ok")], toolsJSONData: nil,
                    toolChoice: nil, taskKind: "连接测试", bookUrl: nil, bookTitle: nil,
                    retryBaseDelaySeconds: retryBaseDelaySeconds
                )
            }
        } catch let error as AgentHTTPFailure {
            throw PureReadAIError.httpError(error.statusCode, error.message)
        }
        return Int(Date().timeIntervalSince(start) * 1000)
    }

    // MARK: - 通用自定义消息 SSE 流式接口（供全书深读工坊 DAG 共享）

    /// 发送自定义 `system + user` 流式请求：支持 `<think>` 思考过程包装、429/5xx 指数退避重试、预算校验与按书籍归因的用量记账。
    public func streamCustomMessages(
        system: String,
        user: String,
        taskKind: String,
        feature: PureReadAIFeatureKind = .askBook,
        useFastModel: Bool = false,
        temperature: Double? = nil,
        bookUrl: String? = nil,
        bookTitle: String? = nil,
        retryBaseDelaySeconds: TimeInterval? = nil,
        companionTools: PureReadCompanionTools? = nil,
        initialEvidence: [PureReadAnchoredContext.Segment]? = nil,
        webModel: String? = nil,
        onToolProgress: PureReadCompanionTools.Progress? = nil,
        onAttachments: PureReadCompanionTools.Attachments? = nil
    ) async throws -> AsyncThrowingStream<String, Error> {
        let cfg = await loadConfig()
        let key = (await loadAPIKey()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }
        try await enforceTokenBudgetIfNeeded(isBackground: false)

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let activeModel = (useFastModel ? cfg.resolvedFastModel : cfg.resolvedModel(for: feature))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !activeModel.isEmpty else { throw PureReadAIError.httpError(400, "请先填写模型名称") }
        let effort = cfg.resolvedEffort(for: feature).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTemperature = temperature ?? cfg.temperature
        let normalizedBookUrl = Self.normalizedOptionalText(bookUrl)
        let normalizedBookTitle = Self.normalizedOptionalText(bookTitle)
        let initialMessages: [PureReadAPIMessage] = [
            .system(system),
            .user(user)
        ]
        let validatesCitations = companionTools != nil || initialEvidence != nil

        return AsyncThrowingStream<String, Error> { continuation in
            let runner = Task {
                let thinkState = LockedBox<Bool>(false)
                let citations = LockedBox(PureReadCompanionTools.CitationBuffer())
                let emitReasoning: @Sendable (String) -> Void = { delta in
                    let shouldOpen = thinkState.withLock { inBlock in
                        let wasOpen = inBlock
                        inBlock = true
                        return !wasOpen
                    }
                    if shouldOpen { continuation.yield("<think>") }
                    continuation.yield(delta)
                }
                let emitContent: @Sendable (String) -> Void = { delta in
                    let shouldClose = thinkState.withLock { inBlock in
                        let wasOpen = inBlock
                        inBlock = false
                        return wasOpen
                    }
                    if shouldClose { continuation.yield("</think>") }
                    let body = validatesCitations ? citations.withLock { $0.bodyDelta(delta) } : delta
                    if !body.isEmpty { continuation.yield(body) }
                }
                func turn(_ messages: [PureReadAPIMessage], withTools: Bool, web: Bool = false) async throws -> AgentTurnOutcome {
                    try await self.trackRequest(endpoint: url, key: key) {
                        try await self.executeAgenticTurn(
                            endpointURL: url, apiKey: key, model: activeModel, temperature: resolvedTemperature,
                            reasoningEffort: effort.isEmpty ? nil : effort, messages: messages,
                            toolsJSONData: withTools ? PureReadCompanionTools.schema(web: web) : nil,
                            toolChoice: withTools ? "auto" : nil,
                            taskKind: taskKind, bookUrl: normalizedBookUrl, bookTitle: normalizedBookTitle,
                            retryBaseDelaySeconds: retryBaseDelaySeconds, onReasoningDelta: emitReasoning,
                            onContentDelta: emitContent
                        )
                    }
                }
                do {
                    var messages = initialMessages
                    let outcome: AgentTurnOutcome
                    var attachments: [PureReadAnswerAttachment] = []
                    var webFooter: String?
                    var seenCalls: Set<String> = []
                    var rounds = 0
                    var allowTools = companionTools != nil
                    while true {
                        try Task.checkCancellation()
                        let step = try await turn(messages, withTools: allowTools, web: webModel != nil && webFooter == nil)
                        guard allowTools, let companionTools, !step.toolCalls.isEmpty else {
                            outcome = step
                            break
                        }
                        // 只回放实际执行的调用。重复请求直接收尾，防止同一个问题反复查书或联网。
                        let calls = step.toolCalls.prefix(6 - seenCalls.count).filter {
                            seenCalls.insert($0.name + "\n" + $0.argumentsJSON).inserted
                        }
                        guard !calls.isEmpty else {
                            allowTools = false
                            continue
                        }
                        rounds += 1
                        await onToolProgress?(companionTools.progressLabel(for: calls))
                        messages.append(.assistant(content: nil, reasoning: step.reasoning, toolCalls: calls))
                        for attachment in calls.compactMap({ companionTools.attachment(for: $0) }) where !attachments.contains(attachment) {
                            attachments.append(attachment)
                        }
                        var replies = await companionTools.replies(to: calls)
                        if let webModel, webFooter == nil, let idx = calls.firstIndex(where: { $0.name == "search_web" }) {
                            let call = calls[idx]
                            var material = "没有可核实的网页来源，仅依据已读内容回答。"
                            webFooter = "联网检索 · 未找到可靠来源"
                            if let query = companionTools.webQuery(for: call) {
                                try Task.checkCancellation()
                                await onToolProgress?("正在联网搜索…")
                                do {
                                    let web = try await self.sendRawMessages(
                                        system: "仅查证现实背景、典故或术语，不查询小说情节。简述事实，不输出链接。",
                                        user: query, taskKind: "联网查资料", useFastModel: false, feature: feature,
                                        bookUrl: bookUrl, bookTitle: bookTitle,
                                        modelOverride: webModel.isEmpty ? nil : webModel, webSearch: true
                                    )
                                    if let marker = web.range(of: "网页来源　", options: .backwards) {
                                        material = String(web[..<marker.lowerBound])
                                        webFooter = String(web[marker.lowerBound...])
                                    }
                                } catch PureReadAIError.missingWebSources {
                                    // 保留无可靠来源提示，继续回答书内部分。
                                } catch {
                                    try Task.checkCancellation()
                                    webFooter = "联网检索失败，未使用网页资料"
                                }
                            }
                            replies[idx] = .tool(toolCallID: call.id, name: call.name, content: material)
                        }
                        messages += replies
                        let names = Set(calls.map(\.name))
                        let hasLookup = !names.isDisjoint(with: ["chapter_notes", "search_notes", "character_trail", "search_text", "read_passage"])
                        let verifiedBatch = names.contains("read_passage") && names.contains("search_text")
                            && !replies.contains { if case .tool(_, _, "[]") = $0 { return true }; return false }
                        // 支持图表的对话核对完原文后仍可绘图，不从整段书文猜测用户意图。
                        allowTools = rounds < 3 && seenCalls.count < 6 && hasLookup && (!verifiedBatch || onAttachments != nil)
                        if validatesCitations {
                            citations.withLock { $0.resetIfReachedTail() }
                        }
                        await onToolProgress?(allowTools ? "正在核对原文…" : "正在组织回答…")
                    }
                    if validatesCitations {
                        let remainingBody = citations.withLock { $0.flushPending() }
                        if !remainingBody.isEmpty { continuation.yield(remainingBody) }
                    }
                    if let webFooter { continuation.yield("\n\n" + webFooter) }
                    if validatesCitations {
                        if let section = PureReadCompanionTools.verifiedCitationSection(
                            in: outcome.content, messages: messages, initialEvidence: initialEvidence ?? []
                        ), !section.isEmpty {
                            continuation.yield(section)
                        }
                        if let followUp = PureReadCompanionTools.preservedFollowUpSection(in: outcome.content),
                           !followUp.isEmpty {
                            continuation.yield(followUp)
                        }
                    }
                    let stillOpen = thinkState.withLock { inBlock -> Bool in
                        let prev = inBlock
                        inBlock = false
                        return prev
                    }
                    if stillOpen {
                        continuation.yield("</think>")
                    }
                    if !attachments.isEmpty, !Task.isCancelled { await onAttachments?(attachments) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let urlErr as URLError where urlErr.code == .cancelled {
                    continuation.finish()
                } catch let httpFailure as AgentHTTPFailure {
                    continuation.finish(throwing: PureReadAIError.httpError(httpFailure.statusCode, httpFailure.message))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                runner.cancel()
            }
        }
    }

    // MARK: - L2 双轨模型 Agentic 引擎 (§8.1–§8.4)

    private struct AgentTurnOutcome: Sendable {
        let content: String
        let reasoning: String
        let toolCalls: [PureReadAPIToolCall]
        let finishReason: String?
        let promptTokens: Int
        let completionTokens: Int
        let cachedTokens: Int
    }

    private struct AgentHTTPFailure: Error, Sendable {
        let statusCode: Int
        let message: String
        let rawBody: String
    }

    // MARK: - L2 Agentic 内部流式请求、重试、预算与解析辅助

    private func isOverDailyOrMonthlyBudget() async -> Bool {
        let defaults = resolvedUserDefaults()
        let dailyLimit = defaults.integer(forKey: "pureread.aiDailyTokenLimit")
        let monthlyLimit = defaults.integer(forKey: "pureread.aiMonthlyTokenLimit")
        guard dailyLimit > 0 || monthlyLimit > 0 else { return false }
        let totals = (try? await usageLedger.todayAndMonthTokens(now: Date())) ?? (today: 0, month: 0)
        if dailyLimit > 0 && totals.today >= dailyLimit { return true }
        if monthlyLimit > 0 && totals.month >= monthlyLimit { return true }
        return false
    }

    private func executeAgenticTurn(
        endpointURL: URL,
        apiKey: String,
        model: String,
        temperature: Double,
        reasoningEffort: String?,
        messages: [PureReadAPIMessage],
        toolsJSONData: Data?,
        toolChoice: String?,
        taskKind: String,
        bookUrl: String?,
        bookTitle: String?,
        retryBaseDelaySeconds: TimeInterval? = nil,
        timeoutInterval: TimeInterval = 75,
        maxAttempts: Int = 4,
        onResetBeforeRetry: (@Sendable () -> Void)? = nil,
        onReasoningDelta: (@Sendable (String) -> Void)? = nil,
        onContentDelta: (@Sendable (String) -> Void)? = nil
    ) async throws -> AgentTurnOutcome {
        let req = try Self.buildAgenticURLRequest(
            endpointURL: endpointURL,
            apiKey: apiKey,
            model: model,
            temperature: temperature,
            reasoningEffort: reasoningEffort,
            messages: messages,
            toolsJSONData: toolsJSONData,
            toolChoice: toolChoice,
            timeoutInterval: timeoutInterval
        )

        let promptEst = max(1, messages.reduce(0) { $0 + $1.estimatedTokens } + ((toolsJSONData?.count ?? 0) / 4))
        let baseDelay = max(0, retryBaseDelaySeconds ?? defaultRetryBaseDelaySeconds)
        let start = Date()

        struct TurnStreamState: Sendable {
            var assembler = PureReadSSEChunkAssembler()
            var rawLines: [String] = []
            var sawToolCall = false
            var emittedContent = false
        }
        let turnBox = LockedBox(TurnStreamState())

        let streamOutcome = try await Self.streamBytesLinesWithPreFirstByteRetry(
            req,
            session: session,
            baseDelay: baseDelay,
            maxAttempts: maxAttempts,
            onResetBeforeRetry: {
                turnBox.withLock { $0 = TurnStreamState() }
                onResetBeforeRetry?()
            }
        ) { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else { return .continueIdle }
            let step = turnBox.withLock { st -> (reasoning: String?, content: String?, hasToolCalls: Bool, done: Bool) in
                st.rawLines.append(trimmed)
                let parsed = st.assembler.ingest(line: trimmed)
                if st.assembler.hasToolCalls {
                    st.sawToolCall = true
                }
                var content = st.sawToolCall ? nil : parsed.contentDelta
                // 部分兼容端点会在工具调用前发一句“查找中”。仅短暂缓冲开头，直答无需等整轮结束。
                if toolsJSONData != nil, !st.emittedContent, content?.isEmpty == false {
                    let prefix = st.assembler.accumulatedContent
                    content = prefix.count >= 8 ? prefix : nil
                }
                if content?.isEmpty == false { st.emittedContent = true }
                return (parsed.reasoningDelta, content, st.assembler.hasToolCalls, parsed.done)
            }
            var yieldedOrAccumulatedPayload = step.hasToolCalls
            if let r = step.reasoning, !r.isEmpty {
                onReasoningDelta?(r)
                yieldedOrAccumulatedPayload = true
            }
            if let c = step.content, !c.isEmpty {
                onContentDelta?(c)
                yieldedOrAccumulatedPayload = true
            }
            if step.done {
                return .stop
            }
            return yieldedOrAccumulatedPayload ? .continueWithPayload : .continueIdle
        }

        switch streamOutcome {
        case .httpError(let statusCode, let errBuf):
            let rawBody = String(data: errBuf, encoding: .utf8) ?? ""
            let msg = Self.extractErrorMessage(from: errBuf)
                ?? (rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "请求失败" : String(rawBody.prefix(120)))
            await recordUsage(PureReadAIUsageRecord(
                model: model,
                taskKind: taskKind,
                promptTokens: 0,
                completionTokens: 0,
                latencyMs: Int(Date().timeIntervalSince(start) * 1000),
                succeeded: false,
                cachedTokens: 0,
                bookUrl: bookUrl,
                bookTitle: bookTitle
            ))
            throw AgentHTTPFailure(statusCode: statusCode, message: msg, rawBody: rawBody)

        case .succeeded:
            break
        }

        let finalized = turnBox.withLock { st -> (
            fallbackReasoning: String?,
            fallbackContent: String?,
            toolCalls: [PureReadAPIToolCall],
            content: String,
            reasoning: String,
            finishReason: String?,
            promptTokens: Int,
            completionTokens: Int,
            cachedTokens: Int
        ) in
            var fbReasoning: String?
            var fbContent: String?
            // 兼容非 SSE 多行完整 JSON 响应体回退
            if !st.assembler.didIngestJSONPayload && !st.rawLines.isEmpty {
                let fallback = st.assembler.ingestRawFallbackBody(st.rawLines.joined(separator: "\n"))
                let hasTools = st.assembler.hasToolCalls
                if let r = fallback.reasoningDelta, !r.isEmpty {
                    fbReasoning = r
                }
                if let c = fallback.contentDelta, !c.isEmpty, !hasTools {
                    fbContent = c
                }
            }

            let finalizedCalls = st.assembler.finalizedToolCalls()
            let content = st.assembler.accumulatedContent
            if !st.emittedContent, finalizedCalls.isEmpty { fbContent = content }
            let reasoning = st.assembler.accumulatedReasoning
            let completionEstChars = content.count + reasoning.count + finalizedCalls.reduce(0) { $0 + $1.name.count + $1.argumentsJSON.count }
            let promptTokens = st.assembler.promptTokens ?? promptEst
            let completionTokens = st.assembler.completionTokens ?? max(1, completionEstChars / 2)
            let cachedTokens = st.assembler.cachedTokens
            return (
                fbReasoning,
                fbContent,
                finalizedCalls,
                content,
                reasoning,
                st.assembler.finishReason,
                promptTokens,
                completionTokens,
                cachedTokens
            )
        }

        if let r = finalized.fallbackReasoning, !r.isEmpty {
            onReasoningDelta?(r)
        }
        if let c = finalized.fallbackContent, !c.isEmpty {
            onContentDelta?(c)
        }

        let usable = !finalized.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (toolsJSONData != nil && !finalized.toolCalls.isEmpty)
        await recordUsage(PureReadAIUsageRecord(
            model: model,
            taskKind: finalized.toolCalls.isEmpty ? taskKind : "\(taskKind)·查书(\(finalized.toolCalls.count))",
            promptTokens: finalized.promptTokens,
            completionTokens: finalized.completionTokens,
            latencyMs: Int(Date().timeIntervalSince(start) * 1000),
            succeeded: usable,
            cachedTokens: finalized.cachedTokens,
            bookUrl: bookUrl,
            bookTitle: bookTitle
        ))

        guard usable else { throw PureReadAIError.invalidResponse }
        return AgentTurnOutcome(
            content: finalized.content,
            reasoning: finalized.reasoning,
            toolCalls: finalized.toolCalls,
            finishReason: finalized.finishReason,
            promptTokens: finalized.promptTokens,
            completionTokens: finalized.completionTokens,
            cachedTokens: finalized.cachedTokens
        )
    }

    internal nonisolated static func buildAgenticURLRequest(
        endpointURL: URL,
        apiKey: String,
        model: String,
        temperature: Double,
        reasoningEffort: String?,
        messages: [PureReadAPIMessage],
        toolsJSONData: Data?,
        toolChoice: String?,
        stream: Bool = true,
        timeoutInterval: TimeInterval = 75
    ) throws -> URLRequest {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw PureReadAIError.missingAPIKey }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { throw PureReadAIError.httpError(400, "请先填写模型名称") }

        var req = URLRequest(url: endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutInterval
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "model": cleanModel,
            "stream": stream,
            "messages": messages.map { $0.toJSONObject() }
        ]
        if !Self.omitsTemperature(forModel: cleanModel) {
            payload["temperature"] = temperature
        }
        if stream { payload["stream_options"] = ["include_usage": true] }
        if let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines), !effort.isEmpty {
            payload["reasoning_effort"] = effort
        }
        if let toolsJSONData, !toolsJSONData.isEmpty,
           let parsedTools = try? JSONSerialization.jsonObject(with: toolsJSONData) as? [Any],
           !parsedTools.isEmpty {
            payload["tools"] = parsedTools
            payload["parallel_tool_calls"] = true
            if let toolChoice, !toolChoice.isEmpty {
                payload["tool_choice"] = toolChoice
            }
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return req
    }

    /// 只填了域名（无路径）时按 OpenAI 兼容惯例补上 `/v1`；已有路径（如 `/v1`、`/api/v3`）则保持不变。
    nonisolated static func appendingDefaultAPIVersionIfBareHost(_ base: String) -> String {
        guard let url = URL(string: base), url.host != nil else { return base }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? base + "/v1" : base
    }

    private func resolveCompletionsURL(baseURL: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.lowercased().hasPrefix("http://") && !base.lowercased().hasPrefix("https://") {
            base = "https://\(base)"
        }
        while base.hasSuffix("/") { base.removeLast() }
        base = Self.appendingDefaultAPIVersionIfBareHost(base)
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
        base = Self.appendingDefaultAPIVersionIfBareHost(base)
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

    // MARK: - 全路径指数退避 + 抖动重试辅助（408 / 429 / 5xx / 瞬态传输与 POSIX 错误 + Retry-After）

    /// 流式过滤正文中的 `<think>...</think>` 思考块（兼容标签跨分片切分）。
    private struct StreamingThinkFilter: Sendable {
        private var inThink = false
        private var pending = ""

        mutating func push(_ chunk: String) -> String {
            guard !chunk.isEmpty else { return "" }
            pending += chunk
            var out = ""

            while !pending.isEmpty {
                if !inThink {
                    if let openRange = pending.range(of: "<think", options: [.caseInsensitive]) {
                        out += pending[..<openRange.lowerBound]
                        let after = openRange.upperBound
                        if after == pending.endIndex {
                            pending = String(pending[openRange.lowerBound...])
                            break
                        }
                        let nextChar = pending[after]
                        if nextChar == ">" {
                            pending = String(pending[pending.index(after: after)...])
                            inThink = true
                            continue
                        }
                        if nextChar.isWhitespace {
                            if let closeBracket = pending.range(of: ">", range: after..<pending.endIndex) {
                                pending = String(pending[closeBracket.upperBound...])
                                inThink = true
                                continue
                            }
                            pending = String(pending[openRange.lowerBound...])
                            break
                        }
                        out += pending[openRange.lowerBound..<after]
                        pending = String(pending[after...])
                        continue
                    }
                    let holdCount = Self.trailingOpenTagPrefixLength(in: pending)
                    if holdCount > 0 {
                        let split = pending.index(pending.endIndex, offsetBy: -holdCount)
                        out += pending[..<split]
                        pending = String(pending[split...])
                    } else {
                        out += pending
                        pending = ""
                    }
                    break
                } else {
                    if let closeRange = pending.range(of: "</think>", options: [.caseInsensitive]) {
                        pending = String(pending[closeRange.upperBound...])
                        inThink = false
                        continue
                    }
                    // 仅保留末尾最多 7 个字符以兼容 `</think>` 跨分片，其余思考内容直接丢弃。
                    if pending.count > 7 {
                        pending = String(pending.suffix(7))
                    }
                    break
                }
            }
            return out
        }

        mutating func finish() -> String {
            defer { pending = "" }
            guard !inThink, !pending.isEmpty else { return "" }
            if pending.lowercased().hasPrefix("<think") {
                return ""
            }
            return pending
        }

        private static func trailingOpenTagPrefixLength(in text: String) -> Int {
            let tag = "<think"
            let maxCheck = min(tag.count - 1, text.count)
            guard maxCheck > 0 else { return 0 }
            let tail = text.suffix(maxCheck).lowercased()
            for len in stride(from: maxCheck, through: 1, by: -1) {
                if tail.suffix(len) == tag.prefix(len) {
                    return len
                }
            }
            return 0
        }
    }

    private enum StreamLinesRetryOutcome: Sendable {
        case succeeded
        case httpError(statusCode: Int, body: Data)
    }

    private enum StreamLineAction: Sendable {
        case continueIdle
        case continueWithPayload
        case stop
    }

    private nonisolated static func isSSEDoneLine(_ trimmedLine: String) -> Bool {
        if trimmedLine == "[DONE]" || trimmedLine == "data: [DONE]" {
            return true
        }
        if trimmedLine.hasPrefix("data:") {
            let payload = String(trimmedLine.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            return payload == "[DONE]"
        }
        return false
    }

    internal nonisolated static func isRetryableHTTPStatus(_ statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
    }

    /// 识别可安全重试的瞬态网络/后台传输错误（递归检查最多 4 层 `NSUnderlyingErrorKey`；显式排除取消错误）。
    public nonisolated static func isRetryableTransportError(_ error: Error) -> Bool {
        var current: Error? = error
        var depth = 0
        while let err = current, depth <= 4 {
            if err is CancellationError {
                return false
            }
            if let urlErr = err as? URLError {
                if urlErr.code == .cancelled {
                    return false
                }
                switch urlErr.code {
                case .timedOut,
                     .networkConnectionLost,
                     .cannotConnectToHost,
                     .cannotFindHost,
                     .dnsLookupFailed,
                     .notConnectedToInternet,
                     .badServerResponse,
                     .cannotLoadFromNetwork,
                     .secureConnectionFailed,
                     .resourceUnavailable,
                     .callIsActive,
                     .backgroundSessionWasDisconnected:
                    return true
                default:
                    break
                }
            }
            if let posix = err as? POSIXError {
                switch posix.code {
                case .ECONNABORTED,
                     .ECONNRESET,
                     .ETIMEDOUT,
                     .EPIPE,
                     .ENETDOWN,
                     .ENETUNREACH,
                     .EHOSTUNREACH,
                     .EAGAIN:
                    return true
                default:
                    break
                }
            }
            let nsError = err as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return false
            }
            if nsError.domain == NSPOSIXErrorDomain {
                switch Int32(nsError.code) {
                case ECONNABORTED,
                     ECONNRESET,
                     ETIMEDOUT,
                     EPIPE,
                     ENETDOWN,
                     ENETUNREACH,
                     EHOSTUNREACH,
                     EAGAIN:
                    return true
                default:
                    break
                }
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? Error
            depth += 1
        }
        return false
    }

    private nonisolated static func isRetryableURLError(_ error: Error) -> Bool {
        isRetryableTransportError(error)
    }

    internal nonisolated static func parseRetryAfterHeader(_ http: HTTPURLResponse) -> TimeInterval? {
        guard let raw = http.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if let seconds = Double(raw), seconds.isFinite {
            return max(0, seconds)
        }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        for format in formats {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.timeZone = TimeZone(secondsFromGMT: 0)
            fmt.dateFormat = format
            if let targetDate = fmt.date(from: raw) {
                return max(0, targetDate.timeIntervalSinceNow)
            }
        }
        return nil
    }

    internal nonisolated static func retryDelaySeconds(
        attempt: Int,
        baseDelay: TimeInterval,
        retryAfterHeader: TimeInterval? = nil
    ) -> TimeInterval {
        let clampedBase = max(0, baseDelay)
        let expFactor = pow(2.0, Double(max(0, attempt)))
        let jittered = clampedBase * expFactor * Double.random(in: 0.75...1.25)
        if let retryAfter = retryAfterHeader, retryAfter > 0 {
            return min(12.0, max(jittered, retryAfter))
        }
        return min(12.0, jittered)
    }

    internal nonisolated static func sleepForRetry(seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        guard seconds > 0 else { return }
        let nanos = UInt64(min(12.0, max(0, seconds)) * 1_000_000_000)
        if nanos > 0 {
            try await Task.sleep(nanoseconds: nanos)
        }
    }

    internal nonisolated static func performDataRequestWithRetry(
        _ request: URLRequest,
        session: URLSession,
        baseDelay: TimeInterval,
        maxAttempts: Int = 4
    ) async throws -> (data: Data, response: HTTPURLResponse, latencyMs: Int) {
        let attempts = max(1, maxAttempts)
        let start = Date()
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                let latencyMs = Int(Date().timeIntervalSince(start) * 1000)
                guard let http = response as? HTTPURLResponse else {
                    throw PureReadAIError.invalidResponse
                }
                if (200...299).contains(http.statusCode) {
                    return (data, http, latencyMs)
                }
                if isRetryableHTTPStatus(http.statusCode) && attempt < attempts - 1 {
                    let retryAfter = parseRetryAfterHeader(http)
                    let delay = retryDelaySeconds(attempt: attempt, baseDelay: baseDelay, retryAfterHeader: retryAfter)
                    try await sleepForRetry(seconds: delay)
                    continue
                }
                return (data, http, latencyMs)
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch {
                if isRetryableURLError(error) && attempt < attempts - 1 {
                    let delay = retryDelaySeconds(attempt: attempt, baseDelay: baseDelay)
                    try await sleepForRetry(seconds: delay)
                    continue
                }
                throw error
            }
        }
        throw PureReadAIError.invalidResponse
    }

    private nonisolated static func streamBytesLinesWithPreFirstByteRetry(
        _ request: URLRequest,
        session: URLSession,
        baseDelay: TimeInterval,
        maxAttempts: Int = 4,
        onResetBeforeRetry: (@Sendable () -> Void)? = nil,
        onLine: @escaping @Sendable (String) -> StreamLineAction
    ) async throws -> StreamLinesRetryOutcome {
        let attempts = max(1, maxAttempts)
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            var receivedMeaningfulPayload = false
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw PureReadAIError.invalidResponse
                }
                guard (200...299).contains(http.statusCode) else {
                    var errBuf = Data()
                    do {
                        for try await b in bytes {
                            errBuf.append(b)
                            if errBuf.count > 2048 { break }
                        }
                    } catch {
                        if !isRetryableHTTPStatus(http.statusCode) {
                            return .httpError(statusCode: http.statusCode, body: errBuf)
                        }
                    }
                    if isRetryableHTTPStatus(http.statusCode) && attempt < attempts - 1 {
                        let retryAfter = parseRetryAfterHeader(http)
                        let delay = retryDelaySeconds(attempt: attempt, baseDelay: baseDelay, retryAfterHeader: retryAfter)
                        try await sleepForRetry(seconds: delay)
                        continue
                    }
                    return .httpError(statusCode: http.statusCode, body: errBuf)
                }

                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty || trimmed.hasPrefix(":") {
                        continue
                    }
                    switch onLine(line) {
                    case .continueIdle:
                        break
                    case .continueWithPayload:
                        receivedMeaningfulPayload = true
                    case .stop:
                        receivedMeaningfulPayload = true
                        return .succeeded
                    }
                }
                return .succeeded
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch {
                if !receivedMeaningfulPayload && isRetryableURLError(error) && attempt < attempts - 1 {
                    onResetBeforeRetry?()
                    let delay = retryDelaySeconds(attempt: attempt, baseDelay: baseDelay)
                    try await sleepForRetry(seconds: delay)
                    continue
                }
                throw error
            }
        }
        throw PureReadAIError.invalidResponse
    }
}
