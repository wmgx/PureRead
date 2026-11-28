import Foundation
import PureReadFoundation
import PureReadLibrary
import PureReadLocalBook
import PureReadModels

/// 纯阅完整备份清单。
public struct PureReadBackupManifest: Codable, Hashable, Sendable {
    public let app: String
    public let schemaVersion: Int
    public let exportedAt: Date
    public let bookCount: Int
    public let sourceCount: Int
    public let highlightCount: Int

    public init(
        app: String = "PureRead",
        schemaVersion: Int = 1,
        exportedAt: Date = Date(),
        bookCount: Int,
        sourceCount: Int,
        highlightCount: Int
    ) {
        self.app = app
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.bookCount = bookCount
        self.sourceCount = sourceCount
        self.highlightCount = highlightCount
    }
}

/// 纯阅完整备份快照（书架、书源、净化规则、TTS 配置、划线笔记与阅读会话）。
public struct PureReadBackupPayload: Codable, Sendable {
    public let manifest: PureReadBackupManifest
    public let books: [PureReadBook]
    public let sources: [PureReadBookSource]
    public let replaceRules: [PureReadReplaceRule]
    public let ttsEngines: [PureReadTTSEngineConfig]
    public let highlights: [ReadingHighlight]
    public let readingSessions: [PureReadReadingSession]

    public init(
        books: [PureReadBook],
        sources: [PureReadBookSource],
        replaceRules: [PureReadReplaceRule],
        ttsEngines: [PureReadTTSEngineConfig],
        highlights: [ReadingHighlight],
        readingSessions: [PureReadReadingSession],
        exportedAt: Date = Date()
    ) {
        self.manifest = PureReadBackupManifest(
            exportedAt: exportedAt,
            bookCount: books.count,
            sourceCount: sources.count,
            highlightCount: highlights.count
        )
        self.books = books
        self.sources = sources
        self.replaceRules = replaceRules
        self.ttsEngines = ttsEngines
        self.highlights = highlights
        self.readingSessions = readingSessions
    }
}

/// 基于 `PureReadZipArchive` 的完整备份打包与解包器（自动脱敏敏感请求头）。
public enum PureReadBackupArchiver {
    private static let sensitiveHeaderPattern = try? NSRegularExpression(
        pattern: #"(?i)(authorization|api[_-]?key|token|secret|cookie|password|passwd|pwd|auth|session)"#
    )

