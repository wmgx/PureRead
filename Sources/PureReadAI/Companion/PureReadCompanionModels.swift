import Foundation

// MARK: - 书籍类型

/// AI 自动识别的书籍类型，决定防剧透策略与"背景"问答的知识来源。
public enum PureReadBookGenre: String, Codable, CaseIterable, Identifiable, Sendable {
    case historyNonFiction = "history_nonfiction"
    case historicalNovel = "historical_novel"
    case alternateHistory = "alternate_history"
    case fantasy = "fantasy"
    case other = "other"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .historyNonFiction: return "历史（非虚构）"
        case .historicalNovel: return "历史小说"
        case .alternateHistory: return "架空历史"
        case .fantasy: return "玄幻 / 仙侠 / 科幻"
        case .other: return "都市 / 其他"
        }
    }

    /// 非虚构书没有剧透问题。
    public var guardsSpoilers: Bool { self != .historyNonFiction }

    /// 回答"背景"类问题时，如何使用现实世界知识。
    public var realWorldPolicy: String {
        switch self {
        case .historyNonFiction:
            return "这是历史类非虚构书。可以充分使用你掌握的真实历史知识解释人物、官制、地名、年代与典故，与书中说法有出入时指出。"
        case .historicalNovel:
            return "这是以真实朝代为背景的历史小说。可以用真实历史知识解释背景，标注为【现实参照】；书中改编与史实不同时要指出。"
        case .alternateHistory:
            return "这是架空历史小说。背景以书中设定为准；可对照相近的真实朝代制度帮助理解，必须标注为【现实参照】，并说明书中设定未必一致。"
        case .fantasy:
            return "这是玄幻/仙侠/科幻类小说。背景只以书中设定为准，一般不要引入现实知识。"
        case .other:
            return "背景以书中内容为准；确有帮助时可补充现实常识，标注为【现实参照】。"
        }
    }
}

// MARK: - 进度锚点

/// 读者读到或听到的具体位置：章节序号 + 章内字符偏移（偏移之前的内容视为已读）。
public struct PureReadReadingAnchor: Codable, Hashable, Sendable {
    public var chapterIndex: Int
    public var charOffset: Int

    public init(chapterIndex: Int, charOffset: Int) {
        self.chapterIndex = max(0, chapterIndex)
        self.charOffset = max(0, charOffset)
    }
}

// MARK: - 章节预处理结果

/// 人物性别（仅在正文有明确依据时填写，不明确留空）。
public enum PureReadCharacterGender: String, Codable, Hashable, Sendable {
    case male
    case female

    public init?(loose raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "male", "m", "男", "男性": self = .male
        case "female", "f", "女", "女性": self = .female
        default: return nil
        }
    }
}

public struct PureReadChapterCharacter: Codable, Hashable, Sendable {
    /// 规范名（同一人物在全书使用同一个名字）。
    public var name: String
    /// 能唯一指代该人物的其他名字、字号或绰号。
    public var names: [String]
    /// 只在上下文中有指代意义的称谓或描述。
    public var descriptors: [String]
    /// 仅在正文有明确依据时标注的性别，不明确留空。
    public var gender: PureReadCharacterGender?
    /// 本章已明确交代的人物身份。
    public var identity: String
    /// 本章中此人做了什么，一两句。
    public var actions: String

    public init(
        name: String,
        names: [String] = [],
        descriptors: [String] = [],
        gender: PureReadCharacterGender? = nil,
        identity: String = "",
        actions: String = ""
    ) {
        self.name = name
        self.names = names
        self.descriptors = descriptors
        self.gender = gender
        self.identity = identity
        self.actions = actions
    }

