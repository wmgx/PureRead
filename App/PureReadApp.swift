#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif
import Combine
import Foundation
import Network
import SwiftUI
import UIKit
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

public enum PureReadBookExportFormat: String, CaseIterable, Identifiable, Sendable {
    case epub = "EPUB"
    case txt = "TXT"

    public var id: String { rawValue }
    public var fileExtension: String { rawValue.lowercased() }
}

public struct PureReadBookExportResult: Sendable {
    public let url: URL
    public let exportedChapters: Int
    public let totalChapters: Int

    public var isPartial: Bool {
        totalChapters > 0 && exportedChapters < totalChapters
    }
}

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

        if !parsed.extractedImages.isEmpty {
            let imgDir = dir.appendingPathComponent("images", isDirectory: true)
            try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
            for (name, imgData) in parsed.extractedImages {
                let safeName = (name as NSString).lastPathComponent
                guard !safeName.isEmpty else { continue }
                try imgData.write(to: imgDir.appendingPathComponent(safeName), options: .atomic)
            }
        }

        if !parsed.chapterExtras.isEmpty,
           let extrasData = try? JSONEncoder().encode(parsed.chapterExtras) {
            try extrasData.write(to: dir.appendingPathComponent("epub-extras.json"), options: .atomic)
        }

        for (index, body) in parsed.chapterBodies.enumerated() {
            try saveChapterContent(body, bookUrl: parsed.book.bookUrl, chapterIndex: index)
        }
        return (parsed.book, parsed.chapters, parsed.chapterBodies)
    }

    public func loadChapterExtras(bookUrl: String) -> [Int: PureReadEPUBChapterExtras] {
        let url = bookDirectory(for: bookUrl).appendingPathComponent("epub-extras.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([Int: PureReadEPUBChapterExtras].self, from: data) else {
            return [:]
        }
        return decoded
    }

    public func bookImageURL(bookUrl: String, filename: String) -> URL {
        let safeName = (filename as NSString).lastPathComponent
        return bookDirectory(for: bookUrl)
            .appendingPathComponent("images", isDirectory: true)
            .appendingPathComponent(safeName)
    }

    public func loadBookImageData(bookUrl: String, filename: String) -> Data? {
        try? Data(contentsOf: bookImageURL(bookUrl: bookUrl, filename: filename))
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
    let subscriptionService: PureReadSourceSubscriptionService
    let sourceManager: PureReadSourceManager
    let localBookStore: PureReadLocalBookStore
    let chapterCacheStore: PureReadChapterCacheStore
    let downloadManager: PureReadDownloadManager
    let highlightStore: PureReadHighlightStore
    let ttsConfigStore: PureReadTTSConfigStore
    let aiService: PureReadAIService
    /// 进度锚定的伴读引擎（续读回顾 / 问答 / 人物速查 / 章节预处理）。
    let companionEngine: PureReadCompanionEngine
    let statsStore: PureReadReadingStatsStore
    let syncCoordinator: PureReadSyncCoordinator
    var audioController: PureReadAudioPlaybackController
    private var cancellables: Set<AnyCancellable> = []


    @Published var books: [PureReadBook] = []
    @Published var privateBooks: [PureReadBook] = []
    @Published var bookGroups: [PureReadBookGroup] = []
    @Published var isCheckingUpdates: Bool = false
    @Published var updateCheckProgress: (done: Int, total: Int) = (0, 0)
    @Published var sources: [PureReadBookSource] = []
    @Published var sourceHealthReports: [String: PureReadSourceHealthReport] = [:]
    @Published var replaceRules: [PureReadReplaceRule] = []
    @Published var ttsEngines: [PureReadTTSEngineConfig] = []
    @Published var downloadSnapshots: [String: PureReadDownloadTaskSnapshot] = [:]
    @Published var isReaderPresented: Bool = false
    /// 默认先按非 Wi-Fi 初始化，等待 NWPathMonitor 实测回报，避免冷启动蜂窝流量偷跑。
    @Published var isOnWiFi: Bool = false

    @Published var searchConcurrency: Int {
        didSet {
            let clamped = max(2, min(32, searchConcurrency))
            if clamped != searchConcurrency {
                searchConcurrency = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: "pureread.searchConcurrency")
        }
    }
    @Published var downloadConcurrency: Int {
        didSet {
            let clamped = max(1, min(12, downloadConcurrency))
            if clamped != downloadConcurrency {
                downloadConcurrency = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: "pureread.downloadConcurrency")
            let mgr = downloadManager
            Task { await mgr.setDefaultConcurrency(clamped) }
        }
    }
    @Published var downloadAutoHeal: Bool {
        didSet { UserDefaults.standard.set(downloadAutoHeal, forKey: "pureread.downloadAutoHeal") }
    }
    @Published var autoPrefetchUpdatesOnWiFi: Bool {
        didSet { UserDefaults.standard.set(autoPrefetchUpdatesOnWiFi, forKey: "pureread.autoPrefetchUpdatesOnWiFi") }
    }

    private var downloadBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var autoHealedBookUrls: Set<String> = []
    private var lastDownloadSnapshotPublishAt: [String: Date] = [:]
    private var reloadAllGeneration: UInt64 = 0
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "top.wmgx.purereader.network-path")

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
        try? PureReadLocalUsage.shared.prune()
        PureReadCrashReporter.shared.start()
        self.appThemeMode = UserDefaults.standard.string(forKey: "pureread.themeMode") ?? "0"
        self.useOLEDPureBlack = UserDefaults.standard.bool(forKey: ReadingTheme.oledPureBlackKey)
        let storedSearchConc = UserDefaults.standard.integer(forKey: "pureread.searchConcurrency")
        self.searchConcurrency = storedSearchConc > 0 ? max(2, min(32, storedSearchConc)) : 8
        let storedDownConc = UserDefaults.standard.integer(forKey: "pureread.downloadConcurrency")
        self.downloadConcurrency = storedDownConc > 0 ? max(1, min(12, storedDownConc)) : 4
        if UserDefaults.standard.object(forKey: "pureread.downloadAutoHeal") == nil {
            self.downloadAutoHeal = true
        } else {
            self.downloadAutoHeal = UserDefaults.standard.bool(forKey: "pureread.downloadAutoHeal")
        }
        self.autoPrefetchUpdatesOnWiFi = UserDefaults.standard.bool(forKey: "pureread.autoPrefetchUpdatesOnWiFi")

        let store: PureReadLibraryStore
        do {
            store = try PureReadLibraryStore()
        } catch {
            PureReadDiagnostics.shared.record(
                .error,
                category: "storage",
                message: "主数据库打开失败，已降级临时目录数据库：\(error.localizedDescription)",
                alwaysRecord: true
            )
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
        let subscriptionService = PureReadSourceSubscriptionService(transport: network.pipeline)
        let sourceManager = PureReadSourceManager(
            libraryStore: store,
            sourceService: sourceService,
            subscriptionService: subscriptionService,
            telemetryStore: telemetry
        )
        let chapterCache = PureReadChapterCacheStore.defaultStore(kvStore: store.kv)
        let downloads = PureReadDownloadManager(cacheStore: chapterCache)
        let highlights = PureReadHighlightStore(kvStore: store.kv)
        let ttsStore = PureReadTTSConfigStore(kvStore: store.kv)
        let ai = PureReadAIService(kvStore: store.kv)
        let companion = PureReadCompanionEngine(service: ai)
        let stats = PureReadReadingStatsStore(kvStore: store.kv)
        let sync = PureReadSyncCoordinator(kvStore: store.kv)
        let audio = PureReadAudioPlaybackController()

        self.libraryStore = store
        self.networkStack = network
        self.telemetryStore = telemetry
        self.scheduler = scheduler
        self.ruleEngine = ruleEngine
        self.sourceService = sourceService
        self.subscriptionService = subscriptionService
        self.sourceManager = sourceManager
        self.localBookStore = PureReadLocalBookStore()
        self.chapterCacheStore = chapterCache
        self.downloadManager = downloads
        self.highlightStore = highlights
        self.ttsConfigStore = ttsStore
        self.aiService = ai
        self.companionEngine = companion
        self.statsStore = stats
        self.syncCoordinator = sync
        self.audioController = audio

        self.sourceManager.onReloadContainer = { [weak self] in
            await self?.reloadAll()
        }
        self.sourceManager.$healthReports
            .sink { [weak self] reports in
                self?.sourceHealthReports = reports
            }
            .store(in: &cancellables)

        Self.purgeLegacyAIDataIfNeeded(aiService: ai)

        // 仅向全局容器透传粗粒度朗读会话状态（起停/有无会话/报错/切章），切断逐句高亮与预取计数触发的 21 视图全局重绘风暴。
        audio.$isPlaying
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$segments
            .map(\.isEmpty)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$lastError
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$currentChapterIndex
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$isSynthesizing
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$speechRate
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$stopAfterCurrentChapter
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$prefetchNextChapter
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$sleepMinutesRemaining
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        AmbientNoisePlayer.shared.$kind
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        self.installAudioCompanionHooks()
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

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor [weak self] in
                guard let self, self.isOnWiFi != wifi else { return }
                self.isOnWiFi = wifi
            }
        }
        pathMonitor.start(queue: pathMonitorQueue)

        let initialDownConc = self.downloadConcurrency
        Task { [weak self] in
            guard let self else { return }
            await downloads.setDefaultConcurrency(initialDownConc)
            await downloads.addListener { [weak self] snapshot in
                Task { @MainActor in
                    guard let self else { return }
                    // 单调时间戳防乱序：绝不允许延迟到达的旧快照覆盖终态或更新后的状态
                    if let prev = self.downloadSnapshots[snapshot.bookUrl],
                       snapshot.updatedAt < prev.updatedAt {
                        return
                    }
                    let prevState = self.downloadSnapshots[snapshot.bookUrl]?.state
                    let isStateTransition = prevState != snapshot.state
                    let now = Date()
                    let lastPub = self.lastDownloadSnapshotPublishAt[snapshot.bookUrl] ?? .distantPast
                    if isStateTransition || now.timeIntervalSince(lastPub) >= 0.12 || snapshot.completedCount >= snapshot.totalTargetCount {
                        self.lastDownloadSnapshotPublishAt[snapshot.bookUrl] = now
                        self.downloadSnapshots[snapshot.bookUrl] = snapshot
                        self.syncDownloadBackgroundTaskState()
                    }
                    if snapshot.state == .completed || snapshot.state == .completedWithFailures {
                        Task { try? await self.libraryStore.fts.flushPendingIndexes() }
                    }
                    // 真正接通「失败时自动换源补齐」：每轮下载最多静默触发一次，避免死循环
                    if isStateTransition,
                       snapshot.state == .completedWithFailures,
                       snapshot.failedCount > 0,
                       self.downloadAutoHeal,
                       !self.autoHealedBookUrls.contains(snapshot.bookUrl) {
                        self.autoHealedBookUrls.insert(snapshot.bookUrl)
                        let targetBookUrl = snapshot.bookUrl
                        let targetTitle = snapshot.bookTitle
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            let res = await self.healBookDownload(bookUrl: targetBookUrl)
                            if res.healed > 0 {
                                Toast.show("《\(targetTitle)》已自动换源补齐 \(res.healed) 章")
                            }
                        }
                    }
                }
            }
            await self.loadSourceHealthReports()
            await self.reloadAll()
        }

    }

    private func syncDownloadBackgroundTaskState() {
        let hasRunning = downloadSnapshots.values.contains { $0.state == .running }
        if hasRunning && downloadBackgroundTaskID == .invalid {
            downloadBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PureReadOfflineDownload") { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.downloadBackgroundTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(self.downloadBackgroundTaskID)
                        self.downloadBackgroundTaskID = .invalid
                    }
                }
            }
        } else if !hasRunning && downloadBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(downloadBackgroundTaskID)
            downloadBackgroundTaskID = .invalid
        }
    }

    func reloadAll() async {
        reloadAllGeneration &+= 1
        let gen = reloadAllGeneration
        let library = libraryStore
        let ttsStore = ttsConfigStore

        // 脱离调用方 Task 的取消上下文执行只读重载：
        // 防止 SwiftUI `.task` / `.refreshable` 取消传播到 SQLiteReaderPool 触发 CancellationError，
        // 进而将内存中的书架、书源与自定义 TTS 配置误清空。
        let snapshot: (
            books: Result<[PureReadBook], Error>,
            sources: Result<[PureReadBookSource], Error>,
            rules: Result<[PureReadReplaceRule], Error>,
            tts: Result<[PureReadTTSEngineConfig], Error>
        ) = await Task.detached(priority: .userInitiated) {
            async let loadedAllBooks: Result<[PureReadBook], Error> = {
                do { return .success(try await library.loadBooks(includePrivate: true)) }
                catch { return .failure(error) }
            }()
            async let loadedSources: Result<[PureReadBookSource], Error> = {
                do { return .success(try await library.loadSources(enabledOnly: false)) }
                catch { return .failure(error) }
            }()
            async let loadedRules: Result<[PureReadReplaceRule], Error> = {
                do { return .success(try await library.loadReplaceRules(enabledOnly: false)) }
                catch { return .failure(error) }
            }()
            async let loadedTTS: Result<[PureReadTTSEngineConfig], Error> = {
                do { return .success(try await ttsStore.loadEnginesThrowing()) }
                catch { return .failure(error) }
            }()
            return await (loadedAllBooks, loadedSources, loadedRules, loadedTTS)
        }.value

        guard gen == reloadAllGeneration else { return }

        switch snapshot.books {
        case .success(let all):
            self.books = all.filter { !$0.isPrivate }
            self.privateBooks = all.filter(\.isPrivate)
        case .failure(let error):
            PureReadDiagnostics.shared.record(
                .error,
                category: "storage",
                message: "重载书架失败（已保留现有内存数据）：\(error.localizedDescription)",
                alwaysRecord: true
            )
        }

        self.bookGroups = Self.loadStoredBookGroups()

        switch snapshot.sources {
        case .success(let loaded):
            self.sources = loaded
        case .failure(let error):
            PureReadDiagnostics.shared.record(
                .error,
                category: "storage",
                message: "重载书源失败（已保留现有内存数据）：\(error.localizedDescription)",
                alwaysRecord: true
            )
        }

        switch snapshot.rules {
        case .success(let loaded):
            self.replaceRules = loaded
        case .failure(let error):
            PureReadDiagnostics.shared.record(
                .error,
                category: "storage",
                message: "重载净化规则失败（已保留现有内存数据）：\(error.localizedDescription)",
                alwaysRecord: true
            )
        }

        switch snapshot.tts {
        case .success(let loaded):
            self.ttsEngines = loaded
            if audioController.hasActiveSession {
                let engine = defaultTTSEngine
                let key: String? = if let id = engine?.id { await ttsStore.loadAPIKey(forEngineId: id) } else { nil }
                guard reloadAllGeneration == gen else { return }
                audioController.updateSpeechEngine(engine, apiKey: key)
            }
        case .failure(let error):
            PureReadDiagnostics.shared.record(
                .error,
                category: "storage",
                message: "重载朗读配置失败（已保留现有内存数据）：\(error.localizedDescription)",
                alwaysRecord: true
            )
        }

        await sourceManager.refreshSnapshot(
            sources: self.sources,
            publicBooks: self.books,
            privateBooks: self.privateBooks
        )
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
        defer {
            isCheckingUpdates = false
            updateCheckProgress = (0, 0)
        }

        let rawList: [PureReadBook]
        if let targets {
            rawList = targets.filter { !$0.isLocal }
        } else {
            // 全书架刷更默认跳过「已读完」书籍，置顶与最近阅读优先
            rawList = books
                .filter { !$0.isLocal && $0.status != .finished }
                .sorted { lhs, rhs in
                    if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                    return (lhs.lastReadAt ?? lhs.addedAt) > (rhs.lastReadAt ?? rhs.addedAt)
                }
        }

        let sourcesByUrl = Dictionary(sources.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { first, _ in first })
        let eligible = rawList.filter { sourcesByUrl[$0.origin] != nil }
        guard !eligible.isEmpty else { return 0 }

        updateCheckProgress = (0, eligible.count)
        let conc = max(2, min(8, searchConcurrency / 2))
        let stream = sourceService.refreshBookChaptersStream(
            books: eligible,
            sourcesByUrl: sourcesByUrl,
            maxConcurrency: conc,
            perBookTimeoutSeconds: 12
        )

        var updatedBooksCount = 0
        var doneCount = 0
        var prefetchCandidates: [(book: PureReadBook, chapters: [PureReadChapter], delta: Int)] = []

        for await outcome in stream {
            if Task.isCancelled { break }
            doneCount += 1
            updateCheckProgress = (doneCount, eligible.count)
            let book = outcome.book

            guard let fetched = outcome.chapters, !fetched.isEmpty else {
                if let err = outcome.errorDescription {
                    PureReadDiagnostics.shared.record(.warning, category: "update", message: "更新《\(book.name)》目录失败：\(err)")
                }
                continue
            }

            do {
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
                    prefetchCandidates.append((mutable, fetched, delta))
                }
                try await libraryStore.upsertBook(mutable)

                // 增量即时刷新单本角标，无需苦等整轮结束
                if let idx = books.firstIndex(where: { $0.bookUrl == mutable.bookUrl }) {
                    books[idx] = mutable
                }
            } catch {
                PureReadDiagnostics.shared.record(.warning, category: "update", message: "保存《\(book.name)》更新目录失败：\(error.localizedDescription)")
            }
        }

        await reloadAll()

        // Wi-Fi 环境下可选静默预缓存最新 3 章（跳过已有活跃/暂停任务的书籍，绝不打断全本离线下载）
        if !Task.isCancelled && autoPrefetchUpdatesOnWiFi && isOnWiFi && !prefetchCandidates.isEmpty {
            for item in prefetchCandidates.prefix(6) {
                if let active = downloadSnapshots[item.book.bookUrl],
                   active.state == .running || active.state == .paused {
                    continue
                }
                let nonVol = item.chapters.filter { !$0.isVolume }
                let count = min(3, max(1, item.delta))
                if let startIdx = nonVol.suffix(count).first?.index {
                    await startBookDownload(
                        book: item.book,
                        chapters: item.chapters,
                        scope: .fromChapter(startIndex: startIdx, count: count)
                    )
                }
            }
        }

        return updatedBooksCount
    }

    // MARK: - 书源健康体检与批量治理

    private static let sourceHealthNamespace = "source_health"
    private static let sourceHealthKey = "reports_v1"

    func loadSourceHealthReports() async {
        await sourceManager.loadPersistedHealthReports()
    }

    func saveSourceHealthReports(_ reports: [String: PureReadSourceHealthReport]) async {
        await sourceManager.saveHealthReports(reports)
    }

    @discardableResult
    func applyHealthWeights(for reports: [PureReadSourceHealthReport]) async -> Int {
        let map = Dictionary(reports.map { ($0.sourceID, $0) }, uniquingKeysWith: { first, _ in first })
        var updated: [PureReadBookSource] = []
        for var src in sources {
            guard let rep = map[src.bookSourceUrl] else { continue }
            let nextWeight = PureReadBookSourceService.recommendedWeight(for: rep, currentWeight: src.weight)
            if nextWeight != src.weight {
                src.weight = nextWeight
                updated.append(src)
            }
        }
        guard !updated.isEmpty else { return 0 }
        try? await libraryStore.upsertSources(updated)
        await reloadAll()
        return updated.count
    }

    @discardableResult
    func demoteSlowSources(from reports: [PureReadSourceHealthReport]) async -> Int {
        let slowIDs = Set(reports.filter { $0.status == .slow }.map(\.sourceID))
        var updated: [PureReadBookSource] = []
        for var src in sources where slowIDs.contains(src.bookSourceUrl) {
            let next = min(src.weight, -15)
            if next != src.weight {
                src.weight = next
                updated.append(src)
            }
        }
        guard !updated.isEmpty else { return 0 }
        try? await libraryStore.upsertSources(updated)
        await reloadAll()
        return updated.count
    }

    @discardableResult
    func disableUnhealthySources(from reports: [PureReadSourceHealthReport]) async -> Int {
        let badIDs = Set(reports.filter { !$0.isUsable && $0.status != .circuitOpen }.map(\.sourceID))
        var updated: [PureReadBookSource] = []
        for var src in sources where badIDs.contains(src.bookSourceUrl) && src.enabled {
            src.enabled = false
            updated.append(src)
        }
        guard !updated.isEmpty else { return 0 }
        try? await libraryStore.upsertSources(updated)
        await reloadAll()
        return updated.count
    }

    @discardableResult
    func disableDuplicateHostSources() async -> Int {
        let grouped = Dictionary(grouping: sources.filter(\.enabled)) { src -> String in
            src.host.lowercased()
        }
        var toDisable: [PureReadBookSource] = []
        for (host, group) in grouped where !host.isEmpty && group.count > 1 {
            let ranked = group.sorted { lhs, rhs in
                let lRep = sourceHealthReports[lhs.bookSourceUrl]
                let rRep = sourceHealthReports[rhs.bookSourceUrl]
                let lOk = lRep?.isUsable ?? false
                let rOk = rRep?.isUsable ?? false
                if lOk != rOk { return lOk }
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                let lMs = lRep?.totalLatencyMs ?? Int.max
                let rMs = rRep?.totalLatencyMs ?? Int.max
                if lMs != rMs { return lMs < rMs }
                return lhs.customOrder < rhs.customOrder
            }
            for var dup in ranked.dropFirst() where dup.enabled {
                dup.enabled = false
                toDisable.append(dup)
            }
        }
        guard !toDisable.isEmpty else { return 0 }
        try? await libraryStore.upsertSources(toDisable)
        await reloadAll()
        return toDisable.count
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
                sourceManager.pendingIncomingSourceURL = srcParam
                return
            }
        }
        await importLocalFile(at: url)
    }

    func saveTTSEngine(_ engine: PureReadTTSEngineConfig, apiKey: String, setAsDefault: Bool) async {
        do {
            try await ttsConfigStore.saveEngine(engine, setAsDefault: setAsDefault)
            let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty {
                try await ttsConfigStore.saveAPIKey(trimmedKey, forEngineId: engine.id)
            }
        } catch {
            PureReadDiagnostics.shared.record(
                .error,
                category: "TTS",
                message: "保存朗读服务失败：\(error.localizedDescription)",
                alwaysRecord: true
            )
        }
        await reloadAll()
    }

    func deleteTTSEngine(_ engine: PureReadTTSEngineConfig) async {
        do {
            try await ttsConfigStore.deleteEngine(id: engine.id)
        } catch {
            PureReadDiagnostics.shared.record(
                .error,
                category: "TTS",
                message: "删除朗读服务失败：\(error.localizedDescription)",
                alwaysRecord: true
            )
        }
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
            sourceSubscriptions: sourceManager.subscriptions,
            sourceSubscriptionMemberships: sourceManager.memberships,
            sourceLocalStates: Array(sourceManager.localStates.values),
            replaceRules: replaceRules,
            ttsEngines: ttsEngines,
            highlights: highlights,
            readingSessions: sessions,
            ttsSecrets: secrets
        )
    }

    @discardableResult
    func restoreBackupPayload(_ payload: PureReadBackupPayload) async -> String {
        for book in payload.books {
            try? await libraryStore.upsertBook(book)
        }
        if !payload.sources.isEmpty {
            try? await libraryStore.importStandaloneSources(payload.sources)
        }
        if !payload.sourceSubscriptions.isEmpty || !payload.sourceLocalStates.isEmpty {
            try? await libraryStore.restoreSubscriptionsAndLocalStates(
                subscriptions: payload.sourceSubscriptions,
                memberships: payload.sourceSubscriptionMemberships,
                localStates: payload.sourceLocalStates
            )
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

            if s.aiBaseURL != nil || s.aiModel != nil || s.aiReasoningEffort != nil {
                var aiCfg = await aiService.loadConfig()
                if let url = s.aiBaseURL { aiCfg.baseURL = url }
                if let model = s.aiModel { aiCfg.model = model }
                if let effort = s.aiReasoningEffort { aiCfg.reasoningEffort = effort }
                try? await aiService.saveConfig(aiCfg)
            }
        }
        await reloadAll()

        var parts: [String] = []
        if !payload.books.isEmpty { parts.append("\(payload.books.count) 本书") }
        if !payload.sources.isEmpty { parts.append("\(payload.sources.count) 条书源") }
        if !payload.sourceSubscriptions.isEmpty { parts.append("\(payload.sourceSubscriptions.count) 个书源订阅") }
        if !payload.replaceRules.isEmpty { parts.append("\(payload.replaceRules.count) 条净化规则") }
        if !payload.highlights.isEmpty { parts.append("\(payload.highlights.count) 条书签/划线") }
        if !payload.ttsEngines.isEmpty { parts.append("\(payload.ttsEngines.count) 个朗读服务") }
        if !payload.readingSessions.isEmpty { parts.append("\(payload.readingSessions.count) 条按日阅读记录") }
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
            await downloadManager.cancel(bookUrl: book.bookUrl)
            downloadSnapshots.removeValue(forKey: book.bookUrl)
            let canonicalKey = PureReadAIService.canonicalBookKey(
                bookName: book.name,
                author: book.author,
                fallbackBookUrl: book.bookUrl
            )
            let hasOtherSourceCopy = (books + privateBooks).contains { other in
                other.bookUrl != book.bookUrl && PureReadAIService.canonicalBookKey(
                    bookName: other.name,
                    author: other.author,
                    fallbackBookUrl: other.bookUrl
                ) == canonicalKey
            }

            await chapterCacheStore.removeDownloads(bookUrl: book.bookUrl)
            try await libraryStore.deleteBook(bookUrl: book.bookUrl)
            await localBookStore.deleteBookContent(bookUrl: book.bookUrl)

            if !hasOtherSourceCopy {
                await companionEngine.store.deleteBook(bookKey: canonicalKey)
            }
            await reloadAll()
        } catch {
            statusBanner = "删除书籍失败：\(error.localizedDescription)"
        }
    }

    /// 清空单本书的 AI 伴读数据（书籍类型、章节笔记），保留阅读进度、书签、划线与下载正文。
    func resetBookAIData(book: PureReadBook) async {
        await companionEngine.store.deleteBook(bookKey: Self.companionBookKey(for: book))
    }

    /// 清空全部书籍的 AI 伴读数据（不影响 AI 接口配置与用量账本）。
    func resetAllBooksAIData() async throws {
        await companionEngine.store.deleteAll()
        await aiService.clearUsageRecords()
        try PureReadLocalUsage.shared.clear()
    }

    /// 伴读引擎使用的书籍主键：书名 + 作者（换源不丢数据）。
    static func companionBookKey(for book: PureReadBook) -> String {
        PureReadAIService.canonicalBookKey(bookName: book.name, author: book.author, fallbackBookUrl: book.bookUrl)
    }

    /// 一次性删除旧版 AI（知识图谱数据库、Wiki、多会话对话、释义缓存等）遗留数据，用 UserDefaults 标记保证只执行一次。
    private static func purgeLegacyAIDataIfNeeded(aiService: PureReadAIService) {
        let flagKey = "pureread.legacyAIDataPurged.v1"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: flagKey) else { return }
        defaults.set(true, forKey: flagKey)
        let fm = FileManager.default
        if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let root = support.appendingPathComponent("PureRead", isDirectory: true)
            // 旧版独立 AI 库：PureRead/AI/ 整个目录 + 更早的 PureRead/pureread-ai.sqlite3(-wal/-shm)
            try? fm.removeItem(at: root.appendingPathComponent("AI", isDirectory: true))
            let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
            for name in names where name.hasPrefix("pureread-ai.sqlite3") {
                try? fm.removeItem(at: root.appendingPathComponent(name))
            }
        }
        // 旧版面板缓存（pureread.ai.chat.* / pureread.ai.recap.*）与后台分析断点
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("pureread.ai.chat.") || key.hasPrefix("pureread.ai.recap")
            || key.hasPrefix("pureread.aiBgPending") || key.hasPrefix("pureread.bgProcessing") {
            defaults.removeObject(forKey: key)
        }
        Task.detached(priority: .utility) {
            await aiService.purgeLegacyCompanionData()
        }
    }

    func prepareForSourceSwitch(oldBookUrl: String) async {
        await downloadManager.cancel(bookUrl: oldBookUrl)
        downloadSnapshots.removeValue(forKey: oldBookUrl)
        autoHealedBookUrls.remove(oldBookUrl)
    }

    /// 换源成功后平滑迁移划线、书签、已读章记录并清理旧源孤儿缓存（AI 伴读数据按书名+作者归档，无需迁移）。
    func migrateBookMetadataAfterSourceSwitch(
        from oldBookUrl: String,
        to newBookUrl: String,
        bookName: String? = nil,
        author: String? = nil,
        newChapters: [PureReadChapter] = []
    ) async {
        guard oldBookUrl != newBookUrl else { return }
        // 1. 迁移划线与批注
        if let oldHighlights = try? await highlightStore.highlights(forBookUrl: oldBookUrl), !oldHighlights.isEmpty {
            for var hl in oldHighlights {
                let oldID = hl.id
                hl.bookUrl = newBookUrl
                try? await highlightStore.upsert(hl)
                try? await highlightStore.delete(id: oldID, bookUrl: oldBookUrl)
            }
        }
        // 2. 迁移书签
        if let oldBookmarks = try? await libraryStore.loadBookmarks(bookUrl: oldBookUrl), !oldBookmarks.isEmpty {
            for var bm in oldBookmarks {
                bm.bookUrl = newBookUrl
                try? await libraryStore.upsertBookmark(bm)
            }
        }
        // 3. 迁移已读章节集合
        let oldRead = await chapterCacheStore.readIndices(bookUrl: oldBookUrl)
        for idx in oldRead {
            await chapterCacheStore.markChapterRead(bookUrl: newBookUrl, chapterIndex: idx)
        }
        // 4. 清理旧源下载目录，避免产生孤儿缓存
        await chapterCacheStore.removeDownloads(bookUrl: oldBookUrl)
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
        let parsed = try PureReadSourceSubscriptionService.decodeSourcesLenient(from: data)
        guard !parsed.sources.isEmpty else {
            throw PureReadRuleError.invalidJSON("未解析出有效书源")
        }
        try await libraryStore.importStandaloneSources(parsed.sources)
        await reloadAll()
        PureReadDiagnostics.shared.record(.info, category: "sources", message: "导入书源 \(parsed.sources.count) 条")
        return parsed.sources.count
    }

    func toggleSourceEnabled(_ source: PureReadBookSource) async {
        try? await sourceManager.setSourceUserEnabled(
            sourceURL: source.bookSourceUrl,
            enabled: !source.enabled,
            promoteToStandaloneIfMuted: false
        )
    }

    func deleteSource(_ source: PureReadBookSource) async {
        await deleteSources(urls: [source.bookSourceUrl])
    }

    /// 单事务批量删除书源，并同步清理成员关系、本地状态与历史体检记录。
    func deleteSources(urls: [String]) async {
        await sourceManager.deleteSources(urls: urls)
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

    /// 离线下载与临时缓存都保存书源正文，用户净化规则只在阅读时应用。
    func startBookDownload(
        book: PureReadBook,
        chapters: [PureReadChapter],
        scope: PureReadDownloadScope
    ) async {
        // 新一轮下载重置自动补齐防重入标记
        autoHealedBookUrls.remove(book.bookUrl)
        // 确保下载时书籍留在书架
        if !books.contains(where: { $0.bookUrl == book.bookUrl }) && !privateBooks.contains(where: { $0.bookUrl == book.bookUrl }) {
            await upsertBook(book)
        }
        let matchingSource = sources.first(where: { $0.bookSourceUrl == book.origin })
        let localStore = localBookStore
        let service = sourceService
        let ftsStore = libraryStore.fts
        let concurrency = PureReadPowerPolicy.adjustedConcurrency(base: downloadConcurrency, minimum: 1)

        // 构建每章的下一非卷章 URL，防止 nextContentUrl 跨入下一章
        var nextURLByIndex: [Int: String] = [:]
        let nonVolumes = chapters.filter { !$0.isVolume }
        for idx in nonVolumes.indices where idx + 1 < nonVolumes.count {
            nextURLByIndex[nonVolumes[idx].index] = nonVolumes[idx + 1].url
        }
        let nextURLMap = nextURLByIndex

        _ = await downloadManager.startDownload(
            bookUrl: book.bookUrl,
            bookTitle: book.name,
            chapters: chapters,
            scope: scope,
            maxConcurrency: concurrency,
            onChapterSaved: { savedBookUrl, savedChapter, savedContent in
                try? await ftsStore.indexChapterContent(
                    bookUrl: savedBookUrl,
                    chapterUrl: savedChapter.url,
                    chapterIndex: savedChapter.index,
                    title: savedChapter.title,
                    content: savedContent
                )
            }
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
            return try await service.fetchChapterContent(
                chapter: chapter,
                book: book,
                source: source,
                nextChapterUrl: nextURLMap[chapter.index]
            )
        }
    }

    /// 跨源自动补洞：对指定书籍下载失败的章节，从同书备选启用书源并发拉取目录并补抓缺失章节。
    @discardableResult
    func healBookDownload(bookUrl: String) async -> (healed: Int, remaining: Int) {
        guard let snap = await downloadManager.snapshot(for: bookUrl), !snap.failedChapters.isEmpty else {
            return (0, 0)
        }
        let book = books.first(where: { $0.bookUrl == bookUrl }) ?? privateBooks.first(where: { $0.bookUrl == bookUrl })
        guard let book, !book.isLocal else { return (0, snap.failedCount) }

        let altSources = sources.filter { $0.enabled && $0.bookSourceUrl != book.origin && !($0.searchUrl ?? "").isEmpty }
        guard !altSources.isEmpty else { return (0, snap.failedCount) }

        // 流式搜寻前 3 个不同书源的高匹配候选（按 sourceID 去重，防止单源返回多条占满配额）
        let targetTitle = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidateHits: [PureReadSearchResult] = []
        var seenSourceIDs: Set<String> = []
        let stream = sourceService.searchStream(
            keyword: targetTitle,
            page: 1,
            sources: altSources,
            maxConcurrency: min(8, searchConcurrency),
            perSourceTimeoutSeconds: 8
        )
        for await outcome in stream {
            let matches = outcome.payload.filter {
                $0.title.localizedCaseInsensitiveContains(targetTitle) || targetTitle.localizedCaseInsensitiveContains($0.title)
            }
            if let best = matches.first, seenSourceIDs.insert(best.sourceID).inserted {
                candidateHits.append(best)
            }
            if candidateHits.count >= 4 { break }
        }
        guard !candidateHits.isEmpty else { return (0, snap.failedCount) }

        let sourcesByUrl = Dictionary(altSources.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { first, _ in first })
        var altTOCs: [(book: PureReadBook, source: PureReadBookSource, chapters: [PureReadChapter])] = []
        for hit in candidateHits.prefix(3) {
            guard let src = sourcesByUrl[hit.sourceID] else { continue }
            let altBook = hit.toBook()
            if let chs = try? await sourceService.fetchChapters(book: altBook, source: src), !chs.isEmpty {
                altTOCs.append((altBook, src, chs))
            }
        }
        guard !altTOCs.isEmpty else { return (0, snap.failedCount) }

        let service = sourceService
        let ftsStore = libraryStore.fts
        let totalCount = max(1, book.totalChapters)
        let tocs = altTOCs

        _ = await downloadManager.healFailedChapters(bookUrl: bookUrl) { failedChapter in
            for alt in tocs {
                let matchedIdx = Self.matchAlternativeChapterIndex(
                    oldIndex: failedChapter.index,
                    oldTotal: totalCount,
                    oldTitle: failedChapter.title,
                    newChapters: alt.chapters
                )
                guard alt.chapters.indices.contains(matchedIdx) else { continue }
                let altChapter = alt.chapters[matchedIdx]
                let nextUrl = (matchedIdx + 1 < alt.chapters.count) ? alt.chapters[matchedIdx + 1].url : nil
                if let rawBody = try? await service.fetchChapterContent(
                    chapter: altChapter,
                    book: alt.book,
                    source: alt.source,
                    nextChapterUrl: nextUrl
                ) {
                    let rawTrimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
                    if rawTrimmed.count >= 20 {
                        try? await ftsStore.indexChapterContent(
                            bookUrl: book.bookUrl,
                            chapterUrl: failedChapter.url,
                            chapterIndex: failedChapter.index,
                            title: failedChapter.title,
                            content: rawTrimmed
                        )
                        return rawTrimmed
                    }
                }
            }
            throw NSError(domain: "PureReadHeal", code: 404, userInfo: [NSLocalizedDescriptionKey: "备选书源均未能补抓本章"])
        }
        await downloadManager.waitUntilSettled(bookUrl: bookUrl)
        try? await ftsStore.flushPendingIndexes()
        let after = await downloadManager.snapshot(for: bookUrl)
        return (after?.healedCount ?? 0, after?.failedCount ?? snap.failedCount)
    }

    private nonisolated static let bracketNoiseRegex = try? NSRegularExpression(pattern: #"[（(\[【][^）)\]】]{1,20}[）)\]】]"#)
    private nonisolated static let chapterNumRegex = try? NSRegularExpression(pattern: #"(\d{1,5})"#)

    /// 线程安全纯函数章节匹配器（避免后台补洞回切 MainActor 及每章重复编译正则，且自动跳过卷标题）。
    nonisolated static func matchAlternativeChapterIndex(
        oldIndex: Int,
        oldTotal: Int,
        oldTitle: String?,
        newChapters: [PureReadChapter]
    ) -> Int {
        guard !newChapters.isEmpty else { return 0 }
        let readable = newChapters.enumerated().filter { !$0.element.isVolume }
        let pool = readable.isEmpty ? Array(newChapters.enumerated()) : readable

        func normalize(_ raw: String) -> String {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let regex = bracketNoiseRegex {
                let r = NSRange(location: 0, length: (s as NSString).length)
                s = regex.stringByReplacingMatches(in: s, range: r, withTemplate: "")
            }
            return s.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression).lowercased()
        }
        func extractNum(_ raw: String) -> Int? {
            guard let regex = chapterNumRegex else { return nil }
            let ns = raw as NSString
            guard let m = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 2 else { return nil }
            return Int(ns.substring(with: m.range(at: 1)))
        }

        let normOld = normalize(oldTitle ?? "")
        if !normOld.isEmpty {
            let exact = pool.filter { normalize($0.element.title) == normOld }
            if let best = exact.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                return best.offset
            }
            let contains = pool.filter {
                let n = normalize($0.element.title)
                return !n.isEmpty && (n.contains(normOld) || normOld.contains(n))
            }
            if let best = contains.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                return best.offset
            }
            if let num = extractNum(oldTitle ?? "") {
                let nums = pool.filter { extractNum($0.element.title) == num }
                if let best = nums.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                    return best.offset
                }
            }
        }
        guard oldTotal > 1 else {
            return pool.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) })?.offset ?? 0
        }
        let ratio = Double(oldIndex) / Double(max(1, oldTotal - 1))
        let mapped = Int((ratio * Double(newChapters.count - 1)).rounded())
        return pool.min(by: { abs($0.offset - mapped) < abs($1.offset - mapped) })?.offset ?? min(max(0, mapped), newChapters.count - 1)
    }

    /// 导出已离线下载或本地书籍为标准 EPUB 3 / TXT 文件（后台压缩与写盘，绝不阻塞主线程；精确返回导出章数与全书章数）。
    func exportBookFile(book: PureReadBook, format: PureReadBookExportFormat) async throws -> PureReadBookExportResult {
        let chapters = (try? await libraryStore.loadChapters(bookUrl: book.bookUrl)) ?? []
        let totalReadableCount = chapters.filter { !$0.isVolume }.count
        var payloads: [PureReadBookExporter.ChapterPayload] = []
        payloads.reserveCapacity(chapters.count)

        if book.isLocal {
            for ch in chapters {
                if ch.isVolume {
                    payloads.append(.init(title: ch.title, body: "", isVolume: true))
                } else if let text = await localBookStore.loadChapterContent(bookUrl: book.bookUrl, chapterIndex: ch.index),
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    payloads.append(.init(title: ch.title, body: text, isVolume: false))
                }
            }
        } else {
            let loaded = await chapterCacheStore.loadDownloadedChapters(bookUrl: book.bookUrl, chapters: chapters)
            for item in loaded {
                payloads.append(.init(title: item.chapter.title, body: item.body, isVolume: item.chapter.isVolume))
            }
        }

        let exportedReadableCount = payloads.filter { !$0.isVolume && !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        guard exportedReadableCount > 0 else {
            throw PureReadLocalBookError.emptyContent
        }

        let immutablePayloads = payloads
        let outURL = try await Task.detached(priority: .userInitiated) {
            let fileData: Data
            switch format {
            case .epub:
                fileData = try PureReadBookExporter.exportEPUB(book: book, chapters: immutablePayloads)
            case .txt:
                fileData = PureReadBookExporter.exportTXT(book: book, chapters: immutablePayloads)
            }
            let sanitized = book.name
                .replacingOccurrences(of: #"[/\\:*?"<>|]"#, with: "_", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            let safeBase = sanitized.isEmpty ? "PureReadBook" : sanitized
            let fileName = "\(safeBase).\(format.fileExtension)"
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try fileData.write(to: destination, options: .atomic)
            return destination
        }.value

        return PureReadBookExportResult(
            url: outURL,
            exportedChapters: exportedReadableCount,
            totalChapters: max(exportedReadableCount, totalReadableCount)
        )
    }
}

@main
struct PureReadApp: App {
    @StateObject private var container = PureReadAppContainer()

    init() {
        PureReadCrashReporter.shared.start()
    }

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
