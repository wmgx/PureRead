import AVKit
import PureReadModels
import PureReadTTS
import SwiftUI

/// 全屏沉浸听书播放器（对齐原版全屏氛围底幕 + 无框歌词流渐隐字幕 + 5 键播放控制 + 6 键无框底部工具栏）。
struct PureReadImmersiveAudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var audio: PureReadAudioPlaybackController

    let book: PureReadBook
    let chapterTitle: String
    let chapterBody: String
    var onRequestPreviousChapter: (() async -> (title: String, body: String)?)? = nil
    var onRequestNextChapter: (() async -> (title: String, body: String)?)? = nil
    var onOpenTOC: (() -> Void)? = nil

    @State private var showAmbientSheet = false
    @State private var showTTSSettings = false
    @State private var showVoicePicker = false
    @State private var showSpeedSheet = false
    @State private var showTimerSheet = false
    @State private var followActiveSentence = true
    @State private var dismissDragY: CGFloat = 0
    @State private var recenterToken = UUID()

    private var atmosphericBackground: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [Color(red: 0.11, green: 0.11, blue: 0.13), Color(red: 0.07, green: 0.07, blue: 0.08)]
                : [Color(red: 0.985, green: 0.975, blue: 0.960), Color(red: 0.960, green: 0.955, blue: 0.950)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    var body: some View {
        ZStack {
            atmosphericBackground

            VStack(spacing: 14) {
                VStack(spacing: 12) {
                    topChromeBar
                    headerBookInfo
                }
                .contentShape(Rectangle())
                .highPriorityGesture(pullDownDismissGesture)

                borderlessLyricTranscript
                progressStrip
                fiveButtonTransportControls
                sixButtonBottomBar
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .offset(y: max(0, dismissDragY))

            PureReadDampedEdgeBackOverlay(
                enabled: PureReadEdgeBackSettings.isEnabled
                    && !showAmbientSheet
                    && !showTTSSettings
                    && !showVoicePicker
                    && !showSpeedSheet
                    && !showTimerSheet,
                allowRightEdge: PureReadEdgeBackSettings.allowBothSides
            ) {
                dismiss()
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showAmbientSheet) {
            AmbientSoundPickerSheet(player: AmbientNoisePlayer.shared)
        }
        .sheet(isPresented: $showTTSSettings) {
            ReadingNavigationStack {
                PureReadTTSSettingsView()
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
        .confirmationDialog("睡眠定时关闭", isPresented: $showTimerSheet, titleVisibility: .visible) {
            Button("关闭定时") {
                audio.stopAfterCurrentChapter = false
                audio.setSleepTimer(minutes: nil)
            }
            Button("播完本章停止") {
                audio.setSleepTimer(minutes: nil)
                audio.stopAfterCurrentChapter = true
                Toast.show("将在本章朗读结束后自动停止")
            }
            ForEach([15, 30, 45, 60, 90], id: \.self) { mins in
                Button("\(mins) 分钟后停止") {
                    audio.stopAfterCurrentChapter = false
                    audio.setSleepTimer(minutes: mins)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            if let onRequestNextChapter {
                audio.onRequestNextChapter = onRequestNextChapter
            }
            if let onRequestPreviousChapter {
                audio.onRequestPreviousChapter = onRequestPreviousChapter
            }
        }
    }

    // MARK: - 顶部全屏栏（左收起 + 中悬浮状态胶囊 + 右声源设置与 AirPlay）

    private var topChromeBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起")

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: audio.isPlaying ? "waveform" : "headphones")
                    .font(.caption.weight(.semibold))
                Text(audio.isPlaying ? "沉浸听书中" : "沉浸听书")
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(ReadingTheme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(ReadingTheme.surface.opacity(0.92), in: Capsule())
            .shadow(color: .black.opacity(0.05), radius: 8, y: 2)

            Spacer()

            HStack(spacing: 8) {
                Button { showTTSSettings = true } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)

                PureReadAirPlayPicker()
                    .frame(width: 30, height: 30)
            }
        }
        .padding(.top, 4)
    }

    // MARK: - 书籍真封面与元信息

    private var headerBookInfo: some View {
        HStack(spacing: 14) {
            PureReadBookCoverView(
                title: book.name,
                author: book.author,
                coverURL: book.customCoverUrl ?? book.coverUrl,
                cornerRadius: 7
            )
            .frame(width: 52, height: 72)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.headline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(1)
                Text(book.author.isEmpty ? (container.defaultTTSEngine?.name ?? "系统离线语音") : book.author)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                Text(audio.currentChapterTitle.isEmpty ? chapterTitle : audio.currentChapterTitle)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 无框歌词流同步字幕（顶部底部柔边渐隐 + 当前句左竖杠高亮）

    private var displayParagraphs: [String] {
        if !audio.segments.isEmpty {
            return audio.segments.map(\.text)
        }
        return chapterBody
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var borderlessLyricTranscript: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(displayParagraphs.enumerated()), id: \.offset) { idx, line in
                            let activeIndex = audio.segments.isEmpty ? 0 : audio.currentSegmentIndex
                            let isCurrent = idx == activeIndex
                            Button {
                                if !audio.segments.isEmpty {
                                    followActiveSentence = true
                                    audio.seekToSegment(idx)
                                } else {
                                    handlePlayPauseTap()
                                }
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(isCurrent ? ReadingTheme.accent : Color.clear)
                                        .frame(width: 3)
                                    Text(line)
                                        .font(isCurrent ? .body.weight(.semibold) : .subheadline)
                                        .foregroundStyle(isCurrent ? ReadingTheme.ink : ReadingTheme.secondaryInk.opacity(0.68))
                                        .lineSpacing(6)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, isCurrent ? 10 : 4)
                                .padding(.horizontal, isCurrent ? 12 : 4)
                                .background(
                                    isCurrent ? ReadingTheme.surface.opacity(colorScheme == .dark ? 0.55 : 0.78) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .id(idx)
                        }
                    }
                    .padding(.vertical, 24)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if abs(value.translation.height) > 6 && !audio.segments.isEmpty {
                                followActiveSentence = false
                            }
                        }
                )
                .onChange(of: audio.currentSegmentIndex) { newIdx in
                    if followActiveSentence {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                }
                .onAppear {
                    let target = audio.segments.isEmpty ? 0 : audio.currentSegmentIndex
                    if target > 0 {
                        DispatchQueue.main.async {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
                .onChange(of: recenterToken) { _ in
                    let target = audio.segments.isEmpty ? 0 : audio.currentSegmentIndex
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.90),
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
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(ReadingTheme.accentFill, in: Capsule())
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                if let err = audio.lastError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle").font(.caption)
                        Text(err).font(.caption).lineLimit(2)
                        Spacer()
                        Button("重试") { audio.seekToSegment(audio.currentSegmentIndex) }
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
                }
            }
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pullDownDismissGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard dy > 0 && dy > abs(dx) * 1.2 else { return }
                dismissDragY = dy
            }
            .onEnded { value in
                let dy = value.translation.height
                let predicted = value.predictedEndTranslation.height
                if dy > 90 || predicted > 180 {
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        dismissDragY = 0
                    }
                }
            }
    }

    // MARK: - 可拖动时间/百分比进度条

    private var progressStrip: some View {
        let totalCount = max(1, audio.segments.count)
        let currentIdx = audio.segments.isEmpty ? 0 : min(totalCount - 1, audio.currentSegmentIndex)
        let pct = audio.segments.isEmpty ? 0 : Int((Double(currentIdx + 1) / Double(totalCount) * 100).rounded())
        let activeBody = audio.activeChapterBody.isEmpty ? chapterBody : audio.activeChapterBody
        let estTotalSec = max(1, Int(Double(activeBody.count) / max(1.0, 4.0 * audio.speechRate)))
        let estElapsedSec = Int(Double(estTotalSec) * Double(pct) / 100.0)

        return VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { Double(currentIdx) },
                    set: { val in
                        if !audio.segments.isEmpty {
                            audio.seekToSegment(Int(val.rounded()))
                        }
                    }
                ),
                in: 0...Double(max(1, totalCount - 1)),
                step: 1
            )
            .tint(colorScheme == .dark ? .white : ReadingTheme.accent)
            .disabled(audio.segments.isEmpty)

            HStack {
                Text(formatMMSS(estElapsedSec))
                Spacer()
                Text("本章 \(pct)%")
                Spacer()
                Text(formatMMSS(estTotalSec))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(ReadingTheme.secondaryInk)
        }
    }

    // MARK: - 5 键播放控制（上章 / 回退 / 播放圆钮 / 前进 / 下章）

    private var fiveButtonTransportControls: some View {
        HStack(spacing: 22) {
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
                            audio.startReading(
                                book: book,
                                bookTitle: book.name,
                                chapterTitle: prev.title,
                                chapterIndex: audio.currentChapterIndex.map { max(0, $0 - 1) },
                                text: prev.body,
                                engine: engine,
                                apiKey: apiKey
                            )
                        }
                    }
                } else {
                    audio.previousSegment()
                }
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 18))
                    .frame(width: 40, height: 40)
            }
            .disabled(onRequestPreviousChapter == nil && audio.currentSegmentIndex <= 0)
            .accessibilityLabel(onRequestPreviousChapter != nil ? "上一章" : "上一句")

            Button {
                audio.seekBySeconds(-15)
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 22))
                    .frame(width: 44, height: 44)
            }
            .disabled(audio.segments.isEmpty)

            Button {
                handlePlayPauseTap()
            } label: {
                ZStack {
                    Circle()
                        .fill(ReadingTheme.accent)
                        .frame(width: 64, height: 64)
                    if audio.isSynthesizing {
                        ProgressView().tint(ReadingTheme.canvas)
                    } else {
                        Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(ReadingTheme.canvas)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("audio.playPauseButton")

            Button {
                audio.seekBySeconds(15)
            } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 22))
                    .frame(width: 44, height: 44)
            }
            .disabled(audio.segments.isEmpty)

            Button {
                if let nextLoader = onRequestNextChapter {
                    Task {
                        if let next = await nextLoader() {
                            let engine = container.defaultTTSEngine
                            let apiKey: String? = if let id = engine?.id {
                                await container.ttsConfigStore.loadAPIKey(forEngineId: id)
                            } else {
                                nil
                            }
                            audio.startReading(
                                book: book,
                                bookTitle: book.name,
                                chapterTitle: next.title,
                                chapterIndex: audio.currentChapterIndex.map { $0 + 1 },
                                text: next.body,
                                engine: engine,
                                apiKey: apiKey
                            )
                        }
                    }
                } else {
                    audio.nextSegment()
                }
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 18))
                    .frame(width: 40, height: 40)
            }
            .disabled(onRequestNextChapter == nil && audio.segments.isEmpty)
            .accessibilityLabel(onRequestNextChapter != nil ? "下一章" : "下一句")
        }
        .foregroundStyle(ReadingTheme.ink)
        .padding(.vertical, 4)
    }

    // MARK: - 统一 6 键无框图文底栏（倍速 / 定时 / 氛围 / 声源 / 目录 / 设置）

    private var sixButtonBottomBar: some View {
        let timerLabel: String = {
            if audio.stopAfterCurrentChapter { return "本章末" }
            if let mins = audio.sleepMinutesRemaining { return "\(mins)分" }
            return "定时"
        }()
        let timerActive = audio.stopAfterCurrentChapter || audio.sleepMinutesRemaining != nil
        return HStack(spacing: 0) {
            toolbarItem(label: "倍速") {
                Text(String(format: "%.1f×", audio.speechRate))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            } action: { showSpeedSheet = true }

            toolbarItem(label: timerLabel) {
                Image(systemName: timerActive ? "timer.circle.fill" : "timer")
                    .font(.system(size: 18, weight: .regular))
            } action: { showTimerSheet = true }

            toolbarItem(label: "氛围") {
                Image(systemName: AmbientNoisePlayer.shared.kind == .off ? "cloud.rain" : "cloud.rain.fill")
                    .font(.system(size: 18, weight: .regular))
            } action: { showAmbientSheet = true }

            toolbarItem(label: "声源") {
                Image(systemName: "waveform.circle")
                    .font(.system(size: 18, weight: .regular))
            } action: { showVoicePicker = true }

            toolbarItem(label: "目录") {
                Image(systemName: "list.bullet")
                    .font(.system(size: 18, weight: .regular))
            } action: {
                if let onOpenTOC { onOpenTOC() } else { dismiss() }
            }

            toolbarItem(label: "设置") {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18, weight: .regular))
            } action: { showTTSSettings = true }
        }
        .padding(.top, 4)
    }

    private func toolbarItem<Icon: View>(
        label: String,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                icon()
                    .frame(height: 22)
                    .foregroundStyle(ReadingTheme.ink)
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func formatMMSS(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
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
                audio.startReading(
                    book: book,
                    bookTitle: book.name,
                    chapterTitle: chapterTitle,
                    text: chapterBody,
                    engine: engine,
                    apiKey: key
                )
            }
        } else {
            audio.togglePlayPause()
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
