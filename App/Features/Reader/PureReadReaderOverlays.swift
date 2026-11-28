import PureReadFoundation
import PureReadLibrary
import PureReadModels
import PureReadRuleEngine
import SwiftUI
import UIKit

// MARK: - 1. 换源面板（实时搜索启用书源 + 智能章节匹配 + 一键无损切源）

struct PureReadChangeSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let currentBook: PureReadBook
    let currentChapterIndex: Int
    let currentChapterTitle: String?
    let totalChapters: Int
    let onSwitchCompleted: (PureReadBook, [PureReadChapter], Int) -> Void

    @State private var candidates: [PureReadSearchResult] = []
    @State private var isSearching = false
    @State private var switchingID: String? = nil
    @State private var statusMessage: String? = nil
    @State private var searchTask: Task<Void, Never>? = nil

    private var enabledSources: [PureReadBookSource] {
        container.sources.filter(\.enabled)
    }

    var body: some View {
        ReadingNavigationStack {
            List {
                Section("当前书源") {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.green)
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
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.14), in: Capsule())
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
                    HStack {
                        Text("可用书源（\(candidates.count)）")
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
                                .foregroundStyle(Color.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.green.opacity(0.14), in: Capsule())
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

    private func startSearch() {
        searchTask?.cancel()
        statusMessage = nil
        let targetName = currentBook.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty, !enabledSources.isEmpty else { return }

        isSearching = true
        searchTask = Task {
            let hits = await container.sourceService.searchAll(
                keyword: targetName,
                page: 1,
                sources: enabledSources
            )
            let filtered = hits.filter { hit in
                hit.title.localizedCaseInsensitiveContains(targetName)
                    || targetName.localizedCaseInsensitiveContains(hit.title)
            }
            let ranked = (filtered.isEmpty ? hits : filtered).sorted { lhs, rhs in
                let lExact = lhs.title == targetName && (currentBook.author.isEmpty || lhs.author.contains(currentBook.author))
                let rExact = rhs.title == targetName && (currentBook.author.isEmpty || rhs.author.contains(currentBook.author))
                if lExact != rExact { return lExact }
                if lhs.originCount != rhs.originCount { return lhs.originCount > rhs.originCount }
                return lhs.sourceName < rhs.sourceName
            }
            await MainActor.run {
                self.candidates = ranked
                self.isSearching = false
            }
        }
    }

    private func switchToCandidate(_ item: PureReadSearchResult) async {
        guard let source = container.sources.first(where: { $0.bookSourceUrl == item.sourceID }) else {
            statusMessage = "未找到对应书源配置"
            return
        }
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

            // 若 bookUrl 发生变化，平滑迁移旧书架记录避免重复书籍
            if currentBook.bookUrl != draft.bookUrl {
                try? await container.libraryStore.deleteBook(bookUrl: currentBook.bookUrl)
            }
            try await container.libraryStore.upsertBook(draft)
            try await container.libraryStore.replaceChapters(newChapters, forBookUrl: draft.bookUrl)
            await container.reloadAll()

            Toast.show("已切换至「\(source.bookSourceName)」")
            onSwitchCompleted(draft, newChapters, matchedIndex)
            dismiss()
        } catch {
            statusMessage = "换源失败：\(error.localizedDescription)"
        }
    }

    /// 智能匹配目标书源章节：精确标题 -> 去噪标题 -> 章号提取 -> 同比例索引兜底。
    static func matchChapterIndex(
        oldIndex: Int,
        oldTotal: Int,
        oldTitle: String?,
        newChapters: [PureReadChapter]
    ) -> Int {
        guard !newChapters.isEmpty else { return 0 }
        let normOld = normalizeTitle(oldTitle ?? "")
        if !normOld.isEmpty {
            // 1. 规范化标题完全一致（多个重名时取距离最近）
            let exactMatches = newChapters.enumerated().filter { normalizeTitle($0.element.title) == normOld }
            if let best = exactMatches.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                return best.offset
            }
            // 2. 包含匹配
            let containsMatches = newChapters.enumerated().filter {
                let n = normalizeTitle($0.element.title)
                return !n.isEmpty && (n.contains(normOld) || normOld.contains(n))
            }
            if let best = containsMatches.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                return best.offset
            }
            // 3. 阿拉伯数字章号匹配
            if let num = extractChapterNumber(oldTitle ?? "") {
                let numMatches = newChapters.enumerated().filter { extractChapterNumber($0.element.title) == num }
                if let best = numMatches.min(by: { abs($0.offset - oldIndex) < abs($1.offset - oldIndex) }) {
                    return best.offset
                }
            }
        }
        // 4. 按全书阅读比例回退
        guard oldTotal > 1 else { return min(max(0, oldIndex), newChapters.count - 1) }
        let ratio = Double(oldIndex) / Double(max(1, oldTotal - 1))
        let mapped = Int((ratio * Double(newChapters.count - 1)).rounded())
        return min(max(0, mapped), newChapters.count - 1)
    }

    private static func normalizeTitle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"[（(\[【][^）)\]】]{1,20}[）)\]】]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[\s　·•\-_—:：,，.。!！?？]+"#, with: "", options: .regularExpression)
        return s.lowercased()
    }

    private static func extractChapterNumber(_ raw: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"第\s*(\d{1,5})\s*[章回节卷]"#),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range(at: 1), in: raw) else {
            return nil
        }
        return Int(raw[range])
    }
}

