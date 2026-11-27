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

/// 书籍级持久化随读 Wiki（断点续跑 Checkpoint + 人物图谱 + 章节精要）。
public struct PureReadBookWiki: Codable, Hashable, Sendable {
    public var bookUrl: String
    public var analyzedChapterIndices: [Int]
    public var characters: [PureReadCharacterProfile]
    public var digests: [PureReadChapterDigest]
    public var updatedAt: Date

    public init(
        bookUrl: String,
        analyzedChapterIndices: [Int] = [],
        characters: [PureReadCharacterProfile] = [],
        digests: [PureReadChapterDigest] = [],
        updatedAt: Date = Date()
    ) {
        self.bookUrl = bookUrl
        self.analyzedChapterIndices = analyzedChapterIndices
        self.characters = characters
        self.digests = digests
        self.updatedAt = updatedAt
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
