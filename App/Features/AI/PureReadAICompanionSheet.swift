import CryptoKit
import PureReadAI
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

private enum AICompanionSection: String, CaseIterable, Identifiable {
    case qa = "讨论"
    case recap = "回顾"
    case characters = "图鉴"
    var id: String { rawValue }
}

private enum AIRecapScope: String, CaseIterable, Identifiable {
    case allRead = "全部已读"
    case recent3 = "近 3 章"
    case recent5 = "近 5 章"
    case recent10 = "近 10 章"
    var id: String { rawValue }
    var chapterCount: Int? {
        switch self {
        case .allRead: return nil
        case .recent3: return 3
        case .recent5: return 5
        case .recent10: return 10
        }
    }
}

private enum AICharacterSortOrder: String, CaseIterable, Identifiable {
    case frequency = "按出场频次"
    case firstSeen = "按首次出场"
    case name = "按姓名排序"
    var id: String { rawValue }
}

private enum AIWikiSubTab: String, CaseIterable, Identifiable {
    case characters = "人物"
    case lore = "设定"
    case stubs = "待补全"
    var id: String { rawValue }
}

private enum AIForeshadowingFilter: String, CaseIterable, Identifiable {
    case open = "未解"
    case resolved = "已回收"
    case all = "全部"
    var id: String { rawValue }
}

// MARK: - 按书持久化 AI 对话与前情提要缓存（保留兼容接口与旧记录迁移读取）

enum PureReadAICompanionCache {
    static func deterministicKey(prefix: String, bookUrl: String) -> String {
        let digest = SHA256.hash(data: Data(bookUrl.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "pureread.ai.\(prefix).\(hex)"
    }

    private static func key(prefix: String, bookUrl: String) -> String {
        deterministicKey(prefix: prefix, bookUrl: bookUrl)
    }

    static func loadMessages(bookUrl: String) -> [PureReadAIMessage] {
        guard let data = UserDefaults.standard.data(forKey: key(prefix: "chat", bookUrl: bookUrl)),
              let decoded = try? JSONDecoder().decode([PureReadAIMessage].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveMessages(_ messages: [PureReadAIMessage], bookUrl: String) {
        let trimmed = Array(messages.suffix(40))
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: key(prefix: "chat", bookUrl: bookUrl))
        }
    }

    static func loadRecap(bookUrl: String, scope: String = "recent") -> (text: String, chapterIndex: Int, updatedAt: Date)? {
        let k = key(prefix: "recap.\(scope)", bookUrl: bookUrl)
        let fallbackKey = key(prefix: "recap", bookUrl: bookUrl)
        let dict = UserDefaults.standard.dictionary(forKey: k)
            ?? (scope == "recent3" ? UserDefaults.standard.dictionary(forKey: fallbackKey) : nil)
        guard let dict,
              let text = dict["text"] as? String, !text.isEmpty else {
            return nil
        }
        let chIdx = dict["chapterIndex"] as? Int ?? 0
        let ts = dict["updatedAt"] as? TimeInterval ?? Date().timeIntervalSince1970
        return (text, chIdx, Date(timeIntervalSince1970: ts))
    }

    static func saveRecap(text: String, chapterIndex: Int, bookUrl: String, scope: String = "recent") {
        let k = key(prefix: "recap.\(scope)", bookUrl: bookUrl)
        UserDefaults.standard.set([
            "text": text,
            "chapterIndex": chapterIndex,
            "updatedAt": Date().timeIntervalSince1970
        ], forKey: k)
    }
}

// MARK: - 流式折行胶囊布局与通用辅助组件

@available(iOS 16.0, *)
private struct PureReadNativeFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> (rows: [[(index: Int, size: CGSize)]], totalHeight: CGFloat, maxRowWidth: CGFloat) {
        let limit = maxWidth > 1 ? maxWidth : .greatestFiniteMagnitude
        let itemProposal = ProposedViewSize(width: limit.isFinite ? limit : nil, height: nil)
        var rows: [[(index: Int, size: CGSize)]] = []
        var currentRow: [(index: Int, size: CGSize)] = []
        var currentX: CGFloat = 0
        var currentRowH: CGFloat = 0
        var totalH: CGFloat = 0
        var widest: CGFloat = 0

        for (idx, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(itemProposal)
            if limit.isFinite && size.width > limit {
                size.width = limit
            }
            if !currentRow.isEmpty && currentX + horizontalSpacing + size.width > limit {
                rows.append(currentRow)
                totalH += currentRowH + verticalSpacing
                widest = max(widest, currentX)
                currentRow = [(idx, size)]
                currentX = size.width
                currentRowH = size.height
            } else {
                if !currentRow.isEmpty { currentX += horizontalSpacing }
                currentRow.append((idx, size))
                currentX += size.width
                currentRowH = max(currentRowH, size.height)
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
            totalH += currentRowH
            widest = max(widest, currentX)
        }
        return (rows, totalH, widest)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedW = proposal.width ?? .greatestFiniteMagnitude
        let computed = computeRows(maxWidth: proposedW, subviews: subviews)
        let resolvedW = proposedW.isFinite ? proposedW : computed.maxRowWidth
        return CGSize(width: max(0, resolvedW), height: max(0, computed.totalHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let computed = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in computed.rows {
            let rowH = row.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for item in row {
                let offsetY = y + (rowH - item.size.height) * 0.5
                subviews[item.index].place(
                    at: CGPoint(x: x, y: offsetY),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += rowH + verticalSpacing
        }
    }
}

private struct PureReadFlowWrap<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 16.0, *) {
            PureReadNativeFlowLayout(horizontalSpacing: spacing, verticalSpacing: spacing) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        }
    }
}

private struct PureReadMediumLargeDetentModifier: ViewModifier {
    var iOS15Fraction: CGFloat = 0.58

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
                .readingScrollableHalfSheet(fraction: iOS15Fraction)
        }
    }
}

private struct PureReadMonogramAvatar: View {
    let name: String
    let size: CGFloat

    private var accentHue: Color {
        let palette: [Color] = [
            Color(red: 0.24, green: 0.49, blue: 0.72),
            Color(red: 0.72, green: 0.43, blue: 0.28),
            Color(red: 0.24, green: 0.56, blue: 0.42),
            Color(red: 0.50, green: 0.36, blue: 0.68),
            Color(red: 0.70, green: 0.31, blue: 0.36)
        ]
        let hash = abs(name.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) })
        return palette[hash % palette.count]
    }

    var body: some View {
        Circle()
            .fill(accentHue.opacity(0.16))
            .frame(width: size, height: size)
            .overlay {
                Text(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)))
                    .font(.system(size: max(9, size * 0.43), weight: .semibold))
                    .foregroundStyle(accentHue)
            }
    }
}

// MARK: - 主伴读工作台入口（兼容 Track E 新契约与现有调用签名）

struct PureReadAICompanionSheet: View {
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let currentChapterTitle: String
    let currentChapterBody: String
    var initialExcerpt: String? = nil
    var initialQuestion: String? = nil
    var startOnRecap: Bool = false
    var startOnWiki: Bool = false
    var visibleEndUTF16Offset: Int? = nil
    var onJumpToChapter: ((Int) -> Void)? = nil

    /// Track E 标准签名（支持初始追问、直达图鉴、防剧透位移与可选跳转）。
    init(
        book: PureReadBook,
        chapters: [PureReadChapter],
        currentChapterIndex: Int,
        currentChapterTitle: String,
        currentChapterBody: String,
        initialExcerpt: String? = nil,
        initialQuestion: String? = nil,
        startOnRecap: Bool = false,
        startOnWiki: Bool = false,
        visibleEndUTF16Offset: Int? = nil,
        onJumpToChapter: ((Int) -> Void)? = nil
    ) {
        self.book = book
        self.chapters = chapters
        self.currentChapterIndex = currentChapterIndex
        self.currentChapterTitle = currentChapterTitle
        self.currentChapterBody = currentChapterBody
        self.initialExcerpt = initialExcerpt
        self.initialQuestion = initialQuestion
        self.startOnRecap = startOnRecap
        self.startOnWiki = startOnWiki
        self.visibleEndUTF16Offset = visibleEndUTF16Offset
        self.onJumpToChapter = onJumpToChapter
    }

    /// 100% 向后兼容现有书详页与阅读器调用签名（`chapterTitle:` / `chapterIndex:` / `chapterBody:`）。
    init(
        book: PureReadBook,
        chapters: [PureReadChapter],
        chapterTitle: String,
        chapterIndex: Int,
        chapterBody: String,
        initialExcerpt: String? = nil,
        initialQuestion: String? = nil,
        startOnRecap: Bool = false,
        startOnWiki: Bool = false,
        visibleEndUTF16Offset: Int? = nil,
        onJumpToChapter: ((Int) -> Void)? = nil
    ) {
        self.book = book
        self.chapters = chapters
        self.currentChapterIndex = chapterIndex
        self.currentChapterTitle = chapterTitle
        self.currentChapterBody = chapterBody
        self.initialExcerpt = initialExcerpt
        self.initialQuestion = initialQuestion
        self.startOnRecap = startOnRecap
        self.startOnWiki = startOnWiki
        self.visibleEndUTF16Offset = visibleEndUTF16Offset
        self.onJumpToChapter = onJumpToChapter
    }

    var body: some View {
        PureReadAICompanionWorkspaceView(
            book: book,
            chapters: chapters,
            currentChapterIndex: currentChapterIndex,
            currentChapterTitle: currentChapterTitle,
            currentChapterBody: currentChapterBody,
            initialExcerpt: initialExcerpt,
            initialQuestion: initialQuestion,
            startOnRecap: startOnRecap,
            startOnWiki: startOnWiki,
            visibleEndUTF16Offset: visibleEndUTF16Offset,
            onJumpToChapter: onJumpToChapter,
            runtime: container.aiCompanionRuntime
        )
    }
}

// MARK: - 伴读工作台宿主视图（支持原生左右滑动切换 讨论 | 回顾 | 图鉴 与后台流式存活）

