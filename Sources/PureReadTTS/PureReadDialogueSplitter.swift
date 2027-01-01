import Foundation

/// 对话与旁白切分片段（供多角色变调听书与 AI 角色配音使用）。
public struct PureReadDialogueSegment: Identifiable, Hashable, Sendable {
    public let id: Int
    public let text: String
    public let isDialogue: Bool
    public let inferredSpeaker: String?

    public init(id: Int, text: String, isDialogue: Bool, inferredSpeaker: String? = nil) {
        self.id = id
        self.text = text
        self.isDialogue = isDialogue
        self.inferredSpeaker = inferredSpeaker
    }
}

/// 轻量级零依赖中文小说旁白/对白切分器：
/// - 采用引号配对栈扫描 `“…”`、`「…」`、`『…』` 与成对 `"`，正确支持嵌套引号与超长独白；
/// - 严格区分“人物对白”与“叙述中的专名/强调/拟声引号”（如“玄铁令”、“砰”的一声），避免把顺畅旁白切碎；
/// - 识别常见说话人引导语并传递说话人归属。
public enum PureReadDialogueSplitter {
    private static let speakerPrefixRegex = try? NSRegularExpression(
        pattern: #"([\u4E00-\u9FFF]{1,4}?)(?:冷冷|微微|轻轻|沉声|笑着|怒|低声|大声|叹|缓声|淡然|点头|摇头|挥手|摆手|抬头|低头|皱眉|抱拳|拱手|转身|起身|冷哼|轻声|高声|咬牙|喃喃|冷笑)?(?:笑道|喝道|答道|低语|叫道|喊道|问道|冷哼道|沉声道|叹道|怒道|说道|道|说|问|喊)[：:，,]?\s*$"#
    )

    private static let speechVerbCommaRegex = try? NSRegularExpression(
        pattern: #"(?:笑道|喝道|答道|低语|叫道|喊道|问道|叹道|怒道|嘀咕|喃喃|说道|道|说|问|喊)[，,]\s*$"#
    )

    private static let nominalizerSuffixPrefixes: [String] = [
        "的", "之", "二字", "两字", "三字", "四字", "五字", "几个字", "几字", "数个字",
        "两个", "三个", "四个", "几个", "数个", "字样", "一词", "称号", "名号", "外号",
        "绰号", "牌匾", "匾额", "石碑", "碑文", "大字", "小字", "这句话", "那句话",
        "这句", "那句", "一声", "两声", "几声", "声响", "巨响", "脆响"
    ]

    private struct QuoteSpan {
        let startIndex: Int
        let endIndex: Int // exclusive index in `chars`
        let inner: String
    }

