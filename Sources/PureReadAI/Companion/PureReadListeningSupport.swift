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

    /// 多音字同音替换（只影响朗读，不影响显示）：
    /// - 采用单趟最长匹配非重叠替换，彻底杜绝短词覆盖长词结果或级联串改；
    /// - 支持合并跨章继承的本书一致读音，且本章语境读音优先于前文继承读音。
    public static func applyPolyphones(
        _ text: String,
        insight: PureReadChapterInsight?,
        inherited: [PureReadPolyphoneFix] = []
    ) -> String {
        var merged: [PureReadPolyphoneFix] = []
        var seenWords = Set<String>()
        for fix in (insight?.polyphones ?? []) where !fix.word.isEmpty {
            if seenWords.insert(fix.word).inserted {
                merged.append(fix)
            }
        }
        for fix in inherited where !fix.word.isEmpty {
            if seenWords.insert(fix.word).inserted {
                merged.append(fix)
            }
        }
        return applyPolyphoneFixes(text, fixes: merged)
    }

    /// 单趟最长匹配非重叠多音字替换（O(n) 首字分桶）。
    public static func applyPolyphoneFixes(_ text: String, fixes: [PureReadPolyphoneFix]) -> String {
        guard !text.isEmpty, !fixes.isEmpty else { return text }
        var buckets: [Character: [(chars: [Character], replacement: String)]] = [:]
        var seen = Set<String>()
        for fix in fixes where !fix.word.isEmpty {
            guard seen.insert(fix.word).inserted else { continue }
            let chars = Array(fix.word)
            guard let first = chars.first else { continue }
            buckets[first, default: []].append((chars, fix.replacement))
        }
        guard !buckets.isEmpty else { return text }
        for key in buckets.keys {
            buckets[key]?.sort { $0.chars.count > $1.chars.count }
        }

        let input = Array(text)
        var output = ""
        output.reserveCapacity(text.count)
        var i = 0
        while i < input.count {
            if let candidates = buckets[input[i]] {
                var matched: (len: Int, replacement: String)?
                for candidate in candidates {
                    let len = candidate.chars.count
                    guard i + len <= input.count else { continue }
                    var allMatch = true
                    for offset in 1..<len {
                        if input[i + offset] != candidate.chars[offset] {
                            allMatch = false
                            break
                        }
                    }
                    if allMatch {
                        matched = (len, candidate.replacement)
                        break
                    }
                }
                if let matched {
                    output.append(matched.replacement)
                    i += matched.len
                    continue
                }
            }
            output.append(input[i])
            i += 1
        }
        return output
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
    /// 当开启分角色标注（全章对白入库）时，优先在有实际情绪韵律且达阈值的条目中按“开头优先 + 更长 quote 优先”匹配，避免平静条目遮蔽强情绪对白；关闭时行为完全不变。
    public static func dialogue(for sentence: String, insight: PureReadChapterInsight?, minConfidence: Double = 0.75) -> PureReadDialogueSpeaker? {
        guard let dialogues = insight?.dialogues, !dialogues.isEmpty else { return nil }
        let normalized = sentence.trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}“”「」『』\"'"))
        if insight?.roleDialoguesAnalyzed != true {
            guard let hit = dialogues.first(where: { normalized.hasPrefix($0.quote) || sentence.contains($0.quote) }) else { return nil }
            return hit.confidence >= minConfidence && hit.speaker != "旁白" ? hit : nil
        }
        var best: (entry: PureReadDialogueSpeaker, isPrefix: Bool, quoteLen: Int)?
        for entry in dialogues {
            guard entry.confidence >= minConfidence, entry.speaker != "旁白" else { continue }
            guard prosody(for: entry.emotion) != (0, 0) else { continue }
            let normalizedQuote = entry.quote.trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}“”「」『』\"'"))
            guard !normalizedQuote.isEmpty else { continue }
            let isPrefix = normalized.hasPrefix(normalizedQuote)
            guard isPrefix || sentence.contains(entry.quote) else { continue }
            let len = normalizedQuote.count
            if let current = best {
                if (isPrefix && !current.isPrefix) || (isPrefix == current.isPrefix && len > current.quoteLen) {
                    best = (entry, isPrefix, len)
                }
            } else {
                best = (entry, isPrefix, len)
            }
        }
        return best?.entry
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

    /// 听书无交互空闲阈值（10 分钟），供睡着判定、伴读防剧透与长空闲暂停共用。
    public static let idleThreshold: TimeInterval = 10 * 60

    public init(bookKey: String, anchor: PureReadReadingAnchor, sentence: String, at date: Date) {
        self.bookKey = bookKey
        self.lastInteractionAnchor = anchor
        self.lastInteractionAt = date
        self.lastInteractionSentence = sentence
        self.acknowledged = false
    }

    /// 睡眠定时自然结束，且结束前已持续一段时间无任何交互 → 可能睡着了。
    public func likelyFellAsleep(minIdle: TimeInterval = PureReadListeningRecord.idleThreshold) -> Bool {
        guard !acknowledged, stopReason == .sleepTimer, let stoppedAt, let stopAnchor else { return false }
        guard stopAnchor != lastInteractionAnchor else { return false }
        return stoppedAt.timeIntervalSince(lastInteractionAt) >= minIdle
    }

    /// 听书自动跟读期间，若距上次用户交互已达阈值且确认位置早于当前锚点，则返回确认锚点以防剧透；否则维持现状。
    /// 除正在播放外，也覆盖定时停播、长空闲后用户先点暂停或系统中断停止且尚未确认（!acknowledged）的场景。
    public func confirmedAnchorForCompanion(
        currentAnchor: PureReadReadingAnchor,
        isPlaying: Bool,
        followsPlayback: Bool,
        now: Date = Date(),
        minIdle: TimeInterval = PureReadListeningRecord.idleThreshold
    ) -> PureReadReadingAnchor? {
        guard followsPlayback else { return nil }
        let hasUnacknowledgedStop = stoppedAt != nil && !acknowledged
        guard isPlaying || hasUnacknowledgedStop else { return nil }
        let referenceTime = stoppedAt ?? now
        guard referenceTime.timeIntervalSince(lastInteractionAt) >= minIdle else { return nil }
        guard (lastInteractionAnchor.chapterIndex, lastInteractionAnchor.charOffset)
            < (currentAnchor.chapterIndex, currentAnchor.charOffset) else { return nil }
        return lastInteractionAnchor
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

    /// 播放停止（包括睡眠定时结束、用户暂停、播完与系统中断）。
    /// 用户暂停在空闲不足 10 分钟或无既有记录时视为确认交互；空闲 ≥ 10 分钟时只记停止点，不推进 lastInteraction*。
    public func noteStop(bookKey: String, anchor: PureReadReadingAnchor, sentence: String, reason: PureReadListeningRecord.StopReason, at date: Date = Date()) {
        update(bookKey) { record in
            if reason == .userPaused {
                if var existing = record,
                   date.timeIntervalSince(existing.lastInteractionAt) >= PureReadListeningRecord.idleThreshold {
                    existing.stopAnchor = anchor
                    existing.stoppedAt = date
                    existing.stopReason = .userPaused
                    existing.acknowledged = false
                    return existing
                }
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
            guard var r = record else { return nil }
            r.stopAnchor = anchor
            r.stoppedAt = date
            r.stopReason = reason
            r.acknowledged = false
            return r
        }
    }

    /// 系统中断结束后自动恢复播放：仅清除停止态，不推进 lastInteraction*，避免睡着期间误确认。
    public func clearStop(bookKey: String) {
        update(bookKey) { record in
            guard var r = record else { return nil }
            r.stopAnchor = nil
            r.stoppedAt = nil
            r.stopReason = nil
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
