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

/// AI 服务提供方配置（密钥统一存入 Keychain，不落明文 SQLite）。
public struct PureReadAIProviderConfig: Codable, Hashable, Sendable {
    public var baseURL: String
    public var model: String
    public var fastModel: String
    public var temperature: Double
    public var maxContextChars: Int

    public init(
        baseURL: String = "https://api.deepseek.com/v1",
        model: String = "deepseek-chat",
        fastModel: String = "",
        temperature: Double = 0.4,
        maxContextChars: Int = 6000
    ) {
        self.baseURL = baseURL
        self.model = model
        self.fastModel = fastModel
        self.temperature = temperature
        self.maxContextChars = maxContextChars
    }

    public var resolvedFastModel: String {
        let trimmed = fastModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? model : trimmed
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

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "请先在「我的 → AI 伴读设置」填写 API Key"
        case .invalidEndpoint: return "AI 接口地址无效"
        case .httpError(let code, let msg): return "AI 接口返回 HTTP \(code)：\(msg)"
        case .invalidResponse: return "AI 返回内容解析失败"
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

    // MARK: - 真 SSE 流式输出（首字秒现 + 随时取消）

    public func streamRequest(
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        chapterText: String,
        task: PureReadAITaskKind,
        userQuestion: String? = nil,
        ragSnippets: [String] = [],
        webCitations: [PureReadWebCitation] = [],
        useFastModel: Bool = false
    ) async throws -> AsyncThrowingStream<String, Error> {
        let cfg = await loadConfig()
        let key = await loadAPIKey()
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let activeModel = useFastModel ? cfg.resolvedFastModel : cfg.model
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

        let payload: [String: Any] = [
            "model": activeModel,
            "temperature": cfg.temperature,
            "stream": true,
            "messages": [
                ["role": "system", "content": prompts.system],
                ["role": "user", "content": prompts.user]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let start = Date()
        let session = self.session
        let taskLabel = task.rawValue
        let promptEst = max(1, (prompts.system.count + prompts.user.count) / 2)

        return AsyncThrowingStream<String, Error> { continuation in
            let runner = Task {
                var emittedChars = 0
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
                        if let delta = Self.extractSSEDelta(from: trimmed), !delta.isEmpty {
                            emittedChars += delta.count
                            continuation.yield(delta)
                        }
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

    public nonisolated static func extractSSEDelta(from line: String) -> String? {
        let jsonStr = line.hasPrefix("data:") ? String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) : line
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else { return nil }
        if let delta = first["delta"] as? [String: Any], let content = delta["content"] as? String {
            return content
        }
        if let message = first["message"] as? [String: Any], let content = message["content"] as? String {
            return content
        }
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
        useFastModel: Bool = true
    ) async throws -> String {
        let cfg = await loadConfig()
        let key = await loadAPIKey()
        guard !key.isEmpty else { throw PureReadAIError.missingAPIKey }

        let url = try resolveCompletionsURL(baseURL: cfg.baseURL)
        let activeModel = useFastModel ? cfg.resolvedFastModel : cfg.model

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = [
            "model": activeModel,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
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
