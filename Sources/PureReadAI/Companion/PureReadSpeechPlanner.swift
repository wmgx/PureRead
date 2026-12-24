import Foundation

public enum PureReadSpeechLevel: Int, Codable, CaseIterable, Sendable {
    case original, clean, concise, brief

    public func skips(_ threshold: Self) -> Bool {
        rawValue >= threshold.rawValue
    }
}

/// AI 精读/精听略读与简述的激进程度：控制 Prompt 标注倾向与解析过滤阈值。
public enum PureReadSpeechAggressiveness: String, Codable, CaseIterable, Sendable {
    case conservative
    case balanced
    case aggressive
    case extreme
}

/// 单个朗读片段的 AI 朗读方案：送 TTS 的文本、句后停顿、韵律微调。只影响"读出来的声音"，不改显示文本与进度偏移。
public struct PureReadSpeechPlan: Sendable, Hashable {
    /// 送给合成引擎的文本（已做错别字修正与多音字同音替换）。
    public var text: String
    /// 片段读完后的停顿（秒）。
    public var pauseAfter: TimeInterval
    /// 语速微调（百分比，正数加快）。
    public var rateDelta: Int
    /// 音调微调（百分比，正数升高）。
    public var pitchDelta: Int

    public init(text: String, pauseAfter: TimeInterval, rateDelta: Int = 0, pitchDelta: Int = 0) {
        self.text = text
        self.pauseAfter = pauseAfter
        self.rateDelta = rateDelta
        self.pitchDelta = pitchDelta
    }
}

/// 听书逐片段预处理：噪声跳过、错字修正、多音字替换、停顿与情绪韵律近似。
public enum PureReadSpeechPlanner {
    /// 标注和播放共用同一套段号，先按自然段编号，再拆对白和长句。
    public static func paragraphs(in text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func skipLevels(in text: String, insight: PureReadChapterInsight?) -> [Int: PureReadSpeechLevel] {
        let marks = insight?.matchesSpeechSource(text) == true ? insight : nil
        var levels = marks?.speechCuts ?? [:]
        let markers = ["求月票", "求推荐票", "求订阅", "求打赏", "求收藏", "投月票", "投推荐票", "本章完", "未完待续"]
        for (index, paragraph) in paragraphs(in: text).enumerated() {
            guard !paragraph.contains(where: { "“”「」『』".contains($0) }) else { continue }
            let clutter = paragraph.count <= 48 && markers.contains(where: paragraph.hasPrefix)
                && !paragraph.dropLast().contains(where: { "。！？!?".contains($0) })
            if clutter || isNoise(paragraph, insight: marks) { levels[index] = .clean }
        }
        return levels
    }

    /// - Parameters:
    ///   - spoken: 现有管线产出的朗读文本（可能已应用用户读音规则）。
    ///   - display: 对应的原文片段（用于噪声识别、停顿判断与对话命中）。
    ///   - isParagraphEnd: 是否为段落最后一个片段。
    /// - Returns: nil 表示该片段是噪声，应跳过不读（调用方仍推进进度）。
    public static func plan(
        spoken: String,
        display: String,
        isParagraphEnd: Bool,
        insight: PureReadChapterInsight?,
        skipClutter: Bool = true,
        emotionMinConfidence: Double = 0.75
    ) -> PureReadSpeechPlan? {
        if skipClutter && isNoise(display, insight: insight) { return nil }
        var text = spoken
        for phrase in insight?.pauseAfterPhrases ?? [] {
            guard let match = text.range(of: phrase), match.upperBound < text.endIndex,
                  text[match.upperBound].isLetter else { continue }
            text.insert("，", at: match.upperBound)
        }
        for fix in insight?.typoFixes ?? [] where !fix.wrong.isEmpty {
            text = text.replacingOccurrences(of: fix.wrong, with: fix.right)
        }
        text = PureReadTTSShaper.applyPolyphones(text, insight: insight)
        let pause = PureReadTTSShaper.pause(after: display, isParagraphEnd: isParagraphEnd)
        guard let hit = PureReadTTSShaper.dialogue(for: display, insight: insight, minConfidence: emotionMinConfidence) else {
            return PureReadSpeechPlan(text: text, pauseAfter: pause)
        }
        let prosody = PureReadTTSShaper.prosody(for: hit.emotion)
        return PureReadSpeechPlan(text: text, pauseAfter: pause, rateDelta: prosody.rate, pitchDelta: prosody.pitch)
    }

    /// 片段是否命中章节笔记里的噪声段落（广告、求票等）。
    public static func isNoise(_ display: String, insight: PureReadChapterInsight?) -> Bool {
        guard let noise = insight?.noiseParagraphs, !noise.isEmpty else { return false }
        let trimmed = display.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return noise.contains { marker in
            let m = marker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !m.isEmpty else { return false }
            // 只跳过整段或完整噪声段被切出的片段，旧笔记仅有前缀时保留混合正文。
            if trimmed.hasPrefix(m) {
                let rest = trimmed.dropFirst(m.count)
                let tail = rest.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                if tail.isEmpty { return true }
                let appeals = ["请支持", "求票", "求月票", "求推荐", "求收藏", "求订阅", "求打赏"]
                return tail.count <= 12 && appeals.contains { tail.hasPrefix($0) }
                    && !tail.contains(where: { $0.isPunctuation })
            }
            return trimmed.count >= 12 && m.contains(trimmed)
        }
    }
}