// MARK: - 2. 阅读页内朗读悬浮胶囊（可上下拖动、贴边收起耳标、进度环播控、自由翻页回位条）

struct PureReadReaderFloatingAudioCapsule: View {
    @ObservedObject var audio: PureReadAudioPlaybackController
    let book: PureReadBook
    let currentChapterTitle: String?
    let liftForBottomChrome: Bool
    let onExpandFullScreen: () -> Void
    let onReturnToSpokenChapter: () -> Void
    let onSpeakFromCurrentPage: () -> Void

    @State private var isCollapsed = false
    @State private var dockTrailing = false
    @State private var verticalOffset: CGFloat = 0
    @State private var dragDelta: CGSize = .zero

    private var chapterProgress: Double {
        guard !audio.segments.isEmpty else { return 0 }
        return min(1.0, max(0.0, Double(audio.currentSegmentIndex + 1) / Double(audio.segments.count)))
    }

    private var isViewingDifferentChapter: Bool {
        guard let cur = currentChapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cur.isEmpty,
              !audio.currentChapterTitle.isEmpty else {
            return false
        }
        return cur != audio.currentChapterTitle
    }

    var body: some View {
        GeometryReader { geo in
            let baseBottom: CGFloat = liftForBottomChrome ? 210 : 42
            let maxUp = -max(60, geo.size.height - baseBottom - 120)
            let clampedVertical = min(0, max(maxUp, verticalOffset + dragDelta.height))
            let horizontalFollow: CGFloat = isCollapsed
                ? (dockTrailing ? min(0, max(-36, dragDelta.width)) : max(0, min(36, dragDelta.width)))
                : dragDelta.width

            ZStack(alignment: .bottom) {
                // 当用户边听边自由翻到其他章节时，底部中央浮出「原进度 | × | 从本页听」胶囊
                if isViewingDifferentChapter && !liftForBottomChrome {
                    HStack(spacing: 0) {
                        Button(action: onReturnToSpokenChapter) {
                            Label("原进度", systemImage: "arrow.uturn.backward")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)

                        Rectangle().fill(ReadingTheme.separator).frame(width: 0.5, height: 18)

                        Button {
                            audio.stop()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .frame(width: 34, height: 32)
                        }
                        .buttonStyle(.plain)

                        Rectangle().fill(ReadingTheme.separator).frame(width: 0.5, height: 18)

                        Button(action: onSpeakFromCurrentPage) {
                            Label("从本页听", systemImage: "headphones")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                    }
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(ReadingTheme.separator, lineWidth: 0.6)
                    }
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
                    .padding(.bottom, 18)
                }

                // 贴边悬浮胶囊（展开 56pt / 收起 26×48pt 耳标）
                HStack {
                    if dockTrailing { Spacer() }

                    if isCollapsed {
                        collapsedEdgeTab
                    } else {
                        expandedCapsule
                    }

                    if !dockTrailing { Spacer() }
                }
                .padding(.horizontal, isCollapsed ? 0 : 14)
                .padding(.bottom, baseBottom)
                .offset(x: horizontalFollow, y: clampedVertical)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { value in
                            dragDelta = value.translation
                        }
                        .onEnded { value in
                            let clampedY = min(0, max(maxUp, verticalOffset + value.translation.height))
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                verticalOffset = clampedY
                                if isCollapsed {
                                    if (dockTrailing && value.translation.width < -22) || (!dockTrailing && value.translation.width > 22) {
                                        isCollapsed = false
                                    }
                                } else {
                                    if (dockTrailing && value.translation.width > 40) || (!dockTrailing && value.translation.width < -40) {
                                        isCollapsed = true
                                    } else if abs(value.translation.width) > geo.size.width * 0.34 {
                                        dockTrailing = value.translation.width > 0
                                    }
                                }
                                dragDelta = .zero
                            }
                        }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var expandedCapsule: some View {
        HStack(spacing: 8) {
            if !dockTrailing {
                collapseButton
            }

            // 圆形封面（点击展开全屏沉浸听书）
            Button(action: onExpandFullScreen) {
                PureReadBookCoverView(
                    title: book.name,
                    author: book.author,
                    coverURL: book.resolvedCoverUrl,
                    cornerRadius: 20,
                    showsTitleOverlay: false
                )
                .frame(width: 40, height: 40)
                .clipShape(Circle())
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开沉浸听书")

            // 圆形播放/暂停 + 本章进度环
            Button {
                audio.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .stroke(ReadingTheme.separator, lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: max(0.05, chapterProgress))
                        .stroke(ReadingTheme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if audio.isSynthesizing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(ReadingTheme.ink)
                    }
                }
                .frame(width: 38, height: 38)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audio.isPlaying ? "暂停朗读" : "继续朗读")

            if let mins = audio.sleepMinutesRemaining {
                Button(action: onExpandFullScreen) {
                    Text("\(mins)分")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .buttonStyle(.plain)
            }

            Button {
                audio.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止朗读")

            if dockTrailing {
                collapseButton
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(ReadingTheme.separator, lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.floatingAudioCapsule")
    }

    private var collapseButton: some View {
        Button {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                isCollapsed = true
            }
        } label: {
            Image(systemName: dockTrailing ? "chevron.right" : "chevron.left")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .frame(width: 22, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起听书浮窗")
    }

    private var collapsedEdgeTab: some View {
        Button {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                isCollapsed = false
            }
        } label: {
            VStack(spacing: 4) {
                Circle()
                    .fill(audio.isPlaying ? Color.green : ReadingTheme.tertiaryInk)
                    .frame(width: 6, height: 6)
                Image(systemName: dockTrailing ? "chevron.left" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ReadingTheme.ink)
            }
            .frame(width: 26, height: 48)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(ReadingTheme.separator, lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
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

struct PureReadReaderQuoteCardSheet: View {
    @Environment(\.dismiss) private var dismiss

    let bookName: String
    let author: String
    let chapterTitle: String
    let quote: String
    @State private var cardStyleIndex = 0

    private let styles: [(name: String, bg: Color, fg: Color, sub: Color)] = [
        ("纸墨", Color(red: 0.98, green: 0.97, blue: 0.94), Color(red: 0.14, green: 0.14, blue: 0.14), Color(red: 0.46, green: 0.44, blue: 0.41)),
        ("羊皮", Color(red: 0.95, green: 0.91, blue: 0.82), Color(red: 0.18, green: 0.15, blue: 0.12), Color(red: 0.48, green: 0.42, blue: 0.34)),
        ("墨夜", Color(red: 0.11, green: 0.11, blue: 0.13), Color(red: 0.92, green: 0.92, blue: 0.94), Color(red: 0.62, green: 0.62, blue: 0.66))
    ]

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 18) {
                let s = styles[cardStyleIndex]
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: "quote.opening")
                        .font(.title2)
                        .foregroundStyle(s.sub.opacity(0.6))

                    Text(quote)
                        .font(.system(size: 18, weight: .regular, design: .serif))
                        .foregroundStyle(s.fg)
                        .lineSpacing(8)
                        .fixedSize(horizontal: false, vertical: true)

                    Rectangle()
                        .fill(s.sub.opacity(0.25))
                        .frame(height: 0.5)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("《\(bookName)》")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(s.fg)
                            Text([author, chapterTitle].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(s.sub)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("纯阅摘录")
                            .font(.caption2)
                            .foregroundStyle(s.sub.opacity(0.8))
                    }
                }
                .padding(24)
                .background(s.bg, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(0.08), radius: 14, y: 4)

                HStack(spacing: 10) {
                    ForEach(Array(styles.enumerated()), id: \.offset) { idx, item in
                        Button {
                            cardStyleIndex = idx
                        } label: {
                            Text(item.name)
                                .font(.caption.weight(cardStyleIndex == idx ? .semibold : .regular))
                                .foregroundStyle(cardStyleIndex == idx ? ReadingTheme.onAccent : ReadingTheme.ink)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(cardStyleIndex == idx ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    let formatted = "「\(quote)」\n—— \(author.isEmpty ? "" : "\(author) ")《\(bookName)》· \(chapterTitle)"
                    UIPasteboard.general.string = formatted
                    Toast.show("已复制金句卡片文案")
                } label: {
                    Label("复制金句文案", systemImage: "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .readingProminentButtonStyle()

                Spacer(minLength: 0)
            }
            .padding(20)
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle("金句卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.68)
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
                DragGesture(minimumDistance: 10)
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
        }
    }
}
