import AVKit
import CoreImage
import PureReadAI
import PureReadModels
import PureReadTTS
import SwiftUI

/// 封面主色提取缓存（使用 `CIAreaAverage`，无封面时按书名稳定映射温润色相，用于沉浸听书动态氛围背景）。
@MainActor
private final class PureReadCoverAccentExtractor {
    static let shared = PureReadCoverAccentExtractor()
    private var cache: [String: Color] = [:]

    func accentColor(for book: PureReadBook) async -> Color {
        if let cached = cache[book.bookUrl] { return cached }
        let fallback = Self.deterministicColor(for: book.name)
        guard let urlString = book.resolvedCoverUrl,
              let url = URL(string: urlString) else {
            cache[book.bookUrl] = fallback
            return fallback
        }
        let extracted: Color? = await Task.detached(priority: .utility) {
            let data: Data?
            if url.isFileURL {
                data = try? Data(contentsOf: url)
            } else if let cachedResp = URLCache.shared.cachedResponse(for: URLRequest(url: url)) {
                data = cachedResp.data
            } else {
                data = try? await URLSession.shared.data(from: url).0
            }
            guard let data, let uiImage = UIImage(data: data), let ciImage = CIImage(image: uiImage) else {
                return nil
            }
            let extent = ciImage.extent
            guard !extent.isEmpty,
                  let filter = CIFilter(name: "CIAreaAverage", parameters: [
                    kCIInputImageKey: ciImage,
                    kCIInputExtentKey: CIVector(cgRect: extent)
                  ]),
                  let output = filter.outputImage else { return nil }
            var bitmap = [UInt8](repeating: 0, count: 4)
            let context = CIContext(options: [.workingColorSpace: kCFNull as Any])
            context.render(output, toBitmap: &bitmap, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            let r = Double(bitmap[0]) / 255.0
            let g = Double(bitmap[1]) / 255.0
            let b = Double(bitmap[2]) / 255.0
            return Color(red: r, green: g, blue: b)
        }.value
        let final = extracted ?? fallback
        cache[book.bookUrl] = final
        return final
    }

    private static func deterministicColor(for title: String) -> Color {
        let hash = title.unicodeScalars.reduce(UInt64(5381)) { ($0 &<< 5) &+ $0 &+ UInt64($1.value) }
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.42, brightness: 0.65)
    }
}

