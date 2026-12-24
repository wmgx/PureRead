import AVFoundation
import Combine
import MediaPlayer
import PureReadAI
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
    @Published var currentSegmentIndex: Int = 0 {
        didSet {
            if let replayingParagraph,
               !speechEntries.indices.contains(currentSegmentIndex) || speechEntries[currentSegmentIndex].paragraphIndex != replayingParagraph {
                self.replayingParagraph = nil
            }
        }
    }
    @Published var currentSegmentSentences: [PureReadSentenceSpan] = []
    @Published var currentSentenceIndex: Int = 0
    @Published var currentSentenceText: String = ""
    @Published var prefetchedCount: Int = 0
    /// 稳定引用型事件通道（`didSet` 语义、订阅时不回放），供阅读器安全监听句/段变化而不会因 `.removeDuplicates()` 触发 SwiftUI 无限重订阅。
    let spokenPositionDidChange = PassthroughSubject<Void, Never>()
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
                scheduleDebouncedRatePrefetchRefresh()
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
    @Published var speechLevel: PureReadSpeechLevel = {
        let defaults = UserDefaults.standard
        if let raw = defaults.object(forKey: "pureread.speechLevel") as? Int,
           let level = PureReadSpeechLevel(rawValue: raw) { return level }
        return defaults.object(forKey: "pureread.speechSkipClutter") as? Bool == false ? .original : .clean
    }() {
        didSet {
            guard speechLevel != oldValue else { return }
            replayingParagraph = nil
            UserDefaults.standard.set(speechLevel.rawValue, forKey: "pureread.speechLevel")
            if speechLevel == .brief || oldValue == .brief || !hasSpeechMarks {
                refreshAIPlans()
            } else {
                refreshSpeechAudio()
            }
        }
    }
    @Published var speechAggressiveness: PureReadSpeechAggressiveness = {
        if let raw = UserDefaults.standard.string(forKey: "pureread.speechAggressiveness"),
           let value = PureReadSpeechAggressiveness(rawValue: raw) { return value }
        return .balanced
    }() {
        didSet {
            guard speechAggressiveness != oldValue else { return }
            replayingParagraph = nil
            UserDefaults.standard.set(speechAggressiveness.rawValue, forKey: "pureread.speechAggressiveness")
            refreshAIPlans()
        }
    }
    @Published var prefetchNextChapter = UserDefaults.standard.object(forKey: "pureread.tts.prefetchNextChapter") as? Bool ?? true {
        didSet {
            guard prefetchNextChapter != oldValue else { return }
            UserDefaults.standard.set(prefetchNextChapter, forKey: "pureread.tts.prefetchNextChapter")
            updateNextChapterPrefetch()
        }
    }
    @Published var speechCuts: [Int: PureReadSpeechLevel] = [:]
    @Published var speechBriefs: [Int: SpeechBrief] = [:]
    /// 补听只在本自然段内临时取消略过，包含拆开的长句和对白。
    @Published private(set) var replayingParagraph: Int?
    private(set) var speakingBrief: SpeechBrief?
    @Published var hasSpeechMarks = false
    @Published var isLoadingSpeechMarks = false
    @Published var speechMarksError: String? = nil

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

    var currentDisplaySegmentText: String {
        if originalSegmentTexts.indices.contains(currentSegmentIndex) {
            return originalSegmentTexts[currentSegmentIndex]
        }
        return currentSegmentText
    }

    var displaySegments: [String] {
        if originalSegmentTexts.count == segments.count && !originalSegmentTexts.isEmpty {
            return originalSegmentTexts
        }
        return segments.map(\.text)
    }

    /// 供阅读器 SwiftUI `.onChange` 轻量监听的句级变化键（仅在段号或句号变更时变化）。
    var currentSentenceTrackingKey: String {
        "\(currentSegmentIndex):\(currentSentenceIndex)"
    }

    /// 当前朗读句子的精确定位锚点（保留原文，携带所属段与进度提示，消除重复短句误匹配）。
    var currentSpokenAnchor: PureReadSpokenAnchor? {
        guard segments.indices.contains(currentSegmentIndex) else { return nil }
        let segDisplay = currentDisplaySegmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !segDisplay.isEmpty else { return nil }
        let span: PureReadSentenceSpan? = currentSegmentSentences.indices.contains(currentSentenceIndex)
            ? currentSegmentSentences[currentSentenceIndex]
            : currentSegmentSentences.first
        let sentence = (span?.text ?? currentSentenceText).trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSentence = sentence.isEmpty ? segDisplay : sentence
        let baseProgress: Double
        if segmentChapterFractions.indices.contains(currentSegmentIndex) {
            baseProgress = segmentChapterFractions[currentSegmentIndex]
        } else {
            baseProgress = Double(currentSegmentIndex) / Double(max(1, segments.count))
        }
        return PureReadSpokenAnchor(
            sentenceText: effectiveSentence,
            segmentText: segDisplay,
            sentenceUTF16OffsetInSegment: span?.utf16Location ?? 0,
            progressHint: baseProgress
        )
    }

    enum ChapterLoad { case prefetch, playback }
    typealias NextChapterLoader = @MainActor (_ index: Int, _ mode: ChapterLoad) async -> (title: String, body: String)?
    var onRequestNextChapter: NextChapterLoader?
    var onRequestPreviousChapter: (() async -> (title: String, body: String)?)?
    var onRecordListeningSession: ((String, String, Date, Int) -> Void)?
    @Published var stopAfterCurrentChapter: Bool = false {
        didSet {
            if stopAfterCurrentChapter != oldValue { updateNextChapterPrefetch() }
        }
    }
    private var listenStartedAt: Date? = nil

    private let httpTTS: PureReadHttpTTSService = {
        // GET 模板也只用本次听书的片段缓存，避免切换设置后命中系统 URL 缓存。
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        return PureReadHttpTTSService(session: URLSession(configuration: config))
    }()
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var auditionPlayer: AVAudioPlayer?
    private var keepAliveEngine: AVAudioEngine?
    private var keepAliveNode: AVAudioPlayerNode?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private var playTask: Task<Void, Never>?
    private var pendingSystemSpeechTask: Task<Void, Never>?
    private var sentenceSyncTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var ratePrefetchDebounceTask: Task<Void, Never>?
    var prefetchCache: [Int: Data] = [:]
    var prefetchTasks: [Int: Task<Data?, Never>] = [:]
    private typealias ChapterAudio = [Int: (text: String, rate: Double, data: Data)]
    private var nextChapterAudio: ChapterAudio = [:]
    private var nextChapterTask: Task<Void, Never>?
    private(set) var originalSegmentTexts: [String] = []
    private(set) var segmentChapterFractions: [Double] = []
    private var currentSpokenSentenceSpans: [PureReadSentenceSpan] = []
    /// 强持有当前正在播报的系统语音对象，避免 `didFinish` 异步切回 `MainActor` 前已被系统释放导致 `nextSegment()` 失效。
    private var activeUtterance: AVSpeechUtterance?
    private var lastSynthesizerStopAt: CFAbsoluteTime = 0
    private var activeEngine: PureReadTTSEngineConfig?
    private var activeAPIKey: String?
    private(set) var generation: UInt64 = 0
    private var wasPlayingBeforeInterruption = false
    private var isAppInBackground = UIApplication.shared.applicationState == .background
    private var consecutiveHTTPErrors = 0
    private var httpTTSBlockedUntil: Date? = nil
    private var httpTTSPermanentlyDisabledForSession = false

    private let prefetchWindow = 3

    // MARK: AI 朗读优化 / 听书确认进度（逻辑见 PureReadAudioCompanionBridge.swift）
    /// 章节笔记存储与预处理入口，由容器注入。
    var companionEngine: PureReadCompanionEngine?
    var companionPreprocess: ((PureReadBook, Int, Bool) async -> String?)?
    let listeningTracker = PureReadListeningTracker()
    /// 保留完整朗读队列，切换精听档位时无需重切正文或重置当前位置。
    var speechEntries: [SpeakableSegmentEntry] = []
    var aiPlans: [Int: PureReadSpeechPlan] = [:]
    var insightCache: [String: PureReadChapterInsight] = [:]
    var insightLoadTask: Task<Void, Never>?
    private let maxSegmentChars = 160

    private enum SynthesizeAttemptOutcome: Sendable {
        case audio(Data)
        case transientFailure(String)
        case permanentFailure(String)
    }

    struct SpeakableSegmentEntry {
        let segment: PureReadDialogueSegment
        let displayText: String
        let chapterFraction: Double
        var paragraphIndex: Int = 0
        var isParagraphEnd: Bool = true
    }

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
        // 手动切到已预取的下一章时，跨会话保留匹配的片段。
        let reuse = book?.bookUrl == activeBook?.bookUrl && chapterIndex == currentChapterIndex.map { $0 + 1 }
            && engine == activeEngine && apiKey == activeAPIKey
        let prepared = reuse ? nextChapterAudio : [:]
        // 即将立刻激活新会话，避免先 setActive(false) 再立即 setActive(true) 触发 AVAudioSession IsBusy。
        stop(clearCallbacks: false, deactivateAudioSession: false)
        let entries = Self.buildSpeakableEntries(
            from: text,
            maxChars: maxSegmentChars,
            bookName: book?.name ?? bookTitle,
            sourceUrl: book?.origin
        )
        guard !entries.isEmpty else {
            UnifiedSpeechAudioEngine.shared.isCoordinatedExternally = false
            PureReadAudioSessionCoordinator.shared.release(owner: "ambient", deactivateIfIdle: false)
            PureReadAudioSessionCoordinator.shared.release(owner: "tts")
            lastError = "当前章节无可朗读正文"
            return
        }
        let startIndex = Self.findStartingSegmentIndex(in: entries, matching: startingAtText)
        generation &+= 1
        activeBook = book
        currentBookTitle = bookTitle
        activeEngine = engine
        activeAPIKey = apiKey
        installChapter(entries, title: chapterTitle, body: text, index: chapterIndex, start: startIndex, prepared: prepared)
        self.resetHTTPTTSCircuitBreaker()
        self.lastError = nil
        self.isPlaying = true
        trackListening(.listeningStart)
        trackListening(.optimization, result: Self.isAIOptimizationEnabled)
        self.listenStartedAt = Date()
        syncIdleTimer()

        configureAudioSession()
        AmbientNoisePlayer.shared.startIfEnabled()
        updateNowPlaying()
        schedulePrefetchWindow(around: currentSegmentIndex)
        speakCurrentSegment()
        noteListeningInteraction()
    }

    private func installChapter(
        _ entries: [SpeakableSegmentEntry], title: String, body: String, index: Int?, start: Int, prepared: ChapterAudio
    ) {
        activeChapterBody = body
        currentChapterTitle = title
        currentChapterIndex = index
        segments = entries.map(\.segment)
        originalSegmentTexts = entries.map(\.displayText)
        segmentChapterFractions = entries.map(\.chapterFraction)
        replayingParagraph = nil
        speakingBrief = nil
        prepareAIPlansForNewChapter(entries)
        currentSegmentIndex = speechBriefs[start]?.first ?? start
        // 切章时正文、净化规则或读音标注可能已更新，逐段核对真正送给 TTS 的内容。
        for (i, clip) in prepared where i >= currentSegmentIndex && segments.indices.contains(i) && !shouldSkip(i) {
            if segments[i].text == clip.text && effectiveSpeechRate(for: i) == clip.rate {
                prefetchCache[i] = clip.data
            }
        }
        prefetchedCount = prefetchCache.count
        resetSentenceTrackingForCurrentSegment()
    }

    static func findStartingSegmentIndex(in segments: [PureReadDialogueSegment], matching startingAtText: String?) -> Int {
        let entries = segments.enumerated().map { idx, seg in
            SpeakableSegmentEntry(
                segment: seg,
                displayText: seg.text,
                chapterFraction: Double(idx) / Double(max(1, segments.count))
            )
        }
        return findStartingSegmentIndex(in: entries, matching: startingAtText)
    }

    private static func findStartingSegmentIndex(in entries: [SpeakableSegmentEntry], matching startingAtText: String?) -> Int {
        guard let needleRaw = startingAtText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !needleRaw.isEmpty else { return 0 }
        let prefix24 = String(needleRaw.prefix(24))
        if let exact = entries.firstIndex(where: { $0.displayText == needleRaw || $0.segment.text == needleRaw }) {
            return exact
        }
        if let forward = entries.firstIndex(where: { $0.displayText.contains(prefix24) || $0.segment.text.contains(prefix24) }) {
            return forward
        }
        if needleRaw.count >= 12 {
            let prefix12 = String(needleRaw.prefix(12))
            if let forwardShort = entries.firstIndex(where: { $0.displayText.contains(prefix12) || $0.segment.text.contains(prefix12) }) {
                return forwardShort
            }
        }
        if needleRaw.count >= 6,
           let reverse = entries.firstIndex(where: { entry in
               (entry.displayText.count >= 6 && needleRaw.contains(String(entry.displayText.prefix(min(18, entry.displayText.count)))))
                   || (entry.segment.text.count >= 6 && needleRaw.contains(String(entry.segment.text.prefix(min(18, entry.segment.text.count)))))
           }) {
            return reverse
        }
        return 0
    }

    func seekToSegment(_ requested: Int, includeSkipped: Bool = false) {
        let index = speechBriefs[requested]?.first ?? requested
        guard segments.indices.contains(index) else { return }
        generation &+= 1
        playTask?.cancel()
        playTask = nil
        isSynthesizing = false
        endBackgroundAssertion()
        stopSentenceSyncTimer()
        audioPlayer?.stop()
        audioPlayer = nil
        stopSystemSynthesizerIfActive()
        speakingBrief = nil
        currentSegmentIndex = index
        if includeSkipped && shouldSkip(index) {
            replayingParagraph = speechEntries[index].paragraphIndex
        }
        resetSentenceTrackingForCurrentSegment()
        lastError = nil
        isPlaying = true
        syncIdleTimer()
        configureAudioSession()
        schedulePrefetchWindow(around: index)
        speakCurrentSegment()
        updateNowPlaying()
        noteListeningInteraction()
    }

    private func trackListening(_ event: PureReadUsageEvent, result: Bool? = nil, count: Int? = nil) {
        guard let activeBook, !activeBook.isPrivate else { return }
        PureReadLocalUsage.track(event, book: PureReadAppContainer.companionBookKey(for: activeBook),
                                 chapter: currentChapterIndex, result: result, count: count)
    }

    func resume() {
        guard !isPlaying, !segments.isEmpty else { return }
        isPlaying = true
        trackListening(.listeningStart)
        trackListening(.optimization, result: Self.isAIOptimizationEnabled)
        listenStartedAt = Date()
        syncIdleTimer()
        configureAudioSession()
        AmbientNoisePlayer.shared.startIfEnabled()
        schedulePrefetchWindow(around: currentSegmentIndex)
        speakCurrentSegment()
        updateNowPlaying()
        noteListeningInteraction()
    }

    func togglePlayPause() {
        if isPlaying {
            userPause()
        } else {
            resume()
        }
    }

    /// 用户主动暂停（记为一次交互，区别于睡眠定时/中断导致的暂停）。
    func userPause() {
        noteListeningInteraction(paused: true)
        pause()
    }

    func seekBySeconds(_ delta: TimeInterval) {
        defer { noteListeningInteraction() }
        if let player = audioPlayer, player.duration > 1.0 {
            let nextTime = player.currentTime + delta
            if nextTime < 0 {
                previousSegment()
            } else if nextTime >= player.duration - 0.1 {
                nextSegment()
            } else {
                player.currentTime = nextTime
                syncSentenceFromAudioPlayer(player)
                updateNowPlaying()
            }
            return
        }
        if delta < 0 {
            previousSegment()
        } else {
            nextSegment()
        }
    }

    func pause(deactivateAudioSession: Bool = true) {
        if isPlaying { trackListening(.listeningStop) }
        flushListeningSessionIfNeeded()
        isPlaying = false
        speakingBrief = nil
        nextChapterTask?.cancel()
        nextChapterTask = nil
        isSynthesizing = false
        syncIdleTimer()
        playTask?.cancel()
        playTask = nil
        stopSentenceSyncTimer()
        audioPlayer?.stop()
        audioPlayer = nil
        stopSystemSynthesizerIfActive()
        stopSilentKeepAlive()
        endBackgroundAssertion()
        AmbientNoisePlayer.shared.stop(deactivateSession: deactivateAudioSession)
        if deactivateAudioSession {
            UnifiedSpeechAudioEngine.shared.isCoordinatedExternally = false
            PureReadAudioSessionCoordinator.shared.release(owner: "ambient", deactivateIfIdle: false)
            PureReadAudioSessionCoordinator.shared.release(owner: "tts")
        }
        updateNowPlaying()
    }

    private func syncIdleTimer() {
        let keepAwake = UserDefaults.standard.bool(forKey: "pureread.speechKeepScreenOn")
        PureReadIdleTimerCoordinator.shared.setLease("tts", active: isPlaying && keepAwake)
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

    func stop(clearCallbacks: Bool = false, deactivateAudioSession: Bool = true) {
        generation &+= 1
        pause(deactivateAudioSession: deactivateAudioSession)
        cancelAllPrefetches()
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepMinutesRemaining = nil
        stopAfterCurrentChapter = false
        segments = []
        originalSegmentTexts = []
        segmentChapterFractions = []
        speechEntries = []
        speechCuts = [:]
        speechBriefs = [:]
        hasSpeechMarks = false
        isLoadingSpeechMarks = false
        speechMarksError = nil
        aiPlans = [:]
        insightLoadTask?.cancel()
        currentSegmentIndex = 0
        currentSegmentSentences = []
        currentSpokenSentenceSpans = []
        currentSentenceIndex = 0
        currentSentenceText = ""
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if clearCallbacks {
            onRequestNextChapter = nil
            onRequestPreviousChapter = nil
        }
    }

    /// 已经开始朗读的简述代表对应的自然段范围。切档时读完这一段再换，避免重复读出后半段。
    func transcriptBrief(at index: Int) -> SpeechBrief? {
        if let playing = speakingBrief, playing.first == currentSegmentIndex,
           speechEntries.indices.contains(index),
           playing.paragraphRange.contains(speechEntries[index].paragraphIndex) {
            return playing
        }
        return speechBriefs[index]
    }

    func shouldSkip(_ index: Int) -> Bool {
        if let brief = transcriptBrief(at: index) { return brief.first != index }
        guard speechEntries.indices.contains(index),
              speechEntries[index].paragraphIndex != replayingParagraph,
              let threshold = speechCuts[speechEntries[index].paragraphIndex] else { return false }
        return speechLevel.skips(threshold)
    }

    func nextSegment() {
        var nextIndex = currentSegmentIndex + 1
        while shouldSkip(nextIndex) { nextIndex += 1 }
        let skipped = nextIndex - currentSegmentIndex - 1
        if skipped > 0 { trackListening(.noiseSkipped, count: skipped) }
        if nextIndex < segments.count {
            currentSegmentIndex = nextIndex
            resetSentenceTrackingForCurrentSegment()
            pruneOldPrefetches(before: currentSegmentIndex)
            if isPlaying {
                schedulePrefetchWindow(around: currentSegmentIndex)
                speakCurrentSegment()
            }
            updateNowPlaying()
            return
        }

        if stopAfterCurrentChapter {
            // "播完本章停止"属于睡眠定时的一种。
            noteListeningStop(.sleepTimer)
            stop()
            return
        }

        // 章末自动连播下一章（后台态短暂开启静音保活桥接网络切章空窗，切入新段后立即停止）
        guard isPlaying, let nextLoader = onRequestNextChapter else {
            if isPlaying { noteListeningStop(.finished) }
            stop()
            return
        }
        beginBackgroundAssertion()
        if isAppInBackground {
            startSilentKeepAliveIfNeeded()
        }
        let gen = generation
        playTask?.cancel()
        playTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == gen && !self.isSynthesizing {
                    self.endBackgroundAssertion()
                }
            }
            let next = await nextLoader((self.currentChapterIndex ?? 0) + 1, .playback)
            guard !Task.isCancelled, self.generation == gen, self.isPlaying else { return }
            if let next, self.switchChapter(to: next, offset: 1) { return }
            self.noteListeningStop(.finished)
            self.stop()
        }
    }

    @discardableResult
    private func switchChapter(to chapter: (title: String, body: String), offset: Int) -> Bool {
        let entries = Self.buildSpeakableEntries(
            from: chapter.body, maxChars: maxSegmentChars,
            bookName: activeBook?.name ?? currentBookTitle, sourceUrl: activeBook?.origin
        )
        guard !entries.isEmpty else { return false }
        let prepared = offset == 1 ? nextChapterAudio : [:]
        cancelAllPrefetches()
        installChapter(entries, title: chapter.title, body: chapter.body, index: currentChapterIndex.map { max(0, $0 + offset) },
                       start: 0, prepared: prepared)
        updateNowPlaying()
        if isPlaying {
            schedulePrefetchWindow(around: 0)
            speakCurrentSegment()
        }
        return true
    }

    private func handleRemoteNextTrack() {
        noteListeningInteraction()
        let switchParagraph = UserDefaults.standard.bool(forKey: "pureread.speechHeadphoneParagraph")
        if switchParagraph || onRequestNextChapter == nil {
            nextSegment()
            return
        }
        guard let loader = onRequestNextChapter else { return }
        generation &+= 1
        let gen = generation
        playTask?.cancel()
        playTask = Task { [weak self] in
            guard let self, let next = await loader((self.currentChapterIndex ?? 0) + 1, .playback),
                  !Task.isCancelled, self.generation == gen else { return }
            self.switchChapter(to: next, offset: 1)
        }
    }

    private func handleRemotePreviousTrack() {
        noteListeningInteraction()
        let switchParagraph = UserDefaults.standard.bool(forKey: "pureread.speechHeadphoneParagraph")
        if switchParagraph || onRequestPreviousChapter == nil {
            previousSegment()
            return
        }
        guard let loader = onRequestPreviousChapter else { return }
        generation &+= 1
        let gen = generation
        playTask?.cancel()
        playTask = Task { [weak self] in
            guard let self, let prev = await loader(), !Task.isCancelled, self.generation == gen else { return }
            self.switchChapter(to: prev, offset: -1)
        }
    }

    func previousSegment() {
        generation &+= 1
        playTask?.cancel()
        stopSentenceSyncTimer()
        audioPlayer?.stop()
        audioPlayer = nil
        stopSystemSynthesizerIfActive()
        var previous = currentSegmentIndex - 1
        while shouldSkip(previous) { previous -= 1 }
        if previous >= 0 { currentSegmentIndex = previous }
        resetSentenceTrackingForCurrentSegment()
        if isPlaying {
            schedulePrefetchWindow(around: currentSegmentIndex)
            speakCurrentSegment()
        }
        updateNowPlaying()
        noteListeningInteraction()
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
                self?.noteListeningStop(.sleepTimer)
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
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category != .playback || session.mode != .spokenAudio {
                try session.setCategory(.playback, mode: .spokenAudio, options: isPlaying ? [] : [.mixWithOthers])
            }
            try session.setActive(true)
            PureReadAudioSessionCoordinator.shared.acquire(owner: "audition")
        } catch {
            PureReadDiagnostics.shared.record(.error, category: "TTS", message: "试听音频会话激活失败：\(error.localizedDescription)")
        }

        do {
            let data = try await httpTTS.synthesize(
                config: engine,
                text: sampleText,
                speechRate: speechRate,
                voiceOverride: engine.voiceID,
                apiKey: apiKey
            )
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            guard player.duration > 0.05 else {
                throw PureReadTTSError.nonAudioResponse("音频解码后时长异常")
            }
            auditionPlayer?.stop()
            auditionPlayer = player
            if !player.play() {
                stopAudition()
                throw PureReadTTSError.nonAudioResponse("试听音频启动失败")
            }
        } catch {
            stopAudition()
            throw error
        }
    }

    func stopAudition() {
        auditionPlayer?.stop()
        auditionPlayer = nil
        UnifiedSpeechAudioEngine.shared.isCoordinatedExternally = isPlaying
        PureReadAudioSessionCoordinator.shared.release(owner: "audition")
    }

    // MARK: - 智能短句切分（防止超长段导致远端 TTS 超时）

    static func buildSpeakableSegments(
        from text: String,
        maxChars: Int = 160,
        bookName: String? = nil,
        sourceUrl: String? = nil
    ) -> [PureReadDialogueSegment] {
        buildSpeakableEntries(
            from: text,
            maxChars: maxChars,
            bookName: bookName,
            sourceUrl: sourceUrl
        ).map(\.segment)
    }

    static func buildSpeakableEntries(
        from text: String,
        maxChars: Int = 160,
        bookName: String? = nil,
        sourceUrl: String? = nil
    ) -> [SpeakableSegmentEntry] {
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
        let rawSegments = PureReadSpeechPlanner.paragraphs(in: text).enumerated().flatMap { index, paragraph in
            PureReadDialogueSplitter.split(text: paragraph).map { (paragraphIndex: index, segment: $0) }
        }
        let totalRawChars = max(1, rawSegments.reduce(0) { $0 + $1.segment.text.count })
        var result: [SpeakableSegmentEntry] = []
        var nextID = 0
        var consumedChars = 0
        let sentenceDelims = CharacterSet(charactersIn: "。！？；!?;…")

        func applyPronunciationRules(to source: String) -> String {
            var output = source
            for rule in pronunciationRules where !rule.original.isEmpty {
                if rule.isRegex, let regex = try? NSRegularExpression(pattern: rule.original) {
                    let nsRange = NSRange(output.startIndex..<output.endIndex, in: output)
                    output = regex.stringByReplacingMatches(in: output, range: nsRange, withTemplate: rule.replacement)
                } else {
                    output = output.replacingOccurrences(of: rule.original, with: rule.replacement)
                }
            }
            return output
        }

        for (paragraphIndex, seg) in rawSegments {
            let segStartOffset = consumedChars
            consumedChars += seg.text.count
            let originalTrimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasReadable = originalTrimmed.unicodeScalars.contains {
                CharacterSet.alphanumerics.contains($0) || ($0.value >= 0x4E00 && $0.value <= 0x9FFF)
            }
            guard hasReadable else { continue }

            if originalTrimmed.count <= maxChars {
                let spoken = applyPronunciationRules(to: originalTrimmed).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !spoken.isEmpty else { continue }
                result.append(SpeakableSegmentEntry(
                    segment: PureReadDialogueSegment(
                        id: nextID,
                        text: spoken,
                        isDialogue: seg.isDialogue,
                        inferredSpeaker: seg.inferredSpeaker
                    ),
                    displayText: originalTrimmed,
                    chapterFraction: min(1, max(0, Double(segStartOffset) / Double(totalRawChars))),
                    paragraphIndex: paragraphIndex
                ))
                nextID += 1
            } else {
                var current = ""
                var pieceOffset = segStartOffset
                for ch in originalTrimmed {
                    current.append(ch)
                    let isDelim = ch.unicodeScalars.allSatisfy { sentenceDelims.contains($0) }
                        || (current.count >= maxChars * 3 / 4 && "，、：,:".contains(ch))
                    if current.count >= maxChars || (current.count >= maxChars / 2 && isDelim) {
                        let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                        let spoken = applyPronunciationRules(to: piece).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !piece.isEmpty && !spoken.isEmpty {
                            result.append(SpeakableSegmentEntry(
                                segment: PureReadDialogueSegment(
                                    id: nextID,
                                    text: spoken,
                                    isDialogue: seg.isDialogue,
                                    inferredSpeaker: seg.inferredSpeaker
                                ),
                                displayText: piece,
                                chapterFraction: min(1, max(0, Double(pieceOffset) / Double(totalRawChars))),
                                paragraphIndex: paragraphIndex,
                                isParagraphEnd: false
                            ))
                            nextID += 1
                        }
                        pieceOffset += current.count
                        current = ""
                    }
                }
                let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
                let spokenTail = applyPronunciationRules(to: tail).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty && !spokenTail.isEmpty {
                    result.append(SpeakableSegmentEntry(
                        segment: PureReadDialogueSegment(
                            id: nextID,
                            text: spokenTail,
                            isDialogue: seg.isDialogue,
                            inferredSpeaker: seg.inferredSpeaker
                        ),
                        displayText: tail,
                        chapterFraction: min(1, max(0, Double(pieceOffset) / Double(totalRawChars))),
                        paragraphIndex: paragraphIndex
                    ))
                    nextID += 1
                }
            }
        }
        return result
    }

    // MARK: - 滑窗预取缓冲队列与在线 TTS 熔断

    private func resetHTTPTTSCircuitBreaker() {
        consecutiveHTTPErrors = 0
        httpTTSBlockedUntil = nil
        httpTTSPermanentlyDisabledForSession = false
    }

    private func isHTTPTTSCircuitOpen() -> Bool {
        if httpTTSPermanentlyDisabledForSession { return true }
        if let until = httpTTSBlockedUntil {
            if Date() < until { return true }
            httpTTSBlockedUntil = nil
            consecutiveHTTPErrors = 0
        }
        return false
    }

    private func recordHTTPTTSOutcome(_ outcome: SynthesizeAttemptOutcome) {
        switch outcome {
        case .audio:
            consecutiveHTTPErrors = 0
            httpTTSBlockedUntil = nil
        case .permanentFailure(let reason):
            httpTTSPermanentlyDisabledForSession = true
            cancelAllPrefetches()
            lastError = "在线语音配置或鉴权失败（\(reason)），本次会话已切至系统语音"
        case .transientFailure:
            consecutiveHTTPErrors += 1
            if consecutiveHTTPErrors >= 3 {
                httpTTSBlockedUntil = Date().addingTimeInterval(60)
                cancelAllPrefetches()
                PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "在线 TTS 连续失败 \(consecutiveHTTPErrors) 次，已熔断预取 60 秒并由系统语音续读")
            }
        }
    }

    func updateSpeechEngine(_ engine: PureReadTTSEngineConfig?, apiKey: String?) {
        guard hasActiveSession, engine != activeEngine || apiKey != activeAPIKey else { return }
        activeEngine = engine
        activeAPIKey = apiKey
        resetHTTPTTSCircuitBreaker()
        lastError = nil
        refreshSpeechAudio()
    }

    /// 已经出声的片段自然读完。若还在等待旧请求，取消等待并按新设置读当前段。
    func refreshSpeechAudio() {
        cancelAllPrefetches()
        guard isPlaying else { return }
        if isSynthesizing {
            generation &+= 1
            playTask?.cancel()
            isSynthesizing = false
            speakingBrief = nil
            schedulePrefetchWindow(around: currentSegmentIndex)
            speakCurrentSegment()
        } else {
            schedulePrefetchWindow(around: currentSegmentIndex + 1)
        }
    }

    private func scheduleDebouncedRatePrefetchRefresh() {
        cancelAllPrefetches()
        guard isPlaying, activeEngine != nil else { return }
        if isSynthesizing {
            generation &+= 1
            playTask?.cancel()
        }
        ratePrefetchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.refreshSpeechAudio()
        }
    }

    func schedulePrefetchWindow(around index: Int) {
        guard let engine = activeEngine, !isHTTPTTSCircuitOpen() else { return }
        defer { updateNextChapterPrefetch() }
        let apiKey = activeAPIKey
        let service = httpTTS
        let gen = generation
        let effectiveWindow = PureReadPowerPolicy.shouldThrottleHeavyWork ? 1 : prefetchWindow

        // 连续略过多段时，预取窗口仍覆盖接下来真正要读的片段。
        guard segments.indices.contains(index) else { return }
        var remaining = effectiveWindow + 1
        for targetIdx in index..<segments.count {
            if shouldSkip(targetIdx) { continue }
            guard remaining > 0 else { break }
            remaining -= 1
            if prefetchCache[targetIdx] != nil || prefetchTasks[targetIdx] != nil { continue }
            let text = segments[targetIdx].text
            let rate = effectiveSpeechRate(for: targetIdx)
            prefetchTasks[targetIdx] = Task { [weak self] in
                let outcome = await Self.synthesizeWithRetry(
                    service: service,
                    engine: engine,
                    text: text,
                    rate: rate,
                    apiKey: apiKey
                )
                let audioData: Data?
                if case .audio(let data) = outcome {
                    audioData = data
                } else {
                    audioData = nil
                }
                await MainActor.run {
                    guard let self, !Task.isCancelled, self.generation == gen else { return }
                    self.prefetchTasks.removeValue(forKey: targetIdx)
                    self.recordHTTPTTSOutcome(outcome)
                    if let audioData {
                        self.prefetchCache[targetIdx] = audioData
                        self.prefetchedCount = self.prefetchCache.count
                    }
                }
                return audioData
            }
        }
    }

    /// 标注迟到时只补有变化的片段。已生成且内容、语速一致的片段继续复用。
    func refreshUpcomingSpeech() {
        nextChapterTask?.cancel()
        nextChapterTask = nil
        updateNextChapterPrefetch()
    }

    /// 当前章优先，下一章按播放顺序一次只请求一段，不递归预取。
    private func updateNextChapterPrefetch() {
        guard prefetchNextChapter, !stopAfterCurrentChapter else {
            clearNextChapterAudio()
            return
        }
        guard isPlaying, audioPlayer != nil || activeUtterance != nil,
              nextChapterTask == nil, ratePrefetchDebounceTask == nil,
              let book = activeBook, !book.isPrivate, let chapter = currentChapterIndex,
              let loader = onRequestNextChapter, let engine = activeEngine,
              !isHTTPTTSCircuitOpen(), !PureReadPowerPolicy.shouldPauseBackgroundHeavyWork else { return }
        let next = chapter + 1
        let waitingForMarks = insightLoadTask != nil
            && upcomingInsight(book: book, chapter: next)?.hasSpeechPlans(for: speechLevel, aggressiveness: speechAggressiveness) != true
        let key = activeAPIKey
        nextChapterTask = Task(priority: .utility) { [weak self] in
            // 留时间给本地标注和快速返回的模型。模型超时也不阻塞在线语音。
            if waitingForMarks { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            guard !Task.isCancelled, let payload = await loader(next, .prefetch),
                  !Task.isCancelled, let self else { return }
            let entries = Self.buildSpeakableEntries(
                from: payload.body, maxChars: self.maxSegmentChars, bookName: book.name, sourceUrl: book.origin
            )
            let marks = self.upcomingInsight(book: book, chapter: next).flatMap {
                $0.matchesSpeechSource(payload.body) ? $0 : nil
            }
            let cuts = PureReadSpeechPlanner.skipLevels(in: payload.body, insight: marks)
            let briefs = self.briefSegments(entries: entries, body: payload.body, insight: marks, cuts: cuts)
            for (index, entry) in entries.enumerated() {
                guard !Task.isCancelled else { return }
                let brief = briefs[index]
                if cuts[entry.paragraphIndex].map(self.speechLevel.skips) == true || (brief?.first ?? index) != index {
                    self.nextChapterAudio.removeValue(forKey: index)
                    continue
                }
                guard let plan = Self.speechPlan(for: entry, insight: marks, brief: brief) else { continue }
                let rate = self.effectiveSpeechRate(plan: plan)
                if let cached = self.nextChapterAudio[index], cached.text == plan.text, cached.rate == rate { continue }
                if PureReadPowerPolicy.shouldPauseBackgroundHeavyWork {
                    self.nextChapterTask = nil
                    return
                }
                let result = await Self.synthesizeWithRetry(
                    service: self.httpTTS, engine: engine, text: plan.text, rate: rate, apiKey: key
                )
                // 预生成失败时保留已完成的片段，不影响当前播放的错误计数和降级策略。
                guard !Task.isCancelled, case .audio(let data) = result,
                      let mapped = await Self.mapChapterAudio(data), !Task.isCancelled else { return }
                self.nextChapterAudio[index] = (plan.text, rate, mapped)
            }
        }
    }

    /// 长章的音频可能有数十 MB。用文件映射按需读入，移除目录项后最后一个引用释放即回收空间。
    private nonisolated static func mapChapterAudio(_ data: Data) async -> Data? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try data.write(to: file)
            return try Data(contentsOf: file, options: .alwaysMapped)
        } catch {
            return nil
        }
    }

    private func clearNextChapterAudio() {
        nextChapterTask?.cancel()
        nextChapterTask = nil
        nextChapterAudio.removeAll()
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
        clearNextChapterAudio()
        ratePrefetchDebounceTask?.cancel()
        ratePrefetchDebounceTask = nil
        for task in prefetchTasks.values { task.cancel() }
        prefetchTasks.removeAll()
        prefetchCache.removeAll()
        prefetchedCount = 0
    }

    private nonisolated static func isPermanentHTTPTTSFailure(_ error: Error) -> Bool {
        if let ttsError = error as? PureReadTTSError {
            switch ttsError {
            case .invalidEndpoint:
                return true
            case .httpStatus(let code, _):
                return (400..<500).contains(code) && code != 408 && code != 429
            case .nonAudioResponse, .emptyAudio:
                return false
            }
        }
        return false
    }

    private nonisolated static func synthesizeWithRetry(
        service: PureReadHttpTTSService,
        engine: PureReadTTSEngineConfig,
        text: String,
        rate: Double,
        apiKey: String?
    ) async -> SynthesizeAttemptOutcome {
        for attempt in 0..<2 {
            if Task.isCancelled { return .transientFailure("已取消") }
            do {
                let data = try await service.synthesize(
                    config: engine,
                    text: text,
                    speechRate: rate,
                    voiceOverride: engine.voiceID,
                    apiKey: apiKey
                )
                return .audio(data)
            } catch {
                if isPermanentHTTPTTSFailure(error) {
                    PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "在线 TTS 遇到不可重试错误，跳过重试并熔断：\(error.localizedDescription)")
                    return .permanentFailure(error.localizedDescription)
                }
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                } else {
                    PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "单段在线合成重试失败，已自动降级系统语音：\(error.localizedDescription)")
                    return .transientFailure(error.localizedDescription)
                }
            }
        }
        return .transientFailure("未知错误")
    }

    // MARK: - 句子级实时跟随引擎

    private func resetSentenceTrackingForCurrentSegment() {
        stopSentenceSyncTimer()
        guard segments.indices.contains(currentSegmentIndex) else {
            currentSegmentSentences = []
            currentSpokenSentenceSpans = []
            currentSentenceIndex = 0
            currentSentenceText = ""
            return
        }
        let spokenText = segments[currentSegmentIndex].text
        let displayText = originalSegmentTexts.indices.contains(currentSegmentIndex)
            ? originalSegmentTexts[currentSegmentIndex]
            : spokenText
        let displaySpans = PureReadSentenceSplitter.split(segmentText: displayText)
        let spokenSpans = (spokenText == displayText)
            ? displaySpans
            : PureReadSentenceSplitter.split(segmentText: spokenText)
        currentSegmentSentences = displaySpans
        currentSpokenSentenceSpans = spokenSpans
        currentSentenceIndex = 0
        currentSentenceText = displaySpans.first?.text ?? displayText
        spokenPositionDidChange.send()
    }

    private func updateActiveSentence(spokenIndex: Int) {
        let displayIndex = PureReadSentenceSplitter.mapSentenceIndex(
            spokenIndex: spokenIndex,
            spokenSpans: currentSpokenSentenceSpans,
            displaySpans: currentSegmentSentences
        )
        guard currentSegmentSentences.indices.contains(displayIndex) else { return }
        let nextText = currentSegmentSentences[displayIndex].text
        if currentSentenceIndex != displayIndex || currentSentenceText != nextText {
            currentSentenceIndex = displayIndex
            currentSentenceText = nextText
            spokenPositionDidChange.send()
        }
    }

    private func syncSentenceFromAudioPlayer(_ player: AVAudioPlayer) {
        guard currentSpokenSentenceSpans.count > 1, player.duration > 0.05 else { return }
        let idx = PureReadSentenceSplitter.sentenceIndex(
            atTime: player.currentTime,
            duration: player.duration,
            in: currentSpokenSentenceSpans
        )
        updateActiveSentence(spokenIndex: idx)
    }

    private func startSentenceSyncTimer(for player: AVAudioPlayer, generation gen: UInt64) {
        stopSentenceSyncTimer()
        guard currentSpokenSentenceSpans.count > 1 else { return }
        sentenceSyncTask = Task { @MainActor [weak self, weak player] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled,
                      let self,
                      let player,
                      self.isPlaying,
                      self.generation == gen,
                      self.audioPlayer === player else {
                    return
                }
                if player.isPlaying {
                    self.syncSentenceFromAudioPlayer(player)
                }
            }
        }
    }

    private func stopSentenceSyncTimer() {
        sentenceSyncTask?.cancel()
        sentenceSyncTask = nil
    }

    // MARK: - 播放管线（优先读预取缓存，单段失败降级离线读该句不断流）

    private func speakCurrentSegment() {
        guard isPlaying, segments.indices.contains(currentSegmentIndex) else {
            stop()
            return
        }
        let idx = currentSegmentIndex
        if shouldSkip(idx) {
            trackListening(.noiseSkipped, count: 1)
            nextSegment()
            return
        }
        speakingBrief = speechBriefs[idx]
        let seg = segments[idx]
        let gen = generation
        playTask?.cancel()
        stopSentenceSyncTimer()
        audioPlayer?.stop()
        audioPlayer = nil
        stopSystemSynthesizerIfActive()
        resetSentenceTrackingForCurrentSegment()
        ensurePlaybackAudioSession()
        updateNowPlaying()

        if let engine = activeEngine, !isHTTPTTSCircuitOpen() {
            // 1. 预取命中 -> 0ms 无缝立刻播放
            if let cached = prefetchCache.removeValue(forKey: idx) {
                isSynthesizing = false
                endBackgroundAssertion()
                prefetchedCount = prefetchCache.count
                playDecodedAudio(cached, fallbackSegment: seg, generation: gen)
                schedulePrefetchWindow(around: idx + 1)
                return
            }

            // 2. 预取进行中或未命中 -> 仅在后台态桥接静音保活，失败自动降级系统语音读该句（不断整本！）
            isSynthesizing = true
            beginBackgroundAssertion()
            if isAppInBackground {
                startSilentKeepAliveIfNeeded()
            }
            let existingTask = prefetchTasks[idx]
            let service = httpTTS
            let apiKey = activeAPIKey
            let rate = effectiveSpeechRate(for: idx)

            playTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.generation == gen {
                        self.isSynthesizing = false
                        self.endBackgroundAssertion()
                    }
                }
                let data: Data?
                if let existingTask {
                    data = await existingTask.value
                } else {
                    let outcome = await Self.synthesizeWithRetry(
                        service: service,
                        engine: engine,
                        text: seg.text,
                        rate: rate,
                        apiKey: apiKey
                    )
                    guard !Task.isCancelled, self.generation == gen, self.isPlaying else { return }
                    self.recordHTTPTTSOutcome(outcome)
                    if case .audio(let audioData) = outcome {
                        data = audioData
                    } else {
                        data = nil
                    }
                }
                guard !Task.isCancelled, self.generation == gen, self.isPlaying else { return }
                self.isSynthesizing = false
                self.endBackgroundAssertion()
                if let data {
                    self.prefetchCache.removeValue(forKey: idx)
                    self.prefetchedCount = self.prefetchCache.count
                    self.playDecodedAudio(data, fallbackSegment: seg, generation: gen)
                    self.schedulePrefetchWindow(around: idx + 1)
                } else {
                    if self.lastError == nil {
                        self.lastError = "当前段在线语音超时，已临时由系统语音无缝续读"
                    }
                    self.speakWithSystemVoice(seg)
                    self.schedulePrefetchWindow(around: idx + 1)
                }
            }
        } else {
            isSynthesizing = false
            endBackgroundAssertion()
            speakWithSystemVoice(seg)
        }
    }

    private func playDecodedAudio(_ data: Data, fallbackSegment: PureReadDialogueSegment, generation gen: UInt64) {
        ensurePlaybackAudioSession()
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
            var started = player.play()
            if !started {
                configureAudioSession()
                started = player.play()
            }
            guard started else {
                self.audioPlayer = nil
                PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "音频播放器启动失败，单句降级系统语音")
                speakWithSystemVoice(fallbackSegment)
                return
            }
            // 主音频流已经发声，立即停止多余的静音保活 AVAudioEngine，消除双引擎叠加功耗。
            stopSilentKeepAlive()
            startSentenceSyncTimer(for: player, generation: gen)
            updateNowPlaying()
        } catch {
            PureReadDiagnostics.shared.record(.warning, category: "TTS", message: "音频解码失败，单句降级系统语音：\(error.localizedDescription)")
            speakWithSystemVoice(fallbackSegment)
        }
    }

    @discardableResult
    private func stopSystemSynthesizerIfActive() -> Bool {
        pendingSystemSpeechTask?.cancel()
        pendingSystemSpeechTask = nil
        activeUtterance = nil
        // iOS 16–18 下空闲态调用 stopSpeaking(at: .immediate) 可能触发异步取消竞态并误伤紧随其后的 speak(_:)。
        guard synthesizer.isSpeaking || synthesizer.isPaused else { return false }
        lastSynthesizerStopAt = CFAbsoluteTimeGetCurrent()
        synthesizer.stopSpeaking(at: .immediate)
        return true
    }

    private func speakWithSystemVoice(_ seg: PureReadDialogueSegment) {
        ensurePlaybackAudioSession()
        let utterance = AVSpeechUtterance(string: seg.text)
        let savedVoiceID = UserDefaults.standard.string(forKey: "pureread.systemTtsVoice") ?? ""
        if !savedVoiceID.isEmpty, let matched = AVSpeechSynthesisVoice(identifier: savedVoiceID) {
            utterance.voice = matched
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        }
        let mappedRate = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(effectiveSpeechRate(for: currentSegmentIndex))
        utterance.rate = min(max(mappedRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        let pause = pauseAfterSegment(currentSegmentIndex)
        if pause > 0.05 {
            utterance.postUtteranceDelay = pause
        }
        if enableDialoguePitch && seg.isDialogue {
            let hash = abs((seg.inferredSpeaker ?? seg.text).hashValue % 5)
            let pitches: [Float] = [0.92, 1.06, 0.96, 1.12, 1.04]
            utterance.pitchMultiplier = pitches[hash]
        }
        if let emotionPitch = pitchMultiplier(for: currentSegmentIndex) {
            utterance.pitchMultiplier = min(2, max(0.5, utterance.pitchMultiplier * emotionPitch))
        }
        pendingSystemSpeechTask?.cancel()
        pendingSystemSpeechTask = nil
        activeUtterance = utterance

        let elapsedSinceStop = CFAbsoluteTimeGetCurrent() - lastSynthesizerStopAt
        let remainingCooldown = (lastSynthesizerStopAt > 0 && elapsedSinceStop < 0.045)
            ? (0.045 - elapsedSinceStop)
            : 0
        if remainingCooldown > 0.005 {
            let gen = generation
            let delayNs = UInt64(remainingCooldown * 1_000_000_000)
            pendingSystemSpeechTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled,
                      let self,
                      self.isPlaying,
                      self.generation == gen,
                      self.activeUtterance === utterance else { return }
                self.pendingSystemSpeechTask = nil
                self.ensurePlaybackAudioSession()
                self.synthesizer.speak(utterance)
                self.stopSilentKeepAlive()
            }
        } else {
            synthesizer.speak(utterance)
            // 系统语音开始发声后停止冗余静音保活引擎。
            stopSilentKeepAlive()
        }
    }

    // MARK: - 音频会话独占 + 锁屏静音保活 + 中断/耳机路由恢复

    /// 若音频会话尚未持有 `"tts"` 租约（例如先前暂停后已停用）或类别被其他模块改动，立即重新激活 `.playback / .spokenAudio`。
    private func ensurePlaybackAudioSession() {
        let session = AVAudioSession.sharedInstance()
        if !PureReadAudioSessionCoordinator.shared.isOwned(by: "tts")
            || session.category != .playback
            || session.mode != .spokenAudio
            || !session.categoryOptions.isEmpty {
            configureAudioSession()
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // 注意：.allowBluetooth / .allowBluetoothA2DP 仅适用于 .playAndRecord/.record，
        // 传给 .playback 会抛 OSStatus -50 (badParam) 导致会话停留在 .soloAmbient 从而熄屏停播！
        // .playback + options: [] 原生支持蓝牙耳机/AirPlay 与熄屏/锁屏后台持续播放。
        do {
            if session.category != .playback || session.mode != .spokenAudio || !session.categoryOptions.isEmpty {
                do {
                    try session.setCategory(.playback, mode: .spokenAudio, options: [])
                } catch {
                    try session.setCategory(.playback, options: [])
                }
            }
            try session.setActive(true)
            PureReadAudioSessionCoordinator.shared.acquire(owner: "tts")
            UnifiedSpeechAudioEngine.shared.isCoordinatedExternally = true
        } catch {
            PureReadDiagnostics.shared.record(.error, category: "TTS", message: "音频会话激活失败：\(error.localizedDescription)")
        }
    }

    /// 仅在后台处于无音频输出的短空窗（等待网络合成/段间停顿/跨章加载）时短暂桥接 8kHz 静音帧，发声后立即释放。
    private func startSilentKeepAliveIfNeeded() {
        guard isAppInBackground, isPlaying else { return }
        if let engine = keepAliveEngine, engine.isRunning { return }
        stopSilentKeepAlive()
        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1),
              let silentBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000) else { return }
        silentBuf.frameLength = 8000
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

        // 熄屏或切后台时，仅在合成或切段空窗桥接静音保活。
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let work: @MainActor () -> Void = {
                guard let self else { return }
                self.isAppInBackground = true
                guard self.isPlaying else { return }
                self.configureAudioSession()
                if self.isSynthesizing || (self.audioPlayer == nil && self.activeUtterance == nil) {
                    self.startSilentKeepAliveIfNeeded()
                }
                self.updateNowPlaying()
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(work)
            } else {
                Task { @MainActor in work() }
            }
        }

        // 回到前台时从播放器时间立即校准朗读位置。
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppInBackground = false
                self.stopSilentKeepAlive()
                if self.isPlaying, let player = self.audioPlayer, player.isPlaying {
                    self.syncSentenceFromAudioPlayer(player)
                }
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
        Self.installRemoteCommands(
            onPlay: { [weak self] in self?.resume() },
            onPause: { [weak self] in self?.userPause() },
            onTogglePlayPause: { [weak self] in self?.togglePlayPause() },
            onNextTrack: { [weak self] in self?.handleRemoteNextTrack() },
            onPreviousTrack: { [weak self] in self?.handleRemotePreviousTrack() }
        )
    }

    /// 通过 `nonisolated` 工厂注册 `MPRemoteCommandCenter` 回调，避免 Swift 6 下耳机/锁屏非主线程回调触发 `@MainActor` 隔离断言。
    private nonisolated static func installRemoteCommands(
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void,
        onTogglePlayPause: @escaping @MainActor () -> Void,
        onNextTrack: @escaping @MainActor () -> Void,
        onPreviousTrack: @escaping @MainActor () -> Void
    ) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in
            Task { @MainActor in onPlay() }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in onPause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in onTogglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in onNextTrack() }
            return .success
        }
        center.previousTrackCommand.addTarget { _ in
            Task { @MainActor in onPreviousTrack() }
            return .success
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        let loc = characterRange.location
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.isPlaying,
                  let active = self.activeUtterance,
                  ObjectIdentifier(active) == utteranceID else { return }
            let idx = PureReadSentenceSplitter.sentenceIndex(
                atUTF16Location: loc,
                in: self.currentSpokenSentenceSpans
            )
            self.updateActiveSentence(spokenIndex: idx)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.isPlaying,
                  let active = self.activeUtterance,
                  ObjectIdentifier(active) == utteranceID else { return }
            self.activeUtterance = nil
            self.nextSegment()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // 仅清理匹配句柄，绝不在此调用 pause()：避免 iOS 异步 stopSpeaking 竞态误停新朗读，也避免抢在中断通知前破坏来电自动续播。
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self,
                  let active = self.activeUtterance,
                  ObjectIdentifier(active) == utteranceID else { return }
            self.activeUtterance = nil
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let audition = self.auditionPlayer, ObjectIdentifier(audition) == playerID {
                self.stopAudition()
                return
            }
            guard self.isPlaying,
                  let active = self.audioPlayer,
                  ObjectIdentifier(active) == playerID else { return }
            self.stopSentenceSyncTimer()
            self.audioPlayer = nil
            let gen = self.generation
            let pause = self.pauseAfterSegment(self.currentSegmentIndex)
            if pause > 0.05 {
                if self.isAppInBackground {
                    self.startSilentKeepAliveIfNeeded()
                }
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard self.isPlaying, self.generation == gen else { return }
            }
            self.nextSegment()
        }
    }
}
