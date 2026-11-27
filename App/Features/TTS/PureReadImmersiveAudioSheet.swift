import PureReadModels
import SwiftUI

/// 沉浸式听书播放面板：展示当前章节进度、语速/睡眠定时、对话变调、氛围白噪音混音与语音引擎切换。
struct PureReadImmersiveAudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var audio: PureReadAudioPlaybackController

    let book: PureReadBook
    let chapterTitle: String
    let chapterBody: String

    @State private var showAmbientSheet = false
    @State private var showTTSSettings = false

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(ReadingTheme.accent.opacity(0.14))
                        .frame(width: 92, height: 92)
                        .overlay {
                            Image(systemName: audio.isPlaying ? "waveform" : "headphones")
                                .font(.system(size: 36, weight: .semibold))
                                .foregroundStyle(ReadingTheme.accent)
                        }
                    Text(book.name)
                        .font(.title3.weight(.bold))
                    Text(chapterTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.top, 12)

                if audio.segments.indices.contains(audio.currentSegmentIndex) {
                    let seg = audio.segments[audio.currentSegmentIndex]
                    VStack(spacing: 6) {
                        if seg.isDialogue, let speaker = seg.inferredSpeaker {
                            Text("对白 · \(speaker)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(ReadingTheme.accent.opacity(0.15), in: Capsule())
                                .foregroundStyle(ReadingTheme.accent)
                        }
                        Text(seg.text)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                            .padding(.horizontal)
                    }
                    .frame(minHeight: 72)
                }

                // 播放控制区
                HStack(spacing: 34) {
                    Button { audio.previousSegment() } label: {
                        Image(systemName: "backward.fill").font(.title2)
                    }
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
                            .font(.system(size: 62))
                            .foregroundStyle(ReadingTheme.accent)
                    }
                    Button { audio.nextSegment() } label: {
                        Image(systemName: "forward.fill").font(.title2)
                    }
                }

                // 语速、定时、白噪音与引擎控制
                Form {
                    Section("播放调节") {
                        HStack {
                            Text("语速")
                            Slider(value: $audio.speechRate, in: 0.6...2.0, step: 0.1)
                            Text(String(format: "%.1fx", audio.speechRate))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("睡眠定时")
                            Spacer()
                            Menu(audio.sleepMinutesRemaining.map { "\($0) 分钟" } ?? "关闭") {
                                Button("关闭") { audio.setSleepTimer(minutes: nil) }
                                Button("15 分钟") { audio.setSleepTimer(minutes: 15) }
                                Button("30 分钟") { audio.setSleepTimer(minutes: 30) }
                                Button("60 分钟") { audio.setSleepTimer(minutes: 60) }
                            }
                        }
                        Toggle("对白角色自动变调", isOn: $audio.enableDialoguePitch)
                    }

                    Section("伴奏与声源") {
                        Button {
                            showAmbientSheet = true
                        } label: {
                            HStack {
                                Label("背景氛围白噪音", systemImage: "cloud.rain")
                                Spacer()
                                Text(AmbientNoisePlayer.shared.kind.title).foregroundStyle(.secondary)
                            }
                        }
                        Button {
                            showTTSSettings = true
                        } label: {
                            HStack {
                                Label("当前朗读引擎", systemImage: "waveform.and.mic")
                                Spacer()
                                Text(container.defaultTTSEngine?.name ?? "系统离线语音")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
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
        }
    }

    private func startPlayback() async {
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
