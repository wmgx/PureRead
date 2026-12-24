import PureReadAI
import PureReadFoundation
import SwiftUI
import UIKit

/// 伴读与续读回顾共用已读边界，网页仅供查证外部资料。
struct PureReadCompanionPanel: View {
    let context: PureReadCompanionContext
    enum Opening { case chat, explain, recap, completion }
    private let opening: Opening
    private let initialReference: PureReadAskTurn.Reference?
    private let onClose: (() -> Void)?
    private let notesInProgress: Bool
    @State private var isPreview: Bool
    @State private var didStart = false
    private let keepsAnsweringWhenDismissed: Bool
    var onRetryActivityChange: ((Bool) -> Void)?
    var onNotesRetried: (() async -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline)
    private var conversationFontSize = PureReadCompanionContext.conversationFontSize
    @AppStorage("pureread.companion.allowSpeculation") private var allowSpeculation: Bool = true

    @StateObject private var recapStreamer = PureReadCompanionStreamer()
    @StateObject private var conversation: PureReadCompanionConversation
    private var askStreamer: PureReadCompanionStreamer { conversation.askStreamer }
    @State private var aiConfig = PureReadAIProviderConfig()
    @State private var requestStatus: PureReadAIRequestStatus = .unconfigured
    @State private var showAISettings: Bool = false
    @State private var showRecap = false
    @State private var showArchive = false
    @State private var recapTier: PureReadRecapTier?
    @State private var showSessions = false
    @State private var showRename = false
    @State private var renamingSession: PureReadAskSession?
    @State private var renameDraft = ""
    @State private var graphCharacter: PureReadCharacterCardRequest?
    @State private var followsLatest = true
    @State private var isNearBottom = true
    @State private var pendingRecap: PureReadAskTurn?
    @State private var showClearHistory = false
    @State private var sessionSearchQuery = ""
    @State private var editingTurn: PureReadAskTurn?
    @State private var pendingRegenerateTurn: PureReadAskTurn?
    @AppStorage("pureread.companion.webModel") private var webModel = ""
    @State private var reference: PureReadAskTurn.Reference?
    private let onSaveAsHighlight: ((PureReadAskTurn, String) -> Void)?
    @State private var draft: String
    @State private var trackedOpen = false

    @State private var backfillProgress: (analyzed: Int, failed: Int, isProcessing: Bool)?
    @State private var isRetryingNotes = false
    @State private var dismissedFailureNotice = false
    @State private var showModelMenu = false
    @State private var availableModels: [String] = []
    @State private var isSwitchingModel = false
    @FocusState private var isInputFocused: Bool

    init(
        context: PureReadCompanionContext, opening: Opening = .chat, initialReference: PureReadAskTurn.Reference? = nil,
        onClose: (() -> Void)? = nil,
        onSaveAsHighlight: ((PureReadAskTurn, String) -> Void)? = nil,
        conversation: PureReadCompanionConversation? = nil,
        notesInProgress: Bool = false,
        onRetryActivityChange: ((Bool) -> Void)? = nil, onNotesRetried: (() async -> Void)? = nil
    ) {
        self.context = context
        self.opening = opening
        self.initialReference = initialReference
        self.onClose = onClose
        self.notesInProgress = notesInProgress
        _showRecap = State(initialValue: opening == .recap)
        _isPreview = State(initialValue: opening == .explain)
        self.keepsAnsweringWhenDismissed = conversation != nil
        _conversation = StateObject(wrappedValue: conversation ?? PureReadCompanionConversation())
        self.onRetryActivityChange = onRetryActivityChange
        self.onNotesRetried = onNotesRetried
        self.onSaveAsHighlight = onSaveAsHighlight
        _reference = State(initialValue: initialReference)
        if case .passage = initialReference {
            _draft = State(initialValue: "")
        } else {
            _draft = State(initialValue: initialReference?.suggestedQuestion ?? "")
        }
    }

    private var hasAPIKey: Bool { requestStatus != .unconfigured }
    private func isVisible(_ turn: PureReadAskTurn) -> Bool {
        context.source.isRead(turn.anchor.chapterIndex, at: context.anchor)
            && (turn.anchor.chapterIndex != context.anchor.chapterIndex || turn.anchor.charOffset <= context.anchor.charOffset)
    }

    private var visiblePendingAsk: PureReadAskTurn? {
        guard conversation.showsPendingInSelectedSession else { return nil }
        return conversation.pendingAsk.flatMap { isVisible($0) ? $0 : nil }
    }
    private var hasChatContent: Bool { !turns.isEmpty || visiblePendingAsk != nil }
    private var turns: [PureReadAskTurn] {
        conversation.history.turns(in: conversation.selectedSessionID).filter { isVisible($0) }
    }
    private func sessionTitle(_ session: PureReadAskSession) -> String {
        if let first = session.turns.first, !isVisible(first) { return "已隐藏后文会话" }
        return session.displayTitle
    }
    private var sortedSessions: [PureReadAskSession] {
        conversation.history.sessions.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private var currentSession: PureReadAskSession? {
        conversation.history.sessions.first { $0.id == conversation.selectedSessionID }
    }

    private var webEnabled: Bool {
        guard let currentSession else { return conversation.webForNewSession }
        return currentSession.webSearchEnabled == true
    }

    private func toggleWeb() {
        guard let id = conversation.selectedSessionID,
              let index = conversation.history.sessions.firstIndex(where: { $0.id == id }) else {
            conversation.webForNewSession.toggle()
            return
        }
        let enabled = !webEnabled
        conversation.history.sessions[index].webSearchEnabled = enabled
        let ctx = context
        conversation.saveTurn(context: ctx) {
            try await ctx.engine.store.setWebSearch(enabled, sessionID: id, bookKey: ctx.bookKey)
        }
    }

    private var totalChapters: Int { context.anchor.chapterIndex + 1 }
    private var failedChapters: Int { backfillProgress?.failed ?? 0 }
    private var canRetryNotes: Bool {
        hasAPIKey && backfillProgress?.isProcessing == false && !isRetryingNotes
    }
    private var statusAppearance: (color: Color, message: String?) {
        switch requestStatus {
        case .unconfigured: (ReadingTheme.companionMuted, "未配置 Key")
        case .unverified: (ReadingTheme.companionMuted, nil)
        case .succeeded: (ReadingTheme.statusHealthy, nil)
        case .failed(let reason): (ReadingTheme.statusDanger, reason)
        }
    }

    private var header: some View {
        HStack(spacing: 2) {
            Button {
                PRHaptics.selection()
                isInputFocused = false
                showModelMenu = false
                showSessions = true
            } label: {
                Image(systemName: "sidebar.leading")
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("会话列表")
            .disabled(!conversation.isHistoryLoaded)

            Button {
                guard currentSession != nil, canManageSessions else { return }
                beginRename(currentSession)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(currentSession.map { sessionTitle($0) } ?? "AI 伴读")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                    animatedReadingSubtitle
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.companionMuted)
                        .monospacedDigit()
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.leading, 4)
                .contentShape(Rectangle())
            }
            .accessibilityHint(currentSession != nil ? "重命名会话" : "")
            .allowsHitTesting(currentSession != nil && canManageSessions)

            Button {
                startNewChat()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.body.weight(.medium))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(!canStartNewChat)
            .opacity(canStartNewChat ? 1 : 0.35)
            .accessibilityLabel("发起新对话")

            Menu {
                Button("续读回顾") { showRecap = true }
                if !context.isPrivate {
                    Button("人物与设定") { showArchive = true }
                    if !context.readHighlights.isEmpty {
                        Button("用我的划线和批注提问", action: attachHighlights)
                            .disabled(!canManageSessions)
                    }
                }
                Divider()
                ForEach(PureReadQuickQuestion.allCases) { quick in
                    Button(quick.rawValue) { askQuickQuestion(quick) }
                        .disabled(!canStartAsk)
                }
            } label: {
                Image(systemName: "book")
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("续读回顾与快捷提问")

            Button { close() } label: {
                Image(systemName: onClose == nil ? "chevron.down" : "chevron.forward")
                    .font(.body.weight(.semibold))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("关闭伴读")
        }
        .font(.title3)
        .foregroundStyle(ReadingTheme.companionBlue)
        .buttonStyle(PureReadPressStyle())
        .padding(.horizontal, PRSpacing.xs)
        .padding(.vertical, PRSpacing.xs)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.companionBorder).frame(height: 0.5)
        }
    }

    private var canStartNewChat: Bool {
        conversation.isHistoryLoaded
            && (hasChatContent || conversation.selectedSessionID != nil || reference != nil || !draft.isEmpty || editingTurn != nil)
    }

    private var canManageSessions: Bool {
        conversation.isHistoryLoaded && !askStreamer.isRunning && conversation.pendingWrites == 0
    }

