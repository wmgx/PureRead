import Foundation

/// 问书面板的快捷问题。
public enum PureReadQuickQuestion: String, CaseIterable, Identifiable, Sendable {
    case whatJustHappened = "刚才发生了什么"
    case whoIsHere = "现在场上都有谁"
    case background = "这里的背景是什么"
    case settings = "目前已知的设定"
    case relations = "画人物关系图"
    case timeline = "梳理时间线"

    public static let bookReview = "结合已读开篇和结尾，解读主线如何收束、关键人物的选择和前后呼应。用原文核对，标出缺少依据或仍未交代的部分。不要补写跳过的章节。"

    public var id: String { rawValue }

    public var usesTools: Bool { self != .whatJustHappened }

    public var prompt: String {
        switch self {
        case .relations: return "根据眼前场景和已读原文，画出主要人物关系图。只展示有依据的联系。"
        case .timeline: return "查证与眼前场景相关的前因后果，画一条已读事件时间线，标注关键转折。"
        case .whatJustHappened: return "刚才这一段发生了什么？为什么会这样？"
        case .whoIsHere: return "当前场景里有哪些人物？各自是谁、和主角什么关系、正在做什么？"
        case .background: return "我刚读到的这部分，涉及的时代背景、制度、地名或设定是什么？帮我讲清楚。"
        case .settings: return "整理一下到目前为止书中已知的主要设定（如境界等级、势力、官职体系、地理等），用表格或分组列出，只写已读内容中出现过的。"
        }
    }
}

public struct PureReadAskTurn: Codable, Hashable, Sendable, Identifiable {
    public enum Reference: Codable, Hashable, Sendable {
        case passage(String)
        case character(String)
        case term(String)
        case highlights(Int)

        public var label: String {
            switch self {
            case .passage(let text): return text
            case .character(let name): return "人物 · \(name)"
            case .highlights(let count): return "我的划线与批注 · 最近 \(count) 条"
            case .term(let name): return "词条 · \(name)"
            }
        }
    }

    public let reference: Reference?
    public let id: UUID
    public let question: String
    public var answer: String
    public var reasoning: String?
    public var thinkingDuration: TimeInterval?
    public var attachments: [PureReadAnswerAttachment]?
    public let anchor: PureReadReadingAnchor
    public let createdAt: Date

    public init(id: UUID = UUID(), question: String, answer: String = "",
                reasoning: String? = nil, thinkingDuration: TimeInterval? = nil,
                anchor: PureReadReadingAnchor, createdAt: Date = Date(),
                attachments: [PureReadAnswerAttachment]? = nil, reference: Reference? = nil) {
        self.reference = reference
        self.id = id
        self.question = question
        self.answer = answer
        self.reasoning = reasoning
        self.thinkingDuration = thinkingDuration
        self.anchor = anchor
        self.createdAt = createdAt
    }
}

public struct PureReadAskSession: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    public var webSearchEnabled: Bool?
    public var isPinned: Bool?
    public let createdAt: Date
    public var updatedAt: Date
    public private(set) var turns: [PureReadAskTurn]

    public init(id: UUID = UUID(), title: String = "", createdAt: Date = Date(),
                updatedAt: Date? = nil, turns: [PureReadAskTurn] = [], isPinned: Bool? = nil) {
        self.id = id
        self.title = title
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.turns = turns
    }

    public var pinned: Bool { isPinned == true }

    public var displayTitle: String { title.isEmpty ? "新对话" : title }

    public func relativeUpdateLabel(now: Date = Date(), calendar: Calendar = .current) -> String {
        let elapsed = max(0, now.timeIntervalSince(updatedAt))
        if elapsed < 60 { return "刚刚" }
        if elapsed < 3_600 { return "\(Int(elapsed / 60)) 分钟前" }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: updatedAt), to: calendar.startOfDay(for: now)
        ).day ?? 0
        if days == 0 { return "\(Int(elapsed / 3_600)) 小时前" }
        if days == 1 { return "昨天" }
        if days < 7 { return "\(days) 天前" }
        let date = calendar.dateComponents([.month, .day], from: updatedAt)
        return "\(date.month ?? 1)月\(date.day ?? 1)日"
    }

    public mutating func append(_ turn: PureReadAskTurn) {
        guard !turns.contains(where: { $0.id == turn.id }) else { return }
        turns.append(turn)
        turns.sort { $0.createdAt < $1.createdAt }
        if title.isEmpty {
            let source = (turn.reference?.label ?? turn.question)
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            title = String(source.prefix(18))
        }
        updatedAt = max(updatedAt, turn.createdAt)
    }

    public mutating func replaceTurn(_ turn: PureReadAskTurn) {
        if let index = turns.firstIndex(where: { $0.id == turn.id }) {
            turns[index] = turn
        } else {
            turns.append(turn)
            turns.sort { $0.createdAt < $1.createdAt }
        }
        updatedAt = max(updatedAt, Date())
    }

    public mutating func removeTurn(id: UUID) {
        turns.removeAll { $0.id == id }
        updatedAt = Date()
    }

    public mutating func truncateTurns(from id: UUID) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        turns.removeSubrange(index...)
        updatedAt = Date()
    }
}

