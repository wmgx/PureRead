import PureReadModels
import PureReadTTS
import SwiftUI

/// 沉浸式听书播放面板：真封面、可点击跳转的同步滚动文稿、可拖动进度条、5 键统一图文操作栏（倍速 / 定时 / 氛围 / 声源 / 设置）。
struct PureReadImmersiveAudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var audio: PureReadAudioPlaybackController

    let book: PureReadBook
    let chapterTitle: String
    let chapterBody: String
    var onRequestNextChapter: (() async -> (title: String, body: String)?)? = nil

    @State private var showAmbientSheet = false
    @State private var showTTSSettings = false
    @State private var showSpeedSheet = false
    @State private var showTimerSheet = false
    @State private var showQuickOptions = false
    @State private var followActiveSentence = true

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 16) {
                headerCard
                transcriptView
                progressStrip
                transportControls
                unifiedActionToolbar
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle("沉浸听书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("收起") { dismiss() }
                }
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
            .confirmationDialog("选择朗读倍速", isPresented: $showSpeedSheet, titleVisibility: .visible) {
                ForEach([0.8, 1.0, 1.2, 1.4, 1.6, 1.8, 2.0], id: \.self) { rate in
                    Button(String(format: "%.1fx", rate)) { audio.speechRate = rate }
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("睡眠定时关闭", isPresented: $showTimerSheet, titleVisibility: .visible) {
                Button("关闭定时") { audio.setSleepTimer(minutes: nil) }
                ForEach([15, 30, 45, 60, 90], id: \.self) { mins in
                    Button("\(mins) 分钟后停止") { audio.setSleepTimer(minutes: mins) }
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showQuickOptions) {
                quickOptionsSheet
            }
            .onAppear {
                if let onRequestNextChapter {
                    audio.onRequestNextChapter = onRequestNextChapter
                }
            }
        }
    }

    // MARK: - 头部真封面与状态

    private var headerCard: some View {
        HStack(spacing: 14) {
            PureReadBookCoverView(
                title: book.name,
                author: book.author,
                coverURL: book.customCoverUrl ?? book.coverUrl,
                cornerRadius: 10
            )
            .frame(width: 56, height: 76)

            VStack(alignment: .leading, spacing: 5) {
                Text(book.name)
                    .font(.headline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(1)
                Text(audio.currentChapterTitle.isEmpty ? chapterTitle : audio.currentChapterTitle)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    statusChip(container.defaultTTSEngine?.name ?? "系统离线语音")
                    if audio.prefetchedCount > 0 {
                        statusChip("已缓冲 \(audio.prefetchedCount) 段")
                    }
                    if let mins = audio.sleepMinutesRemaining {
                        statusChip("\(mins)m 定时")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    private func statusChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(ReadingTheme.secondaryInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ReadingTheme.accentSoft, in: Capsule())
            .lineLimit(1)
    }

    // MARK: - 同步滚动字幕文稿（支持点击任意句跳转）

    private var transcriptView: some View {
        ZStack(alignment: .bottomTrailing) {
            if audio.segments.isEmpty {
                transcriptEmptyPlaceholder
            } else {
                transcriptList
            }

            if let err = audio.lastError {
                transcriptErrorBanner(err)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
    }

    private var transcriptEmptyPlaceholder: some View {
        let trimmed = chapterBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = trimmed.count > 130 ? String(trimmed.prefix(130)) + "…" : trimmed
        return VStack(spacing: 8) {
            Text(preview)
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .lineSpacing(6)
                .multilineTextAlignment(.leading)
            Text("点击下方播放键开始连续听书（支持锁屏自动续播与跨章连播）")
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.75))
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var transcriptList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(audio.segments.enumerated()), id: \.offset) { idx, seg in
                        transcriptRow(index: idx, segment: seg)
                            .id(idx)
                    }
                }
                .padding(12)
            }
            .onChange(of: audio.currentSegmentIndex) { newIdx in
                if followActiveSentence {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        proxy.scrollTo(newIdx, anchor: .center)
                    }
                }
            }
        }
    }

    private func transcriptRow(index: Int, segment: PureReadDialogueSegment) -> some View {
        let isCurrent = index == audio.currentSegmentIndex
        return Button {
            followActiveSentence = true
            audio.seekToSegment(index)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(isCurrent ? ReadingTheme.accent : Color.clear)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 3) {
                    if let speaker = segment.inferredSpeaker, !speaker.isEmpty {
                        Text(speaker)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    Text(segment.text)
                        .font(isCurrent ? .body.weight(.semibold) : .subheadline)
                        .foregroundStyle(isCurrent ? ReadingTheme.ink : ReadingTheme.secondaryInk.opacity(0.72))
                        .lineSpacing(5)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(
                isCurrent ? ReadingTheme.accentSoft.opacity(0.75) : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func transcriptErrorBanner(_ err: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
            Text(err)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button("重试") {
                audio.seekToSegment(audio.currentSegmentIndex)
            }
            .font(.caption.weight(.semibold))
        }
        .foregroundStyle(ReadingTheme.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(ReadingTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ReadingTheme.separator, lineWidth: 0.6)
        }
        .padding(10)
    }

    // MARK: - 可拖动进度条

    private var progressStrip: some View {
        let total = max(1, audio.segments.count)
        let current = min(total, audio.currentSegmentIndex + 1)
        let pct = audio.segments.isEmpty ? 0 : Int((Double(current) / Double(total) * 100).rounded())

        return VStack(spacing: 6) {
            if audio.segments.count > 1 {
                Slider(
                    value: Binding(
                        get: { Double(audio.currentSegmentIndex) },
                        set: { audio.seekToSegment(Int($0.rounded())) }
                    ),
                    in: 0...Double(audio.segments.count - 1),
                    step: 1
                )
                .tint(ReadingTheme.accent)
            } else {
                ProgressView(value: audio.segments.isEmpty ? 0 : 1)
                    .tint(ReadingTheme.accent)
            }
            HStack {
                Text(audio.segments.isEmpty ? "准备朗读" : "第 \(current) / \(total) 句")
                Spacer()
                Text(audio.isSynthesizing ? "缓冲中…" : "\(pct)%")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(ReadingTheme.secondaryInk)
        }
    }

    // MARK: - 主播放控制区

    private var transportControls: some View {
        HStack(spacing: 34) {
            Button {
                audio.previousSegment()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .disabled(audio.currentSegmentIndex <= 0)

            Button {
                handlePlayPauseTap()
            } label: {
                ZStack {
                    Circle()
                        .fill(ReadingTheme.accent)
                        .frame(width: 66, height: 66)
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

            Button {
                audio.nextSegment()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .disabled(audio.segments.isEmpty)
        }
        .foregroundStyle(ReadingTheme.accent)
    }

    // MARK: - 统一 5 键图文底部操作栏

    private var unifiedActionToolbar: some View {
        HStack(spacing: 0) {
            toolbarItem(label: "倍速") {
                Text(String(format: "%.1fx", audio.speechRate))
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            } action: { showSpeedSheet = true }

            toolbarItem(label: audio.sleepMinutesRemaining.map { "\($0)分" } ?? "定时") {
                Image(systemName: audio.sleepMinutesRemaining == nil ? "timer" : "timer.circle.fill")
                    .font(.system(size: 18, weight: .medium))
            } action: { showTimerSheet = true }

            toolbarItem(label: "氛围") {
                Image(systemName: AmbientNoisePlayer.shared.kind == .off ? "cloud.rain" : "cloud.rain.fill")
                    .font(.system(size: 18, weight: .medium))
            } action: { showAmbientSheet = true }

            toolbarItem(label: "声源") {
                Image(systemName: "waveform.circle")
                    .font(.system(size: 18, weight: .medium))
            } action: { showTTSSettings = true }

            toolbarItem(label: "设置") {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18, weight: .medium))
            } action: { showQuickOptions = true }
        }
        .padding(.vertical, 10)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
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
                    .foregroundStyle(ReadingTheme.accent)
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

    private var quickOptionsSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("听书偏好") {
                    Toggle("对话角色自动变调区分", isOn: $audio.enableDialoguePitch)
                    Toggle("字幕跟随当前朗读句", isOn: $followActiveSentence)
                    Button("管理在线语音与音色") {
                        showQuickOptions = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            showTTSSettings = true
                        }
                    }
                }
            }
            .navigationTitle("听书设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showQuickOptions = false }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.36)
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