    private enum CodingKeys: String, CodingKey {
        case name, names, descriptors, gender, identity, actions
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let decodedGender: PureReadCharacterGender?
        if let rawGender = try? fields.decodeIfPresent(String.self, forKey: .gender) {
            decodedGender = PureReadCharacterGender(loose: rawGender)
        } else {
            decodedGender = nil
        }
        self.init(
            name: try fields.decode(String.self, forKey: .name),
            names: try fields.decodeIfPresent([String].self, forKey: .names) ?? [],
            descriptors: try fields.decodeIfPresent([String].self, forKey: .descriptors) ?? [],
            gender: decodedGender,
            identity: try fields.decodeIfPresent(String.self, forKey: .identity) ?? "",
            actions: try fields.decode(String.self, forKey: .actions)
        )
    }

    /// 正文中可能出现的全部写法，长的在前，便于匹配。
    public var allNames: [String] {
        var seen = Set<String>()
        return ([name] + names)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !descriptors.contains($0) && seen.insert($0).inserted }
            .sorted { $0.count > $1.count }
    }
}

public struct PureReadChapterTerm: Codable, Hashable, Sendable {
    public var term: String
    public var explanation: String

    public init(term: String, explanation: String) {
        self.term = term
        self.explanation = explanation
    }
}

/// 一句对话及其说话人。`quote` 为对话原文的前若干字，用于定位。
public struct PureReadDialogueSpeaker: Codable, Hashable, Sendable {
    public var quote: String
    public var speaker: String
    public var gender: PureReadCharacterGender?
    public var confidence: Double
    public var emotion: String

    public init(
        quote: String,
        speaker: String,
        gender: PureReadCharacterGender? = nil,
        confidence: Double,
        emotion: String = ""
    ) {
        self.quote = quote
        self.speaker = speaker
        self.gender = gender
        self.confidence = confidence
        self.emotion = emotion
    }

    private enum CodingKeys: String, CodingKey {
        case quote, speaker, gender, confidence, emotion
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let decodedGender: PureReadCharacterGender?
        if let rawGender = try? fields.decodeIfPresent(String.self, forKey: .gender) {
            decodedGender = PureReadCharacterGender(loose: rawGender)
        } else {
            decodedGender = nil
        }
        self.init(
            quote: try fields.decode(String.self, forKey: .quote),
            speaker: try fields.decode(String.self, forKey: .speaker),
            gender: decodedGender,
            confidence: try fields.decode(Double.self, forKey: .confidence),
            emotion: try fields.decodeIfPresent(String.self, forKey: .emotion) ?? ""
        )
    }
}

/// 多音字纠正：`word` 是原文中的词，`replacement` 是送给 TTS 的同音替换写法。
public struct PureReadPolyphoneFix: Codable, Hashable, Sendable {
    public var word: String
    public var reading: String
    public var replacement: String

    public init(word: String, reading: String, replacement: String) {
        self.word = word
        self.reading = reading
        self.replacement = replacement
    }
}

public struct PureReadTypoFix: Codable, Hashable, Sendable {
    public var wrong: String
    public var right: String

    public init(wrong: String, right: String) {
        self.wrong = wrong
        self.right = right
    }
}

public enum PureReadChapterDensity: String, Codable, Sendable {
    case low, normal, high
}

/// 一章的 AI 预处理结果（AI 内部笔记，不直接展示给用户）。
public struct PureReadChapterInsight: Codable, Hashable, Sendable {
    public static let currentVersion = 2

    public var version: Int
    public var chapterIndex: Int
    public var chapterTitle: String
    /// 本章剧情摘要。只有朗读标注时为空。
    public var summary: String
    /// 按顺序的关键事件。
    public var events: [String]
    public var characters: [PureReadChapterCharacter]
    public var terms: [PureReadChapterTerm]
    /// 本章结束时仍未解决的悬念。
    public var openThreads: [String]
    /// 需从正文中去除的噪声段落（广告、求票、防盗提示等）的开头文字。
    public var noiseParagraphs: [String]
    /// 可略过的原文段落下标及类别。旧标注没有此字段。
    public var speechCuts: [Int: PureReadSpeechCut]?
    /// 速读/速听专用，按原文起始段号保存简述。nil 表示尚未请求，空字典表示没有适合简述的段落。
    public var speechBriefs: [Int: String]?
    /// 多段合并简述的跨度：起始段号 → 覆盖的连续段落数（>= 2；缺失或 1 表示单段简述）。
    public var speechBriefSpans: [Int: Int]?
    /// 本次标注所用的档位。旧版标注为空，精简和速览会重新分析。
    public var speechMode: PureReadSpeechMode?

