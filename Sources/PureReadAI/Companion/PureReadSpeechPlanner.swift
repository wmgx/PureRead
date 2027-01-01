import Foundation

/// 精读 / 精听唯一的档位。
public enum PureReadSpeechMode: String, Codable, CaseIterable, Sendable {
    /// 只跳过广告和求票。
    case full
    /// 略去重复、客套与注水对白，保留剧情和人物。
    case concise
    /// 只讲剧情推进，长段落与对白合并成简述。
    case fast

    public func skips(_ cut: PureReadSpeechCut) -> Bool {
        cut == .clutter || self != .full
    }
}

/// 可略过段落的类别：与正文无关的内容，或正文里的注水。
public enum PureReadSpeechCut: Int, Codable, Sendable {
    case clutter = 1, padding

    /// 旧版标注还分“次要细节”（3），现统一视为注水。
    public init(from decoder: Decoder) throws {
        self = try decoder.singleValueContainer().decode(Int.self) == Self.clutter.rawValue ? .clutter : .padding
    }
}

/// 单本书的 AI 精读 / 精听配置：同一本书内阅读与听书共用，各书相互独立、不设全局开关。
public struct PureReadBookSpeechSettings: Codable, Hashable, Sendable {
    public var mode: PureReadSpeechMode
    public var aiOptimizationEnabled: Bool

    public static let `default` = PureReadBookSpeechSettings()

    public init(mode: PureReadSpeechMode = .full, aiOptimizationEnabled: Bool = true) {
        self.mode = mode
        self.aiOptimizationEnabled = aiOptimizationEnabled
    }

    private enum CodingKeys: String, CodingKey { case mode, aiOptimizationEnabled }
    private enum LegacyKeys: String, CodingKey { case level, aggressiveness }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        aiOptimizationEnabled = try fields.decodeIfPresent(Bool.self, forKey: .aiOptimizationEnabled) ?? true
        if let mode = try fields.decodeIfPresent(PureReadSpeechMode.self, forKey: .mode) {
            self.mode = mode
            return
        }
        // 旧版由档位（0 原文、1 去杂、2 精简、3 速读）和力度两项组成。
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let level = try legacy.decodeIfPresent(Int.self, forKey: .level) ?? 1
        let strength = try legacy.decodeIfPresent(String.self, forKey: .aggressiveness) ?? "balanced"
        if level <= 1 {
            mode = .full
        } else {
            mode = level == 3 && ["aggressive", "extreme"].contains(strength) ? .fast : .concise
        }
    }
}

/// 按书籍主键（`companionBookKey`）持久化精读 / 精听配置。
public enum PureReadBookSpeechSettingsStorage {
    public static let userDefaultsKey = "pureread.bookSpeechSettings.v1"

    public static func loadAll(from defaults: UserDefaults = .standard) -> [String: PureReadBookSpeechSettings] {
        guard let data = defaults.data(forKey: userDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: PureReadBookSpeechSettings].self, from: data) else {
            return [:]
        }
        return decoded
    }

    public static func saveAll(_ map: [String: PureReadBookSpeechSettings], to defaults: UserDefaults = .standard) {
        if map.isEmpty {
            defaults.removeObject(forKey: userDefaultsKey)
            return
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: userDefaultsKey)
        }
    }

    public static func settings(
        for bookKey: String,
        in map: [String: PureReadBookSpeechSettings]
    ) -> PureReadBookSpeechSettings {
        let normalized = bookKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return .default }
        return map[normalized] ?? .default
    }

    @discardableResult
    public static func update(
        for bookKey: String,
        in map: inout [String: PureReadBookSpeechSettings],
        mutate: (inout PureReadBookSpeechSettings) -> Void
    ) -> (old: PureReadBookSpeechSettings, new: PureReadBookSpeechSettings) {
        let normalized = bookKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return (.default, .default) }
        let old = map[normalized] ?? .default
        var updated = old
        mutate(&updated)
        if updated == .default {
            map.removeValue(forKey: normalized)
        } else {
            map[normalized] = updated
        }
        return (old, updated)
    }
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

    public static func cuts(in text: String, insight: PureReadChapterInsight?) -> [Int: PureReadSpeechCut] {
        let marks = insight?.matchesSpeechSource(text) == true ? insight : nil
        var cuts = marks?.speechCuts ?? [:]
        let markers = ["求月票", "求推荐票", "求订阅", "求打赏", "求收藏", "投月票", "投推荐票", "本章完", "未完待续"]
        for (index, paragraph) in paragraphs(in: text).enumerated() {
            guard !paragraph.contains(where: { "“”「」『』".contains($0) }) else { continue }
            let clutter = paragraph.count <= 48 && markers.contains(where: paragraph.hasPrefix)
                && !paragraph.dropLast().contains(where: { "。！？!?".contains($0) })
            if clutter || isNoise(paragraph, insight: marks) { cuts[index] = .clutter }
        }
        return cuts
    }

    /// - Parameters:
    ///   - spoken: 现有管线产出的朗读文本（未应用手动规则或已准备好的文本）。
    ///   - display: 对应的原文片段（用于噪声识别、停顿判断与对话命中）。
    ///   - isParagraphEnd: 是否为段落最后一个片段。
    ///   - inheritedPolyphones: 本书前文一致读音（优先级低于本章 `insight.polyphones`）。
    ///   - applyPolyphones: 若调用方在外部用统一四级纠音引擎处理多音字，可设为 `false` 避免重复/乱序替换。
    /// - Returns: nil 表示该片段是噪声，应跳过不读（调用方仍推进进度）。
    public static func plan(
        spoken: String,
        display: String,
        isParagraphEnd: Bool,
        insight: PureReadChapterInsight?,
        skipClutter: Bool = true,
        emotionMinConfidence: Double = 0.75,
        inheritedPolyphones: [PureReadPolyphoneFix] = [],
        applyPolyphones: Bool = true
    ) -> PureReadSpeechPlan? {
        if skipClutter && isNoise(display, insight: insight) { return nil }
        var text = spoken
        let pauseBlockedNext = CharacterSet(charactersIn: "。！？；!?;…，,、：:—–”’」』）】》\"')]")
        for phrase in insight?.pauseAfterPhrases ?? [] {
            guard let match = text.range(of: phrase), match.upperBound < text.endIndex else { continue }
            let nextChar = text[match.upperBound]
            guard !nextChar.isWhitespace, !nextChar.isNewline,
                  !nextChar.unicodeScalars.allSatisfy({ pauseBlockedNext.contains($0) }) else { continue }
            text.insert("，", at: match.upperBound)
        }
        for fix in insight?.typoFixes ?? [] where !fix.wrong.isEmpty {
            text = text.replacingOccurrences(of: fix.wrong, with: fix.right)
        }
        if applyPolyphones {
            text = PureReadTTSShaper.applyPolyphones(text, insight: insight, inherited: inheritedPolyphones)
        }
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
