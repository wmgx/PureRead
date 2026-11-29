import CryptoKit
import Foundation

// MARK: - 多会话对话持久化模型

/// 单条持久化 AI 伴读对话消息（支持思考过程折叠与联网考据角标）。
public struct PureReadAIChatMessage: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// 角色：`"user"` 或 `"assistant"`。
    public var role: String
    public var text: String
    public var reasoning: String?
    public var citations: [PureReadWebCitation]
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        role: String,
        text: String,
        reasoning: String? = nil,
        citations: [PureReadWebCitation] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.reasoning = reasoning
        self.citations = citations
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, reasoning, citations, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.role = try c.decode(String.self, forKey: .role)
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning)
        self.citations = try c.decodeIfPresent([PureReadWebCitation].self, forKey: .citations) ?? []
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

/// 书籍级 AI 伴读多轮对话会话。
public struct PureReadAIChatSession: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var bookKey: String
    public var createdAt: Date
    public var updatedAt: Date
    public var messages: [PureReadAIChatMessage]

    public init(
        id: UUID = UUID(),
        title: String = "新对话",
        bookKey: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [PureReadAIChatMessage] = []
    ) {
        self.id = id
        self.title = title
        self.bookKey = bookKey
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, bookKey, createdAt, updatedAt, messages
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "新对话"
        self.bookKey = try c.decodeIfPresent(String.self, forKey: .bookKey) ?? ""
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.createdAt
        self.messages = try c.decodeIfPresent([PureReadAIChatMessage].self, forKey: .messages) ?? []
    }
}

// MARK: - 世界观设定词条与伏笔模型

/// 世界观设定分类（势力/地点/体系/器物/设定）。
public enum PureReadWorldLoreCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case faction = "势力"
    case location = "地点"
    case system = "体系"
    case item = "器物"
    case concept = "设定"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .faction: return "flag.2.crossed"
        case .location: return "map"
        case .system: return "crown"
        case .item: return "sparkles"
        case .concept: return "book.closed"
        }
    }

    /// 兼容中英文及近义标签归一化。
    public static func normalize(_ raw: String?) -> PureReadWorldLoreCategory {
        let cleaned = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch cleaned {
        case "势力", "faction", "org", "organization", "sect", "阵营", "势力/阵营", "宗门", "组织", "家族", "朝廷":
            return .faction
        case "地点", "location", "place", "region", "地名", "地理", "城池", "宫殿", "地域":
            return .location
        case "体系", "system", "rank", "title", "realm", "官职", "体系/官职", "境界", "制度", "爵位", "修为":
            return .system
        case "器物", "item", "artifact", "skill", "weapon", "宝物", "法宝", "功法", "器物/功法", "武技", "秘宝", "神器":
            return .item
        default:
            return .concept
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = Self.normalize(raw)
    }
}

/// 随读世界观设定百科卡（支持防剧透回退遮罩与正文提及高亮）。
public struct PureReadWorldLoreCard: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var aliases: [String]
    public var category: PureReadWorldLoreCategory
    public var summary: String
    public var firstSeenChapterIndex: Int
    public var lastUpdatedChapterIndex: Int
    public var appearanceChapterIndices: [Int]

    public init(
        id: UUID = UUID(),
        name: String,
        aliases: [String] = [],
        category: PureReadWorldLoreCategory = .concept,
        summary: String = "",
        firstSeenChapterIndex: Int = 0,
        lastUpdatedChapterIndex: Int? = nil,
        appearanceChapterIndices: [Int] = []
    ) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.category = category
        self.summary = summary
        self.firstSeenChapterIndex = firstSeenChapterIndex
        self.appearanceChapterIndices = appearanceChapterIndices
        self.lastUpdatedChapterIndex = lastUpdatedChapterIndex
            ?? max(firstSeenChapterIndex, appearanceChapterIndices.max() ?? firstSeenChapterIndex)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, aliases, category, summary
        case firstSeenChapterIndex, lastUpdatedChapterIndex, appearanceChapterIndices
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.name = try c.decode(String.self, forKey: .name)
        self.aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.category = (try? c.decodeIfPresent(PureReadWorldLoreCategory.self, forKey: .category)) ?? .concept
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        let firstSeen = try c.decodeIfPresent(Int.self, forKey: .firstSeenChapterIndex) ?? 0
        let appearances = try c.decodeIfPresent([Int].self, forKey: .appearanceChapterIndices) ?? []
        self.firstSeenChapterIndex = firstSeen
        self.appearanceChapterIndices = appearances
        self.lastUpdatedChapterIndex = try c.decodeIfPresent(Int.self, forKey: .lastUpdatedChapterIndex)
            ?? max(firstSeen, appearances.max() ?? firstSeen)
    }
}

/// 伏笔线索追踪条目（支持按当前阅读进度严格防剧透裁剪）。
public struct PureReadForeshadowingThread: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var summary: String
    public var plantedChapterIndex: Int
    public var resolvedChapterIndex: Int?
    public var isResolved: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        summary: String = "",
        plantedChapterIndex: Int = 0,
        resolvedChapterIndex: Int? = nil,
        isResolved: Bool = false
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.plantedChapterIndex = plantedChapterIndex
        self.resolvedChapterIndex = resolvedChapterIndex
        self.isResolved = isResolved
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, summary, plantedChapterIndex, resolvedChapterIndex, isResolved
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.title = try c.decode(String.self, forKey: .title)
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.plantedChapterIndex = try c.decodeIfPresent(Int.self, forKey: .plantedChapterIndex) ?? 0
        self.resolvedChapterIndex = try c.decodeIfPresent(Int.self, forKey: .resolvedChapterIndex)
        self.isResolved = try c.decodeIfPresent(Bool.self, forKey: .isResolved) ?? false
    }

    /// 严格防剧透视角：未到达埋设章节返回 `nil`；若回收章节晚于当前进度（或未标明回收章但标记为已回收），自动回退为未回收状态。
    public func clamped(to maxChapterIndex: Int) -> PureReadForeshadowingThread? {
        guard plantedChapterIndex <= maxChapterIndex else { return nil }
        if (resolvedChapterIndex ?? Int.max) > maxChapterIndex {
            var copy = self
            copy.isResolved = false
            copy.resolvedChapterIndex = nil
            return copy
        }
        return self
    }
}

