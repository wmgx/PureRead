import Foundation

/// 朗读角色类别：旁白、男角、女角。
public enum PureReadSpeechRole: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case narrator
    case male
    case female

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .narrator: return "旁白音色"
        case .male: return "男角音色"
        case .female: return "女角音色"
        }
    }
}

/// 单个朗读引擎下的分角色音色配置（空或 nil 表示回落默认）。
public struct PureReadRoleVoiceSet: Codable, Hashable, Sendable {
    public var narratorVoiceID: String?
    public var maleVoiceID: String?
    public var femaleVoiceID: String?

    public init(narratorVoiceID: String? = nil, maleVoiceID: String? = nil, femaleVoiceID: String? = nil) {
        self.narratorVoiceID = Self.normalized(narratorVoiceID)
        self.maleVoiceID = Self.normalized(maleVoiceID)
        self.femaleVoiceID = Self.normalized(femaleVoiceID)
    }

    public var isEmpty: Bool {
        narratorVoiceID == nil && maleVoiceID == nil && femaleVoiceID == nil
    }

    public func voiceID(for role: PureReadSpeechRole) -> String? {
        switch role {
        case .narrator: return Self.normalized(narratorVoiceID)
        case .male: return Self.normalized(maleVoiceID)
        case .female: return Self.normalized(femaleVoiceID)
        }
    }

    public mutating func setVoiceID(_ value: String?, for role: PureReadSpeechRole) {
        let cleaned = Self.normalized(value)
        switch role {
        case .narrator: narratorVoiceID = cleaned
        case .male: maleVoiceID = cleaned
        case .female: femaleVoiceID = cleaned
        }
    }

    /// 按角色回落规则计算最终音色：旁白回落引擎默认，男/女角回落旁白。
    public func resolvedVoiceID(for role: PureReadSpeechRole, engineDefaultVoiceID: String?) -> String? {
        let narrator = Self.normalized(narratorVoiceID) ?? Self.normalized(engineDefaultVoiceID)
        switch role {
        case .narrator: return narrator
        case .male: return Self.normalized(maleVoiceID) ?? narrator
        case .female: return Self.normalized(femaleVoiceID) ?? narrator
        }
    }

    private static func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// 分角色朗读开关与按引擎区分保存的音色映射。
public enum PureReadRoleVoiceStorage {
    public static let enableRoleVoicesKey = "pureread.tts.enableRoleVoices"
    public static let roleVoicesByEngineKey = "pureread.tts.roleVoicesByEngine"
    public static let systemEngineKey = "system"

    public static func engineKey(forOnlineEngineID id: Int64) -> String {
        "engine:\(id)"
    }

    public static func loadEnabled(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enableRoleVoicesKey)
    }

    public static func saveEnabled(_ enabled: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enableRoleVoicesKey)
    }

    public static func loadAll(from defaults: UserDefaults = .standard) -> [String: PureReadRoleVoiceSet] {
        guard let data = defaults.data(forKey: roleVoicesByEngineKey),
              let decoded = try? JSONDecoder().decode([String: PureReadRoleVoiceSet].self, from: data) else {
            return [:]
        }
        return decoded
    }

    public static func saveAll(_ map: [String: PureReadRoleVoiceSet], to defaults: UserDefaults = .standard) {
        let compacted = map.filter { !$0.value.isEmpty }
        if compacted.isEmpty {
            defaults.removeObject(forKey: roleVoicesByEngineKey)
            return
        }
        if let data = try? JSONEncoder().encode(compacted) {
            defaults.set(data, forKey: roleVoicesByEngineKey)
        }
    }
}

/// 保守的分角色音色解析器：说话人明确且性别有依据才切男/女角音色，其余一律回落旁白。
public enum PureReadRoleVoiceResolver {
    /// 启用角色音色所需的最低说话人置信度阈值。
    public static let minSpeakerConfidence: Double = 0.75

    private static let explicitMaleExact: Set<String> = [
        "他", "男子", "少年", "青年男子", "中年男子", "老汉", "老头", "老头子", "老翁",
        "大汉", "壮汉", "汉子", "书生", "公子", "少爷", "老爷", "大爷", "大叔", "小伙", "小伙子",
        "和尚", "道士", "道长", "郎君", "夫君", "兄长", "父亲", "爹", "爹爹", "阿父", "阿爹",
        "爷爷", "祖父", "叔叔", "伯父", "舅舅", "师兄", "师弟", "王爷", "侯爷", "世子", "太子", "皇子", "男修"
    ]

