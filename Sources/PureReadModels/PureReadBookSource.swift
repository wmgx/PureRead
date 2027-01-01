import CryptoKit
import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 书源媒体类型（兼容公开书源 JSON 数值约定：0=文字、1=有声、2=图片/漫画）。
public enum PureReadSourceMediaType: Int, Codable, CaseIterable, Hashable, Sendable {
    case text = 0
    case audio = 1
    case image = 2
}

/// 搜索列表解析规则。
public struct PureReadSearchRule: Codable, Hashable, Sendable {
    public var bookList: String?
    public var name: String?
    public var author: String?
    public var kind: String?
    public var wordCount: String?
    public var lastChapter: String?
    public var intro: String?
    public var coverUrl: String?
    public var bookUrl: String?
    public var checkKeyWord: String?

    public init(
        bookList: String? = nil,
        name: String? = nil,
        author: String? = nil,
        kind: String? = nil,
        wordCount: String? = nil,
        lastChapter: String? = nil,
        intro: String? = nil,
        coverUrl: String? = nil,
        bookUrl: String? = nil,
        checkKeyWord: String? = nil
    ) {
        self.bookList = bookList
        self.name = name
        self.author = author
        self.kind = kind
        self.wordCount = wordCount
        self.lastChapter = lastChapter
        self.intro = intro
        self.coverUrl = coverUrl
        self.bookUrl = bookUrl
        self.checkKeyWord = checkKeyWord
    }
}

/// 书籍详情页解析规则。
public struct PureReadBookInfoRule: Codable, Hashable, Sendable {
    public var initializeRule: String?
    public var name: String?
    public var author: String?
    public var kind: String?
    public var wordCount: String?
    public var lastChapter: String?
    public var intro: String?
    public var coverUrl: String?
    public var tocUrl: String?

    enum CodingKeys: String, CodingKey {
        case initializeRule = "init"
        case name, author, kind, wordCount, lastChapter, intro, coverUrl, tocUrl
    }

    public init(
        initializeRule: String? = nil,
        name: String? = nil,
        author: String? = nil,
        kind: String? = nil,
        wordCount: String? = nil,
        lastChapter: String? = nil,
        intro: String? = nil,
        coverUrl: String? = nil,
        tocUrl: String? = nil
    ) {
        self.initializeRule = initializeRule
        self.name = name
        self.author = author
        self.kind = kind
        self.wordCount = wordCount
        self.lastChapter = lastChapter
        self.intro = intro
        self.coverUrl = coverUrl
        self.tocUrl = tocUrl
    }
}

/// 目录页解析规则。
public struct PureReadTocRule: Codable, Hashable, Sendable {
    public var chapterList: String?
    public var chapterName: String?
    public var chapterUrl: String?
    public var isVolume: String?
    public var nextTocUrl: String?
    public var formatJs: String?

    public init(
        chapterList: String? = nil,
        chapterName: String? = nil,
        chapterUrl: String? = nil,
        isVolume: String? = nil,
        nextTocUrl: String? = nil,
        formatJs: String? = nil
    ) {
        self.chapterList = chapterList
        self.chapterName = chapterName
        self.chapterUrl = chapterUrl
        self.isVolume = isVolume
        self.nextTocUrl = nextTocUrl
        self.formatJs = formatJs
    }
}

/// 正文页解析规则。
public struct PureReadContentRule: Codable, Hashable, Sendable {
    public var content: String?
    public var title: String?
    public var nextContentUrl: String?
    public var replaceRegex: String?
    public var imageStyle: String?
    public var sourceRegex: String?
    public var webJs: String?

    public init(
        content: String? = nil,
        title: String? = nil,
        nextContentUrl: String? = nil,
        replaceRegex: String? = nil,
        imageStyle: String? = nil,
        sourceRegex: String? = nil,
        webJs: String? = nil
    ) {
        self.content = content
        self.title = title
        self.nextContentUrl = nextContentUrl
        self.replaceRegex = replaceRegex
        self.imageStyle = imageStyle
        self.sourceRegex = sourceRegex
        self.webJs = webJs
    }
}

/// PureRead 原生书源模型：原生兼容公开书源 JSON 字段，同时保留扩展字段透传（`extraFields`）。
public struct PureReadBookSource: PureReadSourceIdentity, Identifiable, Codable, Hashable, Sendable {
    public var id: String { bookSourceUrl }

