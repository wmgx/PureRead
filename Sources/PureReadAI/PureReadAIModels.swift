import CryptoKit
import Foundation
import PureReadFoundation

// MARK: - 结构化选句释义与流式解析工具

/// 结构化多段选句释义结果（一句话核心 + 详细解读 + 可选历史/上下文注记 + 可选思考过程）。
public struct PureReadQuickExplainResult: Codable, Hashable, Sendable {
    public var brief: String
    public var detail: String
    public var historicalOrContextNote: String?
    public var reasoning: String?

    public init(
        brief: String,
        detail: String,
        historicalOrContextNote: String? = nil,
        reasoning: String? = nil
    ) {
        self.brief = brief
        self.detail = detail
        self.historicalOrContextNote = historicalOrContextNote
        self.reasoning = reasoning
    }
}

/// 流式 `<think>` 思考过程剥离与增量 JSON 字段预览格式化工具。
public enum PureReadAIStreamingFormatter {
    /// 干净剥离并提取所有 `<think>...</think>`（含流式输出中尚未闭合的 `<think>...` 块）。
    public static func splitReasoning(_ raw: String) -> (reasoning: String?, content: String) {
        guard !raw.isEmpty else { return (nil, "") }
        var remaining = raw
        var reasoningBlocks: [String] = []

        while let openTag = findOpeningThinkTag(in: remaining) {
            if let closeRange = remaining.range(
                of: "</think>",
                options: [.caseInsensitive],
                range: openTag.upperBound..<remaining.endIndex
            ) {
                let block = String(remaining[openTag.upperBound..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !block.isEmpty {
                    reasoningBlocks.append(block)
                }
                remaining.removeSubrange(openTag.lowerBound..<closeRange.upperBound)
            } else {
                let block = String(remaining[openTag.upperBound..<remaining.endIndex])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !block.isEmpty {
                    reasoningBlocks.append(block)
                }
                remaining.removeSubrange(openTag.lowerBound..<remaining.endIndex)
                break
            }
        }

        let joinedReasoning = reasoningBlocks.joined(separator: "\n\n")
        let reasoning: String? = joinedReasoning.isEmpty ? nil : joinedReasoning
        let content = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        return (reasoning, content)
    }

    /// 流式实时预览选句释义：增量提取 `"brief"` / `"detail"` / `"historicalOrContextNote"` 字符串值，隐藏原始 JSON 花括号与键名。
    public static func previewExplainStream(
        _ raw: String
    ) -> (brief: String?, detail: String?, note: String?, reasoning: String?) {
        let split = splitReasoning(raw)
        let stripped = stripMarkdownCodeFences(split.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            return (nil, nil, nil, split.reasoning)
        }

        let brief = extractPartialJSONString(for: "brief", in: stripped)
        let detail = extractPartialJSONString(for: "detail", in: stripped)
        let rawNote = extractPartialJSONString(for: "historicalOrContextNote", in: stripped)
            ?? extractPartialJSONString(for: "contextNote", in: stripped)
            ?? extractPartialJSONString(for: "note", in: stripped)
        let note: String? = {
            guard let rawNote else { return nil }
            let cleaned = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty || cleaned.lowercased() == "null" { return nil }
            return cleaned
        }()

        if brief != nil || detail != nil || note != nil {
            return (brief, detail, note, split.reasoning)
        }

        // JSON 刚开始流出但尚未出现完整字段值时，隐藏原始 `{` / 键名语法避免闪烁。
        if stripped.hasPrefix("{") || stripped.hasPrefix("[") || stripped.hasPrefix("\"brief\"") || stripped.hasPrefix("\"detail\"") {
            return (nil, nil, nil, split.reasoning)
        }

        return (nil, stripped, nil, split.reasoning)
    }

    /// 宽容解析完整结构化选句释义：自动剥离 `<think>` 与 Markdown 代码块、提取平衡 JSON 对象；非 JSON 回复则平滑降级到 `detail`。
    public static func parseQuickExplainResult(_ raw: String) -> PureReadQuickExplainResult {
        let split = splitReasoning(raw)
        let stripped = stripMarkdownCodeFences(split.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        struct RawExplainPayload: Decodable {
            let brief: String?
            let detail: String?
            let historicalOrContextNote: String?
            let contextNote: String?
            let note: String?
        }

        if let jsonSub = extractBalancedJSONObject(from: stripped),
           let data = jsonSub.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(RawExplainPayload.self, from: data) {
            let brief = (decoded.brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (decoded.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let note = [decoded.historicalOrContextNote, decoded.contextNote, decoded.note]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && $0.lowercased() != "null" }

            if !brief.isEmpty || !detail.isEmpty {
                let resolvedBrief = brief.isEmpty ? deriveBrief(from: detail) : brief
                let resolvedDetail = detail.isEmpty ? brief : detail
                return PureReadQuickExplainResult(
                    brief: resolvedBrief,
                    detail: resolvedDetail,
                    historicalOrContextNote: note,
                    reasoning: split.reasoning
                )
            }
        }

        // 截断 JSON 次级恢复（例如流被中途取消或尾部缺 `}`）
        let partial = previewExplainStream(raw)
        if partial.brief != nil || partial.detail != nil {
            let b = (partial.brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let d = (partial.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty || !d.isEmpty {
                return PureReadQuickExplainResult(
                    brief: b.isEmpty ? deriveBrief(from: d) : b,
                    detail: d.isEmpty ? b : d,
                    historicalOrContextNote: partial.note,
                    reasoning: split.reasoning
                )
            }
        }

        // 纯文本平滑降级
        let plain = stripped
        return PureReadQuickExplainResult(
            brief: deriveBrief(from: plain),
            detail: plain,
            historicalOrContextNote: nil,
            reasoning: split.reasoning
        )
    }

    internal static func stripMarkdownCodeFences(_ raw: String) -> String {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard working.contains("```") else { return working }
        if let firstFence = working.range(of: "```") {
            let afterFence = working[firstFence.upperBound...]
            let bodyStart: String.Index
            if let newline = afterFence.firstIndex(of: "\n") {
                bodyStart = afterFence.index(after: newline)
            } else {
                // 处理单行 ```json {...}```
                var idx = afterFence.startIndex
                while idx < afterFence.endIndex && afterFence[idx].isLetter {
                    idx = afterFence.index(after: idx)
                }
                while idx < afterFence.endIndex && afterFence[idx].isWhitespace {
                    idx = afterFence.index(after: idx)
                }
                bodyStart = idx
            }
            let remainder = String(working[bodyStart...])
            if let closingFence = remainder.range(of: "```", options: .backwards) {
                working = String(remainder[..<closingFence.lowerBound])
            } else {
                working = remainder
            }
        }
        return working
            .replacingOccurrences(of: "```json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "```", with: "")
    }

    internal static func extractBalancedJSONObject(from text: String) -> String? {
        guard let startIdx = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaping = false
        var idx = startIdx

        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaping {
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[startIdx...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func findOpeningThinkTag(in text: String) -> Range<String.Index>? {
        var searchStart = text.startIndex
        while let candidate = text.range(of: "<think", options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            let after = candidate.upperBound
            if after < text.endIndex {
                let nextChar = text[after]
                if nextChar == ">" {
                    return candidate.lowerBound..<text.index(after: after)
                }
                if nextChar.isWhitespace {
                    if let closeBracket = text.range(of: ">", range: after..<text.endIndex) {
                        return candidate.lowerBound..<closeBracket.upperBound
                    }
                }
            }
            searchStart = candidate.upperBound
        }
        return nil
    }

    private static func extractPartialJSONString(for key: String, in text: String) -> String? {
        let needle = "\"\(key)\""
        var searchStart = text.startIndex
        while let keyRange = text.range(of: needle, range: searchStart..<text.endIndex) {
            var cursor = keyRange.upperBound
            while cursor < text.endIndex && text[cursor].isWhitespace {
                cursor = text.index(after: cursor)
            }
            guard cursor < text.endIndex, text[cursor] == ":" else {
                searchStart = keyRange.upperBound
                continue
            }
            cursor = text.index(after: cursor)
            while cursor < text.endIndex && text[cursor].isWhitespace {
                cursor = text.index(after: cursor)
            }
            guard cursor < text.endIndex else { return nil }
            guard text[cursor] == "\"" else {
                // 值是 null / 数字 / 数组等非字符串类型，跳过。
                searchStart = cursor
                continue
            }
            let (decoded, _) = decodePartialJSONString(in: text, afterOpeningQuote: text.index(after: cursor))
            let cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
            return nil
        }
        return nil
    }

    private static func decodePartialJSONString(
        in text: String,
        afterOpeningQuote start: String.Index
    ) -> (String, String.Index) {
        var out = ""
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\"" {
                return (out, text.index(after: i))
            }
            if ch == "\\" {
                let next = text.index(after: i)
                guard next < text.endIndex else { return (out, text.endIndex) }
                let esc = text[next]
                switch esc {
                case "\"", "\\", "/":
                    out.append(esc)
                    i = text.index(after: next)
                case "n":
                    out.append("\n")
                    i = text.index(after: next)
                case "r":
                    i = text.index(after: next)
                case "t":
                    out.append("\t")
                    i = text.index(after: next)
                case "u":
                    var hexEnd = text.index(after: next)
                    var count = 0
                    while hexEnd < text.endIndex && count < 4 {
                        hexEnd = text.index(after: hexEnd)
                        count += 1
                    }
                    if count == 4,
                       let code = UInt32(text[text.index(after: next)..<hexEnd], radix: 16),
                       let scalar = UnicodeScalar(code) {
                        out.append(Character(scalar))
                        i = hexEnd
                    } else {
                        return (out, text.endIndex)
                    }
                default:
                    out.append(esc)
                    i = text.index(after: next)
                }
            } else {
                out.append(ch)
                i = text.index(after: i)
            }
        }
        return (out, text.endIndex)
    }

    private static func deriveBrief(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
        if let punctIdx = firstLine.firstIndex(where: { "。！？；!?;".contains($0) }) {
            let sentence = String(firstLine[...punctIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty && sentence.count <= 60 {
                return sentence
            }
        }
        return String(firstLine.prefix(48))
    }
}

// MARK: - 阅读正文实体提及匹配器（人物卡 + 世界观百科卡）

/// 阅读正文中的实体提及命中范围（UTF-16 `NSRange`）。
public struct PureReadEntityMentionMatch: Hashable, Sendable {
    public let entityID: String
    public let displayName: String
    public let isLore: Bool
    public let range: NSRange

    public init(entityID: String, displayName: String, isLore: Bool, range: NSRange) {
        self.entityID = entityID
        self.displayName = displayName
        self.isLore = isLore
        self.range = range
    }
}

/// 严格防剧透的阅读正文实体提及匹配器（最长 UTF-16 词条优先、人物优先于设定、`IndexSet` 防重叠）。
public enum PureReadEntityMentionMatcher {
    public static let loreIDPrefix = "lore::"

    /// 在 `text` 中查找人物名字（规范名与别名）的提及范围：最长词条优先、`IndexSet` 防重叠。
    /// `entityID` 为人物规范名。
    public static func matchEntities(
        in text: String,
        characters: [PureReadChapterCharacter]
    ) -> [PureReadEntityMentionMatch] {
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0, !characters.isEmpty else { return [] }

        var terms: [(term: String, name: String)] = []
        var seen = Set<String>()
        for character in characters {
            for term in character.allNames {
                if seen.insert(term).inserted { terms.append((term, character.name)) }
            }
        }
        terms.sort { $0.term.utf16.count != $1.term.utf16.count ? $0.term.utf16.count > $1.term.utf16.count : $0.term < $1.term }

        var occupied = IndexSet()
        var matches: [PureReadEntityMentionMatch] = []
        for (term, name) in terms {
            var searchStart = 0
            while searchStart < totalLength {
                let range = nsText.range(of: term, options: [], range: NSRange(location: searchStart, length: totalLength - searchStart))
                guard range.location != NSNotFound else { break }
                searchStart = NSMaxRange(range)
                let span = range.location..<NSMaxRange(range)
                if !occupied.intersects(integersIn: span) {
                    occupied.insert(integersIn: span)
                    matches.append(PureReadEntityMentionMatch(entityID: name, displayName: name, isLore: false, range: range))
                }
            }
        }
        return matches.sorted { $0.range.location < $1.range.location }
    }
}
