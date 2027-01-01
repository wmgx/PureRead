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
import UserNotifications
import WebKit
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

    public func hasPersistedContent(bookUrl: String) -> Bool {
        let dir = bookDirectory(for: bookUrl)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        return !entries.isEmpty
    }

    /// 打包导出指定本地书籍集合的落盘章节、插图、漫画页与原始电子书文件（键为 `<bookToken>/<relativePath>`）。
    public func exportBookAssets(
        for bookUrls: Set<String>,
        maxSingleFileBytes: Int = 64 * 1024 * 1024
    ) -> [String: Data] {
        let fm = FileManager.default
        var exported: [String: Data] = [:]
        for bookUrl in bookUrls {
            let token = PureReadFTSTokenizer.bookScopeToken(for: bookUrl)
            let dir = baseDirectory.appendingPathComponent(token, isDirectory: true)
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            let basePrefix = dir.standardizedFileURL.path + "/"
            for case let fileURL as URL in enumerator {
                let stdPath = fileURL.standardizedFileURL.path
                guard stdPath.hasPrefix(basePrefix) else { continue }
                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard vals?.isRegularFile == true else { continue }
                if let size = vals?.fileSize, size > maxSingleFileBytes { continue }
                let subRel = String(stdPath.dropFirst(basePrefix.count))
                guard !subRel.isEmpty, !subRel.contains("..") else { continue }
                if let data = try? Data(contentsOf: fileURL) {
                    exported["\(token)/\(subRel)"] = data
                }
            }
        }
        return exported
    }

    /// 从备份归档恢复本地书籍落盘文件。
    public func restoreBookAssets(_ files: [String: Data]) {
        guard !files.isEmpty else { return }
        let fm = FileManager.default
        for (relPath, data) in files {
            let clean = relPath.replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let parts = clean.split(separator: "/")
            guard parts.count >= 2, !parts.contains("..") else { continue }
            var dest = baseDirectory
            for part in parts {
                dest.appendPathComponent(String(part))
            }
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: dest, options: .atomic)
        }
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

@MainActor
struct PureReadInteractiveWebVerificationSession: Identifiable {
    let id = UUID()
    let request: PureReadWebViewRenderRequest
    let finish: (Result<PureReadWebViewRenderResult, Error>) -> Void
}