    private static let explicitFemaleExact: Set<String> = [
        "她", "女子", "少女", "姑娘", "小姐", "夫人", "太太", "女士", "妇人", "老妇", "老妇人",
        "婆婆", "老太太", "大娘", "大妈", "大婶", "阿姨", "丫鬟", "丫头", "婢女", "侍女", "宫女",
        "妃子", "贵妃", "皇后", "太后", "公主", "郡主", "王妃", "娘娘", "女修", "仙子", "圣女", "魔女",
        "尼姑", "师姐", "师妹", "师娘", "母亲", "娘", "娘亲", "阿娘", "妈妈", "奶奶", "祖母",
        "姐姐", "妹妹", "嫂子", "姑姑", "姨娘", "表姐", "表妹", "寡妇"
    ]

    private static let explicitMaleSuffixes: [String] = [
        "公子", "少爷", "老爷", "大爷", "大叔", "老汉", "老翁", "大汉", "壮汉",
        "和尚", "道士", "道长", "师兄", "师弟", "王爷", "侯爷", "世子", "太子", "皇子",
        "伯父", "叔叔", "舅舅", "兄长", "夫君", "郎君", "爹爹", "阿爹", "阿父", "爷爷", "祖父"
    ]

    private static let explicitFemaleSuffixes: [String] = [
        "姑娘", "小姐", "夫人", "女士", "妇人", "婆婆", "大娘", "大妈", "大婶", "阿姨",
        "丫鬟", "丫头", "婢女", "侍女", "皇后", "太后", "贵妃", "公主", "郡主", "王妃", "娘娘",
        "仙子", "圣女", "魔女", "师姐", "师妹", "师娘", "娘亲", "阿娘", "奶奶", "祖母",
        "姐姐", "妹妹", "嫂子", "姑姑", "姨娘", "表姐", "表妹", "女子", "少女"
    ]

    /// 从已读章节笔记中提取一致的人物性别表（含规范名与唯一别名；若同名出现性别冲突则丢弃）。
    public static func characterGenderMap(from insights: [PureReadChapterInsight]) -> [String: PureReadCharacterGender] {
        var resolved: [String: PureReadCharacterGender] = [:]
        var conflicted = Set<String>()
        for insight in insights {
            for character in insight.characters {
                guard let gender = character.gender else { continue }
                for name in character.allNames {
                    if conflicted.contains(name) { continue }
                    if let existing = resolved[name], existing != gender {
                        resolved.removeValue(forKey: name)
                        conflicted.insert(name)
                    } else {
                        resolved[name] = gender
                    }
                }
            }
        }
        return resolved
    }

    /// 仅根据中文明确称谓/人称判断性别，拿不准一律返回 nil。
    public static func inferGenderFromExplicitTitle(_ speaker: String) -> PureReadCharacterGender? {
        let trimmed = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "旁白" else { return nil }
        if explicitMaleExact.contains(trimmed) { return .male }
        if explicitFemaleExact.contains(trimmed) { return .female }
        guard trimmed.count >= 2 else { return nil }
        if explicitMaleSuffixes.contains(where: { trimmed.hasSuffix($0) }) { return .male }
        if explicitFemaleSuffixes.contains(where: { trimmed.hasSuffix($0) }) { return .female }
        return nil
    }

    /// 序列级角色解析输入（用于把同一段被拆长的连续对白分片绑定到同一角色）。
    public struct SegmentInput: Sendable {
        public let isDialogue: Bool
        public let isContinuation: Bool
        public let isBrief: Bool
        public let displayText: String
        public let inferredSpeaker: String?

        public init(
            isDialogue: Bool,
            isContinuation: Bool = false,
            isBrief: Bool = false,
            displayText: String,
            inferredSpeaker: String? = nil
        ) {
            self.isDialogue = isDialogue
            self.isContinuation = isContinuation
            self.isBrief = isBrief
            self.displayText = displayText
            self.inferredSpeaker = inferredSpeaker
        }
    }

    private enum DialogueMatchOutcome {
        case none
        case resolved(PureReadCharacterGender)
        case fallbackNarrator
    }

    /// 批量解析整段/整章片段序列的角色：同一段连续对白拆出的续片严格沿用首片角色，绝不中途变声。
    public static func resolveRoles(
        for segments: [SegmentInput],
        insight: PureReadChapterInsight?,
        characterGenders: [String: PureReadCharacterGender] = [:],
        minConfidence: Double = minSpeakerConfidence
    ) -> [PureReadSpeechRole] {
        var roles: [PureReadSpeechRole] = []
        roles.reserveCapacity(segments.count)
        var activeDialogueHeadText: String? = nil
        for seg in segments {
            if seg.isDialogue {
                if !seg.isContinuation {
                    activeDialogueHeadText = seg.displayText
                }
            } else {
                activeDialogueHeadText = nil
            }
            let role = resolveRole(
                isDialogue: seg.isDialogue,
                isBrief: seg.isBrief,
                displayText: seg.displayText,
                dialogueOpeningText: (seg.isDialogue && seg.isContinuation) ? activeDialogueHeadText : nil,
                inferredSpeaker: seg.inferredSpeaker,
                insight: insight,
                characterGenders: characterGenders,
                minConfidence: minConfidence
            )
            roles.append(role)
        }
        return roles
    }