    @ViewBuilder
    private var animatedReadingSubtitle: some View {
        if #available(iOS 17.0, *), !reduceMotion {
            Text(readingSubtitle)
                .contentTransition(.numericText())
                .animation(PRMotion.standard, value: backfillProgress?.analyzed)
        } else {
            Text(readingSubtitle)
        }
    }

    private var readingSubtitle: String {
        if askStreamer.isRunning && conversation.showsPendingInSelectedSession {
            if askStreamer.isThinking { return "正在思考…" }
            if let progress = askStreamer.toolProgress, !progress.isEmpty { return progress }
            return "正在生成回答…"
        }
        if recapStreamer.isRunning { return "正在生成回顾…" }
        let chapter = "读到第 \(totalChapters) 章"
        if let progress = backfillProgress, progress.isProcessing || isRetryingNotes {
            return "\(chapter) · 正在整理前情"
        }
        return chapter
    }

    private var failureNotice: some View {
        HStack(spacing: 8) {
            Text("\(failedChapters) 章分析失败，人物信息可能不全")
                .foregroundStyle(ReadingTheme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("重试", action: retryNotes)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.companionBlue)
                .disabled(!canRetryNotes)
            Button {
                dismissedFailureNotice = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("关闭分析提示")
            .foregroundStyle(ReadingTheme.companionMuted)
        }
        .font(.caption)
        .buttonStyle(.plain)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .background(ReadingTheme.companionWarning, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
        .padding(.horizontal, 16)
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
            if value.translation.width < -40, abs(value.translation.height) < 35 {
                dismissedFailureNotice = true
            }
        })
    }

    private func retryNotes() {
        isRetryingNotes = true
        onRetryActivityChange?(true)
        Task {
            defer {
                isRetryingNotes = false
                onRetryActivityChange?(false)
            }
            await context.engine.retryFailedChapters(
                bookKey: context.bookKey, source: context.source, through: context.anchor.chapterIndex
            )
            await refreshBackfillProgress()
            await refreshRequestStatus()
            await onNotesRetried?()
        }
    }

    private func refreshBackfillProgress() async {
        backfillProgress = await context.engine.backfillProgress(
            bookKey: context.bookKey, through: context.anchor.chapterIndex, readChapters: context.source.readChapters
        )
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        if #available(iOS 16.0, *), onClose == nil {
            panel
                .presentationDetents(isPreview ? [.height(316), .large] : [.large], selection: Binding(
                    get: { isPreview ? .height(316) : .large },
                    set: { if $0 == .large { isPreview = false } }
                ))
                .presentationDragIndicator(.visible)
        } else {
            panel
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("选句轻解").font(.headline)
                Text(context.source.title(context.anchor.chapterIndex))
                    .font(.caption).lineLimit(1).foregroundStyle(ReadingTheme.companionMuted)
                Spacer()
                if askStreamer.isRunning && conversation.showsPendingInSelectedSession {
                    Button {
                        stopGeneration()
                    } label: {
                        Text("停止")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.companionBlue)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
                    }
                    .accessibilityLabel("停止生成")
                }
                Button(action: close) {
                    Image(systemName: "xmark").font(.subheadline).frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭轻解")
            }
            .padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let initialReference { PureReadCompanionQuote(reference: initialReference) }
                    if !conversation.isHistoryLoaded {
                        PureReadCompanionLoading(text: "正在准备…")
                    } else if !hasAPIKey {
                        PureReadAIKeyMissingCard(message: "配置后即可解释这段话。") { showAISettings = true }
                    } else if let pending = visiblePendingAsk, pending.reference == initialReference {
                        pendingAnswer
                    } else if let turn = turns.last, turn.reference == initialReference, turn.anchor == context.anchor {
                        answerRow(turn, preceding: [])
                    } else {
                        PureReadCompanionLoading(text: "正在读上文…")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }
            Button {
                PRHaptics.tap(intensity: 0.7)
                withAnimation(reduceMotion ? nil : PRMotion.standard) { isPreview = false }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    isInputFocused = true
                }
            } label: {
                HStack {
                    Image(systemName: "bubble.left.and.bubble.right")
                    Text("继续追问").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "arrow.up.right")
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
                .foregroundStyle(ReadingTheme.companionBlue)
                .background(ReadingTheme.companionBlueSoft, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
            }
            .padding(.vertical, 10)
        }
        .padding(.horizontal, 20)
        .foregroundStyle(ReadingTheme.ink)
        .buttonStyle(.plain)
    }

    private var chat: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                VStack(spacing: 0) {
                    header
                        .background(ReadingTheme.companionPaper)
                        .zIndex(1)
                    if failedChapters > 0, !dismissedFailureNotice { failureNotice }
                    if !conversation.isHistoryLoaded {
                        ProgressView("正在读取会话…")
                            .font(.footnote)
                            .foregroundStyle(ReadingTheme.companionMuted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if hasChatContent {
                        chatList.clipped()
                    } else if let reference {
                        VStack(spacing: 14) {
                            Text(context.source.title(context.anchor.chapterIndex))
                                .font(.caption).foregroundStyle(ReadingTheme.companionMuted)
                            Text(reference.label).font(context.bodyFont(size: conversationFontSize + 2))
                                .lineLimit(7).lineSpacing(5).multilineTextAlignment(.center)
                        }
                        .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        emptyConversation
                    }
                }
                .accessibilityHidden(showModelMenu || showSessions)

                if showModelMenu {
                    Color.black.opacity(0.15)
                        .onTapGesture { showModelMenu = false }
                        .accessibilityHidden(true)
                    modelMenu
                        .padding(.horizontal, PRSpacing.md)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.96, anchor: .bottomLeading).combined(with: .opacity))
                }
            }
            if canStartAsk, draft.isEmpty, reference == nil, editingTurn == nil, let last = turns.last, last.isPassage {
                PureReadFollowUpChips(items: [
                    .init(id: "prior", title: "前文有何关联？") {
                        ask("前文有哪些原句能帮助理解刚才的选段？", display: "前文有何关联？", usesTools: true)
                    },
                    .init(id: "angle", title: "换个角度理解") {
                        ask("对照原文说说选段还有哪些理解，各有什么依据？", display: "换个角度理解", usesTools: true)
                    }
                ])
            }
            if !hasAPIKey && conversation.isHistoryLoaded && (hasChatContent || reference != nil) {
                Button("配置 AI 后开始对话") { showAISettings = true }
                    .font(.footnote).foregroundStyle(ReadingTheme.companionBlue)
                    .frame(minHeight: 44)
            }
            inputBar
        }
    }

    private var panel: some View {
        ZStack {
            if showRecap { recapSheet }
            else if showArchive {
                PureReadBookArchive(context: context, onSelect: { graphCharacter = $0 }, onClose: { showArchive = false })
            }
            else if isPreview { preview }
            else { chat }
        }
        .background(ReadingTheme.companionPaper.ignoresSafeArea())
        .overlay { sessionsDrawer }
        .animation(PRMotion.adaptive(PRMotion.standard, reduceMotion: reduceMotion), value: showModelMenu)
        .accessibilityAction(.escape) {
            if showSessions { showSessions = false }
            else if showModelMenu { showModelMenu = false }
            else { close() }
        }
        .task(id: "\(context.anchor.chapterIndex)-\(notesInProgress)") {
            if !context.isPrivate { await refreshBackfillProgress() }
        }
        .onChange(of: askStreamer.isRunning || recapStreamer.isRunning || notesInProgress) { running in
            if !running { Task { await refreshRequestStatus() } }
        }
        .task {
            if !trackedOpen {
                context.track(.panel)
                if draft.isEmpty { context.track(.askFromPanel) }
                trackedOpen = true
            }
            if !conversation.isHistoryLoaded { await loadHistory() }
            await refreshRequestStatus()
            startIfNeeded()
        }
        .onDisappear {
            finishRecap(pendingRecap, answer: recapStreamer.text)
            pendingRecap = nil
            recapStreamer.cancel()
            if !keepsAnsweringWhenDismissed { finishPendingAsk() }
        }
        .accessibilityHidden(graphCharacter != nil)
        .overlay {
            if let person = graphCharacter { characterOverlay(person) }
        }
        .onChange(of: canStartAsk) { ready in if ready { startIfNeeded() } }
        .onChange(of: context.anchor) { [previous = context.anchor] next in
            guard onClose != nil else { return }
            isPreview = false
            if (next.chapterIndex, next.charOffset) < (previous.chapterIndex, previous.charOffset) {
                if draft == reference?.suggestedQuestion { draft = "" }
                reference = nil
            }
        }
        .sheet(isPresented: $showAISettings, onDismiss: {
            Task {
                await refreshRequestStatus()
                if !askStreamer.isRunning {
                    finishPendingAsk()
                    if conversation.pendingWrites == 0 { await loadHistory() }
                }
                startIfNeeded()
            }
        }) {
            PureReadAISettingsSheet(isPresented: $showAISettings)
        }
        .alert("重命名会话", isPresented: $showRename, presenting: renamingSession) { session in
            TextField("会话标题", text: $renameDraft)
            Button("保存") { Task { await renameSession(session) } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "重新生成此回答？",
            isPresented: Binding(
                get: { pendingRegenerateTurn != nil },
                set: { if !$0 { pendingRegenerateTurn = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRegenerateTurn
        ) { turn in
            let count = followingTurnCount(after: turn)
            Button("重新生成并替换后续 \(count) 轮", role: .destructive) {
                pendingRegenerateTurn = nil
                Task { await regenerateTurn(turn, truncateFollowing: true) }
            }
            Button("取消", role: .cancel) { pendingRegenerateTurn = nil }
        } message: { turn in
            let count = followingTurnCount(after: turn)
            Text("为了保持上下文一致，重新生成此条将同时移除其后的 \(count) 轮对话。")
        }
        .onChange(of: isInputFocused) { focused in
            if focused { showModelMenu = false }
        }
        .onChange(of: showSessions) { showing in
            if !showing { sessionSearchQuery = "" }
        }
    }

    private func characterOverlay(_ person: PureReadCharacterCardRequest) -> some View {
        let style = PureReadCharacterPaperStyle(theme: colorScheme == .dark ? .slate : .paper, isDark: colorScheme == .dark)
        return PureReadCharacterPopover(style: style, onClose: { graphCharacter = nil }) {
            PureReadCharacterCard(request: person, style: style) { name, _ in
                graphCharacter = nil
                showArchive = false
                reference = person.term == nil ? .character(name) : .term(name)
                draft = reference?.suggestedQuestion ?? ""
            }
        }
        .id(person.id)
    }

    private func startIfNeeded() {
        guard !didStart, conversation.isHistoryLoaded, hasAPIKey, !Task.isCancelled else { return }
        if opening == .recap {
            didStart = true
            startRecap(suggestedTier)
            return
        }
        guard opening == .completion || opening == .explain else { return }
        if askStreamer.isRunning {
            didStart = true
            if opening == .explain, conversation.pendingAsk?.reference == initialReference, conversation.pendingAsk?.anchor == context.anchor {
                reference = nil
                draft = ""
            } else {
                isPreview = false
                if opening == .completion { draft = PureReadQuickQuestion.bookReview }
            }
            return
        }
        guard canStartAsk else { return }
        didStart = true
        reference = nil
        draft = ""
        if opening == .explain, let turn = turns.last, turn.reference == initialReference,
           turn.question == initialReference?.suggestedQuestion, turn.anchor == context.anchor { return }
        // 选段和完结解读各自开一个话题，避免把上次聊天内容自动带入。
        selectSession(nil)
        conversation.webForNewSession = false
        if opening == .completion {
            ask(PureReadQuickQuestion.bookReview, display: "完结解读", usesTools: true)
        } else if let initialReference {
            let question = initialReference.suggestedQuestion
            ask(question, display: question, usesTools: false, reference: initialReference)
        }
    }

    private var chatList: some View {
        GeometryReader { geo in
            let viewportHeight = geo.size.height
            let columnWidth = min(680, max(0, geo.size.width - 40))
            let maxBubbleWidth = columnWidth * 0.82
            let messages = turns + [visiblePendingAsk].compactMap { $0 }
            let streamingHere = askStreamer.isRunning && conversation.showsPendingInSelectedSession
            let showJumpButton = streamingHere ? !followsLatest : !isNearBottom
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 20) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, turn in
                            let isPending = turn.id == visiblePendingAsk?.id
                            VStack(alignment: .leading, spacing: 12) {
                                dateDivider(for: turn.createdAt, after: index > 0 ? messages[index - 1].createdAt : nil)
                                questionBubble(turn, maxWidth: maxBubbleWidth, isPending: isPending)
                                    .modifier(CompanionArrival(animated: isPending && !reduceMotion, horizontalOffset: 8))

                                Group {
                                    if isPending {
                                        pendingAnswer
                                    } else {
                                        answerRow(turn, preceding: messages[..<index])
                                    }
                                }
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .modifier(CompanionArrival(animated: isPending && !reduceMotion))
                            }
                            .frame(maxWidth: columnWidth)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                            .id(turn.id)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("latest")
                            .background(
                                GeometryReader { anchorGeo in
                                    Color.clear.preference(
                                        key: ChatBottomAnchorKey.self,
                                        value: anchorGeo.frame(in: .named("chatScroll")).maxY
                                    )
                                }
                            )
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                }
                .coordinateSpace(name: "chatScroll")
                .readingDismissKeyboardOnScroll()
                .onPreferenceChange(ChatBottomAnchorKey.self) { bottomY in
                    let near = bottomY <= viewportHeight + 72
                    let shouldFollow = bottomY <= viewportHeight + 36
                    Task { @MainActor in
                        if isNearBottom != near { isNearBottom = near }
                        if shouldFollow, !followsLatest {
                            followsLatest = true
                        }
                    }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { value in
                    if streamingHere, value.translation.height > 8,
                       value.translation.height > abs(value.translation.width) {
                        followsLatest = false
                    }
                })
                .onAppear {
                    followsLatest = true
                    isNearBottom = true
                    proxy.scrollTo("latest", anchor: .bottom)
                }
                .onChange(of: conversation.selectedSessionID) { _ in
                    followsLatest = true
                    isNearBottom = true
                    DispatchQueue.main.async {
                        proxy.scrollTo("latest", anchor: .bottom)
                    }
                }
                .onChange(of: turns.last?.id) { last in
                    if last != nil, followsLatest {
                        withAnimation(reduceMotion ? nil : PRMotion.fade) {
                            proxy.scrollTo("latest", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: visiblePendingAsk?.id) { id in
                    if id != nil {
                        followsLatest = true
                        isNearBottom = true
                        withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                            proxy.scrollTo("latest", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: askStreamer.text) { _ in
                    if followsLatest && streamingHere { proxy.scrollTo("latest", anchor: .bottom) }
                }
                .onChange(of: askStreamer.reasoning) { _ in
                    if followsLatest && streamingHere { proxy.scrollTo("latest", anchor: .bottom) }
                }
                .task(id: turns.last?.id) {
                    guard let last = turns.last, last.attachments?.isEmpty == false else { return }
                    await Task.yield()
                    if followsLatest && !Task.isCancelled { proxy.scrollTo(last.id, anchor: .top) }
                }
                .overlay(alignment: .bottom) {
                    if showJumpButton {
                        Button {
                            PRHaptics.tap(intensity: 0.7)
                            followsLatest = true
                            isNearBottom = true
                            withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                                proxy.scrollTo("latest", anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.companionBlue)
                                .frame(width: 38, height: 38)
                                .background(ReadingTheme.surface, in: Circle())
                                .overlay(Circle().strokeBorder(ReadingTheme.companionBorder, lineWidth: 0.75))
                                .shadow(color: .black.opacity(0.09), radius: 6, y: 2)
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(PureReadPressStyle(scale: 0.94))
                        .accessibilityLabel("回到最新回答")
                        .padding(.bottom, 10)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                .animation(PRMotion.adaptive(PRMotion.snappy, reduceMotion: reduceMotion), value: showJumpButton)
            }
        }
    }

    private var pendingAnswer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !askStreamer.reasoning.isEmpty {
                PureReadThinkingDisclosure(
                    text: askStreamer.reasoning,
                    isThinking: askStreamer.isThinking,
                    startedAt: askStreamer.thinkingStartedAt,
                    duration: askStreamer.thinkingDuration
                )
            }
            if askStreamer.isRunning, askStreamer.text.isEmpty, askStreamer.reasoning.isEmpty {
                PureReadCompanionLoading(text: askStreamer.toolProgress ?? "正在组织回答…")
            } else if !askStreamer.text.isEmpty {
                if askStreamer.isRunning, !reduceMotion {
                    TimelineView(.periodic(from: .distantPast, by: 0.5)) { timeline in
                        streamingText(cursorOpacity: timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0)
                    }
                } else {
                    streamingText(cursorOpacity: askStreamer.isRunning ? 1 : nil)
                }
            }
            if let error = askStreamer.errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.statusDanger)
                            .padding(.top, 1)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.statusDanger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 14) {
                        if conversation.pendingRequest != nil {
                            Button {
                                PRHaptics.tap(intensity: 0.8)
                                retryPendingAsk()
                            } label: {
                                Label("重试", systemImage: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.companionBlue)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canStartAsk)
                        }
                        if !askStreamer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("保留已生成内容") {
                                PRHaptics.selection()
                                finishPendingAsk()
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .buttonStyle(.plain)
                        } else {
                            Button("放弃") {
                                PRHaptics.selection()
                                conversation.discardPendingAsk()
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ReadingTheme.statusDanger.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(ReadingTheme.statusDanger.opacity(0.22), lineWidth: 0.5)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : PRMotion.fade, value: askStreamer.text.isEmpty)
    }

    private func streamingText(cursorOpacity: Double?) -> some View {
        PureReadCitedAnswerView(raw: askStreamer.text, cursorOpacity: cursorOpacity, context: context)
            .transition(reduceMotion ? .opacity : .offset(y: 6).combined(with: .opacity))
    }

    private var emptyConversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PRSpacing.xl) {
                if hasAPIKey {
                    Text("读到这里，想问点什么？")
                        .font(.system(.title2, design: .serif).weight(.semibold))
                } else {
                    VStack(alignment: .leading, spacing: PRSpacing.xs) {
                        Text("和 AI 一起读这本书")
                            .font(.system(.title2, design: .serif).weight(.semibold))
                        Text("接入模型后，可以追问选段、回顾前情，或聊聊书里的人物。")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Button("配置 AI 后开始对话") { showAISettings = true }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.companionBlue)
                            .frame(minHeight: 44)
                    }
                }

                VStack(spacing: 0) {
                    readingAction("续读回顾", icon: "clock.arrow.circlepath", separator: !context.isPrivate) { showRecap = true }
                    if !context.isPrivate {
                        readingAction("人物与设定", icon: "books.vertical", separator: !context.readHighlights.isEmpty) { showArchive = true }
                        if !context.readHighlights.isEmpty {
                            readingAction("问我的划线", icon: "highlighter", separator: false, action: attachHighlights)
                        }
                    }
                }
                .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))

                if hasAPIKey {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("聊聊这一章")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .padding(.bottom, PRSpacing.xxs)
                        ForEach(suggestedQuestions) { quick in
                            Button { askQuickQuestion(quick) } label: {
                                HStack {
                                    Text(quick.rawValue).font(.subheadline)
                                    Spacer()
                                    Image(systemName: "arrow.up.left")
                                        .font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .disabled(!canStartAsk)
                        }
                    }
                }
            }
            .foregroundStyle(ReadingTheme.ink)
            .frame(maxWidth: 540, alignment: .leading)
            .padding(.horizontal, PRSpacing.page)
            .padding(.vertical, PRSpacing.xl)
        }
        .buttonStyle(.plain)
    }

    private func readingAction(_ title: String, icon: String, separator: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PureReadSettingsRow(title: title, icon: icon, showsSeparator: separator)
        }
    }

    @ViewBuilder
    private func dateDivider(for date: Date, after previous: Date?) -> some View {
        if let previous, !Calendar.current.isDate(previous, inSameDayAs: date) {
            HStack(spacing: 8) {
                Rectangle().fill(ReadingTheme.companionBorder).frame(height: 1)
                Text(date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))))
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.companionMuted)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Rectangle().fill(ReadingTheme.companionBorder).frame(height: 1)
            }
            .padding(.vertical, 4)
        }
    }

    private func questionBubble(_ turn: PureReadAskTurn, maxWidth: CGFloat, isPending: Bool = false) -> some View {
        let isEditingThis = editingTurn?.id == turn.id
        return VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .leading, spacing: 7) {
                if let reference = turn.reference { PureReadCompanionQuote(reference: reference) }
                Text(turn.question)
                    .font(context.bodyFont(size: conversationFontSize))
                    .foregroundStyle(ReadingTheme.ink)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(ReadingTheme.companionBlueSoft, in: CompanionQuestionBubble())
            .overlay {
                if isEditingThis {
                    CompanionQuestionBubble()
                        .stroke(ReadingTheme.companionBlue, lineWidth: 1.5)
                }
            }
            .contentShape(CompanionQuestionBubble())
            .contextMenu {
                Button {
                    UIPasteboard.general.string = turn.question
                    PRHaptics.selection()
                    Toast.show("已复制问题")
                } label: {
                    Label("复制问题", systemImage: "doc.on.doc")
                }
                if !isPending {
                    Button {
                        beginEditTurn(turn)
                    } label: {
                        Label("编辑并重发", systemImage: "pencil")
                    }
                    .disabled(!canStartAsk)
                    Divider()
                    Button(role: .destructive) {
                        Task { await deleteTurn(turn, isRecap: false) }
                    } label: {
                        Label("删除此轮对话", systemImage: "trash")
                    }
                    .disabled(!canStartAsk)
                }
            }
            if turn.anchor.chapterIndex != context.anchor.chapterIndex {
                Text("第 \(turn.anchor.chapterIndex + 1) 章")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.companionMuted)
            }
        }
        .frame(maxWidth: maxWidth, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    // 同一阅读位置的追问沿用最近的选段。换人物、换位置或换会话后不再关联。
    private func noteAction(for turn: PureReadAskTurn, preceding: ArraySlice<PureReadAskTurn>) -> (() -> Void)? {
        let origin = turn.reference == nil
            ? preceding.last { $0.reference != nil || $0.anchor != turn.anchor }
            : turn
        guard let onSaveAsHighlight, let origin, origin.anchor == turn.anchor,
              case .passage(let quote) = origin.reference else { return nil }
        return {
            conversation.savedNoteTurnIDs.insert(turn.id)
            onSaveAsHighlight(turn, quote)
        }
    }

    private func answerRow(_ turn: PureReadAskTurn, preceding: ArraySlice<PureReadAskTurn>) -> some View {
        let ratingBinding = Binding<Bool?>(
            get: { conversation.ratings[turn.id] },
            set: { conversation.ratings[turn.id] = $0 }
        )
        return VStack(alignment: .leading, spacing: 8) {
            if let reasoning = turn.reasoning, !reasoning.isEmpty {
                PureReadThinkingDisclosure(
                    text: reasoning,
                    isThinking: false,
                    duration: turn.thinkingDuration
                )
            }
            if let attachments = turn.attachments {
                ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                    PureReadCompanionChart(
                        attachment: attachment, chapter: context.anchor.chapterIndex,
                        onPerson: { name, asOf in openGraphCharacter(name, asOf: asOf, turn: turn) },
                        onChapter: context.onJumpToText.map { jump in
                            { index in if index <= context.anchor.chapterIndex { jump(index, "") } }
                        }
                    )
                }
            }
            PureReadCitedAnswerView(
                raw: turn.answer, secondaryInk: ReadingTheme.companionMuted,
                onExpandCitations: { context.track(.citation, chapter: turn.anchor.chapterIndex) },
                actions: PureReadAnswerRating(
                    context: context, id: turn.id, chapter: turn.anchor.chapterIndex, feature: turn.isPassage ? .selection : .ask,
                    onSave: noteAction(for: turn, preceding: preceding),
                    onCopy: {
                        UIPasteboard.general.string = PureReadCitedAnswer.parse(turn.answer).body
                        Toast.show("已复制回答")
                    },
                    onCopyFull: {
                        UIPasteboard.general.string = turn.answer
                        Toast.show("已复制原文及出处")
                    },
                    onRegenerate: { requestRegenerate(turn) },
                    onDelete: { Task { await deleteTurn(turn, isRecap: false) } },
                    isSaved: conversation.savedNoteTurnIDs.contains(turn.id),
                    canMutate: canStartAsk,
                    externalRating: ratingBinding,
                    compact: true
                ),
                context: context, anchor: turn.anchor
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openGraphCharacter(_ name: String, asOf: Int, turn: PureReadAskTurn) {
        let chapter = min(asOf, context.anchor.chapterIndex)
        let readContext = context.withAnchor(chapter == context.anchor.chapterIndex ? context.anchor
            : .init(chapterIndex: chapter, charOffset: chapter == turn.anchor.chapterIndex ? turn.anchor.charOffset : 0))
        Task {
            let insights = await context.engine.store.insights(bookKey: context.bookKey, upToChapter: chapter)
                .filter { $0.chapterIndex < chapter && context.source.isRead($0.chapterIndex, at: context.anchor) }
            let person = PureReadCharacterIndex(insights: insights).identities(matching: name).first
            let reminder = person.map {
                PureReadCharacterLookup.reminder(for: $0, at: chapter, insights: insights)
            }
            graphCharacter = PureReadCharacterCardRequest(title: person?.name ?? name, reminder: reminder, context: readContext)
        }
    }

    private func recapHistoryRow(_ turn: PureReadAskTurn) -> some View {
        PureReadRecapHistoryRow(turn: turn, chapterTitle: context.source.title(turn.anchor.chapterIndex), context: context)
            .historyRow()
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                deleteTurnButton(turn, isRecap: true)
            }
    }

    private func deleteTurnButton(_ turn: PureReadAskTurn, isRecap: Bool) -> some View {
        Button(role: .destructive) {
            Task { await deleteTurn(turn, isRecap: isRecap) }
        } label: {
            Label("删除", systemImage: "trash")
        }
        .disabled(conversation.pendingWrites > 0 || askStreamer.isRunning)
    }

    private var sessionsDrawer: some View {
        GeometryReader { geo in
            PRSideDrawer(
                isPresented: $showSessions,
                width: min(geo.size.width * 0.86, 400),
                hasSwipeActions: true
            ) {
                sessionsSheet
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ReadingTheme.companionPaper.ignoresSafeArea(edges: .bottom))
            }
        }
        .allowsHitTesting(showSessions)
    }

    private var filteredSessions: [PureReadAskSession] {
        let keyword = sessionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return sortedSessions }
        return sortedSessions.filter { session in
            if sessionTitle(session).localizedCaseInsensitiveContains(keyword) { return true }
            return session.turns.contains { turn in
                guard isVisible(turn) else { return false }
                return turn.question.localizedCaseInsensitiveContains(keyword)
                    || turn.answer.localizedCaseInsensitiveContains(keyword)
                    || (turn.reference?.label.localizedCaseInsensitiveContains(keyword) == true)
            }
        }
    }

    private var sessionsSheet: some View {
        let query = sessionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSearching = !query.isEmpty
        let sessions = filteredSessions
        let calendar = Calendar.current
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: Date())) ?? .distantPast
        let pinnedSessions = sessions.filter(\.pinned)
        let unpinned = sessions.filter { !$0.pinned }
        let todaySessions = unpinned.filter { calendar.isDateInToday($0.updatedAt) }
        let yesterdaySessions = unpinned.filter { calendar.isDateInYesterday($0.updatedAt) }
        let weekSessions = unpinned.filter {
            !calendar.isDateInToday($0.updatedAt) && !calendar.isDateInYesterday($0.updatedAt) && $0.updatedAt >= sevenDaysAgo
        }
        let earlierSessions = unpinned.filter {
            !calendar.isDateInToday($0.updatedAt) && !calendar.isDateInYesterday($0.updatedAt) && $0.updatedAt < sevenDaysAgo
        }

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("本书对话")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    showSessions = false
                } label: {
                    PureReadToolbarIcon(systemName: "xmark")
                }
                .buttonStyle(PureReadPressStyle())
                .accessibilityLabel("关闭会话列表")
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Button {
                startNewChat()
            } label: {
                Label("新对话", systemImage: "square.and.pencil")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.companionBlue)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 14)
                    .background(ReadingTheme.companionBlueSoft, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PureReadPressStyle())
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            if !conversation.history.sessions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.footnote)
                        .foregroundStyle(ReadingTheme.companionMuted)
                    TextField("搜索对话记录", text: $sessionSearchQuery)
                        .font(.subheadline)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                    if !sessionSearchQuery.isEmpty {
                        Button {
                            sessionSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(ReadingTheme.companionMuted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(ReadingTheme.companionChip.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }

            if conversation.pendingWrites > 0 {
                PureReadCompanionLoading(text: "正在保存会话…")
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
            } else if backfillProgress?.isProcessing == true || isRetryingNotes {
                PureReadCompanionLoading(text: "正在分析章节…")
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
            }

            List {
                if conversation.history.sessions.isEmpty {
                    Text("暂无会话")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.companionMuted)
                        .listRowBackground(ReadingTheme.companionPaper)
                } else if isSearching {
                    if sessions.isEmpty {
                        Text("未找到与「\(query)」相关的对话")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.companionMuted)
                            .listRowBackground(ReadingTheme.companionPaper)
                    } else {
                        sessionSection("搜索结果（\(sessions.count)）", sessions: sessions)
                    }
                } else {
                    sessionSection("置顶", sessions: pinnedSessions)
                    sessionSection("今天", sessions: todaySessions)
                    sessionSection("昨天", sessions: yesterdaySessions)
                    sessionSection("最近 7 天", sessions: weekSessions)
                    sessionSection("更早", sessions: earlierSessions)
                }
                if !isSearching && (!conversation.history.sessions.isEmpty || !conversation.history.recaps.isEmpty) {
                    Section {
                        Button("清空本书问答", role: .destructive) { showClearHistory = true }
                            .font(.subheadline)
                            .disabled(recapStreamer.isRunning)
                    }
                    .listRowBackground(ReadingTheme.companionPaper)
                }
            }
            .listStyle(.plain)
            .companionListBackground()
            .readingDismissKeyboardOnScroll()
            .disabled(conversation.pendingWrites > 0)
        }
        .confirmationDialog("清空本书问答？", isPresented: $showClearHistory, titleVisibility: .visible) {
            Button("清空本书问答", role: .destructive) { Task { await clearHistory() } }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func sessionSection(_ title: String, sessions: [PureReadAskSession]) -> some View {
        if !sessions.isEmpty {
            Section(title) {
                ForEach(sessions) { session in
                    sessionRow(session)
                        .listRowInsets(.init(top: 3, leading: 12, bottom: 3, trailing: 12))
                        .listRowSeparator(.hidden)
                        .listRowBackground(ReadingTheme.companionPaper)
                }
            }
        }
    }

    private func sessionRow(_ session: PureReadAskSession) -> some View {
        let isSelected = session.id == conversation.selectedSessionID
        let isStreamingThis = session.id == conversation.activeStreamingSessionID
        return Button {
            PRHaptics.selection()
            selectSession(session.id)
            showSessions = false
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        if session.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ReadingTheme.companionBlue)
                        }
                        Text(sessionTitle(session))
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? ReadingTheme.companionBlue : ReadingTheme.ink)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        if isStreamingThis {
                            Circle()
                                .fill(ReadingTheme.companionBlue)
                                .frame(width: 6, height: 6)
                            Text("正在生成…")
                                .foregroundStyle(ReadingTheme.companionBlue)
                        } else {
                            if let last = session.turns.last(where: { isVisible($0) }) {
                                Text("第 \(last.anchor.chapterIndex + 1) 章 ·")
                            }
                            TimelineView(.everyMinute) { timeline in
                                Text(session.relativeUpdateLabel(now: timeline.date))
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.companionBlue)
                        .accessibilityLabel("当前会话")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? ReadingTheme.companionBlueSoft.opacity(0.65) : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                Task { await togglePinSession(session) }
            } label: {
                Label(session.pinned ? "取消置顶" : "置顶对话", systemImage: session.pinned ? "pin.slash" : "pin")
            }
            Button {
                beginRename(session)
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive) {
                Task { await deleteSession(session.id) }
            } label: {
                Label("删除对话", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await togglePinSession(session) }
            } label: {
                Label(session.pinned ? "取消置顶" : "置顶", systemImage: session.pinned ? "pin.slash" : "pin")
            }
            .tint(ReadingTheme.companionBlueFill)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await deleteSession(session.id) }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - 续读回顾

    private var recapSheet: some View {
        ReadingNavigationStack {
            List {
                if hasAPIKey {
                    recapSection.historyRow()
                } else {
                    PureReadAIKeyMissingCard(message: "配置 API Key 后即可生成续读回顾。") {
                        showAISettings = true
                    }
                    .historyRow()
                }
                ForEach(conversation.history.recaps.filter { isVisible($0) }.reversed()) { recapHistoryRow($0) }
            }
            .listStyle(.plain)
            .navigationTitle("续读回顾")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(opening == .recap ? "关闭" : "返回") {
                        if opening == .recap { close() } else { showRecap = false }
                    }
                }
            }
        }
    }

    private var suggestedTier: PureReadRecapTier {
        guard let lastReadAt = context.lastReadAt else { return .recent }
        return PureReadRecapTier.forGap(Date().timeIntervalSince(lastReadAt))
    }

    private var recapSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("续读回顾", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                if recapTier != nil {
                    Menu {
                        ForEach(PureReadRecapTier.allCases, id: \.self) { tier in
                            Button(tier.displayName) { startRecap(tier) }
                        }
                    } label: {
                        Label(recapTier?.displayName ?? "", systemImage: "chevron.up.chevron.down")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .disabled(recapStreamer.isRunning || !conversation.isHistoryLoaded)
                }
            }
            if recapTier == nil {
                Button {
                    startRecap(suggestedTier)
                } label: {
                    Text("生成\(suggestedTier.displayName)")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .readingProminentButtonStyle()
                .disabled(!conversation.isHistoryLoaded)
                Text("只回顾你已经读过的内容，不会透露后文。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else if pendingRecap != nil {
                PureReadStreamingAnswerView(
                    streamer: recapStreamer,
                    placeholder: "正在回顾已读内容…",
                    onRetry: { if let recapTier { startRecap(recapTier) } },
                    context: context
                )
            }
        }
        .padding(14)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func startRecap(_ tier: PureReadRecapTier) {
        guard conversation.isHistoryLoaded, !recapStreamer.isRunning else { return }
        let event: PureReadUsageEvent = switch tier {
        case .brief: .recapBrief
        case .recent: .recapStandard
        case .full: .recapDetailed
        }
        context.track(event)
        trackReask()
        recapTier = tier
        let ctx = context
        let turn = PureReadAskTurn(question: "续读回顾 · \(tier.displayName)", anchor: ctx.anchor)
        pendingRecap = turn
        recapStreamer.start({
            try await ctx.engine.streamRecap(
                bookKey: ctx.bookKey, source: ctx.source, anchor: ctx.anchor,
                tier: tier, currentChapterText: ctx.currentChapterText
            )
        }, onFinish: { answer in
            pendingRecap = nil
            conversation.recordAnswer(turn, text: answer, context: context, feature: .recap)
            finishRecap(turn, answer: answer)
            recapStreamer.reset()
        })
    }

    // MARK: - 问答

    private func attachHighlights() {
        let count = context.readHighlights.count
        guard count > 0 else { return }
        reference = .highlights(count)
        if draft.isEmpty { draft = reference?.suggestedQuestion ?? "" }
    }

    private func askQuickQuestion(_ quick: PureReadQuickQuestion) {
        let event: PureReadUsageEvent = switch quick {
        case .whatJustHappened: .quickRecent
        case .background: .quickBackground
        default: .quickQuestion
        }
        context.track(event)
        ask(quick.prompt, display: quick.rawValue, usesTools: quick.usesTools)
    }

    private var suggestedQuestions: [PureReadQuickQuestion] {
        let scene = PureReadAnchoredContext.readPrefix(context.currentChapterText ?? "", offset: context.anchor.charOffset).suffix(800)
        let dialogue = scene.contains("“") || scene.contains("「")
        let returning = context.lastReadAt.map { Date().timeIntervalSince($0) >= 86_400 } ?? false
        if context.anchor.chapterIndex == 0 { return [.whatJustHappened, .whoIsHere, .background, .settings] }
        return [.whatJustHappened, dialogue ? .whoIsHere : .background, returning ? .timeline : .settings, .relations]
    }

    private var inputBar: some View {
        let isStreamingInCurrent = askStreamer.isRunning && conversation.showsPendingInSelectedSession
        return VStack(alignment: .leading, spacing: 8) {
            if let editing = editingTurn {
                PureReadComposerEditingBanner(
                    affectedFollowingCount: followingTurnCount(after: editing),
                    onCancel: cancelEditTurn
                )
            }
            if let reference {
                PureReadCompanionQuote(reference: reference) {
                    if draft == reference.suggestedQuestion { draft = "" }
                    self.reference = nil
                }
            }
            composerField
                .font(.body)
                .textFieldStyle(.plain)
                .focused($isInputFocused)
                .submitLabel(.send)
                .onSubmit(sendDraft)
                .padding(.leading, 4)
            if typeSize >= .xxLarge {
                HStack(spacing: PRSpacing.xs) {
                    chatSwitches
                }
            }
            HStack(spacing: PRSpacing.xs) {
                modelButton
                    .frame(maxWidth: .infinity, alignment: .leading)
                if typeSize < .xxLarge { chatSwitches }
                Button {
                    if isStreamingInCurrent {
                        stopGeneration()
                    } else {
                        PRHaptics.tap()
                        sendDraft()
                    }
                } label: {
                    Image(systemName: isStreamingInCurrent ? "stop.fill" : "arrow.up")
                        .font(isStreamingInCurrent ? .system(size: 12, weight: .bold) : .subheadline.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(colorScheme == .dark ? .black : .white)
                        .frame(width: 34, height: 34)
                        .background(canSend || isStreamingInCurrent ? ReadingTheme.companionBlue : ReadingTheme.companionMuted.opacity(0.42), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!canSend && !isStreamingInCurrent)
                .accessibilityLabel(isStreamingInCurrent ? "停止生成" : "发送")
            }
        }
        .font(.caption.weight(.medium))
        .buttonStyle(.plain)
        .padding(.leading, PRSpacing.sm)
        .padding(.trailing, PRSpacing.xs)
        .padding(.top, PRSpacing.sm)
        .padding(.bottom, PRSpacing.xxs)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.panel, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: PRRadius.panel, style: .continuous)
                .strokeBorder(
                    editingTurn != nil ? ReadingTheme.companionBlue.opacity(0.55) : ReadingTheme.companionBorder,
                    lineWidth: editingTurn != nil ? 1 : 0.5
                )
                .allowsHitTesting(false)
        }
        .padding(.horizontal, PRSpacing.md)
        .padding(.top, PRSpacing.xxs)
        .padding(.bottom, PRSpacing.xs)
        .frame(maxWidth: 712)
        .accessibilityHidden(showSessions)
    }

    @ViewBuilder
    private var chatSwitches: some View {
        PureReadCompanionSwitch(title: "联网", icon: "globe", isOn: webEnabled, action: toggleWeb)
            .disabled(!conversation.isHistoryLoaded || conversation.pendingWrites > 0
                      || (askStreamer.isRunning && conversation.showsPendingInSelectedSession))
        PureReadCompanionSwitch(title: "允许推测", icon: "sparkles", isOn: allowSpeculation) {
            allowSpeculation.toggle()
        }
    }

    @ViewBuilder
    private var composerField: some View {
        let placeholder = hasChatContent ? "继续问…" : "就读到的内容提问…"
        if #available(iOS 16.0, *) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...(typeSize.isAccessibilitySize ? 2 : 5))
        } else {
            TextField(placeholder, text: $draft)
        }
    }

    private var modelButton: some View {
        let status = statusAppearance
        return Button {
            isInputFocused = false
            showModelMenu.toggle()
            if showModelMenu {
                Task { availableModels = await context.aiService.cachedAvailableModels() }
            }
        } label: {
            HStack(spacing: 4) {
                Circle().fill(status.color).frame(width: 6, height: 6)
                Text(aiConfig.model.isEmpty ? "模型" : aiConfig.model)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundStyle(ReadingTheme.ink)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .layoutPriority(-1)
        }
        .accessibilityLabel("问答模型 \(aiConfig.model)")
        .accessibilityValue(status.message ?? (requestStatus == .succeeded ? "连接正常" : "未验证"))
        .accessibilityHint("打开模型菜单")
    }

    private var modelMenu: some View {
        let models = [aiConfig.model] + availableModels.filter { $0 != aiConfig.model }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                menuSectionTitle("问答模型")
                if let message = statusAppearance.message {
                    Text(message).foregroundStyle(statusAppearance.color).padding(.horizontal, PRSpacing.md)
                }
                ForEach(models, id: \.self) { model in
                    Button {
                        switchModel(to: model)
                    } label: {
                        HStack {
                            Text(model).foregroundStyle(ReadingTheme.ink)
                            Spacer()
                            if model == aiConfig.model {
                                Image(systemName: "checkmark").foregroundStyle(ReadingTheme.companionBlue)
                            }
                        }
                        .frame(minHeight: 44)
                        .padding(.horizontal, PRSpacing.md)
                        .contentShape(Rectangle())
                    }
                    .disabled(isSwitchingModel)
                    .accessibilityAddTraits(model == aiConfig.model ? .isSelected : [])
                }
                Divider().padding(.vertical, 3)
                menuSectionTitle("联网模型")
                HStack {
                    TextField("跟随问答模型", text: $webModel)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Menu {
                        Button("跟随问答模型") { webModel = "" }
                        ForEach(models, id: \.self) { model in
                            Button(model) { webModel = model }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .foregroundStyle(ReadingTheme.companionBlue)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("选择联网模型")
                }
                .padding(.leading, PRSpacing.md).padding(.trailing, PRSpacing.xs)
                Divider().padding(.vertical, 3)
                menuSectionTitle("章节分析")
                HStack(spacing: 6) {
                    if context.isPrivate {
                        Text("私密书籍不分析")
                    } else if let progress = backfillProgress {
                        Text("已整理 \(progress.analyzed) 章")
                    } else {
                        Text("正在读取分析进度…")
                    }
                    Spacer()
                    if failedChapters > 0 {
                        Button("重试 \(failedChapters)", action: retryNotes)
                            .foregroundStyle(ReadingTheme.companionBlue)
                            .disabled(!canRetryNotes)
                    }
                }
                .padding(.horizontal, PRSpacing.md)
                .frame(minHeight: 44)
                PRValueRow {
                    Text("笔记模型")
                } value: {
                    Text(aiConfig.resolvedNotesModel)
                        .foregroundStyle(ReadingTheme.companionMuted)
                }
                .padding(.horizontal, PRSpacing.md)
                .frame(minHeight: 44)
                Divider().padding(.vertical, 3)
                Button {
                    showModelMenu = false
                    showAISettings = true
                } label: {
                    Text("AI 设置…")
                        .foregroundStyle(ReadingTheme.companionBlue)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, PRSpacing.md)
                        .contentShape(Rectangle())
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: 320, maxHeight: min(400, CGFloat(models.count) * 44 + 288))
        .font(.footnote)
        .buttonStyle(.plain)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isModal)
    }

    private func menuSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption2)
            .foregroundStyle(ReadingTheme.companionMuted)
            .padding(.horizontal, PRSpacing.md)
            .padding(.top, 5)
            .padding(.bottom, 2)
    }

    private func switchModel(to model: String) {
        guard !isSwitchingModel else { return }
        showModelMenu = false
        guard model != aiConfig.model else { return }
        isSwitchingModel = true
        Task {
            defer { isSwitchingModel = false }
            do {
                var config = await context.aiService.loadConfig()
                config.model = model
                try await context.aiService.saveConfig(config)
                await refreshRequestStatus()
            } catch {
                Toast.show("模型切换失败", kind: .warning)
            }
        }
    }

    private var canStartAsk: Bool {
        hasAPIKey && conversation.isHistoryLoaded && conversation.pendingWrites == 0 && !isSwitchingModel
            && !(askStreamer.isRunning && conversation.showsPendingInSelectedSession)
    }

    private var canSend: Bool {
        canStartAsk && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendDraft() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        context.track(turns.isEmpty ? .question : .followUp)
        isInputFocused = false
        showModelMenu = false
        draft = ""
        let quick = PureReadQuickQuestion(rawValue: question.trimmingCharacters(in: CharacterSet(charactersIn: "?？。")))
        let attached = reference
        reference = nil
        if let editing = editingTurn {
            editingTurn = nil
            Task {
                await truncateTurnsFrom(editing.id)
                ask(quick?.prompt ?? question, display: question, usesTools: quick?.usesTools ?? true, reference: attached)
            }
            return
        }
        ask(quick?.prompt ?? question, display: question, usesTools: quick?.usesTools ?? true, reference: attached)
    }

    private func stopGeneration() {
        PRHaptics.press()
        switch conversation.stopPendingAsk() {
        case .restoredDraft(let question, let ref):
            if draft.isEmpty {
                draft = question
                reference = ref
            }
            Toast.show("已停止生成，问题已保留在输入框")
        case .restoredBackup:
            Toast.show("已停止重新生成")
        case .keptPartial:
            Toast.show("已停止生成")
        case .discarded:
            break
        }
    }

    private func retryPendingAsk() {
        guard let request = conversation.pendingRequest, canStartAsk else { return }
        let backup = request.replacedTurnBackup
        let turnID = conversation.pendingAsk?.id
        conversation.discardPendingAsk()
        ask(
            request.prompt,
            display: request.display,
            usesTools: request.usesTools,
            reference: request.reference,
            replacingTurnID: turnID,
            replacedTurnBackup: backup
        )
    }

    private func beginEditTurn(_ turn: PureReadAskTurn) {
        guard canStartAsk else { return }
        PRHaptics.selection()
        editingTurn = turn
        reference = turn.reference
        draft = turn.question
        showModelMenu = false
        isInputFocused = true
    }

    private func cancelEditTurn() {
        PRHaptics.selection()
        editingTurn = nil
        draft = ""
        reference = nil
        isInputFocused = false
    }

    private func followingTurnCount(after turn: PureReadAskTurn) -> Int {
        guard let allTurns = currentSession?.turns,
              let index = allTurns.firstIndex(where: { $0.id == turn.id }) else { return 0 }
        return max(0, allTurns.count - index - 1)
    }

    private func requestRegenerate(_ turn: PureReadAskTurn) {
        guard canStartAsk else { return }
        if followingTurnCount(after: turn) > 0 {
            pendingRegenerateTurn = turn
        } else {
            Task { await regenerateTurn(turn, truncateFollowing: false) }
        }
    }

    private func regenerateTurn(_ turn: PureReadAskTurn, truncateFollowing: Bool) async {
        guard canStartAsk else { return }
        if editingTurn?.id == turn.id { editingTurn = nil }
        let quick = PureReadQuickQuestion(rawValue: turn.question.trimmingCharacters(in: CharacterSet(charactersIn: "?？。")))
        let prompt = quick?.prompt ?? turn.question
        let usesTools = quick?.usesTools ?? true
        if truncateFollowing {
            await truncateTurnsFrom(turn.id)
            ask(prompt, display: turn.question, usesTools: usesTools, reference: turn.reference)
            return
        }
        // 最新一轮原地重新生成：先移出展示并保留备份，若在无输出前停止可立即恢复原回答。
        if let id = conversation.selectedSessionID,
           let index = conversation.history.sessions.firstIndex(where: { $0.id == id }) {
            conversation.history.sessions[index].removeTurn(id: turn.id)
        }
        ask(
            prompt,
            display: turn.question,
            usesTools: usesTools,
            reference: turn.reference,
            replacingTurnID: turn.id,
            replacedTurnBackup: turn
        )
    }

    private func ask(
        _ question: String,
        display: String,
        usesTools: Bool,
        reference: PureReadAskTurn.Reference? = nil,
        replacingTurnID: UUID? = nil,
        replacedTurnBackup: PureReadAskTurn? = nil
    ) {
        guard canStartAsk else { return }
        trackReask()
        if conversation.pendingAsk != nil { finishPendingAsk() }
        let ctx = context
        let turn = PureReadAskTurn(
            id: replacingTurnID ?? UUID(),
            question: display,
            anchor: replacedTurnBackup?.anchor ?? ctx.anchor,
            createdAt: replacedTurnBackup?.createdAt ?? Date(),
            reference: reference
        )
        let selection: String?
        let prompt: String
        var highlights: [ReadingHighlight] = []
        switch reference {
        case .highlights:
            highlights = ctx.readHighlights
            selection = nil
            prompt = question
        case .passage(let text):
            selection = text
            prompt = question == reference?.suggestedQuestion
                ? "结合上文，用两三句话解释选段在此处的含义，点出最关键的背景或言外之意。" : question
        case .term(let name):
            selection = nil
            prompt = "读者选中了「\(name)」。请查证它在已读章节中的含义、来历和当前作用。\(question)"
        case .character(let name):
            selection = nil
            prompt = "读者指的人物是「\(name)」。\(question)"
        case nil:
            selection = nil
            prompt = question
        }
        let searchModel = webEnabled ? webModel.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let request = PureReadCompanionConversation.PendingRequest(
            prompt: question,
            display: display,
            usesTools: usesTools,
            reference: reference,
            replacedTurnBackup: replacedTurnBackup
        )
        let priorTurns = turns
        conversation.prepareAsk(turn, context: ctx, request: request)
        let speculation = allowSpeculation
        let onToolProgress = askStreamer.onToolProgress
        askStreamer.start({ [weak conversation] in
            if usesTools { onToolProgress("正在查书…") }
            return try await ctx.engine.streamAsk(
                bookKey: ctx.bookKey, question: prompt, selection: selection, source: ctx.source,
                anchor: ctx.anchor, currentChapterText: ctx.currentChapterText,
                history: priorTurns, allowSpeculation: speculation, usesTools: usesTools, webModel: searchModel,
                highlights: highlights, onToolProgress: onToolProgress,
                onAttachments: { [weak conversation] attachments in
                    guard let conversation, conversation.pendingAsk?.id == turn.id else { return }
                    conversation.pendingAsk?.attachments = attachments
                }
            )
        }, onFinish: { [weak conversation] answer in
            conversation?.finishPendingAsk(answer: answer)
        })
    }

    private func trackReask() {
        if let recentAnswer = conversation.recentAnswer, ProcessInfo.processInfo.systemUptime - recentAnswer.time <= 30 {
            context.track(.reask, answerID: recentAnswer.id, feature: recentAnswer.feature)
        }
        conversation.recentAnswer = nil
    }

    private func finishPendingAsk() {
        conversation.finishPendingAsk()
    }

    private func finishRecap(_ pending: PureReadAskTurn?, answer: String) {
        guard var turn = pending, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        turn.answer = answer
        conversation.history.recaps.append(turn)
        conversation.saveTurn(context: context) {
            try await context.engine.store.appendRecapTurn(turn, bookKey: context.bookKey)
        }
    }

    private func loadHistory() async {
        defer { conversation.isHistoryLoaded = true }
        guard !context.isPrivate else { return }
        do {
            conversation.history = try await context.engine.store.askHistory(bookKey: context.bookKey)
            if conversation.selectedSessionID != conversation.pendingSessionID,
               !conversation.history.sessions.contains(where: { $0.id == conversation.selectedSessionID }) {
                conversation.selectedSessionID = sortedSessions.first?.id
            }
        } catch {
            Toast.show("问答历史读取失败", kind: .warning)
        }
    }

    private func startNewChat() {
        PRHaptics.selection()
        editingTurn = nil
        isInputFocused = false
        showModelMenu = false
        showSessions = false
        conversation.selectedSessionID = nil
        conversation.webForNewSession = false
        reference = nil
        draft = ""
        conversation.recentAnswer = nil
        followsLatest = true
        isNearBottom = true
    }

    private func selectSession(_ id: UUID?) {
        guard id != conversation.selectedSessionID else { return }
        editingTurn = nil
        conversation.selectedSessionID = id
        conversation.webForNewSession = false
        reference = nil
        draft = ""
        conversation.recentAnswer = nil
        followsLatest = true
        isNearBottom = true
    }

    private func editHistory(_ save: () async throws -> Void, update: () -> Void) async {
        guard conversation.pendingWrites == 0 else { return }
        conversation.pendingWrites += 1
        defer { conversation.pendingWrites -= 1 }
        do {
            if !context.isPrivate { try await save() }
            update()
        } catch {
            Toast.show("问答历史更新失败", kind: .warning)
        }
    }

    private func createSession(_ session: PureReadAskSession = .init()) async {
        await editHistory {
            try await context.engine.store.createAskSession(session, bookKey: context.bookKey)
        } update: {
            conversation.history.sessions.append(session)
            selectSession(session.id)
            showSessions = false
        }
    }

    private func togglePinSession(_ session: PureReadAskSession) async {
        let next = !session.pinned
        PRHaptics.selection()
        await editHistory {
            try await context.engine.store.setPinned(next, sessionID: session.id, bookKey: context.bookKey)
        } update: {
            if let index = conversation.history.sessions.firstIndex(where: { $0.id == session.id }) {
                withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                    conversation.history.sessions[index].isPinned = next
                }
            }
        }
    }

    private func truncateTurnsFrom(_ turnID: UUID) async {
        guard let sessionID = conversation.selectedSessionID,
              let index = conversation.history.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        await editHistory {
            try await context.engine.store.truncateAskTurns(from: turnID, sessionID: sessionID, bookKey: context.bookKey)
        } update: {
            withAnimation(reduceMotion ? nil : PRMotion.standard) {
                conversation.history.sessions[index].truncateTurns(from: turnID)
            }
        }
    }

    private func beginRename(_ session: PureReadAskSession?) {
        renamingSession = session ?? .init()
        renameDraft = session?.displayTitle ?? "新对话"
        showRename = true
    }

    private func renameSession(_ session: PureReadAskSession) async {
        let title = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let id = session.id
        guard let index = conversation.history.sessions.firstIndex(where: { $0.id == id }) else {
            await createSession(.init(id: id, title: title))
            return
        }
        await editHistory {
            try await context.engine.store.renameAskSession(id: id, title: title, bookKey: context.bookKey)
        } update: {
            conversation.history.sessions[index].title = title
            conversation.history.sessions[index].updatedAt = Date()
        }
    }

    private func deleteSession(_ id: UUID) async {
        await editHistory {
            try await context.engine.store.deleteAskSession(id: id, bookKey: context.bookKey)
        } update: {
            if conversation.pendingSessionID == id {
                conversation.discardPendingAsk()
            }
            conversation.history.sessions.removeAll { $0.id == id }
            if conversation.selectedSessionID == id {
                selectSession(sortedSessions.first?.id)
            }
        }
    }

    private func deleteTurn(_ turn: PureReadAskTurn, isRecap: Bool) async {
        guard !(askStreamer.isRunning && conversation.showsPendingInSelectedSession) else { return }
        if editingTurn?.id == turn.id { editingTurn = nil }
        if isRecap {
            await editHistory {
                try await context.engine.store.deleteRecapTurn(id: turn.id, bookKey: context.bookKey)
            } update: {
                withAnimation(reduceMotion ? nil : PRMotion.standard) { conversation.history.recaps.removeAll { $0.id == turn.id } }
            }
        } else if let id = conversation.selectedSessionID, let index = conversation.history.sessions.firstIndex(where: { $0.id == id }) {
            await editHistory {
                try await context.engine.store.deleteAskTurn(id: turn.id, sessionID: id, bookKey: context.bookKey)
            } update: {
                withAnimation(reduceMotion ? nil : PRMotion.standard) { conversation.history.sessions[index].removeTurn(id: turn.id) }
            }
        }
    }

    private func clearHistory() async {
        await editHistory {
            try await context.engine.store.clearAskHistory(bookKey: context.bookKey)
        } update: {
            conversation.discardPendingAsk()
            conversation.history = .init()
            selectSession(nil)
            pendingRecap = nil
            recapStreamer.reset()
        }
    }

    private func refreshRequestStatus() async {
        let snapshot = await context.aiService.requestStatus()
        if aiConfig != snapshot.config { aiConfig = snapshot.config }
        if requestStatus != snapshot.status { requestStatus = snapshot.status }
    }
}