    public var bookSourceUrl: String
    public var bookSourceName: String
    public var bookSourceGroup: String?
    public var bookSourceType: PureReadSourceMediaType
    public var bookSourceComment: String?
    public var enabled: Bool
    public var enabledExplore: Bool
    public var customOrder: Int
    public var weight: Int

    public var header: String?
    public var concurrentRate: String?
    public var jsLib: String?
    public var loginUrl: String?
    public var loginCheckJs: String?
    public var searchUrl: String?
    public var exploreUrl: String?
    public var bookUrlPattern: String?

    public var ruleSearch: PureReadSearchRule?
    public var ruleExplore: PureReadSearchRule?
    public var ruleBookInfo: PureReadBookInfoRule?
    public var ruleToc: PureReadTocRule?
    public var ruleContent: PureReadContentRule?
    public var ruleParaComments: PureReadParaCommentRule?
    public var ruleReview: PureReadLegadoReviewRule?
    public var extraFields: [String: PureJSONValue]

    public init(
        bookSourceUrl: String,
        bookSourceName: String,
        bookSourceGroup: String? = nil,
        bookSourceType: PureReadSourceMediaType = .text,
        bookSourceComment: String? = nil,
        enabled: Bool = true,
        enabledExplore: Bool = true,
        customOrder: Int = 0,
        weight: Int = 0,
        header: String? = nil,
        concurrentRate: String? = nil,
        jsLib: String? = nil,
        loginUrl: String? = nil,
        loginCheckJs: String? = nil,
        searchUrl: String? = nil,
        exploreUrl: String? = nil,
        bookUrlPattern: String? = nil,
        ruleSearch: PureReadSearchRule? = nil,
        ruleExplore: PureReadSearchRule? = nil,
        ruleBookInfo: PureReadBookInfoRule? = nil,
        ruleToc: PureReadTocRule? = nil,
        ruleContent: PureReadContentRule? = nil,
        ruleParaComments: PureReadParaCommentRule? = nil,
        ruleReview: PureReadLegadoReviewRule? = nil,
        extraFields: [String: PureJSONValue] = [:]
    ) {
        self.bookSourceUrl = bookSourceUrl
        self.bookSourceName = bookSourceName
        self.bookSourceGroup = bookSourceGroup
        self.bookSourceType = bookSourceType
        self.bookSourceComment = bookSourceComment
        self.enabled = enabled
        self.enabledExplore = enabledExplore
        self.customOrder = customOrder
        self.weight = weight
        self.header = header
        self.concurrentRate = concurrentRate
        self.jsLib = jsLib
        self.loginUrl = loginUrl
        self.loginCheckJs = loginCheckJs
        self.searchUrl = searchUrl
        self.exploreUrl = exploreUrl
        self.bookUrlPattern = bookUrlPattern
        self.ruleSearch = ruleSearch
        self.ruleExplore = ruleExplore
        self.ruleBookInfo = ruleBookInfo
        self.ruleToc = ruleToc
        self.ruleContent = ruleContent
        self.ruleParaComments = ruleParaComments
        self.ruleReview = ruleReview
        self.extraFields = extraFields
    }

    public var host: String {
        URL(string: bookSourceUrl)?.host?.lowercased() ?? bookSourceUrl.lowercased()
    }

