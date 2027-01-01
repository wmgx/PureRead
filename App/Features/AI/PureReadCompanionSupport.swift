import Combine
import PureReadAI
import PureReadFoundation
import PureReadModels
import SwiftUI

/// 阅读器交给伴读功能（面板 / 选段解释 / 人物速查）的上下文快照。
/// `anchor.charOffset` 与 `currentChapterText` 使用同一份正文（阅读器排版文本），保证"已读"边界一致。
struct PureReadCompanionContext {
    func track(_ event: PureReadUsageEvent, chapter: Int? = nil, milliseconds: Int? = nil,
               result: Bool? = nil, answerID: UUID? = nil, feature: PureReadUsageFeature? = nil) {
        guard !isPrivate else { return }
        PureReadLocalUsage.track(event, book: bookKey, chapter: chapter ?? anchor.chapterIndex,
                                 milliseconds: milliseconds, result: result, answerID: answerID, feature: feature)
    }

    let engine: PureReadCompanionEngine
    let aiService: PureReadAIService
    let bookKey: String
    let bookTitle: String
    let isPrivate: Bool
    let source: PureReadChapterSource
    let anchor: PureReadReadingAnchor
    let currentChapterText: String?
    /// 上次阅读时间（用于续读回顾选档）；未知时为 nil。
    let lastReadAt: Date?
    let typography: PureReadTypographySpec
    var onJumpToText: ((Int, String) -> Void)? = nil
    var highlights: [ReadingHighlight] = []

    var readHighlights: [ReadingHighlight] {
        guard !isPrivate, !highlights.isEmpty else { return [] }
        let read = PureReadAnchoredContext.readPrefix(currentChapterText ?? "", offset: anchor.charOffset)
        return Array(highlights.lazy.filter { item in
            guard source.isRead(item.chapterIndex, at: anchor), !item.quote.isEmpty else { return false }
            if item.chapterIndex != anchor.chapterIndex { return true }
            return item.startOffset <= anchor.charOffset - item.quote.count && read.contains(item.quote)
        }.prefix(12))
    }

    static let conversationFontSize: CGFloat = 15

    func bodyFont(scale: CGFloat) -> Font {
        bodyFont(size: typography.fontSize * scale)
    }

    func bodyFont(size: CGFloat) -> Font {
        var sizedTypography = typography
        sizedTypography.fontSize = size
        return Font(sizedTypography.bodyUIFont())
    }
}

extension PureReadAppContainer {
    /// 查书只访问本地正文。仅在听书主动预备下一章时允许补取书源。
    func companionChapterSource(book: PureReadBook, chapters: [PureReadChapter], allowFetch: Bool = false) -> PureReadChapterSource {
        let cacheStore = chapterCacheStore
        let localStore = localBookStore
        let service = sourceService
        let source = book.isLocal || !allowFetch ? nil : sources.first(where: { $0.bookSourceUrl == book.origin })
        let fts = libraryStore.fts
        var result = PureReadChapterSource(bookTitle: book.name, chapterTitles: chapters.map(\.title)) { index in
            guard chapters.indices.contains(index) else { return nil }
            let chapter = chapters[index]
            if let cached = await cacheStore.readChapter(bookUrl: book.bookUrl, chapterIndex: chapter.index), !cached.isEmpty {
                return cached
            }
            if book.isLocal {
                return await localStore.loadChapterContent(bookUrl: book.bookUrl, chapterIndex: chapter.index)
            }
            guard let source,
                  let fetched = try? await service.fetchChapterContent(chapter: chapter, book: book, source: source),
                  !fetched.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            try? await cacheStore.saveTemporaryCache(bookUrl: book.bookUrl, chapterIndex: chapter.index, content: fetched)
            return fetched
        }
        result.indexedChapters = { query, through, ranked in
            guard let urls = try? await fts.searchChapterURLs(
                bookUrl: book.bookUrl, query: query, limit: ranked ? 80 : through + 1,
                maxChapterIndex: through, orderByRelevance: ranked
            ), !urls.isEmpty else { return [] }
            let matches = Set(urls)
            var indices: [String: Int] = [:]
            for (index, chapter) in chapters.prefix(through + 1).enumerated() where matches.contains(chapter.url) {
                indices[chapter.url] = index
            }
            return urls.compactMap { indices[$0] }
        }
        return result
    }
}