private struct PureReadAICompanionWorkspaceView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var runtime: PureReadAICompanionRuntime

    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let currentChapterTitle: String
    let currentChapterBody: String
    let initialExcerpt: String?
    let initialQuestion: String?
    let startOnRecap: Bool
    let startOnWiki: Bool
    let visibleEndUTF16Offset: Int?
    let onJumpToChapter: ((Int) -> Void)?

    @State private var activeSection: AICompanionSection
    @State private var recapScope: AIRecapScope = .allRead
    @State private var activeExcerpt: String? = nil
    @State private var inputText: String = ""
    @State private var enableLocalRAG: Bool = true
    @State private var enableWebSearch: Bool = false

    @State private var wiki: PureReadBookWiki = PureReadBookWiki(bookUrl: "")
    @State private var hasAPIKey: Bool = true
    @State private var showAISettings: Bool = false
    @State private var showSessionsSheet: Bool = false
    @State private var didBootstrapInitialPrompt: Bool = false

    init(
        book: PureReadBook,
        chapters: [PureReadChapter],
        currentChapterIndex: Int,
        currentChapterTitle: String,
        currentChapterBody: String,
        initialExcerpt: String?,
        initialQuestion: String?,
        startOnRecap: Bool,
        startOnWiki: Bool,
        visibleEndUTF16Offset: Int?,
        onJumpToChapter: ((Int) -> Void)?,
        runtime: PureReadAICompanionRuntime
    ) {
        self.book = book
        self.chapters = chapters
        self.currentChapterIndex = currentChapterIndex
        self.currentChapterTitle = currentChapterTitle
        self.currentChapterBody = currentChapterBody
        self.initialExcerpt = initialExcerpt
        self.initialQuestion = initialQuestion
        self.startOnRecap = startOnRecap
        self.startOnWiki = startOnWiki
        self.visibleEndUTF16Offset = visibleEndUTF16Offset
        self.onJumpToChapter = onJumpToChapter
        self.runtime = runtime

        let initialTab: AICompanionSection
        if startOnWiki {
            initialTab = .characters
        } else if startOnRecap {
            initialTab = .recap
        } else {
            initialTab = .qa
        }
        self._activeSection = State(initialValue: initialTab)
    }

    private var bookKey: String {
        PureReadAICompanionRuntime.canonicalBookKey(for: book)
    }

    private var jobSnapshot: PureReadAIAnalysisJobSnapshot? {
        container.aiJobSnapshots[book.bookUrl]
    }

    private var isBackgroundBusy: Bool {
        runtime.isStreamingDiscussion(for: bookKey)
            || runtime.isStreamingRecap(for: bookKey)
            || jobSnapshot?.state == .running
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                if !hasAPIKey {
                    missingAPIKeyBanner
                }

                TabView(selection: $activeSection) {
                    AnyView(
                        PureReadChatTabView(
                            runtime: runtime,
                            book: book,
                            bookKey: bookKey,
                            chapters: chapters,
                            currentChapterIndex: currentChapterIndex,
                            currentChapterTitle: currentChapterTitle,
                            currentChapterBody: currentChapterBody,
                            visibleEndUTF16Offset: visibleEndUTF16Offset,
                            wiki: wiki,
                            hasAPIKey: hasAPIKey,
                            activeExcerpt: $activeExcerpt,
                            inputText: $inputText,
                            enableLocalRAG: $enableLocalRAG,
                            enableWebSearch: $enableWebSearch,
                            onShowSessions: { showSessionsSheet = true },
                            onRequireAISettings: { showAISettings = true }
                        )
                    )
                    .tag(AICompanionSection.qa)

                    AnyView(
                        PureReadRecapTabView(
                            runtime: runtime,
                            book: book,
                            bookKey: bookKey,
                            chapters: chapters,
                            currentChapterIndex: currentChapterIndex,
                            currentChapterTitle: currentChapterTitle,
                            currentChapterBody: currentChapterBody,
                            visibleEndUTF16Offset: visibleEndUTF16Offset,
                            wiki: $wiki,
                            recapScope: $recapScope,
                            hasAPIKey: hasAPIKey,
                            onJumpToChapter: { idx in
                                dismiss()
                                onJumpToChapter?(idx)
                            },
                            onRequireAISettings: { showAISettings = true },
                            onStartBackgroundAnalysis: { includeUnread in
                                startBackgroundAnalysis(includeUnread: includeUnread)
                            }
                        )
                    )
                    .tag(AICompanionSection.recap)

                    AnyView(
                        PureReadWikiTabView(
                            book: book,
                            chapters: chapters,
                            currentChapterIndex: currentChapterIndex,
                            currentChapterBody: currentChapterBody,
                            wiki: $wiki,
                            recapScope: $recapScope,
                            hasAPIKey: hasAPIKey,
                            onJumpToChapter: { idx in
                                dismiss()
                                onJumpToChapter?(idx)
                            },
                            onAskAI: { prompt in
                                askFromWiki(prompt)
                            },
                            onStartWindowSync: {
                                startWindowCharacterAnalysis()
                            },
                            onStartBackgroundAnalysis: { includeUnread in
                                startBackgroundAnalysis(includeUnread: includeUnread)
                            }
                        )
                    )
                    .tag(AICompanionSection.characters)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }

                ToolbarItem(placement: .principal) {
                    Picker("伴读模式", selection: $activeSection) {
                        ForEach(AICompanionSection.allCases) { sec in
                            Text(sec.rawValue).tag(sec)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 210)
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    trailingToolbarItem
                }
            }
            .onAppear {
                runtime.markCompanionVisible(true, bookKey: bookKey)
                if container.aiBackgroundNotice?.bookUrl == book.bookUrl {
                    container.dismissAIBackgroundNotice()
                }
            }
            .onDisappear {
                // 严禁在此取消后台任务：关闭弹窗或点击「先看书」后任务继续流式生成并自动落盘与推送完成通知。
                runtime.markCompanionVisible(false, bookKey: bookKey)
            }
            .task {
                let key = await container.aiService.loadAPIKey()
                hasAPIKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                wiki = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                await runtime.loadSessionsIfNeeded(
                    book: book,
                    aiService: container.aiService,
                    legacyMessagesLoader: { PureReadAICompanionCache.loadMessages(bookUrl: book.bookUrl) }
                )
                handleInitialLaunchPayloadIfNeeded()
            }
            .onChange(of: showAISettings) { presented in
                if !presented {
                    Task {
                        let key = await container.aiService.loadAPIKey()
                        hasAPIKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                }
            }
            .onChange(of: container.aiWikiRevision) { _ in
                Task {
                    let latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                    await MainActor.run {
                        wiki = latest
                    }
                }
            }
            .sheet(isPresented: $showAISettings) {
                ReadingNavigationStack {
                    PureReadAISettingsAndUsageView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showAISettings = false }
                            }
                        }
                }
                .environmentObject(container)
            }
            .sheet(isPresented: $showSessionsSheet) {
                PureReadChatSessionsSheet(
                    runtime: runtime,
                    book: book,
                    bookKey: bookKey
                )
                .environmentObject(container)
            }
        }
        .readingScrollableHalfSheet(fraction: 0.74)
    }

    private var missingAPIKeyBanner: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.accent)
                Text("尚未配置 AI 密钥，配置后即可使用问答、回顾与图鉴")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("去配置") { showAISettings = true }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ReadingTheme.accentFill, in: Capsule())
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(ReadingTheme.accentSoft.opacity(0.6))
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    @ViewBuilder
    private var trailingToolbarItem: some View {
        if isBackgroundBusy {
            Button("先看书") { dismiss() }
                .font(.subheadline.weight(.medium))
        } else if activeSection == .qa {
            Menu {
                Button {
                    runtime.startNewSession(for: book)
                } label: {
                    Label("新建对话", systemImage: "plus.bubble")
                }
                Button {
                    showSessionsSheet = true
                } label: {
                    Label("历史会话", systemImage: "clock.arrow.circlepath")
                }
                if !(runtime.activeSession(for: bookKey)?.messages.isEmpty ?? true) {
                    Button(role: .destructive) {
                        runtime.clearActiveSession(book: book, aiService: container.aiService)
                    } label: {
                        Label("删除当前对话", systemImage: "trash")
                    }
                }
                Divider()
                Button { showAISettings = true } label: {
                    Label("AI 设置与用量", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        } else {
            Menu {
                Button {
                    startWindowCharacterAnalysis()
                } label: {
                    Label("同步回顾与图鉴（\(recapScope.rawValue)）", systemImage: "arrow.triangle.2.circlepath")
                }
                Divider()
                Button { showAISettings = true } label: {
                    Label("AI 设置与用量", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    private func handleInitialLaunchPayloadIfNeeded() {
        guard !didBootstrapInitialPrompt else { return }
        didBootstrapInitialPrompt = true

        let trimmedExcerpt = initialExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedQuestion = initialQuestion?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let trimmedQuestion, !trimmedQuestion.isEmpty {
            activeSection = .qa
            if hasAPIKey {
                runtime.sendDiscussion(
                    book: book,
                    chapters: chapters,
                    chapterIndex: currentChapterIndex,
                    chapterTitle: currentChapterTitle,
                    chapterBody: currentChapterBody,
                    visibleEndUTF16Offset: visibleEndUTF16Offset,
                    question: trimmedQuestion,
                    excerpt: trimmedExcerpt,
                    enableLocalRAG: enableLocalRAG,
                    enableWebSearch: enableWebSearch,
                    container: container
                )
            } else {
                activeExcerpt = trimmedExcerpt
                inputText = trimmedQuestion
            }
        } else if let trimmedExcerpt, !trimmedExcerpt.isEmpty {
            activeSection = .qa
            activeExcerpt = trimmedExcerpt
        }
    }

    private func askFromWiki(_ prompt: String) {
        activeSection = .qa
        if !hasAPIKey {
            inputText = prompt
            showAISettings = true
            return
        }
        runtime.sendDiscussion(
            book: book,
            chapters: chapters,
            chapterIndex: currentChapterIndex,
            chapterTitle: currentChapterTitle,
            chapterBody: currentChapterBody,
            visibleEndUTF16Offset: visibleEndUTF16Offset,
            question: prompt,
            excerpt: nil,
            enableLocalRAG: enableLocalRAG,
            enableWebSearch: enableWebSearch,
            container: container
        )
    }

    private func startWindowCharacterAnalysis() {
        if !hasAPIKey {
            showAISettings = true
            return
        }
        let valid = chapters.filter { !$0.isVolume && $0.index <= currentChapterIndex }.map(\.index)
        let target: [Int]
        switch recapScope {
        case .recent3: target = Array(valid.suffix(3))
        case .recent5: target = Array(valid.suffix(5))
        case .recent10: target = Array(valid.suffix(10))
        case .allRead: target = valid
        }
        Task {
            await container.startBackgroundBookAnalysis(
                book: book,
                chapters: chapters,
                targetIndices: target.isEmpty ? [currentChapterIndex] : target
            )
            Toast.show("正在同步回顾与图鉴（\(recapScope.rawValue)），可继续阅读")
        }
    }

    private func startBackgroundAnalysis(includeUnread: Bool) {
        if !hasAPIKey {
            showAISettings = true
            return
        }
        let validChapters = chapters.filter { !$0.isVolume }
        let targetIndices = includeUnread
            ? validChapters.map(\.index)
            : validChapters.filter { $0.index <= currentChapterIndex }.map(\.index)
        Task {
            await container.startBackgroundBookAnalysis(
                book: book,
                chapters: chapters,
                targetIndices: targetIndices
            )
            Toast.show("已开始后台分析，可继续阅读")
        }
    }
}

// MARK: - Tab 1: 讨论（多会话切换 + 后台流式存活 + Markdown + 思考折叠 + 引用摘录）

private struct PureReadChatTabView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var runtime: PureReadAICompanionRuntime

    let book: PureReadBook
    let bookKey: String
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let currentChapterTitle: String
    let currentChapterBody: String
    let visibleEndUTF16Offset: Int?
    let wiki: PureReadBookWiki
    let hasAPIKey: Bool

    @Binding var activeExcerpt: String?
    @Binding var inputText: String
    @Binding var enableLocalRAG: Bool
    @Binding var enableWebSearch: Bool

    let onShowSessions: () -> Void
    let onRequireAISettings: () -> Void

    @State private var copiedMessageID: UUID? = nil

    private var allSessions: [PureReadAIChatSession] {
        runtime.sessions(for: bookKey)
    }

    private var currentSession: PureReadAIChatSession? {
        runtime.activeSession(for: bookKey)
    }

    private var messages: [PureReadAIChatMessage] {
        currentSession?.messages ?? []
    }

    private var streamState: PureReadAICompanionRuntime.DiscussionStreamState {
        runtime.discussionState(for: bookKey)
    }

    private var isStreamingCurrentSession: Bool {
        streamState.isStreaming && streamState.sessionID == currentSession?.id
    }

    private var visibleCurrentChapterCharacters: [PureReadCharacterProfile] {
        wiki.visibleCharacters(maxChapterIndex: currentChapterIndex)
            .filter { $0.appearanceChapterIndices.contains(currentChapterIndex) }
    }

    private var recommendedPrompts: [String] {
        if let first = visibleCurrentChapterCharacters.first {
            return [
                "梳理本章核心剧情与关键转折",
                "分析「\(first.name)」在本章的行为动机与处境",
                "本章埋下了哪些值得留意的伏笔或悬念？"
            ]
        }
        return [
            "梳理本章核心剧情与关键转折",
            "盘点本章出场人物及其关系立场",
            "本章埋下了哪些值得留意的伏笔或悬念？"
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            sessionHeaderBar
            Rectangle().fill(ReadingTheme.separator.opacity(0.6)).frame(height: 0.5)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        contextModeRow
                        excerptCardIfPresent
                        if messages.isEmpty && !isStreamingCurrentSession {
                            recommendedPromptsList
                        }
                        ForEach(messages) { msg in
                            chatMessageBubble(
                                msg,
                                isLatestAssistant: !isStreamingCurrentSession && msg.id == messages.last(where: { $0.role == "assistant" })?.id
                            )
                            .id(msg.id)
                        }
                        if isStreamingCurrentSession {
                            streamingAssistantBubble
                                .id("streaming-assistant-anchor")
                        }
                        if let err = streamState.error, !err.isEmpty {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .readingDismissKeyboardOnScroll()
                .onChange(of: messages.count) { _ in
                    scrollToBottom(proxy: proxy)
                }
                .onChange(of: isStreamingCurrentSession) { streaming in
                    if streaming { scrollToBottom(proxy: proxy) }
                }
            }

            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
            bottomInputBar
        }
    }

    private var sessionHeaderBar: some View {
        HStack(spacing: 8) {
            Button(action: onShowSessions) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                    Text(currentSession?.title ?? "新对话")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                    if !messages.isEmpty {
                        Text("\(messages.count) 条")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ReadingTheme.flatCard, in: Capsule())
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            Button(action: onShowSessions) {
                HStack(spacing: 3) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption2.weight(.semibold))
                    Text(allSessions.count > 1 ? "历史会话(\(allSessions.count))" : "历史会话")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(ReadingTheme.secondaryInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(ReadingTheme.flatCard, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                runtime.startNewSession(for: book)
            } label: {
                Image(systemName: "plus")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ReadingTheme.accent)
                    .frame(width: 26, height: 26)
                    .background(ReadingTheme.accentSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("新建对话")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(ReadingTheme.canvas)
    }

    private var contextModeRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    contextModePill(title: "本章语境", icon: "doc.text", active: !enableLocalRAG) {
                        enableLocalRAG = false
                    }
                    contextModePill(title: "全书检索", icon: "text.magnifyingglass", active: enableLocalRAG) {
                        enableLocalRAG = true
                    }
                    contextModePill(title: "联网考据", icon: "globe", active: enableWebSearch) {
                        enableWebSearch.toggle()
                    }
                }
            }
            HStack(spacing: 3) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.caption2)
                    .foregroundStyle(Color(uiColor: .systemTeal))
                Text("至第\(currentChapterIndex + 1)章")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private var excerptCardIfPresent: some View {
        if let excerpt = activeExcerpt, !excerpt.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(ReadingTheme.accent)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("引用片段")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Spacer()
                        Button { activeExcerpt = nil } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(excerpt)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(3)
                }
            }
            .padding(10)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var recommendedPromptsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(recommendedPrompts, id: \.self) { prompt in
                Button {
                    sendMessage(text: prompt)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.accent)
                        Text(prompt)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 6)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var streamingAssistantBubble: some View {
        HStack {
            VStack(alignment: .leading, spacing: 8) {
                if let thought = streamState.reasoning, !thought.isEmpty {
                    PureReadCollapsibleThinkingBox(text: thought)
                }

                if streamState.text.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在结合前文思考…")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                } else {
                    PureReadMarkdownText(streamState.text)
                }

                if !streamState.citations.isEmpty {
                    citationsStrip(streamState.citations)
                }
            }
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            Spacer(minLength: 20)
        }
    }

    @ViewBuilder
    private func chatMessageBubble(_ msg: PureReadAIChatMessage, isLatestAssistant: Bool) -> some View {
        if msg.role == "user" {
            HStack {
                Spacer(minLength: 44)
                Text(msg.text)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.onAccent)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        } else {
            let split = PureReadAIStreamingFormatter.splitReasoning(msg.text)
            let resolvedThought = (msg.reasoning?.isEmpty == false) ? msg.reasoning : split.reasoning
            let resolvedBody = split.content.isEmpty ? msg.text : split.content
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    if let thought = resolvedThought, !thought.isEmpty {
                        PureReadCollapsibleThinkingBox(text: thought)
                    }
                    PureReadMarkdownText(resolvedBody.isEmpty ? "…" : resolvedBody)
                    if !msg.citations.isEmpty {
                        citationsStrip(msg.citations)
                    }
                    if !resolvedBody.isEmpty {
                        HStack(spacing: 14) {
                            Button {
                                UIPasteboard.general.string = resolvedBody
                                copiedMessageID = msg.id
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                                    if copiedMessageID == msg.id { copiedMessageID = nil }
                                }
                            } label: {
                                Label(
                                    copiedMessageID == msg.id ? "已复制" : "复制",
                                    systemImage: copiedMessageID == msg.id ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(copiedMessageID == msg.id ? .green : ReadingTheme.secondaryInk)
                            }
                            .buttonStyle(.plain)

                            if isLatestAssistant {
                                Button {
                                    runtime.regenerateLastReply(
                                        book: book,
                                        chapters: chapters,
                                        chapterIndex: currentChapterIndex,
                                        chapterTitle: currentChapterTitle,
                                        chapterBody: currentChapterBody,
                                        visibleEndUTF16Offset: visibleEndUTF16Offset,
                                        enableLocalRAG: enableLocalRAG,
                                        enableWebSearch: enableWebSearch,
                                        container: container
                                    )
                                } label: {
                                    Label("重新回答", systemImage: "arrow.clockwise")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(14)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Spacer(minLength: 20)
            }
        }
    }

    private func citationsStrip(_ citations: [PureReadWebCitation]) -> some View {
        PureReadFlowWrap(spacing: 6) {
            ForEach(citations) { cite in
                if let url = URL(string: cite.url) {
                    Link(destination: url) {
                        Label(cite.title, systemImage: "globe")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(ReadingTheme.accentSoft, in: Capsule())
                            .foregroundStyle(ReadingTheme.ink)
                    }
                }
            }
        }
    }

    private var bottomInputBar: some View {
        let isBusy = runtime.isStreamingDiscussion(for: bookKey)
        let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            Group {
                if #available(iOS 16.0, *) {
                    TextField(
                        enableWebSearch ? "提问或查历史文化考据…" : "围绕已读剧情自由提问…",
                        text: $inputText,
                        axis: .vertical
                    )
                    .lineLimit(1...4)
                } else {
                    TextField(
                        enableWebSearch ? "提问或查历史文化考据…" : "围绕已读剧情自由提问…",
                        text: $inputText
                    )
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .submitLabel(.send)
            .onSubmit {
                if !isBusy && canSend {
                    sendMessage(text: inputText)
                }
            }

            if isBusy {
                Button {
                    runtime.cancelDiscussion(for: bookKey)
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止生成")
            } else {
                Button {
                    sendMessage(text: inputText)
                } label: {
                    ZStack {
                        Circle()
                            .fill(canSend ? ReadingTheme.accentFill : Color(uiColor: .tertiarySystemFill))
                            .frame(width: 30, height: 30)
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(canSend ? ReadingTheme.onAccent : Color(uiColor: .secondaryLabel))
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("发送")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(ReadingTheme.canvas)
    }

    private func contextModePill(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.secondaryInk)
        }
        .buttonStyle(.plain)
    }

    private func sendMessage(text: String) {
        if !hasAPIKey {
            onRequireAISettings()
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let excerptToUse = activeExcerpt
        inputText = ""
        activeExcerpt = nil
        runtime.sendDiscussion(
            book: book,
            chapters: chapters,
            chapterIndex: currentChapterIndex,
            chapterTitle: currentChapterTitle,
            chapterBody: currentChapterBody,
            visibleEndUTF16Offset: visibleEndUTF16Offset,
            question: trimmed,
            excerpt: excerptToUse,
            enableLocalRAG: enableLocalRAG,
            enableWebSearch: enableWebSearch,
            container: container
        )
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if isStreamingCurrentSession {
                proxy.scrollTo("streaming-assistant-anchor", anchor: .bottom)
            } else if let lastID = messages.last?.id {
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
    }
}

// MARK: - 多会话历史管理 Sheet

private struct PureReadChatSessionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var runtime: PureReadAICompanionRuntime

    let book: PureReadBook
    let bookKey: String

    private var sessions: [PureReadAIChatSession] {
        runtime.sessions(for: bookKey)
    }

    private var activeID: UUID? {
        runtime.activeSessionID(for: bookKey)
    }

    var body: some View {
        ReadingNavigationStack {
            Group {
                if sessions.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.largeTitle)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                        Text("还没有历史会话")
                            .font(.headline)
                            .foregroundStyle(ReadingTheme.ink)
                        Text("点击右上角「新建对话」，随时开启新的讨论话题")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ReadingTheme.canvas.ignoresSafeArea())
                } else {
                    List {
                        ForEach(sessions) { session in
                            Button {
                                runtime.selectSession(session.id, for: bookKey)
                                dismiss()
                            } label: {
                                sessionRow(session, isSelected: session.id == activeID)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    runtime.deleteSession(id: session.id, book: book, aiService: container.aiService)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        .onDelete { offsets in
                            let targets = offsets.compactMap { sessions.indices.contains($0) ? sessions[$0] : nil }
                            for target in targets {
                                runtime.deleteSession(id: target.id, book: book, aiService: container.aiService)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("历史会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        runtime.startNewSession(for: book)
                        dismiss()
                    } label: {
                        Label("新建对话", systemImage: "plus")
                    }
                }
            }
        }
        .modifier(PureReadMediumLargeDetentModifier(iOS15Fraction: 0.62))
    }

    private func sessionRow(_ session: PureReadAIChatSession, isSelected: Bool) -> some View {
        let preview = session.messages.last?.text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "空白对话"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(session.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(1)
                if isSelected {
                    Text("当前")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ReadingTheme.onAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(ReadingTheme.accentFill, in: Capsule())
                }
                Spacer(minLength: 4)
                Text(session.updatedAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.tertiaryInk)
            }
            HStack(spacing: 8) {
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(session.messages.count) 条")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Tab 2: 回顾（后台流式 + 思考折叠 + 伏笔与悬念 + 阶段脉络）

private struct PureReadRecapTabView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var runtime: PureReadAICompanionRuntime

    let book: PureReadBook
    let bookKey: String
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let currentChapterTitle: String
    let currentChapterBody: String
    let visibleEndUTF16Offset: Int?
    @Binding var wiki: PureReadBookWiki
    @Binding var recapScope: AIRecapScope
    let hasAPIKey: Bool
    let onJumpToChapter: (Int) -> Void
    let onRequireAISettings: () -> Void
    let onStartBackgroundAnalysis: (Bool) -> Void

    @State private var cachedRecapRaw: String = ""
    @State private var recapSyncedChapter: Int? = nil
    @State private var recapUpdatedAt: Date? = nil
    @State private var copiedRecap: Bool = false
    @State private var showAllDigests: Bool = false
    @State private var allowSpoilerWholeBook: Bool = false
    @State private var showBackgroundAnalysisSection: Bool = false

    private var jobSnapshot: PureReadAIAnalysisJobSnapshot? {
        container.aiJobSnapshots[book.bookUrl]
    }

    private var recapStreamState: PureReadAICompanionRuntime.RecapStreamState {
        runtime.recapState(for: bookKey)
    }

    private var isGeneratingCurrentScope: Bool {
        runtime.isStreamingRecap(for: bookKey, scope: recapScope.rawValue)
    }

    private var displayedRecapParts: (reasoning: String?, content: String) {
        if isGeneratingCurrentScope {
            return (recapStreamState.reasoning, recapStreamState.text)
        }
        if !recapStreamState.text.isEmpty && recapStreamState.scope == recapScope.rawValue {
            return (recapStreamState.reasoning, recapStreamState.text)
        }
        return PureReadAIStreamingFormatter.splitReasoning(cachedRecapRaw)
    }

    private var readDigests: [PureReadChapterDigest] {
        wiki.digests
            .filter { $0.chapterIndex <= currentChapterIndex }
            .sorted { $0.chapterIndex > $1.chapterIndex }
    }

    private var unanalyzedReadChapterCount: Int {
        let analyzed = Set(wiki.analyzedChapterIndices)
        return chapters.filter { !$0.isVolume && $0.index <= currentChapterIndex && !analyzed.contains($0.index) }.count
    }

    private var recapActionButtonTitle: String {
        if isGeneratingCurrentScope {
            return "正在梳理前情提要…"
        }
        if recapScope == .allRead && jobSnapshot?.state == .running {
            return "正在同步回顾与图鉴…"
        }
        return displayedRecapParts.content.isEmpty ? "生成前情提要" : "更新前情提要"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PureReadSharedAnalysisProgressCard(
                    book: book,
                    jobSnapshot: jobSnapshot,
                    allowSpoilerWholeBook: allowSpoilerWholeBook,
                    onResume: { onStartBackgroundAnalysis(allowSpoilerWholeBook) }
                )

                behindProgressBanner
                scopeAndActionBlock
                recapErrorBanner
                recapContentCard

                PureReadForeshadowingSectionView(
                    book: book,
                    chapters: chapters,
                    currentChapterIndex: currentChapterIndex,
                    wiki: $wiki,
                    onJumpToChapter: onJumpToChapter
                )

                chapterDigestsTimeline
                backgroundAnalysisDisclosure
            }
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
            .padding(16)
        }
        .onAppear { loadCachedRecapForScope() }
        .onChange(of: recapScope) { _ in loadCachedRecapForScope() }
        .onChange(of: wiki.updatedAt) { _ in loadCachedRecapForScope() }
        .onChange(of: isGeneratingCurrentScope) { running in
            if !running { loadCachedRecapForScope() }
        }
    }

    @ViewBuilder
    private var behindProgressBanner: some View {
        if let synced = recapSyncedChapter,
           synced < currentChapterIndex,
           !displayedRecapParts.content.isEmpty,
           !isGeneratingCurrentScope,
           jobSnapshot?.state != .running {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Text("已回顾至第 \(synced + 1) 章 · 落后 \(currentChapterIndex - synced) 章")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
                Button("同步最新") { triggerGenerateRecap() }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(ReadingTheme.accentSoft, in: Capsule())
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var scopeAndActionBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            PureReadSharedScopeSelectorPills(recapScope: $recapScope)

            Button {
                triggerGenerateRecap()
            } label: {
                HStack(spacing: 6) {
                    if isGeneratingCurrentScope || (recapScope == .allRead && jobSnapshot?.state == .running) {
                        ProgressView().tint(ReadingTheme.onAccent)
                    } else {
                        Image(systemName: "sparkles")
                    }
                    Text(recapActionButtonTitle)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(ReadingTheme.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isGeneratingCurrentScope || (recapScope == .allRead && jobSnapshot?.state == .running))

            if displayedRecapParts.content.isEmpty && !isGeneratingCurrentScope {
                Text(
                    recapScope == .allRead
                        ? "将同步整理至第 \(currentChapterIndex + 1) 章的剧情回顾与图鉴"
                        : "仅回顾已读至第 \(currentChapterIndex + 1) 章的内容（严格防剧透）"
                )
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    @ViewBuilder
    private var recapErrorBanner: some View {
        if let err = recapStreamState.error, !err.isEmpty {
            Text(err)
                .font(.caption)
                .foregroundStyle(.red)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private var recapContentCard: some View {
        let parts = displayedRecapParts
        if !parts.content.isEmpty || !(parts.reasoning?.isEmpty ?? true) || isGeneratingCurrentScope {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Label(
                        recapScope == .allRead
                            ? "已读全部回顾（1 ~ \((recapSyncedChapter ?? currentChapterIndex) + 1) 章）"
                            : "前情提要（\(recapScope.rawValue)）",
                        systemImage: "text.book.closed"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                    Spacer()
                    if isGeneratingCurrentScope {
                        Button("停止") {
                            runtime.cancelRecap(for: bookKey)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                        .buttonStyle(.plain)
                    } else {
                        if let updatedAt = recapUpdatedAt {
                            Text(updatedAt, style: .time)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        if !parts.content.isEmpty {
                            Button {
                                UIPasteboard.general.string = parts.content
                                copiedRecap = true
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                                    copiedRecap = false
                                }
                            } label: {
                                Image(systemName: copiedRecap ? "checkmark" : "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(copiedRecap ? .green : ReadingTheme.secondaryInk)
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let thought = parts.reasoning, !thought.isEmpty {
                    PureReadCollapsibleThinkingBox(text: thought)
                }

                if parts.content.isEmpty && isGeneratingCurrentScope {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在梳理已读脉络…")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                } else if !parts.content.isEmpty {
                    PureReadMarkdownText(parts.content)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    @ViewBuilder
    private var chapterDigestsTimeline: some View {
        if !readDigests.isEmpty {
            let visibleDigests = showAllDigests ? readDigests : Array(readDigests.prefix(6))
            LazyVStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("章节脉络（共 \(readDigests.count) 章）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Spacer()
                    if readDigests.count > 6 {
                        Button(showAllDigests ? "收起" : "查看全部") {
                            withAnimation(.easeInOut(duration: 0.2)) { showAllDigests.toggle() }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                        .buttonStyle(.plain)
                    }
                }

                ForEach(visibleDigests) { digest in
                    Button {
                        onJumpToChapter(digest.chapterIndex)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Circle()
                                    .fill(ReadingTheme.accent)
                                    .frame(width: 6, height: 6)
                                Text(digest.chapterTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .lineLimit(1)
                                Spacer()
                                HStack(spacing: 2) {
                                    Text("跳转")
                                    Image(systemName: "chevron.right")
                                }
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            Text(digest.summary)
                                .font(.footnote)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineSpacing(4)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(13)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var backgroundAnalysisDisclosure: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showBackgroundAnalysisSection.toggle() }
            } label: {
                HStack {
                    Label("分析已读章节", systemImage: "cpu")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    if let snap = jobSnapshot, snap.state == .running {
                        Text("\(snap.completedChapters)/\(snap.totalTargetChapters) 章")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ReadingTheme.accent)
                    }
                    Image(systemName: showBackgroundAnalysisSection ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                }
            }
            .buttonStyle(.plain)

            if showBackgroundAnalysisSection {
                Divider()
                Toggle("包含未读章节（可能剧透）", isOn: $allowSpoilerWholeBook)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                Button {
                    onStartBackgroundAnalysis(allowSpoilerWholeBook)
                } label: {
                    HStack {
                        Text(
                            allowSpoilerWholeBook
                                ? "启动后台全书分析（共 \(chapters.count) 章）"
                                : "启动后台分析已读章节（1 ~ \(currentChapterIndex + 1) 章）"
                        )
                        .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "play.circle.fill")
                    }
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func loadCachedRecapForScope() {
        if recapScope == .allRead {
            if !wiki.overallRecap.isEmpty {
                cachedRecapRaw = wiki.overallRecap
                recapSyncedChapter = wiki.overallRecapChapterIndex
                recapUpdatedAt = wiki.overallRecapUpdatedAt ?? wiki.updatedAt
                return
            }
            if let cached = PureReadAICompanionCache.loadRecap(bookUrl: book.bookUrl, scope: AIRecapScope.allRead.rawValue) {
                cachedRecapRaw = cached.text
                recapSyncedChapter = cached.chapterIndex
                recapUpdatedAt = cached.updatedAt
                return
            }
            cachedRecapRaw = ""
            recapSyncedChapter = nil
            recapUpdatedAt = nil
        } else if let cached = PureReadAICompanionCache.loadRecap(bookUrl: book.bookUrl, scope: recapScope.rawValue) {
            cachedRecapRaw = cached.text
            recapSyncedChapter = cached.chapterIndex
            recapUpdatedAt = cached.updatedAt
        } else {
            cachedRecapRaw = ""
            recapSyncedChapter = nil
            recapUpdatedAt = nil
        }
    }

    private func triggerGenerateRecap() {
        if !hasAPIKey {
            onRequireAISettings()
            return
        }
        if recapScope == .allRead && unanalyzedReadChapterCount > 0 {
            onStartBackgroundAnalysis(false)
            return
        }
        runtime.startRecap(
            book: book,
            chapters: chapters,
            chapterIndex: currentChapterIndex,
            chapterTitle: currentChapterTitle,
            chapterBody: currentChapterBody,
            visibleEndUTF16Offset: visibleEndUTF16Offset,
            scopeRawValue: recapScope.rawValue,
            isAllReadScope: recapScope == .allRead,
            recentChapterCount: recapScope.chapterCount,
            wikiDigests: wiki.digests,
            container: container
        )
    }
}

// MARK: - 伏笔与悬念追踪区（严格防剧透 + 状态切换 + 跳转埋设章）

private struct PureReadForeshadowingSectionView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    @Binding var wiki: PureReadBookWiki
    let onJumpToChapter: (Int) -> Void

    @State private var filter: AIForeshadowingFilter = .open
    @State private var expandedIDs: Set<UUID> = []
    @State private var showAddSheet: Bool = false

    private var visibleThreads: [PureReadForeshadowingThread] {
        wiki.visibleForeshadowings(maxChapterIndex: currentChapterIndex)
            .sorted { lhs, rhs in
                if lhs.isResolved != rhs.isResolved { return !lhs.isResolved }
                return lhs.plantedChapterIndex > rhs.plantedChapterIndex
            }
    }

    private var openCount: Int {
        visibleThreads.filter { !$0.isResolved }.count
    }

    private var resolvedCount: Int {
        visibleThreads.filter(\.isResolved).count
    }

    private var filteredThreads: [PureReadForeshadowingThread] {
        switch filter {
        case .open: return visibleThreads.filter { !$0.isResolved }
        case .resolved: return visibleThreads.filter(\.isResolved)
        case .all: return visibleThreads
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("伏笔与悬念", systemImage: "bookmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.coral)
                if !visibleThreads.isEmpty {
                    Text("\(openCount) 未解 / \(visibleThreads.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Spacer()
                Button {
                    showAddSheet = true
                } label: {
                    Label("记伏笔", systemImage: "plus")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !visibleThreads.isEmpty {
                HStack(spacing: 6) {
                    filterPill(.open, count: openCount)
                    filterPill(.resolved, count: resolvedCount)
                    filterPill(.all, count: visibleThreads.count)
                    Spacer(minLength: 0)
                }

                if filteredThreads.isEmpty {
                    Text(filter == .open ? "当前已读进度下暂无未解伏笔" : "暂无已回收伏笔")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 8) {
                        ForEach(filteredThreads) { thread in
                            foreshadowingCard(thread)
                        }
                    }
                }
            } else {
                Text("分析已读章节时会自动追踪剧情伏笔，也可点右上角手动记录。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .sheet(isPresented: $showAddSheet) {
            PureReadAddForeshadowingSheet(defaultChapterIndex: currentChapterIndex) { created in
                Task { await addForeshadowing(created) }
            }
        }
    }

    private func filterPill(_ item: AIForeshadowingFilter, count: Int) -> some View {
        let selected = filter == item
        return Button {
            filter = item
        } label: {
            Text("\(item.rawValue) \(count)")
                .font(.caption2.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.secondaryInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(selected ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func foreshadowingCard(_ thread: PureReadForeshadowingThread) -> some View {
        let expanded = expandedIDs.contains(thread.id)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Text(thread.isResolved ? "已回收" : "未解")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(thread.isResolved ? ReadingTheme.statusHealthy : ReadingTheme.coral)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (thread.isResolved ? ReadingTheme.statusHealthy : ReadingTheme.coral).opacity(0.14),
                        in: Capsule()
                    )
                    .fixedSize()

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if expanded { expandedIDs.remove(thread.id) } else { expandedIDs.insert(thread.id) }
                    }
                } label: {
                    Text(thread.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Menu {
                    Button {
                        Task { await toggleResolved(thread) }
                    } label: {
                        Label(
                            thread.isResolved ? "标为未解" : "标为已回收",
                            systemImage: thread.isResolved ? "arrow.uturn.backward" : "checkmark.circle"
                        )
                    }
                    Button {
                        onJumpToChapter(thread.plantedChapterIndex)
                    } label: {
                        Label("跳转埋设章（第 \(thread.plantedChapterIndex + 1) 章）", systemImage: "bookmark")
                    }
                    Divider()
                    Button(role: .destructive) {
                        Task { await deleteThread(thread) }
                    } label: {
                        Label("删除伏笔", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(width: 24, height: 24)
                }
            }

            if !thread.summary.isEmpty {
                Text(thread.summary)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineSpacing(3.5)
                    .lineLimit(expanded ? nil : 2)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if expanded { expandedIDs.remove(thread.id) } else { expandedIDs.insert(thread.id) }
                        }
                    }
            }

            HStack(spacing: 8) {
                Button {
                    onJumpToChapter(thread.plantedChapterIndex)
                } label: {
                    Label("第 \(thread.plantedChapterIndex + 1) 章埋设", systemImage: "bookmark.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)

                if thread.isResolved, let resolvedIdx = thread.resolvedChapterIndex {
                    Button {
                        onJumpToChapter(resolvedIdx)
                    } label: {
                        Text("第 \(resolvedIdx + 1) 章回收")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ReadingTheme.statusHealthy)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(ReadingTheme.statusHealthy.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                Button(thread.isResolved ? "重开" : "标已回收") {
                    Task { await toggleResolved(thread) }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func toggleResolved(_ thread: PureReadForeshadowingThread) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        guard let idx = latest.foreshadowings.firstIndex(where: { $0.id == thread.id }) else { return }
        let nextResolved = !thread.isResolved
        latest.foreshadowings[idx].isResolved = nextResolved
        latest.foreshadowings[idx].resolvedChapterIndex = nextResolved ? currentChapterIndex : nil
        latest.updatedAt = Date()
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
        }
    }

    private func deleteThread(_ thread: PureReadForeshadowingThread) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        latest.foreshadowings.removeAll { $0.id == thread.id }
        latest.updatedAt = Date()
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
        }
    }

    private func addForeshadowing(_ thread: PureReadForeshadowingThread) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        latest.foreshadowings.insert(thread, at: 0)
        latest.updatedAt = Date()
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
        }
    }
}

private struct PureReadAddForeshadowingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let defaultChapterIndex: Int
    let onSave: (PureReadForeshadowingThread) -> Void

    @State private var title: String = ""
    @State private var summary: String = ""

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("伏笔标题") {
                    TextField("例如：玉佩背面的神秘铭文", text: $title)
                }
                Section("线索说明（第 \(defaultChapterIndex + 1) 章埋设）") {
                    TextEditor(text: $summary)
                        .frame(minHeight: 110)
                }
            }
            .navigationTitle("记录伏笔线索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanTitle.isEmpty else { return }
                        onSave(
                            PureReadForeshadowingThread(
                                title: cleanTitle,
                                summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                                plantedChapterIndex: defaultChapterIndex,
                                resolvedChapterIndex: nil,
                                isResolved: false
                            )
                        )
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .modifier(PureReadMediumLargeDetentModifier(iOS15Fraction: 0.56))
    }
}

// MARK: - Tab 3: 图鉴（严格防剧透 · 人物 / 设定 / 待补全 + 统一搜索 + 人物合并 + 世界设定）

private struct PureReadWikiTabView: View {
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let currentChapterBody: String
    @Binding var wiki: PureReadBookWiki
    @Binding var recapScope: AIRecapScope
    let hasAPIKey: Bool
    let onJumpToChapter: (Int) -> Void
    let onAskAI: (String) -> Void
    let onStartWindowSync: () -> Void
    let onStartBackgroundAnalysis: (Bool) -> Void

    @State private var subTab: AIWikiSubTab = .characters
    @State private var characterSort: AICharacterSortOrder = .frequency
    @State private var searchText: String = ""
    @State private var selectedLoreCategory: PureReadWorldLoreCategory? = nil
    @State private var showCreateLoreSheet: Bool = false

    private var jobSnapshot: PureReadAIAnalysisJobSnapshot? {
        container.aiJobSnapshots[book.bookUrl]
    }

    private var visibleCharacters: [PureReadCharacterProfile] {
        wiki.visibleCharacters(maxChapterIndex: currentChapterIndex)
    }

    private var visibleLore: [PureReadWorldLoreCard] {
        wiki.visibleLore(maxChapterIndex: currentChapterIndex)
    }

    private var completeCharacters: [PureReadCharacterProfile] {
        visibleCharacters.filter { !$0.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var stubCharacters: [PureReadCharacterProfile] {
        visibleCharacters.filter { $0.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var currentChapterCharacters: [PureReadCharacterProfile] {
        visibleCharacters.filter { $0.appearanceChapterIndices.contains(currentChapterIndex) }
    }

    private var topTierCharacterNames: Set<String> {
        let ranked = visibleCharacters
            .filter { $0.appearanceChapterIndices.count >= 2 }
            .sorted {
                if $0.appearanceChapterIndices.count != $1.appearanceChapterIndices.count {
                    return $0.appearanceChapterIndices.count > $1.appearanceChapterIndices.count
                }
                return $0.firstSeenChapterIndex < $1.firstSeenChapterIndex
            }
        return Set(ranked.prefix(2).map(\.name))
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedCharacters: [PureReadCharacterProfile] {
        let source: [PureReadCharacterProfile]
        if !trimmedSearch.isEmpty {
            source = visibleCharacters
        } else if subTab == .stubs {
            source = stubCharacters
        } else {
            source = completeCharacters.isEmpty ? stubCharacters : completeCharacters
        }

        let filtered = trimmedSearch.isEmpty ? source : source.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedSearch)
                || $0.roleTitle.localizedCaseInsensitiveContains(trimmedSearch)
                || $0.faction.localizedCaseInsensitiveContains(trimmedSearch)
                || $0.summary.localizedCaseInsensitiveContains(trimmedSearch)
                || $0.aliases.contains(where: { $0.localizedCaseInsensitiveContains(trimmedSearch) })
        }

        switch characterSort {
        case .frequency:
            return filtered.sorted {
                if $0.appearanceChapterIndices.count != $1.appearanceChapterIndices.count {
                    return $0.appearanceChapterIndices.count > $1.appearanceChapterIndices.count
                }
                return $0.firstSeenChapterIndex < $1.firstSeenChapterIndex
            }
        case .firstSeen:
            return filtered.sorted { $0.firstSeenChapterIndex < $1.firstSeenChapterIndex }
        case .name:
            return filtered.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        }
    }

    private var displayedLore: [PureReadWorldLoreCard] {
        let byCategory = selectedLoreCategory.map { cat in
            visibleLore.filter { $0.category == cat }
        } ?? visibleLore

        let filtered = trimmedSearch.isEmpty ? byCategory : byCategory.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedSearch)
                || $0.category.rawValue.localizedCaseInsensitiveContains(trimmedSearch)
                || $0.summary.localizedCaseInsensitiveContains(trimmedSearch)
                || $0.aliases.contains(where: { $0.localizedCaseInsensitiveContains(trimmedSearch) })
        }
        return filtered.sorted {
            if $0.appearanceChapterIndices.count != $1.appearanceChapterIndices.count {
                return $0.appearanceChapterIndices.count > $1.appearanceChapterIndices.count
            }
            return $0.firstSeenChapterIndex < $1.firstSeenChapterIndex
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                searchAndSortRow
                currentChapterStripIfNeeded
                PureReadSharedAnalysisProgressCard(
                    book: book,
                    jobSnapshot: jobSnapshot,
                    allowSpoilerWholeBook: false,
                    onResume: { onStartBackgroundAnalysis(false) }
                )
                PureReadSharedScopeSelectorPills(recapScope: $recapScope)
                wikiSubTabBar

                if subTab == .lore {
                    AnyView(loreSection)
                } else {
                    AnyView(characterListSection)
                }
            }
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
            .padding(16)
        }
        .sheet(isPresented: $showCreateLoreSheet) {
            PureReadLoreEditSheet(existing: nil, defaultChapterIndex: currentChapterIndex) { created in
                Task { await persistUpsertedLore(created) }
            }
        }
    }

    private var searchAndSortRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                TextField("搜索人物、设定、别名或简介", text: $searchText)
                    .font(.subheadline)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            if subTab == .lore {
                Button {
                    showCreateLoreSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ReadingTheme.accent)
                        .frame(width: 34, height: 34)
                        .background(ReadingTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("新建设定")
            } else {
                Menu {
                    ForEach(AICharacterSortOrder.allCases) { order in
                        Button { characterSort = order } label: {
                            if characterSort == order {
                                Label(order.rawValue, systemImage: "checkmark")
                            } else {
                                Text(order.rawValue)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .frame(width: 34, height: 34)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .accessibilityLabel("排序方式")
            }
        }
    }

    @ViewBuilder
    private var currentChapterStripIfNeeded: some View {
        if trimmedSearch.isEmpty && !currentChapterCharacters.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("本章")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .padding(.trailing, 2)
                    ForEach(currentChapterCharacters) { profile in
                        NavigationLink {
                            characterDetailDestination(for: profile)
                        } label: {
                            HStack(spacing: 5) {
                                PureReadMonogramAvatar(name: profile.name, size: 19)
                                Text(profile.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                            }
                            .padding(.leading, 4)
                            .padding(.trailing, 9)
                            .padding(.vertical, 4)
                            .background(ReadingTheme.flatCard, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(ReadingTheme.separator.opacity(0.6), lineWidth: 0.5)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var wikiSubTabBar: some View {
        let charCount = completeCharacters.isEmpty ? visibleCharacters.count : completeCharacters.count
        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    subTabPill(.characters, count: charCount)
                    subTabPill(.lore, count: visibleLore.count)
                    subTabPill(.stubs, count: stubCharacters.count)
                }
            }

            Spacer(minLength: 4)

            Button(action: onStartWindowSync) {
                Label("同步图鉴", systemImage: "sparkles")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ReadingTheme.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private func subTabPill(_ tab: AIWikiSubTab, count: Int) -> some View {
        let selected = subTab == tab
        return Button {
            subTab = tab
        } label: {
            Text("\(tab.rawValue) \(count)")
                .font(.caption.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(selected ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var characterListSection: some View {
        if displayedCharacters.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "person.2.crop.square.stack")
                    .font(.largeTitle)
                    .foregroundStyle(ReadingTheme.tertiaryInk)
                Text(
                    subTab == .stubs
                        ? "所有人物均已完成建档"
                        : (visibleCharacters.isEmpty ? "还没有已读进度的人物档案" : "未找到匹配的人物")
                )
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink)
                Text("严格防剧透：仅展示截至第 \(currentChapterIndex + 1) 章已出场的人物")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .multilineTextAlignment(.center)
                if visibleCharacters.isEmpty {
                    Button(action: onStartWindowSync) {
                        Label("整理人物档案", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.onAccent)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(ReadingTheme.accentFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .padding(.horizontal, 20)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            let coreNames = topTierCharacterNames
            LazyVStack(spacing: 8) {
                ForEach(displayedCharacters) { profile in
                    NavigationLink {
                        characterDetailDestination(for: profile)
                    } label: {
                        characterDossierRow(profile, isTopTier: coreNames.contains(profile.name))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var loreSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                loreCategoryPill(nil, title: "全部")
                ForEach(PureReadWorldLoreCategory.allCases) { cat in
                    loreCategoryPill(cat, title: cat.rawValue)
                }
            }
        }

        if displayedLore.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "book.closed")
                    .font(.largeTitle)
                    .foregroundStyle(ReadingTheme.tertiaryInk)
                Text(visibleLore.isEmpty ? "还没有世界观设定词条" : "该分类下暂无匹配设定")
                    .font(.headline)
                    .foregroundStyle(ReadingTheme.ink)
                Text("势力、地点、体系、器物与设定词条将在分析已读章节时自动汇总，也可手动新建。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button {
                        showCreateLoreSheet = true
                    } label: {
                        Label("新建设定", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.onAccent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(ReadingTheme.accentFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if visibleLore.isEmpty {
                        Button(action: onStartWindowSync) {
                            Label("AI 提取设定", systemImage: "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.accent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(ReadingTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .padding(.horizontal, 20)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            LazyVStack(spacing: 8) {
                ForEach(displayedLore) { card in
                    NavigationLink {
                        loreDetailDestination(for: card)
                    } label: {
                        loreCardRow(card)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func loreCategoryPill(_ category: PureReadWorldLoreCategory?, title: String) -> some View {
        let selected = selectedLoreCategory == category
        return Button {
            selectedLoreCategory = category
        } label: {
            HStack(spacing: 4) {
                if let category {
                    Image(systemName: category.systemImage)
                        .font(.caption2)
                }
                Text(title)
                    .font(.caption2.weight(selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.secondaryInk)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func loreCardRow(_ card: PureReadWorldLoreCard) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: card.category.systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.accent)
                .frame(width: 36, height: 36)
                .background(ReadingTheme.accentSoft, in: Circle())

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(card.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                    Text(card.category.rawValue)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        Text("\(max(1, card.appearanceChapterIndices.count))章")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                    }
                }
                if !card.aliases.isEmpty {
                    Text("别称：\(card.aliases.joined(separator: " · "))")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                        .lineLimit(1)
                }
                if !card.summary.isEmpty {
                    Text(card.summary)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineSpacing(2.5)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
    }

    private func characterDetailDestination(for profile: PureReadCharacterProfile) -> some View {
        PureReadCharacterDetailView(
            character: profile,
            allCharacters: visibleCharacters,
            book: book,
            chapters: chapters,
            currentChapterIndex: currentChapterIndex,
            chapterBody: currentChapterBody,
            onUpdateProfile: { updated in
                Task { await persistUpdatedCharacter(updated) }
            },
            onJumpToChapter: onJumpToChapter,
            onAskAI: onAskAI,
            onRenameCharacter: { id, newName in
                Task { await persistRenamedCharacter(id: id, newName: newName) }
            },
            onMergeCharacter: { sourceID, targetID in
                Task { await persistMergedCharacter(sourceID: sourceID, targetID: targetID) }
            },
            onDeleteCharacter: { id in
                Task { await persistDeletedCharacter(id: id) }
            }
        )
        .environmentObject(container)
    }

    private func loreDetailDestination(for card: PureReadWorldLoreCard) -> some View {
        PureReadLoreDetailView(
            card: card,
            book: book,
            chapters: chapters,
            currentChapterIndex: currentChapterIndex,
            chapterBody: currentChapterBody,
            onUpsertLore: { updated in
                Task { await persistUpsertedLore(updated) }
            },
            onDeleteLore: { id in
                Task { await persistDeletedLore(id: id) }
            },
            onJumpToChapter: onJumpToChapter,
            onAskAI: onAskAI
        )
        .environmentObject(container)
    }

    private func characterDossierRow(_ profile: PureReadCharacterProfile, isTopTier: Bool) -> some View {
        let uniqueRelations = PureReadBookWiki.canonicalizedRelations(for: profile, within: visibleCharacters)
        return HStack(alignment: .top, spacing: 11) {
            PureReadMonogramAvatar(name: profile.name, size: 38)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(profile.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if isTopTier {
                        Text("核心")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(ReadingTheme.onAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(ReadingTheme.accentFill, in: Capsule())
                            .fixedSize()
                            .layoutPriority(2)
                    }

                    let badgeText = !profile.faction.isEmpty ? profile.faction : profile.roleTitle
                    if !badgeText.isEmpty {
                        Text(badgeText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ReadingTheme.accent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(ReadingTheme.accentSoft, in: Capsule())
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 3) {
                        Text("\(max(1, profile.appearanceChapterIndices.count))章")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                    }
                    .fixedSize()
                    .layoutPriority(2)
                }

                if !profile.summary.isEmpty {
                    Text(profile.summary)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineSpacing(2.5)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                if !uniqueRelations.isEmpty {
                    PureReadFlowWrap(spacing: 5) {
                        ForEach(Array(uniqueRelations.prefix(3))) { rel in
                            Text("\(rel.targetName) · \(rel.label)")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(ReadingTheme.canvas.opacity(0.8), in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(ReadingTheme.separator.opacity(0.55), lineWidth: 0.5)
                                }
                        }
                        if uniqueRelations.count > 3 {
                            Text("+\(uniqueRelations.count - 3)")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(ReadingTheme.canvas.opacity(0.45), in: Capsule())
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
        .clipped()
    }

    // MARK: - Wiki Mutations

    private func persistUpdatedCharacter(_ updated: PureReadCharacterProfile) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        if let idx = latest.characters.firstIndex(where: { $0.id == updated.id }) {
            latest.characters[idx] = updated
        } else if let idx = latest.characters.firstIndex(where: { $0.name == updated.name }) {
            latest.characters[idx] = updated
        } else {
            latest.characters.append(updated)
        }
        latest.updatedAt = Date()
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
        }
    }

    private func persistRenamedCharacter(id: UUID, newName: String) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        guard latest.renameCharacter(id: id, newName: newName) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已重命名为「\(newName)」")
        }
    }

    private func persistMergedCharacter(sourceID: UUID, targetID: UUID) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        let sourceName = latest.characters.first(where: { $0.id == sourceID })?.name ?? ""
        let targetName = latest.characters.first(where: { $0.id == targetID })?.name ?? ""
        guard latest.mergeCharacter(sourceID: sourceID, into: targetID) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已将「\(sourceName)」合并至「\(targetName)」")
        }
    }

    private func persistDeletedCharacter(id: UUID) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        guard latest.deleteCharacter(id: id) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已删除人物档案")
        }
    }

    private func persistUpsertedLore(_ card: PureReadWorldLoreCard) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        latest.upsertLore(card)
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
        }
    }

    private func persistDeletedLore(id: UUID) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        guard latest.deleteLore(id: id) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已删除世界观设定")
        }
    }
}

// MARK: - 共享范围选择器与后台进度卡片

private struct PureReadSharedScopeSelectorPills: View {
    @Binding var recapScope: AIRecapScope

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AIRecapScope.allCases) { scope in
                let selected = recapScope == scope
                Button {
                    recapScope = scope
                } label: {
                    Text(scope.rawValue)
                        .font(.caption.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            selected ? ReadingTheme.accentFill : ReadingTheme.flatCard,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct PureReadSharedAnalysisProgressCard: View {
    @EnvironmentObject private var container: PureReadAppContainer
    let book: PureReadBook
    let jobSnapshot: PureReadAIAnalysisJobSnapshot?
    let allowSpoilerWholeBook: Bool
    let onResume: () -> Void

    var body: some View {
        if let snap = jobSnapshot, snap.state == .running || snap.state == .paused || snap.state == .failed {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if snap.state == .running {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: snap.state == .failed ? "exclamationmark.triangle.fill" : "pause.circle.fill")
                            .font(.caption)
                            .foregroundStyle(snap.state == .failed ? .orange : ReadingTheme.secondaryInk)
                    }
                    Text(snap.currentBatchTitle.isEmpty ? stateLabel(snap.state) : snap.currentBatchTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                    Spacer()
                    Text("\(snap.completedChapters)/\(snap.totalTargetChapters) 章")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                ProgressView(value: snap.progress)
                    .tint(ReadingTheme.accent)
                HStack(spacing: 10) {
                    if snap.state == .running {
                        Button("暂停") {
                            Task { await container.aiJobManager.pause(bookUrl: book.bookUrl) }
                        }
                        .font(.caption.weight(.medium))
                        .readingSecondaryButtonStyle()
                    } else {
                        Button("继续同步", action: onResume)
                            .font(.caption.weight(.medium))
                            .readingProminentButtonStyle()
                    }
                    Button("取消") {
                        Task { await container.aiJobManager.cancel(bookUrl: book.bookUrl) }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .buttonStyle(.plain)
                    if let err = snap.lastError, snap.state == .failed {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
            }
            .padding(12)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
    }

    private func stateLabel(_ state: PureReadAIJobState) -> String {
        switch state {
        case .idle: return "未开始"
        case .running: return "分析中"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "分析中断"
        }
    }
}

// MARK: - Markdown 轻量渲染与思考过程折叠盒

/// 高容错中文大模型 Markdown 原生渲染器（由 `PureReadAIMarkdownParser` 驱动）：
/// 完整支持中文标点紧贴 `**加粗**`、`###无空格标题`、`1.紧接中文`、GFM 表格、多行引用、围栏代码块、任务清单、分割线与链接。
struct PureReadMarkdownText: View {
    let raw: String
    var font: Font
    var lineSpacing: CGFloat
    var foregroundColor: Color

    init(
        _ raw: String,
        font: Font = .subheadline,
        lineSpacing: CGFloat = 5,
        foregroundColor: Color = ReadingTheme.ink
    ) {
        self.raw = raw
        self.font = font
        self.lineSpacing = lineSpacing
        self.foregroundColor = foregroundColor
    }

    var body: some View {
        let blocks = PureReadAIMarkdownParser.parse(raw)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: PureReadAIMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let runs):
            inlineText(from: runs, baseFont: level <= 2 ? .subheadline.weight(.bold) : .subheadline.weight(.semibold))
                .foregroundStyle(foregroundColor)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)

        case .paragraph(let runs):
            inlineText(from: runs, baseFont: font)
                .lineSpacing(lineSpacing)
                .foregroundStyle(foregroundColor)
                .fixedSize(horizontal: false, vertical: true)

        case .listItem(let indent, let marker, let checked, let runs):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let checked {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(checked ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                } else {
                    Text(marker)
                        .font(font.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                }
                inlineText(from: runs, baseFont: font)
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(foregroundColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14 + 2)

        case .blockquote(let paragraphs):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(ReadingTheme.accent.opacity(0.55))
                    .frame(width: 2.5)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, runs in
                        inlineText(from: runs, baseFont: font)
                            .lineSpacing(lineSpacing)
                            .foregroundStyle(foregroundColor.opacity(0.84))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 2)

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(foregroundColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.surface.opacity(0.88), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(ReadingTheme.separator.opacity(0.65), lineWidth: 0.5)
            }

        case .table(let headers, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    tableRow(cells: headers, isHeader: true)
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        Divider()
                        tableRow(cells: row, isHeader: false)
                            .background(idx.isMultiple(of: 2) ? Color.clear : ReadingTheme.surface.opacity(0.45))
                    }
                }
                .background(ReadingTheme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(ReadingTheme.separator.opacity(0.75), lineWidth: 0.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

        case .divider:
            Divider()
                .padding(.vertical, 2)
        }
    }

    private func tableRow(cells: [[PureReadAIMarkdownInlineRun]], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { idx, runs in
                if idx > 0 {
                    Rectangle()
                        .fill(ReadingTheme.separator.opacity(0.5))
                        .frame(width: 0.5)
                }
                inlineText(from: runs, baseFont: isHeader ? .caption.weight(.semibold) : .caption)
                    .foregroundStyle(foregroundColor)
                    .frame(minWidth: 72, maxWidth: 180, alignment: .leading)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
            }
        }
    }

    private func inlineText(from runs: [PureReadAIMarkdownInlineRun], baseFont: Font) -> Text {
        Text(makeAttributedString(from: runs, baseFont: baseFont))
    }

    private func makeAttributedString(from runs: [PureReadAIMarkdownInlineRun], baseFont: Font) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var segment = AttributedString(run.text)
            if run.style.contains(.code) {
                segment.font = .system(.footnote, design: .monospaced)
                segment.foregroundColor = ReadingTheme.accent
                segment.backgroundColor = ReadingTheme.accent.opacity(0.11)
            } else {
                var resolvedFont = baseFont
                if run.style.contains(.bold) {
                    resolvedFont = resolvedFont.bold()
                }
                if run.style.contains(.italic) {
                    resolvedFont = resolvedFont.italic()
                }
                segment.font = resolvedFont
                segment.foregroundColor = run.linkURL != nil ? ReadingTheme.accent : foregroundColor
            }
            if run.style.contains(.strikethrough) {
                segment.strikethroughStyle = .single
            }
            if let urlStr = run.linkURL,
               let url = URL(string: urlStr),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                segment.link = url
            }
            result.append(segment)
        }
        return result
    }
}

private struct PureReadCollapsibleThinkingBox: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .font(.caption2)
                    Text(expanded ? "收起思考过程" : "查看思考过程")
                        .font(.caption2.weight(.medium))
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .buttonStyle(.plain)

            if expanded {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ReadingTheme.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.7), lineWidth: 0.5)
        }
    }
}

// MARK: - 人物小传详情页（编辑 / 重命名 / 合并人物 / 删除 + 流式关系胶囊无限跳转 + FTS 检索）

struct PureReadCharacterDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var character: PureReadCharacterProfile
    let allCharacters: [PureReadCharacterProfile]
    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let chapterBody: String
    let onUpdateProfile: (PureReadCharacterProfile) -> Void
    let onJumpToChapter: (Int) -> Void
    let onAskAI: (String) -> Void
    var onRenameCharacter: ((UUID, String) -> Void)? = nil
    var onMergeCharacter: ((UUID, UUID) -> Void)? = nil
    var onDeleteCharacter: ((UUID) -> Void)? = nil
    var onOpenFullWiki: (() -> Void)? = nil
    var isPeekRoot: Bool = false

    @State private var isEnriching = false
    @State private var showEditSheet = false
    @State private var showRenameSheet = false
    @State private var showMergeSheet = false
    @State private var showDeleteConfirm = false
    @State private var showAllRelations = false
    @State private var ftsMatchedChapters: [PureReadChapter] = []
    @State private var hasRunFTSSearch: Bool = false

    init(
        character: PureReadCharacterProfile,
        allCharacters: [PureReadCharacterProfile],
        book: PureReadBook,
        chapters: [PureReadChapter],
        currentChapterIndex: Int,
        chapterBody: String,
        onUpdateProfile: @escaping (PureReadCharacterProfile) -> Void,
        onJumpToChapter: @escaping (Int) -> Void,
        onAskAI: @escaping (String) -> Void,
        onRenameCharacter: ((UUID, String) -> Void)? = nil,
        onMergeCharacter: ((UUID, UUID) -> Void)? = nil,
        onDeleteCharacter: ((UUID) -> Void)? = nil,
        onOpenFullWiki: (() -> Void)? = nil,
        isPeekRoot: Bool = false
    ) {
        self._character = State(initialValue: character)
        self.allCharacters = allCharacters
        self.book = book
        self.chapters = chapters
        self.currentChapterIndex = currentChapterIndex
        self.chapterBody = chapterBody
        self.onUpdateProfile = onUpdateProfile
        self.onJumpToChapter = onJumpToChapter
        self.onAskAI = onAskAI
        self.onRenameCharacter = onRenameCharacter
        self.onMergeCharacter = onMergeCharacter
        self.onDeleteCharacter = onDeleteCharacter
        self.onOpenFullWiki = onOpenFullWiki
        self.isPeekRoot = isPeekRoot
    }

    private var mergeCandidates: [PureReadCharacterProfile] {
        allCharacters.filter { $0.id != character.id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow
                quickActionBar
                summaryAndAttributesCard
                relationsCapsuleCard
                appearancesAndMetaCard
                ftsResultsCard
            }
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle(character.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 10) {
                    if isPeekRoot, let onOpenFullWiki {
                        Button("全部图鉴") {
                            dismiss()
                            onOpenFullWiki()
                        }
                        .font(.subheadline)
                    }
                    Menu {
                        Button { showEditSheet = true } label: {
                            Label("编辑档案", systemImage: "pencil")
                        }
                        if onRenameCharacter != nil {
                            Button { showRenameSheet = true } label: {
                                Label("重命名人物", systemImage: "character.cursor.ibeam")
                            }
                        }
                        if onMergeCharacter != nil && !mergeCandidates.isEmpty {
                            Button { showMergeSheet = true } label: {
                                Label("合并到其他人物", systemImage: "arrow.triangle.merge")
                            }
                        }
                        if onDeleteCharacter != nil {
                            Divider()
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label("删除人物", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多人物操作")
                }
            }
        }
        .sheet(isPresented: $showEditSheet) {
            PureReadCharacterEditSheet(profile: character) { updated in
                character = updated
                onUpdateProfile(updated)
            }
        }
        .sheet(isPresented: $showRenameSheet) {
            PureReadCharacterRenameSheet(currentName: character.name) { newName in
                let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != character.name else { return }
                let oldName = character.name
                character.name = trimmed
                if !character.aliases.contains(oldName) {
                    character.aliases.append(oldName)
                }
                onRenameCharacter?(character.id, trimmed)
            }
        }
        .sheet(isPresented: $showMergeSheet) {
            PureReadCharacterMergeSheet(
                source: character,
                candidates: mergeCandidates
            ) { target in
                onMergeCharacter?(character.id, target.id)
                dismiss()
            }
        }
        .alert("删除「\(character.name)」？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                onDeleteCharacter?(character.id)
                dismiss()
            }
        } message: {
            Text("删除后该人物档案将从本书图鉴中移除，之后重新分析章节可再次生成。")
        }
    }

    private var headerRow: some View {
        HStack(spacing: 13) {
            PureReadMonogramAvatar(name: character.name, size: 48)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(character.name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    if !character.roleTitle.isEmpty {
                        Text(character.roleTitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(ReadingTheme.flatCard, in: Capsule())
                    }
                }
                HStack(spacing: 6) {
                    if !character.faction.isEmpty {
                        Text(character.faction)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(ReadingTheme.accentSoft, in: Capsule())
                    }
                    Text("出场 \(max(1, character.appearanceChapterIndices.count)) 章")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var quickActionBar: some View {
        let hasBio = !character.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 8) {
            Button {
                Task { await enrichBioWithAI() }
            } label: {
                HStack(spacing: 5) {
                    if isEnriching {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                    }
                    Text(isEnriching ? "整理中…" : (hasBio ? "AI 更新" : "AI 补全"))
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(hasBio ? ReadingTheme.accent : ReadingTheme.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(hasBio ? ReadingTheme.accentSoft : ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isEnriching)

            Button {
                let prompt = "请结合截至第 \(currentChapterIndex + 1) 章的已读剧情，深度分析「\(character.name)」的性格特点、核心动机与关键行动（防剧透）。"
                dismiss()
                onAskAI(prompt)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.caption.weight(.semibold))
                    Text("问 AI TA")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(hasBio ? ReadingTheme.onAccent : ReadingTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(hasBio ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)

            Button { showEditSheet = true } label: {
                Text("编辑")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var summaryAndAttributesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !character.aliases.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("别名")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text(character.aliases.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            if !character.roleTitle.isEmpty {
                HStack(alignment: .center, spacing: 8) {
                    Text("定位")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.coral)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(ReadingTheme.coral.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Text(character.roleTitle)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.ink)
                }
            }

            if character.summary.isEmpty {
                Text("暂无简介，点上方「AI 补全」生成。")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineSpacing(5)
            } else {
                Text(character.summary)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineSpacing(5)
                    .textSelection(.enabled)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var relationsCapsuleCard: some View {
        let uniqueRelations = PureReadBookWiki.canonicalizedRelations(for: character, within: allCharacters)
        let visibleRelations = showAllRelations ? uniqueRelations : Array(uniqueRelations.prefix(10))
        if !uniqueRelations.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("人物关系（\(uniqueRelations.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Spacer()
                    if uniqueRelations.count > 10 {
                        Button(showAllRelations ? "收起" : "展开全部") {
                            withAnimation(.easeInOut(duration: 0.2)) { showAllRelations.toggle() }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                        .buttonStyle(.plain)
                    }
                }

                PureReadFlowWrap(spacing: 6) {
                    ForEach(visibleRelations) { rel in
                        let linked = PureReadBookWiki.resolveCharacter(named: rel.targetName, within: allCharacters)
                        if let linked {
                            NavigationLink {
                                PureReadCharacterDetailView(
                                    character: linked,
                                    allCharacters: allCharacters,
                                    book: book,
                                    chapters: chapters,
                                    currentChapterIndex: currentChapterIndex,
                                    chapterBody: chapterBody,
                                    onUpdateProfile: onUpdateProfile,
                                    onJumpToChapter: onJumpToChapter,
                                    onAskAI: onAskAI,
                                    onRenameCharacter: onRenameCharacter,
                                    onMergeCharacter: onMergeCharacter,
                                    onDeleteCharacter: onDeleteCharacter
                                )
                                .environmentObject(container)
                            } label: {
                                relationCapsuleLabel(target: rel.targetName, relation: rel.label, isProfiled: true)
                            }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink {
                                PureReadUnprofiledCharacterView(
                                    name: rel.targetName,
                                    relationFrom: character.name,
                                    relationLabel: rel.label,
                                    book: book,
                                    chapters: chapters,
                                    currentChapterIndex: currentChapterIndex,
                                    chapterBody: chapterBody,
                                    onCreated: { created in onUpdateProfile(created) },
                                    onAskAI: { prompt in
                                        dismiss()
                                        onAskAI(prompt)
                                    }
                                )
                                .environmentObject(container)
                            } label: {
                                relationCapsuleLabel(target: rel.targetName, relation: rel.label, isProfiled: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func relationCapsuleLabel(target: String, relation: String, isProfiled: Bool) -> some View {
        HStack(spacing: 4) {
            Text("\(target) · \(relation)")
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Image(systemName: isProfiled ? "chevron.right" : "plus.circle")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(isProfiled ? ReadingTheme.accent : ReadingTheme.ink.opacity(0.82))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isProfiled ? ReadingTheme.accentSoft : ReadingTheme.surface, in: Capsule())
        .overlay {
            if !isProfiled {
                Capsule().strokeBorder(ReadingTheme.separator, lineWidth: 0.7)
            }
        }
    }

    private var appearancesAndMetaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    onJumpToChapter(character.firstSeenChapterIndex)
                } label: {
                    Label("首出：第 \(character.firstSeenChapterIndex + 1) 章", systemImage: "bookmark.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)

                if chapters.indices.contains(currentChapterIndex) {
                    Text("截至：\(chapters[currentChapterIndex].title)")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            let safeAppearances = character.appearanceChapterIndices.filter { $0 <= currentChapterIndex }
            if !safeAppearances.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(safeAppearances.prefix(12)), id: \.self) { idx in
                            Button {
                                onJumpToChapter(idx)
                            } label: {
                                Text(chapters.indices.contains(idx) ? chapters[idx].title : "第 \(idx + 1) 章")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(ReadingTheme.flatCard, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if safeAppearances.count > 12 {
                            Text("+\(safeAppearances.count - 12)")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(ReadingTheme.flatCard, in: Capsule())
                        }
                    }
                }
            }

            Button {
                Task { await runCharacterFTSSearch() }
            } label: {
                Label("检索「\(character.name)」全部已读出场章节", systemImage: "text.magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var ftsResultsCard: some View {
        if hasRunFTSSearch {
            VStack(alignment: .leading, spacing: 8) {
                Text("全文已读检索结果（\(ftsMatchedChapters.count) 章）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                if ftsMatchedChapters.isEmpty {
                    Text("在已读章节正文中暂未检索到更多提及。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                } else {
                    ForEach(ftsMatchedChapters) { ch in
                        Button {
                            onJumpToChapter(ch.index)
                        } label: {
                            HStack {
                                Text(ch.title)
                                    .font(.subheadline)
                                    .foregroundStyle(ReadingTheme.ink)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.tertiaryInk)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func enrichBioWithAI() async {
        isEnriching = true
        defer { isEnriching = false }
        let prompt = "请严格基于截至第 \(currentChapterIndex + 1) 章的已读正文，用 80~140 字精炼概括「\(character.name)」的身份背景、性格特点与关键经历（防剧透，纯中文小传，不要标题与项目符号）。"
        do {
            let urls = (try? await container.libraryStore.fts.searchChapterURLs(
                bookUrl: book.bookUrl,
                query: character.name,
                limit: 3,
                maxChapterIndex: currentChapterIndex,
                orderByRelevance: true
            )) ?? []
            var snippets: [String] = []
            for url in urls.prefix(3) {
                guard let ch = chapters.first(where: { $0.url == url }) else { continue }
                if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: ch.index) {
                    snippets.append("[\(ch.title)] \(String(body.prefix(450)))")
                }
            }
            var collected = ""
            let stream = try await container.aiService.streamRequest(
                bookTitle: book.name,
                chapterTitle: chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].title : book.name,
                chapterIndex: currentChapterIndex,
                chapterText: chapterBody,
                task: .characters,
                userQuestion: prompt,
                ragSnippets: snippets,
                webCitations: [],
                bookUrl: book.bookUrl
            )
            for try await chunk in stream {
                collected += chunk
            }
            let cleaned = PureReadAIStreamingFormatter.splitReasoning(collected)
                .content
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            character.summary = cleaned
            character.lastUpdatedChapterIndex = max(character.lastUpdatedChapterIndex, currentChapterIndex)
            onUpdateProfile(character)
            Toast.show("已更新「\(character.name)」小传")
        } catch {
            Toast.show("AI 补全失败：\(error.localizedDescription)", kind: .warning)
        }
    }

    private func runCharacterFTSSearch() async {
        let urls = (try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: book.bookUrl,
            query: character.name,
            limit: 30,
            maxChapterIndex: currentChapterIndex,
            orderByRelevance: false
        )) ?? []
        let urlSet = Set(urls)
        ftsMatchedChapters = chapters.filter { urlSet.contains($0.url) }
        hasRunFTSSearch = true
    }
}

// MARK: - 人物合并表单（PureReadCharacterMergeSheet）与重命名表单

private struct PureReadCharacterMergeSheet: View {
    @Environment(\.dismiss) private var dismiss

    let source: PureReadCharacterProfile
    let candidates: [PureReadCharacterProfile]
    let onMergeInto: (PureReadCharacterProfile) -> Void

    @State private var searchText: String = ""
    @State private var selectedTarget: PureReadCharacterProfile? = nil

    private var filteredCandidates: [PureReadCharacterProfile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return candidates }
        return candidates.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.aliases.contains(where: { $0.localizedCaseInsensitiveContains(q) })
                || $0.roleTitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("将「\(source.name)」合并到其他人物")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Text("「\(source.name)」将保留为目标人物的别名，出场章节、人物简介与全书关系边会自动归并，此操作不可撤销。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(ReadingTheme.flatCard)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    TextField("搜索目标人物", text: $searchText)
                        .font(.subheadline)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                List(filteredCandidates) { target in
                    Button {
                        selectedTarget = target
                    } label: {
                        HStack(spacing: 10) {
                            PureReadMonogramAvatar(name: target.name, size: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(target.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.ink)
                                let meta = [target.faction, target.roleTitle].filter { !$0.isEmpty }.joined(separator: " · ")
                                if !meta.isEmpty {
                                    Text(meta)
                                        .font(.caption2)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: selectedTarget?.id == target.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedTarget?.id == target.id ? ReadingTheme.accent : ReadingTheme.tertiaryInk)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle("合并人物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认合并") {
                        if let selectedTarget {
                            onMergeInto(selectedTarget)
                            dismiss()
                        }
                    }
                    .disabled(selectedTarget == nil)
                }
            }
        }
        .modifier(PureReadMediumLargeDetentModifier(iOS15Fraction: 0.65))
    }
}

private struct PureReadCharacterRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let currentName: String
    let onConfirm: (String) -> Void
    @State private var draftName: String

    init(currentName: String, onConfirm: @escaping (String) -> Void) {
        self.currentName = currentName
        self.onConfirm = onConfirm
        self._draftName = State(initialValue: currentName)
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section(footer: Text("旧名「\(currentName)」会自动保留为别名，并级联更新其他人物关系指向。")) {
                    TextField("输入新人物名", text: $draftName)
                }
            }
            .navigationTitle("重命名人物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleaned = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { return }
                        onConfirm(cleaned)
                        dismiss()
                    }
                    .disabled(
                        draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || draftName.trimmingCharacters(in: .whitespacesAndNewlines) == currentName
                    )
                }
            }
        }
        .modifier(PureReadMediumLargeDetentModifier(iOS15Fraction: 0.42))
    }
}

// MARK: - 世界观设定详情页与编辑器（PureReadLoreDetailView / PureReadLoreEditSheet）

private struct PureReadLoreDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var card: PureReadWorldLoreCard
    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let chapterBody: String
    let onUpsertLore: (PureReadWorldLoreCard) -> Void
    let onDeleteLore: (UUID) -> Void
    let onJumpToChapter: (Int) -> Void
    let onAskAI: (String) -> Void
    var onOpenFullWiki: (() -> Void)? = nil
    var isPeekRoot: Bool = false

    @State private var isEnriching: Bool = false
    @State private var showEditSheet: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var ftsMatchedChapters: [PureReadChapter] = []
    @State private var hasRunFTSSearch: Bool = false

    init(
        card: PureReadWorldLoreCard,
        book: PureReadBook,
        chapters: [PureReadChapter],
        currentChapterIndex: Int,
        chapterBody: String,
        onUpsertLore: @escaping (PureReadWorldLoreCard) -> Void,
        onDeleteLore: @escaping (UUID) -> Void,
        onJumpToChapter: @escaping (Int) -> Void,
        onAskAI: @escaping (String) -> Void,
        onOpenFullWiki: (() -> Void)? = nil,
        isPeekRoot: Bool = false
    ) {
        self._card = State(initialValue: card)
        self.book = book
        self.chapters = chapters
        self.currentChapterIndex = currentChapterIndex
        self.chapterBody = chapterBody
        self.onUpsertLore = onUpsertLore
        self.onDeleteLore = onDeleteLore
        self.onJumpToChapter = onJumpToChapter
        self.onAskAI = onAskAI
        self.onOpenFullWiki = onOpenFullWiki
        self.isPeekRoot = isPeekRoot
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow
                actionBar
                summaryCard
                appearancesCard
                if hasRunFTSSearch {
                    ftsResultsCard
                }
            }
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle(card.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 10) {
                    if isPeekRoot, let onOpenFullWiki {
                        Button("全部图鉴") {
                            dismiss()
                            onOpenFullWiki()
                        }
                        .font(.subheadline)
                    }
                    Menu {
                        Button { showEditSheet = true } label: {
                            Label("编辑设定", systemImage: "pencil")
                        }
                        Divider()
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除设定", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多设定操作")
                }
            }
        }
        .sheet(isPresented: $showEditSheet) {
            PureReadLoreEditSheet(existing: card, defaultChapterIndex: currentChapterIndex) { updated in
                card = updated
                onUpsertLore(updated)
            }
        }
        .alert("删除「\(card.name)」？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                onDeleteLore(card.id)
                dismiss()
            }
        } message: {
            Text("删除后该世界观设定词条将从本书图鉴中移除。")
        }
    }

    private var headerRow: some View {
        HStack(spacing: 13) {
            Image(systemName: card.category.systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(ReadingTheme.accent)
                .frame(width: 48, height: 48)
                .background(ReadingTheme.accentSoft, in: Circle())

            VStack(alignment: .leading, spacing: 5) {
                Text(card.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                HStack(spacing: 6) {
                    Text(card.category.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                    Text("提及 \(max(1, card.appearanceChapterIndices.count)) 章")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var actionBar: some View {
        let hasSummary = !card.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 8) {
            Button {
                Task { await enrichLoreWithAI() }
            } label: {
                HStack(spacing: 5) {
                    if isEnriching {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                    }
                    Text(isEnriching ? "整理中…" : (hasSummary ? "AI 更新" : "AI 补全"))
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(hasSummary ? ReadingTheme.accent : ReadingTheme.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(hasSummary ? ReadingTheme.accentSoft : ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isEnriching)

            Button {
                let prompt = "请结合截至第 \(currentChapterIndex + 1) 章的已读剧情，说明「\(card.name)」（\(card.category.rawValue)）在书中的含义、背景与目前起到的作用（严格防剧透）。"
                dismiss()
                onAskAI(prompt)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.caption.weight(.semibold))
                    Text("问 AI 这个设定")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(hasSummary ? ReadingTheme.onAccent : ReadingTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(hasSummary ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)

            Button { showEditSheet = true } label: {
                Text("编辑")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !card.aliases.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("别称")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text(card.aliases.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            if card.summary.isEmpty {
                Text("暂无设定说明，点击上方「AI 补全」或「编辑」即可补充。")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineSpacing(5)
            } else {
                Text(card.summary)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineSpacing(5)
                    .textSelection(.enabled)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var appearancesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    onJumpToChapter(card.firstSeenChapterIndex)
                } label: {
                    Label("首出：第 \(card.firstSeenChapterIndex + 1) 章", systemImage: "bookmark.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }

            let safeAppearances = card.appearanceChapterIndices.filter { $0 <= currentChapterIndex }
            if !safeAppearances.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(safeAppearances.prefix(12)), id: \.self) { idx in
                            Button {
                                onJumpToChapter(idx)
                            } label: {
                                Text(chapters.indices.contains(idx) ? chapters[idx].title : "第 \(idx + 1) 章")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(ReadingTheme.flatCard, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Button {
                Task { await runLoreFTSSearch() }
            } label: {
                Label("检索「\(card.name)」全部已读提及章节", systemImage: "text.magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var ftsResultsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("全文已读检索结果（\(ftsMatchedChapters.count) 章）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.secondaryInk)
            if ftsMatchedChapters.isEmpty {
                Text("在已读章节正文中暂未检索到更多提及。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(ftsMatchedChapters) { ch in
                    Button {
                        onJumpToChapter(ch.index)
                    } label: {
                        HStack {
                            Text(ch.title)
                                .font(.subheadline)
                                .foregroundStyle(ReadingTheme.ink)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func enrichLoreWithAI() async {
        isEnriching = true
        defer { isEnriching = false }
        do {
            let urls = (try? await container.libraryStore.fts.searchChapterURLs(
                bookUrl: book.bookUrl,
                query: card.name,
                limit: 4,
                maxChapterIndex: currentChapterIndex,
                orderByRelevance: true
            )) ?? []
            var excerpts: [String] = []
            for url in urls.prefix(3) {
                guard let ch = chapters.first(where: { $0.url == url }) else { continue }
                if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: ch.index) {
                    excerpts.append("[\(ch.title)] \(String(body.prefix(500)))")
                }
            }
            if !chapterBody.isEmpty && chapterBody.contains(card.name) {
                excerpts.append("[当前章节] \(String(chapterBody.prefix(600)))")
            }

            let enriched = try await container.aiService.enrichLoreCard(
                book: book,
                loreName: card.name,
                category: card.category,
                excerpts: excerpts,
                chapterIndex: currentChapterIndex
            )
            var merged = card
            merged.category = enriched.category
            merged.aliases = Array(Set(card.aliases + enriched.aliases).filter { $0 != card.name }).sorted()
            if !enriched.summary.isEmpty {
                merged.summary = enriched.summary
            }
            merged.appearanceChapterIndices = Array(Set(card.appearanceChapterIndices + [currentChapterIndex])).sorted()
            merged.lastUpdatedChapterIndex = max(card.lastUpdatedChapterIndex, currentChapterIndex)

            card = merged
            onUpsertLore(merged)
            Toast.show("已更新「\(card.name)」设定说明")
        } catch {
            Toast.show("AI 补全失败：\(error.localizedDescription)", kind: .warning)
        }
    }

    private func runLoreFTSSearch() async {
        let urls = (try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: book.bookUrl,
            query: card.name,
            limit: 30,
            maxChapterIndex: currentChapterIndex,
            orderByRelevance: false
        )) ?? []
        let urlSet = Set(urls)
        ftsMatchedChapters = chapters.filter { urlSet.contains($0.url) }
        hasRunFTSSearch = true
    }
}

private struct PureReadLoreEditSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existing: PureReadWorldLoreCard?
    let defaultChapterIndex: Int
    let onSave: (PureReadWorldLoreCard) -> Void

    @State private var name: String
    @State private var category: PureReadWorldLoreCategory
    @State private var aliasesText: String
    @State private var summary: String

    init(existing: PureReadWorldLoreCard?, defaultChapterIndex: Int, onSave: @escaping (PureReadWorldLoreCard) -> Void) {
        self.existing = existing
        self.defaultChapterIndex = defaultChapterIndex
        self.onSave = onSave
        self._name = State(initialValue: existing?.name ?? "")
        self._category = State(initialValue: existing?.category ?? .concept)
        self._aliasesText = State(initialValue: existing?.aliases.joined(separator: "、") ?? "")
        self._summary = State(initialValue: existing?.summary ?? "")
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("词条信息") {
                    TextField("设定名称（例如：青云宗、元婴境）", text: $name)
                    Picker("分类", selection: $category) {
                        ForEach(PureReadWorldLoreCategory.allCases) { cat in
                            Label(cat.rawValue, systemImage: cat.systemImage).tag(cat)
                        }
                    }
                    TextField("别称（顿号或逗号分隔）", text: $aliasesText)
                }
                Section("设定释义（防剧透）") {
                    TextEditor(text: $summary)
                        .frame(minHeight: 140)
                }
            }
            .navigationTitle(existing == nil ? "新建设定词条" : "编辑「\(existing?.name ?? "")」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanName.isEmpty else { return }
                        let parsedAliases = aliasesText
                            .components(separatedBy: CharacterSet(charactersIn: "、,， "))
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty && $0 != cleanName }
                        let updated = PureReadWorldLoreCard(
                            id: existing?.id ?? UUID(),
                            name: cleanName,
                            aliases: parsedAliases,
                            category: category,
                            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                            firstSeenChapterIndex: existing?.firstSeenChapterIndex ?? defaultChapterIndex,
                            lastUpdatedChapterIndex: max(existing?.lastUpdatedChapterIndex ?? defaultChapterIndex, defaultChapterIndex),
                            appearanceChapterIndices: existing?.appearanceChapterIndices.isEmpty == false
                                ? (existing?.appearanceChapterIndices ?? [defaultChapterIndex])
                                : [defaultChapterIndex]
                        )
                        onSave(updated)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .modifier(PureReadMediumLargeDetentModifier(iOS15Fraction: 0.65))
    }
}

// MARK: - 未建档关联人物原地建卡页与人物卡编辑表单

private struct PureReadUnprofiledCharacterView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let name: String
    let relationFrom: String
    let relationLabel: String
    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let chapterBody: String
    let onCreated: (PureReadCharacterProfile) -> Void
    let onAskAI: (String) -> Void

    @State private var isGenerating = false
    @State private var generatedProfile: PureReadCharacterProfile? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                PureReadMonogramAvatar(name: name, size: 54)
                    .padding(.top, 20)
                VStack(spacing: 6) {
                    Text(name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Text("与「\(relationFrom)」的关系：\(relationLabel)")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("尚未建立独立档案")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                }

                if let created = generatedProfile {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("已生成档案")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                        Text(created.summary)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                            .lineSpacing(5)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    VStack(spacing: 10) {
                        Button {
                            Task { await generateNow() }
                        } label: {
                            HStack(spacing: 6) {
                                if isGenerating {
                                    ProgressView().tint(ReadingTheme.onAccent)
                                } else {
                                    Image(systemName: "sparkles")
                                }
                                Text(isGenerating ? "正在生成档案…" : "AI 立即生成此人档案")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(ReadingTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isGenerating)

                        HStack(spacing: 10) {
                            Button {
                                let blank = PureReadCharacterProfile(
                                    name: name,
                                    roleTitle: relationLabel,
                                    summary: "与\(relationFrom)关系为「\(relationLabel)」。",
                                    firstSeenChapterIndex: currentChapterIndex,
                                    appearanceChapterIndices: [currentChapterIndex],
                                    relations: [PureReadCharacterRelation(targetName: relationFrom, label: relationLabel)]
                                )
                                generatedProfile = blank
                                onCreated(blank)
                                Toast.show("已创建「\(name)」人物卡")
                            } label: {
                                Text("手动建卡")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                onAskAI("请结合截至第 \(currentChapterIndex + 1) 章的已读内容，介绍「\(name)」以及 TA 与「\(relationFrom)」（\(relationLabel)）的关系（防剧透）。")
                            } label: {
                                Text("直接问 AI")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func generateNow() async {
        isGenerating = true
        defer { isGenerating = false }
        let prompt = "请严格基于截至第 \(currentChapterIndex + 1) 章的已读正文，用 80~120 字生成人物「\(name)」（与\(relationFrom)关系为\(relationLabel)）的防剧透人物小传（纯中文一段，不要标题）。"
        do {
            let urls = (try? await container.libraryStore.fts.searchChapterURLs(
                bookUrl: book.bookUrl,
                query: name,
                limit: 3,
                maxChapterIndex: currentChapterIndex,
                orderByRelevance: true
            )) ?? []
            var snippets: [String] = []
            for url in urls.prefix(3) {
                guard let ch = chapters.first(where: { $0.url == url }) else { continue }
                if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: ch.index) {
                    snippets.append("[\(ch.title)] \(String(body.prefix(450)))")
                }
            }
            var text = ""
            let stream = try await container.aiService.streamRequest(
                bookTitle: book.name,
                chapterTitle: chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].title : book.name,
                chapterIndex: currentChapterIndex,
                chapterText: chapterBody,
                task: .characters,
                userQuestion: prompt,
                ragSnippets: snippets,
                webCitations: [],
                bookUrl: book.bookUrl
            )
            for try await chunk in stream { text += chunk }
            let cleanSummary = PureReadAIStreamingFormatter.splitReasoning(text)
                .content
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = PureReadCharacterProfile(
                name: name,
                roleTitle: relationLabel,
                summary: cleanSummary,
                firstSeenChapterIndex: currentChapterIndex,
                appearanceChapterIndices: [currentChapterIndex],
                relations: [PureReadCharacterRelation(targetName: relationFrom, label: relationLabel)]
            )
            generatedProfile = profile
            onCreated(profile)
            Toast.show("已为「\(name)」建立档案")
        } catch {
            Toast.show("生成失败：\(error.localizedDescription)", kind: .warning)
        }
    }
}

private struct PureReadCharacterEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var roleTitle: String
    @State private var faction: String
    @State private var aliasesText: String
    @State private var summary: String
    let original: PureReadCharacterProfile
    let onSave: (PureReadCharacterProfile) -> Void

    init(profile: PureReadCharacterProfile, onSave: @escaping (PureReadCharacterProfile) -> Void) {
        self.original = profile
        self._roleTitle = State(initialValue: profile.roleTitle)
        self._faction = State(initialValue: profile.faction)
        self._aliasesText = State(initialValue: profile.aliases.joined(separator: "、"))
        self._summary = State(initialValue: profile.summary)
        self.onSave = onSave
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("基本属性") {
                    TextField("定位 / 身份", text: $roleTitle)
                    TextField("阵营 / 所属势力", text: $faction)
                    TextField("别名（顿号或逗号分隔）", text: $aliasesText)
                }
                Section("人物小传") {
                    TextEditor(text: $summary)
                        .frame(minHeight: 140)
                }
            }
            .navigationTitle("编辑「\(original.name)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var updated = original
                        updated.roleTitle = roleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.faction = faction.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.aliases = aliasesText
                            .components(separatedBy: CharacterSet(charactersIn: "、,， "))
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        updated.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(updated)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - 独立实体快查半屏弹窗（正文虚线人名/设定词条点击直达）

struct PureReadEntityPeekSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let entityID: String
    var onJumpToChapter: ((Int) -> Void)? = nil
    var onAskAI: ((String) -> Void)? = nil
    var onOpenFullWiki: (() -> Void)? = nil

    @State private var wiki: PureReadBookWiki = PureReadBookWiki(bookUrl: "")
    @State private var chapterBody: String = ""
    @State private var isLoaded: Bool = false

    private var isLoreLookup: Bool {
        entityID.hasPrefix(PureReadEntityMentionMatcher.loreIDPrefix)
    }

    private var rawIdentifier: String {
        if isLoreLookup {
            return String(entityID.dropFirst(PureReadEntityMentionMatcher.loreIDPrefix.count))
        }
        return entityID
    }

    private var visibleCharacters: [PureReadCharacterProfile] {
        wiki.visibleCharacters(maxChapterIndex: currentChapterIndex)
    }

    private var visibleLore: [PureReadWorldLoreCard] {
        wiki.visibleLore(maxChapterIndex: currentChapterIndex)
    }

    private var matchedCharacter: PureReadCharacterProfile? {
        guard !isLoreLookup else { return nil }
        return visibleCharacters.first {
            $0.id.uuidString.caseInsensitiveCompare(rawIdentifier) == .orderedSame
                || $0.name == rawIdentifier
                || $0.aliases.contains(rawIdentifier)
        }
    }

    private var matchedLore: PureReadWorldLoreCard? {
        let lookupKey = rawIdentifier
        return visibleLore.first {
            $0.id.uuidString.caseInsensitiveCompare(lookupKey) == .orderedSame
                || $0.name == lookupKey
                || $0.aliases.contains(lookupKey)
        }
    }

    var body: some View {
        ReadingNavigationStack {
            Group {
                if !isLoaded {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载图鉴卡片…")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ReadingTheme.canvas.ignoresSafeArea())
                } else if let character = matchedCharacter {
                    AnyView(
                        PureReadCharacterDetailView(
                            character: character,
                            allCharacters: visibleCharacters,
                            book: book,
                            chapters: chapters,
                            currentChapterIndex: currentChapterIndex,
                            chapterBody: chapterBody,
                            onUpdateProfile: { updated in
                                Task { await persistUpdatedCharacter(updated) }
                            },
                            onJumpToChapter: { idx in
                                dismiss()
                                onJumpToChapter?(idx)
                            },
                            onAskAI: { prompt in
                                dismiss()
                                onAskAI?(prompt)
                            },
                            onRenameCharacter: { id, newName in
                                Task { await persistRenamedCharacter(id: id, newName: newName) }
                            },
                            onMergeCharacter: { sourceID, targetID in
                                Task { await persistMergedCharacter(sourceID: sourceID, targetID: targetID) }
                            },
                            onDeleteCharacter: { id in
                                Task { await persistDeletedCharacter(id: id) }
                            },
                            onOpenFullWiki: onOpenFullWiki,
                            isPeekRoot: true
                        )
                        .id(character.id)
                    )
                } else if let lore = matchedLore {
                    AnyView(
                        PureReadLoreDetailView(
                            card: lore,
                            book: book,
                            chapters: chapters,
                            currentChapterIndex: currentChapterIndex,
                            chapterBody: chapterBody,
                            onUpsertLore: { updated in
                                Task { await persistUpsertedLore(updated) }
                            },
                            onDeleteLore: { id in
                                Task { await persistDeletedLore(id: id) }
                            },
                            onJumpToChapter: { idx in
                                dismiss()
                                onJumpToChapter?(idx)
                            },
                            onAskAI: { prompt in
                                dismiss()
                                onAskAI?(prompt)
                            },
                            onOpenFullWiki: onOpenFullWiki,
                            isPeekRoot: true
                        )
                        .id(lore.id)
                    )
                } else {
                    AnyView(missingEntityView)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                wiki = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                chapterBody = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: currentChapterIndex) ?? ""
                isLoaded = true
            }
            .onChange(of: container.aiWikiRevision) { _ in
                Task {
                    wiki = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                }
            }
        }
        .modifier(PureReadMediumLargeDetentModifier(iOS15Fraction: 0.58))
    }

    private var missingEntityView: some View {
        VStack(spacing: 14) {
            Image(systemName: isLoreLookup ? "book.closed" : "person.crop.circle.badge.questionmark")
                .font(.largeTitle)
                .foregroundStyle(ReadingTheme.tertiaryInk)
            Text("当前进度下暂无该词条卡片")
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink)
            Text("该档案可能已被删除，或为避免剧透仅在后续章节可见。")
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                if let onAskAI {
                    Button {
                        dismiss()
                        onAskAI("请结合截至第 \(currentChapterIndex + 1) 章的已读正文，简要介绍「\(rawIdentifier)」（严格防剧透）。")
                    } label: {
                        Label("问 AI", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                    }
                    .readingProminentButtonStyle()
                }
                if let onOpenFullWiki {
                    Button("全部图鉴") {
                        dismiss()
                        onOpenFullWiki()
                    }
                    .font(.subheadline.weight(.medium))
                    .readingSecondaryButtonStyle()
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle(isLoreLookup ? "世界观设定" : "人物档案")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func persistUpdatedCharacter(_ updated: PureReadCharacterProfile) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        if let idx = latest.characters.firstIndex(where: { $0.id == updated.id }) {
            latest.characters[idx] = updated
        } else if let idx = latest.characters.firstIndex(where: { $0.name == updated.name }) {
            latest.characters[idx] = updated
        } else {
            latest.characters.append(updated)
        }
        latest.updatedAt = Date()
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
        }
    }

    private func persistRenamedCharacter(id: UUID, newName: String) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        guard latest.renameCharacter(id: id, newName: newName) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已重命名为「\(newName)」")
        }
    }

    private func persistMergedCharacter(sourceID: UUID, targetID: UUID) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        let sourceName = latest.characters.first(where: { $0.id == sourceID })?.name ?? ""
        let targetName = latest.characters.first(where: { $0.id == targetID })?.name ?? ""
        guard latest.mergeCharacter(sourceID: sourceID, into: targetID) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已将「\(sourceName)」合并至「\(targetName)」")
        }
    }

    private func persistDeletedCharacter(id: UUID) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        guard latest.deleteCharacter(id: id) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已删除人物档案")
        }
    }

    private func persistUpsertedLore(_ card: PureReadWorldLoreCard) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        latest.upsertLore(card)
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
        }
    }

    private func persistDeletedLore(id: UUID) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        guard latest.deleteLore(id: id) else { return }
        await container.aiService.saveWiki(latest)
        await MainActor.run {
            wiki = latest
            container.aiWikiRevision &+= 1
            Toast.show("已删除世界观设定")
        }
    }
}
