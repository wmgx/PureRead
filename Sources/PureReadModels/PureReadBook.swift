import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 书籍格式与来源分类。
public enum PureReadBookKind: String, Codable, CaseIterable, Hashable, Sendable {
    case onlineNovel
    case onlineAudio
    case onlineComic
    case localTXT
    case localEPUB
    case localPDF
    case localComic
    case localMOBI
    case localDOCX

    public var isLocal: Bool {
        switch self {
        case .localTXT, .localEPUB, .localPDF, .localComic, .localMOBI, .localDOCX:
            return true
        case .onlineNovel, .onlineAudio, .onlineComic:
            return false
        }
    }
}

/// 书籍阅读状态。
public enum PureReadReadingStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case unread
    case reading
    case finished
    case onHold
}

/// PureRead 原生书籍领域模型。
public struct PureReadBook: PureReadBookIdentity, Identifiable, Codable, Hashable, Sendable {
    public var id: String { bookUrl }
    public var isLocal: Bool { kind.isLocal }

    public var bookUrl: String
    public var tocUrl: String
    public var origin: String
    public var originName: String
    public var kind: PureReadBookKind

    public var name: String
    public var author: String
    public var category: String?
    public var coverUrl: String?
    public var customCoverUrl: String?
    public var intro: String?
    public var wordCount: String?
    public var latestChapterTitle: String?

    public var totalChapters: Int
    public var currentChapterIndex: Int
    public var currentChapterPosition: Int
    public var currentChapterTitle: String?
    public var epubLocatorJSON: String?

    public var groupMask: Int64
    public var sortOrder: Int
    public var status: PureReadReadingStatus
    public var isPinned: Bool
    public var isPrivate: Bool
    public var unreadUpdateCount: Int

    public var addedAt: Date
    public var lastReadAt: Date?
    public var latestCheckedAt: Date?

    public init(
        bookUrl: String,
        tocUrl: String = "",
        origin: String = "local",
        originName: String = "",
        kind: PureReadBookKind = .onlineNovel,
        name: String,
        author: String = "",
        category: String? = nil,
        coverUrl: String? = nil,
        customCoverUrl: String? = nil,
        intro: String? = nil,
        wordCount: String? = nil,
        latestChapterTitle: String? = nil,
        totalChapters: Int = 0,
        currentChapterIndex: Int = 0,
        currentChapterPosition: Int = 0,
        currentChapterTitle: String? = nil,
        epubLocatorJSON: String? = nil,
        groupMask: Int64 = 0,
        sortOrder: Int = 0,
        status: PureReadReadingStatus = .unread,
        isPinned: Bool = false,
        isPrivate: Bool = false,
        unreadUpdateCount: Int = 0,
        addedAt: Date = Date(),
        lastReadAt: Date? = nil,
        latestCheckedAt: Date? = nil
    ) {
        self.bookUrl = bookUrl
        self.tocUrl = tocUrl.isEmpty ? bookUrl : tocUrl
        self.origin = origin
        self.originName = originName
        self.kind = kind
        self.name = name
        self.author = author
        self.category = category
        self.coverUrl = coverUrl
        self.customCoverUrl = customCoverUrl
        self.intro = intro
        self.wordCount = wordCount
        self.latestChapterTitle = latestChapterTitle
        self.totalChapters = max(0, totalChapters)
        self.currentChapterIndex = max(0, currentChapterIndex)
        self.currentChapterPosition = max(0, currentChapterPosition)
        self.currentChapterTitle = currentChapterTitle
        self.epubLocatorJSON = epubLocatorJSON
        self.groupMask = groupMask
        self.sortOrder = sortOrder
        self.status = status
        self.isPinned = isPinned
        self.isPrivate = isPrivate
        self.unreadUpdateCount = max(0, unreadUpdateCount)
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.latestCheckedAt = latestCheckedAt
    }

    public var resolvedCoverUrl: String? {
        if let custom = customCoverUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if let remote = coverUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !remote.isEmpty {
            return remote
        }
        return nil
    }
}

/// 书架「最近删除」回收站记录（默认保留 30 天，支持无损恢复书籍、目录、阅读进度、书签与本地文件）。
public struct PureReadDeletedBookRecord: Identifiable, Codable, Hashable, Sendable {
    public static let retentionDays: Int = 30

    public var id: String { book.bookUrl }
    public var book: PureReadBook
    public var deletedAt: Date
    public var chapterCount: Int
    public var bookmarkCount: Int

    public init(
        book: PureReadBook,
        deletedAt: Date = Date(),
        chapterCount: Int = 0,
        bookmarkCount: Int = 0
    ) {
        self.book = book
        self.deletedAt = deletedAt
        self.chapterCount = max(0, chapterCount)
        self.bookmarkCount = max(0, bookmarkCount)
    }

    public func remainingDays(referenceDate: Date = Date()) -> Int {
        let elapsedSeconds = max(0, referenceDate.timeIntervalSince(deletedAt))
        let elapsedDays = Int(elapsedSeconds / 86_400)
        return max(0, Self.retentionDays - elapsedDays)
    }
}
