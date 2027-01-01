import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 段评排序方式（书源无关）。
public enum PureReadParagraphCommentSort: String, Codable, CaseIterable, Hashable, Sendable {
    case hot = "hot"
    case latest = "latest"

    public var displayName: String {
        switch self {
        case .hot: return "热门"
        case .latest: return "最新"
        }
    }
}

/// 书源段评能力声明（通用协议，可选挂在书源 JSON 的 `ruleParaComments` 字段）。
public struct PureReadParaCommentRule: Codable, Hashable, Sendable {
    /// 整章段评汇总请求模板（支持 `{{chapterUrl}}`、`{{bookUrl}}` 或 `@js:`）。
    public var summaryUrl: String?
    /// 单段段评列表请求模板（支持 `{{chapterUrl}}`、`{{bookUrl}}`、`{{paragraphKey}}`、`{{sort}}`、`{{cursor}}`、`{{page}}` 或 `@js:`）。
    public var listUrl: String?
    /// 支持的排序方式（默认 `[.hot, .latest]`）。
    public var supportedSorts: [PureReadParagraphCommentSort]
    /// 可选：当上游响应不是 PureRead 标准 JSON 时，用 `@js:` 转换为标准汇总 JSON。
    public var summaryParser: String?
    /// 可选：当上游响应不是 PureRead 标准 JSON 时，用 `@js:` 转换为标准列表 JSON。
    public var listParser: String?

    public init(
        summaryUrl: String? = nil,
        listUrl: String? = nil,
        supportedSorts: [PureReadParagraphCommentSort] = [.hot, .latest],
        summaryParser: String? = nil,
        listParser: String? = nil
    ) {
        self.summaryUrl = summaryUrl
        self.listUrl = listUrl
        self.supportedSorts = supportedSorts.isEmpty ? [.hot, .latest] : supportedSorts
        self.summaryParser = summaryParser
        self.listParser = listParser
    }

    public var isConfigured: Bool {
        let s = summaryUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let l = listUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !s.isEmpty && !l.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case summaryUrl, listUrl, supportedSorts, summaryParser, listParser
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summaryUrl = try? c.decodeIfPresent(String.self, forKey: .summaryUrl)
        listUrl = try? c.decodeIfPresent(String.self, forKey: .listUrl)
        let decodedSorts = (try? c.decodeIfPresent([PureReadParagraphCommentSort].self, forKey: .supportedSorts)) ?? []
        supportedSorts = decodedSorts.isEmpty ? [.hot, .latest] : decodedSorts
        summaryParser = try? c.decodeIfPresent(String.self, forKey: .summaryParser)
        listParser = try? c.decodeIfPresent(String.self, forKey: .listParser)
    }
}

/// 兼容社区 Legado 3.x 书源 JSON 的 `ruleReview` 段评/章评规则模型。
public struct PureReadLegadoReviewRule: Codable, Hashable, Sendable {
    /// 整章段评数量汇总或章评请求模板。
    public var reviewUrl: String?
    /// 单段/单条评论详情或列表请求模板。
    public var reviewQuoteUrl: String?
    /// 列表项提取规则（缺省时自动探测 JSON 数组 `items`/`data`/`list`/`reviews` 或 HTML 列表）。
    public var listRule: String?
    /// 评论者头像规则。
    public var avatarRule: String?
    /// 评论者昵称规则。
    public var authorRule: String?
    /// 评论正文规则。
    public var contentRule: String?
    /// 发布时间规则。
    public var postTimeRule: String?
    /// 点赞数规则。
    public var likeCountRule: String?
    /// 回复数规则。
    public var replyCountRule: String?
    /// 汇总项段落索引提取规则。
    public var paragraphIndexRule: String?
    /// 汇总项评论数量提取规则。
    public var countRule: String?
    /// 其余写操作字段保留无损编解码。
    public var voteUpUrl: String?
    public var voteDownUrl: String?
    public var postReviewUrl: String?
    public var postQuoteUrl: String?
    public var deleteUrl: String?

    public init(
        reviewUrl: String? = nil,
        reviewQuoteUrl: String? = nil,
        listRule: String? = nil,
        avatarRule: String? = nil,
        authorRule: String? = nil,
        contentRule: String? = nil,
        postTimeRule: String? = nil,
        likeCountRule: String? = nil,
        replyCountRule: String? = nil,
        paragraphIndexRule: String? = nil,
        countRule: String? = nil,
        voteUpUrl: String? = nil,
        voteDownUrl: String? = nil,
        postReviewUrl: String? = nil,
        postQuoteUrl: String? = nil,
        deleteUrl: String? = nil
    ) {
        self.reviewUrl = reviewUrl
        self.reviewQuoteUrl = reviewQuoteUrl
        self.listRule = listRule
        self.avatarRule = avatarRule
        self.authorRule = authorRule
        self.contentRule = contentRule
        self.postTimeRule = postTimeRule
        self.likeCountRule = likeCountRule
        self.replyCountRule = replyCountRule
        self.paragraphIndexRule = paragraphIndexRule
        self.countRule = countRule
        self.voteUpUrl = voteUpUrl
        self.voteDownUrl = voteDownUrl
        self.postReviewUrl = postReviewUrl
        self.postQuoteUrl = postQuoteUrl
        self.deleteUrl = deleteUrl
    }

