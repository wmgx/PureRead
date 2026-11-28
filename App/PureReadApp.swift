import Combine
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

    /// 导入任意支持的本地书籍格式（TXT / MD / EPUB / DOCX / MOBI / AZW3 / CBZ / ZIP / PDF）。
    public func importBookFile(at url: URL) throws -> (book: PureReadBook, chapters: [PureReadChapter], bodies: [String]) {
        let data = try Self.readCoordinatedData(from: url)
        let title = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        let bundle = try importBookBundle(from: data, fileName: title, fileExtension: ext)
        guard let first = bundle.first else {
            throw PureReadLocalBookError.emptyContent
        }
        return first
    }

    public func importBookBundle(
        from data: Data,
        fileName: String,
        fileExtension: String
    ) throws -> [(book: PureReadBook, chapters: [PureReadChapter], bodies: [String])] {
        let ext = fileExtension.lowercased()
        let parsedList: [PureReadParsedLocalBook]
        if ext == "zip" {
            parsedList = try PureReadMultiFormatParser.parseArchiveBundle(data: data, fallbackTitle: fileName)
        } else {
            parsedList = [try PureReadMultiFormatParser.parse(data: data, fileName: fileName, fileExtension: ext)]
        }
        return try parsedList.map { try persistParsedBook($0) }
    }

    private func persistParsedBook(_ parsed: PureReadParsedLocalBook) throws -> (book: PureReadBook, chapters: [PureReadChapter], bodies: [String]) {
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

    public nonisolated static func readCoordinatedData(from url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var coordinatorError: NSError?
        var readResult: Result<Data, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinatorError) { coordinatedURL in
            readResult = Result { try Data(contentsOf: coordinatedURL) }
        }
        if let readResult {
            return try readResult.get()
        }
        if let coordinatorError {
            // 部分第三方 File Provider 不支持协调读取时直接降级读取
            if let fallback = try? Data(contentsOf: url) {
                return fallback
            }
            throw coordinatorError
        }
        return try Data(contentsOf: url)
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
    private var cancellables: Set<AnyCancellable> = []

    @Published var books: [PureReadBook] = []
    @Published var privateBooks: [PureReadBook] = []
    @Published var bookGroups: [PureReadBookGroup] = []
    @Published var isCheckingUpdates: Bool = false
    @Published var sources: [PureReadBookSource] = []
    @Published var replaceRules: [PureReadReplaceRule] = []
    @Published var ttsEngines: [PureReadTTSEngineConfig] = []
    @Published var downloadSnapshots: [String: PureReadDownloadTaskSnapshot] = [:]
    @Published var aiJobSnapshots: [String: PureReadAIAnalysisJobSnapshot] = [:]
    @Published var aiWikiRevision: Int = 0
    @Published var isReaderPresented: Bool = false

    var defaultTTSEngine: PureReadTTSEngineConfig? {
        ttsEngines.first(where: \.isDefault)
    }
    @Published var appThemeMode: String {
        didSet { UserDefaults.standard.set(appThemeMode, forKey: "pureread.themeMode") }
    }
    @Published var useOLEDPureBlack: Bool {
        didSet { UserDefaults.standard.set(useOLEDPureBlack, forKey: ReadingTheme.oledPureBlackKey) }
    }
    @Published var statusBanner: String?

    var preferredColorScheme: ColorScheme? {
        switch appThemeMode {
        case "1": return .light
        case "2": return .dark
        default: return nil
        }
    }

    init() {
        self.appThemeMode = UserDefaults.standard.string(forKey: "pureread.themeMode") ?? "0"
        self.useOLEDPureBlack = UserDefaults.standard.bool(forKey: ReadingTheme.oledPureBlackKey)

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

        audio.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        AmbientNoisePlayer.shared.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        self.audioController.onRecordListeningSession = { [weak self] bookUrl, bookTitle, startedAt, duration in
            let shouldRecord = UserDefaults.standard.object(forKey: "pureread.recordReadingDuration") as? Bool ?? true
            guard shouldRecord, let stats = self?.statsStore else { return }
            let session = PureReadReadingSession(
                bookUrl: bookUrl,
                bookTitle: bookTitle,
                startedAt: startedAt,
                durationSeconds: duration,
                wordsRead: 0,
                isListening: true
            )
            Task { await stats.recordSession(session) }
        }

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
        async let loadedAllBooks = try? libraryStore.loadBooks(includePrivate: true)
        async let loadedSources = try? libraryStore.loadSources(enabledOnly: false)
        async let loadedRules = try? libraryStore.loadReplaceRules(enabledOnly: false)
        async let loadedTTS = ttsConfigStore.loadEngines()
        let all = (await loadedAllBooks) ?? []
        self.books = all.filter { !$0.isPrivate }
        self.privateBooks = all.filter(\.isPrivate)
        self.bookGroups = Self.loadStoredBookGroups()
        self.sources = (await loadedSources) ?? []
        self.replaceRules = (await loadedRules) ?? []
        self.ttsEngines = await loadedTTS
    }

    private static let bookGroupsStorageKey = "pureread.bookGroupsJSON"

    private static func loadStoredBookGroups() -> [PureReadBookGroup] {
        guard let raw = UserDefaults.standard.string(forKey: bookGroupsStorageKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([PureReadBookGroup].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.sortOrder < $1.sortOrder }
    }

    func saveBookGroup(_ group: PureReadBookGroup) {
        var list = bookGroups
        if let idx = list.firstIndex(where: { $0.id == group.id }) {
            list[idx] = group
        } else {
            list.append(group)
        }
        list.sort { $0.sortOrder < $1.sortOrder }
        bookGroups = list
        if let data = try? JSONEncoder().encode(list),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: Self.bookGroupsStorageKey)
        }
    }

    func deleteBookGroup(id: Int64) {
        bookGroups.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(bookGroups),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: Self.bookGroupsStorageKey)
        }
    }

    func togglePrivate(_ book: PureReadBook) async {
        var updated = book
        updated.isPrivate.toggle()
        try? await libraryStore.upsertBook(updated)
        await reloadAll()
    }

    func setBookStatus(_ book: PureReadBook, status: PureReadReadingStatus) async {
        var updated = book
        updated.status = status
        try? await libraryStore.upsertBook(updated)
        await reloadAll()
    }

    func assignBookGroup(_ book: PureReadBook, groupMask: Int64) async {
        var updated = book
        updated.groupMask = groupMask
        try? await libraryStore.upsertBook(updated)
        await reloadAll()
    }

    @discardableResult
    func checkBookUpdates(for targets: [PureReadBook]? = nil) async -> Int {
        guard !isCheckingUpdates else { return 0 }
        isCheckingUpdates = true
        defer { isCheckingUpdates = false }
        let list = (targets ?? books).filter { !$0.isLocal }
        var updatedBooksCount = 0
        for book in list {
            guard let source = sources.first(where: { $0.bookSourceUrl == book.origin }) else { continue }
            do {
                let fetched = try await sourceService.fetchChapters(book: book, source: source)
                guard !fetched.isEmpty else { continue }
                let oldCount = max(book.totalChapters, (try? await libraryStore.loadChapters(bookUrl: book.bookUrl).count) ?? 0)
                let delta = max(0, fetched.count - oldCount)
                try await libraryStore.replaceChapters(fetched, forBookUrl: book.bookUrl)
                var mutable = book
                mutable.totalChapters = fetched.count
                mutable.latestChapterTitle = fetched.last(where: { !$0.isVolume })?.title ?? fetched.last?.title
                mutable.latestCheckedAt = Date()
                if delta > 0 {
                    mutable.unreadUpdateCount += delta
                    updatedBooksCount += 1
                }
                try await libraryStore.upsertBook(mutable)
            } catch {
                PureReadDiagnostics.shared.record(.warning, category: "update", message: "更新《\(book.name)》目录失败：\(error.localizedDescription)")
            }
        }
        await reloadAll()
        return updatedBooksCount
    }

    func handleIncomingURL(_ url: URL) async {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let srcParam = components.queryItems?.first(where: { $0.name == "src" })?.value,
           !srcParam.isEmpty {
            let lowerPath = url.absoluteString.lowercased()
            if lowerPath.contains("httptts") {
                if let remoteURL = URL(string: srcParam),
                   let (data, _) = try? await URLSession.shared.data(from: remoteURL),
                   let obj = try? JSONSerialization.jsonObject(with: data) {
                    let rawList: [[String: Any]] = (obj as? [[String: Any]]) ?? ((obj as? [String: Any]).map { [$0] } ?? [])
                    let engines: [PureReadTTSEngineConfig] = rawList.enumerated().compactMap { idx, item in
                        guard let name = item["name"] as? String, !name.isEmpty,
                              let rawURL = (item["url"] as? String) ?? (item["urlTemplate"] as? String), !rawURL.isEmpty else {
                            return nil
                        }
                        let id = (item["id"] as? Int64) ?? Int64(Date().timeIntervalSince1970 * 1000) + Int64(idx)
                        return PureReadTTSEngineConfig(
                            id: id,
                            name: name,
                            urlTemplate: PureReadHttpTTSService.normalizeEndpoint(rawURL),
                            headerJSON: (item["header"] as? String) ?? (item["headerJSON"] as? String),
                            contentType: item["contentType"] as? String
                        )
                    }
                    for engine in engines {
                        try? await ttsConfigStore.saveEngine(engine, setAsDefault: ttsEngines.isEmpty)
                    }
                    await reloadAll()
                    Toast.show("已通过链接导入 \(engines.count) 个在线朗读引擎")
                    return
                }
            } else if lowerPath.contains("booksource") {
                if let remoteURL = URL(string: srcParam),
                   let (data, _) = try? await URLSession.shared.data(from: remoteURL),
                   let count = try? await importSourcesJSON(PureReadTextDecoder.decode(data: data)) {
                    Toast.show("已通过链接导入 \(count) 条书源")
                    return
                }
            }
        }
        await importLocalFile(at: url)
    }

    func saveTTSEngine(_ engine: PureReadTTSEngineConfig, apiKey: String, setAsDefault: Bool) async {
        try? await ttsConfigStore.saveEngine(engine, setAsDefault: setAsDefault)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            try? await ttsConfigStore.saveAPIKey(trimmedKey, forEngineId: engine.id)
        }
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

    func clearFinishedDownloads() {
        downloadSnapshots = downloadSnapshots.filter { _, snap in
            snap.state == .running || snap.state == .paused
        }
    }

    func buildBackupPayload() async -> PureReadBackupPayload {
        let includeLocal = UserDefaults.standard.object(forKey: "pureread.backupIncludeLocalBooks") as? Bool ?? true
        let includeSecrets = UserDefaults.standard.bool(forKey: "pureread.backupIncludeSecrets")
        let allBooks = books + privateBooks
        let exportedBooks = includeLocal ? allBooks : allBooks.filter { !$0.isLocal }
        let highlights = (try? await highlightStore.allHighlights()) ?? []
        let sessions = await statsStore.loadSessions()
        var wikis: [PureReadBookWiki] = []
        for b in exportedBooks {
            let w = await aiService.loadWiki(bookUrl: b.bookUrl)
            if !w.characters.isEmpty || !w.digests.isEmpty || !w.overallRecap.isEmpty {
                wikis.append(w)
            }
        }
        var secrets: [Int64: String] = [:]
        if includeSecrets {
            for eng in ttsEngines {
                if let key = await ttsConfigStore.loadAPIKey(forEngineId: eng.id), !key.isEmpty {
                    secrets[eng.id] = key
                }
            }
        }
        return PureReadBackupPayload(
            books: exportedBooks,
            sources: sources,
            replaceRules: replaceRules,
            ttsEngines: ttsEngines,
            highlights: highlights,
            readingSessions: sessions,
            bookWikis: wikis,
            ttsSecrets: secrets
        )
    }

    @discardableResult
    func restoreBackupPayload(_ payload: PureReadBackupPayload) async -> String {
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
            if let secret = payload.ttsSecrets[engine.id], !secret.isEmpty {
                try? await ttsConfigStore.saveAPIKey(secret, forEngineId: engine.id)
            }
        }
        for hl in payload.highlights {
            try? await highlightStore.upsert(hl)
        }
        if !payload.readingSessions.isEmpty {
            await statsStore.mergeImportedSessions(payload.readingSessions)
        }
        for wiki in payload.bookWikis {
            await aiService.saveWiki(wiki)
        }
        if !payload.bookWikis.isEmpty {
            aiWikiRevision += 1
        }
        if let s = payload.restoredSettings {
            let defaults = UserDefaults.standard
            if let v = s.fontSize { defaults.set(v, forKey: "pureread.fontSize") }
            if let v = s.lineSpacing { defaults.set(v, forKey: "pureread.lineSpacing") }
            if let v = s.paragraphSpacing { defaults.set(v, forKey: "pureread.paragraphSpacing") }
            if let v = s.horizontalPadding { defaults.set(v, forKey: "pureread.horizontalPadding") }
            if let v = s.showHeader { defaults.set(v, forKey: "pureread.showHeader") }
            if let v = s.showFooter { defaults.set(v, forKey: "pureread.showFooter") }
            if let v = s.readerTheme { defaults.set(v, forKey: "pureread.theme") }
            if let v = s.paperTexture { defaults.set(v, forKey: "pureread.paperTexture") }
            if let v = s.pageMode { defaults.set(v, forKey: "pureread.pageMode") }
            if let v = s.volumeKeyEnabled { defaults.set(v, forKey: ReaderVolumeKeyController.enabledStorageKey) }

            if s.aiBaseURL != nil || s.aiModel != nil || s.aiReasoningEffort != nil || s.aiFeatureOverrides != nil {
                var aiCfg = await aiService.loadConfig()
                if let url = s.aiBaseURL { aiCfg.baseURL = url }
                if let model = s.aiModel { aiCfg.model = model }
                if let effort = s.aiReasoningEffort { aiCfg.reasoningEffort = effort }
                if let overrides = s.aiFeatureOverrides {
                    for (k, v) in overrides { aiCfg.featureOverrides[k] = v }
                }
                try? await aiService.saveConfig(aiCfg)
            }
        }
        await reloadAll()

        var parts: [String] = []
        if !payload.books.isEmpty { parts.append("\(payload.books.count) 本书") }
        if !payload.sources.isEmpty { parts.append("\(payload.sources.count) 条书源") }
        if !payload.replaceRules.isEmpty { parts.append("\(payload.replaceRules.count) 条净化规则") }
        if !payload.highlights.isEmpty { parts.append("\(payload.highlights.count) 条书签/划线") }
        if !payload.ttsEngines.isEmpty { parts.append("\(payload.ttsEngines.count) 个朗读服务") }
        if !payload.readingSessions.isEmpty { parts.append("\(payload.readingSessions.count) 条按日阅读记录") }
        let charCount = payload.bookWikis.reduce(0) { $0 + $1.characters.count }
        if charCount > 0 { parts.append("\(charCount) 个人物档案") }
        return parts.isEmpty ? "已恢复备份数据" : "已恢复 " + parts.joined(separator: "、")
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
            let data = try PureReadLocalBookStore.readCoordinatedData(from: url)
            let ext = url.pathExtension.lowercased()
            let title = url.deletingPathExtension().lastPathComponent
            let isPKZip = data.count >= 4
                && data[data.startIndex] == 0x50
                && data[data.startIndex + 1] == 0x4B
                && (data[data.startIndex + 2] == 0x03 || data[data.startIndex + 2] == 0x05)

            // 1. 单独导入 .json 书源
            if ext == "json" {
                let rawJSON = PureReadTextDecoder.decode(data: data)
                let count = try await importSourcesJSON(rawJSON)
                statusBanner = "已导入 \(count) 条书源"
                Toast.show("已导入 \(count) 条书源")
                return
            }

            // 2. 智能识别 .zip：备份归档 -> 书源归档 -> 电子书/漫画压缩包（支持多本）
            if ext == "zip" || (ext.isEmpty && isPKZip) {
                if PureReadBackupArchiver.isBackupArchive(data) {
                    let payload = try PureReadBackupArchiver.importZIP(data)
                    let summary = await restoreBackupPayload(payload)
                    PureReadDiagnostics.shared.record(.info, category: "import", message: summary)
                    statusBanner = summary
                    Toast.show(summary)
                    return
                }

                // 若 ZIP 中仅包含 JSON 书源（如打包分享的书源合集）
                if let archive = try? PureReadZipArchive(data: data) {
                    let jsonEntries = archive.entries.filter {
                        !$0.isDirectory && !$0.path.contains("__MACOSX") && ($0.path as NSString).pathExtension.lowercased() == "json"
                    }
                    let hasBooks = archive.entries.contains {
                        let e = ($0.path as NSString).pathExtension.lowercased()
                        return PureReadMultiFormatParser.supportedExtensions.contains(e)
                    }
                    if !jsonEntries.isEmpty && !hasBooks {
                        var totalSources = 0
                        for entry in jsonEntries {
                            if let jsonData = try? archive.extract(entry),
                               let count = try? await importSourcesJSON(PureReadTextDecoder.decode(data: jsonData)) {
                                totalSources += count
                            }
                        }
                        if totalSources > 0 {
                            statusBanner = "已从 ZIP 导入 \(totalSources) 条书源"
                            Toast.show("已从 ZIP 导入 \(totalSources) 条书源")
                            return
                        }
                    }
                }
            }

            // 3. 本地书籍 / 压缩包内多本书籍导入
            let importedList = try await localBookStore.importBookBundle(
                from: data,
                fileName: title.isEmpty ? "未命名书籍" : title,
                fileExtension: ext.isEmpty && isPKZip ? "zip" : ext
            )
            for imported in importedList {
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
            }
            try await libraryStore.fts.flushPendingIndexes()
            await reloadAll()

            if importedList.count == 1, let only = importedList.first {
                let msg = "已导入《\(only.book.name)》（\(only.chapters.count) 章）"
                PureReadDiagnostics.shared.record(.info, category: "import", message: msg)
                statusBanner = msg
                Toast.show(msg)
            } else {
                let msg = "已从压缩包导入 \(importedList.count) 本书籍"
                PureReadDiagnostics.shared.record(.info, category: "import", message: msg)
                statusBanner = msg
                Toast.show(msg)
            }
        } catch {
            PureReadDiagnostics.shared.record(.error, category: "import", message: error.localizedDescription)
            statusBanner = "导入失败：\(error.localizedDescription)"
            Toast.show("导入失败：\(error.localizedDescription)", kind: .warning)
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
                .preferredColorScheme(container.preferredColorScheme)
                .onOpenURL { url in
                    Task { await container.handleIncomingURL(url) }
                }
        }
    }
}