// MARK: - 人物档案与书籍随读 Wiki

/// 人物关系边。
public struct PureReadCharacterRelation: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(targetName)#\(label)" }
    public var targetName: String
    public var label: String

    public init(targetName: String, label: String) {
        self.targetName = targetName
        self.label = label
    }
}

/// 随读动态人物档案卡（支持关系跳转、出场章节回跳与前文 FTS5 检索联动）。
public struct PureReadCharacterProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var aliases: [String]
    public var roleTitle: String
    public var faction: String
    public var roleTier: String
    public var personality: String
    public var summary: String
    public var firstSeenChapterIndex: Int
    public var lastUpdatedChapterIndex: Int
    public var appearanceChapterIndices: [Int]
    public var relations: [PureReadCharacterRelation]

    public init(
        id: UUID = UUID(),
        name: String,
        aliases: [String] = [],
        roleTitle: String = "",
        faction: String = "",
        roleTier: String = "",
        personality: String = "",
        summary: String = "",
        firstSeenChapterIndex: Int = 0,
        lastUpdatedChapterIndex: Int? = nil,
        appearanceChapterIndices: [Int] = [],
        relations: [PureReadCharacterRelation] = []
    ) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.roleTitle = roleTitle
        self.faction = faction
        self.roleTier = roleTier
        self.personality = personality
        self.summary = summary
        self.firstSeenChapterIndex = firstSeenChapterIndex
        self.appearanceChapterIndices = appearanceChapterIndices
        self.lastUpdatedChapterIndex = lastUpdatedChapterIndex
            ?? max(firstSeenChapterIndex, appearanceChapterIndices.max() ?? firstSeenChapterIndex)
        self.relations = relations
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case aliases
        case roleTitle
        case faction
        case roleTier
        case personality
        case summary
        case firstSeenChapterIndex
        case lastUpdatedChapterIndex
        case appearanceChapterIndices
        case relations
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.name = try c.decode(String.self, forKey: .name)
        self.aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.roleTitle = try c.decodeIfPresent(String.self, forKey: .roleTitle) ?? ""
        self.faction = try c.decodeIfPresent(String.self, forKey: .faction) ?? ""
        self.roleTier = try c.decodeIfPresent(String.self, forKey: .roleTier) ?? ""
        self.personality = try c.decodeIfPresent(String.self, forKey: .personality) ?? ""
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        let firstSeen = try c.decodeIfPresent(Int.self, forKey: .firstSeenChapterIndex) ?? 0
        let appearances = try c.decodeIfPresent([Int].self, forKey: .appearanceChapterIndices) ?? []
        self.firstSeenChapterIndex = firstSeen
        self.appearanceChapterIndices = appearances
        let fallbackLastUpdated = max(firstSeen, appearances.max() ?? firstSeen)
        self.lastUpdatedChapterIndex = try c.decodeIfPresent(Int.self, forKey: .lastUpdatedChapterIndex) ?? fallbackLastUpdated
        self.relations = try c.decodeIfPresent([PureReadCharacterRelation].self, forKey: .relations) ?? []
    }

    /// 角色重要度等级权重（用于合并时保留更核心层级）。
    internal static func roleTierRank(_ raw: String) -> Int {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return 0 }
        if normalized.contains("主角") || normalized.contains("protagonist") || normalized == "main" {
            return 4
        }
        if normalized.contains("核心") || normalized.contains("重要") || normalized.contains("major") || normalized.contains("core") {
            return 3
        }
        if normalized.contains("配角") || normalized.contains("supporting") {
            return 2
        }
        return 1
    }

    internal static func pickRicherRoleTier(_ existing: String, _ incoming: String) -> String {
        let eClean = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let iClean = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        let eRank = roleTierRank(eClean)
        let iRank = roleTierRank(iClean)
        if iRank > eRank { return iClean }
        if eRank > iRank { return eClean }
        if eClean.isEmpty { return iClean }
        return iClean.count > eClean.count ? iClean : eClean
    }

    /// 按关联对象去重后的关系列表（剔除自指与同一对象的重复旧标签，优先保留较新/更具体的关系描述）。
    public var deduplicatedRelations: [PureReadCharacterRelation] {
        let selfKey = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var order: [String] = []
        var bestByTarget: [String: PureReadCharacterRelation] = [:]
        for rel in relations {
            let target = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = rel.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty, !label.isEmpty, target != selfKey else { continue }
            if let existing = bestByTarget[target] {
                if label.count >= existing.label.count {
                    bestByTarget[target] = PureReadCharacterRelation(targetName: target, label: label)
                }
            } else {
                order.append(target)
                bestByTarget[target] = PureReadCharacterRelation(targetName: target, label: label)
            }
        }
        return order.compactMap { bestByTarget[$0] }
    }
}

/// 章节精要摘要。
public struct PureReadChapterDigest: Identifiable, Codable, Hashable, Sendable {
    public var id: Int { chapterIndex }
    public var chapterIndex: Int
    public var chapterTitle: String
    public var summary: String

    public init(chapterIndex: Int, chapterTitle: String, summary: String) {
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.summary = summary
    }
}

/// 书籍级持久化随读 Wiki（断点续跑 Checkpoint + 人物图谱 + 世界设定 + 伏笔追踪 + 章节精要 + 共享已读总览回顾）。
public struct PureReadBookWiki: Codable, Hashable, Sendable {
    public static let antiSpoilerMaskedSummary = "（该档案含后续章节进展，为防剧透已暂隐）"

    public var bookUrl: String
    public var analyzedChapterIndices: [Int]
    public var characters: [PureReadCharacterProfile]
    public var digests: [PureReadChapterDigest]
    public var lore: [PureReadWorldLoreCard]
    public var foreshadowings: [PureReadForeshadowingThread]
    public var overallRecap: String
    public var overallRecapChapterIndex: Int?
    public var overallRecapUpdatedAt: Date?
    public var updatedAt: Date