/// PureRead 全局应用容器：组装全部自研底层栈并向 SwiftUI 视图树注入状态。
@MainActor
final class PureReadAppContainer: ObservableObject {
    static let shelfRefreshTaskIdentifier = "top.wmgx.purereader.shelf-refresh"
    nonisolated(unsafe) static weak var sharedForBackgroundTasks: PureReadAppContainer?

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
    @Published var recentlyDeletedBooks: [PureReadDeletedBookRecord] = []
    @Published var bookGroups: [PureReadBookGroup] = []
    @Published var isCheckingUpdates: Bool = false
    @Published var updateCheckProgress: (done: Int, total: Int) = (0, 0)
    @Published var sources: [PureReadBookSource] = []
    @Published var sourceHealthReports: [String: PureReadSourceHealthReport] = [:]
    @Published var replaceRules: [PureReadReplaceRule] = []
    @Published var ttsEngines: [PureReadTTSEngineConfig] = []
    @Published var downloadSnapshots: [String: PureReadDownloadTaskSnapshot] = [:]
    @Published var isReaderPresented: Bool = false
    @Published var isInSafeMode: Bool = false
    /// 默认先按非 Wi-Fi 初始化，等待 NWPathMonitor 实测回报，避免冷启动蜂窝流量偷跑。
    @Published var isOnWiFi: Bool = false
    @Published var activeInteractiveWebSession: PureReadInteractiveWebVerificationSession? = nil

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
    private var didPurgeExpiredTrashOnLaunch: Bool = false
    private var isSyncingICloud: Bool = false
    private var isSyncingWebDAVProgress: Bool = false
    private var themeScheduleTask: Task<Void, Never>?
    private var themeTimeObservers: [NSObjectProtocol] = []
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "top.wmgx.purereader.network-path")

    var defaultTTSEngine: PureReadTTSEngineConfig? {
        ttsEngines.first(where: \.isDefault)
    }
    @Published var appThemeMode: String {
        didSet {
            UserDefaults.standard.set(appThemeMode, forKey: "pureread.themeMode")
            refreshScheduledTheme()
        }
    }
    @Published var themeScheduleDarkMinutes: Int {
        didSet {
            let clamped = PureReadThemeSchedule.clampedMinutes(themeScheduleDarkMinutes)
            if clamped != themeScheduleDarkMinutes {
                themeScheduleDarkMinutes = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: "pureread.themeScheduleDarkMinutes")
            refreshScheduledTheme()
        }
    }
    @Published var themeScheduleLightMinutes: Int {
        didSet {
            let clamped = PureReadThemeSchedule.clampedMinutes(themeScheduleLightMinutes)
            if clamped != themeScheduleLightMinutes {
                themeScheduleLightMinutes = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: "pureread.themeScheduleLightMinutes")
            refreshScheduledTheme()
        }
    }
    @Published private(set) var scheduledThemeIsDark: Bool = false
    @Published var useOLEDPureBlack: Bool {
        didSet { UserDefaults.standard.set(useOLEDPureBlack, forKey: ReadingTheme.oledPureBlackKey) }
    }
    @Published var statusBanner: String?

    var preferredColorScheme: ColorScheme? {
        switch appThemeMode {
        case "1": return .light
        case "2": return .dark
        case "3": return scheduledThemeIsDark ? .dark : .light
        default: return nil
        }
    }

    func refreshScheduledTheme() {
        themeScheduleTask?.cancel()
        themeScheduleTask = nil
        let isDarkNow = PureReadThemeSchedule.isDark(
            darkStartMinutes: themeScheduleDarkMinutes,
            lightStartMinutes: themeScheduleLightMinutes
        )
        if scheduledThemeIsDark != isDarkNow {
            scheduledThemeIsDark = isDarkNow
        }
        guard appThemeMode == "3" else { return }
        let waitSec = PureReadThemeSchedule.secondsUntilNextTransition(
            darkStartMinutes: themeScheduleDarkMinutes,
            lightStartMinutes: themeScheduleLightMinutes
        )
        let nanos = UInt64(max(1.0, waitSec + 0.5) * 1_000_000_000)
        themeScheduleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.refreshScheduledTheme()
        }
    }

    init() {
        try? PureReadLocalUsage.shared.prune()
        PureReadCrashReporter.shared.start()
        self.isInSafeMode = PureReadCrashReporter.shared.shouldEnterSafeMode
        let defaults = UserDefaults.standard
        self.appThemeMode = defaults.string(forKey: "pureread.themeMode") ?? "0"
        let initialDarkMinutes = defaults.object(forKey: "pureread.themeScheduleDarkMinutes") != nil
            ? PureReadThemeSchedule.clampedMinutes(defaults.integer(forKey: "pureread.themeScheduleDarkMinutes"))
            : PureReadThemeSchedule.defaultDarkStartMinutes
        let initialLightMinutes = defaults.object(forKey: "pureread.themeScheduleLightMinutes") != nil
            ? PureReadThemeSchedule.clampedMinutes(defaults.integer(forKey: "pureread.themeScheduleLightMinutes"))
            : PureReadThemeSchedule.defaultLightStartMinutes
        self.themeScheduleDarkMinutes = initialDarkMinutes
        self.themeScheduleLightMinutes = initialLightMinutes
        self.scheduledThemeIsDark = PureReadThemeSchedule.isDark(
            darkStartMinutes: initialDarkMinutes,
            lightStartMinutes: initialLightMinutes
        )
        self.useOLEDPureBlack = defaults.bool(forKey: ReadingTheme.oledPureBlackKey)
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

        PureReadSourceAuthStore.shared.configure(backingStore: store.kv)

        let network = PureReadNetworkStack(
            cookieStore: store.kv,
            transportOptions: .init(
                defaultUserAgent: PureReadURLSessionTransport.Options.defaultMobileBrowserUserAgent
            ),
            enableWebViewOverShield: true
        )
        network.registerAsDefault()

        let telemetry = PureReadTelemetryStore(backingStore: store.kv)
        let scheduler = PureReadAdaptiveSearchScheduler(telemetryStore: telemetry)
        let ruleEngine = PureReadRuleEngine()
        let sourceService = PureReadBookSourceService(
            transport: network.pipeline,
            ruleEngine: ruleEngine,
            scheduler: scheduler,
            webViewRenderer: network.webViewRenderer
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
        Self.sharedForBackgroundTasks = self

        PureReadNetworkRegistry.shared.register(interactiveWebViewHandler: { [weak self] req in
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor [weak self] in
                    guard let self else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let lock = LockedBox(false)
                    self.activeInteractiveWebSession = PureReadInteractiveWebVerificationSession(
                        request: req
                    ) { outcome in
                        let alreadyResumed = lock.withLock { done -> Bool in
                            if done { return true }
                            done = true
                            return false
                        }
                        guard !alreadyResumed else { return }
                        Task { @MainActor [weak self] in
                            self?.activeInteractiveWebSession = nil
                        }
                        continuation.resume(with: outcome)
                    }
                }
            }
        })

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
        audio.$rememberPerBookSpeechRate
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        audio.$allowMixWithOthers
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
        audio.$bookSpeechSettingsMap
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
        self.audioController.onRequestNextBook = { [weak self] finishedBook in
            guard let self else { return nil }
            let candidates = self.books
                .filter { $0.bookUrl != finishedBook.bookUrl && $0.kind != .localPDF && $0.kind != .localComic && $0.status != .finished }
                .sorted { ($0.lastReadAt ?? $0.addedAt) > ($1.lastReadAt ?? $1.addedAt) }
            for nextBook in candidates {
                guard let chapters = try? await self.libraryStore.loadChapters(bookUrl: nextBook.bookUrl),
                      !chapters.isEmpty else { continue }
                let idx = min(max(0, nextBook.currentChapterIndex), chapters.count - 1)
                let chapter = chapters[idx]
                var body = await self.loadCachedOrLocalChapterBody(book: nextBook, chapterIndex: chapter.index)
                if body == nil && !nextBook.isLocal,
                   let source = self.sources.first(where: { $0.bookSourceUrl == nextBook.origin }) {
                    body = try? await self.sourceService.fetchChapterContent(chapter: chapter, book: nextBook, source: source)
                }
                guard let clean = body?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else { continue }
                self.audioController.onRequestNextChapter = { [weak self] targetIdx, _ in
                    guard let self, chapters.indices.contains(targetIdx) else { return nil }
                    let ch = chapters[targetIdx]
                    var nextBody = await self.loadCachedOrLocalChapterBody(book: nextBook, chapterIndex: ch.index)
                    if nextBody == nil && !nextBook.isLocal,
                       let source = self.sources.first(where: { $0.bookSourceUrl == nextBook.origin }) {
                        nextBody = try? await self.sourceService.fetchChapterContent(chapter: ch, book: nextBook, source: source)
                    }
                    guard let b = nextBody?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty else { return nil }
                    return (ch.title, b)
                }
                return (nextBook, chapter.title, idx, clean)
            }
            return nil
        }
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

        self.refreshScheduledTheme()
        let center = NotificationCenter.default
        self.themeTimeObservers = [
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshScheduledTheme()
                    if Self.isICloudSyncEnabled() {
                        await self.syncICloudProgressNow(showToast: false)
                    }
                    if Self.isWebDAVAutoSyncEnabled() {
                        _ = try? await self.syncWebDAVProgressNow(showToast: false)
                    }
                }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Self.scheduleShelfRefreshBackgroundTask()
                    let needICloud = Self.isICloudSyncEnabled()
                    let needWebDAV = Self.isWebDAVAutoSyncEnabled()
                    guard needICloud || needWebDAV else { return }
                    self.startBackgroundProgressSync(needICloud: needICloud, needWebDAV: needWebDAV)
                }
            },
            center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshScheduledTheme() }
            },
            center.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: NSUbiquitousKeyValueStore.default,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, Self.isICloudSyncEnabled() else { return }
                    await self.syncICloudProgressNow(showToast: false)
                }
            }
        ]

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
            if Self.isICloudSyncEnabled() {
                await self.syncICloudProgressNow(showToast: false)
            }
            if Self.isWebDAVAutoSyncEnabled() {
                _ = try? await self.syncWebDAVProgressNow(showToast: false)
            }
        }

    }

    private var progressSyncBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private func startBackgroundProgressSync(needICloud: Bool, needWebDAV: Bool) {
        if progressSyncBackgroundTaskID == .invalid {
            progressSyncBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PureReadProgressSync") { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.progressSyncBackgroundTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(self.progressSyncBackgroundTaskID)
                        self.progressSyncBackgroundTaskID = .invalid
                    }
                }
            }
        }
        Task { @MainActor [weak self] in
            defer {
                if let self, self.progressSyncBackgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(self.progressSyncBackgroundTaskID)
                    self.progressSyncBackgroundTaskID = .invalid
                }
            }
            guard let self else { return }
            if needICloud {
                await self.syncICloudProgressNow(showToast: false)
            }
            if needWebDAV {
                _ = try? await self.syncWebDAVProgressNow(showToast: false)
            }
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
            deletedBooks: Result<[PureReadDeletedBookRecord], Error>,
            sources: Result<[PureReadBookSource], Error>,
            rules: Result<[PureReadReplaceRule], Error>,
            tts: Result<[PureReadTTSEngineConfig], Error>
        ) = await Task.detached(priority: .userInitiated) {
            async let loadedAllBooks: Result<[PureReadBook], Error> = {
                do { return .success(try await library.loadBooks(includePrivate: true)) }
                catch { return .failure(error) }
            }()
            async let loadedDeletedBooks: Result<[PureReadDeletedBookRecord], Error> = {
                do { return .success(try await library.loadDeletedBooks()) }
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
            return await (loadedAllBooks, loadedDeletedBooks, loadedSources, loadedRules, loadedTTS)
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

        if case .success(let trashed) = snapshot.deletedBooks {
            self.recentlyDeletedBooks = trashed
        }

        if !didPurgeExpiredTrashOnLaunch {
            didPurgeExpiredTrashOnLaunch = true
            Task { @MainActor [weak self] in
                await self?.purgeExpiredDeletedBooks()
            }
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
        persistBookGroups(list)
    }

    @discardableResult
    func renameBookGroup(id: Int64, newName: String) -> Bool {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = bookGroups.firstIndex(where: { $0.id == id }) else {
            return false
        }
        var list = bookGroups
        list[idx].name = clean
        persistBookGroups(list)
        return true
    }

    func moveBookGroups(fromOffsets: IndexSet, toOffset: Int) {
        var list = bookGroups
        list.move(fromOffsets: fromOffsets, toOffset: toOffset)
        for idx in list.indices {
            list[idx].sortOrder = idx
        }
        persistBookGroups(list)
    }

    private func persistBookGroups(_ list: [PureReadBookGroup]) {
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
        // 同步清除所有受影响书籍（含私密书架）上的该分组位，避免新建分组复用旧位 ID 混入旧书
        for idx in books.indices where (books[idx].groupMask & id) != 0 {
            books[idx].groupMask &= ~id
        }
        for idx in privateBooks.indices where (privateBooks[idx].groupMask & id) != 0 {
            privateBooks[idx].groupMask &= ~id
        }
        let library = libraryStore
        let groupBit = id
        Task {
            try? await library.clearGroupMaskBit(groupBit)
        }
    }

    func togglePrivate(_ book: PureReadBook) async {
        await companionEngine.pauseNotesBackfill(bookKey: Self.companionBookKey(for: book))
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

    func batchSetBookStatus(_ targets: [PureReadBook], status: PureReadReadingStatus) async {
        guard !targets.isEmpty else { return }
        for book in targets {
            var updated = book
            updated.status = status
            try? await libraryStore.upsertBook(updated)
        }
        await reloadAll()
    }

    func batchAssignBookGroup(_ targets: [PureReadBook], addGroupBit: Int64?) async {
        guard !targets.isEmpty else { return }
        for book in targets {
            var updated = book
            if let bit = addGroupBit {
                updated.groupMask |= bit
            } else {
                updated.groupMask = 0
            }
            try? await libraryStore.upsertBook(updated)
        }
        await reloadAll()
    }

    func batchTogglePin(_ targets: [PureReadBook]) async {
        guard !targets.isEmpty else { return }
        let shouldPin = targets.contains { !$0.isPinned }
        for book in targets {
            var updated = book
            updated.isPinned = shouldPin
            try? await libraryStore.upsertBook(updated)
        }
        await reloadAll()
    }

    func batchDeleteBooks(_ targets: [PureReadBook]) async {
        guard !targets.isEmpty else { return }
        for book in targets {
            await downloadManager.cancel(bookUrl: book.bookUrl)
            downloadSnapshots.removeValue(forKey: book.bookUrl)
            if audioController.activeBook?.bookUrl == book.bookUrl {
                audioController.stop()
            }
            let moved = (try? await libraryStore.softDeleteBook(bookUrl: book.bookUrl)) ?? false
            if !moved {
                await permanentlyRemovePhysicalBookAssets(book)
                try? await libraryStore.deleteBook(bookUrl: book.bookUrl)
            }
        }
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
                // 重新读取数据库最新记录并仅合并目录字段，防止网络刷更期间覆盖实时阅读进度、置顶/分组/私密状态或已删除状态
                guard var latestBook = try await libraryStore.loadBook(bookUrl: book.bookUrl) else {
                    continue
                }
                let storedChapterCount = (try? await libraryStore.loadChapters(bookUrl: book.bookUrl).count) ?? 0
                let oldCount = max(latestBook.totalChapters, storedChapterCount)
                let delta = max(0, fetched.count - oldCount)
                try await libraryStore.replaceChapters(fetched, forBookUrl: book.bookUrl)

                latestBook.totalChapters = fetched.count
                latestBook.latestChapterTitle = fetched.last(where: { !$0.isVolume })?.title ?? fetched.last?.title
                latestBook.latestCheckedAt = Date()
                if latestBook.tocUrl.isEmpty && !book.tocUrl.isEmpty {
                    latestBook.tocUrl = book.tocUrl
                }
                if delta > 0 {
                    latestBook.unreadUpdateCount += delta
                    updatedBooksCount += 1
                    prefetchCandidates.append((latestBook, fetched, delta))
                }
                try await libraryStore.upsertBook(latestBook)

                // 增量即时刷新单本角标，无需苦等整轮结束
                if let idx = books.firstIndex(where: { $0.bookUrl == latestBook.bookUrl }) {
                    books[idx] = latestBook
                } else if let idx = privateBooks.firstIndex(where: { $0.bookUrl == latestBook.bookUrl }) {
                    privateBooks[idx] = latestBook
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

    static func scheduleShelfRefreshBackgroundTask() {
        #if canImport(BackgroundTasks) && !targetEnvironment(simulator)
        let req = BGAppRefreshTaskRequest(identifier: shelfRefreshTaskIdentifier)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 45 * 60)
        try? BGTaskScheduler.shared.submit(req)
        #endif
    }

    func requestUpdateNotificationAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
        return granted
    }

    func handleBackgroundShelfRefresh() async -> Int {
        let before = Set((books + privateBooks).filter { $0.unreadUpdateCount == 0 }.map(\.bookUrl))
        let count = await checkBookUpdates()
        if count > 0, UserDefaults.standard.bool(forKey: "pureread.notifyBookUpdates") {
            let newlyUpdated = books.filter { $0.unreadUpdateCount > 0 && before.contains($0.bookUrl) }
            let sample = (newlyUpdated.isEmpty ? books.filter { $0.unreadUpdateCount > 0 } : newlyUpdated)
                .prefix(2)
                .map { "《\($0.name)》" }
                .joined(separator: "、")
            let content = UNMutableNotificationContent()
            content.title = "纯阅追更提醒"
            content.body = sample.isEmpty
                ? "书架上有 \(count) 本追更书籍更新了新章节"
                : "\(sample)\(count > 2 ? " 等 \(count) 本书" : "")更新了最新章节"
            content.sound = .default
            let req = UNNotificationRequest(
                identifier: "pureread.shelf-update.\(Int(Date().timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(req)
        }
        return count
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
        if url.isFileURL && url.pathExtension.lowercased() == "json" {
            do {
                let data = try PureReadLocalBookStore.readCoordinatedData(from: url)
                let raw = String(decoding: data, as: UTF8.self)
                let msg = try await importConfigJSON(raw)
                Toast.show(msg)
            } catch {
                Toast.show("导入 JSON 配置失败：\(error.localizedDescription)", kind: .warning)
            }
            return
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

    /// 安全模式：关闭自动恢复上次阅读并重置高风险渲染/净化偏好，避免启动即复现崩溃。
    func applySafeModeSettingsReset() {
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: "pureread.restoreLastReadingOnLaunch")
        defaults.set(false, forKey: "pureread.autoRefreshShelfOnLaunch")
        defaults.set("覆盖", forKey: "pureread.pageMode")
        defaults.set(false, forKey: "pureread.enableReplaceRules")
        autoPrefetchUpdatesOnWiFi = false
    }

    /// 安全模式：暂停全部后台下载任务。
    func cancelAllBackgroundDownloadsForSafeMode() async {
        for url in Array(downloadSnapshots.keys) {
            await downloadManager.cancel(bookUrl: url)
        }
        downloadSnapshots.removeAll()
    }

    /// 安全模式：清理临时阅读缓存与网络缓存（保留书架、进度、划线与已离线章节）。
    func clearTemporaryCachesForSafeMode() async {
        await chapterCacheStore.clearTemporaryCache()
        URLCache.shared.removeAllCachedResponses()
    }

    /// 退出安全模式并进入正常主界面。
    func exitSafeMode() {
        PureReadCrashReporter.shared.exitSafeModeAndResetHealth()
        isInSafeMode = false
    }

    func clearFinishedDownloads() {
        downloadSnapshots = downloadSnapshots.filter { _, snap in
            snap.state == .running || snap.state == .paused
        }
    }

    private static func isICloudSyncEnabled() -> Bool {
        UserDefaults.standard.object(forKey: "pureread.icloudSyncEnabled") as? Bool ?? true
    }

    private static func isWebDAVAutoSyncEnabled() -> Bool {
        UserDefaults.standard.bool(forKey: "pureread.webdavAutoSyncProgress")
    }

    private func applyMergedProgressRecords(_ merged: [PureReadProgressSyncRecord]) async -> Int {
        let allShelfBooks = books + privateBooks
        var updatedLocalCount = 0
        for rec in merged {
            guard let existing = allShelfBooks.first(where: { rec.matchesBook($0) }) else { continue }
            let localDate = existing.lastReadAt ?? existing.addedAt
            let shouldApplyRemote: Bool
            if rec.updatedAt != localDate {
                shouldApplyRemote = rec.updatedAt > localDate
            } else if rec.chapterIndex != existing.currentChapterIndex {
                shouldApplyRemote = rec.chapterIndex > existing.currentChapterIndex
            } else {
                shouldApplyRemote = rec.chapterPosition > existing.chapterPositionForSync
            }
            if shouldApplyRemote {
                try? await libraryStore.updateReadingProgress(
                    bookUrl: existing.bookUrl,
                    chapterIndex: rec.chapterIndex,
                    chapterPosition: rec.chapterPosition,
                    chapterTitle: rec.chapterTitle,
                    readAt: rec.updatedAt
                )
                updatedLocalCount += 1
            }
        }
        return updatedLocalCount
    }

    @discardableResult
    func syncICloudProgressNow(showToast: Bool = false) async -> Int {
        guard !isSyncingICloud else { return 0 }
        isSyncingICloud = true
        defer { isSyncingICloud = false }

        let allShelfBooks = books + privateBooks
        let res = await syncCoordinator.syncProgressWithICloud(localBooks: allShelfBooks)
        let updatedLocalCount = await applyMergedProgressRecords(res.merged)
        if updatedLocalCount > 0 || showToast {
            await reloadAll()
        }
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        UserDefaults.standard.set(df.string(from: Date()), forKey: "pureread.icloudLastSyncText")
        if showToast {
            Toast.show("iCloud 进度同步完成")
        }
        return res.pushed
    }

    @discardableResult
    func syncWebDAVProgressNow(showToast: Bool = false) async throws -> Int {
        guard !isSyncingWebDAVProgress else { return 0 }
        isSyncingWebDAVProgress = true
        defer { isSyncingWebDAVProgress = false }

        let account = await syncCoordinator.loadWebDAVAccount()
        guard !account.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return 0
        }
        let allShelfBooks = books + privateBooks
        let res = try await syncCoordinator.syncProgressWithWebDAV(account: account, localBooks: allShelfBooks)
        let updatedLocalCount = await applyMergedProgressRecords(res.merged)
        if updatedLocalCount > 0 || showToast {
            await reloadAll()
        }
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        UserDefaults.standard.set(df.string(from: Date()), forKey: "pureread.webdavLastSyncText")
        if showToast {
            Toast.show("WebDAV 进度同步完成")
        }
        return res.pushed
    }

    func buildBackupPayload() async -> PureReadBackupPayload {
        let defaults = UserDefaults.standard
        let includeLocal = defaults.object(forKey: "pureread.backupIncludeLocalBooks") as? Bool ?? true
        let includeSecrets = defaults.bool(forKey: "pureread.backupIncludeSecrets")
        let allBooks = books + privateBooks
        let exportedBooks = includeLocal ? allBooks : allBooks.filter { !$0.isLocal }
        let highlights = (try? await highlightStore.allHighlights()) ?? []
        let bookmarks = (try? await libraryStore.loadBookmarks()) ?? []
        let sessions = await statsStore.loadSessions()
        let bookGroupsJSON = defaults.string(forKey: Self.bookGroupsStorageKey)
        let pronunciationRulesJSON = defaults.string(forKey: "pureread.pronunciationRulesJSON")

        let aiCfg = await aiService.loadConfig()
        let settings = PureReadRestoredSettings(
            fontSize: defaults.object(forKey: "pureread.fontSize") as? Double,
            lineSpacing: defaults.object(forKey: "pureread.lineSpacing") as? Double,
            paragraphSpacing: defaults.object(forKey: "pureread.paragraphSpacing") as? Double,
            horizontalPadding: defaults.object(forKey: "pureread.horizontalPadding") as? Double,
            showHeader: defaults.object(forKey: "pureread.showHeader") as? Bool,
            showFooter: defaults.object(forKey: "pureread.showFooter") as? Bool,
            readerTheme: defaults.string(forKey: "pureread.theme"),
            paperTexture: defaults.string(forKey: "pureread.paperTexture"),
            pageMode: defaults.string(forKey: "pureread.pageMode"),
            volumeKeyEnabled: defaults.object(forKey: ReaderVolumeKeyController.enabledStorageKey) as? Bool,
            defaultTTSEngineID: defaultTTSEngine?.id,
            aiBaseURL: aiCfg.baseURL.isEmpty ? nil : aiCfg.baseURL,
            aiModel: aiCfg.model.isEmpty ? nil : aiCfg.model,
            aiReasoningEffort: aiCfg.reasoningEffort.isEmpty ? nil : aiCfg.reasoningEffort,
            aiFeatureOverrides: aiCfg.featureOverrides.isEmpty ? nil : aiCfg.featureOverrides
        )

        var secrets: [Int64: String] = [:]
        var sourceAuthData: Data? = nil
        if includeSecrets {
            for eng in ttsEngines {
                if let key = await ttsConfigStore.loadAPIKey(forEngineId: eng.id), !key.isEmpty {
                    secrets[eng.id] = key
                }
            }
            sourceAuthData = PureReadSourceAuthStore.shared.exportSnapshotsData()
        }

        var localBookChapters: [PureReadChapter] = []
        var localBookFiles: [String: Data] = [:]
        if includeLocal {
            let localTargets = exportedBooks.filter(\.isLocal)
            for lb in localTargets {
                if let chs = try? await libraryStore.loadChapters(bookUrl: lb.bookUrl), !chs.isEmpty {
                    localBookChapters.append(contentsOf: chs)
                }
            }
            localBookFiles = await localBookStore.exportBookAssets(for: Set(localTargets.map(\.bookUrl)))
        }
        let aiInsightFiles = Self.exportAIInsightFiles()

        return PureReadBackupPayload(
            books: exportedBooks,
            sources: sources,
            sourceSubscriptions: sourceManager.subscriptions,
            sourceSubscriptionMemberships: sourceManager.memberships,
            sourceLocalStates: Array(sourceManager.localStates.values),
            replaceRules: replaceRules,
            ttsEngines: ttsEngines,
            highlights: highlights,
            bookmarks: bookmarks,
            readingSessions: sessions,
            restoredSettings: settings,
            bookGroupsJSON: bookGroupsJSON,
            pronunciationRulesJSON: pronunciationRulesJSON,
            ttsSecrets: secrets,
            localBookChapters: localBookChapters,
            localBookFiles: localBookFiles,
            aiInsightFiles: aiInsightFiles,
            sourceAuthData: sourceAuthData,
            includeSecrets: includeSecrets
        )
    }

    private static var aiInsightsRootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PureReadAIInsights", isDirectory: true)
    }

    private static func exportAIInsightFiles() -> [String: Data] {
        let root = aiInsightsRootDirectory
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [:] }
        var out: [String: Data] = [:]
        let prefix = root.standardizedFileURL.path + "/"
        for case let fileURL as URL in enumerator {
            let std = fileURL.standardizedFileURL.path
            guard std.hasPrefix(prefix),
                  (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let rel = String(std.dropFirst(prefix.count))
            guard !rel.isEmpty, !rel.contains("..") else { continue }
            if let data = try? Data(contentsOf: fileURL) {
                out[rel] = data
            }
        }
        return out
    }

    private static func restoreAIInsightFiles(_ files: [String: Data]) {
        guard !files.isEmpty else { return }
        let root = aiInsightsRootDirectory
        let fm = FileManager.default
        for (rel, data) in files {
            let clean = rel.replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let parts = clean.split(separator: "/")
            guard !parts.isEmpty, !parts.contains("..") else { continue }
            var dest = root
            for part in parts { dest.appendPathComponent(String(part)) }
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: dest, options: .atomic)
        }
    }

    @discardableResult
    func restoreBackupPayload(_ payload: PureReadBackupPayload) async -> String {
        if !payload.localBookFiles.isEmpty {
            await localBookStore.restoreBookAssets(payload.localBookFiles)
        }
        if !payload.aiInsightFiles.isEmpty {
            Self.restoreAIInsightFiles(payload.aiInsightFiles)
        }
        if let authData = payload.sourceAuthData, !authData.isEmpty {
            PureReadSourceAuthStore.shared.importSnapshotsData(authData)
        }

        var restoredBookCount = 0
        var skippedGhostLocalCount = 0
        for book in payload.books {
            if book.isLocal {
                let hasLocalAssets = await localBookStore.hasPersistedContent(bookUrl: book.bookUrl)
                let alreadyInDB = (try? await libraryStore.loadBook(bookUrl: book.bookUrl)) != nil
                if !hasLocalAssets && !alreadyInDB {
                    skippedGhostLocalCount += 1
                    continue
                }
            }
            var mergedBook = book
            if let local = try? await libraryStore.loadBook(bookUrl: book.bookUrl) {
                let localDate = local.lastReadAt ?? .distantPast
                let incomingDate = book.lastReadAt ?? .distantPast
                let localHasNewerProgress: Bool
                if localDate != incomingDate {
                    localHasNewerProgress = localDate > incomingDate
                } else if local.currentChapterIndex != book.currentChapterIndex {
                    localHasNewerProgress = local.currentChapterIndex > book.currentChapterIndex
                } else {
                    localHasNewerProgress = local.currentChapterPosition > book.currentChapterPosition
                }
                if localHasNewerProgress {
                    mergedBook.currentChapterIndex = local.currentChapterIndex
                    mergedBook.currentChapterPosition = local.currentChapterPosition
                    mergedBook.currentChapterTitle = local.currentChapterTitle
                    mergedBook.epubLocatorJSON = local.epubLocatorJSON
                    mergedBook.lastReadAt = local.lastReadAt
                    if local.status == .finished || (local.status == .reading && mergedBook.status == .unread) {
                        mergedBook.status = local.status
                    }
                }
                if local.totalChapters > mergedBook.totalChapters {
                    mergedBook.totalChapters = local.totalChapters
                    if let localLatest = local.latestChapterTitle, !localLatest.isEmpty {
                        mergedBook.latestChapterTitle = localLatest
                    }
                }
            }
            try? await libraryStore.upsertBook(mergedBook)
            restoredBookCount += 1
        }
        if !payload.localBookChapters.isEmpty {
            let grouped = Dictionary(grouping: payload.localBookChapters, by: \.bookUrl)
            for (bUrl, chs) in grouped {
                let existingCount = (try? await libraryStore.loadChapters(bookUrl: bUrl).count) ?? 0
                if existingCount == 0 {
                    let sorted = chs.sorted { $0.index < $1.index }
                    try? await libraryStore.replaceChapters(sorted, forBookUrl: bUrl)
                }
            }
        }
        if !payload.sources.isEmpty {
            try? await libraryStore.importStandaloneSources(payload.sources, respectLocalModifications: false)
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
        }
        for (engineID, secret) in payload.ttsSecrets where !secret.isEmpty {
            try? await ttsConfigStore.saveAPIKey(secret, forEngineId: engineID)
        }
        for hl in payload.highlights {
            try? await highlightStore.upsert(hl)
        }
        for bm in payload.bookmarks {
            try? await libraryStore.upsertBookmark(bm)
        }
        if !payload.readingSessions.isEmpty {
            await statsStore.mergeImportedSessions(payload.readingSessions)
        }
        var restoredGroupCount = 0
        if let groupsRaw = payload.bookGroupsJSON,
           let groupData = groupsRaw.data(using: .utf8),
           let incomingGroups = try? JSONDecoder().decode([PureReadBookGroup].self, from: groupData),
           !incomingGroups.isEmpty {
            var mergedByID = Dictionary(
                Self.loadStoredBookGroups().map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for group in incomingGroups {
                mergedByID[group.id] = group
            }
            let mergedList = Array(mergedByID.values).sorted { $0.sortOrder < $1.sortOrder }
            if let encoded = try? JSONEncoder().encode(mergedList),
               let encodedStr = String(data: encoded, encoding: .utf8) {
                UserDefaults.standard.set(encodedStr, forKey: Self.bookGroupsStorageKey)
                restoredGroupCount = incomingGroups.count
            }
        }
        var restoredPronunciationCount = 0
        if let pronRaw = payload.pronunciationRulesJSON,
           let pronData = pronRaw.data(using: .utf8),
           let incomingRules = try? JSONDecoder().decode([PureReadPronunciationRule].self, from: pronData),
           !incomingRules.isEmpty {
            var existingRules = PureReadPronunciationStore.load()
            var seenIDs = Set(existingRules.map(\.id))
            var seenKeys = Set(existingRules.map { "\($0.original)\u{001F}\($0.replacement)\u{001F}\($0.bookScope)" })
            for rule in incomingRules {
                let key = "\(rule.original)\u{001F}\(rule.replacement)\u{001F}\(rule.bookScope)"
                if seenIDs.contains(rule.id) {
                    if let idx = existingRules.firstIndex(where: { $0.id == rule.id }) {
                        existingRules[idx] = rule
                    }
                } else if !seenKeys.contains(key) {
                    existingRules.append(rule)
                    seenIDs.insert(rule.id)
                    seenKeys.insert(key)
                }
            }
            PureReadPronunciationStore.save(existingRules)
            restoredPronunciationCount = incomingRules.count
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
                if let overrides = s.aiFeatureOverrides { aiCfg.featureOverrides = overrides }
                try? await aiService.saveConfig(aiCfg)
            }
        }
        await reloadAll()

        var parts: [String] = []
        if restoredBookCount > 0 { parts.append("\(restoredBookCount) 本书") }
        if skippedGhostLocalCount > 0 { parts.append("跳过 \(skippedGhostLocalCount) 本无源文件的旧本地书记录") }
        if !payload.aiInsightFiles.isEmpty { parts.append("AI 伴读笔记") }
        if !payload.sources.isEmpty { parts.append("\(payload.sources.count) 条书源") }
        if !payload.sourceSubscriptions.isEmpty { parts.append("\(payload.sourceSubscriptions.count) 个书源订阅") }
        if !payload.replaceRules.isEmpty { parts.append("\(payload.replaceRules.count) 条净化规则") }
        if !payload.highlights.isEmpty { parts.append("\(payload.highlights.count) 条划线") }
        if !payload.bookmarks.isEmpty { parts.append("\(payload.bookmarks.count) 条书签") }
        if restoredGroupCount > 0 { parts.append("\(restoredGroupCount) 个分组") }
        if restoredPronunciationCount > 0 { parts.append("\(restoredPronunciationCount) 条纠音规则") }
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

    /// 移出书架并放入「最近删除」回收站（30 天内可无损恢复书籍、进度、书签、缓存与本地文件）。
    func deleteBook(_ book: PureReadBook) async {
        do {
            await downloadManager.cancel(bookUrl: book.bookUrl)
            downloadSnapshots.removeValue(forKey: book.bookUrl)
            if audioController.activeBook?.bookUrl == book.bookUrl {
                audioController.stop()
            }
            let moved = try await libraryStore.softDeleteBook(bookUrl: book.bookUrl)
            if !moved {
                await permanentlyRemovePhysicalBookAssets(book)
                try await libraryStore.deleteBook(bookUrl: book.bookUrl)
            }
            await reloadAll()
        } catch {
            statusBanner = "删除书籍失败：\(error.localizedDescription)"
        }
    }

    /// 从「最近删除」恢复单本书籍到原书架。
    @discardableResult
    func restoreDeletedBook(_ record: PureReadDeletedBookRecord) async -> Bool {
        do {
            let restored = try await libraryStore.restoreDeletedBook(bookUrl: record.book.bookUrl)
            await reloadAll()
            return restored != nil
        } catch {
            statusBanner = "恢复书籍失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 恢复回收站全部书籍（默认含私密书籍；未解锁私密回收站时传 `includePrivate: false` 仅恢复普通书籍）。
    func restoreAllDeletedBooks(includePrivate: Bool = true) async -> Int {
        let targets = recentlyDeletedBooks.filter { includePrivate || !$0.book.isPrivate }
        var count = 0
        for item in targets {
            if (try? await libraryStore.restoreDeletedBook(bookUrl: item.book.bookUrl)) != nil {
                count += 1
            }
        }
        await reloadAll()
        return count
    }

    /// 从「最近删除」彻底销毁单本书籍及其本地文件、缓存与伴读数据。
    func permanentlyDeleteFromTrash(_ record: PureReadDeletedBookRecord) async {
        do {
            _ = try await libraryStore.permanentlyDeleteFromTrash(bookUrl: record.book.bookUrl)
            await permanentlyRemovePhysicalBookAssets(record.book)
            await reloadAll()
        } catch {
            statusBanner = "彻底删除失败：\(error.localizedDescription)"
        }
    }

    /// 清空「最近删除」回收站（未解锁私密回收站时传 `includePrivate: false` 仅清空普通书籍）。
    func emptyRecentlyDeletedBooks(includePrivate: Bool = true) async {
        let targets = recentlyDeletedBooks.filter { includePrivate || !$0.book.isPrivate }
        for item in targets {
            _ = try? await libraryStore.permanentlyDeleteFromTrash(bookUrl: item.book.bookUrl)
            await permanentlyRemovePhysicalBookAssets(item.book)
        }
        await reloadAll()
    }

    private func purgeExpiredDeletedBooks() async {
        let cutoff = Date().addingTimeInterval(-TimeInterval(PureReadDeletedBookRecord.retentionDays * 86_400))
        guard let expired = try? await libraryStore.purgeExpiredDeletedBooks(olderThan: cutoff), !expired.isEmpty else {
            return
        }
        for book in expired {
            await permanentlyRemovePhysicalBookAssets(book)
        }
        await reloadAll()
    }

    private func permanentlyRemovePhysicalBookAssets(_ book: PureReadBook) async {
        let canonicalKey = PureReadAIService.canonicalBookKey(
            bookName: book.name,
            author: book.author,
            fallbackBookUrl: book.bookUrl
        )
        let activeBooks = books + privateBooks + recentlyDeletedBooks.map(\.book)
        let hasOtherSourceCopy = activeBooks.contains { other in
            other.bookUrl != book.bookUrl && PureReadAIService.canonicalBookKey(
                bookName: other.name,
                author: other.author,
                fallbackBookUrl: other.bookUrl
            ) == canonicalKey
        }
        await chapterCacheStore.removeDownloads(bookUrl: book.bookUrl)
        await localBookStore.deleteBookContent(bookUrl: book.bookUrl)
        if !hasOtherSourceCopy {
            await companionEngine.pauseNotesBackfill(bookKey: canonicalKey)
            await companionEngine.store.deleteBook(bookKey: canonicalKey)
            audioController.removeSpeechSettings(for: canonicalKey)
        }
    }

    /// 清空单本书的 AI 伴读数据（书籍类型、章节笔记），保留阅读进度、书签、划线与下载正文。
    func resetBookAIData(book: PureReadBook) async {
        await companionEngine.pauseNotesBackfill(bookKey: Self.companionBookKey(for: book))
        await companionEngine.store.deleteBook(bookKey: Self.companionBookKey(for: book))
    }

    /// 清空全部书籍的 AI 伴读数据（不影响 AI 接口配置与用量账本）。
    func resetAllBooksAIData() async throws {
        await companionEngine.pauseAllNotesBackfills()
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

    /// 换源成功后平滑迁移划线、书签、已读章记录并按新目录重映射章节索引，随后清理旧源孤儿缓存（AI 伴读数据按书名+作者归档，无需迁移）。
    func migrateBookMetadataAfterSourceSwitch(
        from oldBookUrl: String,
        to newBookUrl: String,
        bookName: String? = nil,
        author: String? = nil,
        newChapters: [PureReadChapter] = []
    ) async {
        guard oldBookUrl != newBookUrl else { return }

        let oldChapters = (try? await libraryStore.loadChapters(bookUrl: oldBookUrl)) ?? []
        let oldTitleByIndex = Dictionary(
            oldChapters.map { ($0.index, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )

        func remapChapter(oldIndex: Int, oldTitle: String?) -> (index: Int, matchedTitle: String?) {
            guard !newChapters.isEmpty else { return (oldIndex, nil) }
            let lookupTitle: String? = {
                if let t = oldTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    return t
                }
                return oldTitleByIndex[oldIndex]
            }()
            if let matchedOffset = Self.strictMatchAlternativeChapterIndex(
                oldIndex: oldIndex,
                oldTitle: lookupTitle,
                newChapters: newChapters
            ), newChapters.indices.contains(matchedOffset) {
                let target = newChapters[matchedOffset]
                return (target.index, target.title)
            }
            let clampedOffset = min(max(0, oldIndex), newChapters.count - 1)
            return (newChapters[clampedOffset].index, nil)
        }

        // 1. 迁移划线与批注（重映射章节索引）
        if let oldHighlights = try? await highlightStore.highlights(forBookUrl: oldBookUrl), !oldHighlights.isEmpty {
            for var hl in oldHighlights {
                let oldID = hl.id
                let mapped = remapChapter(oldIndex: hl.chapterIndex, oldTitle: hl.chapterTitle)
                hl.bookUrl = newBookUrl
                hl.chapterIndex = mapped.index
                if let matchedTitle = mapped.matchedTitle {
                    hl.chapterTitle = matchedTitle
                }
                try? await highlightStore.upsert(hl)
                try? await highlightStore.delete(id: oldID, bookUrl: oldBookUrl)
            }
        }
        // 2. 迁移书签（重映射章节索引并更新 book_url）
        if let oldBookmarks = try? await libraryStore.loadBookmarks(bookUrl: oldBookUrl), !oldBookmarks.isEmpty {
            for var bm in oldBookmarks {
                let mapped = remapChapter(oldIndex: bm.chapterIndex, oldTitle: bm.chapterTitle)
                bm.bookUrl = newBookUrl
                bm.chapterIndex = mapped.index
                if let matchedTitle = mapped.matchedTitle {
                    bm.chapterTitle = matchedTitle
                }
                try? await libraryStore.upsertBookmark(bm)
            }
        }
        // 3. 迁移已读章节集合（重映射至新目录章节索引）
        let oldRead = await chapterCacheStore.readIndices(bookUrl: oldBookUrl)
        for idx in oldRead {
            let mapped = remapChapter(oldIndex: idx, oldTitle: oldTitleByIndex[idx])
            await chapterCacheStore.markChapterRead(bookUrl: newBookUrl, chapterIndex: mapped.index)
        }
        // 4. 清理旧源下载目录，避免产生孤儿缓存
        await chapterCacheStore.removeDownloads(bookUrl: oldBookUrl)
    }

    func togglePin(_ book: PureReadBook) async {
        var copy = book
        copy.isPinned.toggle()
        await upsertBook(copy)
    }

    /// 智能识别并导入 JSON 配置文件（支持书源、正文净化规则、在线朗读 TTS 引擎）。
    func importConfigJSON(_ rawJSON: String) async throws -> String {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            throw PureReadRuleError.invalidJSON("输入内容为空")
        }

        // 1. 优先尝试解析书源（含 bookSourceUrl 字段）
        if let parsed = try? PureReadSourceSubscriptionService.decodeSourcesLenient(from: data),
           !parsed.sources.isEmpty {
            try await libraryStore.importStandaloneSources(parsed.sources)
            await reloadAll()
            PureReadDiagnostics.shared.record(.info, category: "sources", message: "导入书源 \(parsed.sources.count) 条")
            return "已导入 \(parsed.sources.count) 条书源"
        }

        // 2. 尝试解析正文净化规则（PureRead 原生格式或通用 replaceRule JSON）
        if let jsonObj = try? JSONSerialization.jsonObject(with: data) {
            let rawItems: [[String: Any]] = (jsonObj as? [[String: Any]]) ?? ((jsonObj as? [String: Any]).map { [$0] } ?? [])
            if !rawItems.isEmpty {
                let looksLikeReplaceRules = rawItems.contains { item in
                    (item["pattern"] as? String)?.isEmpty == false && item["bookSourceUrl"] == nil && item["urlTemplate"] == nil
                }
                if looksLikeReplaceRules {
                    var decodedRules: [PureReadReplaceRule] = []
                    if let native = try? JSONDecoder().decode([PureReadReplaceRule].self, from: data), !native.isEmpty {
                        decodedRules = native
                    } else if let single = try? JSONDecoder().decode(PureReadReplaceRule.self, from: data) {
                        decodedRules = [single]
                    } else {
                        let baseID = Int64(Date().timeIntervalSince1970 * 1000)
                        for (idx, item) in rawItems.enumerated() {
                            guard let pattern = item["pattern"] as? String, !pattern.isEmpty else { continue }
                            let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "导入规则 \(idx + 1)"
                            let replacement = (item["replacement"] as? String) ?? ""
                            let isRegex = (item["isRegex"] as? Bool) ?? true
                            let isEnabled = (item["isEnabled"] as? Bool) ?? true
                            let id = (item["id"] as? Int64) ?? (item["id"] as? NSNumber)?.int64Value ?? (baseID + Int64(idx))
                            decodedRules.append(PureReadReplaceRule(
                                id: id,
                                name: name,
                                group: item["group"] as? String,
                                pattern: pattern,
                                replacement: replacement,
                                isRegex: isRegex,
                                scope: item["scope"] as? String,
                                scopeTitle: (item["scopeTitle"] as? Bool) ?? false,
                                scopeContent: (item["scopeContent"] as? Bool) ?? true,
                                isEnabled: isEnabled,
                                sortOrder: (item["sortOrder"] as? Int) ?? (item["order"] as? Int) ?? idx
                            ))
                        }
                    }
                    if !decodedRules.isEmpty {
                        try await libraryStore.upsertReplaceRules(decodedRules)
                        await reloadAll()
                        PureReadDiagnostics.shared.record(.info, category: "import", message: "导入净化规则 \(decodedRules.count) 条")
                        return "已导入 \(decodedRules.count) 条净化规则"
                    }
                }

                // 3. 尝试解析在线朗读 TTS 配置（PureRead 原生格式或通用 httpTTS JSON）
                let looksLikeTTS = rawItems.contains { item in
                    let hasURL = ((item["urlTemplate"] as? String)?.isEmpty == false)
                        || ((item["url"] as? String)?.isEmpty == false)
                    let hasName = (item["name"] as? String)?.isEmpty == false
                    return hasURL && hasName && item["bookSourceUrl"] == nil
                }
                if looksLikeTTS {
                    var engines: [PureReadTTSEngineConfig] = []
                    if let native = try? JSONDecoder().decode([PureReadTTSEngineConfig].self, from: data), !native.isEmpty {
                        engines = native
                    } else if let single = try? JSONDecoder().decode(PureReadTTSEngineConfig.self, from: data) {
                        engines = [single]
                    } else {
                        let baseID = Int64(Date().timeIntervalSince1970 * 1000)
                        for (idx, item) in rawItems.enumerated() {
                            guard let name = item["name"] as? String, !name.isEmpty,
                                  let rawURL = (item["urlTemplate"] as? String) ?? (item["url"] as? String), !rawURL.isEmpty else {
                                continue
                            }
                            let id = (item["id"] as? Int64) ?? (item["id"] as? NSNumber)?.int64Value ?? (baseID + Int64(idx))
                            engines.append(PureReadTTSEngineConfig(
                                id: id,
                                name: name,
                                urlTemplate: PureReadHttpTTSService.normalizeEndpoint(rawURL),
                                headerJSON: (item["headerJSON"] as? String) ?? (item["header"] as? String),
                                contentType: item["contentType"] as? String,
                                voiceID: item["voiceID"] as? String,
                                isDefault: (item["isDefault"] as? Bool) ?? false
                            ))
                        }
                    }
                    if !engines.isEmpty {
                        for (idx, engine) in engines.enumerated() {
                            try await ttsConfigStore.saveEngine(engine, setAsDefault: engine.isDefault || (ttsEngines.isEmpty && idx == 0))
                        }
                        await reloadAll()
                        PureReadDiagnostics.shared.record(.info, category: "import", message: "导入朗读服务 \(engines.count) 个")
                        return "已导入 \(engines.count) 个朗读服务"
                    }
                }
            }
        }

        throw PureReadRuleError.invalidJSON("未识别为有效的书源、净化规则或在线朗读 JSON")
    }

    @discardableResult
    func importLocalFile(at url: URL) async -> Bool {
        do {
            let data = try PureReadLocalBookStore.readCoordinatedData(from: url)
            let ext = url.pathExtension.lowercased()
            let title = url.deletingPathExtension().lastPathComponent
            let isPKZip = data.count >= 4
                && data[data.startIndex] == 0x50
                && data[data.startIndex + 1] == 0x4B
                && (data[data.startIndex + 2] == 0x03 || data[data.startIndex + 2] == 0x05)

            // 1. 单独导入 .json（书源 / 净化规则 / 在线朗读配置）
            if ext == "json" {
                let rawJSON = PureReadTextDecoder.decode(data: data)
                let summary = try await importConfigJSON(rawJSON)
                statusBanner = summary
                Toast.show(summary)
                return true
            }

            // 2. 智能识别 .zip：备份归档 -> 书源归档 -> 电子书/漫画压缩包（支持多本）
            if ext == "zip" || (ext.isEmpty && isPKZip) {
                if PureReadBackupArchiver.isBackupArchive(data) {
                    let payload = try PureReadBackupArchiver.importZIP(data)
                    let summary = await restoreBackupPayload(payload)
                    PureReadDiagnostics.shared.record(.info, category: "import", message: summary)
                    statusBanner = summary
                    Toast.show(summary)
                    return true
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
                            return true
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
            guard !importedList.isEmpty else {
                statusBanner = "导入失败：未解析出可导入内容"
                Toast.show("导入失败：未解析出可导入内容", kind: .warning)
                return false
            }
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
            return true
        } catch {
            PureReadDiagnostics.shared.record(.error, category: "import", message: error.localizedDescription)
            statusBanner = "导入失败：\(error.localizedDescription)"
            Toast.show("导入失败：\(error.localizedDescription)", kind: .warning)
            return false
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

    /// 跨源自动补洞：对指定书籍下载失败的章节，从同书备选启用书源并发拉取目录并严格匹配后补抓缺失章节。
    @discardableResult
    func healBookDownload(bookUrl: String) async -> (healed: Int, remaining: Int) {
        guard let snap = await downloadManager.snapshot(for: bookUrl), !snap.failedChapters.isEmpty else {
            return (0, 0)
        }
        let book = books.first(where: { $0.bookUrl == bookUrl }) ?? privateBooks.first(where: { $0.bookUrl == bookUrl })
        guard let book, !book.isLocal else { return (0, snap.failedCount) }

        let altSources = sources.filter { $0.enabled && $0.bookSourceUrl != book.origin && !($0.searchUrl ?? "").isEmpty }
        guard !altSources.isEmpty else { return (0, snap.failedCount) }

        // 流式搜寻备选书源候选：严格校验归一化书名与作者，拒绝同名不同作者书籍
        let targetTitle = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normTargetTitle = Self.normalizeComparableTitle(targetTitle)
        let normTargetAuthor = Self.normalizeComparableAuthor(book.author)
        let targetMergeKey = PureReadSearchAggregator<PureReadSearchResult>.mergeKey(title: book.name, author: book.author)
        guard !normTargetTitle.isEmpty else { return (0, snap.failedCount) }

        var verifiedAuthorHits: [PureReadSearchResult] = []
        var exactTitleFallbackHits: [PureReadSearchResult] = []
        var seenSourceIDs: Set<String> = []
        let stream = sourceService.searchStream(
            keyword: targetTitle,
            page: 1,
            sources: altSources,
            maxConcurrency: min(8, searchConcurrency),
            perSourceTimeoutSeconds: 8
        )
        for await outcome in stream {
            var bestAuthorVerified: PureReadSearchResult?
            var bestExactTitleOnly: PureReadSearchResult?
            for hit in outcome.payload {
                let hitTitle = Self.normalizeComparableTitle(hit.title)
                guard !hitTitle.isEmpty else { continue }
                let exactTitle = hitTitle == normTargetTitle
                let hitAuthor = Self.normalizeComparableAuthor(hit.author)
                let sameMergeKey = PureReadSearchAggregator<PureReadSearchResult>.mergeKey(title: hit.title, author: hit.author) == targetMergeKey

                if !normTargetAuthor.isEmpty {
                    if !hitAuthor.isEmpty {
                        let minAuthorLen = min(hitAuthor.count, normTargetAuthor.count)
                        let authorMatches = hitAuthor == normTargetAuthor
                            || (minAuthorLen >= 2 && (hitAuthor.contains(normTargetAuthor) || normTargetAuthor.contains(hitAuthor)))
                        guard authorMatches else { continue }
                        if sameMergeKey || exactTitle {
                            bestAuthorVerified = hit
                            break
                        }
                    } else if exactTitle {
                        if bestExactTitleOnly == nil { bestExactTitleOnly = hit }
                    }
                } else if exactTitle {
                    bestAuthorVerified = hit
                    break
                }
            }

            if let hit = bestAuthorVerified, seenSourceIDs.insert(hit.sourceID).inserted {
                verifiedAuthorHits.append(hit)
            } else if let hit = bestExactTitleOnly, seenSourceIDs.insert(hit.sourceID).inserted {
                exactTitleFallbackHits.append(hit)
            }
            if verifiedAuthorHits.count >= 4 { break }
        }
        let candidateHits = verifiedAuthorHits + exactTitleFallbackHits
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
        let tocs = altTOCs

        _ = await downloadManager.healFailedChapters(bookUrl: bookUrl) { failedChapter in
            for alt in tocs {
                // 离线补洞仅接受严格匹配章节（标题或章号匹配），绝不按比例猜章写入永久缓存
                guard let matchedIdx = Self.strictMatchAlternativeChapterIndex(
                    oldIndex: failedChapter.index,
                    oldTitle: failedChapter.title,
                    newChapters: alt.chapters
                ), alt.chapters.indices.contains(matchedIdx) else {
                    continue
                }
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
    private nonisolated static let authorPrefixRegex = try? NSRegularExpression(pattern: #"^作\s*者[：:]\s*"#)
    private nonisolated static let volumePrefixRegex = try? NSRegularExpression(
        pattern: #"^第\s*(?:[0-9]{1,5}|[零〇○一二两兩三四五六七八九十百千万萬]{1,12})\s*[卷部集][^\s章节回话幕篇]*\s*"#
    )
    private nonisolated static let explicitChapterNumRegex = try? NSRegularExpression(
        pattern: #"第\s*([0-9]{1,6}|[零〇○一二两兩三四五六七八九十百千万萬]{1,12})\s*[章节回话幕篇]"#
    )
    private nonisolated static let englishChapterNumRegex = try? NSRegularExpression(
        pattern: #"(?i)\bchapter\s*([0-9]{1,6})\b"#
    )
    private nonisolated static let leadingChapterNumRegex = try? NSRegularExpression(
        pattern: #"^\s*([0-9]{1,6})(?:\s*[章节回话幕篇\.、:：\-\s]|$)"#
    )
    private nonisolated static let chapterHeaderStripRegex = try? NSRegularExpression(
        pattern: #"^(?:第\s*(?:[0-9]{1,6}|[零〇○一二两兩三四五六七八九十百千万萬]{1,12})\s*[卷部集]\s*)*(?:第\s*(?:[0-9]{1,6}|[零〇○一二两兩三四五六七八九十百千万萬]{1,12})\s*[章节回话幕篇]|(?i:chapter)\s*[0-9]{1,6}|[0-9]{1,6}\s*[\.、:：\-])\s*"#
    )

    private nonisolated static func stripBracketNoise(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let regex = bracketNoiseRegex {
            let r = NSRange(location: 0, length: (s as NSString).length)
            s = regex.stringByReplacingMatches(in: s, range: r, withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func normalizeComparableTitle(_ raw: String) -> String {
        PureReadCJKFolder.compactNormalized(stripBracketNoise(raw))
    }

    private nonisolated static func normalizeComparableAuthor(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let regex = authorPrefixRegex {
            let r = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: r, withTemplate: "")
        }
        return PureReadCJKFolder.compactNormalized(cleaned)
    }

    /// 解析阿拉伯数字或中文数字（支持 零/〇/○/一~九/两/十/百/千/万 以及纯位值数字串如 "二〇二五"）。
    private nonisolated static func parseChineseOrArabicNumber(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let arabic = Int(trimmed) { return arabic }

        let digitMap: [Character: Int] = [
            "零": 0, "〇": 0, "○": 0,
            "一": 1, "二": 2, "两": 2, "兩": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let unitMap: [Character: Int] = [
            "十": 10, "百": 100, "千": 1000
        ]
        let hasUnits = trimmed.contains { unitMap[$0] != nil || $0 == "万" || $0 == "萬" }
        if !hasUnits {
            var value = 0
            for ch in trimmed {
                guard let d = digitMap[ch] else { return nil }
                value = value * 10 + d
            }
            return value
        }

        var total = 0
        var section = 0
        var number = 0
        var hasNumber = false
        var lastUnit = 0
        var sawZero = false

        for ch in trimmed {
            if let d = digitMap[ch] {
                if d == 0 {
                    sawZero = true
                    number = 0
                    hasNumber = false
                } else {
                    number = d
                    hasNumber = true
                }
            } else if let unit = unitMap[ch] {
                let factor = hasNumber ? number : 1
                section += factor * unit
                number = 0
                hasNumber = false
                lastUnit = unit
                sawZero = false
            } else if ch == "万" || ch == "萬" {
                section += hasNumber ? number : 0
                if section == 0 { section = 1 }
                total += section * 10_000
                section = 0
                number = 0
                hasNumber = false
                lastUnit = 10_000
                sawZero = false
            } else {
                return nil
            }
        }

        if hasNumber {
            if !sawZero && lastUnit >= 100 {
                section += number * (lastUnit / 10)
            } else {
                section += number
            }
        }
        return total + section
    }

    /// 精准提取章节号（优先匹配 `第X章/节/回/话/幕/篇` 或 `Chapter X`，避开 `第1卷` 卷号干扰）。
    private nonisolated static func extractChapterNumber(from rawTitle: String) -> Int? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ns = trimmed as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        if let regex = explicitChapterNumRegex,
           let match = regex.firstMatch(in: trimmed, range: fullRange),
           match.numberOfRanges >= 2 {
            let token = ns.substring(with: match.range(at: 1))
            if let value = parseChineseOrArabicNumber(token) {
                return value
            }
        }
        if let regex = englishChapterNumRegex,
           let match = regex.firstMatch(in: trimmed, range: fullRange),
           match.numberOfRanges >= 2 {
            let token = ns.substring(with: match.range(at: 1))
            if let value = Int(token) {
                return value
            }
        }

        // 兜底匹配纯数字开头的章节标题（如 "25. 风起"），先剥离可能存在的卷号前缀（如 "第1卷 序章" 不会误取 1）
        var stripped = trimmed
        if let volRegex = volumePrefixRegex {
            let r = NSRange(location: 0, length: (stripped as NSString).length)
            stripped = volRegex.stringByReplacingMatches(in: stripped, range: r, withTemplate: "")
        }
        let nsStripped = stripped as NSString
        if let regex = leadingChapterNumRegex,
           let match = regex.firstMatch(in: stripped, range: NSRange(location: 0, length: nsStripped.length)),
           match.numberOfRanges >= 2 {
            let token = nsStripped.substring(with: match.range(at: 1))
            return Int(token)
        }
        return nil
    }

    private nonisolated static func extractNormalizedChapterBodyTitle(from rawTitle: String) -> String {
        var stripped = stripBracketNoise(rawTitle)
        if let regex = chapterHeaderStripRegex {
            let r = NSRange(location: 0, length: (stripped as NSString).length)
            stripped = regex.stringByReplacingMatches(in: stripped, range: r, withTemplate: "")
        }
        return PureReadCJKFolder.compactNormalized(stripped)
    }

    /// 严格章节匹配器（仅在标题或章节号确凿匹配时返回新目录数组下标；无匹配返回 `nil`，绝不按比例盲猜）。
    nonisolated static func strictMatchAlternativeChapterIndex(
        oldIndex: Int,
        oldTitle: String?,
        newChapters: [PureReadChapter]
    ) -> Int? {
        guard !newChapters.isEmpty, let rawOld = oldTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !rawOld.isEmpty else {
            return nil
        }
        let readable = newChapters.enumerated().filter { !$0.element.isVolume }
        let pool = readable.isEmpty ? Array(newChapters.enumerated()) : readable

        let normOld = normalizeComparableTitle(rawOld)
        let oldNum = extractChapterNumber(from: rawOld)
        let oldBody = extractNormalizedChapterBodyTitle(from: rawOld)

        // 1. 完整归一化标题精确匹配
        if !normOld.isEmpty {
            let exact = pool.filter { normalizeComparableTitle($0.element.title) == normOld }
            if let best = exact.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                return best.offset
            }
        }

        // 2. 精确章节号匹配（同时支持阿拉伯数字与中文数字，避开卷号干扰）
        if let oldNum {
            let sameNum = pool.filter { extractChapterNumber(from: $0.element.title) == oldNum }
            if !sameNum.isEmpty {
                if oldBody.count >= 2 {
                    let bodyMatched = sameNum.filter {
                        let candBody = extractNormalizedChapterBodyTitle(from: $0.element.title)
                        return !candBody.isEmpty && (candBody == oldBody || candBody.contains(oldBody) || oldBody.contains(candBody))
                    }
                    if let best = bodyMatched.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                        return best.offset
                    }
                }
                if let best = sameNum.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                    return best.offset
                }
            }
        }

        // 3. 剥离章号后的副标题精确匹配（至少 2 个有效字符，且不得与明确不同的章号冲突）
        if oldBody.count >= 2 {
            let bodyMatches = pool.filter { item in
                let candNum = extractChapterNumber(from: item.element.title)
                if let oldNum, let candNum, oldNum != candNum { return false }
                let candBody = extractNormalizedChapterBodyTitle(from: item.element.title)
                return candBody.count >= 2 && candBody == oldBody
            }
            if let best = bodyMatches.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                return best.offset
            }
        }

        // 4. 包含匹配（要求双方有效字符数均 >= 2，且不得与明确不同的章号冲突）
        if normOld.count >= 2 {
            let containsMatches = pool.filter { item in
                let candNum = extractChapterNumber(from: item.element.title)
                if let oldNum, let candNum, oldNum != candNum { return false }
                let candNorm = normalizeComparableTitle(item.element.title)
                guard candNorm.count >= 2 else { return false }
                return candNorm.contains(normOld) || normOld.contains(candNorm)
            }
            if let best = containsMatches.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                return best.offset
            }
        }

        return nil
    }

    /// 线程安全纯函数章节匹配器（交互换源使用：优先严格匹配标题/章号，无匹配时按阅读比例兜底，且自动跳过卷标题）。
    nonisolated static func matchAlternativeChapterIndex(
        oldIndex: Int,
        oldTotal: Int,
        oldTitle: String?,
        newChapters: [PureReadChapter]
    ) -> Int {
        guard !newChapters.isEmpty else { return 0 }
        if let strict = strictMatchAlternativeChapterIndex(
            oldIndex: oldIndex,
            oldTitle: oldTitle,
            newChapters: newChapters
        ) {
            return strict
        }
        let readable = newChapters.enumerated().filter { !$0.element.isVolume }
        let pool = readable.isEmpty ? Array(newChapters.enumerated()) : readable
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

private extension PureReadBook {
    var chapterPositionForSync: Int { currentChapterPosition }
}

@main
struct PureReadApp: App {
    @StateObject private var container = PureReadAppContainer()

    init() {
        PureReadCrashReporter.shared.start()
        #if canImport(BackgroundTasks)
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: PureReadAppContainer.shelfRefreshTaskIdentifier,
            using: nil
        ) { task in
            guard let appTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            PureReadAppContainer.scheduleShelfRefreshBackgroundTask()
            let refreshJob = Task { @MainActor in
                _ = await PureReadAppContainer.sharedForBackgroundTasks?.handleBackgroundShelfRefresh()
                appTask.setTaskCompleted(success: true)
            }
            appTask.expirationHandler = {
                refreshJob.cancel()
            }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if container.isInSafeMode {
                    PureReadSafeModeView()
                        .environmentObject(container)
                } else {
                    PureReadRootView()
                        .environmentObject(container)
                }
            }
            .preferredColorScheme(container.preferredColorScheme)
            .onOpenURL { url in
                guard !container.isInSafeMode else { return }
                Task { await container.handleIncomingURL(url) }
            }
        }
    }
}
