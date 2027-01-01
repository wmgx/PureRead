import CryptoKit
import Foundation
import PureReadAI
import PureReadFoundation
import PureReadLibrary
import PureReadLocalBook
import PureReadModels

/// 纯阅完整备份清单。
public struct PureReadBackupManifest: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 3

    public let app: String
    public let schemaVersion: Int
    public let exportedAt: Date
    public let bookCount: Int
    public let sourceCount: Int
    public let subscriptionCount: Int
    public let highlightCount: Int
    public let bookmarkCount: Int

    public init(
        app: String = "PureRead",
        schemaVersion: Int = PureReadBackupManifest.currentSchemaVersion,
        exportedAt: Date = Date(),
        bookCount: Int,
        sourceCount: Int,
        subscriptionCount: Int = 0,
        highlightCount: Int,
        bookmarkCount: Int = 0
    ) {
        self.app = app
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.bookCount = bookCount
        self.sourceCount = sourceCount
        self.subscriptionCount = subscriptionCount
        self.highlightCount = highlightCount
        self.bookmarkCount = bookmarkCount
    }

    private enum CodingKeys: String, CodingKey {
        case app, schemaVersion, exportedAt, bookCount, sourceCount, subscriptionCount, highlightCount, bookmarkCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = (try? c.decode(String.self, forKey: .app)) ?? "PureRead"
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 2
        exportedAt = (try? c.decode(Date.self, forKey: .exportedAt)) ?? Date()
        bookCount = (try? c.decode(Int.self, forKey: .bookCount)) ?? 0
        sourceCount = (try? c.decode(Int.self, forKey: .sourceCount)) ?? 0
        subscriptionCount = (try? c.decodeIfPresent(Int.self, forKey: .subscriptionCount)) ?? 0
        highlightCount = (try? c.decode(Int.self, forKey: .highlightCount)) ?? 0
        bookmarkCount = (try? c.decodeIfPresent(Int.self, forKey: .bookmarkCount)) ?? 0
    }
}

/// 从备份包中解析出的阅读与服务偏好设置（可选，向后兼容）。
public struct PureReadRestoredSettings: Codable, Hashable, Sendable {
    public var fontSize: Double?
    public var lineSpacing: Double?
    public var paragraphSpacing: Double?
    public var horizontalPadding: Double?
    public var showHeader: Bool?
    public var showFooter: Bool?
    public var readerTheme: String?
    public var paperTexture: String?
    public var pageMode: String?
    public var volumeKeyEnabled: Bool?
    public var defaultTTSEngineID: Int64?
    public var aiBaseURL: String?
    public var aiModel: String?
    public var aiReasoningEffort: String?
    public var aiFeatureOverrides: [String: PureReadAIFeatureOverride]?

    public init(
        fontSize: Double? = nil,
        lineSpacing: Double? = nil,
        paragraphSpacing: Double? = nil,
        horizontalPadding: Double? = nil,
        showHeader: Bool? = nil,
        showFooter: Bool? = nil,
        readerTheme: String? = nil,
        paperTexture: String? = nil,
        pageMode: String? = nil,
        volumeKeyEnabled: Bool? = nil,
        defaultTTSEngineID: Int64? = nil,
        aiBaseURL: String? = nil,
        aiModel: String? = nil,
        aiReasoningEffort: String? = nil,
        aiFeatureOverrides: [String: PureReadAIFeatureOverride]? = nil
    ) {
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.paragraphSpacing = paragraphSpacing
        self.horizontalPadding = horizontalPadding
        self.showHeader = showHeader
        self.showFooter = showFooter
        self.readerTheme = readerTheme
        self.paperTexture = paperTexture
        self.pageMode = pageMode
        self.volumeKeyEnabled = volumeKeyEnabled
        self.defaultTTSEngineID = defaultTTSEngineID
        self.aiBaseURL = aiBaseURL
        self.aiModel = aiModel
        self.aiReasoningEffort = aiReasoningEffort
        self.aiFeatureOverrides = aiFeatureOverrides
    }
}

/// 纯阅完整备份快照（书架、书源、书源订阅与本地状态、净化规则、TTS 配置、划线、书签、分组、纠音规则、按日阅读统计与偏好设置）。
public struct PureReadBackupPayload: Codable, Sendable {
    public let manifest: PureReadBackupManifest
    public let books: [PureReadBook]
    public let sources: [PureReadBookSource]
    public let sourceSubscriptions: [PureReadSourceSubscription]
    public let sourceSubscriptionMemberships: [PureReadSubscriptionMembership]
    public let sourceLocalStates: [PureReadSourceLocalState]
    public let replaceRules: [PureReadReplaceRule]
    public let ttsEngines: [PureReadTTSEngineConfig]
    public let highlights: [ReadingHighlight]
    public let bookmarks: [PureReadBookmark]
    public let readingSessions: [PureReadReadingSession]
    public let restoredSettings: PureReadRestoredSettings?
    public let bookGroupsJSON: String?
    public let pronunciationRulesJSON: String?

    /// 是否在导出 ZIP 时保留书源敏感头、TTS 鉴权头与 `tts_secrets.json`（默认 `false` 自动脱敏）。
    public let includeSecrets: Bool

    /// TTS 访问密钥（导出时仅当 `includeSecrets == true` 写入 `tts_secrets.json`；导入时写入本机 Keychain）。
    public var ttsSecrets: [Int64: String]

    /// 本地书籍目录结构（`local_book_chapters.json`）与实体资源文件（`local_books/<bookToken>/<file>`），解决换机恢复后本地书沦为空壳的缺陷。
    public var localBookChapters: [PureReadChapter]
    public var localBookFiles: [String: Data]