    public static func sanitizeTTSEngines(_ engines: [PureReadTTSEngineConfig]) -> [PureReadTTSEngineConfig] {
        engines.map { engine in
            var copy = engine
            if let rawHeaders = copy.headerJSON,
               let data = rawHeaders.data(using: .utf8),
               var dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                let filtered = dict.filter { key, _ in
                    guard let regex = sensitiveHeaderPattern else { return true }
                    let range = NSRange(key.startIndex..., in: key)
                    return regex.firstMatch(in: key, range: range) == nil
                }
                dict = filtered
                if dict.isEmpty {
                    copy.headerJSON = nil
                } else if let encoded = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) {
                    copy.headerJSON = String(decoding: encoded, as: UTF8.self)
                }
            }
            return copy
        }
    }

    public static func exportZIP(payload: PureReadBackupPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let sanitizedTTS = sanitizeTTSEngines(payload.ttsEngines)
        let files: [(String, Data)] = [
            ("manifest.json", try encoder.encode(payload.manifest)),
            ("books.json", try encoder.encode(payload.books)),
            ("sources.json", try encoder.encode(payload.sources)),
            ("replace_rules.json", try encoder.encode(payload.replaceRules)),
            ("tts_engines.json", try encoder.encode(sanitizedTTS)),
            ("highlights.json", try encoder.encode(payload.highlights)),
            ("reading_sessions.json", try encoder.encode(payload.readingSessions))
        ]
        return try PureReadZipArchive.createArchive(files: files, compress: true)
    }

    public enum BackupImportError: Error, LocalizedError, Sendable {
        case unrecognizedArchive

        public var errorDescription: String? {
            switch self {
            case .unrecognizedArchive:
                return "该 ZIP 压缩包中未发现有效的备份清单（books.json / bookshelf.json / bookSource.json 等）"
            }
        }
    }

    private static let knownBackupFileNames: [String] = [
        "manifest.json",
        "books.json",
        "sources.json",
        "replace_rules.json",
        "tts_engines.json",
        "highlights.json",
        "reading_sessions.json",
        "bookshelf.json",
        "bookSource.json",
        "replaceRule.json",
        "httpTTS.json",
        "readRecord.json"
    ]

    /// 判断一段 ZIP 数据是否为可恢复的备份归档（支持 PureRead 原生格式与常见通用 JSON 备份格式，含子目录嵌套）。
    public static func isBackupArchive(_ data: Data) -> Bool {
        guard let archive = try? PureReadZipArchive(data: data) else { return false }
        return knownBackupFileNames.contains { archive.entry(named: $0) != nil }
    }

    public static func importZIP(_ data: Data) throws -> PureReadBackupPayload {
        let archive = try PureReadZipArchive(data: data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let matchedKnown = knownBackupFileNames.contains { archive.entry(named: $0) != nil }
        guard matchedKnown else {
            throw BackupImportError.unrecognizedArchive
        }

        // 1. 书籍（优先原生 books.json，兼容通用 bookshelf.json）
        var books: [PureReadBook] = []
        if let raw = try? archive.data(forPath: "books.json"),
           let decoded = try? decoder.decode([PureReadBook].self, from: raw) {
            books = decoded
        } else if let raw = try? archive.data(forPath: "bookshelf.json") {
            books = decodeGenericBooks(from: raw)
        }

        // 2. 书源（优先原生 sources.json，兼容通用 bookSource.json）
        var sources: [PureReadBookSource] = []
        if let raw = try? archive.data(forPath: "sources.json"),
           let decoded = try? decoder.decode([PureReadBookSource].self, from: raw) {
            sources = decoded
        } else if let raw = try? archive.data(forPath: "bookSource.json"),
                  let decoded = try? JSONDecoder().decode([PureReadBookSource].self, from: raw) {
            sources = decoded
        }

        // 3. 正文净化规则（优先原生 replace_rules.json，兼容通用 replaceRule.json）
        var rules: [PureReadReplaceRule] = []
        if let raw = try? archive.data(forPath: "replace_rules.json"),
           let decoded = try? decoder.decode([PureReadReplaceRule].self, from: raw) {
            rules = decoded
        } else if let raw = try? archive.data(forPath: "replaceRule.json") {
            rules = decodeGenericReplaceRules(from: raw)
        }

        // 4. 在线 TTS 配置（优先原生 tts_engines.json，兼容通用 httpTTS.json）
        var rawTTS: [PureReadTTSEngineConfig] = []
        if let raw = try? archive.data(forPath: "tts_engines.json"),
           let decoded = try? decoder.decode([PureReadTTSEngineConfig].self, from: raw) {
            rawTTS = decoded
        } else if let raw = try? archive.data(forPath: "httpTTS.json") {
            rawTTS = decodeGenericTTSEngines(from: raw)
        }
        let tts = sanitizeTTSEngines(rawTTS)

        // 5. 划线与批注（支持根路径及子目录 highlights.json）
        let highlights = (try? archive.data(forPath: "highlights.json"))
            .flatMap { try? decoder.decode([ReadingHighlight].self, from: $0) } ?? []

        // 6. 阅读记录（原生 reading_sessions.json 或通用 readRecord.json）
        var sessions: [PureReadReadingSession] = []
        if let raw = try? archive.data(forPath: "reading_sessions.json"),
           let decoded = try? decoder.decode([PureReadReadingSession].self, from: raw) {
            sessions = decoded
        } else if let raw = try? archive.data(forPath: "readRecord.json") {
            sessions = decodeGenericReadRecords(from: raw)
        }

        return PureReadBackupPayload(
            books: books,
            sources: sources,
            replaceRules: rules,
            ttsEngines: tts,
            highlights: highlights,
            readingSessions: sessions
        )
    }

    private static func decodeGenericBooks(from data: Data) -> [PureReadBook] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item -> PureReadBook? in
            guard let bookUrl = item["bookUrl"] as? String, !bookUrl.isEmpty,
                  let name = item["name"] as? String, !name.isEmpty else { return nil }
            let author = (item["author"] as? String) ?? ""
            let origin = (item["origin"] as? String) ?? "unknown"
            let originName = (item["originName"] as? String) ?? ""
            let tocUrl = (item["tocUrl"] as? String) ?? bookUrl
            let coverUrl = (item["customCoverUrl"] as? String) ?? (item["coverUrl"] as? String)
            let intro = (item["customIntro"] as? String) ?? (item["intro"] as? String)
            let wordCount = item["wordCount"] as? String
            let durChapterIndex = (item["durChapterIndex"] as? Int) ?? (item["currentChapterIndex"] as? Int) ?? 0
            let durChapterPos = (item["durChapterPos"] as? Int) ?? (item["currentChapterPosition"] as? Int) ?? 0
            let durChapterTitle = (item["durChapterTitle"] as? String) ?? (item["currentChapterTitle"] as? String)
            let latestChapterTitle = item["latestChapterTitle"] as? String
            let totalChapters = (item["totalChapterNum"] as? Int) ?? (item["totalChapters"] as? Int) ?? 0
            let kind: PureReadBookKind = origin == "local" ? .localTXT : .onlineNovel
            return PureReadBook(
                bookUrl: bookUrl,
                tocUrl: tocUrl,
                origin: origin,
                originName: originName,
                kind: kind,
                name: name,
                author: author,
                coverUrl: coverUrl,
                intro: intro,
                wordCount: wordCount,
                latestChapterTitle: latestChapterTitle,
                totalChapters: totalChapters,
                currentChapterIndex: durChapterIndex,
                currentChapterPosition: durChapterPos,
                currentChapterTitle: durChapterTitle
            )
        }
    }

    private static func decodeGenericReplaceRules(from data: Data) -> [PureReadReplaceRule] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let pattern = item["pattern"] as? String, !pattern.isEmpty else { return nil }
            let name = (item["name"] as? String) ?? "净化规则"
            let replacement = (item["replacement"] as? String) ?? ""
            let isEnabled = (item["isEnabled"] as? Bool) ?? true
            let scope = item["scope"] as? String
            return PureReadReplaceRule(
                name: name,
                pattern: pattern,
                replacement: replacement,
                scope: scope,
                isEnabled: isEnabled
            )
        }
    }

    private static func decodeGenericTTSEngines(from data: Data) -> [PureReadTTSEngineConfig] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.enumerated().compactMap { idx, item -> PureReadTTSEngineConfig? in
            guard let name = item["name"] as? String, !name.isEmpty,
                  let url = (item["url"] as? String) ?? (item["urlTemplate"] as? String), !url.isEmpty else { return nil }
            let id = (item["id"] as? Int64) ?? Int64(idx + 1)
            let header = (item["header"] as? String) ?? (item["headerJSON"] as? String)
            let contentType = item["contentType"] as? String
            return PureReadTTSEngineConfig(
                id: id,
                name: name,
                urlTemplate: url,
                headerJSON: header,
                contentType: contentType
            )
        }
    }

    private static func decodeGenericReadRecords(from data: Data) -> [PureReadReadingSession] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let bookName = item["bookName"] as? String, !bookName.isEmpty else { return nil }
            let readTimeMs = (item["readTime"] as? Int64) ?? Int64((item["readTime"] as? Int) ?? 0)
            let seconds = max(1, Int(readTimeMs / 1000))
            let lastReadMs = (item["lastRead"] as? Int64) ?? Int64((item["lastRead"] as? Int) ?? 0)
            let startedAt = lastReadMs > 0 ? Date(timeIntervalSince1970: TimeInterval(lastReadMs) / 1000.0) : Date()
            return PureReadReadingSession(
                bookUrl: "record://\(bookName)",
                bookTitle: bookName,
                startedAt: startedAt,
                durationSeconds: seconds,
                wordsRead: 0
            )
        }
    }
}