private struct ChatBottomAnchorKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct CompanionArrival: ViewModifier {
    let animated: Bool
    var horizontalOffset: CGFloat = 0
    @State private var arrived = false

    func body(content: Content) -> some View {
        content
            .opacity(animated && !arrived ? 0 : 1)
            .offset(x: animated && !arrived ? horizontalOffset : 0, y: animated && !arrived ? 6 : 0)
            .onAppear {
                if animated {
                    withAnimation(PRMotion.fade) { arrived = true }
                }
            }
    }
}

private struct CompanionQuestionBubble: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(18, rect.width / 2, rect.height / 2)
        let small = min(6, radius)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                        tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radius)
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                        tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: small)
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                        tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: radius)
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                        tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: radius)
            path.closeSubpath()
        }
    }
}

private struct PureReadRecapHistoryRow: View {
    let turn: PureReadAskTurn
    let chapterTitle: String
    let context: PureReadCompanionContext

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    @ScaledMetric(relativeTo: .body) private var bodyScale: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if !isExpanded { context.track(.history, chapter: turn.anchor.chapterIndex) }
                withAnimation(reduceMotion ? nil : PRMotion.standard) { isExpanded.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(turn.question)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .accessibilityHidden(true)
                    }
                    Text(chapterTitle + " · " + turn.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    if !isExpanded {
                        Text(LocalizedStringKey(PureReadCitedAnswer.parse(turn.answer).body))
                            .font(context.bodyFont(scale: bodyScale))
                            .lineSpacing(context.typography.lineSpacing * bodyScale)
                            .foregroundStyle(ReadingTheme.ink)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "收起回答" : "展开回答")
            if isExpanded {
                PureReadCitedAnswerView(raw: turn.answer, onExpandCitations: {
                    context.track(.citation, chapter: turn.anchor.chapterIndex)
                }, context: context, anchor: turn.anchor)
            }
            PureReadAnswerRating(context: context, id: turn.id, chapter: turn.anchor.chapterIndex,
                                 feature: .recap)
        }
        .padding(12)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(ReadingTheme.separator, lineWidth: 0.5))
    }
}

