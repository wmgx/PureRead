import Foundation
import PureReadFoundation

// OpenAI 兼容 Chat Completions 传输层的消息与 SSE 分片解析类型（伴读流式请求共用）。

// MARK: - OpenAI 兼容 Tool Calling 消息协议

/// 单次 LLM 返回或回放的工具调用载荷。
public struct PureReadAPIToolCall: Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

/// 面向 OpenAI / DeepSeek / 兼容中转网关的多轮对话消息枚举（自动剥离历史思考流以防污染上下文与网关报错）。
public enum PureReadAPIMessage: Hashable, Codable, Sendable {
    case system(String)
    case user(String)
    case assistant(content: String?, reasoning: String?, toolCalls: [PureReadAPIToolCall])
    case tool(toolCallID: String, name: String, content: String)

    /// 序列化为 OpenAI Chat Completions 兼容字典。
    public func toJSONObject() -> [String: Any] {
        switch self {
        case .system(let text):
            return [
                "role": "system",
                "content": text
            ]
        case .user(let text):
            return [
                "role": "user",
                "content": text
            ]
        case .assistant(let content, let reasoning, let toolCalls):
            var dict: [String: Any] = [
                "role": "assistant",
                "content": content ?? ""
            ]
            if let reasoning, !reasoning.isEmpty {
                dict["reasoning_content"] = reasoning
            }
            if !toolCalls.isEmpty {
                dict["tool_calls"] = toolCalls.map { call -> [String: Any] in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.argumentsJSON
                        ]
                    ]
                }
            }
            return dict
        case .tool(let toolCallID, let name, let content):
            return [
                "role": "tool",
                "tool_call_id": toolCallID,
                "name": name,
                "content": content
            ]
        }
    }

    /// 估算单条消息的近似 Token 消耗（中英混合按 2 字符 ≈ 1 Token 保守估算）。
    public var estimatedTokens: Int {
        switch self {
        case .system(let text), .user(let text):
            return max(1, text.count / 2)
        case .assistant(let content, _, let toolCalls):
            let textLen = content?.count ?? 0
            let callsLen = toolCalls.reduce(0) { $0 + $1.name.count + $1.argumentsJSON.count + 24 }
            return max(1, (textLen + callsLen) / 2)
        case .tool(_, let name, let content):
            return max(1, (name.count + content.count + 16) / 2)
        }
    }
}


// MARK: - 有状态 SSE 分片增量拼装器（支持流式 tool_calls 分片 + DeepSeek/OpenAI usage + 非 SSE JSON 回退）

/// 单流有状态 SSE 行解析与分片拼装器：
/// - 完整支持 OpenAI / DeepSeek `delta.reasoning_content` / `delta.reasoning` 与 `delta.content`；
/// - 按 `delta.tool_calls[i].index` 无损拼装跨分片的 `id`、`function.name` 与碎片化 JSON `function.arguments`；
/// - 兼容 `finish_reason`、`usage`（OpenAI `prompt_tokens_details.cached_tokens` + DeepSeek `prompt_cache_hit_tokens`）以及非流式 `choices[0].message` JSON 回退。
public struct PureReadSSEChunkAssembler: Sendable {
    private struct ToolCallAccumulator: Sendable {
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    private var toolCallsByIndex: [Int: ToolCallAccumulator] = [:]
    public private(set) var finishReason: String?
    public private(set) var promptTokens: Int?
    public private(set) var completionTokens: Int?
    public private(set) var cachedTokens: Int = 0
    public private(set) var accumulatedReasoning: String = ""
    public private(set) var accumulatedContent: String = ""
    public private(set) var didIngestJSONPayload: Bool = false

    public var hasToolCalls: Bool { !toolCallsByIndex.isEmpty }

    public init() {}

    /// 喂入单行 SSE 文本（或单行完整 JSON 响应），返回本行产生的思考/正文增量与是否到达 `[DONE]`。
    public mutating func ingest(line: String) -> (reasoningDelta: String?, contentDelta: String?, done: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil, false) }
        if trimmed == "data: [DONE]" || trimmed == "[DONE]" {
            return (nil, nil, true)
        }
        // 忽略 SSE 注释与事件名元行
        if trimmed.hasPrefix(":") || trimmed.hasPrefix("event:") || trimmed.hasPrefix("id:") || trimmed.hasPrefix("retry:") {
            return (nil, nil, false)
        }

