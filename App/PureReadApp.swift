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

/// 后台 AI 讨论或前情提要完成后的轻量横幅通知。
struct PureReadAIBackgroundNotice: Identifiable, Equatable, Sendable {
    let id: UUID = UUID()
    let bookUrl: String
    let title: String
    let preview: String
    let openOnRecap: Bool
}

/// 跨 Sheet 生命周期存活的 AI 伴读后台运行时：承载流式讨论、前情提要与多会话缓存，关闭面板或点击「先看书」不中断生成。
@MainActor
final class PureReadAICompanionRuntime: ObservableObject {
    struct DiscussionStreamState: Equatable {
        var sessionID: UUID?
        var text: String = ""
        var reasoning: String? = nil
        var citations: [PureReadWebCitation] = []
        var isStreaming: Bool = false
        var error: String? = nil
    }

    struct RecapStreamState: Equatable {
        var scope: String = ""
        var text: String = ""
        var reasoning: String? = nil
        var isStreaming: Bool = false
        var error: String? = nil
    }

    private var discussionTasks: [String: Task<Void, Never>] = [:]
    private var recapTasks: [String: Task<Void, Never>] = [:]
    private var discussionStatesByBookKey: [String: DiscussionStreamState] = [:]
    private var recapStatesByBookKey: [String: RecapStreamState] = [:]
    private var visibleBookKey: String? = nil

    @Published var isCompanionSheetVisible: Bool = false
    @Published var sessionsByBookKey: [String: [PureReadAIChatSession]] = [:]
    @Published var activeSessionIDByBookKey: [String: UUID] = [:]

    @Published var streamingSessionID: UUID? = nil
    @Published var streamingText: String = ""
    @Published var streamingReasoning: String? = nil
    @Published var streamingCitations: [PureReadWebCitation] = []
    @Published var isStreamingDiscussion: Bool = false
    @Published var discussionError: String? = nil

    @Published var isStreamingRecap: Bool = false
    @Published var recapStreamingText: String = ""
    @Published var recapStreamingReasoning: String? = nil
    @Published var recapError: String? = nil

    static func canonicalBookKey(for book: PureReadBook) -> String {
        PureReadBookWiki.canonicalBookKey(
            bookName: book.name,
            author: book.author,
            fallbackBookUrl: book.bookUrl
        )
    }

    func markCompanionVisible(_ visible: Bool, bookKey: String) {
        if visible {
            visibleBookKey = bookKey
            isCompanionSheetVisible = true
            syncPublishedSnapshots(preferredBookKey: bookKey)
        } else if visibleBookKey == bookKey || visibleBookKey == nil {
            visibleBookKey = nil
            isCompanionSheetVisible = false
        }
    }

    func sessions(for bookKey: String) -> [PureReadAIChatSession] {
        sessionsByBookKey[bookKey] ?? []
    }

    func activeSessionID(for bookKey: String) -> UUID? {
        if let current = activeSessionIDByBookKey[bookKey],
           sessions(for: bookKey).contains(where: { $0.id == current }) {
            return current
        }
        return sessions(for: bookKey).first?.id
    }

    func activeSession(for bookKey: String) -> PureReadAIChatSession? {
        guard let targetID = activeSessionID(for: bookKey) else { return nil }
        return sessions(for: bookKey).first(where: { $0.id == targetID })
    }

    func discussionState(for bookKey: String) -> DiscussionStreamState {
        discussionStatesByBookKey[bookKey] ?? DiscussionStreamState()
    }

    func recapState(for bookKey: String) -> RecapStreamState {
        recapStatesByBookKey[bookKey] ?? RecapStreamState()
    }

    func isStreamingDiscussion(for bookKey: String) -> Bool {
        discussionTasks[bookKey] != nil || (discussionStatesByBookKey[bookKey]?.isStreaming ?? false)
    }

    func isStreamingRecap(for bookKey: String, scope: String? = nil) -> Bool {
        guard let state = recapStatesByBookKey[bookKey], state.isStreaming else { return false }
        if let scope { return state.scope == scope }
        return true
    }

