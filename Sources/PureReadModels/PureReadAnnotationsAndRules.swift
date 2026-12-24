import Foundation
#if SWIFT_PACKAGE
import PureReadSearch
#endif

/// 书签模型。
public struct PureReadBookmark: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var bookUrl: String
    public var bookName: String
    public var bookAuthor: String
    public var chapterIndex: Int
    public var chapterPosition: Int
    public var chapterTitle: String
    public var excerpt: String
    public var note: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        bookUrl: String,
        bookName: String,
        bookAuthor: String = "",
        chapterIndex: Int,
        chapterPosition: Int = 0,
        chapterTitle: String,
        excerpt: String = "",
        note: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookUrl = bookUrl
        self.bookName = bookName
        self.bookAuthor = bookAuthor
        self.chapterIndex = max(0, chapterIndex)
        self.chapterPosition = max(0, chapterPosition)
        self.chapterTitle = chapterTitle
        self.excerpt = excerpt
        self.note = note
        self.createdAt = createdAt
    }
}

/// 书架自定义分组。
public struct PureReadBookGroup: Identifiable, Codable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var sortOrder: Int

    public init(id: Int64, name: String, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }
}

/// 阅读时长记录。
public struct PureReadReadingRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(deviceID)#\(bookName)" }
    public var deviceID: String
    public var bookName: String
    public var durationSeconds: Int64
    public var lastReadAt: Date

    public init(
        deviceID: String = "",
        bookName: String,
        durationSeconds: Int64 = 0,
        lastReadAt: Date = Date()
    ) {
        self.deviceID = deviceID
        self.bookName = bookName
        self.durationSeconds = max(0, durationSeconds)
        self.lastReadAt = lastReadAt
    }
}

private final class PureReadReplaceRuleCache: @unchecked Sendable {
    static let shared = PureReadReplaceRuleCache()

    private final class RegexBox: NSObject {
        let regex: NSRegularExpression?
        init(_ regex: NSRegularExpression?) { self.regex = regex }
    }

    private final class MappingBox: NSObject {
        let mapping: [String: String]?
        init(_ mapping: [String: String]?) { self.mapping = mapping }
    }

    private let regexCache: NSCache<NSString, RegexBox> = {
        let cache = NSCache<NSString, RegexBox>()
        cache.countLimit = 512
        return cache
    }()

    private let mappingCache: NSCache<NSString, MappingBox> = {
        let cache = NSCache<NSString, MappingBox>()
        cache.countLimit = 64
        return cache
    }()

    func regex(for pattern: String) -> NSRegularExpression? {
        let key = pattern as NSString
        if let cached = regexCache.object(forKey: key) {
            return cached.regex
        }
        let compiled = try? NSRegularExpression(pattern: pattern, options: [])
        regexCache.setObject(RegexBox(compiled), forKey: key)
        return compiled
    }

    func characterMapping(for script: String, parse: (String) -> [String: String]?) -> [String: String]? {
        let key = script as NSString
        if let cached = mappingCache.object(forKey: key) {
            return cached.mapping
        }
        let parsed = parse(script)
        mappingCache.setObject(MappingBox(parsed), forKey: key)
        return parsed
    }
}