    public func briefSpan(at paragraphIndex: Int) -> Int {
        max(1, speechBriefSpans?[paragraphIndex] ?? 1)
    }

    /// 全文档只用到噪声与读音，任何档位的标注都可复用；开启分角色朗读时需已标注完整对白说话人。
    public func hasSpeechPlans(for mode: PureReadSpeechMode, requiresRoleDialogues: Bool = false) -> Bool {
        let baseReady = speechSourceFingerprint != nil && speechCuts != nil && (mode == .full || speechMode == mode)
        guard baseReady else { return false }
        return !requiresRoleDialogues || roleDialoguesAnalyzed == true
    }
    public var typoFixes: [PureReadTypoFix]
    public var dialogues: [PureReadDialogueSpeaker]
    public var polyphones: [PureReadPolyphoneFix]
    /// 缺标点处之前的唯一原文片段。旧笔记没有这项。
    public var pauseAfterPhrases: [String]?
    /// 旧版笔记同时生成两种结果。新笔记只有听书处理过才设为 true。
    public var speechAnalyzed: Bool?
    /// 是否已完成覆盖全章对白的说话人标注（分角色朗读开启时要求）。旧缓存为 nil。
    public var roleDialoguesAnalyzed: Bool?
    public var density: PureReadChapterDensity
    /// 本章信息密度是否已经过模型评估。旧缓存为 nil（视为未评估）。
    public var densityEvaluated: Bool?
    /// 仅当经过评估时返回密度，未评估（含旧缓存）返回 nil。
    public var evaluatedDensity: PureReadChapterDensity? {
        densityEvaluated == true ? density : nil
    }
    /// 源文本指纹，章节内容变化时失效。
    public var sourceFingerprint: String
    /// 朗读预处理所依据的播报文本指纹（已应用替换规则与去插图标记）。旧数据为空时回退至 `sourceFingerprint`。
    public var speechSourceFingerprint: String?
    public var createdAt: Date

    public func matchesSpeechSource(_ text: String) -> Bool {
        let fp = PureReadTextFingerprint.of(text)
        return (speechSourceFingerprint ?? sourceFingerprint) == fp
    }

    public init(
        chapterIndex: Int,
        chapterTitle: String,
        summary: String,
        events: [String] = [],
        characters: [PureReadChapterCharacter] = [],
        terms: [PureReadChapterTerm] = [],
        openThreads: [String] = [],
        noiseParagraphs: [String] = [],
        typoFixes: [PureReadTypoFix] = [],
        dialogues: [PureReadDialogueSpeaker] = [],
        polyphones: [PureReadPolyphoneFix] = [],
        density: PureReadChapterDensity = .normal,
        densityEvaluated: Bool? = nil,
        sourceFingerprint: String,
        createdAt: Date = Date()
    ) {
        self.version = Self.currentVersion
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.summary = summary
        self.events = events
        self.characters = characters
        self.terms = terms
        self.openThreads = openThreads
        self.noiseParagraphs = noiseParagraphs
        self.typoFixes = typoFixes
        self.dialogues = dialogues
        self.polyphones = polyphones
        self.speechAnalyzed = !noiseParagraphs.isEmpty || !typoFixes.isEmpty || !dialogues.isEmpty || !polyphones.isEmpty
        self.density = density
        self.densityEvaluated = densityEvaluated
        self.sourceFingerprint = sourceFingerprint
        self.createdAt = createdAt
    }
}

// MARK: - 指纹

public enum PureReadTextFingerprint {
    /// 轻量指纹：长度 + FNV-1a 64 位哈希，足以判断章节内容是否变化。
    public static func of(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return "\(text.count)-\(String(hash, radix: 16))"
    }
}
