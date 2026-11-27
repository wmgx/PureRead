import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// PureRead 原生章节领域模型。
public struct PureReadChapter: PureReadChapterIdentity, Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(bookUrl)#\(index)#\(url)" }

    public var bookUrl: String
    public var url: String
    public var title: String
    public var index: Int
    public var isVolume: Bool
    public var wordCount: String?
    public var isRead: Bool
    public var isDownloaded: Bool

    public init(
        bookUrl: String,
        url: String,
        title: String,
        index: Int,
        isVolume: Bool = false,
        wordCount: String? = nil,
        isRead: Bool = false,
        isDownloaded: Bool = false
    ) {
        self.bookUrl = bookUrl
        self.url = url
        self.title = title
        self.index = max(0, index)
        self.isVolume = isVolume
        self.wordCount = wordCount
        self.isRead = isRead
        self.isDownloaded = isDownloaded
    }
}