    public init(
        bookUrl: String,
        analyzedChapterIndices: [Int] = [],
        characters: [PureReadCharacterProfile] = [],
        digests: [PureReadChapterDigest] = [],
        lore: [PureReadWorldLoreCard] = [],
        foreshadowings: [PureReadForeshadowingThread] = [],
        overallRecap: String = "",
        overallRecapChapterIndex: Int? = nil,
        overallRecapUpdatedAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.bookUrl = bookUrl
        self.analyzedChapterIndices = analyzedChapterIndices
        self.characters = characters
        self.digests = digests
        self.lore = lore
        self.foreshadowings = foreshadowings
        self.overallRecap = overallRecap
        self.overallRecapChapterIndex = overallRecapChapterIndex
        self.overallRecapUpdatedAt = overallRecapUpdatedAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case bookUrl
        case analyzedChapterIndices
        case characters
        case digests
        case lore
        case foreshadowings
        case overallRecap
        case overallRecapChapterIndex
        case overallRecapUpdatedAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bookUrl = try c.decode(String.self, forKey: .bookUrl)
        self.analyzedChapterIndices = try c.decodeIfPresent([Int].self, forKey: .analyzedChapterIndices) ?? []
        self.characters = try c.decodeIfPresent([PureReadCharacterProfile].self, forKey: .characters) ?? []
        self.digests = try c.decodeIfPresent([PureReadChapterDigest].self, forKey: .digests) ?? []
        self.lore = try c.decodeIfPresent([PureReadWorldLoreCard].self, forKey: .lore) ?? []
        self.foreshadowings = try c.decodeIfPresent([PureReadForeshadowingThread].self, forKey: .foreshadowings) ?? []
        self.overallRecap = try c.decodeIfPresent(String.self, forKey: .overallRecap) ?? ""
        self.overallRecapChapterIndex = try c.decodeIfPresent(Int.self, forKey: .overallRecapChapterIndex)
        self.overallRecapUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .overallRecapUpdatedAt)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    /// 规范书籍主键（基于书名+作者的确定性 SHA256，换源/跨端不丢数据；书名为空时回退至 `fallbackBookUrl`）。
    public static func canonicalBookKey(
        bookName: String,
        author: String,
        fallbackBookUrl: String
    ) -> String {
        let cleanName = bookName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let cleanAuthor = author
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let seed: String
        if !cleanName.isEmpty {
            seed = cleanName + "\u{0}" + cleanAuthor
        } else {
            seed = fallbackBookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 防剧透可见视图

    /// 仅返回截至 `maxChapterIndex` 已出场的人物；若用户回跳导致档案包含后续更新，则遮罩简介并隐藏后续出场章与关系。
    public func visibleCharacters(maxChapterIndex: Int) -> [PureReadCharacterProfile] {
        characters.compactMap { profile in
            guard profile.firstSeenChapterIndex <= maxChapterIndex else { return nil }
            var visible = profile
            visible.appearanceChapterIndices = profile.appearanceChapterIndices.filter { $0 <= maxChapterIndex }
            if profile.lastUpdatedChapterIndex > maxChapterIndex {
                visible.summary = Self.antiSpoilerMaskedSummary
                visible.relations = []
            }
            return visible
        }
    }

    /// 仅返回截至 `maxChapterIndex` 已出现的世界观设定词条；回跳时自动遮罩后续章节更新内容。
    public func visibleLore(maxChapterIndex: Int) -> [PureReadWorldLoreCard] {
        lore.compactMap { card in
            guard card.firstSeenChapterIndex <= maxChapterIndex else { return nil }
            var visible = card
            visible.appearanceChapterIndices = card.appearanceChapterIndices.filter { $0 <= maxChapterIndex }
            if card.lastUpdatedChapterIndex > maxChapterIndex {
                visible.summary = Self.antiSpoilerMaskedSummary
            }
            return visible
        }
    }

    /// 仅返回截至 `maxChapterIndex` 已埋设的伏笔，并将后续才回收的伏笔自动还原为未回收状态。
    public func visibleForeshadowings(maxChapterIndex: Int) -> [PureReadForeshadowingThread] {
        foreshadowings.compactMap { $0.clamped(to: maxChapterIndex) }
    }

    // MARK: - 人物与世界观词条编辑/合并/删除

    /// 将 `sourceID` 对应人物合并入 `targetID`，并级联更新全书其他人物的关系边指向。
    @discardableResult
    public mutating func mergeCharacter(sourceID: UUID, into targetID: UUID) -> Bool {
        guard sourceID != targetID,
              let sourceIdx = characters.firstIndex(where: { $0.id == sourceID }),
              let targetIdx = characters.firstIndex(where: { $0.id == targetID }) else {
            return false
        }

        let source = characters[sourceIdx]
        var target = characters[targetIdx]
        let sourceName = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetName = target.name.trimmingCharacters(in: .whitespacesAndNewlines)

        let aliasSet = Set(
            (target.aliases + source.aliases + [sourceName])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != targetName }
        )
        target.aliases = aliasSet.sorted()

        target.roleTitle = Self.pickRicherText(target.roleTitle, source.roleTitle)
        target.faction = Self.pickRicherText(target.faction, source.faction)
        target.roleTier = PureReadCharacterProfile.pickRicherRoleTier(target.roleTier, source.roleTier)
        target.personality = Self.pickRicherText(target.personality, source.personality)
        target.summary = Self.pickRicherText(target.summary, source.summary)

        target.appearanceChapterIndices = Array(Set(target.appearanceChapterIndices + source.appearanceChapterIndices)).sorted()
        target.firstSeenChapterIndex = min(target.firstSeenChapterIndex, source.firstSeenChapterIndex)
        target.lastUpdatedChapterIndex = max(target.lastUpdatedChapterIndex, source.lastUpdatedChapterIndex)

        let combinedRelations: [PureReadCharacterRelation] = (target.relations + source.relations).compactMap { rel in
            let cleanTarget = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTarget.isEmpty else { return nil }
            let rewrittenTarget = cleanTarget == sourceName ? targetName : cleanTarget
            guard rewrittenTarget != targetName else { return nil }
            return PureReadCharacterRelation(targetName: rewrittenTarget, label: rel.label)
        }
        target.relations = combinedRelations
        target.relations = target.deduplicatedRelations

        characters[targetIdx] = target
        characters.removeAll { $0.id == sourceID }

        if !sourceName.isEmpty && sourceName != targetName {
            let sourceAliasKeys = Set(
                ([sourceName] + source.aliases)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !PureReadEntityMentionMatcher.genericExcludedTerms.contains($0) }
            )
            for idx in characters.indices {
                var didRewrite = false
                let rewritten = characters[idx].relations.map { rel -> PureReadCharacterRelation in
                    let cleanTarget = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if cleanTarget == sourceName || sourceAliasKeys.contains(cleanTarget) {
                        didRewrite = true
                        return PureReadCharacterRelation(targetName: targetName, label: rel.label)
                    }
                    return rel
                }
                if didRewrite {
                    characters[idx].relations = rewritten
                }
            }
        }

        normalizeAllCharacterRelations()
        updatedAt = Date()
        return true
    }

