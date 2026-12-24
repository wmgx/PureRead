import Foundation

// MARK: - 正文清洗

public enum PureReadTextCleaner {
    /// 按章节笔记清洗正文：删除噪声段落、替换错别字。只作用于给 TTS 和显示的文本，不改原始缓存。
    public static func clean(_ text: String, insight: PureReadChapterInsight?) -> String {
        guard let insight, !(insight.noiseParagraphs.isEmpty && insight.typoFixes.isEmpty) else { return text }
        var paragraphs = text.components(separatedBy: "\n")
        if !insight.noiseParagraphs.isEmpty {
            paragraphs = paragraphs.filter { para in
                let trimmed = para.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return true }
                return !PureReadSpeechPlanner.isNoise(trimmed, insight: insight)
            }
        }
        var result = paragraphs.joined(separator: "\n")
        for fix in insight.typoFixes {
            result = result.replacingOccurrences(of: fix.wrong, with: fix.right)
        }
        return result
    }
}

// MARK: - TTS 文本整形

public enum PureReadTTSShaper {
    /// 一段送给 TTS 的文本及其后的停顿。
    public struct Segment: Sendable, Hashable {
        public var text: String
        public var pauseAfter: TimeInterval
        public var speaker: String?
        public var emotion: String?
    }

    /// 多音字同音替换（只影响朗读，不影响显示）。
    public static func applyPolyphones(_ text: String, insight: PureReadChapterInsight?) -> String {
        guard let fixes = insight?.polyphones, !fixes.isEmpty else { return text }
        var result = text
        // 长词优先，避免短词替换破坏长词。
        for fix in fixes.sorted(by: { $0.word.count > $1.word.count }) {
            result = result.replacingOccurrences(of: fix.word, with: fix.replacement)
        }
        return result
    }

    /// 根据句子内容给出合适的句后停顿：场景切换、段落结束、对话结束停得更久。
    public static func pause(after sentence: String, isParagraphEnd: Bool) -> TimeInterval {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.allSatisfy({ "*＊-—=·…~～ ".contains($0) }) { return 1.2 } // 分隔线 = 场景切换
        if isParagraphEnd { return trimmed.hasSuffix("”") || trimmed.hasSuffix("」") ? 0.5 : 0.45 }
        if trimmed.hasSuffix("……") || trimmed.hasSuffix("——") { return 0.35 }
        return 0.12
    }

    /// 找出该句对应的对话说话人（基于预处理结果，低置信度回落旁白）。
    public static func dialogue(for sentence: String, insight: PureReadChapterInsight?, minConfidence: Double = 0.75) -> PureReadDialogueSpeaker? {
        guard let dialogues = insight?.dialogues, !dialogues.isEmpty else { return nil }
        let normalized = sentence.trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}“”「」\"'"))
        guard let hit = dialogues.first(where: { normalized.hasPrefix($0.quote) || sentence.contains($0.quote) }) else { return nil }
        return hit.confidence >= minConfidence && hit.speaker != "旁白" ? hit : nil
    }

    /// 情绪 → 语速/音调近似（Edge 免费接口不支持情绪风格，只能用韵律近似）。返回 (rate%, pitch%)。
    public static func prosody(for emotion: String?) -> (rate: Int, pitch: Int) {
        switch emotion ?? "" {
        case "愤怒": return (8, 4)
        case "开心": return (5, 5)
        case "悲伤": return (-10, -4)
        case "惊讶": return (5, 8)
        case "紧张": return (10, 2)
        case "低语": return (-12, -6)
        case "嘲讽": return (-4, 3)
        default: return (0, 0)
        }
    }
}

// MARK: - 听书确认进度与睡着判定

/// 听书时"播放位置"不等于"真正听到的位置"。这里记录用户交互，推断确认进度。
public struct PureReadListeningRecord: Codable, Hashable, Sendable {
    public enum StopReason: String, Codable, Sendable {
        case userPaused, sleepTimer, finished, interrupted
    }

    public var bookKey: String
    /// 最后一次用户交互（播放、暂停、拖动、切章、亮屏操作）时的位置与时间。
    public var lastInteractionAnchor: PureReadReadingAnchor
    public var lastInteractionAt: Date
    public var lastInteractionSentence: String
    /// 播放停止时的位置与时间。
    public var stopAnchor: PureReadReadingAnchor?
    public var stoppedAt: Date?
    public var stopReason: StopReason?
    /// 用户已处理过本次提示。
    public var acknowledged: Bool

    public init(bookKey: String, anchor: PureReadReadingAnchor, sentence: String, at date: Date) {
        self.bookKey = bookKey
        self.lastInteractionAnchor = anchor
        self.lastInteractionAt = date
        self.lastInteractionSentence = sentence
        self.acknowledged = false
    }

    /// 睡眠定时自然结束，且结束前已持续一段时间无任何交互 → 可能睡着了。
    public func likelyFellAsleep(minIdle: TimeInterval = 10 * 60) -> Bool {
        guard !acknowledged, stopReason == .sleepTimer, let stoppedAt, let stopAnchor else { return false }
        guard stopAnchor != lastInteractionAnchor else { return false }
        return stoppedAt.timeIntervalSince(lastInteractionAt) >= minIdle
    }
}

public final class PureReadListeningTracker: @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = NSLock()
    private static let keyPrefix = "pureread.listening.record."

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func record(bookKey: String) -> PureReadListeningRecord? {
        lock.lock(); defer { lock.unlock() }
        guard let data = defaults.data(forKey: Self.keyPrefix + bookKey) else { return nil }
        return try? JSONDecoder().decode(PureReadListeningRecord.self, from: data)
    }

    /// 用户主动操作（开始播放、暂停、拖动、切章、点按控制）。
    public func noteInteraction(bookKey: String, anchor: PureReadReadingAnchor, sentence: String, at date: Date = Date()) {
        update(bookKey) { record in
            var r = record ?? PureReadListeningRecord(bookKey: bookKey, anchor: anchor, sentence: sentence, at: date)
            r.lastInteractionAnchor = anchor
            r.lastInteractionAt = date
            r.lastInteractionSentence = sentence
            r.stopAnchor = nil
            r.stoppedAt = nil
            r.stopReason = nil
            r.acknowledged = false
            return r
        }
    }

    /// 播放停止（包括睡眠定时结束）。用户暂停也算交互。
    public func noteStop(bookKey: String, anchor: PureReadReadingAnchor, sentence: String, reason: PureReadListeningRecord.StopReason, at date: Date = Date()) {
        if reason == .userPaused {
            noteInteraction(bookKey: bookKey, anchor: anchor, sentence: sentence, at: date)
            return
        }
        update(bookKey) { record in
            guard var r = record else { return nil }
            r.stopAnchor = anchor
            r.stoppedAt = date
            r.stopReason = reason
            r.acknowledged = false
            return r
        }
    }

    public func acknowledge(bookKey: String) {
        update(bookKey) { record in
            guard var r = record else { return nil }
            r.acknowledged = true
            return r
        }
    }

    private func update(_ bookKey: String, _ transform: (PureReadListeningRecord?) -> PureReadListeningRecord?) {
        lock.lock(); defer { lock.unlock() }
        let key = Self.keyPrefix + bookKey
        let current = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PureReadListeningRecord.self, from: $0) }
        guard let next = transform(current), let data = try? JSONEncoder().encode(next) else { return }
        defaults.set(data, forKey: key)
    }
}
