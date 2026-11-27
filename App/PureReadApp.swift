import Foundation
import SwiftUI
import PureReadFoundation
import PureReadStorage
import PureReadNetwork
import PureReadSearch
import PureReadModels
import PureReadLibrary
import PureReadRuleEngine
import PureReadLocalBook
import PureReadTTS
import PureReadAI
import PureReadSync

/// 本地书籍章节持久化目录与全格式导入器（TXT / MD / EPUB / PDF / CBZ 漫画 / MOBI / DOCX）。
public actor PureReadLocalBookStore {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        let root = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PureRead/Books", isDirectory: true)
        self.baseDirectory = root
    }

    public func bookDirectory(for bookUrl: String) -> URL {
        let safeBook = PureReadFTSTokenizer.bookScopeToken(for: bookUrl)
        return baseDirectory.appendingPathComponent(safeBook, isDirectory: true)
    }

    public func chapterContentURL(bookKey: String, chapterIndex: Int) -> URL {
        bookDirectory(for: bookKey).appendingPathComponent("chapter-\(chapterIndex).txt")
    }

    public func binaryFileURL(bookUrl: String, ext: String) -> URL {
        bookDirectory(for: bookUrl).appendingPathComponent("source.\(ext)")
    }

    public func comicPageURLs(bookUrl: String) -> [URL] {
        let dir = bookDirectory(for: bookUrl).appendingPathComponent("comic", isDirectory: true)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    public func saveChapterContent(_ text: String, bookUrl: String, chapterIndex: Int) throws {
        let fileURL = chapterContentURL(bookKey: bookUrl, chapterIndex: chapterIndex)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: fileURL, options: .atomic)
    }

    public func loadChapterContent(bookUrl: String, chapterIndex: Int) -> String? {
        let fileURL = chapterContentURL(bookKey: bookUrl, chapterIndex: chapterIndex)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public func deleteBookContent(bookUrl: String) {
        try? FileManager.default.removeItem(at: bookDirectory(for: bookUrl))
    }

    /// 导入任意支持的本地书籍格式（TXT / MD / EPUB / DOCX / MOBI / AZW3 / CBZ / PDF）。
    public func importBookFile(at url: URL) throws -> (book: PureReadBook, chapters: [PureReadChapter], bodies: [String]) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let parsed = try PureReadMultiFormatParser.parse(fileURL: url)
        let dir = bookDirectory(for: parsed.book.bookUrl)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if let binData = parsed.sourceFileData {
            let binURL = binaryFileURL(bookUrl: parsed.book.bookUrl, ext: parsed.sourceFileExtension)
            try binData.write(to: binURL, options: .atomic)
        }

        if !parsed.comicPages.isEmpty {
            let comicDir = dir.appendingPathComponent("comic", isDirectory: true)
            try FileManager.default.createDirectory(at: comicDir, withIntermediateDirectories: true)
            for page in parsed.comicPages {
                try page.data.write(to: comicDir.appendingPathComponent(page.name), options: .atomic)
            }
        }

        for (index, body) in parsed.chapterBodies.enumerated() {
            try saveChapterContent(body, bookUrl: parsed.book.bookUrl, chapterIndex: index)
        }
        return (parsed.book, parsed.chapters, parsed.chapterBodies)
    }
}

/// PureRead 全局应用容器：组装全部自研底层栈并向 SwiftUI 视图树注入状态。
@MainActor
final class PureReadAppContainer: ObservableObject {
    let libraryStore: PureReadLibraryStore
    let networkStack: PureReadNetworkStack
    let telemetryStore: PureReadTelemetryStore
    let scheduler: PureReadAdaptiveSearchScheduler
    let ruleEngine: PureReadRuleEngine
    let sourceService: PureReadBookSourceService
    let localBookStore: PureReadLocalBookStore
    let chapterCacheStore: PureReadChapterCacheStore
    let downloadManager: PureReadDownloadManager
    let highlightStore: PureReadHighlightStore
    let ttsConfigStore: PureReadTTSConfigStore
    let aiService: PureReadAIService
    let aiJobManager: PureReadAIJobManager
    let webSearchService: PureReadWebSearchService
    let statsStore: PureReadReadingStatsStore
    let syncCoordinator: PureReadSyncCoordinator
    var audioController: PureReadAudioPlaybackController