/// 全屏沉浸听书播放器。
struct PureReadImmersiveAudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var audio: PureReadAudioPlaybackController
    @AppStorage("pureread.audioSubtitleFontSize") private var subtitleFontSize: Double = 17
    @AppStorage("pureread.audioDynamicCoverBackdrop") private var dynamicCoverBackdrop: Bool = true

    let book: PureReadBook
    let chapterTitle: String
    let chapterBody: String
    var onRequestPreviousChapter: (() async -> (title: String, body: String)?)? = nil
    var onRequestNextChapter: PureReadAudioPlaybackController.NextChapterLoader? = nil
    var onOpenTOC: (() -> Void)? = nil

    @State private var showAmbientSheet = false
    @State private var showTTSSettings = false
    @State private var showVoicePicker = false
    @State private var showSpeedSheet = false
    @State private var showTimerSheet = false
    @State private var showSpeechLevels = false
    @State private var followActiveSentence = true
    @State private var expandedGroups: Set<Int> = []
    @GestureState(resetTransaction: Transaction(animation: PRMotion.standard))
    private var dismissDragY: CGFloat? = nil
    @State private var recenterToken = UUID()
    @State private var scrubbingSegmentIndex: Double? = nil
    @State private var sleepRecord: PureReadListeningRecord? = nil
    @State private var recapContext: PureReadRecapContextItem? = nil
    @State private var coverAccentColor: Color = ReadingTheme.accent

    var body: some View {
        ZStack {
            ReadingTheme.canvas.ignoresSafeArea()

            if dynamicCoverBackdrop {
                let dark = colorScheme == .dark
                LinearGradient(
                    colors: [
                        coverAccentColor.opacity(dark ? 0.24 : 0.14),
                        coverAccentColor.opacity(dark ? 0.08 : 0.04),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                topChromeBar
                    .contentShape(Rectangle())
                    .highPriorityGesture(pullDownDismissGesture)

                if let record = sleepRecord {
                    sleepRecoveryCard(record)
                        .padding(.horizontal, PRSpacing.page)
                } else if audio.activeBook?.bookUrl == book.bookUrl,
                          let run = audio.upcomingLowDensityRun,
                          run.afterChapter == audio.currentChapterIndex,
                          !audio.isLowDensityHintDismissed(run, book: book) {
                    PureReadLowDensityHintCard(
                        run: run,
                        mode: .listening(
                            onSkip: (run.hasTargetChapter && onRequestNextChapter != nil) ? {
                                audio.skipToLowDensityTarget(run, book: book)
                            } : nil,
                            onBoost: audio.recommendedLowDensityBoostRate != nil ? {
                                audio.armLowDensityBoost(for: run, book: book)
                            } : nil
                        ),
                        onDismiss: {
                            withAnimation(PRMotion.fade) {
                                audio.dismissLowDensityHint(run, book: book)
                            }
                        }
                    )
                    .padding(.horizontal, PRSpacing.page)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if verticalSizeClass == .compact {
                    HStack(spacing: 0) { listeningContent }
                } else {
                    listeningContent
                }
            }
            .frame(maxWidth: verticalSizeClass == .compact ? .infinity : 680)
            .offset(y: reduceMotion ? 0 : dismissDragY ?? 0)

            PureReadDampedEdgeBackOverlay(
                enabled: PureReadEdgeBackSettings.isEnabled
                    && !showAmbientSheet
                    && !showTTSSettings
                    && !showVoicePicker
                    && !showSpeechLevels
                    && !showSpeedSheet
                    && !showTimerSheet,
                allowRightEdge: PureReadEdgeBackSettings.allowBothSides
            ) {
                dismiss()
            }
            .ignoresSafeArea()
        }
        .coordinateSpace(name: "immersiveAudio")
        .sheet(isPresented: $showAmbientSheet) {
            AmbientSoundPickerSheet(player: AmbientNoisePlayer.shared)
        }
        .sheet(isPresented: $showTTSSettings) {
            ReadingNavigationStack {
                PureReadTTSSettingsView(book: book)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showTTSSettings = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showVoicePicker) {
            ReadingNavigationStack {
                PureReadVoiceSelectionView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showVoicePicker = false }
                        }
                    }
            }
        }
        .confirmationDialog("选择朗读倍速", isPresented: $showSpeedSheet, titleVisibility: .visible) {
            ForEach([0.8, 1.0, 1.2, 1.4, 1.6, 1.8, 2.0], id: \.self) { rate in
                Button(String(format: "%.1f×", rate)) { audio.speechRate = rate }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showTimerSheet) {
            PureReadQuickTimerHalfSheet(audio: audio)
        }
        .sheet(item: $recapContext) { item in
            PureReadCompanionPanel(context: item.context, opening: .recap)
        }
        .task(id: book.bookUrl) {
            sleepRecord = audio.pendingSleepRecovery(for: book)
            coverAccentColor = await PureReadCoverAccentExtractor.shared.accentColor(for: book)
        }
        .onAppear {
            guard !audio.hasActiveSession || audio.activeBook?.bookUrl == book.bookUrl else { return }
            audio.onRequestNextChapter = onRequestNextChapter
            audio.onRequestPreviousChapter = onRequestPreviousChapter
        }
    }

    @ViewBuilder
    private var listeningContent: some View {
        borderlessLyricTranscript
            .padding(.horizontal, PRSpacing.page)

        VStack(spacing: PRSpacing.xs) {
            progressStrip
            fiveButtonTransportControls
            Rectangle().fill(ReadingTheme.separator.opacity(0.65)).frame(height: 0.5)
            bottomToolbar
        }
        .frame(maxWidth: .infinity)
        .padding(.top, PRSpacing.xs)
        .padding(.horizontal, PRSpacing.page)
        .padding(.bottom, PRSpacing.xs)
    }

    // MARK: - 当前章节与导航

    private var topChromeBar: some View {
        let chapter = audio.currentChapterTitle.isEmpty ? chapterTitle : audio.currentChapterTitle
        let hasChapter = !chapter.isEmpty && chapter != book.name
        let subtitle = hasChapter ? [book.name, book.author].filter { !$0.isEmpty }.joined(separator: " · ") : book.author
        return HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("收起")

            if !typeSize.isAccessibilitySize {
                PureReadBookCoverView(
                    title: book.name,
                    author: book.author,
                    coverURL: book.resolvedCoverUrl,
                    cornerRadius: PRRadius.cover,
                    showsTitleOverlay: false
                )
                .frame(width: 34, height: 46)
                .padding(.trailing, PRSpacing.sm)
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                Text(hasChapter ? chapter : book.name)
                    .font(.headline)
                    .lineLimit(2)
                if !subtitle.isEmpty {
                    Text(hasChapter && typeSize.isAccessibilitySize ? book.name : subtitle)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(1)
                        .accessibilityLabel(subtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, PRSpacing.xs)

            if let onOpenTOC {
                Button(action: onOpenTOC) {
                    Label("目录", systemImage: "list.bullet").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
            }
            Menu {
                Section("字幕字号（\(Int(subtitleFontSize)) pt）") {
                    Button {
                        subtitleFontSize = min(26, subtitleFontSize + 2)
                    } label: {
                        Label("增大字幕", systemImage: "textformat.size.larger")
                    }
                    .disabled(subtitleFontSize >= 26)
                    Button {
                        subtitleFontSize = max(14, subtitleFontSize - 2)
                    } label: {
                        Label("减小字幕", systemImage: "textformat.size.smaller")
                    }
                    .disabled(subtitleFontSize <= 14)
                    Button {
                        subtitleFontSize = 17
                    } label: {
                        Label("恢复默认字号", systemImage: "arrow.counterclockwise")
                    }
                }
                Section {
                    Toggle("封面氛围背景", isOn: $dynamicCoverBackdrop)
                }
            } label: {
                Image(systemName: "textformat.size")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("字幕字号与背景")
            Button { showTTSSettings = true } label: {
                Label("设置", systemImage: "gearshape").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            PureReadAirPlayPicker()
                .frame(width: 44, height: 44)
        }
        .labelStyle(.iconOnly)
        .font(.body.weight(.medium))
        .foregroundStyle(ReadingTheme.ink)
        .buttonStyle(PureReadPressStyle())
        .padding(.horizontal, PRSpacing.xs)
        .padding(.vertical, PRSpacing.xs)
    }

    // MARK: - 同步正文

    private var displayParagraphs: [String] {
        if !audio.segments.isEmpty {
            return audio.displaySegments
        }
        return audio.sanitizeTextForSpeech(chapterBody, book: book)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// 保持段落排版不变，仅通过字色区分当前句。
    private func styledTranscriptLine(_ line: String, isCurrent: Bool) -> AttributedString {
        var attr = AttributedString(line)
        guard isCurrent,
              !audio.segments.isEmpty,
              audio.currentSegmentSentences.count > 1,
              audio.currentSegmentSentences.indices.contains(audio.currentSentenceIndex) else {
            return attr
        }
        let span = audio.currentSegmentSentences[audio.currentSentenceIndex]
        let nsRange = span.nsRange
        if let swiftRange = Range(nsRange, in: line),
           let lower = AttributedString.Index(swiftRange.lowerBound, within: attr),
           let upper = AttributedString.Index(swiftRange.upperBound, within: attr) {
            attr.foregroundColor = ReadingTheme.ink.opacity(0.56)
            attr[lower..<upper].foregroundColor = ReadingTheme.ink
        }
        return attr
    }

    private enum TranscriptItem: Identifiable {
        case normal(segmentIndex: Int, text: String)
        case brief(firstSegment: Int, brief: PureReadAudioPlaybackController.SpeechBrief)
        case skippedGroup(firstSegment: Int, segmentIndices: [Int], paragraphCount: Int)

        var id: Int {
            switch self {
            case .normal(let i, _), .brief(let i, _), .skippedGroup(let i, _, _): return i
            }
        }
    }

    private func isSkippedByCut(segmentIndex: Int) -> Bool {
        guard audio.speechEntries.indices.contains(segmentIndex),
              let cut = audio.speechCuts[audio.speechEntries[segmentIndex].paragraphIndex] else {
            return false
        }
        return audio.speechMode(for: audio.activeBook ?? book).skips(cut)
    }

    private var transcriptItems: [TranscriptItem] {
        let lines = displayParagraphs
        var items: [TranscriptItem] = []
        items.reserveCapacity(lines.count)
        var i = 0
        while i < lines.count {
            if let brief = audio.transcriptBrief(at: i) {
                items.append(.brief(firstSegment: brief.first, brief: brief))
                i += 1
                while i < lines.count, audio.transcriptBrief(at: i)?.first == brief.first {
                    i += 1
                }
                continue
            }
            if isSkippedByCut(segmentIndex: i) {
                let start = i
                var indices: [Int] = []
                var paragraphs = Set<Int>()
                while i < lines.count,
                      audio.transcriptBrief(at: i) == nil,
                      isSkippedByCut(segmentIndex: i) {
                    indices.append(i)
                    if audio.speechEntries.indices.contains(i) {
                        paragraphs.insert(audio.speechEntries[i].paragraphIndex)
                    }
                    i += 1
                }
                items.append(.skippedGroup(
                    firstSegment: start,
                    segmentIndices: indices,
                    paragraphCount: max(1, paragraphs.count)
                ))
                continue
            }
            items.append(.normal(segmentIndex: i, text: lines[i]))
            i += 1
        }
        return items
    }

    private func scrollTargetID(for segmentIndex: Int) -> Int {
        if let brief = audio.transcriptBrief(at: segmentIndex) {
            return brief.first
        }
        return segmentIndex
    }

    @ViewBuilder
    private func transcriptItemView(_ item: TranscriptItem) -> some View {
        let currentIndex = audio.segments.isEmpty ? 0 : audio.currentSegmentIndex
        switch item {
        case .normal(let index, let line):
            let highlighted = index == currentIndex
            Button {
                if audio.segments.isEmpty {
                    handlePlayPauseTap()
                } else {
                    followActiveSentence = true
                    audio.seekToSegment(index)
                }
            } label: {
                Text(styledTranscriptLine(line, isCurrent: highlighted))
                    .font(.system(size: subtitleFontSize, weight: highlighted ? .semibold : .regular))
                    .foregroundStyle(ReadingTheme.ink.opacity(highlighted ? 1 : 0.62))
                    .lineSpacing(max(PRSpacing.xs, subtitleFontSize * 0.35))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PureReadPressStyle())
            .padding(.leading, PRSpacing.sm)
            .overlay(alignment: .leading) {
                if highlighted {
                    Capsule().fill(ReadingTheme.accent).frame(width: 3)
                }
            }
            .id(index)

        case .brief(let firstSegment, let brief):
            let highlighted = audio.transcriptBrief(at: currentIndex)?.first == firstSegment || currentIndex == firstSegment
            let expanded = expandedGroups.contains(firstSegment)
            let span = brief.paragraphRange.count
            let badgeText = expanded
                ? (span > 1 ? "收起 \(span) 段 ▴" : "收起原文 ▴")
                : (span > 1 ? "AI 简述 · 合 \(span) 段 ▾" : "AI 简述 ▾")
            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                Button {
                    withAnimation(reduceMotion ? nil : PRMotion.fade) {
                        if expanded {
                            expandedGroups.remove(firstSegment)
                        } else {
                            expandedGroups.insert(firstSegment)
                        }
                    }
                } label: {
                    Text(badgeText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent.opacity(0.78))
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(expanded ? "收起原文" : "查看原文")

                Button {
                    if audio.segments.isEmpty {
                        handlePlayPauseTap()
                    } else {
                        followActiveSentence = true
                        audio.seekToSegment(firstSegment)
                    }
                } label: {
                    Text(expanded ? brief.original : brief.text)
                        .font(.body.weight(highlighted && !expanded ? .semibold : .regular))
                        .foregroundStyle(ReadingTheme.ink.opacity(expanded ? 0.62 : (highlighted ? 1 : 0.66)))
                        .lineSpacing(PRSpacing.xs)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(PureReadPressStyle())
            .padding(.leading, PRSpacing.sm)
            .overlay(alignment: .leading) {
                if highlighted {
                    Capsule().fill(ReadingTheme.accent).frame(width: 3)
                }
            }
            .id(firstSegment)

        case .skippedGroup(let firstSegment, let segmentIndices, let paragraphCount):
            let lines = displayParagraphs
            let replayingInside = audio.replayingParagraph.map { replayPara in
                segmentIndices.contains { idx in
                    audio.speechEntries.indices.contains(idx) && audio.speechEntries[idx].paragraphIndex == replayPara
                }
            } ?? false
            let playingInside = audio.isPlaying && segmentIndices.contains(currentIndex)
            let expanded = expandedGroups.contains(firstSegment) || replayingInside || playingInside
            let label = expanded
                ? (paragraphCount > 1 ? "收起 \(paragraphCount) 段 ▴" : "收起原文 ▴")
                : "已略过 \(paragraphCount) 段 ▾"
            VStack(alignment: .leading, spacing: PRSpacing.sm) {
                Button {
                    withAnimation(reduceMotion ? nil : PRMotion.fade) {
                        if expandedGroups.contains(firstSegment) {
                            expandedGroups.remove(firstSegment)
                        } else {
                            expandedGroups.insert(firstSegment)
                        }
                    }
                } label: {
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk.opacity(expanded ? 0.68 : 0.58))
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(expanded ? "收起已略过原文" : "展开已略过 \(paragraphCount) 段")

                if expanded {
                    ForEach(segmentIndices, id: \.self) { segIdx in
                        if lines.indices.contains(segIdx) {
                            let isCurrent = segIdx == currentIndex && (audio.isPlaying || replayingInside)
                            Button {
                                followActiveSentence = true
                                audio.seekToSegment(segIdx, includeSkipped: true)
                            } label: {
                                Text(styledTranscriptLine(lines[segIdx], isCurrent: isCurrent))
                                    .font(.body.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(ReadingTheme.ink.opacity(isCurrent ? 1 : 0.56))
                                    .lineSpacing(PRSpacing.xs)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityHint("补听这一段")
                            .padding(.leading, PRSpacing.sm)
                            .overlay(alignment: .leading) {
                                if isCurrent {
                                    Capsule().fill(ReadingTheme.accent).frame(width: 3)
                                }
                            }
                            .id(segIdx)
                        }
                    }
                }
            }
            .buttonStyle(PureReadPressStyle())
            .padding(.leading, expanded ? 0 : PRSpacing.sm)
            .id(expanded ? -(firstSegment + 1) : firstSegment)
        }
    }

    private var borderlessLyricTranscript: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: PRSpacing.lg) {
                        ForEach(transcriptItems) { item in
                            transcriptItemView(item)
                        }
                    }
                    .padding(.vertical, PRSpacing.xl)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if abs(value.translation.height) > 6 && !audio.segments.isEmpty {
                                followActiveSentence = false
                            }
                        }
                )
                .onChange(of: audio.currentChapterIndex) { _ in expandedGroups.removeAll() }
                .onReceive(audio.bookSpeechSettingsDidChange) { changedKey in
                    if changedKey == PureReadAppContainer.companionBookKey(for: book) {
                        expandedGroups.removeAll()
                    }
                }
                .onChange(of: audio.currentSegmentIndex) { newIdx in
                    if followActiveSentence {
                        withAnimation(reduceMotion ? nil : PRMotion.standard) {
                            proxy.scrollTo(scrollTargetID(for: newIdx), anchor: .center)
                        }
                    }
                }
                .onAppear {
                    let target = audio.segments.isEmpty ? 0 : scrollTargetID(for: audio.currentSegmentIndex)
                    if target > 0 {
                        DispatchQueue.main.async {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
                .onChange(of: recenterToken) { _ in
                    let target = audio.segments.isEmpty ? 0 : scrollTargetID(for: audio.currentSegmentIndex)
                    withAnimation(reduceMotion ? nil : PRMotion.standard) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.045),
                        .init(color: .black, location: 0.92),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            VStack(spacing: 8) {
                if !followActiveSentence && !audio.segments.isEmpty {
                    Button {
                        followActiveSentence = true
                        recenterToken = UUID()
                    } label: {
                        Label("回到当前句", systemImage: "scope")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.onAccent)
                            .padding(.horizontal, PRSpacing.sm)
                            .padding(.vertical, PRSpacing.xs)
                            .background(ReadingTheme.accentFill, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PureReadPressStyle())
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                }

                if let err = audio.lastError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(ReadingTheme.statusWarning)
                        Text(err).font(.caption).lineLimit(2)
                        Spacer()
                        Button("重试") { audio.seekToSegment(audio.currentSegmentIndex) }
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.horizontal, PRSpacing.sm)
                    .padding(.vertical, 8)
                    .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
                }
            }
            .padding(.bottom, PRSpacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pullDownDismissGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named("immersiveAudio"))
            .updating($dismissDragY) { value, offset, transaction in
                let dy = value.translation.height
                guard offset != nil || dy > abs(value.translation.width) * 1.2 else { return }
                transaction.animation = nil
                offset = max(0, dy)
            }
            .onEnded { value in
                let dy = value.translation.height
                let predicted = value.predictedEndTranslation.height
                if dy > abs(value.translation.width) * 1.2, predicted > 0, dy > 90 || predicted > 180 {
                    dismiss()
                }
            }
    }

    // MARK: - 可拖动时间/百分比进度条

    private var progressStrip: some View {
        let totalCount = max(1, audio.segments.count)
        let currentIdx = audio.segments.isEmpty ? 0 : min(totalCount - 1, audio.currentSegmentIndex)
        let displayedIdx = scrubbingSegmentIndex.map { min(totalCount - 1, max(0, Int($0.rounded()))) } ?? currentIdx
        let sliderEnd = Double(max(1, totalCount - 1))
        let fraction = Double(displayedIdx) / sliderEnd
        let pct = Int((fraction * 100).rounded())
        let activeBody = audio.activeChapterBody.isEmpty ? chapterBody : audio.activeChapterBody
        let estTotalSec = max(1, Int(Double(activeBody.count) / max(1.0, 4.0 * audio.speechRate)))
        let estElapsedSec = Int(Double(estTotalSec) * fraction)

        return VStack(spacing: 0) {
            Slider(
                value: Binding(
                    get: { scrubbingSegmentIndex ?? Double(currentIdx) },
                    set: { val in
                        if !audio.segments.isEmpty {
                            scrubbingSegmentIndex = val
                        }
                    }
                ),
                in: 0...sliderEnd,
                step: 1,
                onEditingChanged: { editing in
                    if !editing, let pending = scrubbingSegmentIndex {
                        scrubbingSegmentIndex = nil
                        if !audio.segments.isEmpty {
                            let target = min(totalCount - 1, max(0, Int(pending.rounded())))
                            if target != audio.currentSegmentIndex {
                                audio.seekToSegment(target)
                            }
                        }
                    }
                }
            )
            .tint(ReadingTheme.accent)
            .disabled(totalCount < 2)

            HStack {
                Text(formatMMSS(estElapsedSec))
                Spacer()
                Text("本章 \(pct)%")
                Spacer()
                Text(formatMMSS(estTotalSec))
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(ReadingTheme.secondaryInk)
        }
    }

    // MARK: - 5 键播放控制（上章 / 回退 / 播放圆钮 / 前进 / 下章）

    private var fiveButtonTransportControls: some View {
        HStack(spacing: 0) {
            Button {
                if let prevLoader = onRequestPreviousChapter {
                    Task {
                        if let prev = await prevLoader() {
                            let engine = container.defaultTTSEngine
                            let apiKey: String? = if let id = engine?.id {
                                await container.ttsConfigStore.loadAPIKey(forEngineId: id)
                            } else {
                                nil
                            }
                            let sameBook = audio.activeBook?.bookUrl == book.bookUrl
                            let currentIdx = sameBook ? (audio.currentChapterIndex ?? book.currentChapterIndex) : book.currentChapterIndex
                            audio.onRequestNextChapter = onRequestNextChapter
                            audio.onRequestPreviousChapter = prevLoader
                            audio.startReading(
                                book: book,
                                bookTitle: book.name,
                                chapterTitle: prev.title,
                                chapterIndex: max(0, currentIdx - 1),
                                text: prev.body,
                                engine: engine,
                                apiKey: apiKey,
                                preserveSleepTimer: true
                            )
                        }
                    }
                } else {
                    audio.previousSegment()
                }
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 18))
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(onRequestPreviousChapter == nil && audio.currentSegmentIndex <= 0)
            .accessibilityLabel(onRequestPreviousChapter != nil ? "上一章" : "上一句")

            Button {
                audio.seekBySeconds(-15)
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 22))
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(audio.segments.isEmpty)

            Button {
                handlePlayPauseTap()
            } label: {
                ZStack {
                    Circle()
                        .fill(ReadingTheme.accentFill)
                        .frame(width: 64, height: 64)
                    if audio.isSynthesizing {
                        ProgressView().tint(ReadingTheme.onAccent)
                    } else {
                        Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(ReadingTheme.onAccent)
                    }
                }
            }
            .buttonStyle(PureReadPressStyle())
            .accessibilityLabel(audio.isPlaying ? "暂停朗读" : "播放")
            .accessibilityIdentifier("audio.playPauseButton")

            Button {
                audio.seekBySeconds(15)
            } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 22))
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(audio.segments.isEmpty)

            Button {
                if let nextLoader = onRequestNextChapter {
                    Task {
                        let sameBook = audio.activeBook?.bookUrl == book.bookUrl
                        let index = (sameBook ? audio.currentChapterIndex ?? book.currentChapterIndex : book.currentChapterIndex) + 1
                        if let next = await nextLoader(index, .playback) {
                            let engine = container.defaultTTSEngine
                            let apiKey: String? = if let id = engine?.id {
                                await container.ttsConfigStore.loadAPIKey(forEngineId: id)
                            } else {
                                nil
                            }
                            audio.onRequestNextChapter = nextLoader
                            audio.onRequestPreviousChapter = onRequestPreviousChapter
                            audio.startReading(
                                book: book,
                                bookTitle: book.name,
                                chapterTitle: next.title,
                                chapterIndex: index,
                                text: next.body,
                                engine: engine,
                                apiKey: apiKey,
                                preserveSleepTimer: true
                            )
                        }
                    }
                } else {
                    audio.nextSegment()
                }
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 18))
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(onRequestNextChapter == nil && audio.segments.isEmpty)
            .accessibilityLabel(onRequestNextChapter != nil ? "下一章" : "下一句")
        }
        .foregroundStyle(ReadingTheme.ink)
        .buttonStyle(PureReadPressStyle())
        .frame(maxWidth: 400)
        .padding(.vertical, 2)
    }

    // MARK: - 听书工具栏

    private var bottomToolbar: some View {
        let timerLabel: String = {
            if audio.stopAfterCurrentChapter { return "本章末" }
            if let mins = audio.sleepMinutesRemaining { return "\(mins)分" }
            return "定时"
        }()
        let timerActive = audio.stopAfterCurrentChapter || audio.sleepMinutesRemaining != nil
        return HStack(spacing: 0) {
            PureReadSpeechTool(label: "倍速") {
                Text(String(format: "%.1f×", audio.speechRate))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            } action: { showSpeedSheet = true }

            PureReadSpeechTool(label: timerLabel) {
                Image(systemName: timerActive ? "timer.circle.fill" : "timer")
                    .font(.system(size: 18, weight: .regular))
            } action: { showTimerSheet = true }

            PureReadSpeechTool(label: "氛围") {
                Image(systemName: AmbientNoisePlayer.shared.kind == .off ? "cloud.rain" : "cloud.rain.fill")
                    .font(.system(size: 18, weight: .regular))
            } action: { showAmbientSheet = true }

            PureReadSpeechModeButton(audio: audio, book: book, isPresented: $showSpeechLevels)

            PureReadSpeechTool(label: "声源") {
                Image(systemName: "waveform.circle")
                    .font(.system(size: 18, weight: .regular))
            } action: { showVoicePicker = true }
        }
    }

    private func formatMMSS(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - 睡着补救

    private func sleepRecoveryCard(_ record: PureReadListeningRecord) -> some View {
        PureReadSleepRecoveryCard(
            record: record,
            onJumpBack: {
                resolveSleepRecovery()
                Task {
                    let ok = await container.startListening(
                        book: book, anchor: record.lastInteractionAnchor, sentence: record.lastInteractionSentence
                    )
                    if !ok { Toast.show("未能加载该章节正文") }
                }
            },
            onContinueFromStop: {
                resolveSleepRecovery()
                guard let stop = record.stopAnchor else { return }
                Task {
                    let ok = await container.startListening(book: book, anchor: stop, sentence: nil)
                    if !ok { Toast.show("未能加载该章节正文") }
                }
            },
            onRecap: {
                resolveSleepRecovery()
                Task {
                    let context = await container.companionContext(book: book, anchor: record.lastInteractionAnchor)
                    recapContext = PureReadRecapContextItem(context: context)
                }
            },
            onDismiss: resolveSleepRecovery
        )
    }

    private func resolveSleepRecovery() {
        audio.acknowledgeSleepRecovery(for: book)
        withAnimation(PRMotion.fade) { sleepRecord = nil }
    }

    private func handlePlayPauseTap() {
        if audio.segments.isEmpty {
            Task {
                let engine = container.defaultTTSEngine
                let key: String?
                if let engine {
                    key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id)
                } else {
                    key = nil
                }
                audio.onRequestNextChapter = onRequestNextChapter
                audio.onRequestPreviousChapter = onRequestPreviousChapter
                audio.startReading(
                    book: book,
                    bookTitle: book.name,
                    chapterTitle: chapterTitle,
                    chapterIndex: audio.activeBook?.bookUrl == book.bookUrl ? audio.currentChapterIndex : book.currentChapterIndex,
                    text: chapterBody,
                    engine: engine,
                    apiKey: key,
                    preserveSleepTimer: true
                )
            }
        } else {
            audio.togglePlayPause()
        }
    }
}

/// 阅读菜单和沉浸听书共用图标行、标题基线与触控区域。
struct PureReadSpeechTool<Icon: View>: View {
    let label: String
    @ViewBuilder var icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: PRSpacing.xxs) {
                icon
                    .frame(minHeight: 22)
                Text(label)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .foregroundStyle(ReadingTheme.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PureReadPressStyle())
    }
}

/// 阅读菜单与沉浸听书共用同一个档位入口。
struct PureReadSpeechModeButton: View {
    @ObservedObject var audio: PureReadAudioPlaybackController
    let book: PureReadBook
    @Binding var isPresented: Bool
    var label: String = "精听"
    var presentsSheet: Bool = true

    private var mode: PureReadSpeechMode {
        audio.speechMode(for: book)
    }

    var body: some View {
        let tool = PureReadSpeechTool(label: label) {
            Text(mode.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(mode == .full ? ReadingTheme.ink : ReadingTheme.accent)
                .accessibilityHidden(true)
        } action: {
            isPresented = true
        }
        .accessibilityValue(mode.title)

        if presentsSheet {
            tool.sheet(isPresented: $isPresented) {
                ReadingNavigationStack {
                    PureReadSpeechModePicker(audio: audio, book: book)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { isPresented = false }
                            }
                        }
                }
                .readingScrollableHalfSheet(fraction: 0.76)
            }
        } else {
            tool
        }
    }
}

private struct PureReadAirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = UIColor.label
        view.tintColor = UIColor.label
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// `.sheet(item:)` 需要的可识别包装。
private struct PureReadRecapContextItem: Identifiable {
    let id = UUID()
    let context: PureReadCompanionContext
}
