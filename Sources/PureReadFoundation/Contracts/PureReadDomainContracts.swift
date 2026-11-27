import Foundation

/// 书籍最小身份契约：供划线、笔记、AI 伴读、知识库、同步等自研模块面向协议编程，
/// 无需直接依赖旧版 `Book` 具体结构体。
public protocol PureReadBookIdentity: Sendable {
    var bookUrl: String { get }
    var name: String { get }
    var author: String { get }
}

/// 章节最小身份契约。
public protocol PureReadChapterIdentity: Sendable {
    var bookUrl: String { get }
    var url: String { get }
    var title: String { get }
    var index: Int { get }
}

/// 书源最小身份契约。
public protocol PureReadSourceIdentity: Sendable {
    var bookSourceUrl: String { get }
    var bookSourceName: String { get }
    var enabled: Bool { get }
}

/// 跨模块传递的阅读进度快照（独立于数据库实现）。
public struct PureReadReadingProgressSnapshot: Codable, Equatable, Sendable {
    public var bookUrl: String
    public var chapterIndex: Int
    public var chapterPosition: Int
    public var chapterTitle: String?
    public var updatedAt: Date

    public init(
        bookUrl: String,
        chapterIndex: Int,
        chapterPosition: Int,
        chapterTitle: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.bookUrl = bookUrl
        self.chapterIndex = chapterIndex
        self.chapterPosition = chapterPosition
        self.chapterTitle = chapterTitle
        self.updatedAt = updatedAt
    }
}

/// 跨模块传递的章节正文只读快照。
public struct PureReadChapterContentSnapshot: Equatable, Sendable {
    public var bookUrl: String
    public var chapterIndex: Int
    public var chapterTitle: String
    public var content: String
    public var isOfflineDownloaded: Bool

    public init(
        bookUrl: String,
        chapterIndex: Int,
        chapterTitle: String,
        content: String,
        isOfflineDownloaded: Bool = false
    ) {
        self.bookUrl = bookUrl
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.content = content
        self.isOfflineDownloaded = isOfflineDownloaded
    }
}