    @Published var books: [PureReadBook] = []
    @Published var sources: [PureReadBookSource] = []
    @Published var replaceRules: [PureReadReplaceRule] = []
    @Published var ttsEngines: [PureReadTTSEngineConfig] = []
    @Published var downloadSnapshots: [String: PureReadDownloadTaskSnapshot] = [:]
    @Published var aiJobSnapshots: [String: PureReadAIAnalysisJobSnapshot] = [:]
    @Published var aiWikiRevision: Int = 0

    var defaultTTSEngine: PureReadTTSEngineConfig? {
        ttsEngines.first(where: \.isDefault) ?? ttsEngines.first
    }
    @Published var useOLEDPureBlack: Bool {
        didSet { UserDefaults.standard.set(useOLEDPureBlack, forKey: "pureread.oledPureBlack") }
    }
    @Published var statusBanner: String?

    init() {
        self.useOLEDPureBlack = UserDefaults.standard.bool(forKey: "pureread.oledPureBlack")

        let store: PureReadLibraryStore
        do {
            store = try PureReadLibraryStore()
        } catch {
            let fallbackURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("PureReadFallback/pureread.sqlite3")
            store = try! PureReadLibraryStore(url: fallbackURL, readerCount: 2)
        }
        store.registerAsDefault()

        let network = PureReadNetworkStack(cookieStore: store.kv)
        network.registerAsDefault()

        let telemetry = PureReadTelemetryStore(backingStore: store.kv)
        let scheduler = PureReadAdaptiveSearchScheduler(telemetryStore: telemetry)
        let ruleEngine = PureReadRuleEngine()
        let sourceService = PureReadBookSourceService(
            transport: network.pipeline,
            ruleEngine: ruleEngine,
            scheduler: scheduler
        )
        let chapterCache = PureReadChapterCacheStore.defaultStore(kvStore: store.kv)
        let downloads = PureReadDownloadManager(cacheStore: chapterCache)
        let highlights = PureReadHighlightStore(kvStore: store.kv)
        let ttsStore = PureReadTTSConfigStore(kvStore: store.kv)
        let ai = PureReadAIService(kvStore: store.kv)
        let aiJobs = PureReadAIJobManager(aiService: ai)
        let webSearch = PureReadWebSearchService()
        let stats = PureReadReadingStatsStore(kvStore: store.kv)
        let sync = PureReadSyncCoordinator(kvStore: store.kv)
        let audio = PureReadAudioPlaybackController()

        self.libraryStore = store
        self.networkStack = network
        self.telemetryStore = telemetry
        self.scheduler = scheduler
        self.ruleEngine = ruleEngine
        self.sourceService = sourceService
        self.localBookStore = PureReadLocalBookStore()
        self.chapterCacheStore = chapterCache
        self.downloadManager = downloads
        self.highlightStore = highlights
        self.ttsConfigStore = ttsStore
        self.aiService = ai
        self.aiJobManager = aiJobs
        self.webSearchService = webSearch
        self.statsStore = stats
        self.syncCoordinator = sync
        self.audioController = audio

        Task { [weak self] in
            guard let self else { return }
            await downloads.addListener { [weak self] snapshot in
                Task { @MainActor in
                    self?.downloadSnapshots[snapshot.bookUrl] = snapshot
                }
            }
            await aiJobs.addSnapshotListener { [weak self] snapshot in
                Task { @MainActor in
                    self?.aiJobSnapshots[snapshot.bookUrl] = snapshot
                }
            }
            await aiJobs.addWikiListener { [weak self] _ in
                Task { @MainActor in
                    self?.aiWikiRevision &+= 1
                }
            }
            await self.reloadAll()
        }
    }

    func reloadAll() async {
        async let loadedBooks = try? libraryStore.loadBooks(includePrivate: false)
        async let loadedSources = try? libraryStore.loadSources(enabledOnly: false)
        async let loadedRules = try? libraryStore.loadReplaceRules(enabledOnly: false)
        async let loadedTTS = ttsConfigStore.loadEngines()
        self.books = (await loadedBooks) ?? []
        self.sources = (await loadedSources) ?? []
        self.replaceRules = (await loadedRules) ?? []
        self.ttsEngines = await loadedTTS
    }