    public static func split(text: String) -> [PureReadDialogueSegment] {
        let paragraphs = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var segments: [PureReadDialogueSegment] = []
        var nextId = 0

        for para in paragraphs {
            let chars = Array(para)
            let candidateQuotes = scanTopLevelQuotes(in: chars)
            if candidateQuotes.isEmpty {
                segments.append(PureReadDialogueSegment(id: nextId, text: para, isDialogue: false))
                nextId += 1
                continue
            }

            // 过滤掉叙述中的专名/强调/拟声引号，只保留真正的人物对白跨度
            let dialogueQuotes = candidateQuotes.filter { span in
                let prefix = String(chars[0..<span.startIndex])
                let suffix = String(chars[span.endIndex..<chars.count])
                let isWholePara = span.startIndex == 0 && span.endIndex == chars.count
                return isTrueDialogue(
                    inner: span.inner,
                    prefix: prefix,
                    suffix: suffix,
                    isWholeParagraph: isWholePara
                )
            }

            if dialogueQuotes.isEmpty {
                segments.append(PureReadDialogueSegment(id: nextId, text: para, isDialogue: false))
                nextId += 1
                continue
            }

            var cursor = 0
            var lastSpeaker: String?
            for span in dialogueQuotes {
                if span.startIndex > cursor {
                    let narration = String(chars[cursor..<span.startIndex])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !narration.isEmpty {
                        lastSpeaker = inferSpeaker(from: narration) ?? lastSpeaker
                        segments.append(PureReadDialogueSegment(id: nextId, text: narration, isDialogue: false))
                        nextId += 1
                    }
                }
                let cleanedQuote = span.inner.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanedQuote.isEmpty {
                    segments.append(PureReadDialogueSegment(
                        id: nextId,
                        text: cleanedQuote,
                        isDialogue: true,
                        inferredSpeaker: lastSpeaker
                    ))
                    nextId += 1
                }
                cursor = span.endIndex
            }
            if cursor < chars.count {
                let tail = String(chars[cursor..<chars.count])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    segments.append(PureReadDialogueSegment(id: nextId, text: tail, isDialogue: false))
                    nextId += 1
                }
            }
        }
        return segments
    }

    // MARK: - Pair-Aware Quote Scanner

    private static func closingQuote(for open: Character) -> Character? {
        switch open {
        case "“": return "”"
        case "「": return "」"
        case "『": return "』"
        case "\"": return "\""
        default: return nil
        }
    }

    private static func scanTopLevelQuotes(in chars: [Character]) -> [QuoteSpan] {
        var spans: [QuoteSpan] = []
        var stack: [Character] = [] // expected closing quotes
        var openStart: Int?

        for i in 0..<chars.count {
            let ch = chars[i]
            if stack.isEmpty {
                if let expectedClose = closingQuote(for: ch) {
                    stack.append(expectedClose)
                    openStart = i
                }
            } else {
                // 优先匹配当前栈顶闭合引号
                if ch == stack.last {
                    stack.removeLast()
                    if stack.isEmpty, let start = openStart {
                        let inner = (start + 1 < i) ? String(chars[(start + 1)..<i]) : ""
                        spans.append(QuoteSpan(startIndex: start, endIndex: i + 1, inner: inner))
                        openStart = nil
                    }
                } else if let nestedClose = closingQuote(for: ch), ch != "\"" {
                    // 仅对不同配对引号支持嵌套（例如 `「…『…』…」` 或 `“…‘…’…”`）
                    if !stack.contains(nestedClose) {
                        stack.append(nestedClose)
                    }
                } else if let matchDepth = stack.lastIndex(of: ch) {
                    // 容错：内层引号缺闭合时，遇到外层闭合引号立即收束，避免吞掉整段后文
                    stack.removeSubrange(matchDepth..<stack.count)
                    if stack.isEmpty, let start = openStart {
                        let inner = (start + 1 < i) ? String(chars[(start + 1)..<i]) : ""
                        spans.append(QuoteSpan(startIndex: start, endIndex: i + 1, inner: inner))
                        openStart = nil
                    }
                }
            }
        }
        return spans
    }

    // MARK: - True-Dialogue Classifier

    private static func isTrueDialogue(
        inner: String,
        prefix: String,
        suffix: String,
        isWholeParagraph: Bool
    ) -> Bool {
        let trimmedInner = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInner.isEmpty, containsReadable(trimmedInner) else { return false }

        if isWholeParagraph {
            return true
        }

        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)

        // 若引号后紧跟定语/指代/声响量词（如“玄铁令”三个字、“砰”的一声、“剑圣”的老人），属于叙述行内引用，绝不拆成对话
        if nominalizerSuffixPrefixes.contains(where: { trimmedSuffix.hasPrefix($0) }) {
            return false
        }

        // 若引号后紧跟逗号/顿号/分号/右括号（如“说着‘你以为……’，随即拔剑”或“他心想：『不行』，不能这么做”），
        // 拆出会在后段残留前导逗号并生硬打断句流，保留在原叙述段中更自然。
        if let firstSuffix = trimmedSuffix.first, "，,、；;）)".contains(firstSuffix) {
            return false
        }

        let precededByColon = trimmedPrefix.hasSuffix("：") || trimmedPrefix.hasSuffix(":")

        // 1. 冒号引导的对白（如“刘盈笑道：‘阿父莫急……’”）
        if precededByColon {
            return true
        }

        // 2. 说话动词 + 逗号引导（如“‘走吧！’他挥手道，‘别让大人久等了。’”）
        if let regex = speechVerbCommaRegex {
            let ns = trimmedPrefix as NSString
            if regex.firstMatch(in: trimmedPrefix, range: NSRange(location: 0, length: ns.length)) != nil {
                if containsSentencePunct(trimmedInner) || trimmedInner.count >= 4 {
                    return true
                }
            }
        }

        // 3. 段首或句末之后紧接的完整对白（如“‘真的吗？’她问道。”或“他推开门。‘谁？’”）
        let startsAtSentenceBoundary = trimmedPrefix.isEmpty
            || trimmedPrefix.last.map({ "。！？!?…—”」』".contains($0) }) == true
        if startsAtSentenceBoundary {
            if let lastInner = trimmedInner.last, "。！？!?…—，,".contains(lastInner) {
                return true
            }
            if containsSentencePunct(trimmedInner) {
                return true
            }
        }

        return false
    }

    private static func containsReadable(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || CharacterSet.alphanumerics.contains(scalar)
        }
    }

    private static func containsSentencePunct(_ text: String) -> Bool {
        text.contains(where: { "。！？!?…—".contains($0) })
    }

    private static func inferSpeaker(from narration: String) -> String? {
        guard let regex = speakerPrefixRegex else { return nil }
        let ns = narration as NSString
        guard let m = regex.firstMatch(in: narration, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}
