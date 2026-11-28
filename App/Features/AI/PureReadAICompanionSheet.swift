import PureReadAI
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

private enum AICompanionSection: String, CaseIterable, Identifiable {
    case chat = "对话"
    case characters = "人物"
    case wholeBook = "全书"
    var id: String { rawValue }
}

/// AI 3.5 伴读工作台（克制分层设计，避免信息堆叠）：
/// - 对话：真 SSE 流式输出 + 本地 FTS5 防剧透记忆 + 可选「🌐 联网考据」开关；
/// - 人物：清爽两列人物卡网格，支持「关联人物跳转 / 出场章节回跳阅读器 / 防剧透前文检索 / 一键追问 AI」四维联动；
/// - 全书：真正后台运行的断点续跑分析（关窗/继续看书不中断、不卡顿）。
struct PureReadAICompanionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapters: [PureReadChapter]
    let chapterTitle: String
    let chapterIndex: Int
    let chapterBody: String
    let initialExcerpt: String?
    let onJumpToChapter: (Int) -> Void

    @State private var activeSection: AICompanionSection = .chat
    @State private var inputText: String = ""
    @State private var messages: [PureReadAIMessage] = []
    @State private var enableLocalRAG: Bool = true
    @State private var enableWebSearch: Bool = false
    @State private var isStreaming: Bool = false
    @State private var streamTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil

    @State private var wiki: PureReadBookWiki = PureReadBookWiki(bookUrl: "")
    @State private var selectedCharacter: PureReadCharacterProfile? = nil
    @State private var showAISettings: Bool = false
    @State private var allowSpoilerWholeBook: Bool = false

    private var jobSnapshot: PureReadAIAnalysisJobSnapshot? {
        container.aiJobSnapshots[book.bookUrl]
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                Picker("模式", selection: $activeSection) {
                    ForEach(AICompanionSection.allCases) { sec in
                        Text(sec.rawValue).tag(sec)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                switch activeSection {
                case .chat:
                    chatView
                case .characters:
                    charactersView
                case .wholeBook:
                    wholeBookBackgroundView
                }
            }
            .navigationTitle("AI 伴读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showAISettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("收起") { dismiss() }
                }
            }
            .task {
                wiki = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                if let initialExcerpt, !initialExcerpt.isEmpty {
                    inputText = "请结合前文解析：「\(initialExcerpt)」"
                }
            }
            .onChange(of: container.aiWikiRevision) { _ in
                Task {
                    wiki = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                }
            }
            .onDisappear {
                streamTask?.cancel()
            }
            .sheet(item: $selectedCharacter) { profile in
                PureReadCharacterDetailSheet(
                    character: profile,
                    allCharacters: wiki.characters,
                    book: book,
                    chapters: chapters,
                    currentChapterIndex: chapterIndex,
                    onSelectCharacter: { nextProfile in
                        selectedCharacter = nextProfile
                    },
                    onJumpToChapter: { idx in
                        selectedCharacter = nil
                        dismiss()
                        onJumpToChapter(idx)
                    },
                    onAskAI: { prompt in
                        selectedCharacter = nil
                        activeSection = .chat
                        inputText = prompt
                        sendChatMessage(task: .qa)
                    }
                )
                .environmentObject(container)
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
            }
        }
    }

    // MARK: - Tab 1: 极简流式对话（内置本地 FTS5 RAG + 可选联网考据）

    private var chatView: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if messages.isEmpty {
                        VStack(spacing: 14) {
                            Text("防剧透锁定至第 \(chapterIndex + 1) 章")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                quickPromptChip("本章精要") { sendPreset(.summary, label: "提炼本章精要") }
                                quickPromptChip("出场人物") { sendPreset(.characters, label: "梳理本章人物与关系") }
                                quickPromptChip("伏笔点评") { sendPreset(.qa, label: "点评本章伏笔与转折") }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    }

                    ForEach(messages) { msg in
                        messageBubble(msg)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
            }

            Divider()

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    modeTogglePill(
                        title: "前文记忆",
                        icon: "text.magnifyingglass",
                        active: enableLocalRAG
                    ) { enableLocalRAG.toggle() }

                    modeTogglePill(
                        title: "联网考据",
                        icon: "globe",
                        active: enableWebSearch
                    ) { enableWebSearch.toggle() }

                    Spacer()

                    if isStreaming {
                        Button("停止") {
                            streamTask?.cancel()
                            isStreaming = false
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    }
                }

                HStack(spacing: 8) {
                    TextField(enableWebSearch ? "提问或查真实历史考据…" : "围绕已读章节自由提问…", text: $inputText)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        sendChatMessage(task: .qa)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(ReadingTheme.accent)
                    }
                    .disabled(isStreaming || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
    }

    private func quickPromptChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(ReadingTheme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6) }
            .buttonStyle(.plain)
    }

    private func modeTogglePill(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(active ? ReadingTheme.accent.opacity(0.16) : Color.secondary.opacity(0.12), in: Capsule())
                .foregroundStyle(active ? ReadingTheme.accent : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func messageBubble(_ msg: PureReadAIMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(msg.role == "user" ? "你" : "纯阅 AI")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(msg.role == "user" ? Color.secondary : ReadingTheme.accent)
                Spacer()
                if msg.role == "assistant" && !msg.content.isEmpty {
                    Button {
                        UIPasteboard.general.string = msg.content
                        Toast.show("已复制回复")
                    } label: {
                        Image(systemName: "doc.on.doc").font(.caption2)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(msg.content.isEmpty ? "…" : msg.content)
                .font(.subheadline)
                .lineSpacing(5)
                .textSelection(.enabled)

            if !msg.citations.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(msg.citations) { cite in
                            if let url = URL(string: cite.url) {
                                Link(destination: url) {
                                    Label(cite.title, systemImage: "globe")
                                        .font(.caption2)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(ReadingTheme.accent.opacity(0.12), in: Capsule())
                                        .foregroundStyle(ReadingTheme.accent)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            msg.role == "user" ? Color.secondary.opacity(0.09) : ReadingTheme.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    // MARK: - Tab 2: 清爽两列人物卡片网格（点击进入四维联动详情）

    private var charactersView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if wiki.characters.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.2.crop.square.stack")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("尚未生成本书人物卡片")
                            .font(.headline)
                        Text("启动后台分析后，系统会边读边提取人物关系与出场章节，支持点击人物联动跳转原文与关联角色。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("在后台分析已读章节") {
                            activeSection = .wholeBook
                            startBackgroundAnalysis(includeUnread: false)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ReadingTheme.accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(32)
                } else {
                    let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(wiki.characters) { profile in
                            Button {
                                selectedCharacter = profile
                            } label: {
                                characterCompactCard(profile)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding()
        }
    }

    private func characterCompactCard(_ profile: PureReadCharacterProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ReadingTheme.accent.opacity(0.16))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Text(String(profile.name.prefix(1)))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(ReadingTheme.accent)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if !profile.roleTitle.isEmpty {
                        Text(profile.roleTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack {
                Text("出场 \(max(1, profile.appearanceChapterIndices.count)) 章")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if !profile.relations.isEmpty {
                    Text("\(profile.relations.count) 关系")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.accent)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        }
    }

    // MARK: - Tab 3: 后台断点全书分析（不阻塞阅读、关窗继续跑）

    private var wholeBookBackgroundView: some View {
        List {
            Section {
                if let snap = jobSnapshot, snap.state != .idle {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(jobStateLabel(snap.state))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(snap.completedChapters) / \(snap.totalTargetChapters) 章")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: snap.progress)
                            .tint(ReadingTheme.accent)
                        Text(snap.currentBatchTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let err = snap.lastError {
                            Text(err).font(.caption).foregroundStyle(.red)
                        }
                        HStack(spacing: 12) {
                            if snap.state == .running {
                                Button("暂停") {
                                    Task { await container.aiJobManager.pause(bookUrl: book.bookUrl) }
                                }
                                .buttonStyle(.bordered)
                            } else if snap.state == .paused || snap.state == .failed {
                                Button("断点继续") {
                                    startBackgroundAnalysis(includeUnread: allowSpoilerWholeBook)
                                }
                                .readingProminentButtonStyle()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Toggle("包含未读章节（可能剧透）", isOn: $allowSpoilerWholeBook)
                    .tint(ReadingTheme.toggleTint)

                Button {
                    startBackgroundAnalysis(includeUnread: allowSpoilerWholeBook)
                } label: {
                    HStack {
                        Label(
                            allowSpoilerWholeBook
                                ? "后台分析全书（共 \(chapters.count) 章）"
                                : "后台分析已读进度（第 1 ~ \(chapterIndex + 1) 章，防剧透）",
                            systemImage: "cpu"
                        )
                        .font(.subheadline.weight(.medium))
                        Spacer()
                        Image(systemName: "play.circle.fill")
                            .foregroundStyle(ReadingTheme.accent)
                    }
                }
                .foregroundStyle(ReadingTheme.ink)
            } header: {
                Text("后台增量分析任务")
            } footer: {
                Text("分析完全在后台线程分批运行并实时保存断点，你可以随时关闭此窗口继续看书，绝不卡死界面。")
            }

            if !wiki.digests.isEmpty {
                Section("已生成章节精要（点击跳转原文）") {
                    ForEach(wiki.digests) { digest in
                        Button {
                            dismiss()
                            onJumpToChapter(digest.chapterIndex)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(digest.chapterTitle)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(digest.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func sendPreset(_ task: PureReadAITaskKind, label: String) {
        inputText = label
        sendChatMessage(task: task)
    }

    private func sendChatMessage(task: PureReadAITaskKind) {
        let q = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        streamTask?.cancel()
        errorMessage = nil
        inputText = ""
        isStreaming = true

        messages.append(PureReadAIMessage(role: "user", content: q))
        let assistantID = UUID()
        messages.append(PureReadAIMessage(id: assistantID, role: "assistant", content: ""))

        streamTask = Task {
            do {
                // 1. 本地 FTS5 防剧透前文记忆召回
                var ragSnippets: [String] = []
                if enableLocalRAG {
                    ragSnippets = await fetchLocalRAGSnippets(query: q)
                }
                // 2. 可选现实世界百科联网考据
                var webCitations: [PureReadWebCitation] = []
                if enableWebSearch {
                    webCitations = await container.webSearchService.searchEncyclopedia(query: q, limit: 3)
                    await MainActor.run {
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantID }) {
                            self.messages[idx].citations = webCitations
                        }
                    }
                }
                // 3. 真 SSE 流式输出
                let stream = try await container.aiService.streamRequest(
                    bookTitle: book.name,
                    chapterTitle: chapterTitle,
                    chapterIndex: chapterIndex,
                    chapterText: chapterBody,
                    task: task,
                    userQuestion: q,
                    ragSnippets: ragSnippets,
                    webCitations: webCitations
                )
                for try await chunk in stream {
                    await MainActor.run {
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantID }) {
                            self.messages[idx].content += chunk
                        }
                    }
                }
                await MainActor.run { self.isStreaming = false }
            } catch is CancellationError {
                await MainActor.run { self.isStreaming = false }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isStreaming = false
                }
            }
        }
    }

    private func fetchLocalRAGSnippets(query: String) async -> [String] {
        guard let urls = try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: book.bookUrl,
            query: query,
            limit: 4,
            maxChapterIndex: chapterIndex,
            orderByRelevance: true
        ), !urls.isEmpty else { return [] }

        var snippets: [String] = []
        for url in urls.prefix(3) {
            guard let ch = chapters.first(where: { $0.url == url }) else { continue }
            if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: ch.index) {
                snippets.append("[\(ch.title)] \(String(body.prefix(450)))")
            }
        }
        return snippets
    }

    private func startBackgroundAnalysis(includeUnread: Bool) {
        let validChapters = chapters.filter { !$0.isVolume }
        let targetIndices: [Int]
        if includeUnread {
            targetIndices = validChapters.map(\.index)
        } else {
            targetIndices = validChapters.filter { $0.index <= chapterIndex }.map(\.index)
        }
        Task {
            await container.startBackgroundBookAnalysis(
                book: book,
                chapters: chapters,
                targetIndices: targetIndices
            )
            Toast.show("已启动后台分析，可关闭窗口继续阅读")
        }
    }

    private func jobStateLabel(_ state: PureReadAIJobState) -> String {
        switch state {
        case .idle: return "未开始"
        case .running: return "后台分析中"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "遇到错误（已保留断点）"
        }
    }
}

/// 人物卡片四维深度联动详情弹窗：
/// 1. 点击关联人物标签 -> 切换到该人物档案卡；
/// 2. 点击出场章节胶囊 -> 跳转阅读器到对应原文；
/// 3. 一键 FTS5 防剧透前文检索 -> 列出所有已读出场章节；
/// 4. 一键「深挖此人」 -> 带上下文进入流式对话。
struct PureReadCharacterDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let character: PureReadCharacterProfile
    let allCharacters: [PureReadCharacterProfile]
    let book: PureReadBook
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let onSelectCharacter: (PureReadCharacterProfile) -> Void
    let onJumpToChapter: (Int) -> Void
    let onAskAI: (String) -> Void

    @State private var ftsMatchedChapters: [PureReadChapter] = []
    @State private var isSearchingFTS = false

    var body: some View {
        ReadingNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 极简人物头卡
                    HStack(spacing: 14) {
                        Circle()
                            .fill(ReadingTheme.accent.opacity(0.16))
                            .frame(width: 52, height: 52)
                            .overlay {
                                Text(String(character.name.prefix(1)))
                                    .font(.title2.weight(.bold))
                                    .foregroundStyle(ReadingTheme.accent)
                            }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(character.name).font(.title3.weight(.bold))
                            let meta = [character.roleTitle, character.faction].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !meta.isEmpty {
                                Text(meta).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }

                    if !character.summary.isEmpty {
                        Text(character.summary)
                            .font(.subheadline)
                            .lineSpacing(5)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    }

                    // 联动 1：人物关系跳转
                    if !character.relations.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("人物关系（点击切换）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(character.relations) { rel in
                                        Button {
                                            if let target = allCharacters.first(where: { $0.name == rel.targetName }) {
                                                onSelectCharacter(target)
                                            } else {
                                                onAskAI("请结合前文介绍一下「\(rel.targetName)」与「\(character.name)」之间的\(rel.label)关系。")
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(rel.label).font(.caption2).foregroundStyle(.secondary)
                                                Text(rel.targetName).font(.caption.weight(.semibold)).foregroundStyle(ReadingTheme.accent)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(ReadingTheme.accent.opacity(0.12), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // 联动 2：出场章节直接回跳阅读器
                    if !character.appearanceChapterIndices.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("出场章节（点击跳转原文）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(character.appearanceChapterIndices.prefix(15), id: \.self) { idx in
                                        Button {
                                            onJumpToChapter(idx)
                                        } label: {
                                            Text("第 \(idx + 1) 章")
                                                .font(.caption.weight(.medium))
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(ReadingTheme.surface, in: Capsule())
                                                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6) }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // 联动 3 & 4：防剧透前文检索 + 一键问 AI
                    HStack(spacing: 10) {
                        Button {
                            Task { await runCharacterFTSSearch() }
                        } label: {
                            Label(isSearchingFTS ? "检索中…" : "检索前文出场", systemImage: "text.magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            onAskAI("请结合前文梳理「\(character.name)」的性格特点、关键行动与当前处境（不剧透）。")
                        } label: {
                            Label("问 AI 深挖", systemImage: "sparkles")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ReadingTheme.accent)
                    }

                    if !ftsMatchedChapters.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("前文检索命中（锁定至第 \(currentChapterIndex + 1) 章）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(ftsMatchedChapters.prefix(10)) { ch in
                                Button {
                                    onJumpToChapter(ch.index)
                                } label: {
                                    HStack {
                                        Text(ch.title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                                        Spacer()
                                        Image(systemName: "arrow.right.circle").font(.caption).foregroundStyle(ReadingTheme.accent)
                                    }
                                    .padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("人物卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.65)
    }

    private func runCharacterFTSSearch() async {
        isSearchingFTS = true
        defer { isSearchingFTS = false }
        if let urls = try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: book.bookUrl,
            query: character.name,
            limit: 20,
            maxChapterIndex: currentChapterIndex,
            orderByRelevance: false
        ) {
            let set = Set(urls)
            ftsMatchedChapters = chapters.filter { set.contains($0.url) }
            if ftsMatchedChapters.isEmpty {
                Toast.show("已读索引中暂未找到该人物记录", kind: .information)
            }
        }
    }
}