/// 流式文本接收器：合并高频分片（约 50ms 刷新一次），实时分离 `<think>` 思考过程与正文，并记录工具进度步骤。
@MainActor
final class PureReadCompanionStreamer: ObservableObject {
    @Published private(set) var text: String = ""
    @Published private(set) var reasoning: String = ""
    @Published private(set) var isThinking: Bool = false
    @Published private(set) var thinkingStartedAt: Date?
    @Published private(set) var thinkingDuration: TimeInterval?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var toolProgress: String?
    @Published private(set) var toolSteps: [String] = []

    private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    var onToolProgress: PureReadCompanionTools.Progress {
        { [weak self] message in
            guard !Task.isCancelled, let self else { return }
            self.toolProgress = message
            if let message, !message.isEmpty, self.toolSteps.last != message {
                self.toolSteps.append(message)
            }
        }
    }

    /// 开始一次流式请求；`onFinish` 在成功结束时回调完整正文。
    func start(
        _ makeStream: @escaping @MainActor () async throws -> AsyncThrowingStream<String, Error>,
        onFinish: (@MainActor (String) -> Void)? = nil
    ) {
        cancel()
        text = ""
        reasoning = ""
        isThinking = false
        thinkingStartedAt = nil
        thinkingDuration = nil
        errorMessage = nil
        toolProgress = nil
        toolSteps = []
        isRunning = true
        task = Task { @MainActor [weak self] in
            var raw = ""
            var lastEmit = CFAbsoluteTimeGetCurrent()
            do {
                let stream = try await makeStream()
                for try await chunk in stream {
                    if Task.isCancelled { return }
                    raw += chunk
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmit >= 0.05 {
                        lastEmit = now
                        self?.applyRaw(raw, finished: false)
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.applyRaw(raw, finished: true)
                self.isRunning = false
                self.toolProgress = nil
                onFinish?(self.text)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.applyRaw(raw, finished: true)
                self.errorMessage = error.localizedDescription
                self.isRunning = false
                self.toolProgress = nil
            }
        }
    }

    private func applyRaw(_ raw: String, finished: Bool) {
        let split = PureReadAIStreamingFormatter.splitReasoning(raw)
        let newReasoning = split.reasoning ?? ""
        let newContent = split.content
        if !newReasoning.isEmpty, thinkingStartedAt == nil {
            thinkingStartedAt = Date()
        }
        let openThink = !finished && !newReasoning.isEmpty && newContent.isEmpty && Self.hasUnclosedThinkTag(raw)
        if !openThink, let started = thinkingStartedAt, thinkingDuration == nil {
            thinkingDuration = max(0.5, Date().timeIntervalSince(started))
        }
        if reasoning != newReasoning { reasoning = newReasoning }
        if text != newContent { text = newContent }
        if isThinking != openThink { isThinking = openThink }
        if !newContent.isEmpty || openThink { toolProgress = nil }
    }

    private static func hasUnclosedThinkTag(_ raw: String) -> Bool {
        guard let lastOpen = raw.range(of: "<think>", options: [.caseInsensitive, .backwards]) else {
            return false
        }
        guard let lastClose = raw.range(of: "</think>", options: [.caseInsensitive, .backwards]) else {
            return true
        }
        return lastOpen.lowerBound > lastClose.lowerBound
    }

    func cancel() {
        task?.cancel()
        task = nil
        if let started = thinkingStartedAt, thinkingDuration == nil {
            thinkingDuration = max(0.5, Date().timeIntervalSince(started))
        }
        isThinking = false
        isRunning = false
        toolProgress = nil
    }

    func reset() {
        cancel()
        text = ""
        reasoning = ""
        thinkingStartedAt = nil
        thinkingDuration = nil
        errorMessage = nil
        toolSteps = []
    }
}

/// 阅读器持有会话，收起面板或切换会话时流式回答和保存仍归属于原书、原会话。
@MainActor
final class PureReadCompanionConversation: ObservableObject {
    struct PendingRequest {
        let prompt: String
        let display: String
        let usesTools: Bool
        let reference: PureReadAskTurn.Reference?
        let replacedTurnBackup: PureReadAskTurn?
        let anchor: PureReadReadingAnchor?

        init(
            prompt: String,
            display: String,
            usesTools: Bool,
            reference: PureReadAskTurn.Reference?,
            replacedTurnBackup: PureReadAskTurn?,
            anchor: PureReadReadingAnchor? = nil
        ) {
            self.prompt = prompt
            self.display = display
            self.usesTools = usesTools
            self.reference = reference
            self.replacedTurnBackup = replacedTurnBackup
            self.anchor = anchor
        }
    }

    enum StopOutcome {
        case keptPartial
        case restoredBackup
        case restoredDraft(question: String, reference: PureReadAskTurn.Reference?)
        case discarded
    }

    let askStreamer = PureReadCompanionStreamer()
    @Published var history = PureReadAskHistory()
    @Published var selectedSessionID: UUID?
    @Published var webForNewSession = false
    @Published var pendingAsk: PureReadAskTurn?
    @Published private(set) var pendingSessionID: UUID?
    private(set) var pendingRequest: PendingRequest?
    @Published var ratings: [UUID: Bool] = [:]
    @Published var savedNoteTurnIDs: Set<UUID> = []
    @Published var isHistoryLoaded = false
    @Published var pendingWrites = 0
    var recentAnswer: (id: UUID, time: TimeInterval, feature: PureReadUsageFeature)?
    private var pendingContext: PureReadCompanionContext?
    private var pendingWebForNewSession = false
    private var askUpdates: AnyCancellable?

    init() {
        askUpdates = askStreamer.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
    }

    /// 当前正在后台或前台流式生成回答的会话 ID。
    var activeStreamingSessionID: UUID? {
        askStreamer.isRunning ? pendingSessionID : nil
    }

    /// 当前选中会话是否应展示 `pendingAsk`。
    var showsPendingInSelectedSession: Bool {
        guard pendingAsk != nil, let pendingSessionID else { return false }
        return selectedSessionID == pendingSessionID
    }

    func prepareAsk(_ turn: PureReadAskTurn, context: PureReadCompanionContext, request: PendingRequest) {
        pendingContext = context
        pendingAsk = turn
        pendingRequest = request
        if let selected = selectedSessionID, history.sessions.contains(where: { $0.id == selected }) {
            pendingSessionID = selected
            pendingWebForNewSession = false
        } else {
            let newID = UUID()
            selectedSessionID = newID
            pendingSessionID = newID
            pendingWebForNewSession = webForNewSession
            webForNewSession = false
        }
    }

    /// 用户主动点击「停止生成」：
    /// - 若已有正文输出，保存已生成部分供继续复制或重新生成；
    /// - 若尚无正文输出且是重新生成，恢复原回答；
    /// - 若尚无正文输出且是新提问，把原问题与引用还回输入框避免丢失。
    @discardableResult
    func stopPendingAsk() -> StopOutcome {
        let hasText = !askStreamer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAttachments = pendingAsk?.attachments?.isEmpty == false
        if hasText || hasAttachments {
            finishPendingAsk()
            return .keptPartial
        }
        let backup = pendingRequest?.replacedTurnBackup
        let targetSessionID = pendingSessionID
        let context = pendingContext
        let turn = pendingAsk
        if let backup, let targetSessionID, let index = history.sessions.firstIndex(where: { $0.id == targetSessionID }) {
            history.sessions[index].replaceTurn(backup)
            if let context {
                let engine = context.engine
                let bookKey = context.bookKey
                saveTurn(context: context) {
                    try await engine.store.replaceAskTurn(backup, sessionID: targetSessionID, bookKey: bookKey)
                }
            }
            discardPendingAsk()
            return .restoredBackup
        }
        discardPendingAsk()
        if let turn {
            return .restoredDraft(question: turn.question, reference: turn.reference)
        }
        return .discarded
    }

    func finishPendingAsk(answer: String? = nil) {
        if var turn = pendingAsk, let context = pendingContext, let targetSessionID = pendingSessionID {
            let text = answer ?? askStreamer.text
            let trimmedReasoning = askStreamer.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            if answer != nil {
                recordAnswer(turn, text: text, context: context, feature: turn.isPassage ? .selection : .ask)
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || turn.attachments?.isEmpty == false {
                turn.answer = text
                if !trimmedReasoning.isEmpty {
                    turn.reasoning = trimmedReasoning
                    turn.thinkingDuration = askStreamer.thinkingDuration
                }
                let finishedTurn = turn
                let engine = context.engine
                let bookKey = context.bookKey
                let isReplacement = pendingRequest?.replacedTurnBackup != nil
                if let index = history.sessions.firstIndex(where: { $0.id == targetSessionID }) {
                    if isReplacement {
                        history.sessions[index].replaceTurn(finishedTurn)
                        saveTurn(context: context) {
                            try await engine.store.replaceAskTurn(finishedTurn, sessionID: targetSessionID, bookKey: bookKey)
                        }
                    } else {
                        history.sessions[index].append(finishedTurn)
                        saveTurn(context: context) {
                            try await engine.store.appendAskTurn(finishedTurn, sessionID: targetSessionID, bookKey: bookKey)
                        }
                    }
                } else {
                    var session = PureReadAskSession(id: targetSessionID, createdAt: finishedTurn.createdAt)
                    session.webSearchEnabled = pendingWebForNewSession
                    session.append(finishedTurn)
                    let newSession = session
                    history.sessions.append(newSession)
                    saveTurn(context: context) {
                        try await engine.store.createAskSession(newSession, bookKey: bookKey)
                    }
                }
            } else if selectedSessionID == targetSessionID,
                      !history.sessions.contains(where: { $0.id == targetSessionID }) {
                selectedSessionID = nil
            }
        }
        discardPendingAsk()
    }

    func discardPendingAsk() {
        if let target = pendingSessionID,
           selectedSessionID == target,
           !history.sessions.contains(where: { $0.id == target }) {
            selectedSessionID = nil
        }
        pendingContext = nil
        pendingAsk = nil
        pendingSessionID = nil
        pendingRequest = nil
        pendingWebForNewSession = false
        askStreamer.reset()
    }

    func recordAnswer(_ turn: PureReadAskTurn, text: String, context: PureReadCompanionContext,
                      feature: PureReadUsageFeature = .ask) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        recentAnswer = (turn.id, ProcessInfo.processInfo.systemUptime, feature)
        context.track(.answer, answerID: turn.id, feature: feature)
    }

    func saveTurn(context: PureReadCompanionContext, _ save: @escaping () async throws -> Void) {
        guard !context.isPrivate else { return }
        pendingWrites += 1
        Task {
            defer { pendingWrites -= 1 }
            do {
                try await save()
            } catch {
                Toast.show("问答保存失败", kind: .warning)
            }
        }
    }
}

/// 未配置 API Key 时的引导卡片。
struct PureReadAIKeyMissingCard: View {
    let message: String
    let onConfigure: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("尚未配置 AI", systemImage: "key")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
            Text(message)
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Button("去设置", action: onConfigure)
                .font(.caption.weight(.semibold))
                .readingProminentButtonStyle()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// 弹出 AI 设置页（关闭后由调用方刷新 Key 状态）。
struct PureReadAISettingsSheet: View {
    @Binding var isPresented: Bool

    var body: some View {
        ReadingNavigationStack {
            PureReadAISettingsAndUsageView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { isPresented = false }
                    }
                }
        }
    }
}

/// 流式结果的通用展示：Markdown 正文 + 生成中指示 + 错误重试。
struct PureReadStreamingAnswerView: View {
    @ObservedObject var streamer: PureReadCompanionStreamer
    var placeholder: String = "正在思考…"
    var onRetry: (() -> Void)?
    let context: PureReadCompanionContext

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !streamer.reasoning.isEmpty {
                PureReadThinkingDisclosure(
                    text: streamer.reasoning,
                    isThinking: streamer.isThinking,
                    startedAt: streamer.thinkingStartedAt,
                    duration: streamer.thinkingDuration
                )
            }
            if streamer.text.isEmpty && streamer.reasoning.isEmpty && streamer.isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(streamer.toolProgress ?? placeholder)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            } else if !streamer.text.isEmpty {
                PureReadCitedAnswerView(raw: streamer.text, context: context)
            }
            if let error = streamer.errorMessage {
                HStack(spacing: 10) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusDanger)
                    if let onRetry {
                        Button("重试", action: onRetry)
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.plain)
                            .foregroundStyle(ReadingTheme.companionBlue)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}


// 人物辨认与问书共用的首字前加载提示。
struct PureReadCompanionLoading: View {
    let text: String
    var accent = ReadingTheme.companionBlue
    var ink = ReadingTheme.companionMuted

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { timeline in
                HStack(spacing: 3) {
                    ForEach(0..<3) { index in
                        let phase = timeline.date.timeIntervalSinceReferenceDate * 5 - Double(index) * 0.9
                        let breath = reduceMotion ? 1 : (sin(phase) + 1) / 2
                        Circle()
                            .fill(accent.opacity(0.25 + 0.75 * breath))
                            .frame(width: 5, height: 5)
                    }
                }
            }
            .accessibilityHidden(true)
            Text(text).font(.caption).foregroundStyle(ink)
        }
    }
}
