import PureReadAI
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

private enum AICompanionSection: String, CaseIterable, Identifiable {
    case recap = "前情提要"
    case characters = "人物小传"
    case qa = "AI 问书"
    var id: String { rawValue }
}

private enum AIRecapScope: String, CaseIterable, Identifiable {
    case recent3 = "近 3 章"
    case recent5 = "近 5 章"
    case recent10 = "近 10 章"
    var id: String { rawValue }
    var chapterCount: Int {
        switch self {
        case .recent3: return 3
        case .recent5: return 5
        case .recent10: return 10
        }
    }
}

private enum AICharacterWindow: String, CaseIterable, Identifiable {
    case recent3 = "近 3 章"
    case recent5 = "近 5 章"
    case recent10 = "近 10 章"
    case allRead = "全部已读"
    var id: String { rawValue }
}

/// 面向读者的 AI 伴读工作台：
/// - 前情提要：防剧透回顾（近 3/5/10 章）+ 后台断点增量全书分析；
/// - 人物小传：防剧透出场档案、本章出场快选、搜索与四维联动详情；
/// - AI 问书：真 SSE 流式问答 + 本地 FTS5 前文记忆 + 可选「🌐 联网考据」。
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

    @State private var activeSection: AICompanionSection = .recap
    @State private var recapScope: AIRecapScope = .recent3
    @State private var recapText: String = ""
    @State private var isGeneratingRecap: Bool = false
    @State private var recapTask: Task<Void, Never>? = nil

    @State private var characterWindow: AICharacterWindow = .recent5
    @State private var characterSearch: String = ""
    @State private var allowSpoilerWholeBook: Bool = false
    @State private var showBackgroundAnalysisSection: Bool = false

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

    private var jobSnapshot: PureReadAIAnalysisJobSnapshot? {
        container.aiJobSnapshots[book.bookUrl]
    }

    private var filteredCharacters: [PureReadCharacterProfile] {
        let q = characterSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return wiki.characters }
        return wiki.characters.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.roleTitle.localizedCaseInsensitiveContains(q)
                || $0.summary.localizedCaseInsensitiveContains(q)
        }
    }

    private var currentChapterCharacters: [PureReadCharacterProfile] {
        wiki.characters.filter { $0.appearanceChapterIndices.contains(chapterIndex) }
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
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)

                switch activeSection {
                case .recap:
                    recapView
                case .characters:
                    charactersView
                case .qa:
                    chatView
                }
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle(activeSection.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAISettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("AI 配置")
                }
            }
            .task {
                wiki = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                if let initialExcerpt, !initialExcerpt.isEmpty {
                    activeSection = .qa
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
                recapTask?.cancel()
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
                        activeSection = .qa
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

    // MARK: - 公共组件：柔和天蓝防剧透盾牌横幅

    private var antiSpoilerBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("防剧透模式 · 仅基于已读正文")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Text("截至：第 \(chapterIndex + 1) 章 · \(chapterTitle)")
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            Color.blue.opacity(0.11),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.22), lineWidth: 0.6)
        }
    }

    // MARK: - Tab 1: 前情提要（+ 后台断点增量分析）

    private var recapView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                antiSpoilerBanner

                // 回顾范围选择
                VStack(alignment: .leading, spacing: 10) {
                    Text("回顾范围")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    HStack(spacing: 8) {
                        ForEach(AIRecapScope.allCases) { scope in
                            let selected = recapScope == scope
                            Button {
                                recapScope = scope
                            } label: {
                                Text(scope.rawValue)
                                    .font(.subheadline.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(
                                        selected ? ReadingTheme.accentFill : ReadingTheme.flatCard,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button {
                        generateRecap()
                    } label: {
                        HStack(spacing: 6) {
                            if isGeneratingRecap {
                                ProgressView()
                                    .tint(ReadingTheme.onAccent)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(isGeneratingRecap ? "正在梳理前情提要…" : "生成前情提要")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(ReadingTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isGeneratingRecap)
                }

                if let errorMessage, activeSection == .recap {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if !recapText.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("前情提要（\(recapScope.rawValue)）", systemImage: "text.book.closed")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.ink)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = recapText
                                Toast.show("已复制前情提要")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            .buttonStyle(.plain)
                        }
                        Text(recapText)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                            .lineSpacing(5)
                            .textSelection(.enabled)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if !wiki.digests.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("已生成的章节精要")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                        ForEach(wiki.digests.suffix(5).reversed()) { digest in
                            Button {
                                dismiss()
                                onJumpToChapter(digest.chapterIndex)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(digest.chapterTitle)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(ReadingTheme.ink)
                                    Text(digest.summary)
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(3)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 后台断点分析折叠区（不喧宾夺主，随时可后台跑全书/已读）
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showBackgroundAnalysisSection.toggle()
                        }
                    } label: {
                        HStack {
                            Label("后台断点分析（关窗继续运行）", systemImage: "cpu")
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

                    if let snap = jobSnapshot, snap.state != .idle {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(jobStateLabel(snap.state))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                Spacer()
                                Text("\(snap.completedChapters) / \(snap.totalTargetChapters) 章")
                                    .font(.caption.monospacedDigit())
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
                                } else if snap.state == .paused || snap.state == .failed {
                                    Button("断点继续") {
                                        startBackgroundAnalysis(includeUnread: allowSpoilerWholeBook)
                                    }
                                    .font(.caption.weight(.medium))
                                    .readingProminentButtonStyle()
                                }
                            }
                        }
                    }

                    if showBackgroundAnalysisSection {
                        Divider()
                        Toggle("包含未读章节（可能剧透）", isOn: $allowSpoilerWholeBook)
                            .font(.subheadline)
                            .tint(ReadingTheme.toggleTint)
                        Button {
                            startBackgroundAnalysis(includeUnread: allowSpoilerWholeBook)
                        } label: {
                            HStack {
                                Text(
                                    allowSpoilerWholeBook
                                        ? "启动后台全书分析（共 \(chapters.count) 章）"
                                        : "启动后台分析已读章节（1 ~ \(chapterIndex + 1) 章）"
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
            .padding(16)
        }
    }

    // MARK: - Tab 2: 人物小传（防剧透窗口 + 本章出场 + 柔和姓氏头像卡片）

    private var charactersView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                antiSpoilerBanner

                // 分析窗口选择 + 一键后台更新人物档案
                VStack(alignment: .leading, spacing: 10) {
                    Text("分析窗口")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)

                    HStack(spacing: 8) {
                        ForEach(AICharacterWindow.allCases) { window in
                            let selected = characterWindow == window
                            Button {
                                characterWindow = window
                            } label: {
                                Text(window.rawValue)
                                    .font(.caption.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(
                                        selected ? ReadingTheme.accentFill : ReadingTheme.flatCard,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button {
                        startWindowCharacterAnalysis()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text("AI 更新人物档案（截至本章）")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(ReadingTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                // 本章出场快选条
                if !currentChapterCharacters.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本章出场")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(currentChapterCharacters) { profile in
                                    Button {
                                        selectedCharacter = profile
                                    } label: {
                                        HStack(spacing: 6) {
                                            pastelAvatar(for: profile.name, size: 22)
                                            Text(profile.name)
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(ReadingTheme.ink)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(ReadingTheme.flatCard, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                if !wiki.characters.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        TextField("搜索人物姓名或身份", text: $characterSearch)
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if filteredCharacters.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.2.crop.square.stack")
                            .font(.largeTitle)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                        Text(wiki.characters.isEmpty ? "尚未建立人物档案" : "未找到匹配的人物")
                            .font(.headline)
                            .foregroundStyle(ReadingTheme.ink)
                        Text("点击上方「AI 更新人物档案」即可在后台提取已读章节中的人物与关系，不阻塞阅读。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .padding(.horizontal, 20)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    VStack(spacing: 10) {
                        ForEach(filteredCharacters) { profile in
                            Button {
                                selectedCharacter = profile
                            } label: {
                                characterDossierRow(profile)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func characterDossierRow(_ profile: PureReadCharacterProfile) -> some View {
        HStack(alignment: .top, spacing: 12) {
            pastelAvatar(for: profile.name, size: 42)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(profile.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    if !profile.roleTitle.isEmpty {
                        Text(profile.roleTitle)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                }

                if !profile.summary.isEmpty {
                    Text(profile.summary)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(2)
                }

                HStack(spacing: 10) {
                    Text("出场 \(max(1, profile.appearanceChapterIndices.count)) 章")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                    if !profile.relations.isEmpty {
                        Text("\(profile.relations.count) 条人物关系")
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func pastelAvatar(for name: String, size: CGFloat) -> some View {
        let palette: [(Color, Color)] = [
            (Color(red: 0.90, green: 0.94, blue: 0.99), Color(red: 0.22, green: 0.45, blue: 0.78)),
            (Color(red: 0.96, green: 0.91, blue: 0.88), Color(red: 0.68, green: 0.36, blue: 0.24)),
            (Color(red: 0.89, green: 0.96, blue: 0.92), Color(red: 0.19, green: 0.54, blue: 0.38)),
            (Color(red: 0.95, green: 0.91, blue: 0.98), Color(red: 0.49, green: 0.30, blue: 0.68)),
            (Color(red: 0.98, green: 0.95, blue: 0.86), Color(red: 0.68, green: 0.49, blue: 0.14))
        ]
        let idx = abs(name.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }) % palette.count
        let pair = palette[idx]
        return Circle()
            .fill(pair.0)
            .frame(width: size, height: size)
            .overlay {
                Text(String(name.prefix(1)))
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(pair.1)
            }
    }

    // MARK: - Tab 3: AI 问书（真 SSE 流式输出 + 本地 FTS5 记忆 + 可选联网考据）

    private var chatView: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if messages.isEmpty {
                        VStack(spacing: 14) {
                            antiSpoilerBanner
                            HStack(spacing: 8) {
                                quickPromptChip("本章精要") { sendPreset(.summary, label: "提炼本章核心剧情与转折") }
                                quickPromptChip("出场人物") { sendPreset(.characters, label: "梳理本章出场人物与动机") }
                                quickPromptChip("伏笔点评") { sendPreset(.qa, label: "点评本章埋下的伏笔") }
                            }
                        }
                        .padding(.vertical, 8)
                    }

                    ForEach(messages) { msg in
                        messageBubble(msg)
                    }

                    if let errorMessage, activeSection == .qa {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(.horizontal, 16)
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
                        .foregroundStyle(ReadingTheme.ink)
                    }
                }

                HStack(spacing: 8) {
                    TextField(enableWebSearch ? "提问或查真实历史考据…" : "围绕已读章节自由提问…", text: $inputText)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button {
                        sendChatMessage(task: .qa)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(ReadingTheme.ink)
                    }
                    .disabled(isStreaming || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func quickPromptChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.medium))
            .foregroundStyle(ReadingTheme.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .buttonStyle(.plain)
    }

    private func modeTogglePill(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.secondaryInk)
        }
        .buttonStyle(.plain)
    }

    private func messageBubble(_ msg: PureReadAIMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(msg.role == "user" ? "你" : "纯阅 AI")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(msg.role == "user" ? ReadingTheme.secondaryInk : ReadingTheme.ink)
                Spacer()
                if msg.role == "assistant" && !msg.content.isEmpty {
                    Button {
                        UIPasteboard.general.string = msg.content
                        Toast.show("已复制回复")
                    } label: {
                        Image(systemName: "doc.on.doc").font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(msg.content.isEmpty ? "…" : msg.content)
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.ink)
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
                                        .background(ReadingTheme.canvas, in: Capsule())
                                        .foregroundStyle(ReadingTheme.ink)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            msg.role == "user" ? ReadingTheme.accentSoft : ReadingTheme.flatCard,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    // MARK: - Actions

    private func generateRecap() {
        recapTask?.cancel()
        errorMessage = nil
        recapText = ""
        isGeneratingRecap = true

        let count = recapScope.chapterCount
        let startIdx = max(0, chapterIndex - count + 1)
        let prompt = "请严格基于第 \(startIdx + 1) 章至第 \(chapterIndex + 1) 章（防剧透，不提及后续剧情）生成简明清晰的前情提要，按时间线梳理核心事件与当前悬念。"

        recapTask = Task {
            do {
                var snippets: [String] = []
                for idx in startIdx...chapterIndex {
                    guard chapters.indices.contains(idx), !chapters[idx].isVolume else { continue }
                    if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: idx) {
                        snippets.append("[\(chapters[idx].title)] \(String(body.prefix(600)))")
                    }
                }
                let stream = try await container.aiService.streamRequest(
                    bookTitle: book.name,
                    chapterTitle: chapterTitle,
                    chapterIndex: chapterIndex,
                    chapterText: chapterBody,
                    task: .summary,
                    userQuestion: prompt,
                    ragSnippets: snippets,
                    webCitations: []
                )
                for try await chunk in stream {
                    await MainActor.run { self.recapText += chunk }
                }
                await MainActor.run { self.isGeneratingRecap = false }
            } catch is CancellationError {
                await MainActor.run { self.isGeneratingRecap = false }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isGeneratingRecap = false
                }
            }
        }
    }

    private func startWindowCharacterAnalysis() {
        let valid = chapters.filter { !$0.isVolume && $0.index <= chapterIndex }.map(\.index)
        let target: [Int]
        switch characterWindow {
        case .recent3: target = Array(valid.suffix(3))
        case .recent5: target = Array(valid.suffix(5))
        case .recent10: target = Array(valid.suffix(10))
        case .allRead: target = valid
        }
        Task {
            await container.startBackgroundBookAnalysis(
                book: book,
                chapters: chapters,
                targetIndices: target.isEmpty ? [chapterIndex] : target
            )
            Toast.show("已开始后台更新人物档案，可继续阅读")
        }
    }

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
                var ragSnippets: [String] = []
                if enableLocalRAG {
                    ragSnippets = await fetchLocalRAGSnippets(query: q)
                }
                var webCitations: [PureReadWebCitation] = []
                if enableWebSearch {
                    webCitations = await container.webSearchService.searchEncyclopedia(query: q, limit: 3)
                    await MainActor.run {
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantID }) {
                            self.messages[idx].citations = webCitations
                        }
                    }
                }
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
    @State private var hasRunFTSSearch: Bool = false

    var body: some View {
        ReadingNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerCard
                    summaryCard
                    relationsCard
                    appearancesCard
                    actionButtons
                    ftsResultsCard
                }
                .padding(16)
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle(character.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var headerCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(ReadingTheme.canvas)
                .frame(width: 52, height: 52)
                .overlay {
                    Text(String(character.name.prefix(1)))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(ReadingTheme.ink)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(character.name)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(ReadingTheme.ink)
                if !character.roleTitle.isEmpty {
                    Text(character.roleTitle)
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            Spacer()
        }
        .padding(14)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var summaryCard: some View {
        if !character.summary.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("人物简介")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Text(character.summary)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineSpacing(4)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    @ViewBuilder
    private var relationsCard: some View {
        if !character.relations.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("人物关系（点击可跳转关联人物卡）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                ForEach(character.relations) { rel in
                    relationRow(rel)
                }
            }
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func relationRow(_ rel: PureReadCharacterRelation) -> some View {
        let linked = allCharacters.first(where: { $0.name == rel.targetName })
        return Button {
            if let linked {
                onSelectCharacter(linked)
            } else {
                onAskAI("请展开讲讲 \(character.name) 与 \(rel.targetName)（\(rel.label)）的关系发展（防剧透，仅限前文）")
            }
        } label: {
            HStack {
                Text("\(rel.targetName) · \(rel.label)")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text(linked != nil ? "查看人物" : "追问 AI")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.tertiaryInk)
            }
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var appearancesCard: some View {
        if !character.appearanceChapterIndices.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("已知出场章节（点击回跳原文）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(character.appearanceChapterIndices.prefix(12)), id: \.self) { idx in
                            Button {
                                onJumpToChapter(idx)
                            } label: {
                                Text(chapters.indices.contains(idx) ? chapters[idx].title : "第 \(idx + 1) 章")
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(ReadingTheme.canvas, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                Task { await runCharacterFTSSearch() }
            } label: {
                Label("检索「\(character.name)」全部已读出场章节", systemImage: "text.magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
            .readingSecondaryButtonStyle()

            Button {
                onAskAI("请结合截至目前（第 \(currentChapterIndex + 1) 章）的已读剧情，深度分析 \(character.name) 的性格弧光与核心动机。")
            } label: {
                Label("让 AI 深挖此人", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .readingProminentButtonStyle()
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
                                    .font(.caption)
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
