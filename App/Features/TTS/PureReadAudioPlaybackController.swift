import AVFoundation
import MediaPlayer
import PureReadFoundation
import PureReadModels
import PureReadTTS
import SwiftUI
import UIKit

/// 工业级不断流听书引擎：
/// - 独占 `.playback` / `.spokenAudio` 音频会话（去掉 `.mixWithOthers`），确保锁屏控制中心与后台持续活跃；
/// - 3 段滑窗并发预取缓冲（播放第 `i` 段时提前合成 `i+1...i+3`），消除切段停顿与网络空窗断流；
/// - 锁屏静音保活器 + `UIApplication.beginBackgroundTask`，网络抖动等待合成时绝不被 iOS 挂起；
/// - 智能短句切分（≤160 字）+ 单段指数退避重试 2 次 + 离线系统语音单句自动托底（绝不因偶发单段异常整本停播）；
/// - 完整响应来电/语音中断自动恢复、耳机拔出暂停与章末自动连播下一章。
@MainActor
final class PureReadAudioPlaybackController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    @Published var isPlaying: Bool = false
    @Published var isSynthesizing: Bool = false
    @Published var currentBookTitle: String = ""
    @Published var currentChapterTitle: String = ""
    @Published var currentChapterIndex: Int? = nil
    @Published var activeBook: PureReadBook? = nil
    @Published var activeChapterBody: String = ""
    @Published var segments: [PureReadDialogueSegment] = []
    @Published var currentSegmentIndex: Int = 0
    @Published var prefetchedCount: Int = 0
    @Published var speechRate: Double = {
        let saved = UserDefaults.standard.double(forKey: "pureread.speechRate")
        return saved >= 0.5 && saved <= 2.5 ? saved : 1.0
    }() {
        didSet {
            let clamped = min(2.5, max(0.5, speechRate))
            if abs(clamped - speechRate) > 0.0001 {
                speechRate = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: "pureread.speechRate")
            if abs(clamped - oldValue) > 0.001 {
                cancelAllPrefetches()
                if isPlaying {
                    schedulePrefetchWindow(around: currentSegmentIndex + 1)
                }
                updateNowPlaying()
            }
        }
    }
    @Published var enableDialoguePitch: Bool = {
        UserDefaults.standard.object(forKey: "pureread.enableDialoguePitch") as? Bool ?? true
    }() {
        didSet {
            UserDefaults.standard.set(enableDialoguePitch, forKey: "pureread.enableDialoguePitch")
        }
    }
    @Published var sleepMinutesRemaining: Int? = nil
    @Published var lastError: String? = nil

    var hasActiveSession: Bool {
        !segments.isEmpty && !currentBookTitle.isEmpty
    }

    var progressFraction: Double {
        guard !segments.isEmpty else { return 0 }
        return min(1, max(0, Double(currentSegmentIndex + 1) / Double(segments.count)))
    }

    var currentSegmentText: String {
        guard segments.indices.contains(currentSegmentIndex) else { return "" }
        return segments[currentSegmentIndex].text
    }

    /// 章末自动连播下一章回调：返回 `(nextChapterTitle, nextChapterBody)` 则无缝续播，返回 `nil` 停止。
    var onRequestNextChapter: (() async -> (title: String, body: String)?)?
    var onRequestPreviousChapter: (() async -> (title: String, body: String)?)?
    var onRecordListeningSession: ((String, String, Date, Int) -> Void)?
    @Published var stopAfterCurrentChapter: Bool = false
    private var listenStartedAt: Date? = nil

    private let httpTTS = PureReadHttpTTSService()
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var auditionPlayer: AVAudioPlayer?
    private var keepAliveEngine: AVAudioEngine?
    private var keepAliveNode: AVAudioPlayerNode?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private var playTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var prefetchCache: [Int: Data] = [:]
    private var prefetchTasks: [Int: Task<Data?, Never>] = [:]
    private var activeEngine: PureReadTTSEngineConfig?
    private var activeAPIKey: String?
    private var generation: UInt64 = 0
    private var wasPlayingBeforeInterruption = false

    private let prefetchWindow = 3
    private let maxSegmentChars = 160

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
        configureRemoteCommands()
        installAudioSessionObservers()
    }

    func startReading(
        book: PureReadBook? = nil,
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int? = nil,
        text: String,
        engine: PureReadTTSEngineConfig?,
        apiKey: String?,
        startingAtText: String? = nil
    ) {
        stop(clearCallbacks: false)
        let split = Self.buildSpeakableSegments(
            from: text,
            maxChars: maxSegmentChars,
            bookName: book?.name ?? bookTitle,
            sourceUrl: book?.origin
        )
        guard !split.isEmpty else {
            lastError = "当前章节无可朗读正文"
            return
        }
        let startIndex = Self.findStartingSegmentIndex(in: split, matching: startingAtText)
        generation &+= 1
        if let book { self.activeBook = book }
        self.activeChapterBody = text
        self.currentBookTitle = bookTitle
        self.currentChapterTitle = chapterTitle
        self.currentChapterIndex = chapterIndex
        self.segments = split
        self.currentSegmentIndex = startIndex
        self.activeEngine = engine
        self.activeAPIKey = apiKey
        self.lastError = nil
        self.isPlaying = true
        self.listenStartedAt = Date()
        syncIdleTimer()

        configureAudioSession()
        startSilentKeepAliveIfNeeded()
        AmbientNoisePlayer.shared.startIfEnabled()
        updateNowPlaying()
        schedulePrefetchWindow(around: startIndex)
        speakCurrentSegment()
    }

    static func findStartingSegmentIndex(in segments: [PureReadDialogueSegment], matching startingAtText: String?) -> Int {
        guard let needleRaw = startingAtText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !needleRaw.isEmpty else { return 0 }
        let prefix24 = String(needleRaw.prefix(24))
        if let exact = segments.firstIndex(where: { $0.text == needleRaw }) {
            return exact
        }
        if let forward = segments.firstIndex(where: { $0.text.contains(prefix24) }) {
            return forward
        }
        if needleRaw.count >= 12 {
            let prefix12 = String(needleRaw.prefix(12))
            if let forwardShort = segments.firstIndex(where: { $0.text.contains(prefix12) }) {
                return forwardShort
            }
        }
        if needleRaw.count >= 6,
           let reverse = segments.firstIndex(where: {
               $0.text.count >= 6 && needleRaw.contains(String($0.text.prefix(min(18, $0.text.count))))
           }) {
            return reverse
        }
        return 0
    }

    func seekToSegment(_ index: Int) {
        guard segments.indices.contains(index) else { return }
        generation &+= 1
        playTask?.cancel()
        audioPlayer?.stop()
        synthesizer.stopSpeaking(at: .immediate)
        currentSegmentIndex = index
        lastError = nil
        isPlaying = true
        configureAudioSession()
        startSilentKeepAliveIfNeeded()
        schedulePrefetchWindow(around: index)
        speakCurrentSegment()
        updateNowPlaying()
    }

    func resume() {
        guard !isPlaying, !segments.isEmpty else { return }
        isPlaying = true
        listenStartedAt = Date()
        syncIdleTimer()
        configureAudioSession()
        startSilentKeepAliveIfNeeded()
        AmbientNoisePlayer.shared.startIfEnabled()
        schedulePrefetchWindow(around: currentSegmentIndex)
        speakCurrentSegment()
        updateNowPlaying()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func seekBySeconds(_ delta: TimeInterval) {
        if let player = audioPlayer, player.duration > 1.0 {
            let nextTime = player.currentTime + delta
            if nextTime < 0 {
                previousSegment()
            } else if nextTime >= player.duration - 0.1 {
                nextSegment()
            } else {
                player.currentTime = nextTime
            }
            return
        }
        if delta < 0 {
            previousSegment()
        } else {
            nextSegment()
        }
    }

    func pause() {
        flushListeningSessionIfNeeded()
        isPlaying = false
        isSynthesizing = false
        syncIdleTimer()
        playTask?.cancel()
        playTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        synthesizer.stopSpeaking(at: .immediate)
        stopSilentKeepAlive()
        endBackgroundAssertion()
        UnifiedSpeechAudioEngine.shared.isCoordinatedExternally = false
        AmbientNoisePlayer.shared.stop()
        updateNowPlaying()
    }

    private func syncIdleTimer() {
        let keepAwake = UserDefaults.standard.bool(forKey: "pureread.speechKeepScreenOn")
        UIApplication.shared.isIdleTimerDisabled = isPlaying && keepAwake
    }

    private func flushListeningSessionIfNeeded() {
        guard let started = listenStartedAt else { return }
        listenStartedAt = nil
        let elapsed = Int(Date().timeIntervalSince(started))
        guard elapsed >= 5 else { return }
        let url = activeBook?.bookUrl ?? currentBookTitle
        let title = activeBook?.name ?? currentBookTitle
        guard !url.isEmpty else { return }
        onRecordListeningSession?(url, title, started, elapsed)
    }

    func stop(clearCallbacks: Bool = false) {
        generation &+= 1
        pause()
        cancelAllPrefetches()
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepMinutesRemaining = nil
        stopAfterCurrentChapter = false
        segments = []
        currentSegmentIndex = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if clearCallbacks {
            onRequestNextChapter = nil
            onRequestPreviousChapter = nil
        }
    }

    func nextSegment() {
        if currentSegmentIndex + 1 < segments.count {
            currentSegmentIndex += 1
            pruneOldPrefetches(before: currentSegmentIndex)
            if isPlaying {
                schedulePrefetchWindow(around: currentSegmentIndex)
                speakCurrentSegment()
            }
            updateNowPlaying()
            return
        }

        if stopAfterCurrentChapter {
            stop()
            return
        }

        // 章末自动连播下一章（保持音频保活，锁屏也能无缝切章）
        guard isPlaying, let nextLoader = onRequestNextChapter else {
            stop()
            return
        }
        beginBackgroundAssertion()
        let gen = generation
        playTask?.cancel()
        playTask = Task { [weak self] in
            guard let self else { return }
            if let next = await nextLoader(),
               !Task.isCancelled,
               self.generation == gen,
               self.isPlaying {
                let nextSegments = Self.buildSpeakableSegments(
                    from: next.body,
                    maxChars: self.maxSegmentChars,
                    bookName: self.activeBook?.name ?? self.currentBookTitle,
                    sourceUrl: self.activeBook?.origin
                )
                if !nextSegments.isEmpty {
                    self.cancelAllPrefetches()
                    self.activeChapterBody = next.body
                    self.currentChapterTitle = next.title
                    if let idx = self.currentChapterIndex {
                        self.currentChapterIndex = idx + 1
                    }
                    self.segments = nextSegments
                    self.currentSegmentIndex = 0
                    self.updateNowPlaying()
                    self.schedulePrefetchWindow(around: 0)
                    self.speakCurrentSegment()
                    return
                }
            }
            if self.generation == gen {
                self.stop()
            }
        }
    }

    private func handleRemoteNextTrack() {
        let switchParagraph = UserDefaults.standard.bool(forKey: "pureread.speechHeadphoneParagraph")
        if switchParagraph || onRequestNextChapter == nil {
            nextSegment()
            return
        }
        guard let loader = onRequestNextChapter else { return }
        let gen = generation
        Task { [weak self] in
            guard let self, let next = await loader(), self.generation == gen else { return }
            let nextSegments = Self.buildSpeakableSegments(
                from: next.body,
                maxChars: self.maxSegmentChars,
                bookName: self.activeBook?.name ?? self.currentBookTitle,
                sourceUrl: self.activeBook?.origin
            )
            guard !nextSegments.isEmpty else { return }
            self.cancelAllPrefetches()
            self.activeChapterBody = next.body
            self.currentChapterTitle = next.title
            if let idx = self.currentChapterIndex { self.currentChapterIndex = idx + 1 }
            self.segments = nextSegments
            self.currentSegmentIndex = 0
            self.updateNowPlaying()
            if self.isPlaying {
                self.schedulePrefetchWindow(around: 0)
                self.speakCurrentSegment()
            }
        }
    }

    private func handleRemotePreviousTrack() {
        let switchParagraph = UserDefaults.standard.bool(forKey: "pureread.speechHeadphoneParagraph")
        if switchParagraph || onRequestPreviousChapter == nil {
            previousSegment()
            return
        }
        guard let loader = onRequestPreviousChapter else { return }
        let gen = generation
        Task { [weak self] in
            guard let self, let prev = await loader(), self.generation == gen else { return }
            let prevSegments = Self.buildSpeakableSegments(
                from: prev.body,
                maxChars: self.maxSegmentChars,
                bookName: self.activeBook?.name ?? self.currentBookTitle,
                sourceUrl: self.activeBook?.origin
            )
            guard !prevSegments.isEmpty else { return }
            self.cancelAllPrefetches()
            self.activeChapterBody = prev.body
            self.currentChapterTitle = prev.title
            if let idx = self.currentChapterIndex { self.currentChapterIndex = max(0, idx - 1) }
            self.segments = prevSegments
            self.currentSegmentIndex = 0
            self.updateNowPlaying()
            if self.isPlaying {
                self.schedulePrefetchWindow(around: 0)
                self.speakCurrentSegment()
            }
        }
    }

    func previousSegment() {
        currentSegmentIndex = max(0, currentSegmentIndex - 1)
        if isPlaying {
            schedulePrefetchWindow(around: currentSegmentIndex)
            speakCurrentSegment()
        }
        updateNowPlaying()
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

    /// 试听校验（必须实际获取并解码播放音频，独立试听通道，不中断后台书籍朗读）。
    func audition(
        engine: PureReadTTSEngineConfig,
        apiKey: String?,
        sampleText: String = "微风拂过青石巷口，远山暮色正缓缓降临。"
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
        auditionPlayer?.stop()
        auditionPlayer = player
        player.play()
    }

    func stopAudition() {
        auditionPlayer?.stop()
        auditionPlayer = nil
    }

    // MARK: - 智能短句切分（防止超长段导致远端 TTS 超时）

    static func buildSpeakableSegments(
        from text: String,
        maxChars: Int = 160,
        bookName: String? = nil,
        sourceUrl: String? = nil
    ) -> [PureReadDialogueSegment] {
        let skipClutter = UserDefaults.standard.object(forKey: "pureread.speechSkipClutter") as? Bool ?? true
        let pronunciationRules = PureReadPronunciationStore.load().filter { rule in
            guard rule.isEnabled else { return false }
            let scope = rule.bookScope.trimmingCharacters(in: .whitespacesAndNewlines)
            if scope.isEmpty { return true }
            let tokens = scope.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return tokens.contains { token in
                (bookName?.localizedCaseInsensitiveContains(token) ?? false) ||
                (sourceUrl?.localizedCaseInsensitiveContains(token) ?? false)
            }
        }
        let clutterMarkers = ["求月票", "求推荐票", "求订阅", "求打赏", "求收藏", "投月票", "投推荐票", "本章完", "未完待续"]
        let rawSegments = PureReadDialogueSplitter.split(text: text)
        var result: [PureReadDialogueSegment] = []
        var nextID = 0
        let sentenceDelims = CharacterSet(charactersIn: "。！？；!?;…")

        for seg in rawSegments {
            var trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if skipClutter && trimmed.count <= 48 && clutterMarkers.contains(where: { trimmed.contains($0) }) {
                continue
            }
            for rule in pronunciationRules where !rule.original.isEmpty {
                if rule.isRegex, let regex = try? NSRegularExpression(pattern: rule.original) {
                    let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                    trimmed = regex.stringByReplacingMatches(in: trimmed, range: nsRange, withTemplate: rule.replacement)
                } else {
                    trimmed = trimmed.replacingOccurrences(of: rule.original, with: rule.replacement)
                }
            }
            // 过滤纯标点/不可朗读符号段
            let hasReadable = trimmed.unicodeScalars.contains {
                CharacterSet.alphanumerics.contains($0) || ($0.value >= 0x4E00 && $0.value <= 0x9FFF)
            }
            guard hasReadable else { continue }

            if trimmed.count <= maxChars {
                result.append(PureReadDialogueSegment(
                    id: nextID,
                    text: trimmed,
                    isDialogue: seg.isDialogue,
                    inferredSpeaker: seg.inferredSpeaker
                ))
                nextID += 1
            } else {
                var current = ""
                for ch in trimmed {
                    current.append(ch)
                    let isDelim = ch.unicodeScalars.allSatisfy { sentenceDelims.contains($0) }
                    if current.count >= maxChars || (current.count >= maxChars / 2 && isDelim) {
                        let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !piece.isEmpty {
                            result.append(PureReadDialogueSegment(
                                id: nextID,
                                text: piece,
                                isDialogue: seg.isDialogue,
                                inferredSpeaker: seg.inferredSpeaker
                            ))
                            nextID += 1
                        }
                        current = ""
                    }
                }
                let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    result.append(PureReadDialogueSegment(
                        id: nextID,
                        text: tail,
                        isDialogue: seg.isDialogue,
                        inferredSpeaker: seg.inferredSpeaker
                    ))
                    nextID += 1
                }
            }
        }
        return result
    }

    // MARK: - 滑窗预取缓冲队列

    private func schedulePrefetchWindow(around index: Int) {
        guard let engine = activeEngine else { return }
        let apiKey = activeAPIKey
        let rate = speechRate
        let service = httpTTS
        let gen = generation

        let upper = min(segments.count - 1, index + prefetchWindow)
        guard index <= upper else { return }
        for targetIdx in index...upper {
            if prefetchCache[targetIdx] != nil || prefetchTasks[targetIdx] != nil { continue }
            let text = segments[targetIdx].text
            prefetchTasks[targetIdx] = Task { [weak self] in
                let data = await Self.synthesizeWithRetry(
                    service: service,
                    engine: engine,
                    text: text,
                    rate: rate,
                    apiKey: apiKey
                )
                await MainActor.run {
                    guard let self, self.generation == gen else { return }
                    self.prefetchTasks.removeValue(forKey: targetIdx)
                    if let data {
                        self.prefetchCache[targetIdx] = data
                        self.prefetchedCount = self.prefetchCache.count
                    }
                }
                return data
            }
        }
    }

    private func pruneOldPrefetches(before index: Int) {
        for key in Array(prefetchCache.keys) where key < index {
            prefetchCache.removeValue(forKey: key)
        }
        for (key, task) in prefetchTasks where key < index {
            task.cancel()
            prefetchTasks.removeValue(forKey: key)
        }
        prefetchedCount = prefetchCache.count
    }

    private func cancelAllPrefetches() {
        for task in prefetchTasks.values { task.cancel() }
        prefetchTasks.removeAll()
        prefetchCache.removeAll()
        prefetchedCount = 0
    }

    private nonisolated static func synthesizeWithRetry(
        service: PureReadHttpTTSService,
        engine: PureReadTTSEngineConfig,
        text: String,
        rate: Double,
        apiKey: String?
    ) async -> Data? {
        for attempt in 0..<2 {
            if Task.isCancelled { return nil }
            do {
                return try await service.synthesize(
                    config: engine,
                    text: text,
                    speechRate: rate,
                    voiceOverride: engine.voiceID,
                    apiKey: apiKey
                )
            } catch {
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                } else {
                    PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "单段在线合成重试失败，已自动降级系统语音：\(error.localizedDescription)")
                }
            }
        }
        return nil
    }

    // MARK: - 播放管线（优先读预取缓存，单段失败降级离线读该句不断流）

    private func speakCurrentSegment() {
        guard isPlaying, segments.indices.contains(currentSegmentIndex) else {
            stop()
            return
        }
        let idx = currentSegmentIndex
        let seg = segments[idx]
        let gen = generation
        playTask?.cancel()
        audioPlayer?.stop()
        synthesizer.stopSpeaking(at: .immediate)
        updateNowPlaying()

        if let engine = activeEngine {
            // 1. 预取命中 -> 0ms 无缝立刻播放
            if let cached = prefetchCache.removeValue(forKey: idx) {
                prefetchedCount = prefetchCache.count
                playDecodedAudio(cached, fallbackSegment: seg)
                schedulePrefetchWindow(around: idx + 1)
                return
            }

            // 2. 预取进行中或未命中 -> 保活等待，失败自动降级系统语音读该句（不断整本！）
            isSynthesizing = true
            beginBackgroundAssertion()
            let existingTask = prefetchTasks[idx]
            let service = httpTTS
            let apiKey = activeAPIKey
            let rate = speechRate

            playTask = Task { [weak self] in
                guard let self else { return }
                let data: Data?
                if let existingTask {
                    data = await existingTask.value
                } else {
                    data = await Self.synthesizeWithRetry(
                        service: service,
                        engine: engine,
                        text: seg.text,
                        rate: rate,
                        apiKey: apiKey
                    )
                }
                guard !Task.isCancelled, self.generation == gen, self.isPlaying else { return }
                self.isSynthesizing = false
                self.endBackgroundAssertion()
                if let data {
                    self.prefetchCache.removeValue(forKey: idx)
                    self.prefetchedCount = self.prefetchCache.count
                    self.playDecodedAudio(data, fallbackSegment: seg)
                    self.schedulePrefetchWindow(around: idx + 1)
                } else {
                    self.lastError = "当前段在线语音超时，已临时由系统语音无缝续读"
                    self.speakWithSystemVoice(seg)
                    self.schedulePrefetchWindow(around: idx + 1)
                }
            }
        } else {
            speakWithSystemVoice(seg)
        }
    }

    private func playDecodedAudio(_ data: Data, fallbackSegment: PureReadDialogueSegment) {
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.enableRate = true
            player.prepareToPlay()
            guard player.duration > 0.04 else {
                speakWithSystemVoice(fallbackSegment)
                return
            }
            self.audioPlayer = player
            self.lastError = nil
            player.play()
        } catch {
            PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "音频解码失败，单句降级系统语音：\(error.localizedDescription)")
            speakWithSystemVoice(fallbackSegment)
        }
    }

    private func speakWithSystemVoice(_ seg: PureReadDialogueSegment) {
        let utterance = AVSpeechUtterance(string: seg.text)
        let savedVoiceID = UserDefaults.standard.string(forKey: "pureread.systemTtsVoice") ?? ""
        if !savedVoiceID.isEmpty, let matched = AVSpeechSynthesisVoice(identifier: savedVoiceID) {
            utterance.voice = matched
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        }
        let mappedRate = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(speechRate)
        utterance.rate = min(max(mappedRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        let pause = SpeechPacingSettings.current.paragraphPause
        if pause > 0.05 {
            utterance.postUtteranceDelay = pause
        }
        if enableDialoguePitch && seg.isDialogue {
            let hash = abs((seg.inferredSpeaker ?? seg.text).hashValue % 5)
            let pitches: [Float] = [0.92, 1.06, 0.96, 1.12, 1.04]
            utterance.pitchMultiplier = pitches[hash]
        }
        synthesizer.speak(utterance)
    }

    // MARK: - 音频会话独占 + 锁屏静音保活 + 中断/耳机路由恢复

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // 注意：.allowBluetooth / .allowBluetoothA2DP 仅适用于 .playAndRecord/.record，
        // 传给 .playback 会抛 OSStatus -50 (badParam) 导致会话停留在 .soloAmbient 从而熄屏停播！
        // .playback + options: [] 原生支持蓝牙耳机/AirPlay 与熄屏/锁屏后台持续播放。
        do {
            if session.category != .playback || session.mode != .spokenAudio || !session.categoryOptions.isEmpty {
                try session.setCategory(.playback, mode: .spokenAudio, options: [])
            }
            try session.setActive(true)
            UnifiedSpeechAudioEngine.shared.isCoordinatedExternally = true
        } catch {
            PureReadDiagnostics.shared.record(.error, category: "TTS", message: "音频会话激活失败：\(error.localizedDescription)")
        }
    }

    /// 播放极低电平静音循环帧，防止切段网络等待或熄屏转场期间被 iOS 挂起进程。
    private func startSilentKeepAliveIfNeeded() {
        if let engine = keepAliveEngine, engine.isRunning { return }
        stopSilentKeepAlive()
        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1),
              let silentBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22050) else { return }
        silentBuf.frameLength = 22050
        if let ch = silentBuf.floatChannelData?[0] {
            memset(ch, 0, Int(silentBuf.frameLength) * MemoryLayout<Float>.size)
        }
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.0001
        do {
            try engine.start()
            playerNode.scheduleBuffer(silentBuf, at: nil, options: .loops)
            playerNode.play()
            keepAliveEngine = engine
            keepAliveNode = playerNode
        } catch {
            keepAliveEngine = nil
            keepAliveNode = nil
            PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "后台静音保活引擎启动失败：\(error.localizedDescription)")
        }
    }

    private func stopSilentKeepAlive() {
        keepAliveNode?.stop()
        keepAliveEngine?.stop()
        keepAliveNode = nil
        keepAliveEngine = nil
    }

    private func beginBackgroundAssertion() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PureReadTTSBuffer") { [weak self] in
            Task { @MainActor in self?.endBackgroundAssertion() }
        }
    }

    private func endBackgroundAssertion() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private func installAudioSessionObservers() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying { self.pause() }
                case .ended:
                    let shouldResume = self.wasPlayingBeforeInterruption && options.contains(.shouldResume)
                    self.wasPlayingBeforeInterruption = false
                    if shouldResume {
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
            if reason == .oldDeviceUnavailable {
                Task { @MainActor [weak self] in
                    if self?.isPlaying == true { self?.pause() }
                }
            }
        }

        // 熄屏 / 切后台瞬间：重申 .playback 音频会话与静音保活引擎，确保锁屏持续不断流
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.configureAudioSession()
                self.startSilentKeepAliveIfNeeded()
                self.updateNowPlaying()
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.stopSilentKeepAlive()
                self.configureAudioSession()
                self.startSilentKeepAliveIfNeeded()
                self.speakCurrentSegment()
            }
        }
    }

    private func updateNowPlaying() {
        guard !segments.isEmpty else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentChapterTitle.isEmpty ? "纯阅听书" : currentChapterTitle,
            MPMediaItemPropertyArtist: currentBookTitle.isEmpty ? "PureRead" : currentBookTitle,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let player = audioPlayer, player.duration > 0 {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.handleRemoteNextTrack() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.handleRemotePreviousTrack() }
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
            let gen = self.generation
            let pause = SpeechPacingSettings.current.paragraphPause
            if pause > 0.05 {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard self.isPlaying, self.generation == gen else { return }
            }
            self.nextSegment()
        }
    }
}