    public var isConfigured: Bool {
        let r = reviewUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let q = reviewQuoteUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !r.isEmpty || !q.isEmpty
    }
}

/// 单个段落的段评角标汇总信息（通用结构）。
public struct PureReadParagraphCommentBadge: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(paragraphIndex)|\(paragraphKey)" }

    /// 章节正文的 0-based 自然段索引（用于客户端落位）。
    public var paragraphIndex: Int
    /// 上游查询该段评论的稳定主键（与展示序号解耦）。
    public var paragraphKey: String
    /// 该段评论总数。
    public var count: Int
    /// 是否为热评段。
    public var isHot: Bool
    /// 是否有作者评论。
    public var hasAuthorComment: Bool
    /// 原文段落前十余字摘要（用于防错位二次校验）。
    public var quotePreview: String?
    /// 可选：热评摘录预览。
    public var topCommentPreview: String?

    public init(
        paragraphIndex: Int,
        paragraphKey: String,
        count: Int,
        isHot: Bool = false,
        hasAuthorComment: Bool = false,
        quotePreview: String? = nil,
        topCommentPreview: String? = nil
    ) {
        self.paragraphIndex = paragraphIndex
        self.paragraphKey = paragraphKey
        self.count = count
        self.isHot = isHot
        self.hasAuthorComment = hasAuthorComment
        self.quotePreview = quotePreview
        self.topCommentPreview = topCommentPreview
    }

    /// 紧凑数字展示（如 `12`、`999`、`1.9k`、`1.2w`）。
    public var compactCountText: String {
        if count >= 10_000 {
            let val = Double(count) / 10_000.0
            return val >= 10 ? "\(Int(val))w" : String(format: "%.1fw", val).replacingOccurrences(of: ".0w", with: "w")
        }
        if count >= 1_000 {
            let val = Double(count) / 1_000.0
            return String(format: "%.1fk", val).replacingOccurrences(of: ".0k", with: "k")
        }
        return "\(count)"
    }

    private enum CodingKeys: String, CodingKey {
        case paragraphIndex, paragraphKey, count, isHot, hasAuthorComment, quotePreview, topCommentPreview
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paragraphIndex = (try? c.decode(Int.self, forKey: .paragraphIndex)) ?? 0
        if let strKey = try? c.decode(String.self, forKey: .paragraphKey) {
            paragraphKey = strKey
        } else if let intKey = try? c.decode(Int.self, forKey: .paragraphKey) {
            paragraphKey = String(intKey)
        } else {
            paragraphKey = String(paragraphIndex)
        }
        count = (try? c.decode(Int.self, forKey: .count)) ?? 0
        isHot = (try? c.decodeIfPresent(Bool.self, forKey: .isHot)) ?? false
        hasAuthorComment = (try? c.decodeIfPresent(Bool.self, forKey: .hasAuthorComment)) ?? false
        quotePreview = try? c.decodeIfPresent(String.self, forKey: .quotePreview)
        topCommentPreview = try? c.decodeIfPresent(String.self, forKey: .topCommentPreview)
    }
}

/// 整章段评汇总（通用结构）。
public struct PureReadParagraphCommentSummary: Codable, Hashable, Sendable {
    public var chapterUrl: String
    public var items: [PureReadParagraphCommentBadge]
    public var totalComments: Int

    public init(
        chapterUrl: String,
        items: [PureReadParagraphCommentBadge] = [],
        totalComments: Int? = nil
    ) {
        self.chapterUrl = chapterUrl
        self.items = items
        self.totalComments = totalComments ?? items.reduce(0) { $0 + max(0, $1.count) }
    }
}

/// 单条段评的楼中楼预览回复（通用结构）。
public struct PureReadParagraphReply: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var authorName: String
    public var authorBadges: [String]
    public var content: String
    public var likeCount: Int
    public var createdAt: Int?

    public init(
        id: String,
        authorName: String,
        authorBadges: [String] = [],
        content: String,
        likeCount: Int = 0,
        createdAt: Int? = nil
    ) {
        self.id = id
        self.authorName = authorName
        self.authorBadges = authorBadges
        self.content = content
        self.likeCount = likeCount
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, authorName, authorBadges, content, likeCount, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        authorName = (try? c.decode(String.self, forKey: .authorName)) ?? "书友"
        authorBadges = (try? c.decodeIfPresent([String].self, forKey: .authorBadges)) ?? []
        content = (try? c.decode(String.self, forKey: .content)) ?? ""
        likeCount = (try? c.decodeIfPresent(Int.self, forKey: .likeCount)) ?? 0
        createdAt = try? c.decodeIfPresent(Int.self, forKey: .createdAt)
    }
}

