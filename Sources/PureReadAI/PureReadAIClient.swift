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

    public var totalTokens: Int { promptTokens + completionTokens }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        model: String,
        taskKind: String,
        promptTokens: Int,
        completionTokens: Int,
        latencyMs: Int,
        succeeded: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.model = model
        self.taskKind = taskKind
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.latencyMs = latencyMs
        self.succeeded = succeeded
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
    private let kvStore: PureReadKeyValueEngine
    private let session: URLSession
    private let namespace = "ai_companion"
    private let wikiNamespace = "ai_book_wiki"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(kvStore: PureReadKeyValueEngine, session: URLSession = .shared) {
        self.kvStore = kvStore
        self.session = session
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
              let wiki = try? decoder.decode(PureReadBookWiki.self, from: data) else {
            return PureReadBookWiki(bookUrl: bookUrl)
        }
        return wiki
    }

    public func saveWiki(_ wiki: PureReadBookWiki) async {
        var copy = wiki
        copy.updatedAt = Date()
        if let data = try? encoder.encode(copy) {
            try? await kvStore.writeValue(data, forKey: wikiKey(for: wiki.bookUrl), namespace: wikiNamespace)
        }
    }

    private func wikiKey(for bookUrl: String) -> String {
        SHA256.hash(data: Data(bookUrl.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 用量账本

    public func loadUsageRecords() async -> [PureReadAIUsageRecord] {
        guard let data = try? await kvStore.readValue(forKey: "usage_ledger", namespace: namespace),
              let list = try? decoder.decode([PureReadAIUsageRecord].self, from: data) else {
            return []
        }
        return list
    }

    public func recordUsage(_ record: PureReadAIUsageRecord) async {
        var list = await loadUsageRecords()
        list.insert(record, at: 0)
        if list.count > 500 {
            list = Array(list.prefix(500))
        }
        if let data = try? encoder.encode(list) {
            try? await kvStore.writeValue(data, forKey: "usage_ledger", namespace: namespace)
        }
    }

    public func clearUsageRecords() async {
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
        let records = await loadUsageRecords()
        let cal = Calendar.current
        let now = Date()
        if dailyLimit > 0 {
            let todayTotal = records.filter { cal.isDateInToday($0.timestamp) }.reduce(0) { $0 + $1.totalTokens }
            let effectiveDaily = isBackground ? Int(Double(dailyLimit) * bgStopRatio) : dailyLimit
            if todayTotal >= effectiveDaily {
                let label = isBackground ? "今日后台分析限额" : "今日 AI 用量上限"
                throw PureReadAIError.budgetExceeded("已达到\(label)（\(todayTotal)/\(effectiveDaily)），可在「AI → 用量统计」中调整。")
            }
        }
        if monthlyLimit > 0 {
            let monthTotal = records.filter {
                cal.component(.year, from: $0.timestamp) == cal.component(.year, from: now)
                    && cal.component(.month, from: $0.timestamp) == cal.component(.month, from: now)
            }.reduce(0) { $0 + $1.totalTokens }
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
        feature: PureReadAIFeatureKind? = nil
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

        return AsyncThrowingStream<String, Error> { continuation in
            let runner = Task {
                var emittedChars = 0
                var inReasoningBlock = false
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
                            succeeded: false
                        ))
                        throw PureReadAIError.httpError(http.statusCode, msg)
                    }

                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        if trimmed == "data: [DONE]" || trimmed == "[DONE]" { break }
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
                        promptTokens: promptEst,
                        completionTokens: max(1, emittedChars / 2),
                        latencyMs: Int(Date().timeIntervalSince(start) * 1000),
                        succeeded: true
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

    // MARK: - 非流式结构化请求（供后台全书 Map-Reduce 增量分析使用）

    public func sendRequest(
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        chapterText: String,
        task: PureReadAITaskKind,
        userQuestion: String? = nil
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
            useFastModel: false
        )
    }

    public func sendRawMessages(
        system: String,
        user: String,
        taskKind: String,
        useFastModel: Bool = true,
        feature: PureReadAIFeatureKind? = nil,
        isBackground: Bool = false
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
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        if !effort.isEmpty {
            payload["reasoning_effort"] = effort
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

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
                succeeded: false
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
        let promptTokens = (usage?["prompt_tokens"] as? Int) ?? max(1, user.count / 2)
        let completionTokens = (usage?["completion_tokens"] as? Int) ?? max(1, content.count / 2)
        await recordUsage(PureReadAIUsageRecord(
            model: activeModel,
            taskKind: taskKind,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            latencyMs: latencyMs,
            succeeded: true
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
        let promptTokens = (usage?["prompt_tokens"] as? Int) ?? 4
        let completionTokens = (usage?["completion_tokens"] as? Int) ?? 2
        await recordUsage(PureReadAIUsageRecord(
            model: cleanModel,
            taskKind: "连接测试",
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            latencyMs: latencyMs,
            succeeded: true
        ))
        return latencyMs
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
