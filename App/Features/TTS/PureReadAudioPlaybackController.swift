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
    private static let globalDefaultRateKey = "pureread.speechGlobalDefaultRate"
    private static let perBookRatesKey = "pureread.speechPerBookRates"
    private static let rememberPerBookRateKey = "pureread.speechRememberPerBookRate"
    private static let allowMixWithOthersKey = "pureread.speechAllowMixWithOthers"
    private static let lastSleepMinutesKey = "pureread.speechLastSleepMinutes"
    private static let loudnessBalanceKey = "pureread.speechLoudnessBalance"
    private static let autoPlayNextBookKey = "pureread.speechAutoPlayNextBook"

    private var isApplyingBookSpeechRate = false
    var isApplyingTemporaryBoostRate = false
    private var engineBalancedVolumeCache: [String: Float] = [:]

    @Published var lastSleepTimerMinutes: Int? = {
        let saved = UserDefaults.standard.integer(forKey: lastSleepMinutesKey)
        return saved > 0 ? saved : nil
    }()

    @Published var enableLoudnessBalance: Bool = {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: loudnessBalanceKey) != nil
            ? defaults.bool(forKey: loudnessBalanceKey)
            : true
    }() {
        didSet {
            UserDefaults.standard.set(enableLoudnessBalance, forKey: Self.loudnessBalanceKey)
            if let player = audioPlayer {
                if !enableLoudnessBalance {
                    player.volume = 1.0
                } else {
                    let key = (activeEngine?.id).map(String.init) ?? "default"
                    player.volume = engineBalancedVolumeCache[key] ?? 0.78
                }
            }
        }
    }

    @Published var autoPlayNextBook: Bool = {
        UserDefaults.standard.bool(forKey: autoPlayNextBookKey)
    }() {
        didSet {
            UserDefaults.standard.set(autoPlayNextBook, forKey: Self.autoPlayNextBookKey)
        }
    }

    /// 响度均衡纯函数：按当前分贝平均响度平滑映射至 `[0.45, 1.0]`，使不同在线 TTS 音色音量保持接近。
    nonisolated static func balancedVolume(
        averagePowerDB: Float,
        targetDB: Float = -18.0,
        baselineVolume: Float = 0.78
    ) -> Float {
        guard averagePowerDB.isFinite, averagePowerDB > -60 else { return baselineVolume }
        let deltaDB = max(-10.0, min(10.0, targetDB - averagePowerDB))
        let linearGain = powf(10.0, deltaDB / 20.0)
        return min(1.0, max(0.45, baselineVolume * linearGain))
    }

    @Published var rememberPerBookSpeechRate: Bool = {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: rememberPerBookRateKey) != nil
            ? defaults.bool(forKey: rememberPerBookRateKey)
            : true
    }() {
        didSet {
            UserDefaults.standard.set(rememberPerBookSpeechRate, forKey: Self.rememberPerBookRateKey)
            if rememberPerBookSpeechRate, let book = activeBook {
                savePerBookSpeechRate(speechRate, for: book)
            }
        }
    }

    @Published var allowMixWithOthers: Bool = {
        UserDefaults.standard.bool(forKey: allowMixWithOthersKey)
    }() {
        didSet {
            UserDefaults.standard.set(allowMixWithOthers, forKey: Self.allowMixWithOthersKey)
            if isPlaying {
                configureAudioSession()
            }
        }
    }

    private var globalDefaultSpeechRate: Double {
        get {
            let saved = UserDefaults.standard.double(forKey: Self.globalDefaultRateKey)
            if saved >= 0.5 && saved <= 2.5 { return saved }
            let legacy = UserDefaults.standard.double(forKey: "pureread.speechRate")
            return legacy >= 0.5 && legacy <= 2.5 ? legacy : 1.0
        }
        set {
            let clamped = min(2.5, max(0.5, newValue))
            UserDefaults.standard.set(clamped, forKey: Self.globalDefaultRateKey)
        }
    }

    private static func perBookRateKey(for book: PureReadBook) -> String {
        let name = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return "\(name)|\(author)"
        }
        return book.bookUrl
    }

    func storedPerBookSpeechRate(for book: PureReadBook) -> Double? {
        guard let map = UserDefaults.standard.dictionary(forKey: Self.perBookRatesKey) as? [String: Double],
              let rate = map[Self.perBookRateKey(for: book)],
              rate >= 0.5 && rate <= 2.5 else {
            return nil
        }
        return rate
    }

    private func savePerBookSpeechRate(_ rate: Double, for book: PureReadBook) {
        var map = (UserDefaults.standard.dictionary(forKey: Self.perBookRatesKey) as? [String: Double]) ?? [:]
        map[Self.perBookRateKey(for: book)] = min(2.5, max(0.5, rate))
        if map.count > 300 {
            let dropCount = map.count - 300
            for k in map.keys.prefix(dropCount) {
                map.removeValue(forKey: k)
            }
        }
        UserDefaults.standard.set(map, forKey: Self.perBookRatesKey)
    }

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
            if !isApplyingTemporaryBoostRate {
                UserDefaults.standard.set(clamped, forKey: "pureread.speechRate")
                if !isApplyingBookSpeechRate {
                    // 用户手动改语速时，以用户为准并取消水章临时加速恢复。
                    temporaryRateBoost = nil
                    if rememberPerBookSpeechRate, let book = activeBook {
                        savePerBookSpeechRate(clamped, for: book)
                    } else {
                        globalDefaultSpeechRate = clamped
                    }
                }
            }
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
    @Published var enableRoleVoices: Bool = PureReadRoleVoiceStorage.loadEnabled() {
        didSet {
            guard enableRoleVoices != oldValue else { return }
            PureReadRoleVoiceStorage.saveEnabled(enableRoleVoices)
            handleRoleVoiceSettingsChanged(enableChanged: true)
        }
    }
    @Published var roleVoicesByEngine: [String: PureReadRoleVoiceSet] = PureReadRoleVoiceStorage.loadAll()
    @Published var sleepMinutesRemaining: Int? = nil
    @Published var lastError: String? = nil
    /// 按书籍主键（`companionBookKey`）独立保存的精读/精听配置（同书阅读与听书共用，各书互不影响）。
    @Published private(set) var bookSpeechSettingsMap: [String: PureReadBookSpeechSettings] =
        PureReadBookSpeechSettingsStorage.loadAll()
    /// 某本书的精读/精听配置变更时发送其 `companionBookKey`，供阅读页与沉浸听书页按书精准响应。
    let bookSpeechSettingsDidChange = PassthroughSubject<String, Never>()

    private var activeBookKey: String? {
        activeBook.map(PureReadAppContainer.companionBookKey(for:))
    }

    func speechSettings(for bookKey: String) -> PureReadBookSpeechSettings {
        PureReadBookSpeechSettingsStorage.settings(for: bookKey, in: bookSpeechSettingsMap)
    }

    func speechSettings(for book: PureReadBook?) -> PureReadBookSpeechSettings {
        guard let book else { return .default }
        return speechSettings(for: PureReadAppContainer.companionBookKey(for: book))
    }

    func speechMode(for book: PureReadBook?) -> PureReadSpeechMode {
        speechSettings(for: book).mode
    }

    func isAIOptimizationEnabled(for book: PureReadBook?) -> Bool {
        speechSettings(for: book).aiOptimizationEnabled
    }

    /// 当前正在播报书籍的精听档位。
    var speechMode: PureReadSpeechMode {
        speechSettings(for: activeBook).mode
    }

    /// 当前正在播报书籍是否开启 AI 精读与朗读优化。
    var isAIOptimizationEnabled: Bool {
        speechSettings(for: activeBook).aiOptimizationEnabled
    }

    func setSpeechMode(_ mode: PureReadSpeechMode, for book: PureReadBook) {
        updateSpeechSettings(for: book) { $0.mode = mode }
    }

    func setAIOptimizationEnabled(_ enabled: Bool, for book: PureReadBook) {
        updateSpeechSettings(for: book) { $0.aiOptimizationEnabled = enabled }
    }

    func updateSpeechSettings(
        for book: PureReadBook,
        _ mutate: (inout PureReadBookSpeechSettings) -> Void
    ) {
        let key = PureReadAppContainer.companionBookKey(for: book)
        let result = PureReadBookSpeechSettingsStorage.update(for: key, in: &bookSpeechSettingsMap, mutate: mutate)
        guard result.old != result.new else { return }
        PureReadBookSpeechSettingsStorage.saveAll(bookSpeechSettingsMap)
        if activeBookKey == key {
            handleActiveBookSpeechSettingsChanged(from: result.old, to: result.new)
        }
        bookSpeechSettingsDidChange.send(key)
    }

    func removeSpeechSettings(for bookKey: String) {
        guard let removed = bookSpeechSettingsMap.removeValue(forKey: bookKey) else { return }
        PureReadBookSpeechSettingsStorage.saveAll(bookSpeechSettingsMap)
        if activeBookKey == bookKey {
            handleActiveBookSpeechSettingsChanged(from: removed, to: .default)
        }
        bookSpeechSettingsDidChange.send(bookKey)
    }

    private func handleActiveBookSpeechSettingsChanged(
        from old: PureReadBookSpeechSettings,
        to new: PureReadBookSpeechSettings
    ) {
        guard hasActiveSession else { return }
        replayingParagraph = nil
        refreshAIPlans()
    }
    @Published var prefetchNextChapter = UserDefaults.standard.object(forKey: "pureread.tts.prefetchNextChapter") as? Bool ?? true {
        didSet {
            guard prefetchNextChapter != oldValue else { return }
            UserDefaults.standard.set(prefetchNextChapter, forKey: "pureread.tts.prefetchNextChapter")
            updateNextChapterPrefetch()
        }
    }
    @Published var speechCuts: [Int: PureReadSpeechCut] = [:]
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
    /// 播完最后一章且开启「自动续播下一本」时由容器提供书架下一本可听书籍。
    var onRequestNextBook: ((_ finishedBook: PureReadBook) async -> (book: PureReadBook, chapterTitle: String, chapterIndex: Int, body: String)?)?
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
    private var sleepTimerGeneration: UInt64 = 0
    private var ratePrefetchDebounceTask: Task<Void, Never>?
    var prefetchCache: [Int: Data] = [:]
    var prefetchTasks: [Int: Task<Data?, Never>] = [:]
    private typealias ChapterAudio = [Int: (text: String, rate: Double, voiceID: String?, data: Data)]
    private var nextChapterAudio: ChapterAudio = [:]
    private var nextChapterTask: Task<Void, Never>?
    var originalSegmentTexts: [String] = []
    var segmentChapterFractions: [Double] = []
    private var currentSpokenSentenceSpans: [PureReadSentenceSpan] = []
    /// 强持有当前正在播报的系统语音对象，避免 `didFinish` 异步切回 `MainActor` 前已被系统释放导致 `nextSegment()` 失效。
    private var activeUtterance: AVSpeechUtterance?
    private var lastSynthesizerStopAt: CFAbsoluteTime = 0
    var activeEngine: PureReadTTSEngineConfig?
    var activeAPIKey: String?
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
    var companionPreprocess: ((PureReadBook, Int, Bool, (@Sendable (PureReadChapterInsight) -> Void)?) async -> String?)?
    /// 听书翻到下一章后，在后台为刚听完的上一章生成阅读笔记（独立于 AI 朗读优化，不阻塞朗读标注）。
    var companionNotesPreprocess: ((PureReadBook, Int) async -> Void)?
    /// 水章提示开启时，进入第 N 章后台前瞻评估 N+1…N+3 密度（独立存储，不剧透）。
    var companionDensityLookahead: (@MainActor @Sendable (PureReadBook, Int) async -> PureReadLowDensityRun?)?
    @Published var upcomingLowDensityRun: PureReadLowDensityRun? = nil
    var temporaryRateBoost: TemporaryRateBoost? = nil
    var lowDensityTask: Task<Void, Never>? = nil
    private var lowDensitySkipTask: Task<Void, Never>? = nil
    var dismissedLowDensityKeys: Set<String> = []
    /// 容器注入的正文替换净化规则提供者，确保所有听书入口（含非阅读页及自动续播）统一净化正文。
    var replaceRulesProvider: (@MainActor () -> [PureReadReplaceRule])?
    let listeningTracker = PureReadListeningTracker()
    /// 保留完整朗读队列，切换精听档位时无需重切正文或重置当前位置。
    var speechEntries: [SpeakableSegmentEntry] = []
    var aiPlans: [Int: PureReadSpeechPlan] = [:]
    var resolvedSegmentVoices: [Int: String] = [:]
    var chapterCharacterGenders: [String: PureReadCharacterGender] = [:]
    var insightCache: [String: PureReadChapterInsight] = [:]
    /// 当前章从本书前文继承的一致多音字读音（优先级：手动规则 > 本章 AI > 本书继承 > 内置词典）。
    var bookPronunciations: [PureReadPolyphoneFix] = []
    var insightLoadTask: Task<Void, Never>?
    var insightLoadToken = UUID()
    var listeningNotesTasks: [String: Task<Void, Never>] = [:]
    let maxSegmentChars = 160

    static let builtInPolyphonesDefaultsKey = "pureread.enableBuiltInPolyphones"

    /// 「内置网文多音字词典」开关，默认开启（即使未开启 AI 或离线系统语音也能自动纠正高频易错词）。
    static var isBuiltInPolyphonesEnabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: builtInPolyphonesDefaultsKey) == nil
            || defaults.bool(forKey: builtInPolyphonesDefaultsKey)
    }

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
        var breakAfter: PureReadSpeechBreakKind = .paragraphEnd
        var isContinuation: Bool = false
        /// 若为超长对白被拆出的续片，记录同一段对白首片原文，供分角色解析稳定对齐。
        var dialogueOpeningText: String? = nil

        var isParagraphEnd: Bool {
            breakAfter == .paragraphEnd || breakAfter == .sceneBreak
        }
    }

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
        configureRemoteCommands()
        installAudioSessionObservers()
    }

    /// 「正文替换净化」开关（与阅读器共用 `pureread.enableReplaceRules`，默认开启）。
    static var isReplaceRulesEnabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: "pureread.enableReplaceRules") == nil
            || defaults.bool(forKey: "pureread.enableReplaceRules")
    }

    /// 统一听书正文净化：按书籍范围应用启用中的 `scopeContent` 替换净化规则，并清理 `[[IMG:...]]` / `[[PR_IMG:...]]` 插图标记。
    func sanitizeTextForSpeech(_ text: String, book: PureReadBook?, bookTitle: String? = nil) -> String {
        PureReadSpeechTextSanitizer.sanitize(
            text,
            bookName: book?.name ?? bookTitle ?? "",
            sourceUrl: book?.origin ?? "",
            replaceRules: replaceRulesProvider?() ?? [],
            enableReplaceRules: Self.isReplaceRulesEnabled
        )
    }

    func startReading(
        book: PureReadBook? = nil,
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int? = nil,
        text: String,
        engine: PureReadTTSEngineConfig?,
        apiKey: String?,
        startingAtText: String? = nil,
        preserveSleepTimer: Bool = false
    ) {
        // 手动切到已预取的下一章时，跨会话保留匹配的片段；同时记录切章前的会话状态用于听书自动笔记。
        let previousBook = activeBook
        let previousChapter = currentChapterIndex
        let hadActiveSession = !segments.isEmpty
        let reuse = book?.bookUrl == activeBook?.bookUrl && chapterIndex == currentChapterIndex.map { $0 + 1 }
            && engine == activeEngine && apiKey == activeAPIKey
        let prepared = reuse ? nextChapterAudio : [:]
        // 即将立刻激活新会话，避免先 setActive(false) 再立即 setActive(true) 触发 AVAudioSession IsBusy。
        stop(clearCallbacks: false, deactivateAudioSession: false, preserveSleepTimer: preserveSleepTimer)
        let sanitizedText = sanitizeTextForSpeech(text, book: book, bookTitle: bookTitle)
        let sanitizedStartText: String? = startingAtText.map { raw in
            let cleaned = sanitizeTextForSpeech(raw, book: book, bookTitle: bookTitle)
            return cleaned.isEmpty ? raw : cleaned
        }
        let entries = Self.buildSpeakableEntries(
            from: sanitizedText,
            maxChars: maxSegmentChars,
            bookName: book?.name ?? bookTitle,
            sourceUrl: book?.origin,
            splitDialogue: shouldSplitDialogue(for: engine)
        )
        guard !entries.isEmpty else {
            UnifiedSpeechAudioEngine.shared.isCoordinatedExternally = false
            PureReadAudioSessionCoordinator.shared.release(owner: "ambient", deactivateIfIdle: false)
            PureReadAudioSessionCoordinator.shared.release(owner: "tts")
            lastError = "当前章节无可朗读正文"
            return
        }
        let startIndex = Self.findStartingSegmentIndex(in: entries, matching: sanitizedStartText)
        generation &+= 1
        activeBook = book
        if rememberPerBookSpeechRate, let book {
            let bookTargetRate = storedPerBookSpeechRate(for: book) ?? globalDefaultSpeechRate
            if abs(speechRate - bookTargetRate) > 0.001 {
                isApplyingBookSpeechRate = true
                speechRate = bookTargetRate
                isApplyingBookSpeechRate = false
            }
        }
        currentBookTitle = bookTitle
        activeEngine = engine
        activeAPIKey = apiKey
        syncTemporaryRateBoost(for: book, chapter: chapterIndex)
        installChapter(entries, title: chapterTitle, body: sanitizedText, index: chapterIndex, start: startIndex, prepared: prepared)
        scheduleUpcomingLowDensityCheck(for: book, chapter: chapterIndex)
        if hadActiveSession,
           let previousBook,
           let book,
           previousBook.bookUrl == book.bookUrl,
           let previousChapter,
           let chapterIndex,
           chapterIndex == previousChapter + 1 {
            scheduleListeningNotesPreprocess(book: previousBook, completedChapter: previousChapter)
        }
        self.resetHTTPTTSCircuitBreaker()
        self.lastError = nil
        self.isPlaying = true
        trackListening(.listeningStart)
        trackListening(.optimization, result: isAIOptimizationEnabled)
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
        resolvedSegmentVoices = [:]
        chapterCharacterGenders = [:]
        prepareAIPlansForNewChapter(entries)
        currentSegmentIndex = speechBriefs[start]?.first ?? start
        // 切章时正文、净化规则、读音或角色音色可能已更新，逐段核对真正送给 TTS 的内容。
        for (i, clip) in prepared where i >= currentSegmentIndex && segments.indices.contains(i) && !shouldSkip(i) {
            if segments[i].text == clip.text
                && effectiveSpeechRate(for: i) == clip.rate
                && resolvedVoiceID(forSegmentAt: i) == clip.voiceID {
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

    func resume(recordInteraction: Bool = true) {
        guard !isPlaying, !segments.isEmpty else { return }
        isPlaying = true
        trackListening(.listeningStart)
        trackListening(.optimization, result: isAIOptimizationEnabled)
        listenStartedAt = Date()
        syncIdleTimer()
        configureAudioSession()
        AmbientNoisePlayer.shared.startIfEnabled()
        schedulePrefetchWindow(around: currentSegmentIndex)
        speakCurrentSegment()
        updateNowPlaying()
        if recordInteraction {
            noteListeningInteraction()
        } else if let book = activeBook {
            listeningTracker.clearStop(bookKey: PureReadAppContainer.companionBookKey(for: book))
        }
    }

    func togglePlayPause() {
        if isPlaying {
            userPause()
        } else {
            resume()
        }
    }

    /// 用户主动暂停（空闲不足 10 分钟视为确认交互；长空闲后暂停仅记停止点，不推进确认进度）。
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

    func syncIdleTimer(keepAwakeOverride: Bool? = nil) {
        let keepAwake = keepAwakeOverride ?? UserDefaults.standard.bool(forKey: "pureread.speechKeepScreenOn")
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

    func stop(
        clearCallbacks: Bool = false,
        deactivateAudioSession: Bool = true,
        preserveSleepTimer: Bool = false
    ) {
        generation &+= 1
        pause(deactivateAudioSession: deactivateAudioSession)
        cancelAllPrefetches()
        if !preserveSleepTimer {
            sleepTimerGeneration &+= 1
            sleepTimerTask?.cancel()
            sleepTimerTask = nil
            sleepMinutesRemaining = nil
            stopAfterCurrentChapter = false
        }
        restoreTemporaryRateBoostIfActive()
        temporaryRateBoost = nil
        lowDensityTask?.cancel()
        lowDensityTask = nil
        lowDensitySkipTask?.cancel()
        lowDensitySkipTask = nil
        upcomingLowDensityRun = nil
        segments = []
        originalSegmentTexts = []
        segmentChapterFractions = []
        speechEntries = []
        aiPlans = [:]
        resolvedSegmentVoices = [:]
        chapterCharacterGenders = [:]
        bookPronunciations = []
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
              let cut = speechCuts[speechEntries[index].paragraphIndex] else { return false }
        return speechMode.skips(cut)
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
            if self.autoPlayNextBook, let finished = self.activeBook, let nextBookLoader = self.onRequestNextBook {
                if let upcoming = await nextBookLoader(finished),
                   !Task.isCancelled, self.generation == gen, self.isPlaying {
                    let engine = self.activeEngine
                    let apiKey = self.activeAPIKey
                    self.startReading(
                        book: upcoming.book,
                        bookTitle: upcoming.book.name,
                        chapterTitle: upcoming.chapterTitle,
                        chapterIndex: upcoming.chapterIndex,
                        text: upcoming.body,
                        engine: engine,
                        apiKey: apiKey,
                        preserveSleepTimer: true
                    )
                    Toast.show("已自动续播《\(upcoming.book.name)》", kind: .information)
                    return
                }
            }
            self.noteListeningStop(.finished)
            self.stop()
        }
    }

    @discardableResult
    private func switchChapter(to chapter: (title: String, body: String), offset: Int) -> Bool {
        let sanitizedBody = sanitizeTextForSpeech(chapter.body, book: activeBook, bookTitle: currentBookTitle)
        let entries = Self.buildSpeakableEntries(
            from: sanitizedBody, maxChars: maxSegmentChars,
            bookName: activeBook?.name ?? currentBookTitle, sourceUrl: activeBook?.origin,
            splitDialogue: shouldSplitDialogue(for: activeEngine)
        )
        guard !entries.isEmpty else { return false }
        let previousBook = activeBook
        let previousChapter = currentChapterIndex
        let nextIndex = currentChapterIndex.map { max(0, $0 + offset) }
        let prepared = offset == 1 ? nextChapterAudio : [:]
        lowDensitySkipTask?.cancel()
        lowDensitySkipTask = nil
        cancelAllPrefetches()
        syncTemporaryRateBoost(for: activeBook, chapter: nextIndex)
        installChapter(entries, title: chapter.title, body: sanitizedBody, index: nextIndex,
                       start: 0, prepared: prepared)
        scheduleUpcomingLowDensityCheck(for: activeBook, chapter: nextIndex)
        if offset == 1, let previousBook, let previousChapter {
            scheduleListeningNotesPreprocess(book: previousBook, completedChapter: previousChapter)
        }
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
        sleepTimerGeneration &+= 1
        let timerGen = sleepTimerGeneration
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        let validMinutes = minutes.flatMap { $0 > 0 ? $0 : nil }
        sleepMinutesRemaining = validMinutes
        guard let validMinutes else { return }
        // 用户主动开启有效睡眠定时时补记一次听书交互，确认当前播放位置。
        noteListeningInteraction()
        lastSleepTimerMinutes = validMinutes
        UserDefaults.standard.set(validMinutes, forKey: Self.lastSleepMinutesKey)
        sleepTimerTask = Task { [weak self] in
            var remaining = validMinutes
            while remaining > 0 {
                do {
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, self.sleepTimerGeneration == timerGen else { return }
                remaining -= 1
                self.sleepMinutesRemaining = remaining > 0 ? remaining : nil
            }
            guard !Task.isCancelled, let self, self.sleepTimerGeneration == timerGen else { return }
            self.sleepTimerTask = nil
            self.noteListeningStop(.sleepTimer)
            self.pause()
            Toast.show("睡眠定时到达，已停止朗读", kind: .information)
        }
    }

    /// 试听校验（必须实际获取并解码播放音频，独立试听通道，不中断后台书籍朗读）。
    func audition(
        engine: PureReadTTSEngineConfig,
        apiKey: String?,
        voiceOverride: String? = nil,
        sampleText: String = "微风拂过青石巷口，远山暮色正缓缓降临。"
    ) async throws {
        let session = AVAudioSession.sharedInstance()
        do {
            let desiredOptions = isPlaying ? desiredAudioSessionOptions : [.mixWithOthers]
            if session.category != .playback || session.mode != .spokenAudio || session.categoryOptions != desiredOptions {
                try session.setCategory(.playback, mode: .spokenAudio, options: desiredOptions)
            }
            try session.setActive(true)
            PureReadAudioSessionCoordinator.shared.acquire(owner: "audition")
        } catch {
            PureReadDiagnostics.shared.record(.error, category: "TTS", message: "试听音频会话激活失败：\(error.localizedDescription)")
        }

        do {
            let resolvedVoice = voiceOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            let data = try await httpTTS.synthesize(
                config: engine,
                text: sampleText,
                speechRate: speechRate,
                voiceOverride: (resolvedVoice?.isEmpty == false) ? resolvedVoice : engine.voiceID,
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

    // MARK: - 智能短句切分（句子边界打包 + 发声规范化 + 分级多音字纠正）

    static func activeManualPronunciationEntries(
        bookName: String? = nil,
        sourceUrl: String? = nil
    ) -> [PureReadPronunciationEntry] {
        PureReadPronunciationStore.load().compactMap { rule in
            guard rule.isEnabled, !rule.original.isEmpty else { return nil }
            let scope = rule.bookScope.trimmingCharacters(in: .whitespacesAndNewlines)
            if !scope.isEmpty {
                let tokens = scope
                    .split { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let matched = tokens.contains { token in
                    (bookName?.localizedCaseInsensitiveContains(token) ?? false) ||
                    (sourceUrl?.localizedCaseInsensitiveContains(token) ?? false)
                }
                guard matched else { return nil }
            }
            return PureReadPronunciationEntry(
                original: rule.original,
                replacement: rule.replacement,
                isRegex: rule.isRegex
            )
        }
    }

    static func buildSpeakableSegments(
        from text: String,
        maxChars: Int = 160,
        bookName: String? = nil,
        sourceUrl: String? = nil,
        splitDialogue: Bool = false
    ) -> [PureReadDialogueSegment] {
        buildSpeakableEntries(
            from: text,
            maxChars: maxChars,
            bookName: bookName,
            sourceUrl: sourceUrl,
            splitDialogue: splitDialogue
        ).map(\.segment)
    }

    static func buildSpeakableEntries(
        from text: String,
        maxChars: Int = 160,
        bookName: String? = nil,
        sourceUrl: String? = nil,
        splitDialogue: Bool = false
    ) -> [SpeakableSegmentEntry] {
        let manualRules = activeManualPronunciationEntries(bookName: bookName, sourceUrl: sourceUrl)
        let enableBuiltIn = isBuiltInPolyphonesEnabled
        let chunks = PureReadSpeechChunker.chunk(
            text: text,
            maxChars: maxChars,
            splitDialogue: splitDialogue
        )
        var result: [SpeakableSegmentEntry] = []
        result.reserveCapacity(chunks.count)
        var nextID = 0
        var activeDialogueHeadDisplay: String? = nil

        for chunk in chunks {
            if chunk.isDialogue {
                if !chunk.isContinuation {
                    activeDialogueHeadDisplay = chunk.text
                }
            } else {
                activeDialogueHeadDisplay = nil
            }
            let normalized = PureReadSpeechTextNormalizer.normalizeForSpeech(chunk.text)
            let spoken = PureReadPronunciationEngine.apply(
                to: normalized,
                manualRules: manualRules,
                enableBuiltInLexicon: enableBuiltIn
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !spoken.isEmpty else { continue }
            result.append(SpeakableSegmentEntry(
                segment: PureReadDialogueSegment(
                    id: nextID,
                    text: spoken,
                    isDialogue: chunk.isDialogue,
                    inferredSpeaker: chunk.inferredSpeaker
                ),
                displayText: chunk.text,
                chapterFraction: chunk.chapterFraction,
                paragraphIndex: chunk.paragraphIndex,
                breakAfter: chunk.breakAfter,
                isContinuation: chunk.isContinuation,
                dialogueOpeningText: (chunk.isDialogue && chunk.isContinuation) ? activeDialogueHeadDisplay : nil
            ))
            nextID += 1
        }
        return result
    }

    /// 供水章「跳过」按钮调用：先后台加载并校验目标章，成功后再取消当前播放并切章；
    /// 失败时保留当前播放并弹出提示；加载期间若用户已手动切章、切书或停止则放弃跳转。
    func skipToChapterIfUnchanged(
        target: Int,
        book: PureReadBook,
        onSucceeded: @escaping @MainActor @Sendable () -> Void
    ) {
        guard let loader = onRequestNextChapter else { return }
        let expectedBookUrl = book.bookUrl
        let expectedChapter = currentChapterIndex
        let wasPlaying = isPlaying

        lowDensitySkipTask?.cancel()
        lowDensitySkipTask = Task { [weak self] in
            let payload = await loader(target, .playback)
            guard !Task.isCancelled, let self else { return }
            self.lowDensitySkipTask = nil
            guard self.hasActiveSession,
                  self.activeBook?.bookUrl == expectedBookUrl,
                  self.currentChapterIndex == expectedChapter,
                  (!wasPlaying || self.isPlaying) else { return }
            guard let payload else {
                Toast.show("未能加载第 \(target + 1) 章")
                return
            }
            let sanitized = self.sanitizeTextForSpeech(payload.body, book: book, bookTitle: self.currentBookTitle)
            let previewEntries = Self.buildSpeakableEntries(
                from: sanitized,
                maxChars: self.maxSegmentChars,
                bookName: book.name,
                sourceUrl: book.origin,
                splitDialogue: self.shouldSplitDialogue(for: self.activeEngine)
            )
            guard !previewEntries.isEmpty else {
                Toast.show("未能加载第 \(target + 1) 章")
                return
            }
            let offset = target - (expectedChapter ?? target)
            self.generation &+= 1
            self.playTask?.cancel()
            self.playTask = nil
            self.isSynthesizing = false
            self.endBackgroundAssertion()
            if self.switchChapter(to: payload, offset: offset) {
                onSucceeded()
            } else {
                Toast.show("未能加载第 \(target + 1) 章")
            }
        }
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
            let voiceID = resolvedVoiceID(forSegmentAt: targetIdx)
            prefetchTasks[targetIdx] = Task { [weak self] in
                let outcome = await Self.synthesizeWithRetry(
                    service: service,
                    engine: engine,
                    text: text,
                    rate: rate,
                    voiceOverride: voiceID,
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

    /// 标注迟到时只补有变化的片段。已生成且内容、语速、音色一致的片段继续复用。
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
        let settings = speechSettings(for: book)
        let roleEnabled = enableRoleVoices
        let roleVoicesSnapshot = roleVoicesByEngine
        let waitingForMarks = insightLoadTask != nil
            && upcomingInsight(book: book, chapter: next)?.hasSpeechPlans(for: settings.mode, requiresRoleDialogues: roleEnabled) != true
        let key = activeAPIKey
        nextChapterTask = Task(priority: .utility) { [weak self] in
            // 留时间给本地标注和快速返回的模型。模型超时也不阻塞在线语音。
            if waitingForMarks { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            guard !Task.isCancelled, let payload = await loader(next, .prefetch),
                  !Task.isCancelled, let self,
                  self.speechSettings(for: book) == settings,
                  self.enableRoleVoices == roleEnabled,
                  self.roleVoicesByEngine == roleVoicesSnapshot else { return }
            let sanitizedBody = self.sanitizeTextForSpeech(payload.body, book: book, bookTitle: book.name)
            guard !sanitizedBody.isEmpty else { return }
            let entries = Self.buildSpeakableEntries(
                from: sanitizedBody, maxChars: self.maxSegmentChars, bookName: book.name, sourceUrl: book.origin,
                splitDialogue: roleEnabled
            )
            let marks = self.upcomingInsight(book: book, chapter: next).flatMap {
                $0.matchesSpeechSource(sanitizedBody) ? $0 : nil
            }
            let nextBookPronunciations: [PureReadPolyphoneFix]
            let nextCharacterGenders: [String: PureReadCharacterGender]
            if let companion = self.companionEngine {
                let store = await companion.store
                let bookKey = PureReadAppContainer.companionBookKey(for: book)
                if settings.aiOptimizationEnabled {
                    nextBookPronunciations = await store.pronunciations(
                        bookKey: bookKey,
                        before: next,
                        in: sanitizedBody
                    )
                } else {
                    nextBookPronunciations = []
                }
                if roleEnabled {
                    let priorInsights = await store.insights(bookKey: bookKey, upToChapter: next)
                    nextCharacterGenders = PureReadRoleVoiceResolver.characterGenderMap(from: priorInsights)
                } else {
                    nextCharacterGenders = [:]
                }
            } else {
                nextBookPronunciations = []
                nextCharacterGenders = [:]
            }
            guard !Task.isCancelled,
                  self.speechSettings(for: book) == settings,
                  self.enableRoleVoices == roleEnabled,
                  self.roleVoicesByEngine == roleVoicesSnapshot else { return }
            let manualRules = Self.activeManualPronunciationEntries(bookName: book.name, sourceUrl: book.origin)
            let enableBuiltIn = Self.isBuiltInPolyphonesEnabled
            let cuts = PureReadSpeechPlanner.cuts(in: sanitizedBody, insight: marks)
            let briefs = self.briefSegments(
                entries: entries, body: sanitizedBody, insight: marks, cuts: cuts, mode: settings.mode
            )
            for (index, entry) in entries.enumerated() {
                guard !Task.isCancelled,
                      self.speechSettings(for: book) == settings,
                      self.enableRoleVoices == roleEnabled,
                      self.roleVoicesByEngine == roleVoicesSnapshot else { return }
                let brief = briefs[index]
                if cuts[entry.paragraphIndex].map(settings.mode.skips) == true || (brief?.first ?? index) != index {
                    self.nextChapterAudio.removeValue(forKey: index)
                    continue
                }
                guard let plan = Self.speechPlan(
                    for: entry,
                    insight: marks,
                    brief: brief,
                    bookPronunciations: nextBookPronunciations,
                    manualRules: manualRules,
                    enableBuiltInPolyphones: enableBuiltIn
                ), !plan.text.isEmpty else { continue }
                let baseRate = self.effectiveBaseRate(forChapter: next, book: book)
                let rate = self.effectiveSpeechRate(plan: plan, baseRate: baseRate)
                let voiceID = self.resolvedVoiceID(
                    for: entry.segment,
                    displayText: entry.displayText,
                    dialogueOpeningText: entry.dialogueOpeningText,
                    isBrief: brief != nil,
                    insight: marks,
                    characterGenders: nextCharacterGenders,
                    engine: engine
                )
                if let cached = self.nextChapterAudio[index],
                   cached.text == plan.text,
                   cached.rate == rate,
                   cached.voiceID == voiceID { continue }
                if PureReadPowerPolicy.shouldPauseBackgroundHeavyWork {
                    self.nextChapterTask = nil
                    return
                }
                let result = await Self.synthesizeWithRetry(
                    service: self.httpTTS, engine: engine, text: plan.text, rate: rate, voiceOverride: voiceID, apiKey: key
                )
                // 预生成失败时保留已完成的片段，不影响当前播放的错误计数和降级策略。
                guard !Task.isCancelled, case .audio(let data) = result,
                      let mapped = await Self.mapChapterAudio(data),
                      !Task.isCancelled,
                      self.speechSettings(for: book) == settings,
                      self.enableRoleVoices == roleEnabled,
                      self.roleVoicesByEngine == roleVoicesSnapshot else { return }
                self.nextChapterAudio[index] = (plan.text, rate, voiceID, mapped)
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
        voiceOverride: String?,
        apiKey: String?
    ) async -> SynthesizeAttemptOutcome {
        for attempt in 0..<2 {
            if Task.isCancelled { return .transientFailure("已取消") }
            do {
                let data = try await service.synthesize(
                    config: engine,
                    text: text,
                    speechRate: rate,
                    voiceOverride: voiceOverride,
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
        let needsSentenceSync = currentSpokenSentenceSpans.count > 1
        let needsLoudnessMeter = enableLoudnessBalance
        guard needsSentenceSync || needsLoudnessMeter else { return }
        let engineKey = (activeEngine?.id).map(String.init) ?? "default"
        sentenceSyncTask = Task { @MainActor [weak self, weak player] in
            var loudnessSamples = 0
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
                    if needsSentenceSync {
                        self.syncSentenceFromAudioPlayer(player)
                    }
                    if self.enableLoudnessBalance, loudnessSamples < 4 {
                        player.updateMeters()
                        let avgDB = player.averagePower(forChannel: 0)
                        if avgDB > -55 {
                            loudnessSamples += 1
                            let targetVol = Self.balancedVolume(averagePowerDB: avgDB)
                            let prev = self.engineBalancedVolumeCache[engineKey] ?? player.volume
                            let blended = prev * 0.65 + targetVol * 0.35
                            self.engineBalancedVolumeCache[engineKey] = blended
                            player.setVolume(blended, fadeDuration: 0.12)
                        }
                    }
                    if !needsSentenceSync && loudnessSamples >= 4 {
                        return
                    }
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
        if seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            nextSegment()
            return
        }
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
            let voiceID = resolvedVoiceID(forSegmentAt: idx)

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
                        voiceOverride: voiceID,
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
            if enableLoudnessBalance {
                player.isMeteringEnabled = true
                let engineKey = (activeEngine?.id).map(String.init) ?? "default"
                player.volume = engineBalancedVolumeCache[engineKey] ?? 0.78
            } else {
                player.volume = 1.0
            }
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
        let resolvedSystemVoiceID = resolvedVoiceID(forSegmentAt: currentSegmentIndex, engineOverride: .some(nil)) ?? ""
        if !resolvedSystemVoiceID.isEmpty, let matched = AVSpeechSynthesisVoice(identifier: resolvedSystemVoiceID) {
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
        if !enableRoleVoices && enableDialoguePitch && seg.isDialogue {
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

    private var desiredAudioSessionOptions: AVAudioSession.CategoryOptions {
        allowMixWithOthers ? [.mixWithOthers] : []
    }

    /// 若音频会话尚未持有 `"tts"` 租约（例如先前暂停后已停用）或类别/混音策略被改动，立即重新激活 `.playback / .spokenAudio`。
    private func ensurePlaybackAudioSession() {
        let session = AVAudioSession.sharedInstance()
        let desired = desiredAudioSessionOptions
        if !PureReadAudioSessionCoordinator.shared.isOwned(by: "tts")
            || session.category != .playback
            || session.mode != .spokenAudio
            || session.categoryOptions != desired {
            configureAudioSession()
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        let desired = desiredAudioSessionOptions
        // 注意：.allowBluetooth / .allowBluetoothA2DP 仅适用于 .playAndRecord/.record，
        // 传给 .playback 会抛 OSStatus -50 (badParam) 导致会话停留在 .soloAmbient 从而熄屏停播！
        // 默认 options: [] 独占播放并原生支持蓝牙耳机/AirPlay/锁屏控制；开启混音时附加 .mixWithOthers。
        do {
            if session.category != .playback || session.mode != .spokenAudio || session.categoryOptions != desired {
                do {
                    try session.setCategory(.playback, mode: .spokenAudio, options: desired)
                } catch {
                    try session.setCategory(.playback, options: desired)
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
                    if self.isPlaying {
                        self.noteListeningStop(.interrupted)
                        self.pause()
                    }
                case .ended:
                    let shouldResume = self.wasPlayingBeforeInterruption && options.contains(.shouldResume)
                    self.wasPlayingBeforeInterruption = false
                    if shouldResume {
                        // 系统中断结束后的自动恢复不视为用户确认，避免睡着期间误推进确认进度。
                        self.resume(recordInteraction: false)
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
                    guard let self, self.isPlaying else { return }
                    self.noteListeningStop(.interrupted)
                    self.pause()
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
        // 注意：回到前台/亮屏不记为听书交互（不调用 noteListeningInteraction），避免睡着后醒来亮屏误确认进度。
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