/// 单条段评内容（通用结构）。
public struct PureReadParagraphComment: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var authorName: String
    public var authorAvatarURL: String?
    public var authorBadges: [String]
    public var content: String
    public var likeCount: Int
    public var replyCount: Int
    public var hasAuthorLike: Bool
    public var createdAt: Int?
    public var timeDisplay: String?
    public var topReplies: [PureReadParagraphReply]
    public var imageURLs: [String]

    public init(
        id: String,
        authorName: String,
        authorAvatarURL: String? = nil,
        authorBadges: [String] = [],
        content: String,
        likeCount: Int = 0,
        replyCount: Int = 0,
        hasAuthorLike: Bool = false,
        createdAt: Int? = nil,
        timeDisplay: String? = nil,
        topReplies: [PureReadParagraphReply] = [],
        imageURLs: [String] = []
    ) {
        self.id = id
        self.authorName = authorName
        self.authorAvatarURL = authorAvatarURL
        self.authorBadges = authorBadges
        self.content = content
        self.likeCount = likeCount
        self.replyCount = replyCount
        self.hasAuthorLike = hasAuthorLike
        self.createdAt = createdAt
        self.timeDisplay = timeDisplay
        self.topReplies = topReplies
        self.imageURLs = imageURLs
    }

    private enum CodingKeys: String, CodingKey {
        case id, authorName, authorAvatarURL, authorBadges, content
        case likeCount, replyCount, hasAuthorLike, createdAt, timeDisplay
        case topReplies, imageURLs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        authorName = (try? c.decode(String.self, forKey: .authorName)) ?? "匿名书友"
        authorAvatarURL = try? c.decodeIfPresent(String.self, forKey: .authorAvatarURL)
        authorBadges = (try? c.decodeIfPresent([String].self, forKey: .authorBadges)) ?? []
        content = (try? c.decode(String.self, forKey: .content)) ?? ""
        likeCount = (try? c.decodeIfPresent(Int.self, forKey: .likeCount)) ?? 0
        replyCount = (try? c.decodeIfPresent(Int.self, forKey: .replyCount)) ?? 0
        hasAuthorLike = (try? c.decodeIfPresent(Bool.self, forKey: .hasAuthorLike)) ?? false
        createdAt = try? c.decodeIfPresent(Int.self, forKey: .createdAt)
        timeDisplay = try? c.decodeIfPresent(String.self, forKey: .timeDisplay)
        topReplies = (try? c.decodeIfPresent([PureReadParagraphReply].self, forKey: .topReplies)) ?? []
        imageURLs = (try? c.decodeIfPresent([String].self, forKey: .imageURLs)) ?? []
    }
}

/// 单段段评列表分页响应（通用结构）。
public struct PureReadParagraphCommentPage: Codable, Hashable, Sendable {
    public var paragraphKey: String
    public var paragraphQuote: String?
    public var totalCount: Int
    public var sort: PureReadParagraphCommentSort
    public var hasMore: Bool
    public var nextCursor: String?
    public var comments: [PureReadParagraphComment]

    public init(
        paragraphKey: String,
        paragraphQuote: String? = nil,
        totalCount: Int = 0,
        sort: PureReadParagraphCommentSort = .hot,
        hasMore: Bool = false,
        nextCursor: String? = nil,
        comments: [PureReadParagraphComment] = []
    ) {
        self.paragraphKey = paragraphKey
        self.paragraphQuote = paragraphQuote
        self.totalCount = totalCount
        self.sort = sort
        self.hasMore = hasMore
        self.nextCursor = nextCursor
        self.comments = comments
    }

    private enum CodingKeys: String, CodingKey {
        case paragraphKey, paragraphQuote, totalCount, sort, hasMore, nextCursor, comments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let strKey = try? c.decode(String.self, forKey: .paragraphKey) {
            paragraphKey = strKey
        } else if let intKey = try? c.decode(Int.self, forKey: .paragraphKey) {
            paragraphKey = String(intKey)
        } else {
            paragraphKey = ""
        }
        paragraphQuote = try? c.decodeIfPresent(String.self, forKey: .paragraphQuote)
        comments = (try? c.decodeIfPresent([PureReadParagraphComment].self, forKey: .comments)) ?? []
        totalCount = (try? c.decodeIfPresent(Int.self, forKey: .totalCount)) ?? comments.count
        sort = (try? c.decodeIfPresent(PureReadParagraphCommentSort.self, forKey: .sort)) ?? .hot
        hasMore = (try? c.decodeIfPresent(Bool.self, forKey: .hasMore)) ?? false
        if let cursor = try? c.decodeIfPresent(String.self, forKey: .nextCursor) {
            nextCursor = cursor
        } else if let intCursor = try? c.decodeIfPresent(Int.self, forKey: .nextCursor) {
            nextCursor = String(intCursor)
        } else {
            nextCursor = nil
        }
    }
}
