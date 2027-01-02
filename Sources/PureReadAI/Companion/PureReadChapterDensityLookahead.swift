import Foundation

/// 独立存储的前瞻章节密度评估（防剧透：只存密度和正文指纹，绝不存剧情要点）。
public struct PureReadDensityAssessment: Codable, Hashable, Sendable {
    public var chapterIndex: Int
    public var density: PureReadChapterDensity
    public var sourceFingerprint: String
    public var evaluatedAt: Date

    public init(
        chapterIndex: Int,
        density: PureReadChapterDensity,
        sourceFingerprint: String,
        evaluatedAt: Date = Date()
    ) {
        self.chapterIndex = chapterIndex
        self.density = density
        self.sourceFingerprint = sourceFingerprint
        self.evaluatedAt = evaluatedAt
    }
}

/// 从当前章下一章起连续 N≥1 章均为低密度的提示信息。
public struct PureReadLowDensityRun: Equatable, Hashable, Sendable {
    /// 当前所在章节（0-based）。
    public let afterChapter: Int
    /// 连续水章起始章（afterChapter + 1，0-based）。
    public let startChapter: Int
    /// 连续低密度章节数（>= 1）。
    public let count: Int
    /// 跳过本段水章后的目标章（startChapter + count，0-based）。
    public let targetChapter: Int
    /// 目标章是否存在（targetChapter < totalChapters）。
    public let hasTargetChapter: Bool

    public var dismissalKey: String {
        "\(startChapter)-\(count)"
    }

    public init(
        afterChapter: Int,
        startChapter: Int,
        count: Int,
        targetChapter: Int,
        hasTargetChapter: Bool
    ) {
        self.afterChapter = afterChapter
        self.startChapter = startChapter
        self.count = count
        self.targetChapter = targetChapter
        self.hasTargetChapter = hasTargetChapter
    }
}

/// 章节信息密度前瞻评估与连续低密度段计算。
public enum PureReadChapterDensityEvaluator {
    /// 设置开关 UserDefaults 键（默认关闭）。
    public static let settingDefaultsKey = "pureread.aiLowDensityHintEnabled"
    /// 进入第 N 章时前瞻评估的后续章节数（N+1…N+3）。
    public static let lookaheadChaptersCount = 3
    /// 听书页现有倍速档位（用于「加速听」挑选合适档位）。
    public static let speedBoostPresets: [Double] = [0.8, 1.0, 1.2, 1.4, 1.6, 1.8, 2.0]

    public static func buildPrompt(
        bookTitle: String,
        chapterTitle: String,
        chapterText: String
    ) -> (system: String, user: String) {
        let system = """
        评估给定章节的信息密度，只输出一个 JSON 对象：{"density":"low|normal|high"}，不要输出任何其他文字。
        规则：
        - low：本章几乎没有推进主线、没有新的关键人物、新设定、关键线索或转折；拿不准一律给 normal。
        - normal：正常推进情节或交代必要信息。
        - high：信息密集，包含重要转折、关键人物出场或核心设定揭露。
        - 只输出密度标签，不要输出摘要、要点或评论。
        """
        let body = String(chapterText.prefix(PureReadChapterPreprocessor.maxChapterChars))
        let user = """
        书名：《\(bookTitle)》
        章节：\(chapterTitle)

        正文：
        \(body)
        """
        return (system, user)
    }

    public static func parse(_ response: String) -> PureReadChapterDensity? {
        guard let obj = PureReadLooseJSON.object(in: response) else { return nil }
        return PureReadChapterDensity(rawValue: PureReadLooseJSON.string(obj["density"]).lowercased())
    }

    /// 从 `chapterIndex + 1` 起计算连续 `low` 的章节段；遇到未评估（nil）或非 low 即刻截断。
    public static func consecutiveLowRun(
        after chapterIndex: Int,
        totalChapters: Int,
        maxLookahead: Int = lookaheadChaptersCount,
        densityFor: (Int) -> PureReadChapterDensity?
    ) -> PureReadLowDensityRun? {
        guard chapterIndex >= 0, totalChapters > 0, maxLookahead > 0 else { return nil }
        let start = chapterIndex + 1
        var count = 0
        for offset in 0..<maxLookahead {
            let idx = start + offset
            guard idx < totalChapters else { break }
            guard let density = densityFor(idx), density == .low else { break }
            count += 1
        }
        guard count >= 1 else { return nil }
        let target = start + count
        return PureReadLowDensityRun(
            afterChapter: chapterIndex,
            startChapter: start,
            count: count,
            targetChapter: target,
            hasTargetChapter: target < totalChapters
        )
    }

    /// 从现有听书倍速档位中挑选高于当前语速的合适档位；已在最高档位时返回 nil。
    public static func recommendedBoostRate(from currentRate: Double) -> Double? {
        let minTarget = max(currentRate + 0.35, 1.6)
        if let picked = speedBoostPresets.first(where: { $0 >= minTarget - 0.001 }) {
            return picked > currentRate + 0.05 ? picked : nil
        }
        if let highest = speedBoostPresets.last, highest > currentRate + 0.05 {
            return highest
        }
        return nil
    }
}
