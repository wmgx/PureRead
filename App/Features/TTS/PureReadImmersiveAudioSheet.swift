import PureReadModels
import SwiftUI

/// 沉浸式听书播放面板：统一 5 键图文操作栏（倍速 / 定时 / 氛围 / 声源 / 设置）、滑窗缓冲状态与无缝连播控制。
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

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 22) {
                headerCard
                subtitleBox
                progressStrip
                transportControls
                Spacer(minLength: 8)
                unifiedActionToolbar
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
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
                Button("15 分钟后停止") { audio.setSleepTimer(minutes: 15) }
                Button("30 分钟后停止") { audio.setSleepTimer(minutes: 30) }
                Button("60 分钟后停止") { audio.setSleepTimer(minutes: 60) }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showQuickOptions) {
                ReadingNavigationStack {
                    Form {
                        Section("朗读偏好") {
                            Toggle("对白角色自动变调", isOn: $audio.enableDialoguePitch)
                            PureReadLabeledRow("当前声源", value: container.defaultTTSEngine?.name ?? "系统离线语音")
                            PureReadLabeledRow("滑窗预取缓冲", value: "\(audio.prefetchedCount) 段就绪")
                        }
                        Section {
                            Text("已启用独占音频焦点与锁屏静音保活，支持后台无缝切段与章末自动连播下一章。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                .readingScrollableHalfSheet(fraction: 0.45)
            }
        }
    }

    private var headerCard: some View {
        VStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(ReadingTheme.accent.opacity(0.14))
                .frame(width: 84, height: 84)
                .overlay {
                    Image(systemName: audio.isPlaying ? "waveform" : "headphones")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(ReadingTheme.accent)
                }
            Text(book.name)
                .font(.title3.weight(.bold))
                .lineLimit(1)
            Text(audio.currentChapterTitle.isEmpty ? chapterTitle : audio.currentChapterTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.top, 14)
    }

    private var subtitleBox: some View {
        VStack(spacing: 8) {
            if audio.segments.indices.contains(audio.currentSegmentIndex) {
                let seg = audio.segments[audio.currentSegmentIndex]
                if seg.isDialogue, let speaker = seg.inferredSpeaker {
                    Text("对白 · \(speaker)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(ReadingTheme.accent.opacity(0.16), in: Capsule())
                        .foregroundStyle(ReadingTheme.accent)
                }
                Text(seg.text)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .lineSpacing(5)
                    .lineLimit(4)
            } else {
                Text("点击下方播放键开始听书，支持后台锁屏与章末自动连播。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let err = audio.lastError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 92)
        .padding(.horizontal, 8)
    }

    private var progressStrip: some View {
        VStack(spacing: 6) {
            let total = max(1, audio.segments.count)
            ProgressView(value: Double(min(audio.currentSegmentIndex + 1, total)), total: Double(total))
                .tint(ReadingTheme.accent)
            HStack {
                Text(audio.isSynthesizing ? "正在预取音频…" : "第 \(min(audio.currentSegmentIndex + 1, total)) / \(total) 句")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if container.defaultTTSEngine != nil {
                    Text("已缓冲 \(audio.prefetchedCount) 句")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: 42) {
            Button { audio.previousSegment() } label: {
                Image(systemName: "backward.fill").font(.title2)
            }
            .foregroundStyle(.primary)

            Button {
                if audio.isPlaying {
                    audio.pause()
                } else if !audio.segments.isEmpty {
                    audio.togglePlayPause()
                } else {
                    Task { await startPlayback() }
                }
            } label: {
                Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(ReadingTheme.accent)
            }

            Button { audio.nextSegment() } label: {
                Image(systemName: "forward.fill").font(.title2)
            }
            .foregroundStyle(.primary)
        }
        .padding(.vertical, 6)
    }

    /// 统一 5 键图文操作栏：所有按键严格「等宽 + 上图标/数值 + 下双字中文标签」。
    private var unifiedActionToolbar: some View {
        HStack(spacing: 0) {
            toolbarItem(
                topText: String(format: "%.1fx", audio.speechRate),
                icon: nil,
                label: "倍速",
                isActive: abs(audio.speechRate - 1.0) > 0.05
            ) {
                showSpeedSheet = true
            }
            toolbarItem(
                topText: nil,
                icon: "timer",
                label: audio.sleepMinutesRemaining.map { "\($0)分" } ?? "定时",
                isActive: audio.sleepMinutesRemaining != nil
            ) {
                showTimerSheet = true
            }
            toolbarItem(
                topText: nil,
                icon: AmbientNoisePlayer.shared.kind == .off ? "cloud.rain" : AmbientNoisePlayer.shared.kind.icon,
                label: "氛围",
                isActive: AmbientNoisePlayer.shared.kind != .off
            ) {
                showAmbientSheet = true
            }
            toolbarItem(
                topText: nil,
                icon: "waveform.circle",
                label: "声源",
                isActive: container.defaultTTSEngine != nil
            ) {
                showTTSSettings = true
            }
            toolbarItem(
                topText: nil,
                icon: "slider.horizontal.3",
                label: "设置",
                isActive: false
            ) {
                showQuickOptions = true
            }
        }
        .padding(.vertical, 12)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func toolbarItem(
        topText: String?,
        icon: String?,
        label: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Group {
                    if let topText {
                        Text(topText)
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    } else if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 18, weight: .medium))
                    }
                }
                .frame(height: 22)
                .foregroundStyle(isActive ? ReadingTheme.accent : .primary)

                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(isActive ? ReadingTheme.accent : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func startPlayback() async {
        audio.onRequestNextChapter = onRequestNextChapter
        let engine = container.defaultTTSEngine
        let key: String?
        if let engine {
            key = await container.ttsConfigStore.loadAPIKey(forEngineId: engine.id)
        } else {
            key = nil
        }
        audio.startReading(
            bookTitle: book.name,
            chapterTitle: chapterTitle,
            text: chapterBody,
            engine: engine,
            apiKey: key
        )
    }
}
