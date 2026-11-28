import Foundation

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
    public var id: String { name }
    public var name: String
    public var aliases: [String]
    public var roleTitle: String
    public var faction: String
    public var summary: String
    public var firstSeenChapterIndex: Int
    public var appearanceChapterIndices: [Int]
    public var relations: [PureReadCharacterRelation]

    public init(
        name: String,
        aliases: [String] = [],
        roleTitle: String = "",
        faction: String = "",
        summary: String = "",
        firstSeenChapterIndex: Int = 0,
        appearanceChapterIndices: [Int] = [],
        relations: [PureReadCharacterRelation] = []
    ) {
        self.name = name
        self.aliases = aliases
        self.roleTitle = roleTitle
        self.faction = faction
        self.summary = summary
        self.firstSeenChapterIndex = firstSeenChapterIndex
        self.appearanceChapterIndices = appearanceChapterIndices
        self.relations = relations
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

/// 书籍级持久化随读 Wiki（断点续跑 Checkpoint + 人物图谱 + 章节精要 + 共享已读总览回顾）。
public struct PureReadBookWiki: Codable, Hashable, Sendable {
    public var bookUrl: String
    public var analyzedChapterIndices: [Int]
    public var characters: [PureReadCharacterProfile]
    public var digests: [PureReadChapterDigest]
    public var overallRecap: String
    public var overallRecapChapterIndex: Int?
    public var overallRecapUpdatedAt: Date?
    public var updatedAt: Date

    public init(
        bookUrl: String,
        analyzedChapterIndices: [Int] = [],
        characters: [PureReadCharacterProfile] = [],
        digests: [PureReadChapterDigest] = [],
        overallRecap: String = "",
        overallRecapChapterIndex: Int? = nil,
        overallRecapUpdatedAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.bookUrl = bookUrl
        self.analyzedChapterIndices = analyzedChapterIndices
        self.characters = characters
        self.digests = digests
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
        self.overallRecap = try c.decodeIfPresent(String.self, forKey: .overallRecap) ?? ""
        self.overallRecapChapterIndex = try c.decodeIfPresent(Int.self, forKey: .overallRecapChapterIndex)
        self.overallRecapUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .overallRecapUpdatedAt)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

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