/// 正文/标题净化替换规则（内置预编译正则安全执行器）。
public struct PureReadReplaceRule: Identifiable, Codable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var group: String?
    public var pattern: String
    public var replacement: String
    public var isRegex: Bool
    public var scope: String?
    public var scopeTitle: Bool
    public var scopeContent: Bool
    public var isEnabled: Bool
    public var sortOrder: Int

    public init(
        id: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        name: String,
        group: String? = nil,
        pattern: String,
        replacement: String = "",
        isRegex: Bool = true,
        scope: String? = nil,
        scopeTitle: Bool = false,
        scopeContent: Bool = true,
        isEnabled: Bool = true,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.pattern = pattern
        self.replacement = replacement
        self.isRegex = isRegex
        self.scope = scope
        self.scopeTitle = scopeTitle
        self.scopeContent = scopeContent
        self.isEnabled = isEnabled
        self.sortOrder = sortOrder
    }

    public func matchesScope(bookName: String, sourceUrl: String) -> Bool {
        guard let rawScope = scope?.trimmingCharacters(in: .whitespacesAndNewlines), !rawScope.isEmpty else {
            return true
        }
        let tokens = rawScope.split { $0 == "," || $0 == "，" || $0 == "\n" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return true }
        return tokens.contains { token in
            bookName.localizedCaseInsensitiveContains(token) || sourceUrl.localizedCaseInsensitiveContains(token)
        }
    }

    public func apply(to text: String) -> String {
        guard isEnabled, !pattern.isEmpty else { return text }
        if !isRegex {
            return text.replacingOccurrences(of: pattern, with: replacement)
        }
        guard let regex = PureReadReplaceRuleCache.shared.regex(for: pattern) else {
            return text
        }
        let fullRange = NSRange(text.startIndex..., in: text)
        if let marker = replacement.range(of: "@js:", options: .caseInsensitive) {
            let matches = regex.matches(in: text, range: fullRange)
            guard !matches.isEmpty, replacement[..<marker.lowerBound].allSatisfy(\.isWhitespace),
                  let mapping = PureReadReplaceRuleCache.shared.characterMapping(
                      for: String(replacement[marker.upperBound...]),
                      parse: Self.characterMapping
                  ) else { return text }
            let output = NSMutableString(string: text)
            for match in matches.reversed() {
                if let value = mapping[output.substring(with: match.range)] {
                    output.replaceCharacters(in: match.range, with: value)
                }
            }
            return output as String
        }
        return regex.stringByReplacingMatches(in: text, options: [], range: fullRange, withTemplate: replacement)
    }

    // 导入的净化规则可能用 R=result; R=="０"?"0":…:R 表示字符映射。
    // 仅解析完整的映射表，避免在阅读页和规则预览中执行任意脚本。
    private static func characterMapping(_ script: String) -> [String: String]? {
        let scanner = Scanner(string: script)
        scanner.caseSensitive = true
        guard let variable = scanner.scanCharacters(from: .letters),
              scanner.scanString("=") != nil, scanner.scanString("result") != nil,
              scanner.scanString(";") != nil else { return nil }

        func literal() -> String? {
            guard let quote = scanner.scanString("\"") ?? scanner.scanString("'") else { return nil }
            scanner.charactersToBeSkipped = nil
            defer { scanner.charactersToBeSkipped = .whitespacesAndNewlines }
            let value = scanner.scanUpToString(quote) ?? ""
            guard !value.contains("\\"), scanner.scanString(quote) != nil else { return nil }
            return value
        }

        var mapping: [String: String] = [:]
        while scanner.scanString(variable) != nil {
            guard scanner.scanString("===") != nil || scanner.scanString("==") != nil else {
                _ = scanner.scanString(";")
                return scanner.isAtEnd ? mapping : nil
            }
            guard let key = literal(), scanner.scanString("?") != nil,
                  let value = literal(), scanner.scanString(":") != nil else { return nil }
            if mapping[key] == nil { mapping[key] = value }
        }
        return nil
    }
}

/// 在线朗读（HTTP TTS）服务配置。
public struct PureReadTTSEngineConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var urlTemplate: String
    public var headerJSON: String?
    public var contentType: String?
    public var voiceID: String?
    public var isDefault: Bool

    public init(
        id: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        name: String,
        urlTemplate: String,
        headerJSON: String? = nil,
        contentType: String? = nil,
        voiceID: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.urlTemplate = urlTemplate
        self.headerJSON = headerJSON
        self.contentType = contentType
        self.voiceID = voiceID
        self.isDefault = isDefault
    }
}

/// 搜索命中书籍（直接适配 `PureReadMergeableSearchHit`，无缝接入 `PureReadSearchAggregator`）。
public struct PureReadSearchResult: PureReadMergeableSearchHit, Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(sourceID)#\(bookUrl)" }

    public var bookUrl: String
    public var title: String
    public var author: String
    public var sourceID: String
    public var sourceName: String
    public var category: String?
    public var wordCount: String?
    public var coverURL: String?
    public var intro: String?
    public var latestChapter: String?
    public var originCount: Int

    public init(
        bookUrl: String,
        title: String,
        author: String = "",
        sourceID: String,
        sourceName: String = "",
        category: String? = nil,
        wordCount: String? = nil,
        coverURL: String? = nil,
        intro: String? = nil,
        latestChapter: String? = nil,
        originCount: Int = 1
    ) {
        self.bookUrl = bookUrl
        self.title = title
        self.author = author
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.category = category
        self.wordCount = wordCount
        self.coverURL = coverURL
        self.intro = intro
        self.latestChapter = latestChapter
        self.originCount = max(1, originCount)
    }

    public func toBook() -> PureReadBook {
        PureReadBook(
            bookUrl: bookUrl,
            origin: sourceID,
            originName: sourceName,
            kind: .onlineNovel,
            name: title,
            author: author,
            category: category,
            coverUrl: coverURL,
            intro: intro,
            wordCount: wordCount,
            latestChapterTitle: latestChapter
        )
    }
}