    func saveTTSEngine(_ engine: PureReadTTSEngineConfig, apiKey: String, setAsDefault: Bool) async {
        try? await ttsConfigStore.saveEngine(engine, setAsDefault: setAsDefault)
        try? await ttsConfigStore.saveAPIKey(apiKey, forEngineId: engine.id)
        await reloadAll()
    }

    func deleteTTSEngine(_ engine: PureReadTTSEngineConfig) async {
        try? await ttsConfigStore.deleteEngine(id: engine.id)
        await reloadAll()
    }

    func loadCachedOrLocalChapterBody(book: PureReadBook, chapterIndex: Int) async -> String? {
        if let cached = await chapterCacheStore.readChapter(bookUrl: book.bookUrl, chapterIndex: chapterIndex) {
            return cached
        }
        if book.isLocal {
            return await localBookStore.loadChapterContent(bookUrl: book.bookUrl, chapterIndex: chapterIndex)
        }
        return nil
    }

    func startBackgroundBookAnalysis(
        book: PureReadBook,
        chapters: [PureReadChapter],
        targetIndices: [Int]
    ) async {
        let matchingSource = sources.first(where: { $0.bookSourceUrl == book.origin })
        let cache = chapterCacheStore
        let localStore = localBookStore
        let service = sourceService
        let chapterMap = Dictionary(uniqueKeysWithValues: chapters.map { ($0.index, $0) })

        _ = await aiJobManager.startOrResumeAnalysis(
            bookUrl: book.bookUrl,
            bookTitle: book.name,
            chapterIndices: targetIndices
        ) { idx in
            guard let chapter = chapterMap[idx] else { return nil }
            if let cached = await cache.readChapter(bookUrl: book.bookUrl, chapterIndex: idx) {
                return (chapter.title, cached)
            }
            if book.isLocal, let local = await localStore.loadChapterContent(bookUrl: book.bookUrl, chapterIndex: idx) {
                return (chapter.title, local)
            }
            if let source = matchingSource,
               let fetched = try? await service.fetchChapterContent(chapter: chapter, book: book, source: source),
               !fetched.isEmpty {
                try? await cache.saveTemporaryCache(bookUrl: book.bookUrl, chapterIndex: idx, content: fetched)
                return (chapter.title, fetched)
            }
            return nil
        }
    }

    func buildBackupPayload() async -> PureReadBackupPayload {
        let highlights = (try? await highlightStore.allHighlights()) ?? []
        let sessions = await statsStore.loadSessions()
        return PureReadBackupPayload(
            books: books,
            sources: sources,
            replaceRules: replaceRules,
            ttsEngines: ttsEngines,
            highlights: highlights,
            readingSessions: sessions
        )
    }

    func restoreBackupPayload(_ payload: PureReadBackupPayload) async {
        for book in payload.books {
            try? await libraryStore.upsertBook(book)
        }
        if !payload.sources.isEmpty {
            try? await libraryStore.upsertSources(payload.sources)
        }
        if !payload.replaceRules.isEmpty {
            try? await libraryStore.upsertReplaceRules(payload.replaceRules)
        }
        for engine in payload.ttsEngines {
            try? await ttsConfigStore.saveEngine(engine, setAsDefault: engine.isDefault)
        }
        for hl in payload.highlights {
            try? await highlightStore.upsert(hl)
        }
        for session in payload.readingSessions {
            await statsStore.recordSession(session)
        }
        await reloadAll()
    }

    func upsertBook(_ book: PureReadBook) async {
        do {
            try await libraryStore.upsertBook(book)
            await reloadAll()
        } catch {
            statusBanner = "保存书籍失败：\(error.localizedDescription)"
        }
    }

    func deleteBook(_ book: PureReadBook) async {
        do {
            try await libraryStore.deleteBook(bookUrl: book.bookUrl)
            await localBookStore.deleteBookContent(bookUrl: book.bookUrl)
            await reloadAll()
        } catch {
            statusBanner = "删除书籍失败：\(error.localizedDescription)"
        }
    }

    func togglePin(_ book: PureReadBook) async {
        var copy = book
        copy.isPinned.toggle()
        await upsertBook(copy)
    }

