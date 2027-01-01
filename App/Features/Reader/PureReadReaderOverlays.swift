import PureReadFoundation
import PureReadLibrary
import PureReadModels
import PureReadRuleEngine
import PureReadSearch
import SwiftUI
import UIKit

// MARK: - 1. 换源面板（流式实时搜索启用书源 + 耗时标签 + 智能章节匹配 + 一键无损切源）

struct PureReadChangeSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let currentBook: PureReadBook
    let currentChapterIndex: Int
    let currentChapterTitle: String?
    let totalChapters: Int
    let onSwitchCompleted: (PureReadBook, [PureReadChapter], Int) -> Void

    @State private var candidates: [PureReadSearchResult] = []
    @State private var filteredOutRawCount: Int = 0
    @State private var latenciesMs: [String: Int] = [:]
    @State private var searchedSourceCount: Int = 0
    @State private var totalSearchableSourceCount: Int = 0
    @State private var searchGeneration: UUID = UUID()
    @State private var isSearching = false
    @State private var switchingID: String? = nil
    @State private var statusMessage: String? = nil
    @State private var searchTask: Task<Void, Never>? = nil

    private var enabledSources: [PureReadBookSource] {
        container.sources.filter(\.enabled)
    }

    private var searchableSources: [PureReadBookSource] {
        enabledSources.filter { !($0.searchUrl ?? "").isEmpty }
    }

    var body: some View {
        ReadingNavigationStack {
            List {
                Section("当前书源") {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(ReadingTheme.statusHealthy)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(currentBook.originName.isEmpty ? currentBook.origin : currentBook.originName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.ink)
                            Text(currentChapterTitle ?? "第 \(currentChapterIndex + 1) 章 · 共 \(max(1, totalChapters)) 章")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("使用中")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReadingTheme.statusHealthy)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(ReadingTheme.statusHealthy.opacity(0.14), in: Capsule())
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    if isSearching && candidates.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在从 \(enabledSources.count) 条启用书源中检索《\(currentBook.name)》…")
                                .font(.footnote)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .padding(.vertical, 8)
                    } else if candidates.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(filteredOutRawCount > 0 ? "未找到同名可用书源" : "暂未找到其它可用书源")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                            Text(
                                enabledSources.isEmpty
                                    ? "请先在「我的 → 书源管理」导入或启用书源。"
                                    : (filteredOutRawCount > 0
                                        ? "已自动过滤 \(filteredOutRawCount) 条与《\(currentBook.name)》不匹配的书源结果，可点击右上角刷新重试，或在书源管理中补充更多书源。"
                                        : "可点击右上角刷新重试，或在书源管理中补充更多书源。")
                            )
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(candidates) { item in
                            candidateRow(item)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        if totalSearchableSourceCount > 0 {
                            Text("可用书源（\(candidates.count)）· 已搜 \(searchedSourceCount)/\(totalSearchableSourceCount)")
                                .monospacedDigit()
                        } else {
                            Text("可用书源（\(candidates.count)）")
                        }
                        if isSearching {
                            Spacer()
                            ProgressView().controlSize(.mini)
                        }
                    }
                } footer: {
                    if let statusMessage {
                        Text(statusMessage)
                    } else {
                        Text("换源时将自动按章节标题与章号匹配当前阅读进度，尽量定位到同一章。")
                    }
                }
            }
            .navigationTitle("为《\(currentBook.name)》换源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        searchTask?.cancel()
                        dismiss()
                    }
                    .disabled(switchingID != nil)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        startSearch()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isSearching || switchingID != nil)
                    .accessibilityLabel("重新搜索书源")
                }
            }
            .task {
                startSearch()
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
        .readingScrollableHalfSheet(fraction: 0.78)
    }

    private func candidateRow(_ item: PureReadSearchResult) -> some View {
        let isCurrent = item.sourceID == currentBook.origin && item.bookUrl == currentBook.bookUrl
        let isSwitchingThis = switchingID == item.id
        let extractedHost = PureReadSourceDeduplication.extractHost(from: item.sourceID)
        let host = extractedHost.isEmpty ? item.sourceID : extractedHost
        let normalizedTargetTitle = PureReadSearchQuery(keyword: currentBook.name).normalized
        let normalizedItemTitle = PureReadSearchQuery(keyword: item.title).normalized
        let titleDiffers = !normalizedItemTitle.isEmpty && !normalizedTargetTitle.isEmpty && normalizedItemTitle != normalizedTargetTitle

        return Button {
            guard !isCurrent, switchingID == nil else { return }
            Task { await switchToCandidate(item) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.sourceName.isEmpty ? host : item.sourceName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                            .lineLimit(1)
                        if isCurrent {
                            Text("当前")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ReadingTheme.statusHealthy)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(ReadingTheme.statusHealthy.opacity(0.14), in: Capsule())
                        }
                        if let ms = latenciesMs[item.sourceID] {
                            latencyBadge(ms: ms)
                        }
                    }
                    HStack(spacing: 6) {
                        Text("《\(item.title)》")
                            .font(.caption.weight(titleDiffers ? .semibold : .medium))
                            .foregroundStyle(titleDiffers ? ReadingTheme.statusWarning : ReadingTheme.ink)
                            .lineLimit(1)
                        if titleDiffers {
                            Text("书名不同")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ReadingTheme.statusWarning)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(ReadingTheme.statusWarning.opacity(0.14), in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if !item.author.isEmpty {
                            Text(item.author)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    Text(host)
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.tertiaryInk)
                        .lineLimit(1)
                    if let latest = item.latestChapter, !latest.isEmpty {
                        Text("最新：\(latest)")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if isSwitchingThis {
                    ProgressView().controlSize(.small)
                } else if !isCurrent {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(switchingID != nil)
    }

    private func latencyBadge(ms: Int) -> some View {
        let label = ms < 1000
            ? "\(ms)ms"
            : String(format: "%.1fs", Double(ms) / 1000.0)
        let fg: Color = ms < 800
            ? ReadingTheme.statusHealthy
            : (ms < 2500 ? ReadingTheme.secondaryInk : ReadingTheme.statusWarning)
        let bg: Color = ms < 800
            ? ReadingTheme.statusHealthy.opacity(0.14)
            : (ms < 2500 ? ReadingTheme.flatCard : ReadingTheme.statusWarning.opacity(0.15))

        return Text(label)
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(bg, in: Capsule())
    }

    private func startSearch() {
        searchTask?.cancel()
        statusMessage = nil
        let targetName = currentBook.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = searchableSources
        guard !targetName.isEmpty, !sources.isEmpty else {
            candidates = []
            filteredOutRawCount = 0
            latenciesMs = [:]
            searchedSourceCount = 0
            totalSearchableSourceCount = sources.count
            isSearching = false
            return
        }

        let generation = UUID()
        searchGeneration = generation
        candidates = []
        filteredOutRawCount = 0
        latenciesMs = [:]
        searchedSourceCount = 0
        totalSearchableSourceCount = sources.count
        isSearching = true

        let targetAuthor = currentBook.author
        let titleQuery = PureReadSearchQuery(keyword: targetName)
        let placeholderAuthors: Set<String> = ["未知", "未知作者", "佚名", "不详", "无", "unknown", "none"]
        let normalizedTargetAuthor: String = {
            let norm = PureReadSearchQuery(keyword: targetAuthor).normalized
            return placeholderAuthors.contains(norm) ? "" : norm
        }()
        let concurrency = container.searchConcurrency
        let sourceService = container.sourceService

        searchTask = Task {
            let stream = sourceService.searchStream(
                keyword: targetName,
                page: 1,
                sources: sources,
                maxConcurrency: concurrency,
                perSourceTimeoutSeconds: 25
            )
            var rawHits: [PureReadSearchResult] = []
            var seenKeys: Set<String> = []
            var measuredLatencies: [String: Int] = [:]
            var completed = 0
            var lastFlush = Date.distantPast
            var flushedCandidateCount = 0

            enum AuthorMatch: Int, Comparable {
                case exact = 0
                case compatible = 1
                case unknown = 2
                case mismatch = 3

                static func < (lhs: Self, rhs: Self) -> Bool {
                    lhs.rawValue < rhs.rawValue
                }
            }

            func evaluateAuthorMatch(_ hitAuthor: String) -> AuthorMatch {
                guard !normalizedTargetAuthor.isEmpty else { return .unknown }
                let normHit = PureReadSearchQuery(keyword: hitAuthor).normalized
                guard !normHit.isEmpty, !placeholderAuthors.contains(normHit) else { return .unknown }
                if normHit == normalizedTargetAuthor {
                    return .exact
                }
                if (normHit.count >= 2 && normalizedTargetAuthor.contains(normHit))
                    || (normalizedTargetAuthor.count >= 2 && normHit.contains(normalizedTargetAuthor)) {
                    return .compatible
                }
                return .mismatch
            }

            func rank(_ hits: [PureReadSearchResult], latencies: [String: Int]) -> [PureReadSearchResult] {
                var matched: [(hit: PureReadSearchResult, relevance: PureReadSearchRelevance, authorMatch: AuthorMatch)] = []
                matched.reserveCapacity(hits.count)

                for hit in hits {
                    // 仅对书名评估关联度（清空作者/简介），避免仅命中作者或简介的无关书混入换源列表
                    let titleOnlyHit = PureReadSearchResult(
                        bookUrl: hit.bookUrl,
                        title: hit.title,
                        author: "",
                        sourceID: hit.sourceID,
                        sourceName: hit.sourceName
                    )
                    let rel = PureReadSearchAggregator<PureReadSearchResult>.evaluateRelevance(
                        hit: titleOnlyHit,
                        query: titleQuery
                    )
                    guard rel.tier == .exactTitle
                        || rel.tier == .titlePrefix
                        || rel.tier == .titleContains
                        || rel.tier == .titleStrongPartial else {
                        continue
                    }
                    let authorMatch = evaluateAuthorMatch(hit.author)
                    if authorMatch == .mismatch {
                        continue
                    }
                    matched.append((hit: hit, relevance: rel, authorMatch: authorMatch))
                }

                // 绝不兜底展示无关书：若无匹配项，直接返回空数组并由空状态提示用户
                return matched.sorted { lhs, rhs in
                    if lhs.relevance.tier != rhs.relevance.tier {
                        return lhs.relevance.tier < rhs.relevance.tier
                    }
                    if lhs.authorMatch != rhs.authorMatch {
                        return lhs.authorMatch < rhs.authorMatch
                    }
                    if lhs.relevance.detailScore != rhs.relevance.detailScore {
                        return lhs.relevance.detailScore > rhs.relevance.detailScore
                    }
                    if lhs.hit.originCount != rhs.hit.originCount {
                        return lhs.hit.originCount > rhs.hit.originCount
                    }
                    let lMs = latencies[lhs.hit.sourceID] ?? Int.max
                    let rMs = latencies[rhs.hit.sourceID] ?? Int.max
                    if lMs != rMs { return lMs < rMs }
                    return lhs.hit.sourceName < rhs.hit.sourceName
                }
                .map(\.hit)
            }

            for await outcome in stream {
                if Task.isCancelled { break }
                completed += 1
                measuredLatencies[outcome.sourceID] = max(1, Int(round(outcome.latencySeconds * 1000)))
                for hit in outcome.payload {
                    let dedupeKey = "\(hit.sourceID)|\(hit.bookUrl)"
                    if seenKeys.insert(dedupeKey).inserted {
                        rawHits.append(hit)
                    }
                }
                let now = Date()
                let shouldCheckFirstBatch = flushedCandidateCount == 0 && !rawHits.isEmpty
                if shouldCheckFirstBatch || now.timeIntervalSince(lastFlush) >= 0.15 {
                    let ranked = rank(rawHits, latencies: measuredLatencies)
                    let firstMatchedArrived = flushedCandidateCount == 0 && !ranked.isEmpty
                    if firstMatchedArrived || now.timeIntervalSince(lastFlush) >= 0.15 {
                        lastFlush = now
                        flushedCandidateCount = ranked.count
                        let filteredOut = max(0, rawHits.count - ranked.count)
                        let snapLatencies = measuredLatencies
                        let snapCompleted = completed
                        await MainActor.run {
                            guard self.searchGeneration == generation else { return }
                            self.candidates = ranked
                            self.filteredOutRawCount = filteredOut
                            self.latenciesMs = snapLatencies
                            self.searchedSourceCount = snapCompleted
                        }
                    }
                }
            }

            if Task.isCancelled {
                await MainActor.run {
                    if self.searchGeneration == generation {
                        self.isSearching = false
                    }
                }
                return
            }
            let finalRanked = rank(rawHits, latencies: measuredLatencies)
            let finalFilteredOut = max(0, rawHits.count - finalRanked.count)
            let finalLatencies = measuredLatencies
            let finalCompleted = completed
            await MainActor.run {
                guard self.searchGeneration == generation else { return }
                self.candidates = finalRanked
                self.filteredOutRawCount = finalFilteredOut
                self.latenciesMs = finalLatencies
                self.searchedSourceCount = finalCompleted
                self.isSearching = false
            }
        }
    }

    private func switchToCandidate(_ item: PureReadSearchResult) async {
        guard let source = container.sources.first(where: { $0.bookSourceUrl == item.sourceID }) else {
            statusMessage = "未找到对应书源配置"
            return
        }
        searchTask?.cancel()
        isSearching = false
        switchingID = item.id
        statusMessage = "正在拉取「\(source.bookSourceName)」目录并校验章节…"
        defer { switchingID = nil }

        do {
            var draft = currentBook
            draft.origin = source.bookSourceUrl
            draft.originName = source.bookSourceName
            draft.bookUrl = item.bookUrl
            draft.tocUrl = item.bookUrl
            if let cover = item.coverURL, !cover.isEmpty, draft.customCoverUrl == nil {
                draft.coverUrl = cover
            }
            if let latest = item.latestChapter, !latest.isEmpty {
                draft.latestChapterTitle = latest
            }

            let newChapters = try await container.sourceService.fetchChapters(book: draft, source: source)
            guard !newChapters.isEmpty else {
                statusMessage = "该书源目录为空，请选择其他书源"
                return
            }

            let matchedIndex = Self.matchChapterIndex(
                oldIndex: currentChapterIndex,
                oldTotal: totalChapters,
                oldTitle: currentChapterTitle,
                newChapters: newChapters
            )

            draft.totalChapters = newChapters.count
            draft.currentChapterIndex = matchedIndex
            draft.currentChapterPosition = 0
            draft.currentChapterTitle = newChapters[matchedIndex].title
            draft.lastReadAt = Date()

            // 先中止旧书源残留的离线下载与后台任务，避免切源后旧任务覆写状态
            await container.prepareForSourceSwitch(oldBookUrl: currentBook.bookUrl)

            // 零丢书事务顺序：先持久化新书与新目录，确认落盘成功后再迁移划线/书签/已读/AI图鉴并删除旧源记录
            try await container.libraryStore.upsertBook(draft)
            try await container.libraryStore.replaceChapters(newChapters, forBookUrl: draft.bookUrl)
            if currentBook.bookUrl != draft.bookUrl {
                await container.migrateBookMetadataAfterSourceSwitch(
                    from: currentBook.bookUrl,
                    to: draft.bookUrl,
                    bookName: draft.name,
                    author: draft.author,
                    newChapters: newChapters
                )
                try? await container.libraryStore.deleteBook(bookUrl: currentBook.bookUrl)
            }
            await container.reloadAll()

            Toast.show("已切换至「\(source.bookSourceName)」")
            onSwitchCompleted(draft, newChapters, matchedIndex)
            dismiss()
        } catch {
            statusMessage = "换源失败：\(error.localizedDescription)"
        }
    }

    /// 智能匹配目标书源章节（复用非隔离预编译匹配器，自动跳过卷标题）。
    nonisolated static func matchChapterIndex(
        oldIndex: Int,
        oldTotal: Int,
        oldTitle: String?,
        newChapters: [PureReadChapter]
    ) -> Int {
        PureReadAppContainer.matchAlternativeChapterIndex(
            oldIndex: oldIndex,
            oldTotal: oldTotal,
            oldTitle: oldTitle,
            newChapters: newChapters
        )
    }
}

// MARK: - 2. 阅读页听书浮窗（悬浮球、播控胶囊、贴边把手）

/// 内侧圆角、贴边平直的耳标形状（靠右停靠圆左上/左下，靠左停靠圆右上/右下）。
private struct PureReadEdgeDockTabShape: Shape {
    let dockTrailing: Bool
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let corners: UIRectCorner = dockTrailing ? [.topLeft, .bottomLeft] : [.topRight, .bottomRight]
        let bezier = UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(bezier.cgPath)
    }
}

struct PureReadReaderFloatingAudioCapsule: View {
    @ObservedObject var audio: PureReadAudioPlaybackController
    let book: PureReadBook
    let isListening: Bool
    let isViewingDifferentPosition: Bool
    let surfaceColor: Color
    let inkColor: Color
    let bottomChromeHeight: CGFloat?
    var footerClearance: CGFloat = 34
    var isVisible: Bool = true
    let idleReturnToken: UUID?
    let onExpandFullScreen: () -> Void
    let onReturnToSpokenPosition: () -> Void
    let onSpeakFromCurrentPage: () -> Void

    @AppStorage("pureread.audioCapsule.isCollapsed") private var isCollapsed = false
    @AppStorage("pureread.aiOrbTrailing") private var dockTrailing = true
    @AppStorage("pureread.aiOrbYRatio") private var yRatio = 0.56
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragDelta: CGSize = .zero
    @State private var bufferSpinnerAngle: Double = 0
    @Environment(\.scenePhase) private var scenePhase

    private var chapterProgress: Double {
        guard !audio.segments.isEmpty else { return 0 }
        return min(1.0, max(0.0, Double(audio.currentSegmentIndex + 1) / Double(audio.segments.count)))
    }

    private var showsReturnBar: Bool {
        isViewingDifferentPosition && bottomChromeHeight == nil
    }

    private var timerLabel: String? {
        if audio.stopAfterCurrentChapter { return "本章末" }
        return audio.sleepMinutesRemaining.map { "\($0)分" }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let isTab = isListening && isCollapsed
            // 球、播控和贴边把手共用同一侧和中心高度。临时避让菜单不改写停靠点。
            let bottom = max(footerClearance + 14 + (showsReturnBar ? 56 : 0), (bottomChromeHeight ?? 0) + 12)
            let maxY = max(28, size.height - bottom - 28)
            let minY = min(maxY, 96)
            let baseY = min(maxY, max(minY, size.height * yRatio))
            let liveY = min(maxY, max(minY, baseY + dragDelta.height))
            let inward = dragDelta.width * (dockTrailing ? -1 : 1)
            let buttonsWidth: CGFloat = (showsReturnBar ? 3 : 4) * 44
            let expandedWidth = buttonsWidth + PRSpacing.xs + 2 * PRSpacing.xxs + (timerLabel == nil ? 0 : 60)
            let controlWidth = isListening ? expandedWidth : 44
            let followX = min(isTab ? 32 : max(0, size.width - controlWidth - 2 * PRSpacing.sm), max(0, inward))
            let switchSideDistance = isListening ? size.width * 0.36 : size.width / 2 - 34

            ZStack(alignment: .bottom) {
                if showsReturnBar {
                    returnBar
                        .id(isCollapsed)
                        .padding(.bottom, footerClearance)
                        .transition(PRMotion.chromeTransition(.bottom, safeAreaInset: geo.safeAreaInsets.bottom, reduceMotion: reduceMotion))
                }

                ZStack(alignment: dockTrailing ? .trailing : .leading) {
                    if isTab {
                        collapsedEdgeTab
                    } else if isListening {
                        expandedCapsule
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8, anchor: dockTrailing ? .trailing : .leading)))
                    } else {
                        Button {
                            isCollapsed = false
                            onSpeakFromCurrentPage()
                        } label: {
                            Image(systemName: "headphones")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(inkColor)
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("听书")
                        .accessibilityIdentifier("reader.audioButton")
                    }
                }
                .background {
                    if !isTab {
                        Capsule()
                            .fill(surfaceColor)
                            .overlay(Capsule().strokeBorder(inkColor.opacity(0.12), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.10), radius: 8, y: 2)
                    }
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .named("readerAudioCapsuleSpace"))
                        .onChanged { dragDelta = $0.translation }
                        .onEnded { value in
                            let dx = value.translation.width * (dockTrailing ? -1 : 1)
                            withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                                if abs(value.translation.height) > 4 {
                                    let finalY = min(maxY, max(minY, baseY + value.translation.height))
                                    yRatio = Double(finalY / max(1, size.height))
                                }
                                if isListening && ((isTab && dx > 24) || (!isTab && dx < -28)) {
                                    PRHaptics.tap()
                                    isCollapsed.toggle()
                                } else if dx > switchSideDistance {
                                    dockTrailing.toggle()
                                }
                                dragDelta = .zero
                            }
                        }
                )
                .padding(.horizontal, isTab ? 0 : PRSpacing.sm)
                .frame(maxWidth: .infinity, alignment: dockTrailing ? .trailing : .leading)
                .position(x: size.width / 2 + (dockTrailing ? -followX : followX), y: liveY)
                .animation(reduceMotion ? nil : PRMotion.standard, value: isListening)
                .animation(reduceMotion ? nil : PRMotion.standard, value: bottomChromeHeight)
                .animation(reduceMotion ? nil : PRMotion.standard, value: showsReturnBar)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .coordinateSpace(name: "readerAudioCapsuleSpace")
        }
    }

    private var returnBar: some View {
        let token = isVisible && scenePhase == .active && audio.isPlaying && dragDelta == .zero
            ? idleReturnToken : nil
        return HStack(spacing: 8) {
            HStack(spacing: 0) {
                Button(action: onReturnToSpokenPosition) {
                    Label("原进度", systemImage: "arrow.uturn.backward")
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                Rectangle().fill(ReadingTheme.onAccent.opacity(0.28)).frame(width: 1, height: 16)
                Button(action: onSpeakFromCurrentPage) {
                    Label("从本页听", systemImage: "headphones")
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
            }
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(ReadingTheme.onAccent)
            .background(ReadingTheme.accentFill, in: Capsule())

            stopButton
                .background(surfaceColor, in: Circle())
                .overlay(Circle().strokeBorder(inkColor.opacity(0.12), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.10), radius: 8, y: 2)
        .padding(.horizontal, 12)
        // 仅浏览操作重置计时。换句不重置，胶囊消失时 SwiftUI 自动取消。
        .task(id: token) {
            guard token != nil else { return }
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, audio.isPlaying else { return }
            onReturnToSpokenPosition()
        }
    }

    private var stopButton: some View {
        Button {
            PRHaptics.tap()
            audio.stop()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(inkColor.opacity(0.75))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("停止朗读")
    }

    private var expandedCapsule: some View {
        HStack(spacing: 0) {
            if !dockTrailing {
                collapseButton
            }

            // 44×44 圆形封面（点击展开全屏沉浸听书）
            Button(action: onExpandFullScreen) {
                PureReadBookCoverView(
                    title: book.name,
                    author: book.author,
                    coverURL: book.resolvedCoverUrl,
                    cornerRadius: 22,
                    showsTitleOverlay: false
                )
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .overlay {
                    Circle().strokeBorder(inkColor.opacity(0.12), lineWidth: 0.5)
                }
            }
            .buttonStyle(.plain)
            .padding(.trailing, PRSpacing.xs)
            .accessibilityLabel("展开沉浸听书")

            // 40×40 圆形播控 + 2pt 进度环（缓冲态为 24% 旋转弧）
            Button {
                PRHaptics.tap()
                audio.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .stroke(inkColor.opacity(0.15), lineWidth: 2)
                    if isVisible && audio.isSynthesizing {
                        Circle()
                            .trim(from: 0, to: 0.24)
                            .stroke(inkColor.opacity(0.82), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(bufferSpinnerAngle))
                            .onAppear {
                                bufferSpinnerAngle = 0
                                guard !reduceMotion else { return }
                                withAnimation(PRMotion.continuousRotation) {
                                    bufferSpinnerAngle = 360
                                }
                            }
                            .onDisappear {
                                bufferSpinnerAngle = 0
                            }
                    } else {
                        Circle()
                            .trim(from: 0, to: max(0.04, chapterProgress))
                            .stroke(inkColor.opacity(0.80), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(inkColor)
                        .offset(x: audio.isPlaying ? 0 : 1)
                }
                .frame(width: 40, height: 40)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audio.isPlaying ? "暂停朗读" : "继续朗读")

            if let timerLabel {
                Button(action: onExpandFullScreen) {
                    Text(timerLabel)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(inkColor.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 60, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if !showsReturnBar {
                stopButton
            }

            if dockTrailing {
                collapseButton
            }
        }
        .padding(.horizontal, PRSpacing.xxs)
        .frame(height: 56)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.floatingAudioCapsule")
    }

    private var collapseButton: some View {
        Button {
            PRHaptics.tap()
            withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                isCollapsed = true
            }
        } label: {
            Image(systemName: dockTrailing ? "chevron.right" : "chevron.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(inkColor.opacity(0.55))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起听书浮窗")
    }

    private var collapsedEdgeTab: some View {
        Button {
            PRHaptics.tap()
            withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                isCollapsed = false
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: dockTrailing ? "chevron.left" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(inkColor.opacity(0.85))
                Circle()
                    .fill(audio.isPlaying ? ReadingTheme.accent : inkColor.opacity(0.32))
                    .frame(width: 4, height: 4)
            }
            .frame(width: 26, height: 48)
            .background(
                surfaceColor,
                in: PureReadEdgeDockTabShape(dockTrailing: dockTrailing, radius: 14)
            )
            .overlay {
                PureReadEdgeDockTabShape(dockTrailing: dockTrailing, radius: 14)
                    .stroke(inkColor.opacity(0.14), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
            .frame(width: 44, alignment: dockTrailing ? .trailing : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开听书浮窗")
    }
}

// MARK: - 3. 阅读器内快捷朗读半浮窗（倍速 / 定时 / 氛围音）

struct PureReadQuickRateHalfSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: PureReadAudioPlaybackController

    private let presets: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("朗读倍速")
                    .font(.headline)
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text(String(format: "%.2f×", audio.speechRate))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)
                Button("完成") { dismiss() }
                    .font(.subheadline.weight(.semibold))
                    .padding(.leading, 8)
            }

            Slider(value: $audio.speechRate, in: 0.5...2.5, step: 0.05)
                .tint(ReadingTheme.accent)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(presets, id: \.self) { rate in
                    let active = abs(audio.speechRate - rate) < 0.03
                    Button {
                        audio.speechRate = rate
                    } label: {
                        Text(String(format: "%.2f×", rate))
                            .font(.subheadline.weight(active ? .semibold : .regular).monospacedDigit())
                            .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(active ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .readingScrollableHalfSheet(fraction: 0.36)
    }
}

struct PureReadQuickTimerHalfSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: PureReadAudioPlaybackController
    @State private var customMinutes: Int = 25

    private let options: [(String, Int?)] = [
        ("关闭定时", nil),
        ("15 分钟后", 15),
        ("30 分钟后", 30),
        ("45 分钟后", 45),
        ("60 分钟后", 60),
        ("90 分钟后", 90)
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Text("定时关闭")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Button("完成") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                }

                VStack(spacing: 8) {
                    if let lastMins = audio.lastSleepTimerMinutes,
                       audio.sleepMinutesRemaining != lastMins {
                        Button {
                            PRHaptics.selection()
                            audio.stopAfterCurrentChapter = false
                            audio.setSleepTimer(minutes: lastMins)
                            Toast.show("已按上次定时设置：\(lastMins) 分钟后停止")
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.subheadline)
                                    .foregroundStyle(ReadingTheme.accent)
                                Text("上次定时 · \(lastMins) 分钟")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.ink)
                                Spacer()
                                Text("一键开启")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ReadingTheme.accent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(ReadingTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        audio.setSleepTimer(minutes: nil)
                        audio.stopAfterCurrentChapter = true
                        Toast.show("将在本章朗读结束后自动停止")
                        dismiss()
                    } label: {
                        HStack {
                            Text("播完本章停止")
                                .font(.subheadline.weight(audio.stopAfterCurrentChapter ? .semibold : .regular))
                                .foregroundStyle(ReadingTheme.ink)
                            Spacer()
                            if audio.stopAfterCurrentChapter {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.accent)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    ForEach(options, id: \.0) { label, mins in
                        let active = !audio.stopAfterCurrentChapter && audio.sleepMinutesRemaining == mins
                        Button {
                            audio.stopAfterCurrentChapter = false
                            audio.setSleepTimer(minutes: mins)
                            dismiss()
                        } label: {
                            HStack {
                                Text(label)
                                    .font(.subheadline.weight(active ? .semibold : .regular))
                                    .foregroundStyle(ReadingTheme.ink)
                                Spacer()
                                if active {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(ReadingTheme.accent)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("自定义时长")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                            Spacer()
                            Text("\(customMinutes) 分钟")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(ReadingTheme.accent)
                        }
                        HStack(spacing: 12) {
                            Slider(
                                value: Binding(
                                    get: { Double(customMinutes) },
                                    set: { customMinutes = max(5, min(180, Int(($0 / 5).rounded()) * 5)) }
                                ),
                                in: 5...180,
                                step: 5
                            )
                            .tint(ReadingTheme.accent)

                            Button("启动") {
                                PRHaptics.selection()
                                audio.stopAfterCurrentChapter = false
                                audio.setSleepTimer(minutes: customMinutes)
                                Toast.show("已定时 \(customMinutes) 分钟后停止")
                                dismiss()
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .tint(ReadingTheme.accent)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(18)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .onAppear {
            if let last = audio.lastSleepTimerMinutes {
                customMinutes = max(5, min(180, last))
            }
        }
        .readingScrollableHalfSheet(fraction: 0.72)
    }
}

struct PureReadQuickAmbientHalfSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var ambient: AmbientNoisePlayer

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("背景氛围音")
                    .font(.headline)
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Button("完成") { dismiss() }
                    .font(.subheadline.weight(.semibold))
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(AmbientSoundKind.allCases) { kind in
                    let active = ambient.kind == kind
                    Button {
                        ambient.setKind(kind)
                        if kind != .off {
                            ambient.startIfEnabled()
                        }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: kind.icon)
                                .font(.title3)
                            Text(kind.title)
                                .font(.caption.weight(active ? .semibold : .regular))
                        }
                        .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(active ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if ambient.kind != .off {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.1").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                    Slider(
                        value: Binding(
                            get: { Double(ambient.volume) },
                            set: { ambient.volume = Float($0) }
                        ),
                        in: 0.05...0.8
                    )
                    .tint(ReadingTheme.accent)
                    Image(systemName: "speaker.wave.3").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .readingScrollableHalfSheet(fraction: 0.48)
        .onDisappear {
            if !UnifiedSpeechAudioEngine.shared.isCoordinatedExternally, ambient.isPlaying {
                ambient.stop()
            }
        }
    }
}

// MARK: - 4. 系统词典与金句卡

struct PureReadDictionarySheet: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ uiViewController: UIReferenceLibraryViewController, context: Context) {}
}

enum PureReadQuoteCardTemplate: String, CaseIterable, Identifiable, Sendable {
    case xuanPaper
    case minimalWhite
    case midnightInk
    case bambooGreen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .xuanPaper: return "素雅宣纸"
        case .minimalWhite: return "极简纯白"
        case .midnightInk: return "深夜墨韵"
        case .bambooGreen: return "青竹护眼"
        }
    }

    var backgroundHex: UInt32 {
        switch self {
        case .xuanPaper: return 0xF7F1E3
        case .minimalWhite: return 0xFFFFFF
        case .midnightInk: return 0x171A20
        case .bambooGreen: return 0xE7F1E7
        }
    }

    var subtleTintHex: UInt32 {
        switch self {
        case .xuanPaper: return 0xEFE5CE
        case .minimalWhite: return 0xF8F8FA
        case .midnightInk: return 0x111318
        case .bambooGreen: return 0xDCEADC
        }
    }

    var borderHex: UInt32 {
        switch self {
        case .xuanPaper: return 0xD8CBB3
        case .minimalWhite: return 0xE6E6E8
        case .midnightInk: return 0x2E3440
        case .bambooGreen: return 0xC2D7C3
        }
    }

    var inkHex: UInt32 {
        switch self {
        case .xuanPaper: return 0x2D241C
        case .minimalWhite: return 0x18181A
        case .midnightInk: return 0xEAE7E0
        case .bambooGreen: return 0x1E3224
        }
    }

    var secondaryInkHex: UInt32 {
        switch self {
        case .xuanPaper: return 0x7A6D5D
        case .minimalWhite: return 0x6E6E73
        case .midnightInk: return 0x979EA8
        case .bambooGreen: return 0x5A7361
        }
    }

    var accentHex: UInt32 {
        switch self {
        case .xuanPaper: return 0xA87C4F
        case .minimalWhite: return 0xC45B3F
        case .midnightInk: return 0xD4AF6A
        case .bambooGreen: return 0x467E5B
        }
    }

    var noteSurfaceHex: UInt32 {
        switch self {
        case .xuanPaper: return 0xEFE6D3
        case .minimalWhite: return 0xF5F5F7
        case .midnightInk: return 0x222630
        case .bambooGreen: return 0xDAE8DA
        }
    }

    var hasDoubleFrame: Bool {
        self == .xuanPaper
    }

    var swatchColor: Color {
        Color(uiColor: Self.uiColor(backgroundHex))
    }

    var swatchAccent: Color {
        Color(uiColor: Self.uiColor(accentHex))
    }

    fileprivate static func uiColor(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

struct PureReadQuoteCardData: Hashable, Identifiable, Sendable {
    let id = UUID()
    let quote: String
    let note: String
    let tags: [String]
    let bookName: String
    let bookAuthor: String
    let chapterTitle: String
    let createdAt: Date

    init(
        quote: String,
        note: String = "",
        tags: [String] = [],
        bookName: String,
        bookAuthor: String = "",
        chapterTitle: String = "",
        createdAt: Date = Date()
    ) {
        self.quote = quote
        self.note = note
        self.tags = tags
        self.bookName = bookName
        self.bookAuthor = bookAuthor
        self.chapterTitle = chapterTitle
        self.createdAt = createdAt
    }

    init(highlight: ReadingHighlight) {
        self.quote = highlight.quote
        self.note = highlight.note
        self.tags = highlight.tags
        self.bookName = highlight.bookName
        self.bookAuthor = highlight.bookAuthor
        self.chapterTitle = highlight.chapterTitle
        self.createdAt = Date(timeIntervalSince1970: TimeInterval(highlight.createdAt) / 1_000.0)
    }

    var trimmedQuote: String {
        quote.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedNote: String {
        note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasNote: Bool {
        !trimmedNote.isEmpty
    }

    var hasChapter: Bool {
        !chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum PureReadQuoteCardRenderer {
    static let logicalWidth: CGFloat = 375
    private static let minimumHeight: CGFloat = 468

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy.MM.dd"
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        return formatter
    }()

    static func render(
        data: PureReadQuoteCardData,
        template: PureReadQuoteCardTemplate,
        showNote: Bool = true,
        showChapter: Bool = true,
        scale: CGFloat = 3.0
    ) -> UIImage {
        let width = logicalWidth
        let outerInset: CGFloat = 18
        let horizontalPadding: CGFloat = 38
        let textWidth = width - horizontalPadding * 2

        let bgColor = PureReadQuoteCardTemplate.uiColor(template.backgroundHex)
        let tintColor = PureReadQuoteCardTemplate.uiColor(template.subtleTintHex)
        let borderColor = PureReadQuoteCardTemplate.uiColor(template.borderHex)
        let inkColor = PureReadQuoteCardTemplate.uiColor(template.inkHex)
        let secondaryColor = PureReadQuoteCardTemplate.uiColor(template.secondaryInkHex)
        let accentColor = PureReadQuoteCardTemplate.uiColor(template.accentHex)
        let noteSurfaceColor = PureReadQuoteCardTemplate.uiColor(template.noteSurfaceHex)

        let quoteText = data.trimmedQuote.isEmpty ? " " : data.trimmedQuote
        let quoteFontSize: CGFloat = quoteText.count > 220 ? 16.5 : 18.5
        let quoteFont = serifFont(size: quoteFontSize, bold: false)
        let quoteParagraph = NSMutableParagraphStyle()
        quoteParagraph.lineSpacing = 10
        quoteParagraph.paragraphSpacing = 8
        quoteParagraph.lineBreakMode = .byWordWrapping
        let quoteAttributed = NSAttributedString(
            string: quoteText,
            attributes: [
                .font: quoteFont,
                .foregroundColor: inkColor,
                .paragraphStyle: quoteParagraph
            ]
        )
        let quoteSize = quoteAttributed.boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).integral.size

        let displaysNote = showNote && data.hasNote
        let noteHorizontalPadding: CGFloat = 14
        let noteInnerWidth = textWidth - noteHorizontalPadding * 2 - 4
        let noteHeaderAttributed = NSAttributedString(
            string: "读后想法",
            attributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: accentColor
            ]
        )
        let noteParagraph = NSMutableParagraphStyle()
        noteParagraph.lineSpacing = 6
        noteParagraph.lineBreakMode = .byWordWrapping
        let noteBodyAttributed = NSAttributedString(
            string: data.trimmedNote,
            attributes: [
                .font: UIFont.systemFont(ofSize: 14, weight: .regular),
                .foregroundColor: inkColor.withAlphaComponent(0.9),
                .paragraphStyle: noteParagraph
            ]
        )
        let noteBodySize = displaysNote
            ? noteBodyAttributed.boundingRect(
                with: CGSize(width: noteInnerWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).integral.size
            : .zero
        let noteBoxHeight: CGFloat = displaysNote ? (12 + 16 + 6 + noteBodySize.height + 12) : 0

        let bookDisplay = data.bookName.isEmpty ? "阅读摘录" : "《\(data.bookName)》"
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineSpacing = 4
        titleParagraph.lineBreakMode = .byWordWrapping
        let bookTitleAttributed = NSAttributedString(
            string: bookDisplay,
            attributes: [
                .font: serifFont(size: 15.5, bold: true),
                .foregroundColor: inkColor,
                .paragraphStyle: titleParagraph
            ]
        )
        let bookTitleSize = bookTitleAttributed.boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).integral.size

        var metaParts: [String] = []
        let author = data.bookAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
        if !author.isEmpty { metaParts.append(author) }
        let chapter = data.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if showChapter && !chapter.isEmpty { metaParts.append(chapter) }
        if !data.tags.isEmpty {
            metaParts.append(data.tags.prefix(3).map { "#\($0)" }.joined(separator: " "))
        }
        let metaText = metaParts.joined(separator: " · ")
        let metaParagraph = NSMutableParagraphStyle()
        metaParagraph.lineSpacing = 3
        metaParagraph.lineBreakMode = .byTruncatingTail
        let metaAttributed = NSAttributedString(
            string: metaText,
            attributes: [
                .font: UIFont.systemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: secondaryColor,
                .paragraphStyle: metaParagraph
            ]
        )
        let metaSize = metaText.isEmpty
            ? .zero
            : metaAttributed.boundingRect(
                with: CGSize(width: textWidth, height: 38),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).integral.size

        let topPadding: CGFloat = 44
        let quoteMarkHeight: CGFloat = 34
        let afterQuoteSpacing: CGFloat = displaysNote ? 22 : 28
        let afterNoteSpacing: CGFloat = displaysNote ? 26 : 0
        let dividerBlockHeight: CGFloat = 24
        let metaTopSpacing: CGFloat = 14
        let metaInternalSpacing: CGFloat = metaText.isEmpty ? 0 : 6
        let colophonTopSpacing: CGFloat = 32
        let colophonHeight: CGFloat = 30
        let bottomPadding: CGFloat = 34

        let naturalHeight = topPadding
            + quoteMarkHeight
            + quoteSize.height
            + afterQuoteSpacing
            + noteBoxHeight
            + afterNoteSpacing
            + dividerBlockHeight
            + metaTopSpacing
            + bookTitleSize.height
            + metaInternalSpacing
            + metaSize.height
            + colophonTopSpacing
            + colophonHeight
            + bottomPadding

        let totalHeight = max(minimumHeight, ceil(naturalHeight))
        let extraBreathing = max(0, totalHeight - naturalHeight)

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: totalHeight), format: format)
        return renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            let canvas = CGRect(x: 0, y: 0, width: width, height: totalHeight)

            // 纸张纵向柔光渐变
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [bgColor.cgColor, tintColor.cgColor] as CFArray,
                locations: [0.0, 1.0]
            ) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: totalHeight),
                    options: []
                )
            } else {
                bgColor.setFill()
                cg.fill(canvas)
            }

            // 出版级边框（宣纸含内层细双线框）
            let outerFrame = canvas.insetBy(dx: outerInset, dy: outerInset)
            borderColor.setStroke()
            let outerPath = UIBezierPath(roundedRect: outerFrame, cornerRadius: 8)
            outerPath.lineWidth = 1.0
            outerPath.stroke()

            if template.hasDoubleFrame {
                let innerFrame = outerFrame.insetBy(dx: 4, dy: 4)
                borderColor.withAlphaComponent(0.65).setStroke()
                let innerPath = UIBezierPath(roundedRect: innerFrame, cornerRadius: 5)
                innerPath.lineWidth = 0.6
                innerPath.stroke()
            }

            // 右上角朱印圆点
            let cornerMarkRect = CGRect(x: width - outerInset - 22, y: outerInset + 14, width: 8, height: 8)
            accentColor.withAlphaComponent(0.28).setFill()
            UIBezierPath(ovalIn: cornerMarkRect).fill()

            var cursorY = topPadding + extraBreathing * 0.25

            // 装饰大引号
            let quoteMark = NSAttributedString(
                string: "“",
                attributes: [
                    .font: UIFont(name: "Georgia-Bold", size: 54) ?? serifFont(size: 54, bold: true),
                    .foregroundColor: accentColor.withAlphaComponent(0.38)
                ]
            )
            quoteMark.draw(at: CGPoint(x: horizontalPadding - 4, y: cursorY - 12))
            cursorY += quoteMarkHeight

            // 正文宋体摘录
            quoteAttributed.draw(in: CGRect(x: horizontalPadding, y: cursorY, width: textWidth, height: quoteSize.height + 4))
            cursorY += quoteSize.height + afterQuoteSpacing

            // 读后想法内嵌卡
            if displaysNote {
                let noteRect = CGRect(x: horizontalPadding, y: cursorY, width: textWidth, height: noteBoxHeight)
                noteSurfaceColor.setFill()
                UIBezierPath(roundedRect: noteRect, cornerRadius: 10).fill()

                let accentBarRect = CGRect(x: noteRect.minX + 10, y: noteRect.minY + 12, width: 3, height: noteRect.height - 24)
                accentColor.withAlphaComponent(0.85).setFill()
                UIBezierPath(roundedRect: accentBarRect, cornerRadius: 1.5).fill()

                let textX = noteRect.minX + 20
                noteHeaderAttributed.draw(at: CGPoint(x: textX, y: noteRect.minY + 11))
                noteBodyAttributed.draw(
                    in: CGRect(
                        x: textX,
                        y: noteRect.minY + 32,
                        width: noteInnerWidth,
                        height: noteBodySize.height + 4
                    )
                )
                cursorY += noteBoxHeight + afterNoteSpacing
            }

            cursorY += extraBreathing * 0.75

            // 居中菱形分隔饰线（— ◆ —）
            let dividerY = cursorY + dividerBlockHeight / 2
            let centerX = width / 2
            let diamondRadius: CGFloat = 3.5

            borderColor.setStroke()
            let leftLine = UIBezierPath()
            leftLine.move(to: CGPoint(x: horizontalPadding, y: dividerY))
            leftLine.addLine(to: CGPoint(x: centerX - 12, y: dividerY))
            leftLine.lineWidth = 0.75
            leftLine.stroke()

            let rightLine = UIBezierPath()
            rightLine.move(to: CGPoint(x: centerX + 12, y: dividerY))
            rightLine.addLine(to: CGPoint(x: width - horizontalPadding, y: dividerY))
            rightLine.lineWidth = 0.75
            rightLine.stroke()

            let diamond = UIBezierPath()
            diamond.move(to: CGPoint(x: centerX, y: dividerY - diamondRadius))
            diamond.addLine(to: CGPoint(x: centerX + diamondRadius, y: dividerY))
            diamond.addLine(to: CGPoint(x: centerX, y: dividerY + diamondRadius))
            diamond.addLine(to: CGPoint(x: centerX - diamondRadius, y: dividerY))
            diamond.close()
            accentColor.withAlphaComponent(0.65).setFill()
            diamond.fill()

            cursorY += dividerBlockHeight + metaTopSpacing

            // 书名与作者/章节
            bookTitleAttributed.draw(
                in: CGRect(x: horizontalPadding, y: cursorY, width: textWidth, height: bookTitleSize.height + 2)
            )
            cursorY += bookTitleSize.height

            if !metaText.isEmpty {
                cursorY += metaInternalSpacing
                metaAttributed.draw(
                    in: CGRect(x: horizontalPadding, y: cursorY, width: textWidth, height: metaSize.height + 2)
                )
            }

            // 底部书牌落款
            let footerY = totalHeight - bottomPadding - colophonHeight
            let footerRule = UIBezierPath()
            footerRule.move(to: CGPoint(x: horizontalPadding, y: footerY))
            footerRule.addLine(to: CGPoint(x: width - horizontalPadding, y: footerY))
            footerRule.lineWidth = 0.5
            borderColor.withAlphaComponent(0.75).setStroke()
            footerRule.stroke()

            let colophonBaselineY = footerY + 12
            let iconConfig = UIImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
            if let bookIcon = UIImage(systemName: "book.closed.fill", withConfiguration: iconConfig)?
                .withTintColor(accentColor.withAlphaComponent(0.85), renderingMode: .alwaysOriginal) {
                bookIcon.draw(in: CGRect(x: horizontalPadding, y: colophonBaselineY + 1, width: 12, height: 12))
            }

            let colophonAttributed = NSAttributedString(
                string: "纯阅",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: secondaryColor
                ]
            )
            colophonAttributed.draw(at: CGPoint(x: horizontalPadding + 17, y: colophonBaselineY))

            let dateText = dateFormatter.string(from: data.createdAt)
            let dateAttributed = NSAttributedString(
                string: dateText,
                attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: secondaryColor.withAlphaComponent(0.82)
                ]
            )
            let dateSize = dateAttributed.size()
            dateAttributed.draw(
                at: CGPoint(x: width - horizontalPadding - dateSize.width, y: colophonBaselineY + 0.5)
            )
        }
    }

    private static func serifFont(size: CGFloat, bold: Bool) -> UIFont {
        if bold {
            if let font = UIFont(name: "STSongti-SC-Bold", size: size) { return font }
            return UIFont.systemFont(ofSize: size, weight: .semibold)
        } else {
            if let font = UIFont(name: "STSongti-SC-Regular", size: size) { return font }
            return UIFont.systemFont(ofSize: size, weight: .regular)
        }
    }
}

@MainActor
private final class PureReadQuoteCardPhotoSaver: NSObject {
    private static var activeSavers: Set<PureReadQuoteCardPhotoSaver> = []
    private let completion: @MainActor (String?) -> Void

    init(completion: @escaping @MainActor (String?) -> Void) {
        self.completion = completion
    }

    func save(_ image: UIImage) {
        Self.activeSavers.insert(self)
        UIImageWriteToSavedPhotosAlbum(
            image,
            self,
            #selector(handleSave(_:didFinishSavingWithError:contextInfo:)),
            nil
        )
    }

    @objc nonisolated private func handleSave(
        _ image: UIImage,
        didFinishSavingWithError error: Error?,
        contextInfo: UnsafeRawPointer?
    ) {
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            Self.activeSavers.remove(self)
            self.completion(message)
        }
    }
}

/// 出版级金句分享卡片页（阅读器与知识库统一使用）：四套典雅模板、所见即所得 3x 高清渲染、保存到相册、系统图片分享与文案复制。
struct PureReadReaderQuoteCardSheet: View {
    private struct ShareableQuoteImage: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    @Environment(\.dismiss) private var dismiss

    let data: PureReadQuoteCardData
    @State private var selectedTemplate: PureReadQuoteCardTemplate = .xuanPaper
    @State private var showNote = true
    @State private var showChapter = true
    @State private var previewImage: UIImage? = nil
    @State private var shareItem: ShareableQuoteImage? = nil
    @State private var isSavingPhoto = false

    init(data: PureReadQuoteCardData) {
        self.data = data
    }

    init(highlight: ReadingHighlight) {
        self.data = PureReadQuoteCardData(highlight: highlight)
    }

    init(
        bookName: String,
        author: String,
        chapterTitle: String,
        quote: String,
        note: String = ""
    ) {
        self.data = PureReadQuoteCardData(
            quote: quote,
            note: note,
            bookName: bookName,
            bookAuthor: author,
            chapterTitle: chapterTitle
        )
    }

    private var renderKey: String {
        "\(selectedTemplate.rawValue)|\(showNote)|\(showChapter)|\(data.quote.hashValue)|\(data.note.hashValue)"
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 20) {
                        cardPreview
                            .padding(.top, 16)
                            .padding(.horizontal, 20)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 20)
                }
                .background(ReadingTheme.flatCard.opacity(0.45))

                controlPanel
            }
            .navigationTitle("金句分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let authorPrefix = data.bookAuthor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? ""
                            : "\(data.bookAuthor) "
                        let chapterSuffix = (showChapter && data.hasChapter) ? " · \(data.chapterTitle)" : ""
                        let noteSuffix = (showNote && data.hasNote) ? "\n\n想法：\(data.trimmedNote)" : ""
                        let formatted = "「\(data.trimmedQuote)」\(noteSuffix)\n—— \(authorPrefix)《\(data.bookName)》\(chapterSuffix)"
                        UIPasteboard.general.string = formatted
                        Toast.show("已复制金句文案")
                    } label: {
                        Label("复制文案", systemImage: "doc.on.doc")
                    }
                }
            }
            .onAppear { refreshPreview() }
            .onChange(of: renderKey) { _ in refreshPreview() }
            .sheet(item: $shareItem) { item in
                PureReadActivityShareSheet(items: [item.image])
            }
        }
    }

    private var cardPreview: some View {
        Group {
            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 18, y: 8)
                    .accessibilityLabel("金句卡片预览：\(data.trimmedQuote)，出自\(data.bookName)，模板\(selectedTemplate.title)")
            } else {
                ProgressView()
                    .frame(width: 300, height: 380)
            }
        }
    }

    private var controlPanel: some View {
        VStack(spacing: 14) {
            Divider()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(PureReadQuoteCardTemplate.allCases) { template in
                        let selected = selectedTemplate == template
                        Button {
                            withAnimation(PRMotion.snappy) {
                                selectedTemplate = template
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(template.swatchColor)
                                    .frame(width: 20, height: 20)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(template.swatchAccent, lineWidth: 1.5)
                                    }
                                Text(template.title)
                                    .font(.subheadline.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(ReadingTheme.ink)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                selected ? ReadingTheme.accentSoft : ReadingTheme.flatCard,
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        selected ? ReadingTheme.accent : ReadingTheme.separator,
                                        lineWidth: selected ? 1.5 : 0.75
                                    )
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }

            if data.hasNote || data.hasChapter {
                HStack(spacing: 10) {
                    if data.hasNote {
                        toggleChip(title: "显示想法", isOn: $showNote)
                    }
                    if data.hasChapter {
                        toggleChip(title: "显示章节", isOn: $showChapter)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
            }

            HStack(spacing: 12) {
                Button {
                    saveToPhotoLibrary()
                } label: {
                    Label(isSavingPhoto ? "正在保存…" : "保存到相册", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .readingSecondaryButtonStyle()
                .disabled(isSavingPhoto)

                Button {
                    shareItem = ShareableQuoteImage(image: highResCardImage())
                } label: {
                    Label("分享图片", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .readingProminentButtonStyle()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .background(ReadingTheme.canvas)
    }

    private func toggleChip(title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isOn.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(isOn.wrappedValue ? ReadingTheme.accent : ReadingTheme.secondaryInk)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ReadingTheme.flatCard, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func refreshPreview() {
        previewImage = PureReadQuoteCardRenderer.render(
            data: data,
            template: selectedTemplate,
            showNote: showNote,
            showChapter: showChapter,
            scale: 2.0
        )
    }

    private func highResCardImage() -> UIImage {
        PureReadQuoteCardRenderer.render(
            data: data,
            template: selectedTemplate,
            showNote: showNote,
            showChapter: showChapter,
            scale: 3.0
        )
    }

    private func saveToPhotoLibrary() {
        guard !isSavingPhoto else { return }
        isSavingPhoto = true
        let image = highResCardImage()
        let saver = PureReadQuoteCardPhotoSaver { errorMessage in
            isSavingPhoto = false
            if let errorMessage {
                Toast.show("保存失败：\(errorMessage)", kind: .warning)
            } else {
                Toast.show("已保存到相册")
            }
        }
        saver.save(image)
    }
}

// MARK: - EPUB 内联插图全屏缩放灯箱（1x–4x 捏合/双击缩放 + 夜间柔光防刺眼开关）

struct PureReadImageLightboxOverlay: View {
    let image: UIImage
    let caption: String
    let defaultSoftenInDark: Bool
    let onClose: () -> Void

    @State private var scale: CGFloat = 1.0
    @State private var liveMagnification: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var liveDrag: CGSize = .zero
    @State private var softenBrightness: Bool = false

    private var effectiveScale: CGFloat {
        min(4.0, max(1.0, scale * liveMagnification))
    }

    /// 过滤空串与内部图片文件名（如 img_001.png），仅展示有意义的插图说明。
    private var displayCaption: String? {
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let imageExtensions = [".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".svg", ".heic", ".avif", ".tif", ".tiff"]
        let looksLikeInternalFilename = imageExtensions.contains(where: { lower.hasSuffix($0) })
            && !trimmed.contains(" ")
            && trimmed.unicodeScalars.allSatisfy { $0.isASCII }
        return looksLikeInternalFilename ? nil : trimmed
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.95)
                .ignoresSafeArea()
                .onTapGesture {
                    if effectiveScale <= 1.02 {
                        onClose()
                    }
                }

            GeometryReader { geo in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .brightness(softenBrightness ? -0.18 : 0)
                    .scaleEffect(effectiveScale)
                    .offset(
                        x: offset.width + liveDrag.width,
                        y: offset.height + liveDrag.height
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                liveMagnification = value
                            }
                            .onEnded { value in
                                let next = min(4.0, max(1.0, scale * value))
                                withAnimation(PRMotion.snappy) {
                                    scale = next
                                    liveMagnification = 1.0
                                    if next <= 1.02 {
                                        scale = 1.0
                                        offset = .zero
                                    }
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard effectiveScale > 1.02 else { return }
                                liveDrag = value.translation
                            }
                            .onEnded { value in
                                guard effectiveScale > 1.02 else {
                                    liveDrag = .zero
                                    return
                                }
                                let maxX = geo.size.width * (effectiveScale - 1) * 0.5
                                let maxY = geo.size.height * (effectiveScale - 1) * 0.5
                                let clampedX = min(maxX, max(-maxX, offset.width + value.translation.width))
                                let clampedY = min(maxY, max(-maxY, offset.height + value.translation.height))
                                withAnimation(PRMotion.snappy) {
                                    offset = CGSize(width: clampedX, height: clampedY)
                                    liveDrag = .zero
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(PRMotion.snappy) {
                            if scale > 1.2 {
                                scale = 1.0
                                offset = .zero
                            } else {
                                scale = 2.4
                            }
                        }
                    }
            }

            VStack {
                HStack(spacing: 12) {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭插图预览")

                    if let visibleCaption = displayCaption {
                        Text(visibleCaption)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                    }

                    Spacer()

                    if effectiveScale > 1.05 {
                        Button {
                            withAnimation(PRMotion.snappy) {
                                scale = 1.0
                                offset = .zero
                            }
                        } label: {
                            Text(String(format: "%.1fx", effectiveScale))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        withAnimation(PRMotion.snappy) {
                            softenBrightness.toggle()
                        }
                    } label: {
                        Label(softenBrightness ? "已柔光" : "夜间柔光", systemImage: softenBrightness ? "moon.fill" : "sun.max")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                softenBrightness ? ReadingTheme.coral.opacity(0.76) : Color.white.opacity(0.16),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                Text("双指缩放（1x–4x）· 双击快速放大")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.bottom, 20)
            }
        }
        .onAppear {
            softenBrightness = defaultSoftenInDark
        }
        .transition(.opacity)
    }
}

// MARK: - 半屏/全屏通用段评抽屉（完全书源无关）

struct PureReadParagraphCommentSheetRequest: Identifiable, Hashable {
    var id: String { "\(chapter.url)|\(badge.paragraphKey)" }
    let badge: PureReadParagraphCommentBadge
    let paragraphText: String
    let chapter: PureReadChapter
    let book: PureReadBook
    let source: PureReadBookSource
}

struct PureReadParagraphCommentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var container: PureReadAppContainer

    let request: PureReadParagraphCommentSheetRequest

    @State private var selectedSort: PureReadParagraphCommentSort = .hot
    @State private var comments: [PureReadParagraphComment] = []
    @State private var totalCount: Int = 0
    @State private var displayQuote: String = ""
    @State private var expandQuote = false
    @State private var hasMore = false
    @State private var nextCursor: String? = nil
    @State private var nextPage = 1
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String? = nil
    @State private var expandedReplyCommentIDs: Set<String> = []

    private var isWholeChapterReview: Bool {
        request.badge.paragraphKey == "__chapter__"
    }

    private var supportedSorts: [PureReadParagraphCommentSort] {
        let configured = request.source.ruleParaComments?.supportedSorts ?? [.hot, .latest]
        return configured.isEmpty ? [.hot, .latest] : configured
    }

    private var accentColor: Color {
        colorScheme == .dark
            ? Color(red: 1.00, green: 0.56, blue: 0.34)
            : Color(red: 0.90, green: 0.39, blue: 0.16)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.45)
            quoteHeaderCard
            sortToolbar
            Divider().opacity(0.35)
            contentArea
        }
        .background(ReadingTheme.surface.ignoresSafeArea())
        .task(id: selectedSort) {
            await loadFirstPage(forceRefresh: false)
        }
        .onAppear {
            totalCount = request.badge.count
            displayQuote = request.paragraphText
            if !supportedSorts.contains(selectedSort), let first = supportedSorts.first {
                selectedSort = first
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(isWholeChapterReview ? "本章热评" : "段评")
                    .font(.headline)
                    .foregroundStyle(ReadingTheme.ink)
                if totalCount > 0 {
                    Text("\(totalCount) 条")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(ReadingTheme.flatCard, in: Capsule())
                }
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.72))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭段评")
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var quoteHeaderCard: some View {
        let quoteText = displayQuote.trimmingCharacters(in: .whitespacesAndNewlines)
        return Group {
            if !quoteText.isEmpty {
                Button {
                    withAnimation(PRMotion.snappy) {
                        expandQuote.toggle()
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(accentColor.opacity(0.75))
                            .frame(width: 3)
                            .padding(.vertical, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(quoteText)
                                .font(.footnote)
                                .foregroundStyle(ReadingTheme.ink.opacity(0.76))
                                .lineSpacing(3)
                                .lineLimit(expandQuote ? nil : 2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if quoteText.count > 44 {
                                Text(expandQuote ? "收起原文" : "展开原文")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.85))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 6)
            }
        }
    }

    private var sortToolbar: some View {
        HStack {
            Text(selectedSort == .hot ? "热门想法" : "最新想法")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
            Spacer()
            if supportedSorts.count > 1 {
                HStack(spacing: 2) {
                    ForEach(supportedSorts, id: \.self) { sort in
                        let active = selectedSort == sort
                        Button {
                            guard selectedSort != sort else { return }
                            PRHaptics.tap()
                            selectedSort = sort
                        } label: {
                            Text(sort.displayName)
                                .font(.caption.weight(active ? .semibold : .regular))
                                .foregroundStyle(active ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    active ? ReadingTheme.surface : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(ReadingTheme.flatCard, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var contentArea: some View {
        if isLoading && comments.isEmpty {
            VStack(spacing: 12) {
                Spacer(minLength: 48)
                ProgressView()
                    .tint(accentColor)
                Text("正在加载段评…")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, comments.isEmpty {
            VStack(spacing: 12) {
                Spacer(minLength: 48)
                Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                    .font(.system(size: 32))
                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.6))
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button {
                    Task { await loadFirstPage(forceRefresh: true) }
                } label: {
                    Text("重试")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .background(accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if comments.isEmpty {
            VStack(spacing: 10) {
                Spacer(minLength: 48)
                Image(systemName: "text.bubble")
                    .font(.system(size: 30))
                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.55))
                Text("这一段暂时还没有评论")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(comments) { item in
                        commentRow(item)
                        Divider()
                            .opacity(0.28)
                            .padding(.leading, 56)
                    }
                    footerLoadMoreView
                }
                .padding(.bottom, 20)
            }
        }
    }

    private func commentRow(_ item: PureReadParagraphComment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            commentAvatar(name: item.authorName, urlString: item.authorAvatarURL)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(item.authorName)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink.opacity(0.78))
                        .lineLimit(1)

                    ForEach(item.authorBadges.prefix(2), id: \.self) { tag in
                        let isAuthor = tag == "作者"
                        Text(tag)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isAuthor ? accentColor : ReadingTheme.secondaryInk)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                isAuthor ? accentColor.opacity(0.14) : ReadingTheme.flatCard,
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 3) {
                        Image(systemName: "hand.thumbsup")
                            .font(.system(size: 11))
                        if item.likeCount > 0 {
                            Text(Self.formatCompactCount(item.likeCount))
                                .font(.caption2.monospacedDigit())
                        }
                    }
                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.85))
                }

                if !item.content.isEmpty {
                    Text(item.content)
                        .font(.system(size: 15))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = item.content
                                Toast.show("已复制评论")
                            } label: {
                                Label("复制评论", systemImage: "doc.on.doc")
                            }
                        }
                }

                if !item.imageURLs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(item.imageURLs.prefix(4), id: \.self) { urlStr in
                                if let url = URL(string: urlStr) {
                                    AsyncImage(url: url) { phase in
                                        switch phase {
                                        case .success(let image):
                                            image
                                                .resizable()
                                                .scaledToFill()
                                        default:
                                            Rectangle().fill(ReadingTheme.flatCard)
                                        }
                                    }
                                    .frame(width: 88, height: 88)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }

                HStack(spacing: 10) {
                    if let tsText = Self.formatTime(display: item.timeDisplay, timestamp: item.createdAt) {
                        Text(tsText)
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.8))
                    }
                    if item.replyCount > 0 {
                        Text("\(item.replyCount) 条回复")
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.85))
                    }
                    if item.hasAuthorLike {
                        Text("作者赞过")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(accentColor.opacity(0.11), in: Capsule())
                    }
                }
                .padding(.top, 1)

                if !item.topReplies.isEmpty {
                    let isExpanded = expandedReplyCommentIDs.contains(item.id)
                    let visibleReplies = isExpanded ? item.topReplies : Array(item.topReplies.prefix(3))
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(visibleReplies) { reply in
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("\(reply.authorName)：")
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(ReadingTheme.ink.opacity(0.75))
                                + Text(reply.content)
                                    .font(.caption)
                                    .foregroundColor(ReadingTheme.ink.opacity(0.88))
                            }
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        if item.topReplies.count > 3 {
                            Button {
                                if isExpanded {
                                    expandedReplyCommentIDs.remove(item.id)
                                } else {
                                    expandedReplyCommentIDs.insert(item.id)
                                }
                            } label: {
                                Text(isExpanded ? "收起回复" : "展开全部 \(item.topReplies.count) 条回复")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(accentColor.opacity(0.9))
                                    .padding(.top, 1)
                            }
                            .buttonStyle(.plain)
                        } else if item.replyCount > item.topReplies.count {
                            Text("共 \(item.replyCount) 条回复")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(accentColor.opacity(0.88))
                                .padding(.top, 1)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func commentAvatar(name: String, urlString: String?) -> some View {
        let initial = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
        let fallbackColor = Self.avatarColor(for: name)
        let placeholder = ZStack {
            Circle().fill(fallbackColor.opacity(0.18))
            Text(initial.isEmpty ? "书" : initial)
                .font(.caption.weight(.semibold))
                .foregroundStyle(fallbackColor)
        }
        if let urlString, let url = URL(string: urlString) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    placeholder
                }
            }
            .frame(width: 30, height: 30)
            .clipShape(Circle())
        } else {
            placeholder.frame(width: 30, height: 30)
        }
    }

    @ViewBuilder
    private var footerLoadMoreView: some View {
        if hasMore {
            HStack(spacing: 8) {
                if isLoadingMore {
                    ProgressView().scaleEffect(0.85)
                    Text("正在加载更多…")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                } else {
                    Button {
                        Task { await loadNextPage() }
                    } label: {
                        Text("加载更多段评")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(ReadingTheme.flatCard, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .onAppear {
                if !isLoadingMore {
                    Task { await loadNextPage() }
                }
            }
        } else {
            Text("已显示全部段评 · 当前为只读浏览")
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.75))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }

    private func loadFirstPage(forceRefresh: Bool) async {
        isLoading = true
        errorMessage = nil
        hasMore = false
        nextCursor = nil
        nextPage = 1
        do {
            let page = try await container.sourceService.fetchParagraphComments(
                chapter: request.chapter,
                book: request.book,
                source: request.source,
                paragraphKey: request.badge.paragraphKey,
                sort: selectedSort,
                cursor: nil,
                page: 1,
                forceRefresh: forceRefresh
            )
            comments = page.comments
            if page.totalCount > 0 { totalCount = page.totalCount }
            if let q = page.paragraphQuote?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                displayQuote = q
            }
            hasMore = page.hasMore
            nextCursor = page.nextCursor
            nextPage = 2
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadNextPage() async {
        guard hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await container.sourceService.fetchParagraphComments(
                chapter: request.chapter,
                book: request.book,
                source: request.source,
                paragraphKey: request.badge.paragraphKey,
                sort: selectedSort,
                cursor: nextCursor,
                page: nextPage
            )
            let existingIDs = Set(comments.map(\.id))
            let appended = page.comments.filter { !existingIDs.contains($0.id) }
            comments.append(contentsOf: appended)
            hasMore = page.hasMore && !appended.isEmpty
            nextCursor = page.nextCursor
            nextPage += 1
        } catch {
            Toast.show("加载更多失败：\(error.localizedDescription)")
        }
    }

    private static func formatCompactCount(_ count: Int) -> String {
        if count >= 10_000 {
            let v = Double(count) / 10_000.0
            return String(format: "%.1fw", v).replacingOccurrences(of: ".0w", with: "w")
        }
        if count >= 1_000 {
            let v = Double(count) / 1_000.0
            return String(format: "%.1fk", v).replacingOccurrences(of: ".0k", with: "k")
        }
        return "\(count)"
    }

    private static func formatTime(display: String?, timestamp: Int?) -> String? {
        if let display, !display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return display
        }
        guard let timestamp, timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let delta = Int(Date().timeIntervalSince(date))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(delta / 60)分钟前" }
        if delta < 86_400 { return "\(delta / 3600)小时前" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        let cal = Calendar.current
        fmt.dateFormat = cal.isDate(date, equalTo: Date(), toGranularity: .year) ? "MM-dd" : "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    private static func avatarColor(for name: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.88, green: 0.42, blue: 0.24),
            Color(red: 0.24, green: 0.56, blue: 0.82),
            Color(red: 0.30, green: 0.64, blue: 0.46),
            Color(red: 0.62, green: 0.42, blue: 0.78),
            Color(red: 0.76, green: 0.54, blue: 0.20),
        ]
        let hash = abs(name.hashValue)
        return palette[hash % palette.count]
    }
}

// MARK: - 书籍封面页（第 0 页）

struct PureReadBookCoverPageView: View {
    let book: PureReadBook
    let totalChapters: Int
    let currentChapterIndex: Int
    let themeBackground: Color
    let themeText: Color
    let onStartReading: () -> Void
    let onCloseReader: () -> Void

    @State private var expandIntro = false

    var body: some View {
        ZStack {
            themeBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button {
                        onCloseReader()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(themeText.opacity(0.75))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回书架")

                    Spacer()

                    Text("封面页")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(themeText.opacity(0.5))

                    Spacer()

                    Button {
                        onStartReading()
                    } label: {
                        Text("进入正文")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 20) {
                        PureReadBookCoverView(
                            title: book.name,
                            author: book.author,
                            coverURL: book.resolvedCoverUrl,
                            cornerRadius: 10
                        )
                        .frame(width: 148, height: 204)
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 10)
                        .padding(.top, 20)

                        VStack(spacing: 8) {
                            Text(book.name)
                                .font(.system(.title2, design: .serif).weight(.bold))
                                .foregroundStyle(themeText)
                                .multilineTextAlignment(.center)
                                .onLongPressGesture {
                                    UIPasteboard.general.string = book.name
                                    PRHaptics.selection()
                                    Toast.show("已复制书名")
                                }

                            let authorText = book.author.isEmpty ? "佚名" : book.author
                            Text(authorText)
                                .font(.subheadline)
                                .foregroundStyle(themeText.opacity(0.68))

                            HStack(spacing: 8) {
                                if let cat = book.category, !cat.isEmpty {
                                    coverMetaTag(cat)
                                }
                                if totalChapters > 0 {
                                    coverMetaTag("共 \(totalChapters) 章")
                                }
                                if let wc = book.wordCount, !wc.isEmpty {
                                    coverMetaTag(wc)
                                }
                                coverMetaTag(book.isLocal ? "本地书籍" : (book.originName.isEmpty ? "在线书源" : book.originName))
                            }
                            .padding(.top, 2)
                        }

                        if let intro = book.intro?.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("内容简介")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(themeText.opacity(0.55))
                                Text(intro)
                                    .font(.subheadline)
                                    .foregroundStyle(themeText.opacity(0.84))
                                    .lineSpacing(6)
                                    .lineLimit(expandIntro ? nil : 5)
                                if intro.count > 120 {
                                    Button(expandIntro ? "收起简介" : "展开全部") {
                                        withAnimation(PRMotion.snappy) { expandIntro.toggle() }
                                    }
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ReadingTheme.accent)
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(themeText.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        Button {
                            PRHaptics.tap(intensity: 0.7)
                            onStartReading()
                        } label: {
                            HStack(spacing: 6) {
                                Text(currentChapterIndex > 0 ? "继续阅读 · 第 \(currentChapterIndex + 1) 章" : "开始阅读")
                                    .font(.subheadline.weight(.semibold))
                                Image(systemName: "arrow.right")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(ReadingTheme.canvas)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(ReadingTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(PureReadPressStyle())
                        .padding(.top, 4)

                        Text("向左滑动即可进入正文 · 长按书名可复制")
                            .font(.caption2)
                            .foregroundStyle(themeText.opacity(0.42))
                            .padding(.bottom, 24)
                    }
                    .padding(.horizontal, 26)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { val in
                    if val.translation.width < -50 && abs(val.translation.width) > abs(val.translation.height) * 1.25 {
                        onStartReading()
                    }
                }
        )
    }

    private func coverMetaTag(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(themeText.opacity(0.66))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(themeText.opacity(0.07), in: Capsule())
    }
}

// MARK: - 书尾完结仪式页（BookEnd）

struct PureReadBookEndRitualView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let totalChapters: Int
    let highlightCount: Int
    let bookmarkCount: Int
    let themeBackground: Color
    let themeText: Color
    let onOpenAICompletion: (() -> Void)?
    let onReturnToBookshelf: () -> Void

    @State private var bookTotalSeconds: Int = 0
    @State private var bookTotalWords: Int = 0
    @State private var isMarkedFinished: Bool = false
    @State private var reviewDraft: String = ""
    @State private var didSaveReview: Bool = false
    @State private var didTrimCache: Bool = false
    @State private var sharePosterImage: UIImage? = nil
    @State private var showPosterShare = false

    private var formattedDuration: String {
        let mins = max(1, bookTotalSeconds / 60)
        if mins >= 60 {
            return "\(mins / 60) 小时 \(mins % 60) 分"
        }
        return "\(mins) 分钟"
    }

    private var formattedWords: String {
        if bookTotalWords >= 10_000 {
            return String(format: "%.1f 万字", Double(bookTotalWords) / 10_000.0)
        }
        if bookTotalWords > 0 {
            return "\(bookTotalWords) 字"
        }
        return "\(max(1, totalChapters)) 章"
    }

    var body: some View {
        ZStack {
            themeBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                                .font(.caption.weight(.semibold))
                            Text("回正文")
                                .font(.subheadline)
                        }
                        .foregroundStyle(themeText.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        onReturnToBookshelf()
                    } label: {
                        Text("返回书架")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 20) {
                        VStack(spacing: 12) {
                            PureReadBookCoverView(
                                title: book.name,
                                author: book.author,
                                coverURL: book.resolvedCoverUrl,
                                cornerRadius: 8
                            )
                            .frame(width: 96, height: 132)
                            .shadow(color: .black.opacity(0.16), radius: 12, y: 6)

                            Text("全书完")
                                .font(.caption.weight(.semibold))
                                .tracking(4)
                                .foregroundStyle(ReadingTheme.coral)

                            Text("恭喜读完《\(book.name)》")
                                .font(.system(.title3, design: .serif).weight(.bold))
                                .foregroundStyle(themeText)
                                .multilineTextAlignment(.center)

                            if !book.author.isEmpty {
                                Text(book.author)
                                    .font(.caption)
                                    .foregroundStyle(themeText.opacity(0.62))
                            }
                        }
                        .padding(.top, 12)

                        HStack(spacing: 0) {
                            statCell(value: bookTotalSeconds > 0 ? formattedDuration : "已读完", label: "累计阅读")
                            Divider().frame(height: 30)
                            statCell(value: formattedWords, label: bookTotalWords > 0 ? "阅读字数" : "全书体量")
                            Divider().frame(height: 30)
                            statCell(value: "\(highlightCount + bookmarkCount)", label: "划线与书签")
                        }
                        .padding(.vertical, 14)
                        .background(themeText.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("写一句读后感", systemImage: "square.and.pencil")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(themeText)
                                Spacer()
                                if didSaveReview {
                                    Text("已存入笔记")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(ReadingTheme.statusHealthy)
                                }
                            }
                            TextField("记录读完此刻的心情或一句话书评…", text: $reviewDraft)
                                .font(.subheadline)
                                .padding(10)
                                .background(themeText.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            HStack {
                                Spacer()
                                Button("存为本书结语笔记") {
                                    Task { await saveFinishReviewNote() }
                                }
                                .font(.caption.weight(.semibold))
                                .disabled(reviewDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(14)
                        .background(themeText.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                        VStack(spacing: 10) {
                            Button {
                                PRHaptics.selection()
                                sharePosterImage = renderFinishPoster()
                                showPosterShare = sharePosterImage != nil
                            } label: {
                                Label("生成读完纪念海报", systemImage: "photo.on.rectangle.angled")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.canvas)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(ReadingTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(PureReadPressStyle())

                            HStack(spacing: 10) {
                                Button {
                                    Task { await markBookFinished() }
                                } label: {
                                    Label(isMarkedFinished ? "已标记读完" : "标记已读完", systemImage: isMarkedFinished ? "checkmark.circle.fill" : "checkmark.circle")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isMarkedFinished ? ReadingTheme.statusHealthy : themeText)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(themeText.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(isMarkedFinished)

                                Button {
                                    Task {
                                        let allIndices = Set(0..<max(0, totalChapters))
                                        let result = await container.chapterCacheStore.removeReadDownloads(
                                            bookUrl: book.bookUrl,
                                            readIndices: allIndices,
                                            currentChapterIndex: max(0, totalChapters) + 1
                                        )
                                        didTrimCache = true
                                        if result.removedCount > 0 {
                                            let mb = Double(result.freedBytes) / 1_048_576.0
                                            Toast.show(String(format: "已清理 %d 章缓存，释放 %.1f MB（保留笔记与书签）", result.removedCount, mb))
                                        } else {
                                            Toast.show("本书当前暂无可清理的已下载章节缓存")
                                        }
                                    }
                                } label: {
                                    Label(didTrimCache ? "缓存已瘦身" : "瘦身本书缓存", systemImage: didTrimCache ? "checkmark" : "sparkles.rectangle.stack")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(didTrimCache ? ReadingTheme.statusHealthy : themeText)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(themeText.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(didTrimCache)
                            }

                            if let onOpenAICompletion {
                                Button {
                                    dismiss()
                                    onOpenAICompletion()
                                } label: {
                                    Label("查看 AI 全书解读", systemImage: "sparkles")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(ReadingTheme.companionBlue)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(ReadingTheme.companionChip.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.bottom, 32)
                    }
                    .padding(.horizontal, 22)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .sheet(isPresented: $showPosterShare) {
            if let img = sharePosterImage {
                PureReadActivityShareSheet(items: [img])
            }
        }
        .task {
            isMarkedFinished = (book.status == .finished)
            let snap = await container.statsStore.snapshot()
            if let entry = snap.topBooks.first(where: { $0.bookUrl == book.bookUrl }) {
                bookTotalSeconds = entry.totalSeconds
                bookTotalWords = entry.totalWords
            }
        }
    }

    private func statCell(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(themeText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.caption2)
                .foregroundStyle(themeText.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
    }

    private func markBookFinished() async {
        var updated = book
        updated.status = .finished
        updated.lastReadAt = Date()
        await container.upsertBook(updated)
        isMarkedFinished = true
        Toast.show("已将《\(book.name)》标记为已读完")
    }

    private func saveFinishReviewNote() async {
        let trimmed = reviewDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let hl = ReadingHighlight(
            bookUrl: book.bookUrl,
            bookName: book.name,
            bookAuthor: book.author,
            chapterIndex: max(0, totalChapters - 1),
            chapterTitle: "全书完结感言",
            startOffset: 0,
            length: 0,
            quote: "《\(book.name)》读完纪念",
            note: trimmed,
            tags: ["读完感言"],
            color: .amber,
            style: .marker
        )
        try? await container.highlightStore.upsert(hl)
        didSaveReview = true
        reviewDraft = ""
        Toast.show("已保存读后感至笔记与摘录")
    }

    private func renderFinishPoster() -> UIImage? {
        let size = CGSize(width: 720, height: 1020)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            UIColor(red: 0.97, green: 0.95, blue: 0.91, alpha: 1).setFill()
            ctx.fill(rect)

            let border = UIBezierPath(roundedRect: rect.insetBy(dx: 36, dy: 36), cornerRadius: 20)
            UIColor(red: 0.16, green: 0.16, blue: 0.16, alpha: 0.15).setStroke()
            border.lineWidth = 1.5
            border.stroke()

            let ink = UIColor(red: 0.14, green: 0.14, blue: 0.14, alpha: 1)
            let muted = UIColor(red: 0.42, green: 0.41, blue: 0.39, alpha: 1)
            let accent = UIColor(red: 0.76, green: 0.32, blue: 0.24, alpha: 1)

            let centerPara = NSMutableParagraphStyle()
            centerPara.alignment = .center
            centerPara.lineSpacing = 8

            let tagAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: accent,
                .kern: 6,
                .paragraphStyle: centerPara
            ]
            NSString(string: "完 结 纪 念").draw(in: CGRect(x: 64, y: 110, width: size.width - 128, height: 40), withAttributes: tagAttr)

            let titleFont = UIFont(name: "Songti SC", size: 46) ?? UIFont.boldSystemFont(ofSize: 42)
            let titleAttr: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: ink,
                .paragraphStyle: centerPara
            ]
            NSString(string: "《\(book.name)》").draw(in: CGRect(x: 72, y: 185, width: size.width - 144, height: 150), withAttributes: titleAttr)

            let authorAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 24, weight: .regular),
                .foregroundColor: muted,
                .paragraphStyle: centerPara
            ]
            if !book.author.isEmpty {
                NSString(string: book.author).draw(in: CGRect(x: 72, y: 340, width: size.width - 144, height: 40), withAttributes: authorAttr)
            }

            let summaryLines = [
                "阅读时长：\(bookTotalSeconds > 0 ? formattedDuration : "已完结")",
                "全书体量：\(formattedWords)",
                "沉淀记录：\(highlightCount) 条划线 · \(bookmarkCount) 个书签"
            ].joined(separator: "\n")
            let summaryAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 24, weight: .medium),
                .foregroundColor: ink.withAlphaComponent(0.85),
                .paragraphStyle: centerPara
            ]
            NSString(string: summaryLines).draw(in: CGRect(x: 80, y: 450, width: size.width - 160, height: 180), withAttributes: summaryAttr)

            let quoteText = reviewDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !quoteText.isEmpty {
                let quoteAttr: [NSAttributedString.Key: Any] = [
                    .font: UIFont.italicSystemFont(ofSize: 22),
                    .foregroundColor: muted,
                    .paragraphStyle: centerPara
                ]
                NSString(string: "“\(quoteText)”").draw(in: CGRect(x: 90, y: 660, width: size.width - 180, height: 160), withAttributes: quoteAttr)
            }

            let df = DateFormatter()
            df.dateFormat = "yyyy.MM.dd"
            let footerAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 20, weight: .medium),
                .foregroundColor: muted.withAlphaComponent(0.75),
                .paragraphStyle: centerPara
            ]
            NSString(string: "PureRead 纯阅 · \(df.string(from: Date()))").draw(
                in: CGRect(x: 64, y: size.height - 110, width: size.width - 128, height: 36),
                withAttributes: footerAttr
            )
        }
    }
}