    /// 加载书籍多轮会话；若 SQLite KV 为空且存在旧版 UserDefaults 对话记录，自动无感迁移。
    func loadSessionsIfNeeded(
        book: PureReadBook,
        aiService: PureReadAIService,
        legacyMessagesLoader: () -> [PureReadAIMessage]
    ) async {
        let key = Self.canonicalBookKey(for: book)
        // 若该书当前正在后台流式输出，保留内存实时状态避免覆写。
        if isStreamingDiscussion(for: key), !(sessionsByBookKey[key]?.isEmpty ?? true) {
            syncPublishedSnapshots(preferredBookKey: key)
            return
        }

        let stored = await aiService.loadChatSessions(
            bookName: book.name,
            author: book.author,
            bookUrl: book.bookUrl
        )
        if !stored.isEmpty {
            sessionsByBookKey[key] = stored
            if activeSessionIDByBookKey[key] == nil || !stored.contains(where: { $0.id == activeSessionIDByBookKey[key] }) {
                activeSessionIDByBookKey[key] = stored.first?.id
            }
            syncPublishedSnapshots(preferredBookKey: key)
            return
        }

        if let cached = sessionsByBookKey[key], !cached.isEmpty {
            syncPublishedSnapshots(preferredBookKey: key)
            return
        }

        let legacy = legacyMessagesLoader()
        if !legacy.isEmpty {
            let converted: [PureReadAIChatMessage] = legacy.compactMap { msg -> PureReadAIChatMessage? in
                let split = PureReadAIStreamingFormatter.splitReasoning(msg.content)
                let cleanText = split.content.isEmpty ? msg.content.trimmingCharacters(in: .whitespacesAndNewlines) : split.content
                guard !cleanText.isEmpty || !(split.reasoning?.isEmpty ?? true) else { return nil }
                return PureReadAIChatMessage(
                    id: msg.id,
                    role: msg.role,
                    text: cleanText,
                    reasoning: split.reasoning,
                    citations: msg.citations,
                    createdAt: msg.timestamp
                )
            }
            if !converted.isEmpty {
                let firstUserText = converted.first(where: { $0.role == "user" })?.text ?? ""
                let migrated = PureReadAIChatSession(
                    title: Self.deriveSessionTitle(from: firstUserText),
                    bookKey: key,
                    createdAt: converted.first?.createdAt ?? Date(),
                    updatedAt: converted.last?.createdAt ?? Date(),
                    messages: converted
                )
                sessionsByBookKey[key] = [migrated]
                activeSessionIDByBookKey[key] = migrated.id
                try? await aiService.saveChatSessions(
                    [migrated],
                    bookName: book.name,
                    author: book.author,
                    bookUrl: book.bookUrl
                )
            }
        }
        syncPublishedSnapshots(preferredBookKey: key)
    }

    @discardableResult
    func startNewSession(for book: PureReadBook) -> PureReadAIChatSession {
        let key = Self.canonicalBookKey(for: book)
        let fresh = PureReadAIChatSession(title: "新对话", bookKey: key)
        var list = sessionsByBookKey[key] ?? []
        // 避免连续堆积多个空白草稿会话
        list.removeAll { $0.messages.isEmpty }
        list.insert(fresh, at: 0)
        sessionsByBookKey[key] = list
        activeSessionIDByBookKey[key] = fresh.id
        var st = discussionStatesByBookKey[key] ?? DiscussionStreamState()
        st.error = nil
        discussionStatesByBookKey[key] = st
        syncPublishedSnapshots(preferredBookKey: key)
        return fresh
    }

    func selectSession(_ sessionID: UUID, for bookKey: String) {
        guard sessions(for: bookKey).contains(where: { $0.id == sessionID }) else { return }
        activeSessionIDByBookKey[bookKey] = sessionID
        var st = discussionStatesByBookKey[bookKey] ?? DiscussionStreamState()
        st.error = nil
        discussionStatesByBookKey[bookKey] = st
        syncPublishedSnapshots(preferredBookKey: bookKey)
    }

    func deleteSession(id: UUID, book: PureReadBook, aiService: PureReadAIService) {
        let key = Self.canonicalBookKey(for: book)
        if discussionStatesByBookKey[key]?.sessionID == id {
            cancelDiscussion(for: key)
        }
        var list = sessionsByBookKey[key] ?? []
        list.removeAll { $0.id == id }
        sessionsByBookKey[key] = list
        if activeSessionIDByBookKey[key] == id {
            activeSessionIDByBookKey[key] = list.first?.id
        }
        syncPublishedSnapshots(preferredBookKey: key)
        Task {
            try? await aiService.deleteChatSession(
                id: id,
                bookName: book.name,
                author: book.author,
                bookUrl: book.bookUrl
            )
        }
    }

