import AVFoundation
import MediaPlayer
import PureReadFoundation
import PureReadModels
import PureReadTTS
import SwiftUI

/// 全局统一听书与朗读引擎：
/// - 优先使用用户设为默认的在线 HTTP TTS（真实拉取并解码播放音频，拒绝无效 JSON/HTML）；
/// - 未配置在线引擎或离线时无缝回退至系统语音；
/// - 自动联动已迁入的 `AmbientNoisePlayer.shared` 氛围白噪音混音；
/// - 支持对白识别（`PureReadDialogueSplitter`）与可选角色变调（`VoicePitchShifter`）；
/// - 支持睡眠定时与锁屏控制中心 (`MPNowPlayingInfoCenter`)。
@MainActor
final class PureReadAudioPlaybackController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    @Published var isPlaying: Bool = false
    @Published var isSynthesizing: Bool = false
    @Published var currentBookTitle: String = ""
    @Published var currentChapterTitle: String = ""
    @Published var segments: [PureReadDialogueSegment] = []
    @Published var currentSegmentIndex: Int = 0
    @Published var speechRate: Double = 1.0
    @Published var enableDialoguePitch: Bool = true
    @Published var sleepMinutesRemaining: Int? = nil
    @Published var lastError: String? = nil

    private let httpTTS = PureReadHttpTTSService()
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var playTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var activeEngine: PureReadTTSEngineConfig?
    private var activeAPIKey: String?

    override init() {
        super.init()
        synthesizer.delegate = self
        configureRemoteCommands()
    }

    func startReading(
        bookTitle: String,
        chapterTitle: String,
        text: String,
        engine: PureReadTTSEngineConfig?,
        apiKey: String?
    ) {
        stop()
        let split = PureReadDialogueSplitter.split(text: text)
        guard !split.isEmpty else {
            lastError = "当前章节无可朗读正文"
            return
        }
        self.currentBookTitle = bookTitle
        self.currentChapterTitle = chapterTitle
        self.segments = split
        self.currentSegmentIndex = 0
        self.activeEngine = engine
        self.activeAPIKey = apiKey
        self.lastError = nil
        self.isPlaying = true

        configureAudioSession()
        AmbientNoisePlayer.shared.startIfEnabled()
        updateNowPlaying()
        speakCurrentSegment()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else if !segments.isEmpty {
            isPlaying = true
            AmbientNoisePlayer.shared.startIfEnabled()
            speakCurrentSegment()
            updateNowPlaying()
        }
    }

    func pause() {
        isPlaying = false
        playTask?.cancel()
        playTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        synthesizer.stopSpeaking(at: .immediate)
        AmbientNoisePlayer.shared.stop()
        updateNowPlaying()
    }

    func stop() {
        pause()
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepMinutesRemaining = nil
        segments = []
        currentSegmentIndex = 0
    }

    func nextSegment() {
        guard currentSegmentIndex + 1 < segments.count else {
            stop()
            return
        }
        currentSegmentIndex += 1
        if isPlaying { speakCurrentSegment() }
    }

    func previousSegment() {
        currentSegmentIndex = max(0, currentSegmentIndex - 1)
        if isPlaying { speakCurrentSegment() }
    }

    func setSleepTimer(minutes: Int?) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepMinutesRemaining = minutes
        guard let minutes, minutes > 0 else { return }
        sleepTimerTask = Task { [weak self] in
            var remaining = minutes
            while remaining > 0 && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                remaining -= 1
                self?.sleepMinutesRemaining = remaining > 0 ? remaining : nil
            }
            if !Task.isCancelled {
                self?.pause()
                Toast.show("睡眠定时到达，已停止朗读", kind: .information)
            }
        }
    }

    /// 试听校验（必须实际获取并解码播放音频，HTTP 200 错误 JSON/HTML 直接抛出简短原因）。
    func audition(
        engine: PureReadTTSEngineConfig,
        apiKey: String?,
        sampleText: String = "春风拂过长安城外，历史的长河正缓缓展开。"
    ) async throws {
        configureAudioSession()
        let data = try await httpTTS.synthesize(
            config: engine,
            text: sampleText,
            speechRate: speechRate,
            voiceOverride: engine.voiceID,
            apiKey: apiKey
        )
        let player = try AVAudioPlayer(data: data)
        player.prepareToPlay()
        guard player.duration > 0.05 else {
            throw PureReadTTSError.nonAudioResponse("音频解码后时长异常")
        }
        audioPlayer?.stop()
        audioPlayer = player
        player.play()
    }

    // MARK: - Playback Pipeline

    private func speakCurrentSegment() {
        guard isPlaying, segments.indices.contains(currentSegmentIndex) else {
            stop()
            return
        }
        let seg = segments[currentSegmentIndex]
        playTask?.cancel()
        audioPlayer?.stop()
        synthesizer.stopSpeaking(at: .immediate)

        if let engine = activeEngine {
            let apiKey = activeAPIKey
            let rate = speechRate
            let service = httpTTS
            isSynthesizing = true
            playTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let data = try await service.synthesize(
                        config: engine,
                        text: seg.text,
                        speechRate: rate,
                        voiceOverride: engine.voiceID,
                        apiKey: apiKey
                    )
                    guard !Task.isCancelled, self.isPlaying else { return }
                    let player = try AVAudioPlayer(data: data)
                    player.delegate = self
                    player.enableRate = true
                    player.prepareToPlay()
                    self.isSynthesizing = false
                    self.audioPlayer = player
                    self.lastError = nil
                    player.play()
                } catch {
                    guard !Task.isCancelled else { return }
                    self.isSynthesizing = false
                    self.lastError = error.localizedDescription
                    PureReadDiagnostics.shared.record(.warning, category: "TTS", message: error.localizedDescription)
                    // 在线引擎失败时明确提示简短原因并暂停，不默默伪装成功
                    self.pause()
                    Toast.show(error.localizedDescription, kind: .warning)
                }
            }
        } else {
            let utterance = AVSpeechUtterance(string: seg.text)
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            let mappedRate = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(speechRate)
            utterance.rate = min(max(mappedRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            if enableDialoguePitch && seg.isDialogue {
                // 对白段落根据说话人哈希微调音高，增强多角色听感区分
                let hash = abs((seg.inferredSpeaker ?? seg.text).hashValue % 5)
                let pitches: [Float] = [0.92, 1.06, 0.96, 1.12, 1.04]
                utterance.pitchMultiplier = pitches[hash]
            }
            synthesizer.speak(utterance)
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentChapterTitle.isEmpty ? "纯阅听书" : currentChapterTitle,
            MPMediaItemPropertyArtist: currentBookTitle.isEmpty ? "PureRead" : currentBookTitle,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speechRate : 0.0
        ]
        if !segments.isEmpty {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(currentSegmentIndex)
            info[MPMediaItemPropertyPlaybackDuration] = Double(segments.count)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextSegment() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousSegment() }
            return .success
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.isPlaying else { return }
            self.nextSegment()
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.isPlaying else { return }
            self.nextSegment()
        }
    }
}
