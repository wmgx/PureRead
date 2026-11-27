import Foundation
import SwiftUI
import PureReadFoundation
import PureReadStorage
import PureReadNetwork
import PureReadSearch
import PureReadModels
import PureReadLibrary
import PureReadRuleEngine

/// 本地书籍章节持久化目录与 TXT/Markdown 自动分章导入器。
public actor PureReadLocalBookStore {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        let root = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PureRead/Books", isDirectory: true)
        self.baseDirectory = root
    }

    public func chapterContentURL(bookKey: String, chapterIndex: Int) -> URL {
        let safeBook = PureReadFTSTokenizer.bookScopeToken(for: bookKey)
        return baseDirectory
            .appendingPathComponent(safeBook, isDirectory: true)
            .appendingPathComponent("chapter-\(chapterIndex).txt")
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
        let safeBook = PureReadFTSTokenizer.bookScopeToken(for: bookUrl)
        let dir = baseDirectory.appendingPathComponent(safeBook, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    /// 导入本地 TXT / Markdown 文件并按常见中英文章节标题规则自动切分。
    public func importTextFile(at url: URL) throws -> (book: PureReadBook, chapters: [PureReadChapter], bodies: [String]) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let rawData = try Data(contentsOf: url)
        let fullText = PureReadTextDecoder.decode(data: rawData)
        let title = url.deletingPathExtension().lastPathComponent
        let bookUrl = "pureread-local://\(UUID().uuidString)/\(title)"

        let split = Self.splitChapters(from: fullText, fallbackTitle: title)
        var chapters: [PureReadChapter] = []
        var bodies: [String] = []
        chapters.reserveCapacity(split.count)
        bodies.reserveCapacity(split.count)

        for (index, item) in split.enumerated() {
            let chapter = PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(index)",
                title: item.title,
                index: index,
                isVolume: false,
                wordCount: "\(item.body.count) 字",
                isRead: false,
                isDownloaded: true
            )
            try saveChapterContent(item.body, bookUrl: bookUrl, chapterIndex: index)
            chapters.append(chapter)
            bodies.append(item.body)
        }

        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地导入",
            kind: .localTXT,
            name: title,
            author: "本地书籍",
            intro: String(fullText.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines),
            wordCount: "\(fullText.count) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return (book, chapters, bodies)
    }

    private static let headingRegex = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:第[零〇一二三四五六七八九十百千万0-9]+[章节卷回部篇节集][^\n]{0,40}|Chapter\s+\d+[^\n]{0,40}|#{1,3}\s+[^\n]{1,60})\s*$"#,
        options: [.caseInsensitive]
    )

    static func splitChapters(from text: String, fallbackTitle: String) -> [(title: String, body: String)] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard let regex = headingRegex else {
            return [(fallbackTitle, normalized)]
        }
        let nsRange = NSRange(normalized.startIndex..., in: normalized)
        let matches = regex.matches(in: normalized, range: nsRange)
        guard !matches.isEmpty else {
            return [(fallbackTitle, normalized)]
        }

        var sections: [(String, String)] = []
        if let firstRange = Range(matches[0].range, in: normalized), firstRange.lowerBound > normalized.startIndex {
            let preface = String(normalized[..<firstRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !preface.isEmpty {
                sections.append(("序章", preface))
            }
        }

        for i in matches.indices {
            guard let headingRange = Range(matches[i].range, in: normalized) else { continue }
            let heading = String(normalized[headingRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let bodyStart = headingRange.upperBound
            let bodyEnd: String.Index
            if i + 1 < matches.count, let nextRange = Range(matches[i + 1].range, in: normalized) {
                bodyEnd = nextRange.lowerBound
            } else {
                bodyEnd = normalized.endIndex
            }
            let body = String(normalized[bodyStart..<bodyEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            sections.append((heading, body.isEmpty ? heading : body))
        }
        return sections.isEmpty ? [(fallbackTitle, normalized)] : sections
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

    @Published var books: [PureReadBook] = []
    @Published var sources: [PureReadBookSource] = []
    @Published var replaceRules: [PureReadReplaceRule] = []
    @Published var downloadSnapshots: [String: PureReadDownloadTaskSnapshot] = [:]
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

        Task { [weak self] in
            guard let self else { return }
            await downloads.addListener { [weak self] snapshot in
                Task { @MainActor in
                    self?.downloadSnapshots[snapshot.bookUrl] = snapshot
                }
            }
            await self.reloadAll()
        }
    }

    func reloadAll() async {
        async let loadedBooks = try? libraryStore.loadBooks(includePrivate: false)
        async let loadedSources = try? libraryStore.loadSources(enabledOnly: false)
        async let loadedRules = try? libraryStore.loadReplaceRules(enabledOnly: false)
        self.books = (await loadedBooks) ?? []
        self.sources = (await loadedSources) ?? []
        self.replaceRules = (await loadedRules) ?? []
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
            let imported = try await localBookStore.importTextFile(at: url)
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
