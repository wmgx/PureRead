import Foundation
import PureReadStorage

/// AI 伴读预设任务类型。
public enum PureReadAITaskKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case summary = "本章摘要"
    case characters = "人物关系"
    case explain = "段落精解"
    case qa = "自由提问"

    public var id: String { rawValue }
}

/// AI 服务提供方配置（密钥单独存储于本机应用配置中）。
public struct PureReadAIProviderConfig: Codable, Hashable, Sendable {
    public var baseURL: String
    public var model: String
    public var temperature: Double
    public var maxContextChars: Int

    public init(
        baseURL: String = "https://api.deepseek.com/v1",
        model: String = "deepseek-chat",
        temperature: Double = 0.4,
        maxContextChars: Int = 6000
    ) {
        self.baseURL = baseURL
        self.model = model
        self.temperature = temperature
        self.maxContextChars = maxContextChars
    }
}

/// 单条 AI 对话消息。
public struct PureReadAIMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let role: String
    public let content: String
    public let timestamp: Date

    public init(id: UUID = UUID(), role: String, content: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.content = content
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

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "请先在「我的 → AI 伴读设置」填写 API Key"
        case .invalidEndpoint: return "AI 接口地址无效"
        case .httpError(let code, let msg): return "AI 接口返回 HTTP \(code)：\(msg)"
        case .invalidResponse: return "AI 返回内容解析失败"
        }
    }
}

/// AI 3.0 伴读服务与用量账本（防剧透上下文截断 + OpenAI 兼容协议 + 持久化 Token 统计）。
public actor PureReadAIService {
    private let kvStore: PureReadKeyValueEngine
    private let session: URLSession
    private let namespace = "ai_companion"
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
        guard let data = try? await kvStore.readValue(forKey: "api_key", namespace: namespace) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    public func saveAPIKey(_ key: String) async throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try await kvStore.writeValue(trimmed.isEmpty ? nil : Data(trimmed.utf8), forKey: "api_key", namespace: namespace)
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

    // MARK: - 防剧透提示词构建

    public nonisolated static func buildPrompt(
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        chapterText: String,
        task: PureReadAITaskKind,
        userQuestion: String? = nil,
        maxChars: Int = 6000
    ) -> (system: String, user: String) {
        let system = """
        你是纯阅（PureRead）内置的中文阅读伴读助手。
        严格遵守防剧透原则：读者当前仅读到《\(bookTitle)》第 \(chapterIndex + 1) 章「\(chapterTitle)」，绝对不要透露或暗示任何后续章节的剧情。
        回答需简洁清晰、条理分明，使用中文输出。
        """
        let excerpt = String(chapterText.prefix(max(500, maxChars)))
        let instruction: String
        switch task {
        case .summary:
            instruction = "请用 3~5 条要点提炼本章核心剧情与伏笔（严格不剧透后续）。"
        case .characters:
            instruction = "请梳理本章出场的主要人物、身份立场及人物之间的关系变化。"
        case .explain:
            instruction = "请结合上下文解释以下选段中的典故、历史背景、术语或潜台词：\(userQuestion ?? "")"
        case .qa:
            instruction = userQuestion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? userQuestion!
                : "请点评本章的叙事亮点与关键转折。"
        }
        let user = """
        【当前章节】\(chapterTitle)
        【正文节选】
        \(excerpt)

        【任务要求】
        \(instruction)
        """
        return (system, user)
    }

    // MARK: - 发起 Chat Completions 请求

    public func sendRequest(
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        chapterText: String,
        task: PureReadAITaskKind,
        userQuestion: String? = nil
    ) async throws -> String {
        let cfg = await loadConfig()
        let key = await loadAPIKey()
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }

        var base = cfg.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.lowercased().hasPrefix("http://") && !base.lowercased().hasPrefix("https://") {
            base = "https://\(base)"
        }
        while base.hasSuffix("/") { base.removeLast() }
        let endpointStr = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpointStr) else { throw PureReadAIError.invalidEndpoint }

        let prompts = Self.buildPrompt(
            bookTitle: bookTitle,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            chapterText: chapterText,
            task: task,
            userQuestion: userQuestion,
            maxChars: cfg.maxContextChars
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = [
            "model": cfg.model,
            "temperature": cfg.temperature,
            "messages": [
                ["role": "system", "content": prompts.system],
                ["role": "user", "content": prompts.user]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let start = Date()
        do {
            let (data, response) = try await session.data(for: req)
            let latencyMs = Int(Date().timeIntervalSince(start) * 1000)
            guard let http = response as? HTTPURLResponse else {
                throw PureReadAIError.invalidResponse
            }
            guard (200...299).contains(http.statusCode) else {
                let errMsg = extractErrorMessage(from: data) ?? "请求失败"
                await recordUsage(PureReadAIUsageRecord(
                    model: cfg.model,
                    taskKind: task.rawValue,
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
            let promptTokens = (usage?["prompt_tokens"] as? Int) ?? max(1, prompts.user.count / 2)
            let completionTokens = (usage?["completion_tokens"] as? Int) ?? max(1, content.count / 2)

            await recordUsage(PureReadAIUsageRecord(
                model: cfg.model,
                taskKind: task.rawValue,
                promptTokens: promptTokens,
                completionTokens: completionTokens,
                latencyMs: latencyMs,
                succeeded: true
            ))
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let err as PureReadAIError {
            throw err
        } catch {
            let latencyMs = Int(Date().timeIntervalSince(start) * 1000)
            await recordUsage(PureReadAIUsageRecord(
                model: cfg.model,
                taskKind: task.rawValue,
                promptTokens: 0,
                completionTokens: 0,
                latencyMs: latencyMs,
                succeeded: false
            ))
            throw error
        }
    }

    private func extractErrorMessage(from data: Data) -> String? {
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