    func importLocalFile(at url: URL) async {
        do {
            let imported = try await localBookStore.importBookFile(at: url)
            try await libraryStore.upsertBook(imported.book)
            try await libraryStore.replaceChapters(imported.chapters, forBookUrl: imported.book.bookUrl)
            for (chapter, body) in zip(imported.chapters, imported.bodies) {
                try await libraryStore.fts.indexChapterContent(
                    bookUrl: imported.book.bookUrl,
                    chapterUrl: chapter.url,
                    chapterIndex: chapter.index,
                    title: chapter.title,
                    content: body
                )
            }
            try await libraryStore.fts.flushPendingIndexes()
            await reloadAll()
            PureReadDiagnostics.shared.record(.info, category: "import", message: "导入本地书籍《\(imported.book.name)》共 \(imported.chapters.count) 章")
            statusBanner = "已导入《\(imported.book.name)》（\(imported.chapters.count) 章）"
        } catch {
            PureReadDiagnostics.shared.record(.error, category: "import", message: error.localizedDescription)
            statusBanner = "导入失败：\(error.localizedDescription)"
        }
    }

    func importSourcesJSON(_ rawJSON: String) async throws -> Int {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            throw PureReadRuleError.invalidJSON("输入内容为空")
        }
        let decoder = JSONDecoder()
        let decoded: [PureReadBookSource]
        if trimmed.hasPrefix("[") {
            decoded = try decoder.decode([PureReadBookSource].self, from: data)
        } else {
            decoded = [try decoder.decode(PureReadBookSource.self, from: data)]
        }
        try await libraryStore.upsertSources(decoded)
        await reloadAll()
        PureReadDiagnostics.shared.record(.info, category: "sources", message: "导入书源 \(decoded.count) 条")
        return decoded.count
    }

    func toggleSourceEnabled(_ source: PureReadBookSource) async {
        var updated = source
        updated.enabled.toggle()
        try? await libraryStore.upsertSources([updated])
        await reloadAll()
    }

    func deleteSource(_ source: PureReadBookSource) async {
        _ = try? await libraryStore.pool.write { conn in
            try conn.run("DELETE FROM pr_book_sources WHERE source_url = ?", bindings: [.text(source.bookSourceUrl)])
        }
        await reloadAll()
    }

    func saveReplaceRule(_ rule: PureReadReplaceRule) async {
        try? await libraryStore.upsertReplaceRules([rule])
        await reloadAll()
    }

    func deleteReplaceRule(_ rule: PureReadReplaceRule) async {
        _ = try? await libraryStore.pool.write { conn in
            try conn.run("DELETE FROM pr_replace_rules WHERE id = ?", bindings: [.int64(rule.id)])
        }
        await reloadAll()
    }

    /// 离线下载（保留书籍在书架中，切换页面不取消后台任务）。
    func startBookDownload(
        book: PureReadBook,
        chapters: [PureReadChapter],
        scope: PureReadDownloadScope
    ) async {
        // 确保下载时书籍留在书架
        if !books.contains(where: { $0.bookUrl == book.bookUrl }) {
            await upsertBook(book)
        }
        let matchingSource = sources.first(where: { $0.bookSourceUrl == book.origin })
        let localStore = localBookStore
        let service = sourceService
        _ = await downloadManager.startDownload(
            bookUrl: book.bookUrl,
            bookTitle: book.name,
            chapters: chapters,
            scope: scope
        ) { chapter in
            if book.isLocal {
                if let local = await localStore.loadChapterContent(bookUrl: book.bookUrl, chapterIndex: chapter.index) {
                    return local
                }
                throw NSError(domain: "PureReadLocal", code: 404, userInfo: [NSLocalizedDescriptionKey: "本地章节内容缺失"])
            }
            guard let source = matchingSource else {
                throw NSError(domain: "PureReadSource", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到对应书源"])
            }
            return try await service.fetchChapterContent(chapter: chapter, book: book, source: source)
        }
    }
}

@main
struct PureReadApp: App {
    @StateObject private var container = PureReadAppContainer()

    var body: some Scene {
        WindowGroup {
            PureReadRootView()
                .environmentObject(container)
        }
    }
}
