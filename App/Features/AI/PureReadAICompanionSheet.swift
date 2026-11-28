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

private enum AICharacterWindow: String, CaseIterable, Identifiable {
    case recent3 = "近 3 章"
    case recent5 = "近 5 章"
    case recent10 = "近 10 章"
    case allRead = "全部已读"
    var id: String { rawValue }
}

private enum AICharacterSortOrder: String, CaseIterable, Identifiable {
    case frequency = "按出场频次"
    case firstSeen = "按首次出场"
    case name = "按姓名排序"
    var id: String { rawValue }
}

// MARK: - 按书持久化 AI 对话与前情提要缓存（关闭窗口不丢失）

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

// MARK: - 流式折行胶囊布局（iOS 16+ 原生 Layout，iOS 15 优雅回退横向滚动）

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

// MARK: - 5 色低饱和墨韵头像（明暗模式自适配）

private struct PureReadMonogramAvatar: View {
    let name: String
    let size: CGFloat

    private var accentHue: Color {
        let palette: [Color] = [
            Color(red: 0.24, green: 0.49, blue: 0.72), // 青蓝
            Color(red: 0.72, green: 0.43, blue: 0.28), // 赭棕
            Color(red: 0.24, green: 0.56, blue: 0.42), // 松绿
            Color(red: 0.50, green: 0.36, blue: 0.68), // 黛紫
            Color(red: 0.70, green: 0.31, blue: 0.36)  // 绛红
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

// MARK: - 主伴读工作台（顶栏居中 3 分段：讨论 | 回顾 | 图鉴 + 同栈推入人物关系网）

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

    @State private var activeSection: AICompanionSection = .qa
    @State private var recapScope: AIRecapScope = .allRead
    @State private var recapText: String = ""
    @State private var recapSyncedChapter: Int? = nil
    @State private var recapUpdatedAt: Date? = nil
    @State private var isGeneratingRecap: Bool = false
    @State private var copiedRecap: Bool = false
    @State private var recapTask: Task<Void, Never>? = nil
    @State private var showAllDigests: Bool = false

    @State private var characterWindow: AICharacterWindow = .allRead
    @State private var characterSort: AICharacterSortOrder = .frequency
    @State private var characterSearch: String = ""
    @State private var allowSpoilerWholeBook: Bool = false
    @State private var showBackgroundAnalysisSection: Bool = false

    @State private var activeExcerpt: String? = nil
    @State private var inputText: String = ""
    @State private var messages: [PureReadAIMessage] = []
    @State private var enableLocalRAG: Bool = true
    @State private var enableWebSearch: Bool = false
    @State private var isStreaming: Bool = false
    @State private var copiedMessageID: UUID? = nil
    @State private var streamTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil

    @State private var wiki: PureReadBookWiki = PureReadBookWiki(bookUrl: "")
    @State private var showAISettings: Bool = false
    @State private var hasAPIKey: Bool = true

    private var jobSnapshot: PureReadAIAnalysisJobSnapshot? {
        container.aiJobSnapshots[book.bookUrl]
    }

    private var topTierCharacterNames: Set<String> {
        let ranked = wiki.characters
            .filter { $0.appearanceChapterIndices.count >= 2 }
            .sorted {
                if $0.appearanceChapterIndices.count != $1.appearanceChapterIndices.count {
                    return $0.appearanceChapterIndices.count > $1.appearanceChapterIndices.count
                }
                return $0.firstSeenChapterIndex < $1.firstSeenChapterIndex
            }
        return Set(ranked.prefix(2).map(\.name))
    }

    private var sortedAndFilteredCharacters: [PureReadCharacterProfile] {
        let q = characterSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = q.isEmpty ? wiki.characters : wiki.characters.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.roleTitle.localizedCaseInsensitiveContains(q)
                || $0.faction.localizedCaseInsensitiveContains(q)
                || $0.summary.localizedCaseInsensitiveContains(q)
                || $0.aliases.contains(where: { $0.localizedCaseInsensitiveContains(q) })
        }
        switch characterSort {
        case .frequency:
            return base.sorted {
                if $0.appearanceChapterIndices.count != $1.appearanceChapterIndices.count {
                    return $0.appearanceChapterIndices.count > $1.appearanceChapterIndices.count
                }
                return $0.firstSeenChapterIndex < $1.firstSeenChapterIndex
            }
        case .firstSeen:
            return base.sorted { $0.firstSeenChapterIndex < $1.firstSeenChapterIndex }
        case .name:
            return base.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        }
    }

    private var currentChapterCharacters: [PureReadCharacterProfile] {
        wiki.characters.filter { $0.appearanceChapterIndices.contains(chapterIndex) }
    }

    private var recommendedPrompts: [String] {
        if let first = currentChapterCharacters.first {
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
        ReadingNavigationStack {
            VStack(spacing: 0) {
                if !hasAPIKey {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.accent)
                        Text("尚未配置 AI 密钥，配置后即可使用问答、回顾与人物图鉴")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.ink)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button("去配置") {
                            showAISettings = true
                        }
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

                switch activeSection {
                case .qa:
                    chatView
                case .recap:
                    recapView
                case .characters:
                    charactersView
                }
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
            .task {
                let key = await container.aiService.loadAPIKey()
                hasAPIKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                wiki = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                messages = PureReadAICompanionCache.loadMessages(bookUrl: book.bookUrl)
                loadRecapForCurrentScope()
                if let initialExcerpt, !initialExcerpt.isEmpty {
                    activeSection = .qa
                    activeExcerpt = initialExcerpt
                }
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
                        if recapScope == .allRead && !isGeneratingRecap && !latest.overallRecap.isEmpty {
                            recapText = latest.overallRecap
                            recapSyncedChapter = latest.overallRecapChapterIndex
                            recapUpdatedAt = latest.overallRecapUpdatedAt ?? latest.updatedAt
                        }
                    }
                }
            }
            .onChange(of: recapScope) { _ in
                recapTask?.cancel()
                recapTask = nil
                isGeneratingRecap = false
                loadRecapForCurrentScope()
            }
            .onChange(of: messages) { newList in
                PureReadAICompanionCache.saveMessages(newList, bookUrl: book.bookUrl)
            }
            .onDisappear {
                streamTask?.cancel()
                recapTask?.cancel()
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
        }
        .readingScrollableHalfSheet(fraction: 0.74)
    }

    @ViewBuilder
    private var trailingToolbarItem: some View {
        if activeSection == .qa {
            if isStreaming {
                Button("先看书") { dismiss() }
                    .font(.subheadline)
            } else if !messages.isEmpty {
                Menu {
                    Button(role: .destructive) {
                        messages.removeAll()
                        PureReadAICompanionCache.saveMessages([], bookUrl: book.bookUrl)
                    } label: {
                        Label("清空对话", systemImage: "trash")
                    }
                    Button { showAISettings = true } label: {
                        Label("AI 设置", systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            } else {
                Button { showAISettings = true } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("AI 配置")
            }
        } else {
            if jobSnapshot?.state == .running || isGeneratingRecap {
                Button("先看书") { dismiss() }
                    .font(.subheadline)
            } else {
                Menu {
                    Button {
                        startWindowCharacterAnalysis()
                    } label: {
                        Label("同步回顾与图鉴", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Section("分析范围") {
                        ForEach(AICharacterWindow.allCases) { w in
                            Button {
                                characterWindow = w
                                startWindowCharacterAnalysis()
                            } label: {
                                if characterWindow == w {
                                    Label(w.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(w.rawValue)
                                }
                            }
                        }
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
    }

    // MARK: - Tab 1: 讨论（流式问书 + Markdown + 思考折叠 + 引用摘录 + 按书持久化）

    private var chatView: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        // 顶部语境切换（横向滚动适配窄屏与大字号）+ 紧凑防剧透标识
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
                                    .foregroundStyle(Color.teal)
                                Text("至第\(chapterIndex + 1)章")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            .fixedSize()
                        }

                        // 引用摘录置顶卡（从正文选句追问时出现）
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
                                        Button {
                                            activeExcerpt = nil
                                        } label: {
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

                        // 空状态推荐问题芯片（3 条全宽推荐卡，无需多余说明句）
                        if messages.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(recommendedPrompts, id: \.self) { prompt in
                                    Button {
                                        inputText = prompt
                                        sendChatMessage(task: .qa)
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

                        ForEach(messages) { msg in
                            messageBubble(msg, isLatestAssistant: msg.id == messages.last(where: { $0.role == "assistant" })?.id)
                                .id(msg.id)
                        }

                        if let errorMessage, activeSection == .qa {
                            Text(errorMessage)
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
                    if let lastID = messages.last?.id {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }

            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)

            // 底部多行自适应输入栏（iOS 16+ 最多 4 行，iOS 15 自动回退单行）
            HStack(alignment: .bottom, spacing: 8) {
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
                    if !isStreaming && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sendChatMessage(task: .qa)
                    }
                }

                if isStreaming {
                    Button {
                        streamTask?.cancel()
                        isStreaming = false
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("停止生成")
                } else {
                    let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        sendChatMessage(task: .qa)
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

    @ViewBuilder
    private func messageBubble(_ msg: PureReadAIMessage, isLatestAssistant: Bool) -> some View {
        if msg.role == "user" {
            HStack {
                Spacer(minLength: 44)
                Text(msg.content)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.onAccent)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        } else {
            let parsed = Self.splitReasoningAndBody(msg.content)
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    if let thought = parsed.thinking, !thought.isEmpty {
                        PureReadCollapsibleThinkingBox(text: thought)
                    }

                    if parsed.body.isEmpty && isStreaming && isLatestAssistant {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("正在结合前文思考…")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    } else {
                        PureReadMarkdownText(parsed.body.isEmpty ? "…" : parsed.body)
                    }

                    if !msg.citations.isEmpty {
                        PureReadFlowWrap(spacing: 6) {
                            ForEach(msg.citations) { cite in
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

                    if !parsed.body.isEmpty && !(isStreaming && isLatestAssistant) {
                        HStack(spacing: 14) {
                            Button {
                                UIPasteboard.general.string = parsed.body
                                copiedMessageID = msg.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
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

                            if isLatestAssistant, let lastUser = messages.last(where: { $0.role == "user" }) {
                                Button {
                                    regenerateLastReply(userQuestion: lastUser.content)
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

    // MARK: - Tab 2: 回顾（与图鉴共享同步生成 · 全部已读总览 + 近期聚焦 + 全部阶段时间线）

    private var readDigests: [PureReadChapterDigest] {
        wiki.digests
            .filter { $0.chapterIndex <= chapterIndex }
            .sorted { $0.chapterIndex > $1.chapterIndex }
    }

    private var unanalyzedReadChapterCount: Int {
        let analyzed = Set(wiki.analyzedChapterIndices)
        return chapters.filter { !$0.isVolume && $0.index <= chapterIndex && !analyzed.contains($0.index) }.count
    }

    @ViewBuilder
    private var sharedAnalysisProgressCard: some View {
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
                    Text(snap.currentBatchTitle.isEmpty ? jobStateLabel(snap.state) : snap.currentBatchTitle)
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
                        Button("继续同步") {
                            startBackgroundAnalysis(includeUnread: allowSpoilerWholeBook)
                        }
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

    private var recapView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sharedAnalysisProgressCard

                // 若已有回顾但落后当前阅读章数，展示进度落后提示条
                if let synced = recapSyncedChapter, synced < chapterIndex, !recapText.isEmpty, jobSnapshot?.state != .running {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("已回顾至第 \(synced + 1) 章 · 落后 \(chapterIndex - synced) 章")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Spacer()
                        Button("同步最新") {
                            generateRecap()
                        }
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

                // 回顾范围胶囊（含「全部已读」与近期聚焦）+ 生成/同步主按钮
                VStack(alignment: .leading, spacing: 10) {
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

                    Button {
                        generateRecap()
                    } label: {
                        HStack(spacing: 6) {
                            if isGeneratingRecap || (recapScope == .allRead && jobSnapshot?.state == .running) {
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
                    .disabled(isGeneratingRecap || (recapScope == .allRead && jobSnapshot?.state == .running))

                    if recapText.isEmpty {
                        Text(
                            recapScope == .allRead
                                ? "将同步整理至第 \(chapterIndex + 1) 章的剧情回顾与人物图鉴"
                                : "仅回顾已读至第 \(chapterIndex + 1) 章的内容"
                        )
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }

                if let errorMessage, activeSection == .recap {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                // 前情提要 20pt 主卡片
                if !recapText.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 6) {
                            Label(
                                recapScope == .allRead
                                    ? "已读全部回顾（1 ~ \((recapSyncedChapter ?? chapterIndex) + 1) 章）"
                                    : "前情提要（\(recapScope.rawValue)）",
                                systemImage: "text.book.closed"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.accent)
                            Spacer()
                            if let updatedAt = recapUpdatedAt {
                                Text(updatedAt, style: .time)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            Button {
                                UIPasteboard.general.string = recapText
                                copiedRecap = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedRecap = false }
                            } label: {
                                Image(systemName: copiedRecap ? "checkmark" : "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(copiedRecap ? .green : ReadingTheme.secondaryInk)
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.plain)
                        }

                        PureReadMarkdownText(recapText)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }

                // 阶段章节精要时间线（支持查看全部已读章节）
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
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showAllDigests.toggle()
                                    }
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ReadingTheme.accent)
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(visibleDigests) { digest in
                            Button {
                                dismiss()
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

                // 后台共享分析折叠区（同步生成回顾与图鉴）
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showBackgroundAnalysisSection.toggle()
                        }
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
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
            .padding(16)
        }
    }

    // MARK: - Tab 3: 图鉴（搜索 + 排序 + 本章出场芯片 + 5 色墨韵卡片 + 关系胶囊预览 + 同栈推入详情）

    private var charactersView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 顶部搜索栏 + 排序按钮
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        TextField("搜索人物、别名或身份", text: $characterSearch)
                            .font(.subheadline)
                        if !characterSearch.isEmpty {
                            Button { characterSearch = "" } label: {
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

                    Menu {
                        ForEach(AICharacterSortOrder.allCases) { order in
                            Button {
                                characterSort = order
                            } label: {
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

                // 「本章」出场快速横向胶囊条
                if characterSearch.isEmpty && !currentChapterCharacters.isEmpty {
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

                sharedAnalysisProgressCard

                // 二级统计行 + 共享同步回顾与图鉴
                HStack(spacing: 8) {
                    Text("人物 \(wiki.characters.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.onAccent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(ReadingTheme.accentFill, in: Capsule())

                    Spacer()

                    Button {
                        startWindowCharacterAnalysis()
                    } label: {
                        Label("同步回顾与图鉴", systemImage: "sparkles")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(ReadingTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if sortedAndFilteredCharacters.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.2.crop.square.stack")
                            .font(.largeTitle)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                        Text(wiki.characters.isEmpty ? "还没有人物档案" : "未找到匹配的人物")
                            .font(.headline)
                            .foregroundStyle(ReadingTheme.ink)
                        Text("整理已读章节中的人物简介与关系")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                        if wiki.characters.isEmpty {
                            Button {
                                startWindowCharacterAnalysis()
                            } label: {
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
                    .padding(.vertical, 32)
                    .padding(.horizontal, 20)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                } else {
                    let coreNames = topTierCharacterNames
                    LazyVStack(spacing: 8) {
                        ForEach(sortedAndFilteredCharacters) { profile in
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
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
            .padding(16)
        }
    }

    private func characterDetailDestination(for profile: PureReadCharacterProfile) -> some View {
        PureReadCharacterDetailView(
            character: profile,
            allCharacters: wiki.characters,
            book: book,
            chapters: chapters,
            currentChapterIndex: chapterIndex,
            chapterBody: chapterBody,
            onUpdateProfile: { updated in
                Task { await persistUpdatedCharacter(updated) }
            },
            onJumpToChapter: { idx in
                dismiss()
                onJumpToChapter(idx)
            },
            onAskAI: { prompt in
                activeSection = .qa
                inputText = prompt
                sendChatMessage(task: .qa)
            }
        )
        .environmentObject(container)
    }

    private func characterDossierRow(_ profile: PureReadCharacterProfile, isTopTier: Bool) -> some View {
        let uniqueRelations = profile.deduplicatedRelations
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

                // 卡片底部去重关系胶囊速览（最多展示 3 条 + 剩余数，流式折行严格撑开卡片高度，绝不溢出底边）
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

    // MARK: - Actions

    private func persistUpdatedCharacter(_ updated: PureReadCharacterProfile) async {
        var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
        if let idx = latest.characters.firstIndex(where: { $0.name == updated.name }) {
            latest.characters[idx] = updated
        } else {
            latest.characters.append(updated)
        }
        latest.updatedAt = Date()
        try? await container.aiService.saveWiki(latest)
        await MainActor.run {
            self.wiki = latest
            container.aiWikiRevision += 1
        }
    }

    private var recapActionButtonTitle: String {
        if isGeneratingRecap {
            return "正在梳理前情提要…"
        }
        if recapScope == .allRead && jobSnapshot?.state == .running {
            return "正在同步回顾与图鉴…"
        }
        return recapText.isEmpty ? "生成前情提要" : "更新前情提要"
    }

    private func loadRecapForCurrentScope() {
        if recapScope == .allRead {
            if !wiki.overallRecap.isEmpty {
                recapText = wiki.overallRecap
                recapSyncedChapter = wiki.overallRecapChapterIndex
                recapUpdatedAt = wiki.overallRecapUpdatedAt ?? wiki.updatedAt
                return
            }
            if let cached = PureReadAICompanionCache.loadRecap(bookUrl: book.bookUrl, scope: AIRecapScope.allRead.rawValue) {
                recapText = cached.text
                recapSyncedChapter = cached.chapterIndex
                recapUpdatedAt = cached.updatedAt
                return
            }
            recapText = ""
            recapSyncedChapter = nil
            recapUpdatedAt = nil
        } else if let cached = PureReadAICompanionCache.loadRecap(bookUrl: book.bookUrl, scope: recapScope.rawValue) {
            recapText = cached.text
            recapSyncedChapter = cached.chapterIndex
            recapUpdatedAt = cached.updatedAt
        } else {
            recapText = ""
            recapSyncedChapter = nil
            recapUpdatedAt = nil
        }
    }

    private func generateRecap() {
        if !hasAPIKey {
            showAISettings = true
            return
        }
        recapTask?.cancel()
        errorMessage = nil

        // 「全部已读」与图鉴共享后台管线：若仍有未分析已读章节，直接启动共享同步（一次产出全部章节脉络 + 人物图鉴 + 全部已读总览回顾）
        if recapScope == .allRead && unanalyzedReadChapterCount > 0 {
            startBackgroundAnalysis(includeUnread: false)
            return
        }

        recapText = ""
        isGeneratingRecap = true

        let targetScope = recapScope
        let prompt: String
        if targetScope == .allRead {
            prompt = "请严格基于第 1 章至第 \(chapterIndex + 1) 章的全部已读剧情（严禁剧透后续内容）梳理一份结构清晰的全程回顾：先概括故事主线，再按阶段列出 3~5 个关键转折，最后总结当前局势与待解悬念。"
        } else {
            let count = targetScope.chapterCount ?? 3
            let startIdx = max(0, chapterIndex - count + 1)
            prompt = "请严格基于第 \(startIdx + 1) 章至第 \(chapterIndex + 1) 章（防剧透，不提及后续剧情）生成简明清晰的前情提要，先概括主线，再列出关键事件要点与当前悬念。"
        }

        recapTask = Task {
            do {
                var snippets: [String] = []
                if targetScope == .allRead {
                    let allDigests = wiki.digests
                        .filter { $0.chapterIndex <= chapterIndex }
                        .sorted { $0.chapterIndex < $1.chapterIndex }
                    for d in allDigests.suffix(120) {
                        snippets.append("[第\(d.chapterIndex + 1)章 \(d.chapterTitle)] \(d.summary)")
                    }
                    if snippets.isEmpty {
                        let startIdx = max(0, chapterIndex - 9)
                        for idx in startIdx...chapterIndex {
                            guard chapters.indices.contains(idx), !chapters[idx].isVolume else { continue }
                            if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: idx) {
                                snippets.append("[\(chapters[idx].title)] \(String(body.prefix(500)))")
                            }
                        }
                    }
                } else {
                    let count = targetScope.chapterCount ?? 3
                    let startIdx = max(0, chapterIndex - count + 1)
                    for idx in startIdx...chapterIndex {
                        guard chapters.indices.contains(idx), !chapters[idx].isVolume else { continue }
                        if let body = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: idx) {
                            snippets.append("[\(chapters[idx].title)] \(String(body.prefix(600)))")
                        }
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
                let finalRecap = await MainActor.run { self.recapText }
                if targetScope == .allRead && !finalRecap.isEmpty {
                    var latest = await container.aiService.loadWiki(bookUrl: book.bookUrl)
                    latest.overallRecap = finalRecap
                    latest.overallRecapChapterIndex = chapterIndex
                    latest.overallRecapUpdatedAt = Date()
                    latest.updatedAt = Date()
                    await container.aiService.saveWiki(latest)
                    await MainActor.run {
                        self.wiki = latest
                        container.aiWikiRevision += 1
                    }
                }
                await MainActor.run {
                    self.isGeneratingRecap = false
                    self.recapSyncedChapter = chapterIndex
                    self.recapUpdatedAt = Date()
                    PureReadAICompanionCache.saveRecap(
                        text: finalRecap,
                        chapterIndex: chapterIndex,
                        bookUrl: book.bookUrl,
                        scope: targetScope.rawValue
                    )
                }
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
        if !hasAPIKey {
            showAISettings = true
            return
        }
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
            Toast.show("正在同步回顾与图鉴，可继续阅读")
        }
    }

    private func regenerateLastReply(userQuestion: String) {
        if let last = messages.last, last.role == "assistant" {
            messages.removeLast()
        }
        if let last = messages.last, last.role == "user" {
            messages.removeLast()
        }
        inputText = userQuestion
        sendChatMessage(task: .qa)
    }

    private func sendChatMessage(task: PureReadAITaskKind) {
        if !hasAPIKey {
            showAISettings = true
            return
        }
        let q = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        streamTask?.cancel()
        errorMessage = nil
        inputText = ""
        isStreaming = true

        let fullQuestion: String
        if let excerpt = activeExcerpt, !excerpt.isEmpty {
            fullQuestion = "结合原文摘录「\(excerpt)」：\(q)"
            activeExcerpt = nil
        } else {
            fullQuestion = q
        }

        let priorHistory = Array(messages.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.suffix(8))
        messages.append(PureReadAIMessage(role: "user", content: fullQuestion))
        let assistantID = UUID()
        messages.append(PureReadAIMessage(id: assistantID, role: "assistant", content: ""))

        streamTask = Task {
            do {
                var ragSnippets: [String] = []
                if enableLocalRAG {
                    ragSnippets = await fetchLocalRAGSnippets(query: fullQuestion)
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
                    userQuestion: fullQuestion,
                    ragSnippets: ragSnippets,
                    webCitations: webCitations,
                    history: priorHistory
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
                await MainActor.run {
                    if let idx = self.messages.firstIndex(where: { $0.id == assistantID }),
                       self.messages[idx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.messages.remove(at: idx)
                    }
                    self.isStreaming = false
                }
            } catch {
                await MainActor.run {
                    if let idx = self.messages.firstIndex(where: { $0.id == assistantID }),
                       self.messages[idx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.messages.remove(at: idx)
                    }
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
        if !hasAPIKey {
            showAISettings = true
            return
        }
        let validChapters = chapters.filter { !$0.isVolume }
        let targetIndices = includeUnread
            ? validChapters.map(\.index)
            : validChapters.filter { $0.index <= chapterIndex }.map(\.index)
        Task {
            await container.startBackgroundBookAnalysis(
                book: book,
                chapters: chapters,
                targetIndices: targetIndices
            )
            Toast.show("已开始后台分析，可继续阅读")
        }
    }

    private func jobStateLabel(_ state: PureReadAIJobState) -> String {
        switch state {
        case .idle: return "未开始"
        case .running: return "分析中"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "分析中断"
        }
    }

    private static func splitReasoningAndBody(_ raw: String) -> (thinking: String?, body: String) {
        guard let start = raw.range(of: "<think>") else {
            return (nil, raw)
        }
        if let end = raw.range(of: "</think>", range: start.upperBound..<raw.endIndex) {
            let think = String(raw[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let body = (String(raw[..<start.lowerBound]) + String(raw[end.upperBound...])).trimmingCharacters(in: .whitespacesAndNewlines)
            return (think, body)
        }
        let partial = String(raw[start.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (partial, "")
    }
}

// MARK: - Markdown 轻量渲染与思考过程折叠盒

private struct PureReadMarkdownText: View {
    let raw: String

    init(_ raw: String) {
        self.raw = raw
    }

    private enum MarkdownBlock: Identifiable {
        case spacer(Int)
        case heading(Int, Int, String)
        case bullet(Int, String)
        case ordered(Int, String, String)
        case quote(Int, String)
        case code(Int, String)
        case paragraph(Int, String)

        var id: Int {
            switch self {
            case .spacer(let i), .heading(let i, _, _), .bullet(let i, _),
                 .ordered(let i, _, _), .quote(let i, _), .code(let i, _), .paragraph(let i, _):
                return i
            }
        }
    }

    private var blocks: [MarkdownBlock] {
        let lines = raw.components(separatedBy: .newlines)
        var result: [MarkdownBlock] = []
        var inCodeBlock = false
        var codeLines: [String] = []
        var blockId = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    result.append(.code(blockId, codeLines.joined(separator: "\n")))
                    blockId += 1
                    codeLines.removeAll()
                    inCodeBlock = false
                } else {
                    inCodeBlock = true
                }
                continue
            }
            if inCodeBlock {
                codeLines.append(line)
                continue
            }
            if trimmed.isEmpty {
                result.append(.spacer(blockId))
            } else if trimmed.hasPrefix("#### ") {
                result.append(.heading(blockId, 4, String(trimmed.dropFirst(5))))
            } else if trimmed.hasPrefix("### ") {
                result.append(.heading(blockId, 3, String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                result.append(.heading(blockId, 2, String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                result.append(.heading(blockId, 1, String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("> ") {
                result.append(.quote(blockId, String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("• ") || trimmed.hasPrefix("* ") {
                result.append(.bullet(blockId, String(trimmed.dropFirst(2))))
            } else if let match = Self.parseOrderedItem(trimmed) {
                result.append(.ordered(blockId, match.prefix, match.body))
            } else {
                result.append(.paragraph(blockId, trimmed))
            }
            blockId += 1
        }
        if !codeLines.isEmpty {
            result.append(.code(blockId, codeLines.joined(separator: "\n")))
        }
        return result
    }

    private static func parseOrderedItem(_ line: String) -> (prefix: String, body: String)? {
        guard let dotIdx = line.firstIndex(of: ".") else { return nil }
        let numPart = String(line[..<dotIdx])
        guard !numPart.isEmpty, numPart.count <= 3, numPart.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dotIdx)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let body = String(line[line.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        return ("\(numPart).", body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks) { block in
                switch block {
                case .spacer:
                    Spacer().frame(height: 2)
                case .heading(_, let level, let text):
                    styledInline(text)
                        .font(level <= 2 ? .callout.weight(.semibold) : .subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.top, level <= 2 ? 4 : 2)
                case .bullet(_, let text):
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(ReadingTheme.accent)
                            .frame(width: 5.5, height: 5.5)
                            .padding(.top, 7)
                        styledInline(text)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                            .lineSpacing(4)
                    }
                case .ordered(_, let prefix, let text):
                    HStack(alignment: .top, spacing: 6) {
                        Text(prefix)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(ReadingTheme.accent)
                            .frame(minWidth: 20, alignment: .trailing)
                        styledInline(text)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                            .lineSpacing(4)
                    }
                case .quote(_, let text):
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(ReadingTheme.accent.opacity(0.6))
                            .frame(width: 3)
                        styledInline(text)
                            .font(.footnote)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineSpacing(4)
                    }
                    .padding(.vertical, 2)
                case .code(_, let code):
                    Text(code)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ReadingTheme.canvas.opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                case .paragraph(_, let text):
                    styledInline(text)
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.ink)
                        .lineSpacing(5)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func styledInline(_ text: String) -> Text {
        if let attr = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(text)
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

// MARK: - 人物小传详情页（同导航栈推入 + 流式关系胶囊无限跳转 + 未建档原地 AI 建卡 + 快捷编辑）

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

    @State private var isEnriching = false
    @State private var showEditSheet = false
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
        onAskAI: @escaping (String) -> Void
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
        .sheet(isPresented: $showEditSheet) {
            PureReadCharacterEditSheet(profile: character) { updated in
                character = updated
                onUpdateProfile(updated)
            }
        }
    }

    // 1. 头部 48×48 墨韵头像 + 身份/阵营/出场徽标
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

    // 2. 三按钮快捷操作条（AI 补全/更新 + 问 AI TA + 编辑）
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
                onAskAI("请结合截至第 \(currentChapterIndex + 1) 章的已读剧情，深度分析「\(character.name)」的性格特点、核心动机与关键行动（防剧透）。")
                dismiss()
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

            Button {
                showEditSheet = true
            } label: {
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

    // 3. 简介与属性主卡片（20pt 圆角 + 别名行 + 暖珊瑚身份标签 + 可选字小传）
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

    // 4. 人物关系流式胶囊主卡片（核心亮点：可点击在同导航栈直达任意关联人物，未建档人物也能原地建卡！）
    @ViewBuilder
    private var relationsCapsuleCard: some View {
        let uniqueRelations = character.deduplicatedRelations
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
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showAllRelations.toggle()
                            }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                        .buttonStyle(.plain)
                    }
                }

                PureReadFlowWrap(spacing: 6) {
                    ForEach(visibleRelations) { rel in
                        let linked = allCharacters.first(where: {
                            $0.name == rel.targetName || $0.aliases.contains(rel.targetName)
                        })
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
                                    onAskAI: onAskAI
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
                                    onCreated: { created in
                                        onUpdateProfile(created)
                                    },
                                    onAskAI: { prompt in
                                        onAskAI(prompt)
                                        dismiss()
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

    // 5. 首出章节直达胶囊 + 全部出场检索
    private var appearancesAndMetaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    onJumpToChapter(character.firstSeenChapterIndex)
                } label: {
                    Label(
                        "首出：第 \(character.firstSeenChapterIndex + 1) 章",
                        systemImage: "bookmark.fill"
                    )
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
                webCitations: []
            )
            for try await chunk in stream {
                collected += chunk
            }
            let cleaned = collected.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            character.summary = cleaned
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

// MARK: - 未建档关联人物原地建卡页（点击带 + 号的关系胶囊直达）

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
                webCitations: []
            )
            for try await chunk in stream { text += chunk }
            let profile = PureReadCharacterProfile(
                name: name,
                roleTitle: relationLabel,
                summary: text.trimmingCharacters(in: .whitespacesAndNewlines),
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

// MARK: - 人物卡快速编辑表单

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