public struct PureReadAskHistory: Codable, Sendable {
    public var sessions: [PureReadAskSession] = []
    public var recaps: [PureReadAskTurn] = []

    public init() {}

    public func turns(in sessionID: UUID?) -> [PureReadAskTurn] {
        sessions.first { $0.id == sessionID }?.turns ?? []
    }
}

public enum PureReadAskPlanner {
    /// 固定上下文保留已读笔记。工具问答用最近原文作证据，其余由模型主动查书。
    public static func build(
        question: String,
        selection: String? = nil,
        source: PureReadChapterSource,
        anchor: PureReadReadingAnchor,
        genre: PureReadBookGenre?,
        insights: [PureReadChapterInsight],
        currentChapterText: String?,
        history: [PureReadAskTurn] = [],
        allowSpeculation: Bool = true,
        usesTools: Bool = false,
        recentEvidence: [PureReadAnchoredContext.Segment]? = nil
    ) async -> (system: String, user: String) {
        let readInsights = insights.filter { $0.chapterIndex < anchor.chapterIndex && source.isRead($0.chapterIndex, at: anchor) }
        var system = PureReadCompanionRules.system(
            bookTitle: source.bookTitle,
            genre: genre,
            anchorTitle: source.title(anchor.chapterIndex),
            allowSpeculation: allowSpeculation
        )
        var parts: [String] = []

        if usesTools {
            system += "\n" + PureReadCompanionRules.toolEvidenceRule
            if question == PureReadQuickQuestion.background.prompt {
                system += "\n围绕当前场景说明最相关的 2～3 个背景要点，回答控制在 300 字以内。"
            } else if question == PureReadQuickQuestion.settings.prompt {
                system += "\n请调用 render_settings_table 工具，按 境界/势力/官职/地理/其他 分组整理已读设定表，每条给出名称、简明说明和零基出处章节 chapterIndex，只包含已读内容。表下只写一两句简短说明。"
            } else {
                system += "\n读者要求画人物关系图、梳理时间线或整理设定表时，按需调用 render_relation_graph、render_timeline 或 render_settings_table。涉及多人关系、事件先后或体系设定时也可用图表，图下只写一两句解读。图表也只能使用已读内容。"
            }
            parts.append("【阅读锚点】章节索引 \(anchor.chapterIndex)，本章已读 \(anchor.charOffset) 字。")
        } else {
            let notes = PureReadAnchoredContext.renderInsights(readInsights, budget: selection == nil ? 8_000 : 0, includeEvents: false)
            if !notes.isEmpty { parts.append("【已读章节笔记（较早的剧情）】\n" + notes) }
        }

        if question == PureReadQuickQuestion.bookReview {
            let notes = PureReadAnchoredContext.renderInsights(readInsights, budget: 12_000, includeEvents: true)
            if !notes.isEmpty { parts.append("【已读主线线索，需核对原文】\n" + notes) }
        }
        if question == PureReadQuickQuestion.settings.prompt || question == PureReadQuickQuestion.background.prompt {
            var terms: [String] = []
            var remaining = question == PureReadQuickQuestion.settings.prompt ? 8_000 : 1_600
            var seen: Set<String> = []
            for note in readInsights.reversed() {
                for term in note.terms where seen.insert(term.term).inserted {
                    let line = "[C\(note.chapterIndex)] 【\(note.chapterTitle)】\(term.term)：\(term.explanation)"
                    guard line.count <= remaining else { continue }
                    terms.append(line)
                    remaining -= line.count
                }
                if remaining == 0 { break }
            }
            if !terms.isEmpty { parts.append("【已读设定笔记】\n" + terms.reversed().joined(separator: "\n")) }
        }

        let recent: [PureReadAnchoredContext.Segment]
        if let recentEvidence {
            recent = recentEvidence
        } else {
            recent = await PureReadAnchoredContext.recentText(
                source: source, anchor: anchor, budget: 8_000, currentChapterText: currentChapterText
            )
        }
        parts.append("【最近读过的原文（越靠后越接近读者当前位置）】\n" + PureReadAnchoredContext.render(recent))

        let priorTurns = history.filter {
            source.isRead($0.anchor.chapterIndex, at: anchor)
                && ($0.anchor.chapterIndex != anchor.chapterIndex || $0.anchor.charOffset <= anchor.charOffset)
        }.suffix(8)
        if !priorTurns.isEmpty {
            let turns = priorTurns.map { turn in
                let quote = turn.reference.map { "引用：\($0.label.prefix(800))\n" } ?? ""
                return "\(quote)问：\(turn.question)\n答：\(PureReadCitedAnswer.parse(turn.answer).body.prefix(1200))"
            }
            parts.append("【之前的对话】\n" + turns.joined(separator: "\n\n"))
        }
        if let selection, !selection.isEmpty {
            if !priorTurns.isEmpty {
                system += "\n围绕选句讨论，先回答这次追问，不重复解释。允许核对读者记忆、比较不同理解；区分原文、推测与之前的【联网资料】，外部资料不能证明书中剧情。"
            }
            parts.append("【读者选中的文字】\n\(selection)")
        }
        if selection == nil || usesTools {
            system += "\n" + PureReadCompanionRules.followUpRule
        }
        parts.append("【读者的问题】\n\(question)")
        return (system, parts.joined(separator: "\n\n"))
    }
}
