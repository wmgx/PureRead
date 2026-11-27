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

    public static func importZIP(_ data: Data) throws -> PureReadBackupPayload {
        let archive = try PureReadZipArchive(data: data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let books = (try? archive.data(forPath: "books.json")).flatMap { try? decoder.decode([PureReadBook].self, from: $0) } ?? []
        let sources = (try? archive.data(forPath: "sources.json")).flatMap { try? decoder.decode([PureReadBookSource].self, from: $0) } ?? []
        let rules = (try? archive.data(forPath: "replace_rules.json")).flatMap { try? decoder.decode([PureReadReplaceRule].self, from: $0) } ?? []
        let rawTTS = (try? archive.data(forPath: "tts_engines.json")).flatMap { try? decoder.decode([PureReadTTSEngineConfig].self, from: $0) } ?? []
        let tts = sanitizeTTSEngines(rawTTS)
        let highlights = (try? archive.data(forPath: "highlights.json")).flatMap { try? decoder.decode([ReadingHighlight].self, from: $0) } ?? []
        let sessions = (try? archive.data(forPath: "reading_sessions.json")).flatMap { try? decoder.decode([PureReadReadingSession].self, from: $0) } ?? []

        return PureReadBackupPayload(
            books: books,
            sources: sources,
            replaceRules: rules,
            ttsEngines: tts,
            highlights: highlights,
            readingSessions: sessions
        )
    }
}