    func clearActiveSession(book: PureReadBook, aiService: PureReadAIService) {
        let key = Self.canonicalBookKey(for: book)
        guard let currentID = activeSessionID(for: key) else { return }
        deleteSession(id: currentID, book: book, aiService: aiService)
    }

    func cancelDiscussion(for bookKey: String) {
        discussionTasks[bookKey]?.cancel()
        discussionTasks.removeValue(forKey: bookKey)
        var st = discussionStatesByBookKey[bookKey] ?? DiscussionStreamState()
        st.isStreaming = false
        st.sessionID = nil
        st.text = ""
        st.reasoning = nil
        st.citations = []
        discussionStatesByBookKey[bookKey] = st
        syncPublishedSnapshots(preferredBookKey: bookKey)
    }

    func cancelRecap(for bookKey: String) {
        recapTasks[bookKey]?.cancel()
        recapTasks.removeValue(forKey: bookKey)
        var st = recapStatesByBookKey[bookKey] ?? RecapStreamState()
        st.isStreaming = false
        st.text = ""
        st.reasoning = nil
        recapStatesByBookKey[bookKey] = st
        syncPublishedSnapshots(preferredBookKey: bookKey)
    }

    /// 发送多轮伴读提问（在运行时后台持续流式接收，仅在追加用户消息及流结束/失败时落盘）。
    func sendDiscussion(
        book: PureReadBook,
        chapters: [PureReadChapter],
        chapterIndex: Int,
        chapterTitle: String,
        chapterBody: String,
        visibleEndUTF16Offset: Int?,
        question: String,
        excerpt: String?,
        enableLocalRAG: Bool,
        enableWebSearch: Bool,
        task: PureReadAITaskKind = .qa,
        container: PureReadAppContainer
    ) {
        let trimmedQ = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQ.isEmpty else { return }
        let key = Self.canonicalBookKey(for: book)

        discussionTasks[key]?.cancel()
        discussionTasks.removeValue(forKey: key)

        var list = sessionsByBookKey[key] ?? []
        let targetSessionID: UUID
        if let currentID = activeSessionID(for: key),
           let idx = list.firstIndex(where: { $0.id == currentID }) {
            targetSessionID = list[idx].id
        } else {
            let created = PureReadAIChatSession(title: "新对话", bookKey: key)
            list.insert(created, at: 0)
            targetSessionID = created.id
        }

        let trimmedExcerpt = excerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullQuestion: String
        if let trimmedExcerpt, !trimmedExcerpt.isEmpty {
            fullQuestion = "结合原文摘录「\(trimmedExcerpt)」：\(trimmedQ)"
        } else {
            fullQuestion = trimmedQ
        }

        guard let sessionIdx = list.firstIndex(where: { $0.id == targetSessionID }) else { return }
        let priorHistory: [PureReadAIMessage] = list[sessionIdx].messages
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(8)
            .map { PureReadAIMessage(id: $0.id, role: $0.role, content: $0.text, citations: $0.citations, timestamp: $0.createdAt) }

        if list[sessionIdx].messages.isEmpty || list[sessionIdx].title == "新对话" {
            list[sessionIdx].title = Self.deriveSessionTitle(from: trimmedQ)
        }
        list[sessionIdx].messages.append(PureReadAIChatMessage(role: "user", text: fullQuestion))
        list[sessionIdx].updatedAt = Date()
        let movedSession = list.remove(at: sessionIdx)
        list.insert(movedSession, at: 0)
        sessionsByBookKey[key] = list
        activeSessionIDByBookKey[key] = targetSessionID

        let sessionsAfterUserAppend = list.filter { !$0.messages.isEmpty }
        discussionStatesByBookKey[key] = DiscussionStreamState(
            sessionID: targetSessionID,
            text: "",
            reasoning: nil,
            citations: [],
            isStreaming: true,
            error: nil
        )
        syncPublishedSnapshots(preferredBookKey: key)

        let aiService = container.aiService
        let webSearchService = container.webSearchService
        let libraryStore = container.libraryStore
        let safeChapterText = Self.antiSpoilerChapterContext(
            chapterBody: chapterBody,
            excerpt: trimmedExcerpt,
            visibleEndUTF16Offset: visibleEndUTF16Offset
        )

        discussionTasks[key] = Task { @MainActor [weak self, weak container] in
            // 1. 用户消息追加后立即落盘一次（避免流式逐字写盘风暴）
            try? await aiService.saveChatSessions(
                sessionsAfterUserAppend,
                bookName: book.name,
                author: book.author,
                bookUrl: book.bookUrl
            )

            var webCitations: [PureReadWebCitation] = []
            var rawAccumulated = ""

            do {
                var ragSnippets: [String] = []
                if enableLocalRAG, let container {
                    let ragMaxChapter = (visibleEndUTF16Offset != nil) ? (chapterIndex - 1) : chapterIndex
                    if ragMaxChapter >= 0,
                       let urls = try? await libraryStore.fts.searchChapterURLs(
                        bookUrl: book.bookUrl,
                        query: fullQuestion,
                        limit: 4,
                        maxChapterIndex: ragMaxChapter,
                        orderByRelevance: true
                       ), !urls.isEmpty {
                        for url in urls.prefix(3) {
                            guard let ch = chapters.first(where: { $0.url == url }) else { continue }
                            if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: ch.index) {
                                ragSnippets.append("[\(ch.title)] \(String(body.prefix(450)))")
                            }
                        }
                    }
                }

                if enableWebSearch {
                    webCitations = await webSearchService.searchEncyclopedia(query: trimmedQ, limit: 3)
                    if let self, !Task.isCancelled {
                        var st = self.discussionStatesByBookKey[key] ?? DiscussionStreamState()
                        st.citations = webCitations
                        self.discussionStatesByBookKey[key] = st
                        self.syncPublishedSnapshots(preferredBookKey: key)
                    }
                }

                let stream = try await aiService.streamRequest(
                    bookTitle: book.name,
                    chapterTitle: chapterTitle,
                    chapterIndex: chapterIndex,
                    chapterText: safeChapterText,
                    task: task,
                    userQuestion: fullQuestion,
                    ragSnippets: ragSnippets,
                    webCitations: webCitations,
                    history: priorHistory,
                    bookUrl: book.bookUrl
                )

                for try await chunk in stream {
                    try Task.checkCancellation()
                    rawAccumulated += chunk
                    let split = PureReadAIStreamingFormatter.splitReasoning(rawAccumulated)
                    if let self {
                        var st = self.discussionStatesByBookKey[key] ?? DiscussionStreamState()
                        st.text = split.content
                        st.reasoning = split.reasoning
                        self.discussionStatesByBookKey[key] = st
                        self.syncPublishedSnapshots(preferredBookKey: key)
                    }
                }

                guard let self else { return }
                let finalSplit = PureReadAIStreamingFormatter.splitReasoning(rawAccumulated)
                let finalContent = finalSplit.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalReasoning = finalSplit.reasoning

                if !finalContent.isEmpty || !(finalReasoning?.isEmpty ?? true) {
                    var latestSessions = self.sessionsByBookKey[key] ?? []
                    if let idx = latestSessions.firstIndex(where: { $0.id == targetSessionID }) {
                        latestSessions[idx].messages.append(
                            PureReadAIChatMessage(
                                role: "assistant",
                                text: finalContent.isEmpty ? "…" : finalContent,
                                reasoning: finalReasoning,
                                citations: webCitations
                            )
                        )
                        latestSessions[idx].updatedAt = Date()
                        self.sessionsByBookKey[key] = latestSessions
                    }
                }

                self.discussionTasks.removeValue(forKey: key)
                self.discussionStatesByBookKey[key] = DiscussionStreamState(
                    sessionID: nil,
                    text: "",
                    reasoning: nil,
                    citations: [],
                    isStreaming: false,
                    error: nil
                )
                self.syncPublishedSnapshots(preferredBookKey: key)

                let toPersist = (self.sessionsByBookKey[key] ?? []).filter { !$0.messages.isEmpty }
                try? await aiService.saveChatSessions(
                    toPersist,
                    bookName: book.name,
                    author: book.author,
                    bookUrl: book.bookUrl
                )

                if let container, (!self.isCompanionSheetVisible || self.visibleBookKey != key), !finalContent.isEmpty {
                    let compactPreview = finalContent
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    container.postAIBackgroundNotice(
                        PureReadAIBackgroundNotice(
                            bookUrl: book.bookUrl,
                            title: "AI 伴读回答已完成",
                            preview: String(compactPreview.prefix(64)),
                            openOnRecap: false
                        )
                    )
                }
            } catch is CancellationError {
                guard let self else { return }
                let partialSplit = PureReadAIStreamingFormatter.splitReasoning(rawAccumulated)
                let partialText = partialSplit.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !partialText.isEmpty {
                    var latestSessions = self.sessionsByBookKey[key] ?? []
                    if let idx = latestSessions.firstIndex(where: { $0.id == targetSessionID }) {
                        latestSessions[idx].messages.append(
                            PureReadAIChatMessage(
                                role: "assistant",
                                text: partialText,
                                reasoning: partialSplit.reasoning,
                                citations: webCitations
                            )
                        )
                        latestSessions[idx].updatedAt = Date()
                        self.sessionsByBookKey[key] = latestSessions
                        let toPersist = latestSessions.filter { !$0.messages.isEmpty }
                        try? await aiService.saveChatSessions(
                            toPersist,
                            bookName: book.name,
                            author: book.author,
                            bookUrl: book.bookUrl
                        )
                    }
                }
                self.discussionTasks.removeValue(forKey: key)
                self.discussionStatesByBookKey[key] = DiscussionStreamState()
                self.syncPublishedSnapshots(preferredBookKey: key)
            } catch {
                guard let self else { return }
                self.discussionTasks.removeValue(forKey: key)
                self.discussionStatesByBookKey[key] = DiscussionStreamState(
                    sessionID: nil,
                    text: "",
                    reasoning: nil,
                    citations: [],
                    isStreaming: false,
                    error: error.localizedDescription
                )
                self.syncPublishedSnapshots(preferredBookKey: key)
                let toPersist = (self.sessionsByBookKey[key] ?? []).filter { !$0.messages.isEmpty }
                try? await aiService.saveChatSessions(
                    toPersist,
                    bookName: book.name,
                    author: book.author,
                    bookUrl: book.bookUrl
                )
            }
        }
    }

    func regenerateLastReply(
        book: PureReadBook,
        chapters: [PureReadChapter],
        chapterIndex: Int,
        chapterTitle: String,
        chapterBody: String,
        visibleEndUTF16Offset: Int?,
        enableLocalRAG: Bool,
        enableWebSearch: Bool,
        container: PureReadAppContainer
    ) {
        let key = Self.canonicalBookKey(for: book)
        guard let currentID = activeSessionID(for: key),
              var list = sessionsByBookKey[key],
              let idx = list.firstIndex(where: { $0.id == currentID }) else { return }
        if list[idx].messages.last?.role == "assistant" {
            list[idx].messages.removeLast()
        }
        guard let lastUser = list[idx].messages.last, lastUser.role == "user" else { return }
        let question = lastUser.text
        list[idx].messages.removeLast()
        sessionsByBookKey[key] = list

        sendDiscussion(
            book: book,
            chapters: chapters,
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle,
            chapterBody: chapterBody,
            visibleEndUTF16Offset: visibleEndUTF16Offset,
            question: question,
            excerpt: nil,
            enableLocalRAG: enableLocalRAG,
            enableWebSearch: enableWebSearch,
            task: .qa,
            container: container
        )
    }

    /// 后台执行前情提要生成，关闭面板或点击「先看书」不中断，完成后自动持久化并推送完成通知。
    func startRecap(
        book: PureReadBook,
        chapters: [PureReadChapter],
        chapterIndex: Int,
        chapterTitle: String,
        chapterBody: String,
        visibleEndUTF16Offset: Int?,
        scopeRawValue: String,
        isAllReadScope: Bool,
        recentChapterCount: Int?,
        wikiDigests: [PureReadChapterDigest],
        container: PureReadAppContainer
    ) {
        let key = Self.canonicalBookKey(for: book)
        recapTasks[key]?.cancel()
        recapTasks.removeValue(forKey: key)

        let prompt: String
        if isAllReadScope {
            prompt = "请严格基于第 1 章至第 \(chapterIndex + 1) 章的全部已读剧情（严禁剧透后续内容）梳理一份结构清晰的全程回顾：先概括故事主线，再按阶段列出 3~5 个关键转折，最后总结当前局势与待解悬念。"
        } else {
            let count = recentChapterCount ?? 3
            let startIdx = max(0, chapterIndex - count + 1)
            prompt = "请严格基于第 \(startIdx + 1) 章至第 \(chapterIndex + 1) 章（防剧透，不提及后续剧情）生成简明清晰的前情提要，先概括主线，再列出关键事件要点与当前悬念。"
        }

        recapStatesByBookKey[key] = RecapStreamState(
            scope: scopeRawValue,
            text: "",
            reasoning: nil,
            isStreaming: true,
            error: nil
        )
        syncPublishedSnapshots(preferredBookKey: key)

        let aiService = container.aiService
        let safeChapterText = Self.antiSpoilerChapterContext(
            chapterBody: chapterBody,
            excerpt: nil,
            visibleEndUTF16Offset: visibleEndUTF16Offset
        )

        recapTasks[key] = Task { @MainActor [weak self, weak container] in
            var rawAccumulated = ""
            do {
                var snippets: [String] = []
                if isAllReadScope {
                    let allDigests = wikiDigests
                        .filter { $0.chapterIndex <= chapterIndex }
                        .sorted { $0.chapterIndex < $1.chapterIndex }
                    for d in allDigests.suffix(120) {
                        snippets.append("[第\(d.chapterIndex + 1)章 \(d.chapterTitle)] \(d.summary)")
                    }
                    if snippets.isEmpty, let container {
                        let startIdx = max(0, chapterIndex - 9)
                        for idx in startIdx...chapterIndex {
                            guard chapters.indices.contains(idx), !chapters[idx].isVolume else { continue }
                            if idx == chapterIndex {
                                snippets.append("[\(chapters[idx].title)] \(String(safeChapterText.prefix(500)))")
                            } else if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: idx) {
                                snippets.append("[\(chapters[idx].title)] \(String(body.prefix(500)))")
                            }
                        }
                    }
                } else if let container {
                    let count = recentChapterCount ?? 3
                    let startIdx = max(0, chapterIndex - count + 1)
                    for idx in startIdx...chapterIndex {
                        guard chapters.indices.contains(idx), !chapters[idx].isVolume else { continue }
                        if idx == chapterIndex {
                            snippets.append("[\(chapters[idx].title)] \(String(safeChapterText.prefix(600)))")
                        } else if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: idx) {
                            snippets.append("[\(chapters[idx].title)] \(String(body.prefix(600)))")
                        }
                    }
                }

                let stream = try await aiService.streamRequest(
                    bookTitle: book.name,
                    chapterTitle: chapterTitle,
                    chapterIndex: chapterIndex,
                    chapterText: safeChapterText,
                    task: .summary,
                    userQuestion: prompt,
                    ragSnippets: snippets,
                    webCitations: [],
                    bookUrl: book.bookUrl
                )
                for try await chunk in stream {
                    try Task.checkCancellation()
                    rawAccumulated += chunk
                    let split = PureReadAIStreamingFormatter.splitReasoning(rawAccumulated)
                    if let self {
                        self.recapStatesByBookKey[key] = RecapStreamState(
                            scope: scopeRawValue,
                            text: split.content,
                            reasoning: split.reasoning,
                            isStreaming: true,
                            error: nil
                        )
                        self.syncPublishedSnapshots(preferredBookKey: key)
                    }
                }

                guard let self else { return }
                let finalSplit = PureReadAIStreamingFormatter.splitReasoning(rawAccumulated)
                let cleanRecap = finalSplit.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let storedRecap = finalSplit.reasoning.map { "<think>\($0)</think>\n\(cleanRecap)" } ?? cleanRecap

                if isAllReadScope && !cleanRecap.isEmpty {
                    var latest = await aiService.loadWiki(bookUrl: book.bookUrl)
                    latest.overallRecap = storedRecap
                    latest.overallRecapChapterIndex = chapterIndex
                    latest.overallRecapUpdatedAt = Date()
                    latest.updatedAt = Date()
                    await aiService.saveWiki(latest)
                    container?.aiWikiRevision &+= 1
                }
                if !cleanRecap.isEmpty {
                    PureReadAICompanionCache.saveRecap(
                        text: storedRecap,
                        chapterIndex: chapterIndex,
                        bookUrl: book.bookUrl,
                        scope: scopeRawValue
                    )
                }

                self.recapTasks.removeValue(forKey: key)
                self.recapStatesByBookKey[key] = RecapStreamState(
                    scope: scopeRawValue,
                    text: cleanRecap,
                    reasoning: finalSplit.reasoning,
                    isStreaming: false,
                    error: nil
                )
                self.syncPublishedSnapshots(preferredBookKey: key)

                if let container, (!self.isCompanionSheetVisible || self.visibleBookKey != key), !cleanRecap.isEmpty {
                    let preview = cleanRecap
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    container.postAIBackgroundNotice(
                        PureReadAIBackgroundNotice(
                            bookUrl: book.bookUrl,
                            title: "前情提要已生成",
                            preview: String(preview.prefix(64)),
                            openOnRecap: true
                        )
                    )
                }
            } catch is CancellationError {
                guard let self else { return }
                self.recapTasks.removeValue(forKey: key)
                self.recapStatesByBookKey[key] = RecapStreamState()
                self.syncPublishedSnapshots(preferredBookKey: key)
            } catch {
                guard let self else { return }
                self.recapTasks.removeValue(forKey: key)
                self.recapStatesByBookKey[key] = RecapStreamState(
                    scope: scopeRawValue,
                    text: "",
                    reasoning: nil,
                    isStreaming: false,
                    error: error.localizedDescription
                )
                self.syncPublishedSnapshots(preferredBookKey: key)
            }
        }
    }

    private func syncPublishedSnapshots(preferredBookKey: String?) {
        let focusKey = preferredBookKey ?? visibleBookKey ?? discussionTasks.keys.first ?? recapTasks.keys.first
        if let focusKey, let disc = discussionStatesByBookKey[focusKey] {
            streamingSessionID = disc.sessionID
            streamingText = disc.text
            streamingReasoning = disc.reasoning
            streamingCitations = disc.citations
            discussionError = disc.error
        } else {
            streamingSessionID = nil
            streamingText = ""
            streamingReasoning = nil
            streamingCitations = []
            discussionError = nil
        }
        isStreamingDiscussion = !discussionTasks.isEmpty

        if let focusKey, let rec = recapStatesByBookKey[focusKey] {
            recapStreamingText = rec.text
            recapStreamingReasoning = rec.reasoning
            recapError = rec.error
        } else {
            recapStreamingText = ""
            recapStreamingReasoning = nil
            recapError = nil
        }
        isStreamingRecap = !recapTasks.isEmpty
    }

    private static func deriveSessionTitle(from text: String) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "新对话" }
        if cleaned.count <= 18 {
            return cleaned
        }
        return String(cleaned.prefix(18)) + "…"
    }

    private static func antiSpoilerChapterContext(
        chapterBody: String,
        excerpt: String?,
        visibleEndUTF16Offset: Int?
    ) -> String {
        if let excerpt, !excerpt.isEmpty {
            return PureReadAIService.clampContextForAntiSpoiler(
                chapterBody: chapterBody,
                selection: excerpt,
                visibleEndUTF16Offset: visibleEndUTF16Offset
            )
        }
        guard let offset = visibleEndUTF16Offset else { return chapterBody }
        let ns = chapterBody as NSString
        let clamped = max(0, min(offset, ns.length))
        if clamped == 0 {
            return PureReadAIService.clampContextForAntiSpoiler(
                chapterBody: chapterBody,
                selection: "",
                visibleEndUTF16Offset: offset
            )
        }
        if clamped < ns.length {
            let seq = ns.rangeOfComposedCharacterSequence(at: clamped)
            let safeEnd = seq.location < clamped ? seq.location : clamped
            return ns.substring(to: safeEnd)
        }
        return chapterBody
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
    let aiCompanionRuntime = PureReadAICompanionRuntime()
    let webSearchService: PureReadWebSearchService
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
    @Published var aiJobSnapshots: [String: PureReadAIAnalysisJobSnapshot] = [:]
    @Published var aiWikiRevision: Int = 0
    @Published var aiBackgroundNotice: PureReadAIBackgroundNotice? = nil
    @Published var isReaderPresented: Bool = false
    private var aiBackgroundNoticeDismissTask: Task<Void, Never>? = nil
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

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor [weak self] in
                self?.isOnWiFi = wifi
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
        if autoPrefetchUpdatesOnWiFi && isOnWiFi && !prefetchCandidates.isEmpty {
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
        guard let data = try? await libraryStore.kv.readValue(forKey: Self.sourceHealthKey, namespace: Self.sourceHealthNamespace),
              let decoded = try? JSONDecoder().decode([String: PureReadSourceHealthReport].self, from: data) else {
            return
        }
        sourceHealthReports = decoded
    }

    func saveSourceHealthReports(_ reports: [String: PureReadSourceHealthReport]) async {
        sourceHealthReports = reports
        if let data = try? JSONEncoder().encode(reports) {
            try? await libraryStore.kv.writeValue(data, forKey: Self.sourceHealthKey, namespace: Self.sourceHealthNamespace)
        }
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
        let chapterMap = Dictionary(chapters.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })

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
            await downloadManager.cancel(bookUrl: book.bookUrl)
            downloadSnapshots.removeValue(forKey: book.bookUrl)
            await chapterCacheStore.removeDownloads(bookUrl: book.bookUrl)
            try await libraryStore.deleteBook(bookUrl: book.bookUrl)
            await localBookStore.deleteBookContent(bookUrl: book.bookUrl)
            await reloadAll()
        } catch {
            statusBanner = "删除书籍失败：\(error.localizedDescription)"
        }
    }

    func postAIBackgroundNotice(_ notice: PureReadAIBackgroundNotice) {
        aiBackgroundNoticeDismissTask?.cancel()
        aiBackgroundNotice = notice
        let noticeID = notice.id
        aiBackgroundNoticeDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self, self.aiBackgroundNotice?.id == noticeID else { return }
            self.aiBackgroundNotice = nil
        }
    }

    func dismissAIBackgroundNotice() {
        aiBackgroundNoticeDismissTask?.cancel()
        aiBackgroundNoticeDismissTask = nil
        aiBackgroundNotice = nil
    }

    func prepareForSourceSwitch(oldBookUrl: String) async {
        await downloadManager.cancel(bookUrl: oldBookUrl)
        downloadSnapshots.removeValue(forKey: oldBookUrl)
        autoHealedBookUrls.remove(oldBookUrl)
    }

    /// 换源成功后平滑迁移划线、书签、已读章记录、AI 人物图鉴与多会话/选句释义缓存，并清理旧源离线缓存目录避免孤儿残留。
    func migrateBookMetadataAfterSourceSwitch(
        from oldBookUrl: String,
        to newBookUrl: String,
        bookName: String? = nil,
        author: String? = nil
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
        // 4. 迁移 AI 随读 Wiki（含人物、世界观设定、伏笔与前情提要）
        var oldWiki = await aiService.loadWiki(bookUrl: oldBookUrl)
        if !oldWiki.characters.isEmpty
            || !oldWiki.digests.isEmpty
            || !oldWiki.overallRecap.isEmpty
            || !oldWiki.lore.isEmpty
            || !oldWiki.foreshadowings.isEmpty {
            oldWiki.bookUrl = newBookUrl
            await aiService.saveWiki(oldWiki)
            aiWikiRevision &+= 1
        }
        // 5. 迁移 AI 多会话对话历史与结构化选句释义缓存
        var resolvedName = (bookName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedAuthor = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedName.isEmpty {
            let inMemory = (books + privateBooks).first(where: { $0.bookUrl == newBookUrl || $0.bookUrl == oldBookUrl })
            if let inMemory {
                resolvedName = inMemory.name
                resolvedAuthor = inMemory.author
            } else if let allStored = try? await libraryStore.loadBooks(includePrivate: true),
                      let matched = allStored.first(where: { $0.bookUrl == newBookUrl || $0.bookUrl == oldBookUrl }) {
                resolvedName = matched.name
                resolvedAuthor = matched.author
            }
        }
        await aiService.migrateChatAndExplainCache(
            fromBookUrl: oldBookUrl,
            toBookUrl: newBookUrl,
            bookName: resolvedName,
            author: resolvedAuthor
        )
        // 6. 清理旧源下载目录，避免产生孤儿缓存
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
        await deleteSources(urls: [source.bookSourceUrl])
    }

    /// 单事务批量删除书源，避免 200+ 条逐条删触发 N 次全库重载。
    func deleteSources(urls: [String]) async {
        let unique = Array(Set(urls))
        guard !unique.isEmpty else { return }
        _ = try? await libraryStore.pool.write { conn in
            for url in unique {
                try conn.run("DELETE FROM pr_book_sources WHERE source_url = ?", bindings: [.text(url)])
            }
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

    /// 离线下载（滑窗并发 + 净化规则 + 防跨章止步 URL + 自动建 FTS5 全文索引 + 切后台保活）。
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
        let activeRules = replaceRules
        let ftsStore = libraryStore.fts
        let concurrency = downloadConcurrency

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
                replaceRules: activeRules,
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
        let activeRules = replaceRules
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
                if let body = try? await service.fetchChapterContent(
                    chapter: altChapter,
                    book: alt.book,
                    source: alt.source,
                    replaceRules: activeRules,
                    nextChapterUrl: nextUrl
                ) {
                    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.count >= 20 {
                        return trimmed
                    }
                }
            }
            throw NSError(domain: "PureReadHeal", code: 404, userInfo: [NSLocalizedDescriptionKey: "备选书源均未能补抓本章"])
        }
        await downloadManager.waitUntilSettled(bookUrl: bookUrl)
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