    /// AI 伴读笔记、书籍类型与对话历史（`ai_insights/<relPath>`）。
    public var aiInsightFiles: [String: Data]

    /// 书源登录凭证与动态鉴权头快照（仅在 `includeSecrets == true` 时写入 `source_auth.json`）。
    public var sourceAuthData: Data?

    private enum CodingKeys: String, CodingKey {
        case manifest, books, sources
        case sourceSubscriptions, sourceSubscriptionMemberships, sourceLocalStates
        case replaceRules, ttsEngines, highlights, bookmarks, readingSessions
        case restoredSettings, bookGroupsJSON, pronunciationRulesJSON
    }

    public init(
        books: [PureReadBook],
        sources: [PureReadBookSource],
        sourceSubscriptions: [PureReadSourceSubscription] = [],
        sourceSubscriptionMemberships: [PureReadSubscriptionMembership] = [],
        sourceLocalStates: [PureReadSourceLocalState] = [],
        replaceRules: [PureReadReplaceRule],
        ttsEngines: [PureReadTTSEngineConfig],
        highlights: [ReadingHighlight],
        bookmarks: [PureReadBookmark] = [],
        readingSessions: [PureReadReadingSession],
        restoredSettings: PureReadRestoredSettings? = nil,
        bookGroupsJSON: String? = nil,
        pronunciationRulesJSON: String? = nil,
        ttsSecrets: [Int64: String] = [:],
        localBookChapters: [PureReadChapter] = [],
        localBookFiles: [String: Data] = [:],
        aiInsightFiles: [String: Data] = [:],
        sourceAuthData: Data? = nil,
        includeSecrets: Bool = false,
        schemaVersion: Int = PureReadBackupManifest.currentSchemaVersion,
        exportedAt: Date = Date()
    ) {
        self.manifest = PureReadBackupManifest(
            schemaVersion: schemaVersion,
            exportedAt: exportedAt,
            bookCount: books.count,
            sourceCount: sources.count,
            subscriptionCount: sourceSubscriptions.count,
            highlightCount: highlights.count,
            bookmarkCount: bookmarks.count
        )
        self.books = books
        self.sources = sources
        self.sourceSubscriptions = sourceSubscriptions
        self.sourceSubscriptionMemberships = sourceSubscriptionMemberships
        self.sourceLocalStates = sourceLocalStates
        self.replaceRules = replaceRules
        self.ttsEngines = ttsEngines
        self.highlights = highlights
        self.bookmarks = bookmarks
        self.readingSessions = readingSessions
        self.restoredSettings = restoredSettings
        self.bookGroupsJSON = bookGroupsJSON
        self.pronunciationRulesJSON = pronunciationRulesJSON
        self.ttsSecrets = ttsSecrets
        self.localBookChapters = localBookChapters
        self.localBookFiles = localBookFiles
        self.aiInsightFiles = aiInsightFiles
        self.sourceAuthData = sourceAuthData
        self.includeSecrets = includeSecrets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        manifest = try c.decode(PureReadBackupManifest.self, forKey: .manifest)
        books = try c.decode([PureReadBook].self, forKey: .books)
        sources = try c.decode([PureReadBookSource].self, forKey: .sources)
        sourceSubscriptions = (try? c.decodeIfPresent([PureReadSourceSubscription].self, forKey: .sourceSubscriptions)) ?? []
        sourceSubscriptionMemberships = (try? c.decodeIfPresent([PureReadSubscriptionMembership].self, forKey: .sourceSubscriptionMemberships)) ?? []
        sourceLocalStates = (try? c.decodeIfPresent([PureReadSourceLocalState].self, forKey: .sourceLocalStates)) ?? []
        replaceRules = try c.decode([PureReadReplaceRule].self, forKey: .replaceRules)
        ttsEngines = try c.decode([PureReadTTSEngineConfig].self, forKey: .ttsEngines)
        highlights = try c.decode([ReadingHighlight].self, forKey: .highlights)
        bookmarks = (try? c.decodeIfPresent([PureReadBookmark].self, forKey: .bookmarks)) ?? []
        readingSessions = try c.decode([PureReadReadingSession].self, forKey: .readingSessions)
        restoredSettings = try? c.decodeIfPresent(PureReadRestoredSettings.self, forKey: .restoredSettings)
        bookGroupsJSON = try? c.decodeIfPresent(String.self, forKey: .bookGroupsJSON)
        pronunciationRulesJSON = try? c.decodeIfPresent(String.self, forKey: .pronunciationRulesJSON)
        ttsSecrets = [:]
        localBookChapters = []
        localBookFiles = [:]
        aiInsightFiles = [:]
        sourceAuthData = nil
        includeSecrets = false
    }
}