    /// 重命名人物，保留旧名为别名，并级联更新其他人物关系边的 `targetName`。
    @discardableResult
    public mutating func renameCharacter(id: UUID, newName: String) -> Bool {
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty,
              let idx = characters.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let oldName = characters[idx].name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard oldName != trimmedNew else { return false }

        characters[idx].name = trimmedNew
        var aliasSet = Set(
            characters[idx].aliases
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != trimmedNew }
        )
        if !oldName.isEmpty {
            aliasSet.insert(oldName)
        }
        characters[idx].aliases = aliasSet.sorted()

        if !oldName.isEmpty {
            for otherIdx in characters.indices where otherIdx != idx {
                var didRewrite = false
                let rewritten = characters[otherIdx].relations.map { rel -> PureReadCharacterRelation in
                    let cleanTarget = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if cleanTarget == oldName {
                        didRewrite = true
                        return PureReadCharacterRelation(targetName: trimmedNew, label: rel.label)
                    }
                    return rel
                }
                if didRewrite {
                    characters[otherIdx].relations = rewritten
                }
            }
        }

        normalizeAllCharacterRelations()
        updatedAt = Date()
        return true
    }

    /// 基于全书人物表的无歧义别名映射，归一化单个人物的关系列表：
    /// - 如「刘皇后」明确是「刘娥」的唯一别名，则将 `刘娥 · 戒备` 与 `刘皇后 · 政敌` 归并为同一条 `刘娥` 关系并合并精简标签；
    /// - 剔除指向自身的自环关系（如「寇准」指向别名「寇相」）；
    /// - 忽略泛称词（如「老爷」「祖父」「宰相」）及多人物共用的歧义别名，防止误合并。
    public static func canonicalizedRelations(
        for character: PureReadCharacterProfile,
        within pool: [PureReadCharacterProfile]
    ) -> [PureReadCharacterRelation] {
        let aliasMap = buildUnambiguousAliasMap(from: pool)
        return canonicalizedRelations(for: character, aliasMap: aliasMap)
    }

    /// 按「主名优先 + 无歧义非泛称别名」解析关系胶囊或文本指向的唯一人物档案。
    public static func resolveCharacter(
        named targetName: String,
        within pool: [PureReadCharacterProfile]
    ) -> PureReadCharacterProfile? {
        let trimmed = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = pool.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
            return exact
        }
        let aliasMap = buildUnambiguousAliasMap(from: pool)
        guard let canonical = aliasMap[trimmed] else { return nil }
        return pool.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == canonical })
    }

    /// 对全书所有人物的关系边执行别名归一化、去自环与去重合并。
    public mutating func normalizeAllCharacterRelations() {
        guard !characters.isEmpty else { return }
        let aliasMap = Self.buildUnambiguousAliasMap(from: characters)
        for idx in characters.indices {
            characters[idx].relations = Self.canonicalizedRelations(for: characters[idx], aliasMap: aliasMap)
        }
    }

    private static func buildUnambiguousAliasMap(from pool: [PureReadCharacterProfile]) -> [String: String] {
        var canonicalNames: [String: String] = [:]
        var aliasOwners: [String: Set<String>] = [:]

        for person in pool {
            let canonical = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !canonical.isEmpty else { continue }
            canonicalNames[canonical] = canonical
            for rawAlias in person.aliases {
                let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !alias.isEmpty,
                      alias != canonical,
                      !PureReadEntityMentionMatcher.genericExcludedTerms.contains(alias) else { continue }
                aliasOwners[alias, default: []].insert(canonical)
            }
        }

        var map = canonicalNames
        for (alias, owners) in aliasOwners {
            // 仅当别名不与任何主名冲突且唯一归属于 1 个人物时才建立映射
            if map[alias] == nil, owners.count == 1, let onlyOwner = owners.first {
                map[alias] = onlyOwner
            }
        }
        return map
    }

    private static func canonicalizedRelations(
        for character: PureReadCharacterProfile,
        aliasMap: [String: String]
    ) -> [PureReadCharacterRelation] {
        let selfCanonical = character.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var orderedTargets: [String] = []
        var labelsByTarget: [String: [String]] = [:]

        for rel in character.relations {
            let rawTarget = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawLabel = rel.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawTarget.isEmpty, !rawLabel.isEmpty else { continue }
            let resolvedTarget = aliasMap[rawTarget] ?? rawTarget
            // 避免出现指向自己（或自己别名）的自环关系
            if !selfCanonical.isEmpty && resolvedTarget == selfCanonical { continue }

            if labelsByTarget[resolvedTarget] == nil {
                orderedTargets.append(resolvedTarget)
                labelsByTarget[resolvedTarget] = [rawLabel]
            } else {
                labelsByTarget[resolvedTarget]?.append(rawLabel)
            }
        }

        return orderedTargets.compactMap { target in
            guard let labels = labelsByTarget[target], !labels.isEmpty else { return nil }
            let merged = mergeRelationLabels(labels)
            return merged.isEmpty ? nil : PureReadCharacterRelation(targetName: target, label: merged)
        }
    }

    private static func mergeRelationLabels(_ rawLabels: [String]) -> String {
        // 先按 "/" / "、" / "，" 拆解并去重保序，避免重复叠加
        var parts: [String] = []
        for raw in rawLabels {
            let tokens = raw
                .components(separatedBy: CharacterSet(charactersIn: "/、，,"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for token in tokens {
                if let existingIdx = parts.firstIndex(where: { $0 == token || $0.contains(token) || token.contains($0) }) {
                    if token.count > parts[existingIdx].count {
                        parts[existingIdx] = token
                    }
                } else {
                    parts.append(token)
                }
            }
        }
        guard !parts.isEmpty else { return "" }
        if parts.count == 1 { return parts[0] }
        // 保留最新的至多 2 个精炼关系词（如「戒备/政敌」），若过长则取最详尽或最新一条保持胶囊清爽
        let tailTwo = Array(parts.suffix(2))
        let joined = tailTwo.joined(separator: "/")
        if joined.count <= 10 {
            return joined
        }
        return tailTwo.last ?? parts[0]
    }

    /// 删除指定人物档案。
    @discardableResult
    public mutating func deleteCharacter(id: UUID) -> Bool {
        guard let idx = characters.firstIndex(where: { $0.id == id }) else {
            return false
        }
        characters.remove(at: idx)
        updatedAt = Date()
        return true
    }

    /// 新增或更新世界观设定词条（优先按 `id` 原地更新，否则按规范名/别名重叠智能合并）。
    public mutating func upsertLore(_ card: PureReadWorldLoreCard) {
        let trimmedName = card.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        var normalized = card
        normalized.name = trimmedName
        normalized.aliases = Array(Set(
            card.aliases
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != trimmedName }
        )).sorted()
        normalized.appearanceChapterIndices = Array(Set(card.appearanceChapterIndices)).sorted()
        normalized.lastUpdatedChapterIndex = max(
            normalized.lastUpdatedChapterIndex,
            max(normalized.firstSeenChapterIndex, normalized.appearanceChapterIndices.max() ?? normalized.firstSeenChapterIndex)
        )

        if let idIdx = lore.firstIndex(where: { $0.id == normalized.id }) {
            lore[idIdx] = normalized
            updatedAt = Date()
            return
        }

        let incomingAliasSet = Set(normalized.aliases)
        if let matchIdx = lore.firstIndex(where: { existing in
            let existingName = existing.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let existingAliases = Set(existing.aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            return existingName == trimmedName
                || existingAliases.contains(trimmedName)
                || incomingAliasSet.contains(existingName)
                || (!incomingAliasSet.isEmpty && !incomingAliasSet.isDisjoint(with: existingAliases))
        }) {
            var existing = lore[matchIdx]
            let canonicalName = existing.name.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.aliases = Array(Set(
                (existing.aliases + normalized.aliases + [trimmedName])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0 != canonicalName }
            )).sorted()
            if existing.category == .concept && normalized.category != .concept {
                existing.category = normalized.category
            }
            let newSummary = normalized.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !newSummary.isEmpty {
                let existingSummary = existing.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                let isDegradation = existingSummary.count >= 16 && newSummary.count < 16 && newSummary.count < existingSummary.count / 2
                if !isDegradation {
                    existing.summary = newSummary
                }
            }
            existing.firstSeenChapterIndex = min(existing.firstSeenChapterIndex, normalized.firstSeenChapterIndex)
            existing.appearanceChapterIndices = Array(Set(existing.appearanceChapterIndices + normalized.appearanceChapterIndices)).sorted()
            existing.lastUpdatedChapterIndex = max(existing.lastUpdatedChapterIndex, normalized.lastUpdatedChapterIndex)
            lore[matchIdx] = existing
        } else {
            lore.append(normalized)
        }
        updatedAt = Date()
    }

    /// 删除指定世界观设定词条。
    @discardableResult
    public mutating func deleteLore(id: UUID) -> Bool {
        guard let idx = lore.firstIndex(where: { $0.id == id }) else {
            return false
        }
        lore.remove(at: idx)
        updatedAt = Date()
        return true
    }

    private static func pickRicherText(_ existing: String, _ incoming: String) -> String {
        let e = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let i = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        if e.isEmpty { return i }
        if i.isEmpty { return e }
        return i.count > e.count ? i : e
    }
}