private extension View {
    func historyRow(bottom: CGFloat = 6) -> some View {
        listRowInsets(.init(top: 6, leading: 16, bottom: bottom, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(ReadingTheme.companionPaper)
    }

    @ViewBuilder
    func companionListBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}


private struct PureReadCompanionChart: View {
    let attachment: PureReadAnswerAttachment
    let chapter: Int
    let onPerson: (String, Int) -> Void
    let onChapter: ((Int) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch attachment {
            case .relationGraph(let graph):
                relationGraph(graph)
                caption(graph.asOfChapter, hint: "点人物看卡片")
            case .timeline(let timeline):
                if let title = timeline.title, !title.isEmpty {
                    Text(title).font(.subheadline.weight(.semibold))
                }
                timelineRows(timeline)
                caption(timeline.asOfChapter, hint: onChapter == nil ? nil : "点章节跳转")
            }
        }
        .padding(12)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(ReadingTheme.companionBorder))
    }

    private func caption(_ index: Int, hint: String?) -> some View {
        HStack {
            Text("截至第 \(index + 1) 章").foregroundStyle(ReadingTheme.companionMuted)
            Spacer()
            if let hint { Text(hint).foregroundStyle(ReadingTheme.companionBlue) }
        }
        .font(.caption2)
    }