/// 基于 `PureReadZipArchive` 的完整备份打包与解包器（导出自动脱敏，导入完整兼容原生与通用 JSON 备份）。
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

    public static func sanitizeBookSources(_ sources: [PureReadBookSource]) -> [PureReadBookSource] {
        sources.map { src in
            src.preparedForExport(customGroupOverride: nil, stripSensitiveHeaders: true)
        }
    }

    public static func sanitizeSourceLocalStates(_ states: [PureReadSourceLocalState]) -> [PureReadSourceLocalState] {
        states.map { state in
            var copy = state
            if let pending = copy.pendingRemoteSource {
                copy.pendingRemoteSource = pending.preparedForExport(customGroupOverride: nil, stripSensitiveHeaders: true)
            }
            return copy
        }
    }

    private struct NativeBackupSettingsEnvelope: Codable {
        var schema: String
        var restoredSettings: PureReadRestoredSettings?
        var bookGroupsJSON: String?
        var pronunciationRulesJSON: String?

        static let currentSchema = "pureread-settings-v1"
    }

    public static func exportZIP(
        payload: PureReadBackupPayload,
        includeSecrets: Bool? = nil
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let shouldIncludeSecrets = includeSecrets ?? payload.includeSecrets
        let exportedTTS = shouldIncludeSecrets ? payload.ttsEngines : sanitizeTTSEngines(payload.ttsEngines)
        let exportedSources = shouldIncludeSecrets ? payload.sources : sanitizeBookSources(payload.sources)
        var files: [(path: String, data: Data, compress: Bool)] = [
            ("manifest.json", try encoder.encode(payload.manifest), true),
            ("books.json", try encoder.encode(payload.books), true),
            ("sources.json", try encoder.encode(exportedSources), true),
            ("replace_rules.json", try encoder.encode(payload.replaceRules), true),
            ("tts_engines.json", try encoder.encode(exportedTTS), true),
            ("highlights.json", try encoder.encode(payload.highlights), true),
            ("bookmarks.json", try encoder.encode(payload.bookmarks), true),
            ("reading_sessions.json", try encoder.encode(payload.readingSessions), true)
        ]
        if !payload.sourceSubscriptions.isEmpty {
            files.append(("source_subscriptions.json", try encoder.encode(payload.sourceSubscriptions), true))
        }
        if !payload.sourceSubscriptionMemberships.isEmpty {
            files.append(("source_subscription_memberships.json", try encoder.encode(payload.sourceSubscriptionMemberships), true))
        }
        if !payload.sourceLocalStates.isEmpty {
            let exportedStates = shouldIncludeSecrets
                ? payload.sourceLocalStates
                : sanitizeSourceLocalStates(payload.sourceLocalStates)
            files.append(("source_local_states.json", try encoder.encode(exportedStates), true))
        }
        if payload.restoredSettings != nil || payload.bookGroupsJSON != nil || payload.pronunciationRulesJSON != nil {
            let envelope = NativeBackupSettingsEnvelope(
                schema: NativeBackupSettingsEnvelope.currentSchema,
                restoredSettings: payload.restoredSettings,
                bookGroupsJSON: payload.bookGroupsJSON,
                pronunciationRulesJSON: payload.pronunciationRulesJSON
            )
            files.append(("settings.json", try encoder.encode(envelope), true))
        }
        if !payload.localBookChapters.isEmpty {
            files.append(("local_book_chapters.json", try encoder.encode(payload.localBookChapters), true))
        }
        let precompressedExts: Set<String> = ["epub", "pdf", "zip", "cbz", "docx", "jpg", "jpeg", "png", "webp", "gif", "heic"]
        for relPath in payload.localBookFiles.keys.sorted() {
            guard let data = payload.localBookFiles[relPath] else { continue }
            let cleanRel = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleanRel.isEmpty, !cleanRel.contains("..") else { continue }
            let ext = (cleanRel as NSString).pathExtension.lowercased()
            files.append(("local_books/\(cleanRel)", data, !precompressedExts.contains(ext)))
        }
        for relPath in payload.aiInsightFiles.keys.sorted() {
            guard let data = payload.aiInsightFiles[relPath] else { continue }
            let cleanRel = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleanRel.isEmpty, !cleanRel.contains("..") else { continue }
            files.append(("ai_insights/\(cleanRel)", data, true))
        }
        if shouldIncludeSecrets {
            if !payload.ttsSecrets.isEmpty {
                let stringKeyed = Dictionary(uniqueKeysWithValues: payload.ttsSecrets.map { (String($0.key), $0.value) })
                files.append(("tts_secrets.json", try encoder.encode(stringKeyed), true))
            }
            if let authData = payload.sourceAuthData, !authData.isEmpty {
                files.append(("source_auth.json", authData, true))
            }
        }
        return try PureReadZipArchive.createArchive(files: files)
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
        "source_subscriptions.json",
        "source_subscription_memberships.json",
        "source_local_states.json",
        "replace_rules.json",
        "tts_engines.json",
        "tts_secrets.json",
        "highlights.json",
        "bookmarks.json",
        "reading_sessions.json",
        "settings.json",
        "ai_user_knowledge.jsonl",
        "bookshelf.json",
        "bookSource.json",
        "replaceRule.json",
        "httpTTS.json",
        "readRecord.json",
        "bookmark.json"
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

        // 0. 扩展阅读偏好设置、书架自定义分组与纠音规则（兼容原生 settings.json 与通用第三方 settings.json）
        var restoredSettings: PureReadRestoredSettings?
        var bookGroupsJSON: String?
        var pronunciationRulesJSON: String?
        if let raw = try? archive.data(forPath: "settings.json"),
           let envelope = try? decoder.decode(NativeBackupSettingsEnvelope.self, from: raw),
           envelope.schema == NativeBackupSettingsEnvelope.currentSchema {
            restoredSettings = envelope.restoredSettings
            bookGroupsJSON = envelope.bookGroupsJSON
            pronunciationRulesJSON = envelope.pronunciationRulesJSON
        } else {
            restoredSettings = decodeRestoredSettings(from: archive)
        }

        // 1. 书籍（优先原生 books.json，兼容通用 bookshelf.json）
        var books: [PureReadBook] = []
        if let raw = try? archive.data(forPath: "books.json"),
           let decoded = try? decoder.decode([PureReadBook].self, from: raw) {
            books = decoded
        } else if let raw = try? archive.data(forPath: "bookshelf.json") {
            books = decodeGenericBooks(from: raw)
        }
        let bookByName = Dictionary(
            books.map { ($0.name.trimmingCharacters(in: .whitespacesAndNewlines), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // 2. 书源（逐条容错解码，单条异常不影响其余书源恢复）
        var sources: [PureReadBookSource] = []
        if let raw = try? archive.data(forPath: "sources.json") {
            sources = decodeBookSourcesTolerantly(from: raw)
        } else if let raw = try? archive.data(forPath: "bookSource.json") {
            sources = decodeBookSourcesTolerantly(from: raw)
        }

        // 2.1 书源订阅、成员关系与本地覆盖状态（Schema v3 新增，旧版 v2 备份自动降级为空数组）
        var sourceSubscriptions: [PureReadSourceSubscription] = []
        if let raw = try? archive.data(forPath: "source_subscriptions.json"),
           let decoded = try? decoder.decode([PureReadSourceSubscription].self, from: raw) {
            sourceSubscriptions = decoded
        }
        var sourceMemberships: [PureReadSubscriptionMembership] = []
        if let raw = try? archive.data(forPath: "source_subscription_memberships.json"),
           let decoded = try? decoder.decode([PureReadSubscriptionMembership].self, from: raw) {
            sourceMemberships = decoded
        }
        var sourceLocalStates: [PureReadSourceLocalState] = []
        if let raw = try? archive.data(forPath: "source_local_states.json"),
           let decoded = try? decoder.decode([PureReadSourceLocalState].self, from: raw) {
            sourceLocalStates = decoded
        }

        // 3. 正文净化规则（保留原始/确定性唯一 ID、isRegex、分组与作用范围，避免重复导入覆盖）
        var rules: [PureReadReplaceRule] = []
        if let raw = try? archive.data(forPath: "replace_rules.json"),
           let decoded = try? decoder.decode([PureReadReplaceRule].self, from: raw) {
            rules = decoded
        } else if let raw = try? archive.data(forPath: "replaceRule.json") {
            rules = decodeGenericReplaceRules(from: raw)
        }

        // 4. 在线 TTS 配置（支持脚本地址还原、login.json / tts_secrets.json 音色与密钥提取、默认引擎同步）
        let loginInfoByTTSID = decodeTTSLoginInfo(from: archive)
        var ttsSecrets: [Int64: String] = [:]
        var ttsEngines: [PureReadTTSEngineConfig] = []
        if let raw = try? archive.data(forPath: "tts_engines.json"),
           let decoded = try? decoder.decode([PureReadTTSEngineConfig].self, from: raw) {
            ttsEngines = decoded
        } else if let raw = try? archive.data(forPath: "httpTTS.json") {
            let parsed = decodeGenericTTSEngines(
                from: raw,
                loginInfoByID: loginInfoByTTSID,
                defaultEngineID: restoredSettings?.defaultTTSEngineID
            )
            ttsEngines = sanitizeTTSEngines(parsed.engines)
            ttsSecrets = parsed.secrets
        }
        if let rawSecrets = try? archive.data(forPath: "tts_secrets.json"),
           let decodedMap = try? decoder.decode([String: String].self, from: rawSecrets) {
            for (k, v) in decodedMap {
                if let id = Int64(k), !v.isEmpty {
                    ttsSecrets[id] = v
                }
            }
        }

        // 5. 划线、笔记与书签（原生 highlights.json + 原生 bookmarks.json + 通用 bookmark.json 合并去重）
        var highlights: [ReadingHighlight] = []
        if let raw = try? archive.data(forPath: "highlights.json"),
           let decoded = try? decoder.decode([ReadingHighlight].self, from: raw) {
            highlights.append(contentsOf: decoded)
        }
        var bookmarks: [PureReadBookmark] = []
        if let raw = try? archive.data(forPath: "bookmarks.json"),
           let decoded = try? decoder.decode([PureReadBookmark].self, from: raw) {
            bookmarks = decoded
        }
        if let raw = try? archive.data(forPath: "bookmark.json") {
            let legacyBookmarks = decodeGenericBookmarks(from: raw, bookByName: bookByName)
            let existingIDs = Set(highlights.map(\.id))
            for item in legacyBookmarks where !existingIDs.contains(item.id) {
                highlights.append(item)
            }
        }

        // 6. 阅读记录（优先采用含按日 dailyReadTimes 的扩展记录文件，匹配真实 bookUrl 并使用确定性 UUID）
        var sessions: [PureReadReadingSession] = []
        if let raw = try? archive.data(forPath: "reading_sessions.json"),
           let decoded = try? decoder.decode([PureReadReadingSession].self, from: raw) {
            sessions = decoded
        } else {
            sessions = decodeGenericReadRecords(from: archive, bookByName: bookByName)
        }

        // 7. 本地书章节索引、实体文件、AI 伴读笔记与可选书源登录态
        var localBookChapters: [PureReadChapter] = []
        if let rawChapters = try? archive.data(forPath: "local_book_chapters.json"),
           let decodedChapters = try? decoder.decode([PureReadChapter].self, from: rawChapters) {
            localBookChapters = decodedChapters
        }
        var localBookFiles: [String: Data] = [:]
        var aiInsightFiles: [String: Data] = [:]
        for entry in archive.entries where !entry.isDirectory && !entry.path.contains("__MACOSX") {
            let normPath = entry.path.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !normPath.contains("..") else { continue }
            if normPath.hasPrefix("local_books/") {
                let rel = String(normPath.dropFirst("local_books/".count))
                if !rel.isEmpty, let bytes = try? archive.extract(entry) {
                    localBookFiles[rel] = bytes
                }
            } else if normPath.hasPrefix("ai_insights/") {
                let rel = String(normPath.dropFirst("ai_insights/".count))
                if !rel.isEmpty, let bytes = try? archive.extract(entry) {
                    aiInsightFiles[rel] = bytes
                }
            }
        }
        let sourceAuthData = try? archive.data(forPath: "source_auth.json")

        // 9. 读取原生 manifest.json（若存在则保留原始导出时间与 schemaVersion）
        let decodedManifest: PureReadBackupManifest? = {
            guard let raw = try? archive.data(forPath: "manifest.json") else { return nil }
            return try? decoder.decode(PureReadBackupManifest.self, from: raw)
        }()
        let resolvedSchemaVersion = decodedManifest?.schemaVersion
            ?? 1
        let resolvedExportedAt = decodedManifest?.exportedAt ?? Date()

        return PureReadBackupPayload(
            books: books,
            sources: sources,
            sourceSubscriptions: sourceSubscriptions,
            sourceSubscriptionMemberships: sourceMemberships,
            sourceLocalStates: sourceLocalStates,
            replaceRules: rules,
            ttsEngines: ttsEngines,
            highlights: highlights,
            bookmarks: bookmarks,
            readingSessions: sessions,
            restoredSettings: restoredSettings,
            bookGroupsJSON: bookGroupsJSON,
            pronunciationRulesJSON: pronunciationRulesJSON,
            ttsSecrets: ttsSecrets,
            localBookChapters: localBookChapters,
            localBookFiles: localBookFiles,
            aiInsightFiles: aiInsightFiles,
            sourceAuthData: sourceAuthData,
            schemaVersion: resolvedSchemaVersion,
            exportedAt: resolvedExportedAt
        )
    }

    // MARK: - 容错解码：书源

    private static func decodeBookSourcesTolerantly(from data: Data) -> [PureReadBookSource] {
        let decoder = JSONDecoder()
        if let fast = try? decoder.decode([PureReadBookSource].self, from: data) {
            return fast
        }
        guard let rawArray = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return []
        }
        var result: [PureReadBookSource] = []
        result.reserveCapacity(rawArray.count)
        for element in rawArray {
            guard JSONSerialization.isValidJSONObject(element),
                  let itemData = try? JSONSerialization.data(withJSONObject: element),
                  let source = try? decoder.decode(PureReadBookSource.self, from: itemData),
                  !source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            result.append(source)
        }
        return result
    }

    // MARK: - 通用书籍解码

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
            let rawCategory = (item["kind"] as? String)?
                .components(separatedBy: .newlines)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let category = (rawCategory?.isEmpty == false) ? rawCategory : nil
            let durChapterIndex = parseInt(item["durChapterIndex"]) ?? parseInt(item["currentChapterIndex"]) ?? 0
            let durChapterPos = parseInt(item["durChapterPos"]) ?? parseInt(item["currentChapterPosition"]) ?? 0
            let durChapterTitle = (item["durChapterTitle"] as? String) ?? (item["currentChapterTitle"] as? String)
            let latestChapterTitle = item["latestChapterTitle"] as? String
            let totalChapters = parseInt(item["totalChapterNum"]) ?? parseInt(item["totalChapters"]) ?? 0
            let sortOrder = parseInt(item["order"]) ?? 0
            let isPrivate = (item["isPrivate"] as? Bool) ?? false
            let unreadUpdateCount = parseInt(item["lastCheckCount"]) ?? 0

            let durChapterTimeMs = parseInt64(item["durChapterTime"]) ?? 0
            let lastReadAt: Date? = durChapterTimeMs > 0
                ? Date(timeIntervalSince1970: TimeInterval(durChapterTimeMs) / 1000.0)
                : nil
            let lastCheckTimeMs = parseInt64(item["lastCheckTime"]) ?? 0
            let latestCheckedAt: Date? = lastCheckTimeMs > 0
                ? Date(timeIntervalSince1970: TimeInterval(lastCheckTimeMs) / 1000.0)
                : nil

            let status: PureReadReadingStatus
            if totalChapters > 0 && durChapterIndex + 1 >= totalChapters {
                status = .finished
            } else if durChapterIndex > 0 || durChapterPos > 0 || lastReadAt != nil {
                status = .reading
            } else {
                status = .unread
            }

            let kind: PureReadBookKind = (origin == "local" || origin == "loc_book") ? .localTXT : .onlineNovel
            return PureReadBook(
                bookUrl: bookUrl,
                tocUrl: tocUrl,
                origin: origin,
                originName: originName,
                kind: kind,
                name: name,
                author: author,
                category: category,
                coverUrl: coverUrl,
                intro: intro,
                wordCount: wordCount,
                latestChapterTitle: latestChapterTitle,
                totalChapters: totalChapters,
                currentChapterIndex: durChapterIndex,
                currentChapterPosition: durChapterPos,
                currentChapterTitle: durChapterTitle,
                sortOrder: sortOrder,
                status: status,
                isPrivate: isPrivate,
                unreadUpdateCount: unreadUpdateCount,
                lastReadAt: lastReadAt,
                latestCheckedAt: latestCheckedAt
            )
        }
    }

    // MARK: - 通用净化规则解码（确保每条规则具备唯一稳定 ID）

    private static func decodeGenericReplaceRules(from data: Data) -> [PureReadReplaceRule] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var usedIDs: Set<Int64> = []
        return list.enumerated().compactMap { idx, item in
            guard let pattern = item["pattern"] as? String, !pattern.isEmpty else { return nil }
            let name = (item["name"] as? String) ?? "净化规则"
            let group = item["group"] as? String
            let replacement = (item["replacement"] as? String) ?? ""
            let isRegex = (item["isRegex"] as? Bool) ?? true
            let isEnabled = (item["isEnabled"] as? Bool) ?? true
            let scope = item["scope"] as? String
            let scopeTitle = (item["scopeTitle"] as? Bool) ?? false
            let scopeContent = (item["scopeContent"] as? Bool) ?? true
            let sortOrder = parseInt(item["order"]) ?? idx

            var ruleID = parseInt64(item["id"]) ?? stableInt64ID(for: "replace|\(name)|\(pattern)|\(idx)")
            while usedIDs.contains(ruleID) {
                ruleID &+= 1
            }
            usedIDs.insert(ruleID)

            return PureReadReplaceRule(
                id: ruleID,
                name: name,
                group: group,
                pattern: pattern,
                replacement: replacement,
                isRegex: isRegex,
                scope: scope,
                scopeTitle: scopeTitle,
                scopeContent: scopeContent,
                isEnabled: isEnabled,
                sortOrder: sortOrder
            )
        }
    }

    // MARK: - 通用在线 TTS + 登录凭据解码

    private static func decodeTTSLoginInfo(from archive: PureReadZipArchive) -> [Int64: [String: String]] {
        var result: [Int64: [String: String]] = [:]
        for entry in archive.entries(named: "login.json") {
            guard let raw = try? archive.extract(entry),
                  let dict = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
                continue
            }
            for (key, value) in dict {
                let lower = key.lowercased()
                guard lower.hasPrefix("httptts:") else { continue }
                let idPart = String(key.dropFirst("httpTts:".count))
                guard let engineID = Int64(idPart) else { continue }

                var parsedMap: [String: String] = [:]
                if let outer = value as? [String: Any], let inner = outer["loginInfo"] {
                    if let innerStr = inner as? String,
                       let innerData = innerStr.data(using: .utf8),
                       let innerDict = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any] {
                        for (k, v) in innerDict {
                            if let sv = v as? String { parsedMap[k] = sv }
                        }
                    } else if let innerDict = inner as? [String: Any] {
                        for (k, v) in innerDict {
                            if let sv = v as? String { parsedMap[k] = sv }
                        }
                    }
                } else if let str = value as? String,
                          let innerData = str.data(using: .utf8),
                          let innerDict = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any] {
                    for (k, v) in innerDict {
                        if let sv = v as? String { parsedMap[k] = sv }
                    }
                }
                if !parsedMap.isEmpty {
                    result[engineID] = parsedMap
                }
            }
        }
        return result
    }

    private static func decodeGenericTTSEngines(
        from data: Data,
        loginInfoByID: [Int64: [String: String]],
        defaultEngineID: Int64?
    ) -> (engines: [PureReadTTSEngineConfig], secrets: [Int64: String]) {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return ([], [:])
        }
        var secrets: [Int64: String] = [:]
        let engines: [PureReadTTSEngineConfig] = list.enumerated().compactMap { idx, item -> PureReadTTSEngineConfig? in
            guard let name = item["name"] as? String, !name.isEmpty,
                  let rawURL = (item["url"] as? String) ?? (item["urlTemplate"] as? String), !rawURL.isEmpty else {
                return nil
            }
            let id = parseInt64(item["id"]) ?? Int64(idx + 1)
            let resolvedURL = extractTTSEndpointURL(from: rawURL)
            let rawHeader = (item["header"] as? String) ?? (item["headerJSON"] as? String)
            let header = cleanNonScriptHeader(rawHeader)
            let contentType = item["contentType"] as? String

            let loginMap = loginInfoByID[id] ?? [:]
            if let key = loginMap["apiKey"] ?? loginMap["key"] ?? loginMap["token"],
               !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                secrets[id] = key.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let voiceID = nonEmpty(loginMap["voice"])
                ?? extractDefaultVoiceFromLoginUI(item["loginUi"] as? String)
                ?? extractVoiceFromScript(rawURL)

            let isDefault = (defaultEngineID != nil && id == defaultEngineID) || (defaultEngineID == nil && list.count == 1)
            return PureReadTTSEngineConfig(
                id: id,
                name: name,
                urlTemplate: resolvedURL,
                headerJSON: header,
                contentType: contentType,
                voiceID: voiceID,
                isDefault: isDefault
            )
        }
        return (engines, secrets)
    }

    private static func extractTTSEndpointURL(from raw: String) -> String {
        let unescaped = raw.replacingOccurrences(of: "\\/", with: "/")
        let trimmed = unescaped.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.lowercased().hasPrefix("@js:") && !trimmed.contains(",{") && !trimmed.contains("\n") {
            return trimmed
        }
        if let regex = try? NSRegularExpression(pattern: #"https?://[^\s"',}\]]+"#),
           let match = regex.firstMatch(in: unescaped, range: NSRange(unescaped.startIndex..., in: unescaped)),
           let range = Range(match.range, in: unescaped) {
            var url = String(unescaped[range])
            while url.hasSuffix("/") || url.hasSuffix(",") {
                url.removeLast()
            }
            return url
        }
        return trimmed
    }

    private static func cleanNonScriptHeader(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("@js:") {
            return nil
        }
        return trimmed
    }

    private static func extractDefaultVoiceFromLoginUI(_ loginUI: String?) -> String? {
        guard let loginUI, let data = loginUI.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        for field in arr {
            if (field["name"] as? String)?.lowercased() == "voice",
               let def = field["default"] as? String,
               !def.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return def.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func extractVoiceFromScript(_ raw: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"zh-[A-Z]{2}-[A-Za-z0-9]+Neural"#),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range, in: raw) else {
            return nil
        }
        return String(raw[range])
    }

    // MARK: - 通用书签解码（bookmark.json -> ReadingHighlight）

    private static func decodeGenericBookmarks(
        from data: Data,
        bookByName: [String: PureReadBook]
    ) -> [ReadingHighlight] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item -> ReadingHighlight? in
            let bookName = ((item["bookName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let quote = ((item["bookText"] as? String) ?? (item["quote"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bookName.isEmpty, !quote.isEmpty else { return nil }

            let matchedBook = bookByName[bookName]
            let bookUrl = matchedBook?.bookUrl ?? "bookmark://\(bookName)"
            let rawAuthor = (item["bookAuthor"] as? String) ?? matchedBook?.author ?? ""
            let author = rawAuthor.replacingOccurrences(of: #"^作\s*者[：:]\s*"#, with: "", options: .regularExpression)
            let chapterIndex = parseInt(item["chapterIndex"]) ?? 0
            let chapterTitle = (item["chapterName"] as? String) ?? (item["chapterTitle"] as? String) ?? "第 \(chapterIndex + 1) 章"
            let chapterPos = parseInt(item["chapterPos"]) ?? 0
            let note = (item["content"] as? String) ?? (item["note"] as? String) ?? ""
            let timeMs = parseInt64(item["time"]) ?? Int64(Date().timeIntervalSince1970 * 1000)
            let id = deterministicUUID("bookmark|\(bookUrl)|\(chapterIndex)|\(chapterPos)|\(timeMs)|\(quote.prefix(24))").uuidString

            return ReadingHighlight(
                id: id,
                bookUrl: bookUrl,
                bookName: bookName,
                bookAuthor: author,
                chapterIndex: chapterIndex,
                chapterTitle: chapterTitle,
                startOffset: chapterPos,
                length: quote.count,
                quote: quote,
                note: note,
                tags: ["书签"],
                color: .amber,
                style: .marker,
                createdAt: timeMs,
                updatedAt: timeMs
            )
        }
    }

    // MARK: - 按日阅读统计记录解码（优先使用包含 dailyReadTimes 的扩展记录）

    private static func decodeGenericReadRecords(
        from archive: PureReadZipArchive,
        bookByName: [String: PureReadBook]
    ) -> [PureReadReadingSession] {
        let recordEntries = archive.entries(named: "readRecord.json")
        guard !recordEntries.isEmpty else { return [] }

        // 合并所有 readRecord.json，按书名聚合：保留每日毫秒字典（dailyReadTimes）和总时长兜底
        struct AggregatedRecord {
            var bookName: String
            var totalMs: Int64 = 0
            var lastReadMs: Int64 = 0
            var dailyMs: [String: Int64] = [:]
        }

        var byBookName: [String: AggregatedRecord] = [:]
        for entry in recordEntries {
            guard let raw = try? archive.extract(entry),
                  let list = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] else {
                continue
            }
            for item in list {
                let name = ((item["bookName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                var rec = byBookName[name] ?? AggregatedRecord(bookName: name)
                if let rt = parseInt64(item["readTime"]), rt > rec.totalMs {
                    rec.totalMs = rt
                }
                if let lr = parseInt64(item["lastRead"]), lr > rec.lastReadMs {
                    rec.lastReadMs = lr
                }
                if let daily = item["dailyReadTimes"] as? [String: Any] {
                    for (dayKey, val) in daily {
                        if let ms = parseInt64(val), ms > 0 {
                            rec.dailyMs[dayKey] = max(rec.dailyMs[dayKey] ?? 0, ms)
                        }
                    }
                }
                byBookName[name] = rec
            }
        }

        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = .current
        dayFormatter.dateFormat = "yyyy-MM-dd"

        var sessions: [PureReadReadingSession] = []
        for (_, rec) in byBookName.sorted(by: { $0.key < $1.key }) {
            let bookUrl = bookByName[rec.bookName]?.bookUrl ?? "record://\(rec.bookName)"
            if !rec.dailyMs.isEmpty {
                for (dayKey, ms) in rec.dailyMs.sorted(by: { $0.key < $1.key }) {
                    let secs = max(1, Int(ms / 1000))
                    let baseDay = dayFormatter.date(from: dayKey) ?? Date()
                    let noonDate = baseDay.addingTimeInterval(12 * 3600)
                    let sessionID = deterministicUUID("read-day|\(bookUrl)|\(dayKey)")
                    sessions.append(
                        PureReadReadingSession(
                            id: sessionID,
                            bookUrl: bookUrl,
                            bookTitle: rec.bookName,
                            startedAt: noonDate,
                            durationSeconds: secs,
                            wordsRead: 0
                        )
                    )
                }
            } else if rec.totalMs > 0 {
                let secs = max(1, Int(rec.totalMs / 1000))
                let startedAt = rec.lastReadMs > 0
                    ? Date(timeIntervalSince1970: TimeInterval(rec.lastReadMs) / 1000.0)
                    : Date()
                let sessionID = deterministicUUID("read-total|\(bookUrl)")
                sessions.append(
                    PureReadReadingSession(
                        id: sessionID,
                        bookUrl: bookUrl,
                        bookTitle: rec.bookName,
                        startedAt: startedAt,
                        durationSeconds: secs,
                        wordsRead: 0
                    )
                )
            }
        }
        return sessions
    }

    // MARK: - 阅读偏好与服务配置解码（settings.json）

    private static func decodeRestoredSettings(from archive: PureReadZipArchive) -> PureReadRestoredSettings? {
        let entries = archive.entries(named: "settings.json")
        guard !entries.isEmpty else { return nil }

        var values: [String: Any] = [:]
        for entry in entries {
            guard let raw = try? archive.extract(entry),
                  let dict = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
                continue
            }
            for (k, v) in dict {
                values[k] = decodeSettingValue(v)
            }
        }
        guard !values.isEmpty else { return nil }

        var settings = PureReadRestoredSettings()
        if let v = parseDouble(values["textSize"]), (13...36).contains(v) {
            settings.fontSize = min(32, max(13, v))
        }
        if let v = parseDouble(values["lineSpacingExtra"]), (2...30).contains(v) {
            settings.lineSpacing = min(24, max(4, v))
        }
        if let v = parseDouble(values["paragraphSpacing"]), (2...32).contains(v) {
            settings.paragraphSpacing = min(28, max(4, v))
        }
        if let pl = parseDouble(values["paddingLeft"]), let pr = parseDouble(values["paddingRight"]) {
            let avg = ((pl + pr) / 2.0).rounded()
            settings.horizontalPadding = min(44, max(10, avg))
        }
        if let b = values["showHeaderLine"] as? Bool { settings.showHeader = b }
        if let b = values["showFooterLine"] as? Bool { settings.showFooter = b }
        if let b = values["readerVolumeKeyTurn"] as? Bool { settings.volumeKeyEnabled = b }

        if let themeStr = (values["readerTheme"] as? String)?.lowercased() {
            switch themeStr {
            case "pureblack", "oled": settings.readerTheme = "OLED 纯黑"
            case "dark", "night", "slate": settings.readerTheme = "深灰"
            case "whitepaper", "paper", "white": settings.readerTheme = "纸色"
            case "parchment", "cream", "yellow", "sepia": settings.readerTheme = "羊皮"
            case "green", "sage", "eye", "eyecare": settings.readerTheme = "护眼绿"
            default: settings.readerTheme = "跟随系统"
            }
        }
        if let paperStr = (values["readerPaper"] as? String)?.lowercased() {
            switch paperStr {
            case "xuan", "rice": settings.paperTexture = "宣纸"
            case "kraft": settings.paperTexture = "牛皮纸"
            case "parchment": settings.paperTexture = "羊皮纸"
            default: settings.paperTexture = "无"
            }
        }
        if let anim = parseInt(values["pageAnim"]) {
            switch anim {
            case 0: settings.pageMode = "覆盖"
            case 1: settings.pageMode = "平滑"
            case 2: settings.pageMode = "仿真 3D"
            case 3: settings.pageMode = "滚动"
            default: break
            }
        }
        if let rawEngine = values["appTtsEngine"] {
            settings.defaultTTSEngineID = parseInt64(rawEngine)
        }
        if let addr = nonEmpty(values["speechDialogueAIAddress"] as? String),
           addr.lowercased().hasPrefix("http") {
            settings.aiBaseURL = addr
        }
        if let model = nonEmpty(values["speechDialogueAIModel"] as? String) {
            settings.aiModel = model
        }
        if let effort = values["speechDialogueAIEffort"] as? String {
            settings.aiReasoningEffort = effort.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var featureMap: [String: PureReadAIFeatureOverride] = [:]
        for feature in PureReadAIFeatureKind.allCases {
            let m = (values["aiFeature.\(feature.rawValue).model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let eRaw = values["aiFeature.\(feature.rawValue).effort"] as? String
            let eClean = eRaw?.trimmingCharacters(in: .whitespacesAndNewlines)
            if !m.isEmpty || (eClean != nil && !eClean!.isEmpty) {
                featureMap[feature.rawValue] = PureReadAIFeatureOverride(model: m, reasoningEffort: eClean)
            }
        }
        if !featureMap.isEmpty {
            settings.aiFeatureOverrides = featureMap
        }
        return settings
    }

    private static func decodeSettingValue(_ raw: Any) -> Any {
        guard let b64 = raw as? String,
              let decodedData = Data(base64Encoded: b64),
              decodedData.starts(with: Data("bplist".utf8)),
              let plist = try? PropertyListSerialization.propertyList(from: decodedData, format: nil) else {
            return raw
        }
        if let dict = plist as? [String: Any], let inner = dict["value"] {
            return inner
        }
        return plist
    }

    // MARK: - 通用解析与确定性 ID 工具

    private static func parseInt(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let v = raw as? Int64 { return Int(v) }
        if let v = raw as? NSNumber { return v.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func parseInt64(_ raw: Any?) -> Int64? {
        if let v = raw as? Int64 { return v }
        if let v = raw as? Int { return Int64(v) }
        if let v = raw as? NSNumber { return v.int64Value }
        if let s = raw as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func parseDouble(_ raw: Any?) -> Double? {
        if let v = raw as? Double { return v }
        if let v = raw as? Float { return Double(v) }
        if let v = raw as? Int { return Double(v) }
        if let v = raw as? NSNumber { return v.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let trimmed = s?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func deterministicUUID(_ seed: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        var b = Array(digest.prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
        ))
    }

    private static func stableInt64ID(for seed: String) -> Int64 {
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        var value: UInt64 = 0
        for byte in digest.prefix(8) {
            value = (value << 8) | UInt64(byte)
        }
        return Int64(bitPattern: value & 0x7FFF_FFFF_FFFF_FFFF)
    }
}