// MARK: - 结构化选句释义与流式解析工具

/// 结构化多段选句释义结果（一句话核心 + 详细解读 + 可选历史/上下文注记 + 可选思考过程）。
public struct PureReadQuickExplainResult: Codable, Hashable, Sendable {
    public var brief: String
    public var detail: String
    public var historicalOrContextNote: String?
    public var reasoning: String?

    public init(
        brief: String,
        detail: String,
        historicalOrContextNote: String? = nil,
        reasoning: String? = nil
    ) {
        self.brief = brief
        self.detail = detail
        self.historicalOrContextNote = historicalOrContextNote
        self.reasoning = reasoning
    }
}

/// 流式 `<think>` 思考过程剥离与增量 JSON 字段预览格式化工具。
public enum PureReadAIStreamingFormatter {
    /// 干净剥离并提取所有 `<think>...</think>`（含流式输出中尚未闭合的 `<think>...` 块）。
    public static func splitReasoning(_ raw: String) -> (reasoning: String?, content: String) {
        guard !raw.isEmpty else { return (nil, "") }
        var remaining = raw
        var reasoningBlocks: [String] = []

        while let openTag = findOpeningThinkTag(in: remaining) {
            if let closeRange = remaining.range(
                of: "</think>",
                options: [.caseInsensitive],
                range: openTag.upperBound..<remaining.endIndex
            ) {
                let block = String(remaining[openTag.upperBound..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !block.isEmpty {
                    reasoningBlocks.append(block)
                }
                remaining.removeSubrange(openTag.lowerBound..<closeRange.upperBound)
            } else {
                let block = String(remaining[openTag.upperBound..<remaining.endIndex])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !block.isEmpty {
                    reasoningBlocks.append(block)
                }
                remaining.removeSubrange(openTag.lowerBound..<remaining.endIndex)
                break
            }
        }

        let joinedReasoning = reasoningBlocks.joined(separator: "\n\n")
        let reasoning: String? = joinedReasoning.isEmpty ? nil : joinedReasoning
        let content = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        return (reasoning, content)
    }

    /// 流式实时预览选句释义：增量提取 `"brief"` / `"detail"` / `"historicalOrContextNote"` 字符串值，隐藏原始 JSON 花括号与键名。
    public static func previewExplainStream(
        _ raw: String
    ) -> (brief: String?, detail: String?, note: String?, reasoning: String?) {
        let split = splitReasoning(raw)
        let stripped = stripMarkdownCodeFences(split.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            return (nil, nil, nil, split.reasoning)
        }

        let brief = extractPartialJSONString(for: "brief", in: stripped)
        let detail = extractPartialJSONString(for: "detail", in: stripped)
        let rawNote = extractPartialJSONString(for: "historicalOrContextNote", in: stripped)
            ?? extractPartialJSONString(for: "contextNote", in: stripped)
            ?? extractPartialJSONString(for: "note", in: stripped)
        let note: String? = {
            guard let rawNote else { return nil }
            let cleaned = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty || cleaned.lowercased() == "null" { return nil }
            return cleaned
        }()

        if brief != nil || detail != nil || note != nil {
            return (brief, detail, note, split.reasoning)
        }

        // JSON 刚开始流出但尚未出现完整字段值时，隐藏原始 `{` / 键名语法避免闪烁。
        if stripped.hasPrefix("{") || stripped.hasPrefix("[") || stripped.hasPrefix("\"brief\"") || stripped.hasPrefix("\"detail\"") {
            return (nil, nil, nil, split.reasoning)
        }

        return (nil, stripped, nil, split.reasoning)
    }

    /// 宽容解析完整结构化选句释义：自动剥离 `<think>` 与 Markdown 代码块、提取平衡 JSON 对象；非 JSON 回复则平滑降级到 `detail`。
    public static func parseQuickExplainResult(_ raw: String) -> PureReadQuickExplainResult {
        let split = splitReasoning(raw)
        let stripped = stripMarkdownCodeFences(split.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        struct RawExplainPayload: Decodable {
            let brief: String?
            let detail: String?
            let historicalOrContextNote: String?
            let contextNote: String?
            let note: String?
        }

        if let jsonSub = extractBalancedJSONObject(from: stripped),
           let data = jsonSub.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(RawExplainPayload.self, from: data) {
            let brief = (decoded.brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (decoded.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let note = [decoded.historicalOrContextNote, decoded.contextNote, decoded.note]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && $0.lowercased() != "null" }

            if !brief.isEmpty || !detail.isEmpty {
                let resolvedBrief = brief.isEmpty ? deriveBrief(from: detail) : brief
                let resolvedDetail = detail.isEmpty ? brief : detail
                return PureReadQuickExplainResult(
                    brief: resolvedBrief,
                    detail: resolvedDetail,
                    historicalOrContextNote: note,
                    reasoning: split.reasoning
                )
            }
        }

        // 截断 JSON 次级恢复（例如流被中途取消或尾部缺 `}`）
        let partial = previewExplainStream(raw)
        if partial.brief != nil || partial.detail != nil {
            let b = (partial.brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let d = (partial.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty || !d.isEmpty {
                return PureReadQuickExplainResult(
                    brief: b.isEmpty ? deriveBrief(from: d) : b,
                    detail: d.isEmpty ? b : d,
                    historicalOrContextNote: partial.note,
                    reasoning: split.reasoning
                )
            }
        }

        // 纯文本平滑降级
        let plain = stripped
        return PureReadQuickExplainResult(
            brief: deriveBrief(from: plain),
            detail: plain,
            historicalOrContextNote: nil,
            reasoning: split.reasoning
        )
    }

    internal static func stripMarkdownCodeFences(_ raw: String) -> String {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard working.contains("```") else { return working }
        if let firstFence = working.range(of: "```") {
            let afterFence = working[firstFence.upperBound...]
            let bodyStart: String.Index
            if let newline = afterFence.firstIndex(of: "\n") {
                bodyStart = afterFence.index(after: newline)
            } else {
                // 处理单行 ```json {...}```
                var idx = afterFence.startIndex
                while idx < afterFence.endIndex && afterFence[idx].isLetter {
                    idx = afterFence.index(after: idx)
                }
                while idx < afterFence.endIndex && afterFence[idx].isWhitespace {
                    idx = afterFence.index(after: idx)
                }
                bodyStart = idx
            }
            let remainder = String(working[bodyStart...])
            if let closingFence = remainder.range(of: "```", options: .backwards) {
                working = String(remainder[..<closingFence.lowerBound])
            } else {
                working = remainder
            }
        }
        return working
            .replacingOccurrences(of: "```json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "```", with: "")
    }

    internal static func extractBalancedJSONObject(from text: String) -> String? {
        guard let startIdx = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaping = false
        var idx = startIdx

        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaping {
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[startIdx...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func findOpeningThinkTag(in text: String) -> Range<String.Index>? {
        var searchStart = text.startIndex
        while let candidate = text.range(of: "<think", options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            let after = candidate.upperBound
            if after < text.endIndex {
                let nextChar = text[after]
                if nextChar == ">" {
                    return candidate.lowerBound..<text.index(after: after)
                }
                if nextChar.isWhitespace {
                    if let closeBracket = text.range(of: ">", range: after..<text.endIndex) {
                        return candidate.lowerBound..<closeBracket.upperBound
                    }
                }
            }
            searchStart = candidate.upperBound
        }
        return nil
    }

    private static func extractPartialJSONString(for key: String, in text: String) -> String? {
        let needle = "\"\(key)\""
        var searchStart = text.startIndex
        while let keyRange = text.range(of: needle, range: searchStart..<text.endIndex) {
            var cursor = keyRange.upperBound
            while cursor < text.endIndex && text[cursor].isWhitespace {
                cursor = text.index(after: cursor)
            }
            guard cursor < text.endIndex, text[cursor] == ":" else {
                searchStart = keyRange.upperBound
                continue
            }
            cursor = text.index(after: cursor)
            while cursor < text.endIndex && text[cursor].isWhitespace {
                cursor = text.index(after: cursor)
            }
            guard cursor < text.endIndex else { return nil }
            guard text[cursor] == "\"" else {
                // 值是 null / 数字 / 数组等非字符串类型，跳过。
                searchStart = cursor
                continue
            }
            let (decoded, _) = decodePartialJSONString(in: text, afterOpeningQuote: text.index(after: cursor))
            let cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
            return nil
        }
        return nil
    }

    private static func decodePartialJSONString(
        in text: String,
        afterOpeningQuote start: String.Index
    ) -> (String, String.Index) {
        var out = ""
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\"" {
                return (out, text.index(after: i))
            }
            if ch == "\\" {
                let next = text.index(after: i)
                guard next < text.endIndex else { return (out, text.endIndex) }
                let esc = text[next]
                switch esc {
                case "\"", "\\", "/":
                    out.append(esc)
                    i = text.index(after: next)
                case "n":
                    out.append("\n")
                    i = text.index(after: next)
                case "r":
                    i = text.index(after: next)
                case "t":
                    out.append("\t")
                    i = text.index(after: next)
                case "u":
                    var hexEnd = text.index(after: next)
                    var count = 0
                    while hexEnd < text.endIndex && count < 4 {
                        hexEnd = text.index(after: hexEnd)
                        count += 1
                    }
                    if count == 4,
                       let code = UInt32(text[text.index(after: next)..<hexEnd], radix: 16),
                       let scalar = UnicodeScalar(code) {
                        out.append(Character(scalar))
                        i = hexEnd
                    } else {
                        return (out, text.endIndex)
                    }
                default:
                    out.append(esc)
                    i = text.index(after: next)
                }
            } else {
                out.append(ch)
                i = text.index(after: i)
            }
        }
        return (out, text.endIndex)
    }

    private static func deriveBrief(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
        if let punctIdx = firstLine.firstIndex(where: { "。！？；!?;".contains($0) }) {
            let sentence = String(firstLine[...punctIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty && sentence.count <= 60 {
                return sentence
            }
        }
        return String(firstLine.prefix(48))
    }
}

// MARK: - 阅读正文实体提及匹配器（人物卡 + 世界观百科卡）

/// 阅读正文中的实体提及命中范围（UTF-16 `NSRange`）。
public struct PureReadEntityMentionMatch: Hashable, Sendable {
    public let entityID: String
    public let displayName: String
    public let isLore: Bool
    public let range: NSRange

    public init(entityID: String, displayName: String, isLore: Bool, range: NSRange) {
        self.entityID = entityID
        self.displayName = displayName
        self.isLore = isLore
        self.range = range
    }
}

/// 严格防剧透的阅读正文实体提及匹配器（最长 UTF-16 词条优先、人物优先于设定、`IndexSet` 防重叠）。
public enum PureReadEntityMentionMatcher {
    public static let loreIDPrefix = "lore::"

    /// 排除高频泛称、代词与通用称谓，避免正文大面积误高亮。
    public static let genericExcludedTerms: Set<String> = [
        "自己", "众人", "大家", "所有人", "他们", "她们", "我们", "你们", "他人", "别人", "某人",
        "陛下", "殿下", "大人", "公子", "姑娘", "小姐", "少爷", "夫人", "老爷", "先生",
        "师父", "师尊", "师兄", "师姐", "师弟", "师妹", "师傅", "弟子", "门人",
        "长老", "掌门", "宗主", "家主", "族长", "帮主", "谷主", "城主",
        "皇帝", "皇后", "太后", "太子", "王爷", "大王", "王上", "丞相", "宰相", "将军", "太尉", "御史", "大臣",
        "太师", "太傅", "尚书", "侍郎", "知府", "县令",
        "父皇", "母后", "父亲", "母亲", "祖父", "祖母", "外祖父", "外祖母", "岳丈", "丈人", "姑爷", "女婿", "儿媳", "大哥", "二哥", "三哥",
        "老者", "老爷子", "少年", "少女", "青年", "男子", "女子", "中年人", "老人",
        "侍卫", "护卫", "士兵", "官兵", "将士", "百姓", "路人", "小厮", "丫鬟", "下人", "掌柜", "小二", "店小二",
        "黑衣人", "神秘人", "蒙面人", "传令兵", "旁白", "那人", "此人", "来人", "敌人", "对手"
    ]

    private struct MatchCandidate {
        let term: String
        let utf16Length: Int
        let entityID: String
        let displayName: String
        let isLore: Bool
    }

    /// 在 `text` 中查找截至 `maxChapterIndex` 可见的人物与世界观设定提及范围。
    public static func matchEntities(
        in text: String,
        wiki: PureReadBookWiki,
        maxChapterIndex: Int
    ) -> [PureReadEntityMentionMatch] {
        guard !text.isEmpty else { return [] }
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else { return [] }

        let visibleChars = wiki.visibleCharacters(maxChapterIndex: maxChapterIndex).sorted { lhs, rhs in
            let lRank = PureReadCharacterProfile.roleTierRank(lhs.roleTier)
            let rRank = PureReadCharacterProfile.roleTierRank(rhs.roleTier)
            if lRank != rRank { return lRank > rRank }
            if lhs.appearanceChapterIndices.count != rhs.appearanceChapterIndices.count {
                return lhs.appearanceChapterIndices.count > rhs.appearanceChapterIndices.count
            }
            if lhs.firstSeenChapterIndex != rhs.firstSeenChapterIndex {
                return lhs.firstSeenChapterIndex < rhs.firstSeenChapterIndex
            }
            return lhs.name < rhs.name
        }
        let visibleLoreCards = wiki.visibleLore(maxChapterIndex: maxChapterIndex).sorted { lhs, rhs in
            if lhs.appearanceChapterIndices.count != rhs.appearanceChapterIndices.count {
                return lhs.appearanceChapterIndices.count > rhs.appearanceChapterIndices.count
            }
            if lhs.firstSeenChapterIndex != rhs.firstSeenChapterIndex {
                return lhs.firstSeenChapterIndex < rhs.firstSeenChapterIndex
            }
            return lhs.name < rhs.name
        }

        var candidates: [MatchCandidate] = []
        var seenTerms = Set<String>()

        // 先收录人物词条，确保同词冲突时人物优先于世界观设定。
        for character in visibleChars {
            for raw in [character.name] + character.aliases {
                let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (2...16).contains(term.count), !genericExcludedTerms.contains(term) else { continue }
                if seenTerms.insert(term).inserted {
                    candidates.append(MatchCandidate(
                        term: term,
                        utf16Length: term.utf16.count,
                        entityID: character.id.uuidString,
                        displayName: character.name,
                        isLore: false
                    ))
                }
            }
        }

        for card in visibleLoreCards {
            for raw in [card.name] + card.aliases {
                let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (2...16).contains(term.count), !genericExcludedTerms.contains(term) else { continue }
                if seenTerms.insert(term).inserted {
                    candidates.append(MatchCandidate(
                        term: term,
                        utf16Length: term.utf16.count,
                        entityID: Self.loreIDPrefix + card.id.uuidString,
                        displayName: card.name,
                        isLore: true
                    ))
                }
            }
        }

        guard !candidates.isEmpty else { return [] }

        // 最长 UTF-16 词条优先，等长时人物优先于设定。
        candidates.sort { lhs, rhs in
            if lhs.utf16Length != rhs.utf16Length {
                return lhs.utf16Length > rhs.utf16Length
            }
            if lhs.isLore != rhs.isLore {
                return !lhs.isLore
            }
            return lhs.term < rhs.term
        }

        var occupied = IndexSet()
        var matches: [PureReadEntityMentionMatch] = []

        for candidate in candidates {
            guard candidate.utf16Length > 0, candidate.utf16Length <= totalLength else { continue }
            var searchStart = 0
            while searchStart < totalLength {
                let searchRange = NSRange(location: searchStart, length: totalLength - searchStart)
                let range = nsText.range(of: candidate.term, options: [], range: searchRange)
                guard range.location != NSNotFound else { break }
                searchStart = NSMaxRange(range)
                let span = range.location..<NSMaxRange(range)
                if !occupied.intersects(integersIn: span) {
                    occupied.insert(integersIn: span)
                    matches.append(PureReadEntityMentionMatch(
                        entityID: candidate.entityID,
                        displayName: candidate.displayName,
                        isLore: candidate.isLore,
                        range: range
                    ))
                }
            }
        }

        return matches.sorted { $0.range.location < $1.range.location }
    }

    /// 精确匹配选中文本至截至 `maxChapterIndex` 可见的人物卡或世界观百科卡（用于划词菜单直达入口）。
    public static func lookupEntity(
        matchingSelectedText text: String,
        wiki: PureReadBookWiki,
        maxChapterIndex: Int
    ) -> (entityID: String, label: String, isLore: Bool)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let visibleChars = wiki.visibleCharacters(maxChapterIndex: maxChapterIndex)
        if let exactChar = visibleChars.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
            return (entityID: exactChar.id.uuidString, label: "人物卡", isLore: false)
        }
        if let aliasChar = visibleChars.first(where: { char in
            char.aliases.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }
        }) {
            return (entityID: aliasChar.id.uuidString, label: "人物卡", isLore: false)
        }

        let visibleLoreCards = wiki.visibleLore(maxChapterIndex: maxChapterIndex)
        if let exactLore = visibleLoreCards.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
            return (entityID: Self.loreIDPrefix + exactLore.id.uuidString, label: "百科卡", isLore: true)
        }
        if let aliasLore = visibleLoreCards.first(where: { card in
            card.aliases.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }
        }) {
            return (entityID: Self.loreIDPrefix + aliasLore.id.uuidString, label: "百科卡", isLore: true)
        }

        return nil
    }
}

// MARK: - 后台任务状态与联网引用

/// 后台全书/已读进度分析任务状态。
public enum PureReadAIJobState: String, Sendable, Hashable {
    case idle
    case running
    case paused
    case completed
    case failed
}

/// 后台分析任务进度快照（供阅读器角落胶囊与 AI 进度页展示）。
public struct PureReadAIAnalysisJobSnapshot: Identifiable, Sendable, Hashable {
    public var id: String { bookUrl }
    public let bookUrl: String
    public let bookTitle: String
    public var state: PureReadAIJobState
    public var totalTargetChapters: Int
    public var completedChapters: Int
    public var currentBatchTitle: String
    public var lastError: String?

    public var progress: Double {
        guard totalTargetChapters > 0 else { return 0 }
        return min(1.0, Double(completedChapters) / Double(totalTargetChapters))
    }

    public init(
        bookUrl: String,
        bookTitle: String,
        state: PureReadAIJobState = .idle,
        totalTargetChapters: Int = 0,
        completedChapters: Int = 0,
        currentBatchTitle: String = "",
        lastError: String? = nil
    ) {
        self.bookUrl = bookUrl
        self.bookTitle = bookTitle
        self.state = state
        self.totalTargetChapters = totalTargetChapters
        self.completedChapters = completedChapters
        self.currentBatchTitle = currentBatchTitle
        self.lastError = lastError
    }
}

/// 可选联网考据返回的可点击来源条目。
public struct PureReadWebCitation: Identifiable, Codable, Hashable, Sendable {
    public var id: String { url }
    public let title: String
    public let snippet: String
    public let url: String

    public init(title: String, snippet: String, url: String) {
        self.title = title
        self.snippet = snippet
        self.url = url
    }
}