    private var vermilion: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.54, blue: 0.46) : Color(red: 0.71, green: 0.23, blue: 0.19)
    }

    private func relationGraph(_ graph: PureReadAnswerAttachment.RelationGraph) -> some View {
        GeometryReader { geo in
            let points = graphPositions(graph, size: geo.size)
            ZStack(alignment: .topLeading) {
                Canvas { canvas, _ in
                    for edge in graph.edges {
                        guard let from = points[edge.from], let to = points[edge.to] else { continue }
                        let hostile = edge.kind == .hostile
                        let color = hostile ? vermilion : ReadingTheme.companionMuted
                        var line = Path()
                        line.move(to: from)
                        line.addLine(to: to)
                        canvas.stroke(line, with: .color(color.opacity(hostile ? 0.9 : 0.5)),
                                      style: StrokeStyle(lineWidth: 1.2, dash: hostile ? [4, 3] : []))
                        let label = canvas.resolve(Text(String(edge.label.prefix(10))).font(.system(size: 11)).foregroundColor(color))
                        let size = label.measure(in: geo.size)
                        let midpoint = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                        let rect = CGRect(x: midpoint.x - size.width / 2 - 2, y: midpoint.y - size.height / 2,
                                          width: size.width + 4, height: size.height)
                        canvas.fill(Path(rect), with: .color(ReadingTheme.surface))
                        canvas.draw(label, at: midpoint)
                    }
                }
                .accessibilityLabel(graph.edges.map { "\($0.from)与\($0.to)：\($0.label)" }.joined(separator: "，"))
                ForEach(graph.nodes, id: \.name) { node in
                    if let point = points[node.name] {
                        let isCenter = node.name == graph.center
                        Button { onPerson(node.name, graph.asOfChapter) } label: {
                            Text(node.name)
                                .font(.system(size: isCenter ? 13 : 11, weight: isCenter ? .bold : .medium))
                                .lineLimit(2)
                                .minimumScaleFactor(0.75)
                                .multilineTextAlignment(.center)
                                .padding(3)
                                .frame(width: isCenter ? 57 : 44, height: isCenter ? 57 : 44)
                                .foregroundStyle(isCenter ? .white : ReadingTheme.ink)
                                .background(isCenter ? Color(red: 0.23, green: 0.36, blue: 0.55)
                                            : ReadingTheme.companionBlueSoft, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .position(point)
                    }
                }
            }
        }
        .frame(height: 232)
    }

    private func graphPositions(_ graph: PureReadAnswerAttachment.RelationGraph, size: CGSize) -> [String: CGPoint] {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outer = graph.nodes.filter { $0.name != graph.center }
        var points = [graph.center: center]
        for (index, node) in outer.enumerated() {
            let angle = 2 * Double.pi * Double(index) / Double(outer.count) - .pi / 4
            points[node.name] = CGPoint(x: center.x + CGFloat(Foundation.cos(angle)) * max(0, center.x - 26),
                                        y: center.y + CGFloat(Foundation.sin(angle)) * max(0, center.y - 26))
        }
        return points
    }

    private func timelineRows(_ timeline: PureReadAnswerAttachment.Timeline) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(timeline.events.enumerated()), id: \.offset) { index, event in
                HStack(alignment: .top, spacing: 8) {
                    Rectangle().fill(ReadingTheme.companionBorder)
                        .frame(width: 1.5)
                        .background(alignment: .top) {
                            ReadingTheme.surface.frame(width: 2, height: index == 0 ? 9 : 0)
                        }
                        .overlay(alignment: .top) {
                            Circle()
                                .fill(event.chapterIndex == chapter ? ReadingTheme.companionBlue : ReadingTheme.surface)
                                .overlay(Circle().strokeBorder(ReadingTheme.companionBlue, lineWidth: 1.5))
                                .frame(width: 9, height: 9)
                                .offset(y: 9)
                        }
                        .padding(.horizontal, 4)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        if let onChapter, event.chapterIndex >= 0 {
                            Button("第 \(event.chapterIndex + 1) 章") { onChapter(event.chapterIndex) }
                                .buttonStyle(.plain)
                                .foregroundStyle(ReadingTheme.companionBlue)
                                .font(.caption.weight(.semibold))
                        } else {
                            Text("第 \(event.chapterIndex + 1) 章").font(.caption)
                        }
                        Text(event.text).font(.subheadline).foregroundStyle(ReadingTheme.ink)
                    }
                    .padding(.vertical, 5)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