    public var groups: [String] {
        guard let raw = bookSourceGroup else { return [] }
        return raw.split { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var usesJavaScriptInSearch: Bool {
        let fields = [
            searchUrl,
            ruleSearch?.bookList,
            ruleSearch?.name,
            ruleSearch?.bookUrl
        ].compactMap { $0?.lowercased() }
        return fields.contains { $0.contains("@js:") || $0.contains("<js>") }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case bookSourceUrl, bookSourceName, bookSourceGroup, bookSourceType, bookSourceComment
        case enabled, enabledExplore, customOrder, weight
        case header, concurrentRate, jsLib, loginUrl, loginCheckJs
        case searchUrl, exploreUrl, bookUrlPattern
        case ruleSearch, ruleExplore, ruleBookInfo, ruleToc, ruleContent, ruleParaComments, ruleReview
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookSourceUrl = try c.decode(String.self, forKey: .bookSourceUrl)
        bookSourceName = (try? c.decodeIfPresent(String.self, forKey: .bookSourceName)) ?? bookSourceUrl
        bookSourceGroup = try? c.decodeIfPresent(String.self, forKey: .bookSourceGroup)
        let rawType = Self.decodeFlexibleInt(c, forKey: .bookSourceType) ?? 0
        bookSourceType = PureReadSourceMediaType(rawValue: rawType) ?? .text
        bookSourceComment = try? c.decodeIfPresent(String.self, forKey: .bookSourceComment)
        enabled = Self.decodeFlexibleBool(c, forKey: .enabled) ?? true
        enabledExplore = Self.decodeFlexibleBool(c, forKey: .enabledExplore) ?? true
        customOrder = Self.decodeFlexibleInt(c, forKey: .customOrder) ?? 0
        weight = Self.decodeFlexibleInt(c, forKey: .weight) ?? 0
        header = try? c.decodeIfPresent(String.self, forKey: .header)
        concurrentRate = Self.decodeFlexibleString(c, forKey: .concurrentRate)
        jsLib = try? c.decodeIfPresent(String.self, forKey: .jsLib)
        loginUrl = try? c.decodeIfPresent(String.self, forKey: .loginUrl)
        loginCheckJs = try? c.decodeIfPresent(String.self, forKey: .loginCheckJs)
        searchUrl = try? c.decodeIfPresent(String.self, forKey: .searchUrl)
        exploreUrl = try? c.decodeIfPresent(String.self, forKey: .exploreUrl)
        bookUrlPattern = try? c.decodeIfPresent(String.self, forKey: .bookUrlPattern)
        ruleSearch = try? c.decodeIfPresent(PureReadSearchRule.self, forKey: .ruleSearch)
        ruleExplore = try? c.decodeIfPresent(PureReadSearchRule.self, forKey: .ruleExplore)
        ruleBookInfo = try? c.decodeIfPresent(PureReadBookInfoRule.self, forKey: .ruleBookInfo)
        ruleToc = try? c.decodeIfPresent(PureReadTocRule.self, forKey: .ruleToc)
        ruleContent = try? c.decodeIfPresent(PureReadContentRule.self, forKey: .ruleContent)
        ruleParaComments = try? c.decodeIfPresent(PureReadParaCommentRule.self, forKey: .ruleParaComments)
        ruleReview = try? c.decodeIfPresent(PureReadLegadoReviewRule.self, forKey: .ruleReview)

        let known = Set(CodingKeys.allCases.map(\.rawValue))
        if case .object(let dict) = try? PureJSONValue(from: decoder) {
            extraFields = dict.filter { !known.contains($0.key) }
        } else {
            extraFields = [:]
        }
    }

    private static func decodeFlexibleInt(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Int? {
        if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func decodeFlexibleBool(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Bool? {
        if let v = try? c.decodeIfPresent(Bool.self, forKey: key) { return v }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i != 0 }
        if let s = try? c.decodeIfPresent(String.self, forKey: key)?.lowercased() {
            if ["true", "1", "yes"].contains(s) { return true }
            if ["false", "0", "no"].contains(s) { return false }
        }
        return nil
    }

    private static func decodeFlexibleString(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> String? {
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return String(i) }
        return nil
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.intValue = intValue
            self.stringValue = String(intValue)
        }
    }

    public func encode(to encoder: Encoder) throws {
        if !extraFields.isEmpty {
            let known = Set(CodingKeys.allCases.map(\.rawValue))
            var extraContainer = encoder.container(keyedBy: DynamicCodingKey.self)
            for (key, value) in extraFields where !known.contains(key) {
                if let codingKey = DynamicCodingKey(stringValue: key) {
                    try extraContainer.encode(value, forKey: codingKey)
                }
            }
        }

        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bookSourceUrl, forKey: .bookSourceUrl)
        try c.encode(bookSourceName, forKey: .bookSourceName)
        try c.encodeIfPresent(bookSourceGroup, forKey: .bookSourceGroup)
        try c.encode(bookSourceType.rawValue, forKey: .bookSourceType)
        try c.encodeIfPresent(bookSourceComment, forKey: .bookSourceComment)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(enabledExplore, forKey: .enabledExplore)
        try c.encode(customOrder, forKey: .customOrder)
        try c.encode(weight, forKey: .weight)
        try c.encodeIfPresent(header, forKey: .header)
        try c.encodeIfPresent(concurrentRate, forKey: .concurrentRate)
        try c.encodeIfPresent(jsLib, forKey: .jsLib)
        try c.encodeIfPresent(loginUrl, forKey: .loginUrl)
        try c.encodeIfPresent(loginCheckJs, forKey: .loginCheckJs)
        try c.encodeIfPresent(searchUrl, forKey: .searchUrl)
        try c.encodeIfPresent(exploreUrl, forKey: .exploreUrl)
        try c.encodeIfPresent(bookUrlPattern, forKey: .bookUrlPattern)
        try c.encodeIfPresent(ruleSearch, forKey: .ruleSearch)
        try c.encodeIfPresent(ruleExplore, forKey: .ruleExplore)
        try c.encodeIfPresent(ruleBookInfo, forKey: .ruleBookInfo)
        try c.encodeIfPresent(ruleToc, forKey: .ruleToc)
        try c.encodeIfPresent(ruleContent, forKey: .ruleContent)
        try c.encodeIfPresent(ruleParaComments, forKey: .ruleParaComments)
        try c.encodeIfPresent(ruleReview, forKey: .ruleReview)
    }

    private struct RuleOnlyCanonicalPayload: Encodable {
        let bookSourceUrl: String
        let bookSourceType: Int
        let nonSensitiveHeader: String?
        let concurrentRate: String?
        let jsLib: String?
        let loginUrl: String?
        let loginCheckJs: String?
        let searchUrl: String?
        let exploreUrl: String?
        let bookUrlPattern: String?
        let ruleSearch: PureReadSearchRule?
        let ruleExplore: PureReadSearchRule?
        let ruleBookInfo: PureReadBookInfoRule?
        let ruleToc: PureReadTocRule?
        let ruleContent: PureReadContentRule?
        let ruleParaComments: PureReadParaCommentRule?
        let ruleReview: PureReadLegadoReviewRule?
        let extraFields: [String: PureJSONValue]
    }

    private struct RemoteSyncCanonicalPayload: Encodable {
        let ruleFingerprint: String
        let bookSourceName: String
        let bookSourceGroup: String?
        let bookSourceComment: String?
    }

    /// 仅针对解析规则、网络模板与扩展字段计算稳定指纹（排除启停、权重、排序、分组和敏感 Cookie）。
    /// 用于判定用户是否手动修改过规则本身。
    public func ruleOnlyFingerprint() -> String {
        let payload = RuleOnlyCanonicalPayload(
            bookSourceUrl: bookSourceUrl,
            bookSourceType: bookSourceType.rawValue,
            nonSensitiveHeader: PureReadSourceHeaderSanitizer.removingSensitiveHeaders(from: header),
            concurrentRate: concurrentRate,
            jsLib: jsLib,
            loginUrl: loginUrl,
            loginCheckJs: loginCheckJs,
            searchUrl: searchUrl,
            exploreUrl: exploreUrl,
            bookUrlPattern: bookUrlPattern,
            ruleSearch: ruleSearch,
            ruleExplore: ruleExplore,
            ruleBookInfo: ruleBookInfo,
            ruleToc: ruleToc,
            ruleContent: ruleContent,
            ruleParaComments: ruleParaComments,
            ruleReview: ruleReview,
            extraFields: extraFields
        )
        return Self.sha256Hex(of: payload)
    }

    /// 针对全部远端托管字段计算稳定指纹（包含规则指纹 + 书源名/备注/原始分组，排除本地偏好与敏感鉴权头）。
    /// 用于订阅同步三方合并判断远端是否发生变更。
    public func remoteSyncFingerprint() -> String {
        let payload = RemoteSyncCanonicalPayload(
            ruleFingerprint: ruleOnlyFingerprint(),
            bookSourceName: bookSourceName,
            bookSourceGroup: bookSourceGroup,
            bookSourceComment: bookSourceComment
        )
        return Self.sha256Hex(of: payload)
    }

    /// 导出或分享书源时的安全拷贝：按需应用用户自定义分组，并默认脱敏敏感请求头。
    public func preparedForExport(
        customGroupOverride: String? = nil,
        stripSensitiveHeaders: Bool = true
    ) -> PureReadBookSource {
        var copy = self
        if let customGroupOverride {
            let trimmed = customGroupOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                copy.bookSourceGroup = trimmed
            }
        }
        if stripSensitiveHeaders {
            copy.header = PureReadSourceHeaderSanitizer.removingSensitiveHeaders(from: copy.header)
        }
        return copy
    }

    private static func sha256Hex<T: Encodable>(of value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(value)) ?? Data()
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
