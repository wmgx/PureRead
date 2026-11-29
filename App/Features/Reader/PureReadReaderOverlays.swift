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
                            Text("暂未找到其它可用书源")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                            Text(enabledSources.isEmpty ? "请先在「我的 → 书源管理」导入或启用书源。" : "可点击右上角刷新重试，或在书源管理中补充更多书源。")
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
        let host = URL(string: item.sourceID)?.host ?? item.sourceID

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
                        if !item.author.isEmpty {
                            Text(item.author)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                        Text(host)
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                            .lineLimit(1)
                    }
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
            latenciesMs = [:]
            searchedSourceCount = 0
            totalSearchableSourceCount = sources.count
            isSearching = false
            return
        }

        let generation = UUID()
        searchGeneration = generation
        candidates = []
        latenciesMs = [:]
        searchedSourceCount = 0
        totalSearchableSourceCount = sources.count
        isSearching = true

        let targetAuthor = currentBook.author
        let concurrency = container.searchConcurrency
        let sourceService = container.sourceService

        searchTask = Task {
            let stream = sourceService.searchStream(
                keyword: targetName,
                page: 1,
                sources: sources,
                maxConcurrency: concurrency,
                perSourceTimeoutSeconds: 10
            )
            var rawHits: [PureReadSearchResult] = []
            var seenKeys: Set<String> = []
            var measuredLatencies: [String: Int] = [:]
            var completed = 0
            var lastFlush = Date.distantPast
            var flushedHitCount = 0

            func rank(_ hits: [PureReadSearchResult], latencies: [String: Int]) -> [PureReadSearchResult] {
                let filtered = hits.filter { hit in
                    hit.title.localizedCaseInsensitiveContains(targetName)
                        || targetName.localizedCaseInsensitiveContains(hit.title)
                }
                return (filtered.isEmpty ? hits : filtered).sorted { lhs, rhs in
                    let lExact = lhs.title == targetName && (targetAuthor.isEmpty || lhs.author.contains(targetAuthor))
                    let rExact = rhs.title == targetName && (targetAuthor.isEmpty || rhs.author.contains(targetAuthor))
                    if lExact != rExact { return lExact }
                    if lhs.originCount != rhs.originCount { return lhs.originCount > rhs.originCount }
                    let lMs = latencies[lhs.sourceID] ?? Int.max
                    let rMs = latencies[rhs.sourceID] ?? Int.max
                    if lMs != rMs { return lMs < rMs }
                    return lhs.sourceName < rhs.sourceName
                }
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
                let firstBatchArrived = flushedHitCount == 0 && !rawHits.isEmpty
                if firstBatchArrived || now.timeIntervalSince(lastFlush) >= 0.15 {
                    lastFlush = now
                    flushedHitCount = rawHits.count
                    let ranked = rank(rawHits, latencies: measuredLatencies)
                    let snapLatencies = measuredLatencies
                    let snapCompleted = completed
                    await MainActor.run {
                        guard self.searchGeneration == generation else { return }
                        self.candidates = ranked
                        self.latenciesMs = snapLatencies
                        self.searchedSourceCount = snapCompleted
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
            let finalLatencies = measuredLatencies
            let finalCompleted = completed
            await MainActor.run {
                guard self.searchGeneration == generation else { return }
                self.candidates = finalRanked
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
                    to: draft.bookUrl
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

// MARK: - 2. 阅读页内朗读悬浮胶囊（可上下拖动、贴边收起耳标、进度环播控、自由翻页回位条）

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
    let isViewingDifferentPosition: Bool
    let surfaceColor: Color
    let inkColor: Color
    let liftForBottomChrome: Bool
    var footerClearance: CGFloat = 34
    let onExpandFullScreen: () -> Void
    let onReturnToSpokenPosition: () -> Void
    let onSpeakFromCurrentPage: () -> Void

    @AppStorage("pureread.audioCapsule.isCollapsed") private var isCollapsed = false
    @AppStorage("pureread.audioCapsule.dockTrailing") private var dockTrailing = true
    @AppStorage("pureread.audioCapsule.verticalOffset") private var verticalOffset: Double = 0
    @State private var dragDelta: CGSize = .zero
    @State private var bufferSpinnerAngle: Double = 0

    private var chapterProgress: Double {
        guard !audio.segments.isEmpty else { return 0 }
        return min(1.0, max(0.0, Double(audio.currentSegmentIndex + 1) / Double(audio.segments.count)))
    }

    var body: some View {
        GeometryReader { geo in
            let bottomDriftBarHeight: CGFloat = (isViewingDifferentPosition && !liftForBottomChrome) ? 56 : 0
            let footerBase: CGFloat = footerClearance + 14 + bottomDriftBarHeight
            let maxUp = -max(60, geo.size.height - footerBase - 116)
            // 仅当悬浮球停靠在底栏覆盖区内时才平滑上移避让，停靠在中上部时不位移
            let chromeMinLift: CGFloat = liftForBottomChrome ? -max(0, 216 - footerBase) : 0
            let savedY = CGFloat(verticalOffset)
            let effectiveAnchorY = min(chromeMinLift, savedY)
            let clampedVertical = min(chromeMinLift, max(maxUp, effectiveAnchorY + dragDelta.height))
            let horizontalFollow: CGFloat = isCollapsed
                ? (dockTrailing ? min(0, max(-32, dragDelta.width)) : max(0, min(32, dragDelta.width)))
                : dragDelta.width

            ZStack(alignment: .bottom) {
                // 边听边自由翻页（支持同章翻页或跨章浏览）时，底部中央浮出「原进度 | × | 从本页听」回位胶囊
                if isViewingDifferentPosition && !liftForBottomChrome {
                    HStack(spacing: 0) {
                        Button(action: onReturnToSpokenPosition) {
                            Label("原进度", systemImage: "arrow.uturn.backward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(inkColor)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)

                        Rectangle().fill(inkColor.opacity(0.14)).frame(width: 0.5, height: 18)

                        Button {
                            audio.stop()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(inkColor.opacity(0.65))
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("停止朗读")

                        Rectangle().fill(inkColor.opacity(0.14)).frame(width: 0.5, height: 18)

                        Button(action: onSpeakFromCurrentPage) {
                            Label("从本页听", systemImage: "headphones")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(inkColor)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                    }
                    .background(surfaceColor.opacity(0.96), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(inkColor.opacity(0.12), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 2)
                    .padding(.bottom, footerClearance)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // 贴边悬浮胶囊（固定外层坐标系采样位移，彻底杜绝跟手偏移自激抖动）
                HStack {
                    if dockTrailing { Spacer() }

                    Group {
                        if isCollapsed {
                            collapsedEdgeTab
                        } else {
                            expandedCapsule
                        }
                    }
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .named("readerAudioCapsuleSpace"))
                            .onChanged { value in
                                dragDelta = value.translation
                            }
                            .onEnded { value in
                                let clampedY = min(0, max(maxUp, effectiveAnchorY + value.translation.height))
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                                    verticalOffset = Double(clampedY)
                                    if isCollapsed {
                                        if (dockTrailing && value.translation.width < -24) || (!dockTrailing && value.translation.width > 24) {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            isCollapsed = false
                                        }
                                    } else {
                                        if (dockTrailing && value.translation.width > 28) || (!dockTrailing && value.translation.width < -28) {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            isCollapsed = true
                                        } else if abs(value.translation.width) > geo.size.width * 0.36 {
                                            dockTrailing = value.translation.width > 0
                                        }
                                    }
                                    dragDelta = .zero
                                }
                            }
                    )

                    if !dockTrailing { Spacer() }
                }
                .padding(.horizontal, isCollapsed ? 0 : 12)
                .padding(.bottom, footerBase)
                .offset(x: horizontalFollow, y: clampedVertical)
                .animation(.spring(response: 0.30, dampingFraction: 0.85), value: liftForBottomChrome)
                .animation(.spring(response: 0.30, dampingFraction: 0.85), value: isViewingDifferentPosition)
                .onChange(of: geo.size.height) { _ in
                    verticalOffset = Double(min(0, max(maxUp, CGFloat(verticalOffset))))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .coordinateSpace(name: "readerAudioCapsuleSpace")
        }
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
            .padding(.trailing, 10)
            .accessibilityLabel("展开沉浸听书")

            // 40×40 圆形播控 + 2pt 进度环（缓冲态为 24% 旋转弧）
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                audio.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .stroke(inkColor.opacity(0.15), lineWidth: 2)
                    if audio.isSynthesizing {
                        Circle()
                            .trim(from: 0, to: 0.24)
                            .stroke(inkColor.opacity(0.82), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(bufferSpinnerAngle))
                            .onAppear {
                                bufferSpinnerAngle = 0
                                withAnimation(.linear(duration: 1.0).repeatForever(autoreverses: false)) {
                                    bufferSpinnerAngle = 360
                                }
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
                .frame(minHeight: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audio.isPlaying ? "暂停朗读" : "继续朗读")

            // 定时关闭倒计时区（无定时则保留 6pt 紧凑呼吸占位，均可点进沉浸听书）
            Button(action: onExpandFullScreen) {
                if audio.stopAfterCurrentChapter {
                    Text("本章末")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(inkColor.opacity(0.68))
                        .padding(.horizontal, 8)
                        .frame(height: 44)
                } else if let mins = audio.sleepMinutesRemaining {
                    Text("\(mins)分")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(inkColor.opacity(0.68))
                        .padding(.horizontal, 8)
                        .frame(height: 44)
                } else {
                    Color.clear
                        .frame(width: 6, height: 44)
                }
            }
            .buttonStyle(.plain)

            // 40×44 关闭按钮
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                audio.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(inkColor.opacity(0.75))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止朗读")

            if dockTrailing {
                collapseButton
            }
        }
        .padding(.leading, dockTrailing ? 6 : 4)
        .padding(.trailing, dockTrailing ? 4 : 8)
        .frame(height: 56)
        .background(surfaceColor, in: Capsule())
        .overlay {
            Capsule().strokeBorder(inkColor.opacity(0.10), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.floatingAudioCapsule")
    }

    private var collapseButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                isCollapsed = true
            }
        } label: {
            Image(systemName: dockTrailing ? "chevron.right" : "chevron.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(inkColor.opacity(0.55))
                .frame(width: 28, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起听书浮窗")
    }

    private var collapsedEdgeTab: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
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
                surfaceColor.opacity(0.95),
                in: PureReadEdgeDockTabShape(dockTrailing: dockTrailing, radius: 14)
            )
            .overlay {
                PureReadEdgeDockTabShape(dockTrailing: dockTrailing, radius: 14)
                    .stroke(inkColor.opacity(0.14), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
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

    private let options: [(String, Int?)] = [
        ("关闭定时", nil),
        ("15 分钟后", 15),
        ("30 分钟后", 30),
        ("45 分钟后", 45),
        ("60 分钟后", 60),
        ("90 分钟后", 90)
    ]

    var body: some View {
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
                Button {
                    audio.setSleepTimer(minutes: nil)
                    audio.stopAfterCurrentChapter = true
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
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .readingScrollableHalfSheet(fraction: 0.58)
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
                            withAnimation(.easeInOut(duration: 0.18)) {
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

// MARK: - 5. 阅读器内 AI 悬浮球（呼出菜单时显示，44×44pt 可拖拽并吸附左右边缘，默认右停靠避开左侧听书胶囊）

struct PureReadFloatingAIOrb: View {
    let isRunningJob: Bool
    let isDarkCanvas: Bool
    let onTap: () -> Void

    @AppStorage("pureread.aiOrbTrailing") private var dockTrailing: Bool = true
    @AppStorage("pureread.aiOrbYRatio") private var yRatio: Double = 0.56

    @State private var dragDelta: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var pulseScale: CGFloat = 1.0

    var body: some View {
        GeometryReader { geo in
            let orbSize: CGFloat = 44
            let edgeInset: CGFloat = 10
            let minY = geo.size.height * 0.18
            let maxY = geo.size.height * 0.66
            let baseY = min(maxY, max(minY, geo.size.height * yRatio))
            let baseX = dockTrailing
                ? (geo.size.width - edgeInset - orbSize / 2)
                : (edgeInset + orbSize / 2)
            let liveX = min(geo.size.width - edgeInset - orbSize / 2, max(edgeInset + orbSize / 2, baseX + dragDelta.width))
            let liveY = min(geo.size.height * 0.68, max(geo.size.height * 0.16, baseY + dragDelta.height))

            ZStack {
                if isRunningJob {
                    Circle()
                        .stroke(ReadingTheme.accent.opacity(0.45), lineWidth: 2)
                        .frame(width: orbSize + 8, height: orbSize + 8)
                        .scaleEffect(pulseScale)
                        .opacity(2.0 - pulseScale)
                        .onAppear {
                            withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) {
                                pulseScale = 1.45
                            }
                        }
                }

                Button(action: onTap) {
                    ZStack {
                        Circle()
                            .fill(isDarkCanvas ? Color(white: 0.18).opacity(0.92) : Color.white.opacity(0.92))
                            .overlay {
                                Circle().strokeBorder(ReadingTheme.separator.opacity(0.85), lineWidth: 0.7)
                            }
                            .shadow(color: .black.opacity(isDarkCanvas ? 0.35 : 0.14), radius: 10, y: 4)
                        if isRunningJob {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(ReadingTheme.ink)
                        }
                    }
                    .frame(width: orbSize, height: orbSize)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("AI 伴读")
                .accessibilityIdentifier("reader.aiButton")
            }
            .opacity(isDragging || isRunningJob ? 1.0 : 0.88)
            .position(x: liveX, y: liveY)
            .highPriorityGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .named("readerAIOrbSpace"))
                    .onChanged { val in
                        isDragging = true
                        dragDelta = val.translation
                    }
                    .onEnded { val in
                        let finalX = baseX + val.translation.width
                        let finalY = min(maxY, max(minY, baseY + val.translation.height))
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            dockTrailing = finalX >= geo.size.width * 0.5
                            yRatio = Double(finalY / max(1, geo.size.height))
                            dragDelta = .zero
                            isDragging = false
                        }
                    }
            )
            .coordinateSpace(name: "readerAIOrbSpace")
        }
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
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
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
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                                    offset = CGSize(width: clampedX, height: clampedY)
                                    liveDrag = .zero
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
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
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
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
                        withAnimation(.easeInOut(duration: 0.16)) {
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
