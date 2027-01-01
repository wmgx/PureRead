import Foundation

/// 伴读的公共规则：以已读原文为准、来源分层标注。
public enum PureReadCompanionRules {
    /// 原文引用放到末尾引用区，正文只放角标（界面默认收起引用区）。
    public static let citationRule = """
    需要引用书中原句作为依据时，正文里不要贴原句，只在相应位置写角标 [^1]、[^2]……；
    在回答最后另起一行写「\(PureReadCitedAnswer.sectionMarker)」，之后每行一条：[^编号] [C章节索引] 章节名｜原句。沿用材料的零基索引，例如 [^1] [C0] 第一章｜原句（原句照抄，不超过 60 字）。
    没有引用就不要写引用区。最多 5 条。
    """

    /// 问答末尾顺带给出 2～3 条简短「猜你想问」追问建议（零额外请求）。
    public static let followUpRule = """
    回答与引用区全部结束后，另起一行写「\(PureReadCitedAnswer.followUpMarker)」，给出 2～3 条读者此刻最可能继续追问的简短问题（每行一条，不超过 18 字，只围绕已读内容，严禁剧透或暗示后续情节）。
    """

    static let toolEvidenceRule = """
    每条书内事实都须有已读原文支持，在正文相应位置写 [^编号]。正文只转述，逐字照抄的连续原句按引用格式放到末尾，不另加引号、省略号或标点。让同一出处支撑段内相关事实，最多五条出处。章节笔记和人物出场记录只用于定位，不能当作原文引用。
    核对事情进展。只有原文明示已经发生才可以写成既成事实。仅有要求、打算、资格或预期时写明该状态。没有原文支持时直接说明，不能补写。
    已给原文足够时直接作答。若还缺证据，较早的剧情先并行调用 search_notes 和 search_text 定位章节，原文用词不确定时换几种说法一起搜，再用 read_passage 核对，最后按需绘图。独立的查询并行发出，最多三轮，不重复相同调用，调用前不输出正文。没有笔记时直接查原文。指定第 N 章时优先读取索引 N−1 的原文。找原句可搜有区分度的短语，或用 read_passage 读取指定章的多个偏移。偏移按字数从零计。
    """