    /// 解析单段朗读的角色类别（简述与非对白强制旁白；超长对白续片使用 `dialogueOpeningText` 对齐首片；低置信度、无性别依据或性别冲突回落旁白）。
    public static func resolveRole(
        isDialogue: Bool,
        isBrief: Bool,
        displayText: String,
        dialogueOpeningText: String? = nil,
        inferredSpeaker: String?,
        insight: PureReadChapterInsight?,
        characterGenders: [String: PureReadCharacterGender] = [:],
        minConfidence: Double = minSpeakerConfidence
    ) -> PureReadSpeechRole {
        guard isDialogue, !isBrief else { return .narrator }

        let lookupText = normalized(dialogueOpeningText) ?? displayText
        switch resolveDialogueFromInsight(
            for: lookupText,
            in: insight,
            characterGenders: characterGenders,
            minConfidence: minConfidence
        ) {
        case .resolved(let gender):
            return gender == .male ? .male : .female
        case .fallbackNarrator:
            return .narrator
        case .none:
            break
        }

        guard let rawSpeaker = inferredSpeaker?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawSpeaker.isEmpty, rawSpeaker != "旁白" else {
            return .narrator
        }
        if let gender = characterGenders[rawSpeaker] ?? inferGenderFromExplicitTitle(rawSpeaker) {
            return gender == .male ? .male : .female
        }
        return .narrator
    }

    /// 当前章播放、滑窗预取、下一章预取共用的唯一音色解析入口。
    public static func resolveVoiceID(
        enableRoleVoices: Bool,
        isDialogue: Bool,
        isBrief: Bool,
        displayText: String,
        dialogueOpeningText: String? = nil,
        inferredSpeaker: String?,
        insight: PureReadChapterInsight?,
        characterGenders: [String: PureReadCharacterGender] = [:],
        engineKey: String,
        engineDefaultVoiceID: String?,
        voiceSets: [String: PureReadRoleVoiceSet],
        minConfidence: Double = minSpeakerConfidence
    ) -> String? {
        let fallbackDefault = normalized(engineDefaultVoiceID)
        guard enableRoleVoices else { return fallbackDefault }
        let role = resolveRole(
            isDialogue: isDialogue,
            isBrief: isBrief,
            displayText: displayText,
            dialogueOpeningText: dialogueOpeningText,
            inferredSpeaker: inferredSpeaker,
            insight: insight,
            characterGenders: characterGenders,
            minConfidence: minConfidence
        )
        let set = voiceSets[engineKey] ?? PureReadRoleVoiceSet()
        return set.resolvedVoiceID(for: role, engineDefaultVoiceID: fallbackDefault)
    }

    /// 仅认对白开头前缀匹配；多条匹配时取更长的 quote；最长匹配仍存在性别冲突或不确定时一律回落旁白。
    private static func resolveDialogueFromInsight(
        for displayText: String,
        in insight: PureReadChapterInsight?,
        characterGenders: [String: PureReadCharacterGender],
        minConfidence: Double
    ) -> DialogueMatchOutcome {
        guard let dialogues = insight?.dialogues, !dialogues.isEmpty else { return .none }
        let normalizedText = normalizeDialogueOpening(displayText)
        guard !normalizedText.isEmpty else { return .none }

        var matched: [(entry: PureReadDialogueSpeaker, quoteLen: Int)] = []
        for entry in dialogues {
            let normalizedQuote = normalizeDialogueOpening(entry.quote)
            guard !normalizedQuote.isEmpty, normalizedText.hasPrefix(normalizedQuote) else { continue }
            matched.append((entry, normalizedQuote.count))
        }
        guard let maxLen = matched.map(\.quoteLen).max() else { return .none }
        let longestMatches = matched.filter { $0.quoteLen == maxLen }.map(\.entry)

        var resolvedGenders = Set<PureReadCharacterGender>()
        for entry in longestMatches {
            guard entry.confidence >= minConfidence else { return .fallbackNarrator }
            let speaker = entry.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !speaker.isEmpty, speaker != "旁白" else { return .fallbackNarrator }
            guard let gender = entry.gender
                ?? characterGenders[speaker]
                ?? inferGenderFromExplicitTitle(speaker) else {
                return .fallbackNarrator
            }
            resolvedGenders.insert(gender)
        }
        guard resolvedGenders.count == 1, let single = resolvedGenders.first else {
            return .fallbackNarrator
        }
        return .resolved(single)
    }

    private static func normalizeDialogueOpening(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\u{3000}“”「」『』\"'"))
    }

    private static func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