        let jsonStr: String
        if trimmed.hasPrefix("data:") {
            let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                return (nil, nil, true)
            }
            jsonStr = payload
        } else {
            jsonStr = trimmed
        }

        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, false)
        }

        return ingestJSONObject(obj)
    }

    /// 当非标准网关未按 SSE 分块而直接返回多行完整 JSON 响应体时，调用此方法执行一次性回退解析。
    @discardableResult
    public mutating func ingestRawFallbackBody(_ rawBody: String) -> (reasoningDelta: String?, contentDelta: String?) {
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil)
        }
        let res = ingestJSONObject(obj)
        return (res.reasoningDelta, res.contentDelta)
    }

    /// 输出按 `index` 排序、清理完备的工具调用数组。
    public func finalizedToolCalls() -> [PureReadAPIToolCall] {
        let sortedIndices = toolCallsByIndex.keys.sorted()
        var result: [PureReadAPIToolCall] = []
        result.reserveCapacity(sortedIndices.count)
        for (offset, idx) in sortedIndices.enumerated() {
            guard let acc = toolCallsByIndex[idx] else { continue }
            let cleanName = acc.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { continue }
            let cleanID = acc.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedID = cleanID.isEmpty ? "call_\(idx)_\(offset)" : cleanID
            let trimmedArgs = acc.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedArgs = trimmedArgs.isEmpty ? "{}" : trimmedArgs
            result.append(PureReadAPIToolCall(id: resolvedID, name: cleanName, argumentsJSON: normalizedArgs))
        }
        return result
    }

    // MARK: - 内部解析

    private mutating func ingestJSONObject(
        _ obj: [String: Any]
    ) -> (reasoningDelta: String?, contentDelta: String?, done: Bool) {
        didIngestJSONPayload = true

        if let usage = obj["usage"] as? [String: Any] {
            if let p = Self.intValue(usage["prompt_tokens"]) {
                promptTokens = p
            }
            if let c = Self.intValue(usage["completion_tokens"]) {
                completionTokens = c
            }
            let cached = Self.parseCachedTokens(from: usage)
            if cached > 0 {
                cachedTokens = max(cachedTokens, cached)
            }
        }

        guard let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else {
            return (nil, nil, false)
        }

        if let fr = first["finish_reason"] as? String, !fr.isEmpty {
            finishReason = fr
        }

        var reasoningOut: String?
        var contentOut: String?

        if let delta = first["delta"] as? [String: Any] {
            if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                reasoningOut = r
                accumulatedReasoning += r
            }
            if let c = delta["content"] as? String, !c.isEmpty {
                contentOut = c
                accumulatedContent += c
            }
            if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                ingestToolCallItems(toolCalls, isCompleteMessage: false)
            }
        } else if let message = first["message"] as? [String: Any] {
            if let r = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String), !r.isEmpty {
                reasoningOut = r
                accumulatedReasoning += r
            }
            if let c = message["content"] as? String, !c.isEmpty {
                contentOut = c
                accumulatedContent += c
            }
            if let toolCalls = message["tool_calls"] as? [[String: Any]] {
                ingestToolCallItems(toolCalls, isCompleteMessage: true)
            }
        }

        return (reasoningOut, contentOut, false)
    }

    private mutating func ingestToolCallItems(_ items: [[String: Any]], isCompleteMessage: Bool) {
        for (pos, item) in items.enumerated() {
            let idx = Self.intValue(item["index"]) ?? pos
            var acc = toolCallsByIndex[idx] ?? ToolCallAccumulator()

            if let idStr = item["id"] as? String, !idStr.isEmpty {
                acc.id = idStr
            }

            if let fn = item["function"] as? [String: Any] {
                if let namePart = fn["name"] as? String, !namePart.isEmpty {
                    if isCompleteMessage || acc.name.isEmpty {
                        acc.name = namePart
                    } else if namePart != acc.name {
                        acc.name += namePart
                    }
                }
                if let argsPart = fn["arguments"] as? String {
                    if isCompleteMessage {
                        acc.arguments = argsPart
                    } else {
                        acc.arguments += argsPart
                    }
                } else if let argsDict = fn["arguments"] as? [String: Any],
                          let data = try? JSONSerialization.data(withJSONObject: argsDict, options: [.sortedKeys]),
                          let str = String(data: data, encoding: .utf8) {
                    acc.arguments = str
                }
            }

            toolCallsByIndex[idx] = acc
        }
    }

    private static func parseCachedTokens(from usage: [String: Any]) -> Int {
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

    private static func intValue(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int { return intVal }
        if let num = raw as? NSNumber, !(raw is Bool) { return num.intValue }
        return nil
    }
}