    public static func system(
        bookTitle: String,
        genre: PureReadBookGenre?,
        anchorTitle: String,
        allowSpeculation: Bool
    ) -> String {
        let genre = genre ?? .other
        var lines = [
            "你是读者阅读《\(bookTitle)》时的伴读助手，用简洁自然的中文回答。",
            "读者当前进度：「\(anchorTitle)」。下面提供的原文和笔记都在读者已读范围内。",
        ]
        if genre.guardsSpoilers {
            lines.append("只依据提供的已读内容谈论剧情；不要使用你可能知道的本书后续情节，也不要暗示后面会发生什么。")
        }
        lines.append(genre.realWorldPolicy)
        lines.append("回答优先围绕读者最近读到的内容。")
        lines.append(citationRule)
        lines.append("材料中找不到依据时直说\"已读内容里没有提到\"，不要编造。")
        if allowSpeculation {
            lines.append("可以给出合理推测，但必须以【推测】开头单独成句，并且推测只能基于已读内容。")
        } else {
            lines.append("不要做推测。")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 续读回顾

public enum PureReadRecapTier: String, Sendable, CaseIterable {
    /// 几小时内：一两句。
    case brief
    /// 几天：最近几章。
    case recent
    /// 几周以上：主线 + 人物 + 最近。
    case full

    public static func forGap(_ gap: TimeInterval) -> PureReadRecapTier {
        switch gap {
        case ..<(6 * 3600): return .brief
        case ..<(10 * 86400): return .recent
        default: return .full
        }
    }

    public var displayName: String {
        switch self {
        case .brief: return "简短回顾"
        case .recent: return "最近几章"
        case .full: return "完整回顾"
        }
    }
}

public enum PureReadRecapPlanner {
    static func recentEvidence(
        source: PureReadChapterSource, anchor: PureReadReadingAnchor,
        tier: PureReadRecapTier, currentChapterText: String?
    ) async -> [PureReadAnchoredContext.Segment] {
        let budget: Int
        switch tier {
        case .brief: budget = 4_000
        case .recent: budget = 12_000
        case .full: budget = 8_000
        }
        return await PureReadAnchoredContext.recentText(
            source: source, anchor: anchor, budget: budget, currentChapterText: currentChapterText
        )
    }

    public static func build(
        source: PureReadChapterSource,
        anchor: PureReadReadingAnchor,
        tier: PureReadRecapTier,
        genre: PureReadBookGenre?,
        insights: [PureReadChapterInsight],
        currentChapterText: String?,
        recentEvidence: [PureReadAnchoredContext.Segment]? = nil
    ) async -> (system: String, user: String) {
        // 当前章的笔记覆盖整章，可能包含未读部分，必须排除。
        let readInsights = insights.filter { $0.chapterIndex < anchor.chapterIndex && source.isRead($0.chapterIndex, at: anchor) }
        var system = PureReadCompanionRules.system(
            bookTitle: source.bookTitle,
            genre: genre,
            anchorTitle: source.title(anchor.chapterIndex),
            allowSpeculation: false
        )
        system += "\n先说读者停下时谁想做什么、遇到了什么阻碍。只补理解眼前这段所需的旧事，明确区分计划和结果。材料不足时略过相应项，不凑字数或人数。"
        if tier != .brief {
            system += "\n材料含已读原文时，必须为至少一项回顾要点附上角标和末尾【引用】区。从原文连续摘录，勿补写引号、省略号或标点。"
        }
        let recent: [PureReadAnchoredContext.Segment]
        if let recentEvidence {
            recent = recentEvidence
        } else {
            recent = await Self.recentEvidence(source: source, anchor: anchor, tier: tier, currentChapterText: currentChapterText)
        }
        var parts: [String] = []
        if tier != .brief {
            // 按眼前场景找旧交集，不让久别人物被全书出场次数挤掉。
            let scene = recent.last?.text.suffix(1500) ?? ""
            let people = PureReadCharacterIndex(insights: readInsights).identities.filter { person in
                person.allNames.contains { $0.count >= 2 && scene.contains($0) }
            }
            let reminders = people.prefix(8).compactMap { person -> String? in
                guard let note = readInsights.last(where: person.appears),
                      let entry = note.characters.first(where: { person.canonicalNames.contains($0.name) }) else { return nil }
                return "【\(note.chapterTitle)】\(person.name) \(entry.identity) \(entry.actions)"
            }
            if !reminders.isEmpty { parts.append("【当前场景人物此前的记录】\n" + reminders.joined(separator: "\n")) }
        }
        let instruction: String
        switch tier {
        case .brief:
            parts.append("【最近读过的原文】\n" + PureReadAnchoredContext.render(recent))
            instruction = "读者刚离开不久。用两三句话告诉他：停在了哪个场景、刚刚发生了什么、接下来正要发生的事（只说已读内容里已经铺垫的）。不要使用标题和列表。"
        case .recent:
            let notes = PureReadAnchoredContext.renderInsights(Array(readInsights.suffix(6)), budget: 6_000, includeEvents: true)
            if !notes.isEmpty { parts.append("【前几章笔记】\n" + notes) }
            parts.append("【最近读过的原文】\n" + PureReadAnchoredContext.render(recent))
            instruction = """
            读者隔了几天回来继续读。按以下结构回顾，控制在 250 字内：
            **你停在**：一句话说明当前场景。
            **最近发生**：按时间顺序 3~5 条，重点是和当前场景直接相关的事。
            **在场人物**：当前场景的人物，每人一句（是谁、正在做什么）。
            **悬而未决**：1~3 条当前最要紧的悬念。
            """
        case .full:
            let notes = PureReadAnchoredContext.renderInsights(readInsights, budget: 80_000, includeEvents: true)
            if !notes.isEmpty { parts.append("【已读章节笔记】\n" + notes) }
            let people = topCharacters(readInsights, limit: 12)
            if !people.isEmpty { parts.append("【主要人物（按出场章节数）】\n" + people.joined(separator: "、")) }
            parts.append("【最近读过的原文】\n" + PureReadAnchoredContext.render(recent))
            instruction = """
            读者很久没读这本书了，帮他重新进入状态。按以下结构回顾，控制在 500 字内：
            **你停在**：一句话。
            **故事主线**：到目前为止的主线走到哪一步。
            **主要人物**：只写与当前困境有关的人，每人一句（身份、与主角关系、目前处境）。
            **最近发生**：和当前场景直接相关的事。
            **悬而未决**：1~3 条。
            """
        }
        parts.append("【任务】\n" + instruction)
        return (system, parts.joined(separator: "\n\n"))
    }

    static func topCharacters(_ insights: [PureReadChapterInsight], limit: Int) -> [String] {
        var counts: [String: Int] = [:]
        for insight in insights {
            for c in Set(insight.characters.map(\.name)) { counts[c, default: 0] += 1 }
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map(\.key)
    }
}
