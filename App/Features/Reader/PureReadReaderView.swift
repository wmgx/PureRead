import AVFoundation
import PureReadAI
import PureReadFoundation
import PureReadLibrary
import PureReadLocalBook
import PureReadModels
import PureReadNetwork
import PureReadRuleEngine
import PureReadStorage
import PureReadTTS
import SwiftUI
import UIKit

@MainActor
final class PureReadReaderSession: ObservableObject {
    // MARK: - UI-Observed State
    @Published var currentBookOverride: PureReadBook? = nil
    @Published var chapters: [PureReadChapter] = []
    @Published var currentIndex: Int = 0
    @Published var chapterBody: String = ""
    @Published var isLoading = true
    @Published var errorMessage: String? = nil
    @Published var circuitRetryUntil: Date? = nil
    @Published var circuitHost: String? = nil
    @Published var scrollBoundaryPullHint: String? = nil
    @Published var isScrollAtBottomOrShort: Bool = false
    @Published var activeFootnote: PureReadEPUBFootnote? = nil
    @Published var lightboxImage: UIImage? = nil
    @Published var lightboxCaption: String = ""
    @Published var showLightbox: Bool = false
    @Published var focusedParagraphIndex: Int = 0
    @Published var focusScrollToken: UUID = UUID()
    @Published var replaceAIRunning: Bool = false
    @Published var replaceAIError: String? = nil
    @Published var replaceAISuggestion: PureReadAIRegexSuggestion? = nil
    @Published var replaceLiveValidation: PureReadAIRegexSuggestion? = nil
    @Published var showHighRiskRegexConfirm: Bool = false
    @Published var hasAIKeyForReplace: Bool = false
    @Published var lastAppliedReplaceRule: PureReadReplaceRule? = nil
    @Published var reentryGapDays: Int? = nil
    @Published var reentryUsesDeepCatchUp: Bool = false
    @Published var showBookCompletionNudge: Bool = false
    @Published var bookCompletionNudgeDismissedForBook: Bool = false
    /// 整章当前渲染快照：原始渲染文本（含插图标记）、排版后可见文本、标题、指纹、分页表、当前页码与精读标记必须原子同步，避免 `@Published` `willSet` 触发同步刷新时出现撕裂读。
    struct ChapterDisplayState {
        var rawText: String = ""
        var text: String = ""
        var title: String? = nil
        var textKey: Int = 0
        var pages: [PureReadPageSlice] = []
        var currentPageIndex: Int = 0
        var listeningParagraphs: [Int: PureReadListeningParagraph] = [:]
        var displayToRawParagraph: [Int] = []
    }

    @Published var displayState = ChapterDisplayState()
    var chapterRenderText: String { displayState.rawText }
    var chapterLayoutText: String { displayState.text }
    var chapterLayoutTitle: String? { displayState.title }
    var chapterTextKey: Int { displayState.textKey }
    var pages: [PureReadPageSlice] { displayState.pages }
    var currentPageIndex: Int {
        get { displayState.currentPageIndex }
        set { displayState.currentPageIndex = newValue }
    }
    var listeningParagraphs: [Int: PureReadListeningParagraph] { displayState.listeningParagraphs }
    var previewLayout = PureReadPreviewLayout()
    var previewTextKey: Int { displayState.textKey ^ displayState.listeningParagraphs.hashValue }
    var isApplyingLayout = false
    var expandedDigestParagraphs: Set<Int> = []
    @Published var readingSpeechInsight: PureReadChapterInsight? = nil
    var readingSpeechInsightChapter: Int? = nil
    @Published var isLoadingReadingSpeechMarks: Bool = false
    @Published var readingSpeechMarksError: String? = nil
    var readingSpeechLoadTask: Task<Void, Never>? = nil
    var chapterLayoutChapterIndex: Int? = nil
    @Published var viewportSize: CGSize = .zero
    var companionPageAnchor: (chapter: Int, offset: Int)?
    let motion = PureReadReaderMotionState()
    var pageDragOffset: CGFloat {
        get { motion.pageDragOffset }
        set { if motion.pageDragOffset != newValue { motion.pageDragOffset = newValue } }
    }
    var pullBookmarkOffset: CGFloat {
        get { motion.pullBookmarkOffset }
        set { if motion.pullBookmarkOffset != newValue { motion.pullBookmarkOffset = newValue } }
    }
    var pullBookmarkReadyHapticFired: Bool = false
    var curlDragFraction: CGFloat {
        get { motion.curlDragFraction }
        set { if motion.curlDragFraction != newValue { motion.curlDragFraction = newValue } }
    }
    @Published var curlForward: Bool = true
    @Published var curlAnchorY: CGFloat? = nil
    @Published var isDraggingCurl = false
    @Published var scrubbingChapterIndex: Int? = nil
    @Published var scrollToTopToken = UUID()
    @Published var scrollToOriginToken = UUID()
    @Published var spokenScrollToken = UUID()
    @Published var speechFollowsUserPage = true
    @Published var exitSlideOffset: CGFloat = 0
    @Published var isExitingReader = false
    @Published var showParagraphDetails = false
    @Published var showTitleDetails = false
    @Published var showFourMargins = false
    @Published var showHeaderCustomize = false
    @Published var showFooterCustomize = false
    var settingsSheetDragOffset: CGFloat {
        get { motion.settingsSheetDragOffset }
        set { if motion.settingsSheetDragOffset != newValue { motion.settingsSheetDragOffset = newValue } }
    }
    @Published var showCustomFontImporter = false
    @Published var customFontsRevision: Int = 0
    @Published var showChrome = false
    @Published var showTOCDrawer = false
    @Published var showSettingsSheet = false
    @Published var showSearchSheet = false
    @Published var showDownloadSheet = false
    @Published var showTapZoneEditor = false
    @Published var showBookCoverPage = false
    @Published var showBookEndPage = false
    @Published var showKnowledgeHub = false
    @Published var showAudioSheet = false
    @Published var showChangeSourceSheet = false
    @Published var showQuickRateSheet = false
    @Published var showQuickTimerSheet = false
    @Published var showQuickAmbientSheet = false
    @Published var showQuickSpeechLevels = false
    @Published var showQuickTTSSettingsSheet = false
    /// 上次可能听睡着的补救提示。
    @Published var sleepRecoveryRecord: PureReadListeningRecord? = nil
    @Published var chapterEntityMarks: [PureReadInlineEntityMark] = []
    @Published var chapterParaCommentSummary: PureReadParagraphCommentSummary? = nil
    @Published var activeParaCommentRequest: PureReadParagraphCommentSheetRequest? = nil
    var paraCommentLoadTask: Task<Void, Never>? = nil
    @Published var characterCardRequest: PureReadCharacterCardRequest? = nil
    @Published var askWhoRequest: PureReadAskWhoRequest? = nil
    var companionInsights: [PureReadChapterInsight] = []
    var characterIndex = PureReadCharacterIndex(insights: [])
    var characterIndexChapter: Int?
    var companionPreprocessTask: Task<Void, Never>? = nil
    @Published var upcomingLowDensityRun: PureReadLowDensityRun? = nil
    var lowDensityLookaheadTask: Task<Void, Never>? = nil
    var dismissedLowDensityKeys: Set<String> = []
    var lastLowDensityChapterKey: String? = nil
    @Published var companionAnswerRunning = false
    @Published var companionConversation = PureReadCompanionConversation()
    @Published var companionAnalysisRunning = false
    @Published var companionRetryRunning = false
    var companionGenreTask: Task<Void, Never>? = nil
    var companionLastReadAt: Date? = nil
    var activeSelectionRange: NSRange?
    @Published var dictionaryTerm: String? = nil
    @Published var quoteCardText: String? = nil
    @Published var activeSelectedText: String? = nil
    @Published var activeSelectedRect: CGRect? = nil
    @Published var clearSelectionToken = UUID()
    @Published var isDraggingPage = false
    @Published var isScrubbingSlider = false
    @Published var settingsTab: ReaderSettingsTab = .text
    @Published var showMoreSettings: Bool = false
    @Published var tocActiveTab: TOCDrawerTab = .catalog
    @Published var tocHighlights: [ReadingHighlight] = []
    @Published var tocBookmarks: [PureReadBookmark] = []
    @Published var collapsedVolumeIndices: Set<Int> = []
    @Published var tocSearch = ""
    @Published var tocReversed = false
    @Published var tocReadFilter: TOCReadFilter = .all
    @Published var tocOfflineFilter: TOCOfflineFilter = .all
    @Published var scrubCurrentChapterMode = false
    @Published var readIndices: Set<Int> = []
    @Published var downloadedIndices: Set<Int> = []
    @Published var returnPoint: (chapterIndex: Int, title: String, pageIndex: Int, utf16Offset: Int?)? = nil
    @Published var showEditContentSheet = false
    @Published var editContentDraft = ""
    @Published var isAutoReading = false
    @Published var autoReadPaused = false
    @Published var spokenHighlightRevision: UInt64 = 0
    @Published var activePreviewSlider: ReaderPreviewSlider? = nil
    @Published var ftsQuery = ""
    @Published var ftsLastQuery = ""
    @Published var ftsReadOnlyScope = false
    @Published var ftsHasSearched = false
    @Published var ftsIsSearching = false
    @Published var ftsHits: [PureReadChapter] = []
    @Published var selectedParagraph: String? = nil
    var highlightDraftRange: NSRange? = nil
    @Published var showReplaceRuleSheet = false
    @Published var replaceDraftName = ""
    @Published var replaceDraftPattern = ""
    @Published var replaceDraftReplacement = ""
    @Published var replaceDraftIsRegex = false
    @Published var replaceDraftCurrentBookOnly = false
    @Published var typoFixOriginal: String? = nil
    @Published var typoFixReplacement: String = ""
    @Published var typoFixCurrentBookOnly: Bool = true
    @Published var showHighlightSheet = false
    @Published var highlightDraftNote = ""
    @Published var highlightDraftColor: HighlightColor = .amber
    @Published var highlightDraftStyle: HighlightStyle = .marker
    @Published var tapZoneConfig = PureReadTapZoneConfig.load()
    @Published var pulseHighlightQuote: String? = nil
    @Published var pulseHighlightRange: NSRange? = nil
    @Published var pulseHighlightChapterIndex: Int? = nil
    @Published var pulseHighlightPhase: Int = 0

    // MARK: - Non-UI Runtime Caches, Tasks & Helpers (non-@Published)
    var autoReadScrollY: CGFloat = 0
    var repaginateDebounceTask: Task<Void, Never>? = nil
    var persistPagePositionTask: Task<Void, Never>? = nil
    var prefetchedBodies: [Int: String] = [:]
    var prefetchedLayouts: [Int: PureReadChapterLayout] = [:]
    var prefetchedLayoutSpecs: [Int: String] = [:]
    var prefetchTask: Task<Void, Never>? = nil
    var recentTurnTimestamps: [Date] = []
    var epubExtras: [Int: PureReadEPUBChapterExtras] = [:]
    var replaceValidationTask: Task<Void, Never>? = nil
    var replaceValidationGeneration: UUID = UUID()
    var undoReplaceDismissTask: Task<Void, Never>? = nil
    var reentryDismissTask: Task<Void, Never>? = nil
    var lastTurnDelta: Int = 1
    var pendingLandOnLastPage: Bool = false
    let pageSettleAnimator = PRFrameAnimator()
    var pendingOpenTOCAfterAudioDismiss = false
    var pendingOpenAICompletionAfterBookEndDismiss = false
    var pendingJumpToSpokenSegment: Bool = false
    var lastDragEndedAt: Date = .distantPast
    var paginatedPanStartLocation: CGPoint? = nil
    var pendingPageTurnTarget: Int? = nil
    var sessionStartedAt: Date? = nil
    var sessionTotalVisualSeconds: Int = 0
    var pendingInitialPageIndex: Int? = nil
    var pendingInitialAnchor: CorpusAnchor? = nil
    var pendingLayoutAnchor: CorpusAnchor? = nil
    var pendingLayoutAnchorChapterIndex: Int? = nil
    var loadGeneration: Int = 0
    var sessionWordsRead: Int = 0
    var savedSystemBrightness: CGFloat? = nil
    var pulseHighlightTask: Task<Void, Never>? = nil
    var speechStartTask: Task<Void, Never>? = nil
    var entityMarkTask: Task<Void, Never>? = nil
    var entityMarkGeneration: UInt64 = 0
    var characterIndexTask: Task<Void, Never>? = nil
    var characterIndexGeneration: UInt64 = 0
    var isBootstrapping: Bool = false
    var pendingShelfSync: (bookUrl: String, index: Int, pagePos: Int, title: String, readAt: Date)? = nil
    var lastHandledSpokenTrackingKey: String = ""
    let speechHelper = PureReadSpeechHelper()
    let volumeKeyController = ReaderVolumeKeyController()
}

struct PureReadReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var chromeMotion: Animation { PRMotion.adaptive(PRMotion.standard, reduceMotion: reduceMotion) }

    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    var usesNavigationPush: Bool = false
    var initialCorpusAnchor: CorpusAnchor? = nil

    @StateObject private var prefs = PureReadReaderPreferences()
    @StateObject private var session = PureReadReaderSession()
    @State private var speechBrowseActivity = UUID()
    @State private var bottomChromeHeight: CGFloat = 248
    @AppStorage("pureread.aiAutomaticNotes") private var automaticNotes = true
    @AppStorage(PureReadChapterDensityEvaluator.settingDefaultsKey) private var lowDensityHintEnabled = false
    @State private var didSeedInitialAnchor = false
    @State private var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled

    private struct CompanionPresentation: Identifiable {
        let id = UUID()
        var opening: PureReadCompanionPanel.Opening = .chat
        var reference: PureReadAskTurn.Reference?
        var anchor: PureReadReadingAnchor?
        /// 是否显式指定 `anchor` 对应的当前章正文（如睡着恢复卡传 `audio.activeChapterBody` 或 `nil`），避免与排版文本错位。
        var usesExplicitAnchorChapterText: Bool = false
        var explicitAnchorChapterText: String? = nil
        /// 听书防剧透生效时在打开面板瞬间锁定的确认进度，面板开着期间不随自动翻页变动。
        var confirmedListeningAnchor: PureReadReadingAnchor?
        /// 听书防剧透同章时与确认锚点同坐标系的章正文；跨章或无法对齐时为 nil，避免带入当前章正文。
        var confirmedListeningChapterText: String?
    }

    @State private var companion: CompanionPresentation?
    private var usesCompanionSidebar: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    private var activeBook: PureReadBook { session.currentBookOverride ?? book }

    private var typographySpec: PureReadTypographySpec { prefs.typographySpec }

    private var contentEdgeInsets: UIEdgeInsets {
        UIEdgeInsets(top: prefs.marginTop, left: prefs.marginLeft, bottom: prefs.marginBottom, right: prefs.marginRight)
    }

    private var theme: PureReadTheme {
        PureReadTheme(rawValue: prefs.themeRaw) ?? .system
    }

    private var paperTexture: PureReadPaperTexture {
        PureReadPaperTexture(rawValue: prefs.paperTextureRaw) ?? .none
    }

    private static let footerTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private static var windowSafeAreaInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .safeAreaInsets ?? UIEdgeInsets(top: 54, left: 0, bottom: 20, right: 0)
    }

    private var batteryIconName: String {
        let level = PureReadBatteryMonitorCoordinator.shared.sampleBatteryStateAndLevel().level
        if level < 0 { return "battery.100" }
        switch level {
        case ..<0.2: return "battery.25"
        case ..<0.55: return "battery.50"
        case ..<0.85: return "battery.75"
        default: return "battery.100"
        }
    }

    private var pageMode: PureReadPageMode {
        let preferred = PureReadPageMode(rawValue: prefs.pageModeRaw) ?? .cover
        if reduceMotion && preferred.isPaginated {
            return .none
        }
        if preferred == .curl3D && (isLowPowerMode || !MetalPageCurlPipeline.isAvailable) {
            return .slide
        }
        return preferred
    }

    private var currentChapter: PureReadChapter? {
        guard session.chapters.indices.contains(session.currentIndex) else { return nil }
        return session.chapters[session.currentIndex]
    }

    private func applyTitleReplaceRules(_ title: String) -> String {
        guard prefs.enableReplaceRules, !title.isEmpty else { return title }
        var result = title
        for rule in container.replaceRules where rule.isEnabled && rule.scopeTitle {
            guard rule.matchesScope(bookName: activeBook.name, sourceUrl: activeBook.origin) else { continue }
            result = rule.apply(to: result)
        }
        let cleaned = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? title : cleaned
    }

    private var displayedCurrentChapterTitle: String? {
        currentChapter.map { applyTitleReplaceRules($0.title) }
    }

    private var currentParagraphs: [String] {
        session.chapterBody
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var isAbnormalShortChapter: Bool {
        guard !session.isLoading, session.errorMessage == nil else { return false }
        let trimmed = session.chapterBody.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count < 60 || trimmed == "（本章暂无正文内容）"
    }

    private var rememberedHighlightColor: HighlightColor {
        HighlightColor(rawValue: prefs.lastHighlightColorRaw) ?? .amber
    }

    private var rememberedHighlightStyle: HighlightStyle {
        HighlightStyle(rawValue: prefs.lastHighlightStyleRaw) ?? .marker
    }

    private var isCurrentChapterBookmarked: Bool {
        session.tocBookmarks.contains {
            $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == session.currentIndex
        }
    }

    private var currentChapterHighlights: [ReadingHighlight] {
        var list = session.tocHighlights.filter { $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == session.currentIndex }
        if let pulseQuote = session.pulseHighlightQuote,
           !pulseQuote.isEmpty,
           session.pulseHighlightChapterIndex == session.currentIndex {
            let transient = ReadingHighlight(
                id: "pureread.pulse.\(session.pulseHighlightPhase)",
                bookUrl: activeBook.bookUrl,
                bookName: activeBook.name,
                bookAuthor: activeBook.author,
                chapterIndex: session.currentIndex,
                chapterTitle: currentChapter?.title ?? "",
                startOffset: session.pulseHighlightRange?.location ?? 0,
                length: session.pulseHighlightRange?.length ?? (pulseQuote as NSString).length,
                quote: pulseQuote,
                color: session.pulseHighlightPhase == 1 ? .amber : .sky,
                style: .marker
            )
            list.append(transient)
        }
        return list
    }

    private var isDarkReadingCanvas: Bool {
        theme == .slate || theme == .oled || (theme == .system && colorScheme == .dark)
    }

    private var zhConvertMode: PureReadChineseConvertMode {
        PureReadChineseConvertMode(rawValue: prefs.zhConvertModeRaw) ?? .original
    }

    private var hasAudioOverlayForThisBook: Bool {
        let audio = container.audioController
        let active = audio.isPlaying || audio.isSynthesizing || !audio.segments.isEmpty
        guard active else { return false }
        return audio.activeBook?.bookUrl == activeBook.bookUrl || audio.currentBookTitle == activeBook.name
    }

    /// 朗读进行中（正在播报/合成或当前书籍处于朗读浮窗态）时自动禁用音量键翻页，让物理音量键仅调节音量。
    private var isReadAloudVolumeKeySuspended: Bool {
        let audio = container.audioController
        return audio.isPlaying || audio.isSynthesizing || hasAudioOverlayForThisBook
    }

    private var isViewingSpokenChapter: Bool {
        guard hasAudioOverlayForThisBook else { return false }
        let audio = container.audioController
        if let spokenIdx = audio.currentChapterIndex {
            return spokenIdx == session.currentIndex
        }
        guard let cur = currentChapter?.title.trimmingCharacters(in: .whitespacesAndNewlines),
              !cur.isEmpty,
              !audio.currentChapterTitle.isEmpty else {
            return true
        }
        return cur == audio.currentChapterTitle
    }

    private func activeSpokenAnchor(
        using listeningMarks: [Int: PureReadListeningParagraph]
    ) -> PureReadSpokenAnchor? {
        let audio = container.audioController
        guard isViewingSpokenChapter, let raw = audio.currentSpokenAnchor else { return nil }
        if let summary = listeningMarks.values.first(where: {
            $0.segment == audio.currentSegmentIndex && !$0.expanded
        })?.brief {
            let text = zhConvertMode.convert(summary)
            return PureReadSpokenAnchor(sentenceText: text, segmentText: text, progressHint: raw.progressHint)
        }
        if zhConvertMode == .original {
            return raw
        }
        return PureReadSpokenAnchor(
            sentenceText: zhConvertMode.convert(raw.sentenceText),
            segmentText: zhConvertMode.convert(raw.segmentText),
            sentenceUTF16OffsetInSegment: raw.sentenceUTF16OffsetInSegment,
            progressHint: raw.progressHint
        )
    }

    private var activeSpokenAnchorForCurrentChapter: PureReadSpokenAnchor? {
        activeSpokenAnchor(using: session.listeningParagraphs)
    }

    private var activeSpokenSentenceForCurrentChapter: String? {
        guard let anchor = activeSpokenAnchorForCurrentChapter else { return nil }
        return anchor.sentenceText.isEmpty ? nil : anchor.sentenceText
    }

    private func spokenPageIndex(
        in layoutText: String,
        pages: [PureReadPageSlice],
        listeningMarks: [Int: PureReadListeningParagraph]
    ) -> Int? {
        guard isViewingSpokenChapter, !pages.isEmpty else { return nil }
        guard let anchor = activeSpokenAnchor(using: listeningMarks) else { return nil }
        if !layoutText.isEmpty,
           let match = PureReadPaginator.findSpokenRange(in: layoutText as NSString, anchor: anchor) {
            let rangeStart = match.sentenceRange.location
            let rangeMid = match.sentenceRange.location + match.sentenceRange.length / 2
            if let byStart = pages.firstIndex(where: { NSLocationInRange(rangeStart, $0.range) }) {
                return byStart
            }
            if let byMid = pages.firstIndex(where: { NSLocationInRange(rangeMid, $0.range) }) {
                return byMid
            }
        }
        let seg = anchor.sentenceText
        if let direct = pages.firstIndex(where: { $0.text.contains(seg) }) {
            return direct
        }
        let probe = String(seg.prefix(min(14, seg.count)))
        guard probe.count >= 3 else { return nil }
        return pages.firstIndex(where: { $0.text.contains(probe) })
    }

    private var spokenPageIndex: Int? {
        spokenPageIndex(
            in: session.chapterLayoutText,
            pages: session.pages,
            listeningMarks: session.listeningParagraphs
        )
    }

    private var isViewingDifferentSpeechPosition: Bool {
        guard hasAudioOverlayForThisBook else { return false }
        if !isViewingSpokenChapter { return true }
        if pageMode.isPaginated, let targetPage = spokenPageIndex {
            return targetPage != session.currentPageIndex
        }
        // 切章排版或朗读句尚未定位时，不能把临时的第 1 页当作已跟上。
        return !session.speechFollowsUserPage
    }

    private func noteSpeechBrowseActivity() {
        if !session.speechFollowsUserPage && hasAudioOverlayForThisBook {
            speechBrowseActivity = UUID()
        }
    }

    private func returnToSpokenPosition() {
        guard isViewingDifferentSpeechPosition else { return }
        let audio = container.audioController
        session.speechFollowsUserPage = true
        if isViewingSpokenChapter {
            handleSpokenSentenceAdvanced(force: true)
        } else if let index = audio.currentChapterIndex ?? session.chapters.firstIndex(where: { $0.title == audio.currentChapterTitle }) {
            session.pendingJumpToSpokenSegment = true
            Task { await goChapter(index) }
        }
    }

    private var audioCapsuleSurfaceColor: Color {
        if isDarkReadingCanvas {
            return Color(red: 0.086, green: 0.086, blue: 0.086)
        }
        return theme.backgroundColor
    }

    private static let ttsImageTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:[^\]]+\]\]"#)

    private static func stripImageTokensForTTS(_ text: String) -> String {
        guard text.contains("[[IMG:"), let regex = ttsImageTokenRegex else { return text }
        let ns = text as NSString
        let stripped = regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: ""
        )
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentChapterInlineHighlights: [PureReadInlineHighlight] {
        currentChapterHighlights.map { hl in
            let rgb = hl.color.rgb(isDark: isDarkReadingCanvas)
            let tint = UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1.0)
            let styleRaw: Int = switch hl.style {
            case .marker: 0
            case .underline: 1
            case .wavy: 2
            }
            return PureReadInlineHighlight(
                quote: hl.quote,
                startOffset: hl.startOffset,
                length: hl.length,
                prefix: hl.prefix,
                suffix: hl.suffix,
                styleRaw: styleRaw,
                tint: tint
            )
        }
    }

    private var currentPageFirstReadableSnippet: String? {
        guard session.pages.indices.contains(session.currentPageIndex) else { return nil }
        let page = session.pages[session.currentPageIndex]
        if let first = session.listeningParagraphs[page.firstParagraphIndex] {
            let spokenParagraphs = PureReadSpeechPlanner.paragraphs(in: Self.stripImageTokensForTTS(session.chapterBody))
            if spokenParagraphs.indices.contains(first.sourceParagraph) {
                return String(spokenParagraphs[first.sourceParagraph].prefix(36))
            }
        }
        let raw = PureReadListeningParagraph.strippingMarkers(page.text)
        let title = (displayedCurrentChapterTitle ?? currentChapter?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let candidates = lines.filter { line in
            if session.currentPageIndex == 0 && !title.isEmpty && line == title { return false }
            if line.hasPrefix("🖼 点击查看插图") || line.hasPrefix("[[IMG:") { return false }
            return true
        }
        if let substantial = candidates.first(where: { $0.count >= 8 }) {
            return String(substantial.prefix(36))
        }
        if let short = candidates.first(where: { $0.count >= 2 }) {
            return String(short.prefix(36))
        }
        return candidates.first.map { String($0.prefix(36)) }
    }

    private var preferredReaderColorScheme: ColorScheme? {
        switch theme {
        case .system: return nil
        case .slate, .oled: return .dark
        case .paper, .cream, .sage, .eink: return .light
        }
    }

    private var currentLayoutCacheSignature: String {
        let titleRuleSig = prefs.enableReplaceRules
            ? container.replaceRules
                .filter { $0.isEnabled && $0.scopeTitle && $0.matchesScope(bookName: activeBook.name, sourceUrl: activeBook.origin) }
                .map { "\($0.id):\($0.pattern.hashValue):\($0.replacement.hashValue)" }
                .joined(separator: ",")
            : "off"
        return "\(typographySpec.signature)|\(Int(session.viewportSize.width))x\(Int(session.viewportSize.height))|\(Int(prefs.marginLeft))-\(Int(prefs.marginRight))-\(Int(prefs.marginTop))-\(Int(prefs.marginBottom))|\(prefs.paragraphIndent)|\(prefs.zhConvertModeRaw)|\(titleRuleSig)"
    }

    private var isExtraDimActive: Bool {
        !prefs.useSystemBrightness && prefs.extraDimOpacity > 0.005
    }

    /// 连续统一亮度滑杆绑定（-0.40 ... 1.0）：>=0.05 调节硬件亮度；<0.05 锁定硬件最低亮度并线性叠加超暗微光（上限 0.72）。
    private var unifiedBrightnessBinding: Binding<Double> {
        Binding(
            get: {
                if prefs.useSystemBrightness {
                    return max(0.05, Double(UIScreen.main.brightness))
                }
                if prefs.extraDimOpacity > 0.001 {
                    let ratio = min(1.0, max(0.0, prefs.extraDimOpacity / 0.72))
                    return 0.05 - ratio * 0.45
                }
                return max(0.05, min(1.0, prefs.manualBrightness))
            },
            set: { val in
                let wasInExtraDim = !prefs.useSystemBrightness && prefs.extraDimOpacity > 0.001
                if val >= 0.05 {
                    if prefs.useSystemBrightness { prefs.useSystemBrightness = false }
                    prefs.manualBrightness = min(1.0, val)
                    prefs.preExtraDimBrightness = max(0.35, min(1.0, val))
                    prefs.extraDimOpacity = 0
                    prefs.extraDimUpdatedAt = 0
                } else {
                    if !wasInExtraDim {
                        let baseline = prefs.useSystemBrightness ? Double(UIScreen.main.brightness) : prefs.manualBrightness
                        prefs.preExtraDimBrightness = max(0.35, min(1.0, baseline))
                    }
                    if prefs.useSystemBrightness { prefs.useSystemBrightness = false }
                    prefs.manualBrightness = 0.05
                    let t = min(1.0, max(0.0, (0.05 - val) / 0.45))
                    prefs.extraDimOpacity = min(0.72, t * 0.72)
                    prefs.extraDimUpdatedAt = Date().timeIntervalSince1970
                }
            }
        )
    }

    /// 连续亮度滑杆（在 0.05 硬件最低亮度边界渲染轻量刻度线，提示用户进入软件超暗微光区）。
    private var unifiedBrightnessSlider: some View {
        Slider(value: unifiedBrightnessBinding, in: -0.40...1.0) { editing in
            session.activePreviewSlider = editing ? .brightness : nil
        }
        .tint(ReadingTheme.accent)
        .background(
            GeometryReader { geo in
                let inset: CGFloat = 14
                let trackW = max(1, geo.size.width - inset * 2)
                let boundaryX = inset + trackW * (0.45 / 1.40)
                Capsule()
                    .fill(isExtraDimActive ? ReadingTheme.accent.opacity(0.65) : ReadingTheme.tertiaryInk.opacity(0.55))
                    .frame(width: 2, height: 12)
                    .position(x: boundaryX, y: geo.size.height * 0.5)
            }
            .allowsHitTesting(false)
        )
    }

    private func resetStaleExtraDimIfNeeded() {
        let now = Date().timeIntervalSince1970
        if prefs.extraDimOpacity > 0 && (prefs.extraDimUpdatedAt <= 0 || now - prefs.extraDimUpdatedAt > 12 * 3600) {
            prefs.extraDimOpacity = 0
            prefs.extraDimUpdatedAt = 0
            prefs.manualBrightness = max(0.35, min(1.0, prefs.preExtraDimBrightness))
            prefs.useSystemBrightness = true
            applyBrightnessIfNeeded()
        } else if prefs.extraDimOpacity > 0.72 {
            prefs.extraDimOpacity = 0.72
        }
    }

    private var activeSliderBadgeText: String? {
        guard let slider = session.activePreviewSlider else { return nil }
        switch slider {
        case .brightness:
            if isExtraDimActive {
                return "超暗 -\(Int(round(min(0.72, prefs.extraDimOpacity) * 100)))%"
            }
            return "亮度 \(Int((prefs.useSystemBrightness ? Double(UIScreen.main.brightness) : prefs.manualBrightness) * 100))%"
        case .lineSpacing: return "行间距 \(Int(prefs.lineSpacing)) pt"
        case .paragraphSpacing: return "段间距 \(Int(prefs.paragraphSpacing)) pt"
        case .letterSpacing: return String(format: "字间距 %.1f pt", prefs.letterSpacing)
        case .titleFontDelta: return "标题字号 \(prefs.titleFontDelta >= 0 ? "+" : "")\(Int(prefs.titleFontDelta)) pt"
        case .titleTopSpacing: return "标题上间距 \(Int(prefs.titleTopSpacing)) pt"
        case .titleBottomSpacing: return "标题下间距 \(Int(prefs.titleBottomSpacing)) pt"
        case .horizontalPadding: return "左右边距 \(Int(prefs.horizontalPadding)) pt"
        case .marginLeft: return "左边距 \(Int(prefs.marginLeft)) pt"
        case .marginRight: return "右边距 \(Int(prefs.marginRight)) pt"
        case .marginTop: return "上边距 \(Int(prefs.marginTop)) pt"
        case .marginBottom: return "下边距 \(Int(prefs.marginBottom)) pt"
        case .eyeCareWarmth: return "暖光浓度 \(Int(prefs.eyeCareWarmth * 100))%"
        }
    }

    private var currentVisibleEndUTF16Offset: Int? {
        guard session.pages.indices.contains(session.currentPageIndex) else {
            return nil
        }
        return NSMaxRange(session.pages[session.currentPageIndex].range)
    }

    private var isAnyReaderOverlayPresented: Bool {
        session.showChrome || isReaderOverlayCoveringChrome
    }

    private var isReaderOverlayCoveringChrome: Bool {
        session.showTOCDrawer || session.showSettingsSheet || session.showDownloadSheet || session.showSearchSheet
            || session.showChangeSourceSheet || session.showAudioSheet || companion != nil
            || session.showEditContentSheet || session.showHighlightSheet || session.showReplaceRuleSheet || session.typoFixOriginal != nil
            || session.showQuickRateSheet || session.showQuickTimerSheet || session.showQuickAmbientSheet
            || session.showQuickSpeechLevels || session.showQuickTTSSettingsSheet || session.showTapZoneEditor
            || session.showBookCoverPage || session.showBookEndPage || session.showKnowledgeHub
            || session.dictionaryTerm != nil || session.quoteCardText != nil
            || session.characterCardRequest != nil || session.askWhoRequest != nil
            || session.activeFootnote != nil || session.showLightbox
            || session.activeParaCommentRequest != nil
    }

    var body: some View {
        attachSecondarySheets(
            to: attachPrimarySheets(
                to: attachNavigationAndAudioObservers(
                    to: attachLayoutAndTypographyObservers(
                        to: attachSystemAndBrightnessObservers(
                            to: attachBasePresentationModifiers(
                                to: readerWithCompanion
                            )
                        )
                    )
                )
            )
        )
    }

    private func attachBasePresentationModifiers(to base: AnyView) -> AnyView {
        AnyView(
            base
                .offset(x: session.exitSlideOffset)
                .overlay(alignment: .top) { sleepRecoveryOverlay }
                .background(keyboardShortcutBindings)
                .navigationBarBackButtonHidden(true)
                .readingHideNavBar()
                .readingHideTabBar()
                .preferredColorScheme(preferredReaderColorScheme)
                .statusBar(hidden: prefs.hideStatusBar)
                .onAppear {
                    container.isReaderPresented = true
                    prefs.syncExternalDefaults()
                    PRHaptics.prepare()
                    resetStaleExtraDimIfNeeded()
                    PureReadEdgeBackSettings.suppressGlobalEdgeBack = isAnyReaderOverlayPresented || session.activeSelectedText != nil
                    PureReadCrashReporter.shared.setBreadcrumb(
                        "reader.open 《\(activeBook.name)》 kind=\(activeBook.kind.rawValue) ch=\(activeBook.currentChapterIndex) mode=\(prefs.pageModeRaw)"
                    )
                    PureReadDiagnostics.shared.record(
                        .info,
                        category: "reader",
                        message: "打开阅读器：《\(activeBook.name)》（\(activeBook.isLocal ? activeBook.kind.rawValue : activeBook.originName)，第 \(activeBook.currentChapterIndex + 1) 章，翻页：\(prefs.pageModeRaw)）"
                    )
                }
                .task {
                    guard !Task.isCancelled else { return }
                    session.sessionTotalVisualSeconds = 0
                    session.sessionWordsRead = 0
                    session.sessionStartedAt = (!container.audioController.isPlaying && UIApplication.shared.applicationState != .background)
                        ? Date()
                        : nil
                    session.savedSystemBrightness = UIScreen.main.brightness
                    resetStaleExtraDimIfNeeded()
                    applyBrightnessIfNeeded()
                    syncReaderIdleTimerLease()
                    session.volumeKeyController.onTurnPage = { delta in
                        turnPage(delta: delta)
                    }
                    syncVolumeKeyState()
                    if !didSeedInitialAnchor {
                        didSeedInitialAnchor = true
                        session.pendingInitialAnchor = initialCorpusAnchor
                    }
                    await bootstrap()
                    if !container.audioController.isPlaying {
                        session.sleepRecoveryRecord = container.audioController.pendingSleepRecovery(for: activeBook)
                    }
                }
        )
    }

    private var screenLockDuration: PureReadScreenLockDuration {
        PureReadScreenLockDuration(rawValue: prefs.screenLockDurationRaw) ?? .system
    }

    private func syncReaderIdleTimerLease() {
        let mode = screenLockDuration
        let shouldHold = mode.holdsIdleLease && !isAnyReaderOverlayPresented && session.errorMessage == nil
        PureReadIdleTimerCoordinator.shared.setLease("reader", active: shouldHold, timeoutSeconds: mode.timeoutSeconds)
    }

    private func attachSystemAndBrightnessObservers(to base: AnyView) -> AnyView {
        AnyView(
            base
                .onChange(of: prefs.keepScreenOn) { _ in
                    syncReaderIdleTimerLease()
                }
                .onChange(of: prefs.screenLockDurationRaw) { _ in
                    syncReaderIdleTimerLease()
                }
                .onChange(of: session.errorMessage) { _ in
                    syncReaderIdleTimerLease()
                }
                .onChange(of: prefs.volumeKeyEnabled) { _ in syncVolumeKeyState() }
                .onChange(of: prefs.volumeKeyInvert) { _ in syncVolumeKeyState() }
                .onChange(of: isReadAloudVolumeKeySuspended) { _ in syncVolumeKeyState() }
                .onChange(of: isAnyReaderOverlayPresented) { presented in
                    syncVolumeKeyState()
                    syncReaderIdleTimerLease()
                    PureReadEdgeBackSettings.suppressGlobalEdgeBack = presented || session.activeSelectedText != nil
                }
                .onChange(of: session.activeSelectedText) { picked in
                    PureReadEdgeBackSettings.suppressGlobalEdgeBack = isAnyReaderOverlayPresented || picked != nil
                    if picked == nil { refreshListeningParagraphs() }
                }
                .onChange(of: prefs.useSystemBrightness) { enabled in
                    if enabled {
                        if prefs.extraDimOpacity > 0 || prefs.manualBrightness <= 0.06 {
                            prefs.manualBrightness = max(0.35, min(1.0, prefs.preExtraDimBrightness))
                        }
                        prefs.extraDimOpacity = 0
                        prefs.extraDimUpdatedAt = 0
                    }
                    applyBrightnessIfNeeded()
                }
                .onChange(of: prefs.manualBrightness) { _ in applyBrightnessIfNeeded() }
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)) { _ in
                    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                    if isLowPowerMode != lowPower {
                        isLowPowerMode = lowPower
                    }
                    if lowPower && session.isDraggingCurl {
                        resetInteractivePageTurn()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    // 回到前台/亮屏不记为听书交互，避免睡着后醒来亮屏误确认进度。
                    let currentScreenBrightness = UIScreen.main.brightness
                    if prefs.useSystemBrightness || abs(currentScreenBrightness - CGFloat(prefs.manualBrightness)) > 0.02 {
                        session.savedSystemBrightness = currentScreenBrightness
                    }
                    resetStaleExtraDimIfNeeded()
                    if !prefs.useSystemBrightness {
                        applyBrightnessIfNeeded()
                    }
                    resumeVisualReadingTimer(fromForegroundTransition: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    resumeVisualReadingTimer(fromForegroundTransition: false)
                    handleSpokenSentenceAdvanced(force: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                    pauseAndFlushVisualReadingTimer()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    flushPendingPagePositionNow()
                    pauseAndFlushVisualReadingTimer()
                }
        )
    }

    private func scheduleDebouncedRepaginate() {
        session.prefetchedLayouts.removeAll()
        session.prefetchedLayoutSpecs.removeAll()
        session.repaginateDebounceTask?.cancel()
        session.repaginateDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            repaginate()
        }
    }

    private func attachLayoutAndTypographyObservers(to base: AnyView) -> AnyView {
        AnyView(
            base
                .onChange(of: typographySpec) { _ in
                    scheduleDebouncedRepaginate()
                }
                .onChange(of: prefs.marginLeft) { _ in
                    scheduleDebouncedRepaginate()
                }
                .onChange(of: prefs.marginRight) { _ in
                    scheduleDebouncedRepaginate()
                }
                .onChange(of: prefs.marginTop) { _ in
                    scheduleDebouncedRepaginate()
                }
                .onChange(of: prefs.marginBottom) { _ in
                    scheduleDebouncedRepaginate()
                }
                .onChange(of: prefs.paragraphIndent) { _ in
                    scheduleDebouncedRepaginate()
                }
                .onChange(of: prefs.zhConvertModeRaw) { _ in
                    scheduleDebouncedRepaginate()
                }
                .onChange(of: prefs.iPadTwoColumnSpread) { _ in
                    Self.recentChapterLayouts.removeAllObjects()
                    scheduleDebouncedRepaginate()
                }
                .onReceive(NotificationCenter.default.publisher(for: PureReadInlineImageCache.didLoadImageNotification)) { _ in
                    Self.recentChapterLayouts.removeAllObjects()
                    scheduleDebouncedRepaginate()
                }
                .onReceive(NotificationCenter.default.publisher(for: PureReadFontManager.fontsDidChangeNotification)) { _ in
                    session.customFontsRevision &+= 1
                    Self.recentChapterLayouts.removeAllObjects()
                    scheduleDebouncedRepaginate()
                }
                .sheet(isPresented: $session.showCustomFontImporter) {
                    PureReadDocumentPicker(
                        contentTypes: PureReadDocumentPicker.fontTypes,
                        allowsMultipleSelection: false
                    ) { urls in
                        guard let url = urls.first else { return }
                        do {
                            let imported = try PureReadFontManager.shared.importFontFile(from: url)
                            prefs.readerFontName = imported.postScriptName
                            Toast.show("已导入并应用字体「\(imported.displayName)」")
                        } catch {
                            Toast.show("导入字体失败：\(error.localizedDescription)", kind: .warning)
                        }
                    }
                }
        )
    }

    private func attachNavigationAndAudioObservers(to base: AnyView) -> AnyView {
        let audio = container.audioController
        return AnyView(
            base
                .onChange(of: prefs.enableReplaceRules) { _ in
                    let preservedPage = session.currentPageIndex
                    session.prefetchTask?.cancel()
                    session.prefetchedBodies.removeAll()
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    session.pendingInitialPageIndex = preservedPage
                    Task { await loadChapter(at: session.currentIndex, countReadingWords: false) }
                }
                .onChange(of: container.replaceRules) { _ in
                    guard prefs.enableReplaceRules, !session.isLoading, !session.chapterBody.isEmpty, prefs.titleMode != 2 else { return }
                    let expected = zhConvertMode.convert(displayedCurrentChapterTitle ?? "")
                    let expectedOpt: String? = expected.isEmpty ? nil : expected
                    if session.chapterLayoutTitle != expectedOpt {
                        scheduleDebouncedRepaginate()
                    }
                }
                .onChange(of: pageMode) { newMode in
                    flushPendingPageDragCommitIfNeeded()
                    resetInteractivePageTurn()
                    session.scrollBoundaryPullHint = nil
                    session.isScrollAtBottomOrShort = false
                    if newMode == .scroll {
                        if session.pages.indices.contains(session.currentPageIndex) {
                            session.autoReadScrollY = session.pages[session.currentPageIndex].originY
                        }
                        session.scrollToOriginToken = UUID()
                    } else if newMode.isPaginated {
                        syncPageIndexFromScrollOffset(session.autoReadScrollY)
                    }
                }
                .onChange(of: prefs.focusDimmingEnabled) { enabled in
                    if enabled, session.pages.indices.contains(session.currentPageIndex) {
                        session.focusedParagraphIndex = session.pages[session.currentPageIndex].firstParagraphIndex
                        if pageMode == .scroll {
                            session.focusScrollToken = UUID()
                        }
                    }
                }
                .onReceive(session.companionConversation.askStreamer.$isRunning.removeDuplicates()) { isRunning in
                    if session.companionAnswerRunning != isRunning {
                        session.companionAnswerRunning = isRunning
                    }
                }
                .onChange(of: companionBookKey) { _ in
                    companion = nil
                    session.companionConversation.finishPendingAsk()
                    session.companionConversation = PureReadCompanionConversation()
                }
                .onChange(of: session.currentIndex) { _ in
                    noteSpeechBrowseActivity()
                    clearSelection()
                    if usesCompanionSidebar, companion?.opening != .recap { companion?.anchor = nil }
                    session.scrollBoundaryPullHint = nil
                    session.activeFootnote = nil
                    session.activeParaCommentRequest = nil
                    session.chapterParaCommentSummary = nil
                    session.paraCommentLoadTask?.cancel()
                    session.paraCommentLoadTask = nil
                    session.lastHandledSpokenTrackingKey = ""
                    if !session.isBootstrapping {
                        Task { await reloadKnownCharacters() }
                        scheduleCompanionPreprocess()
                        scheduleLowDensityLookahead(force: true)
                    }
                    evaluateBookCompletionNudge()
                }
                .onChange(of: automaticNotes) { enabled in
                    session.companionGenreTask?.cancel()
                    session.companionGenreTask = nil
                    if enabled { ensureCompanionGenre() }
                    scheduleCompanionPreprocess()
                }
                .onChange(of: lowDensityHintEnabled) { enabled in
                    if !enabled {
                        session.lowDensityLookaheadTask?.cancel()
                        session.lowDensityLookaheadTask = nil
                        session.upcomingLowDensityRun = nil
                        session.lastLowDensityChapterKey = nil
                    } else {
                        scheduleLowDensityLookahead(force: true)
                    }
                }
                .onChange(of: prefs.aiEntityLinksEnabled) { _ in
                    recomputeChapterEntityMarks()
                }
                .onChange(of: session.readIndices) { _ in
                    if !session.isBootstrapping {
                        rebuildCharacterIndex()
                    }
                }
                .onChange(of: session.currentPageIndex) { newPage in
                    // 进度条、书签等入口也能直接改变页码，不一定经过翻页手势。
                    if pageMode.isPaginated, session.speechFollowsUserPage, let spoken = spokenPageIndex, newPage != spoken {
                        session.speechFollowsUserPage = false
                    }
                    noteSpeechBrowseActivity()
                    if session.pageSettleAnimator.isRunning { resetInteractivePageTurn() }
                    session.previewLayout.liveSnapshot = nil
                    clearSelection()
                    if pageMode.isPaginated, session.pages.indices.contains(newPage) {
                        if !session.isAutoReading {
                            session.autoReadScrollY = session.pages[newPage].originY
                        }
                        session.focusedParagraphIndex = session.pages[newPage].firstParagraphIndex
                        // 窗口变化后允许同一位置落在新页；主动翻页后提问跟随新页。
                        if let position = session.companionPageAnchor,
                           position.chapter != session.currentIndex || !NSLocationInRange(position.offset, session.pages[newPage].range) {
                            session.companionPageAnchor = (session.currentIndex, session.pages[newPage].range.location)
                            if companion?.opening != .recap { companion?.anchor = nil }
                        }
                    }
                    if let title = currentChapter?.title {
                        persistPagePositionOnly(index: session.currentIndex, pageIndex: newPage, title: title)
                    }
                    evaluateBookCompletionNudge()
                }
                .onChange(of: session.isScrollAtBottomOrShort) { _ in
                    evaluateBookCompletionNudge()
                }
                .onChange(of: session.showTOCDrawer) { opened in
                    if opened {
                        Task {
                            await refreshOfflineAndReadState()
                            await reloadTOCHighlights()
                        }
                    }
                }
                .onReceive(audio.$speechCuts.combineLatest(audio.$speechBriefs, audio.$replayingParagraph, audio.$isLoadingSpeechMarks).dropFirst()) { _ in
                    // @Published 在写入前通知，等同一轮标注、档位和片段全部更新完再排版。
                    // 标注边收边用只影响朗读；正文等收完（或失败）后排一次，避免反复跳动。
                    Task { @MainActor in
                        guard !audio.isLoadingSpeechMarks else { return }
                        refreshListeningParagraphs()
                    }
                }
                .onReceive(audio.bookSpeechSettingsDidChange) { changedBookKey in
                    guard changedBookKey == companionBookKey else { return }
                    Task { @MainActor in
                        session.expandedDigestParagraphs.removeAll()
                        refreshListeningParagraphs()
                        loadReadingSpeechMarksIfNeeded()
                    }
                }
                .onReceive(audio.$segments.map(\.isEmpty).removeDuplicates().dropFirst()) { _ in
                    Task { @MainActor in
                        refreshListeningParagraphs()
                        loadReadingSpeechMarksIfNeeded()
                    }
                }
                .onReceive(audio.$isPlaying.removeDuplicates().dropFirst()) { isPlaying in
                    if isPlaying {
                        pauseAndFlushVisualReadingTimer(forceFlushWhileListening: true)
                    } else {
                        resumeVisualReadingTimer(fromForegroundTransition: false)
                    }
                }
                .onReceive(audio.spokenPositionDidChange) { _ in
                    handleSpokenSentenceAdvanced()
                }
                .onDisappear { handleReaderDisappear() }
        )
    }

    private func handleSpokenSentenceAdvanced(force: Bool = false) {
        guard UIApplication.shared.applicationState != .background,
              hasAudioOverlayForThisBook,
              isViewingSpokenChapter else { return }
        let audio = container.audioController
        let trackingKey = "\(audio.currentChapterIndex ?? -1):\(audio.currentSegmentIndex):\(audio.currentSentenceIndex):\(audio.currentSentenceText.count)"
        guard force || session.lastHandledSpokenTrackingKey != trackingKey else { return }
        session.lastHandledSpokenTrackingKey = trackingKey
        session.spokenHighlightRevision &+= 1
        if force {
            session.spokenScrollToken = UUID()
        }
        guard session.speechFollowsUserPage else { return }
        if pageMode.isPaginated,
           let targetPage = spokenPageIndex,
           targetPage != session.currentPageIndex,
           session.pages.indices.contains(targetPage) {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                session.currentPageIndex = targetPage
                session.pageDragOffset = 0
            }
        }
    }

    private func animatedExitReader() {
        guard !session.isExitingReader else { return }
        if usesNavigationPush || reduceMotion {
            dismiss()
            return
        }
        session.isExitingReader = true
        let screenW = UIScreen.main.bounds.width
        withAnimation(PRMotion.fade) {
            session.exitSlideOffset = screenW
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                dismiss()
            }
        }
    }

    private var keyboardShortcutBindings: AnyView {
        AnyView(
            Group {
                Button("") {
                    guard !isAnyReaderOverlayPresented, session.activeSelectedText == nil else { return }
                    turnPage(delta: 1)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])

                Button("") {
                    guard !isAnyReaderOverlayPresented, session.activeSelectedText == nil else { return }
                    turnPage(delta: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: [])

                Button("") {
                    guard !isAnyReaderOverlayPresented, session.activeSelectedText == nil else { return }
                    turnPage(delta: 1)
                }
                .keyboardShortcut(.space, modifiers: [])

                Button("") {
                    guard !isAnyReaderOverlayPresented, session.activeSelectedText == nil else { return }
                    turnPage(delta: -1)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])

                Button("") {
                    guard !isAnyReaderOverlayPresented, session.activeSelectedText == nil else { return }
                    turnPage(delta: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: [])

                Button("") {
                    if session.activeSelectedText != nil {
                        clearSelection()
                    } else if session.showTOCDrawer {
                        session.showTOCDrawer = false
                    } else if companion != nil {
                        companion = nil
                    } else if session.showChrome {
                        session.showChrome = false
                    } else {
                        animatedExitReader()
                    }
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
            .opacity(0.001)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
    }

    private func handleReaderDisappear() {
        container.isReaderPresented = false
        PureReadEdgeBackSettings.suppressGlobalEdgeBack = false
        session.volumeKeyController.onTurnPage = nil
        session.volumeKeyController.deactivate()
        session.previewLayout = PureReadPreviewLayout()
        resetInteractivePageTurn()
        session.prefetchTask?.cancel()
        session.prefetchTask = nil
        session.replaceValidationTask?.cancel()
        session.replaceValidationTask = nil
        session.undoReplaceDismissTask?.cancel()
        session.undoReplaceDismissTask = nil
        session.reentryDismissTask?.cancel()
        session.reentryDismissTask = nil
        session.speechStartTask?.cancel()
        session.speechStartTask = nil
        session.entityMarkTask?.cancel()
        session.entityMarkTask = nil
        session.characterIndexTask?.cancel()
        session.characterIndexTask = nil
        session.companionPreprocessTask?.cancel()
        session.companionPreprocessTask = nil
        session.readingSpeechLoadTask?.cancel()
        session.readingSpeechLoadTask = nil
        if !session.showAudioSheet && (companion == nil || usesCompanionSidebar) {
            session.companionConversation.finishPendingAsk()
        }
        session.companionAnalysisRunning = false
        session.companionRetryRunning = false
        session.companionGenreTask?.cancel()
        session.companionGenreTask = nil
        session.repaginateDebounceTask?.cancel()
        session.repaginateDebounceTask = nil
        session.persistPagePositionTask?.cancel()
        session.persistPagePositionTask = nil
        stopAutoRead()
        PureReadIdleTimerCoordinator.shared.setLease("reader", active: false)
        if !UnifiedSpeechAudioEngine.shared.isCoordinatedExternally && AmbientNoisePlayer.shared.isPlaying {
            AmbientNoisePlayer.shared.stop()
        }
        flushPendingPagePositionNow()
        pauseAndFlushVisualReadingTimer()
        let elapsed = session.sessionTotalVisualSeconds
        PureReadCrashReporter.shared.setBreadcrumb("bookshelf")
        PureReadDiagnostics.shared.record(
            .info,
            category: "reader",
            message: "离开阅读器：《\(activeBook.name)》（视觉阅读 \(elapsed)s，停在第 \(session.currentIndex + 1) 章）"
        )
        session.speechHelper.stop()
        session.volumeKeyController.update(enabled: false, suspended: true, invertDirection: prefs.volumeKeyInvert)
        if !prefs.useSystemBrightness, let original = session.savedSystemBrightness {
            UIScreen.main.brightness = original
        }
    }

    private func pauseAndFlushVisualReadingTimer(forceFlushWhileListening: Bool = false) {
        guard let startedAt = session.sessionStartedAt else { return }
        session.sessionStartedAt = nil
        if !forceFlushWhileListening && container.audioController.isPlaying {
            session.sessionWordsRead = 0
            return
        }
        let elapsed = Int(Date().timeIntervalSince(startedAt))
        let words = session.sessionWordsRead
        session.sessionWordsRead = 0
        guard elapsed > 0 else { return }
        session.sessionTotalVisualSeconds += elapsed
        let recordDurationEnabled = UserDefaults.standard.object(forKey: "pureread.recordReadingDuration") as? Bool ?? true
        guard recordDurationEnabled && elapsed >= 5 else { return }
        let readingSession = PureReadReadingSession(
            bookUrl: activeBook.bookUrl,
            bookTitle: activeBook.name,
            startedAt: startedAt,
            durationSeconds: elapsed,
            wordsRead: max(words, session.chapterBody.count)
        )
        let stats = container.statsStore
        Task { await stats.recordSession(readingSession) }
    }

    private func resumeVisualReadingTimer(fromForegroundTransition: Bool) {
        guard !container.audioController.isPlaying else {
            session.sessionStartedAt = nil
            return
        }
        if !fromForegroundTransition && UIApplication.shared.applicationState != .active {
            return
        }
        if session.sessionStartedAt == nil {
            session.sessionStartedAt = Date()
        }
    }

    private var effectivePageCanvasBackground: some View {
        ZStack {
            theme.backgroundColor
            if paperTexture != .none && !isDarkReadingCanvas && theme != .eink {
                paperTexture.tintColor.opacity(paperTexture.overlayOpacity)
            }
        }
    }

    private var readerWithCompanion: AnyView {
        let presented = usesCompanionSidebar && companion != nil
        return AnyView(
            readerMainStage
                .accessibilityHidden(presented)
                .overlay(alignment: .trailing) {
                    if usesCompanionSidebar {
                        GeometryReader { geo in
                            PRSideDrawer(
                                isPresented: Binding(get: { companion != nil }, set: { if !$0 { companion = nil } }),
                                width: min(372, geo.size.width * 0.9),
                                edge: .trailing,
                                hasSwipeActions: true
                            ) {
                                if let companion {
                                    companionPanel(companion, docked: true)
                                        .id(companion.id)
                                }
                            }
                        }
                        .allowsHitTesting(presented)
                    }
                }
        )
    }

    private var readerMainStage: AnyView {
        AnyView(
            ZStack {
                ZStack {
                    readerCoreCanvasLayer()
                        .accessibilityHidden(session.showTOCDrawer)
                    readerInlineBannersLayer()
                    readerChromeAndDrawersLayer()
                    readerTopmostOverlaysLayer()
                }
                .accessibilityHidden(session.characterCardRequest != nil || session.askWhoRequest != nil)

                if let request = session.characterCardRequest {
                    PureReadCharacterPopover(style: characterPaper, onClose: closeCharacterCard) {
                        PureReadCharacterCard(request: request, style: characterPaper, onAsk: openCharacterQuestion)
                    }
                    .id(request.id)
                } else if let request = session.askWhoRequest {
                    PureReadCharacterPopover(style: characterPaper, onClose: closeCharacterCard) {
                        PureReadAskWhoCard(request: request, style: characterPaper, onAsk: openCharacterQuestion)
                    }
                    .id(request.id)
                }
            }
        )
    }

    private func closeCharacterCard() {
        session.characterCardRequest = nil
        session.askWhoRequest = nil
    }

    private func openCharacterQuestion(name: String, anchor: PureReadReadingAnchor) {
        let cardRequest = session.characterCardRequest
        let reference: PureReadAskTurn.Reference = cardRequest?.term == nil ? .character(name) : .term(name)
        closeCharacterCard()
        if cardRequest?.onConfirmListeningProgress != nil {
            // 卡片处于听书防剧透状态时，“聊聊”沿用卡片锁定的确认锚点与同坐标系正文。
            companion = .init(
                reference: reference,
                confirmedListeningAnchor: anchor,
                confirmedListeningChapterText: cardRequest?.context.currentChapterText
            )
            return
        }
        companion = .init(reference: reference, anchor: anchor)
    }

    private func readerCoreCanvasLayer() -> AnyView {
        AnyView(
            ZStack {
                effectivePageCanvasBackground.ignoresSafeArea()

                VStack(spacing: 0) {
                    if prefs.showHeader {
                        readerHeaderBar
                    }

                    GeometryReader { geo in
                        ZStack {
                            Color.clear
                                .allowsHitTesting(false)
                                .onAppear {
                                    updateViewport(geo.size)
                                }
                                .onChange(of: geo.size) { newSize in
                                    updateViewport(newSize)
                                }
                                .onChange(of: session.chapterBody) { _ in
                                    if !session.isApplyingLayout && session.pages.isEmpty && !session.chapterBody.isEmpty && geo.size.width > 40 {
                                        updateViewport(geo.size)
                                    }
                                }
                            contentViewport(size: geo.size)
                        }
                    }

                    if prefs.showFooter {
                        readerFooterBar
                    }
                }
                .ignoresSafeArea(.keyboard)

                // 超暗微光层（严格限定仅覆于阅读画布之上，绝不覆盖菜单、设置面板、目录抽屉、气泡与弹窗）
                if !prefs.useSystemBrightness && prefs.extraDimOpacity > 0.001 {
                    Color.black
                        .opacity(min(0.72, max(0, prefs.extraDimOpacity)))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
        )
    }

    private func readerInlineBannersLayer() -> AnyView {
        AnyView(
            ZStack {
                readerReadingPillsLayer()
                readerSelectionAndAutoReadLayer()
            }
        )
    }

    private func readerReadingPillsLayer() -> AnyView {
        AnyView(
            ZStack {
                // 滚动模式边界阻尼切章轻提示胶囊
                if let pullHint = session.scrollBoundaryPullHint, pageMode == .scroll, !session.isAutoReading {
                    scrollBoundaryHintOverlay(hint: pullHint)
                }

                // 分页模式顶部下拉快捷添加/移除书签胶囊
                PureReadMotionObserver(motion: session.motion) { motion in
                    if motion.pullBookmarkOffset > 4, pageMode.isPaginated, !session.isAutoReading {
                        pullDownBookmarkOverlay(offset: motion.pullBookmarkOffset)
                    }
                }

                // 滚动模式触底/短章快捷切章悬浮胶囊（置于外层 ZStack 浮层，绝不挤压正文 UITextView 引起跳变）
                if pageMode == .scroll && !session.isAutoReading && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet && !session.isLoading
                    && session.isScrollAtBottomOrShort && session.scrollBoundaryPullHint == nil && session.activeSelectedText == nil,
                   let nextIdx = nextReadableChapterIndex(after: session.currentIndex) {
                    scrollChapterEndPill(nextIndex: nextIdx)
                }

                // 久别重逢（>14 天 30 秒无剧透回坑 / >7 天前情回顾）非阻塞轻提示胶囊 (§9.1)
                if let gapDays = session.reentryGapDays,
                   !session.showChrome, !session.showTOCDrawer, !session.showSettingsSheet, !session.isLoading {
                    reentryRecapBanner(days: gapDays)
                }

                // 读至全书末章末页的轻量完结解锁胶囊 (§9.1)
                if session.showBookCompletionNudge,
                   session.reentryGapDays == nil,
                   !session.showChrome, !session.showTOCDrawer, !session.showSettingsSheet, !session.isLoading {
                    bookCompletionNudgeBanner()
                }

                // 水章提示：读到章末附近时显示非打断提示（绝不自动跳章）
                if let run = activeReadingLowDensityRun {
                    VStack {
                        PureReadLowDensityHintCard(
                            run: run,
                            mode: .reading(onJump: run.hasTargetChapter ? {
                                dismissReadingLowDensityHint(run)
                                Task { await goChapter(run.targetChapter) }
                            } : nil),
                            onDismiss: {
                                dismissReadingLowDensityHint(run)
                            }
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, prefs.showHeader ? 42 : 14)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // 净化规则生效后 7 秒内一键撤销胶囊
                if let undoRule = session.lastAppliedReplaceRule, !session.showTOCDrawer, !session.showSettingsSheet {
                    undoReplaceRuleBanner(rule: undoRule)
                }
            }
        )
    }

    private func readerSelectionAndAutoReadLayer() -> AnyView {
        AnyView(
            ZStack {
                // 段落专注模式轻量化步进钮（44×44 命中区，自动避让朗读悬浮胶囊）
                if prefs.focusDimmingEnabled && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet && !session.isAutoReading && session.activeSelectedText == nil && (pageMode == .scroll ? !session.chapterLayoutText.isEmpty : session.pages.indices.contains(session.currentPageIndex)) {
                    focusStepOverlay
                }

                // 隐藏页眉时依然遵守“顶部返回章首按钮”独立开关
                if prefs.returnToChapterStart && !prefs.showHeader && !session.showChrome && !session.showTOCDrawer && !session.isLoading {
                    returnToChapterStartOverlay
                }

                // 锚定在选区正上方/下方的完整跟手浮窗菜单（5 色圆点 + 3 样式 + 操作网格）
                if let picked = session.activeSelectedText, !picked.isEmpty, !session.showChrome, !session.showTOCDrawer {
                    anchoredSelectionOverlay(picked: picked)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .animation(PRMotion.fade, value: session.activeSelectedText != nil)
                }

                // 听书时由朗读胶囊接管回位，避免「回到刚才」与播控重叠。
                if let rp = session.returnPoint, !session.showChrome, !session.showTOCDrawer, !session.isAutoReading, !hasAudioOverlayForThisBook {
                    returnPointOverlay(rp)
                }

                // 自动阅读浮窗控制条（平滑滚动速度控制）
                if session.isAutoReading && !session.showTOCDrawer {
                    autoReadControlBar
                }
            }
        )
    }

    private var returnToChapterStartOverlay: AnyView {
        AnyView(
            VStack {
                HStack {
                    Spacer()
                    Button {
                        jumpToChapterStart()
                    } label: {
                        Label("章首", systemImage: "arrow.up.to.line")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.textColor.opacity(0.75))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(theme.backgroundColor.opacity(0.86), in: Capsule())
                            .overlay(Capsule().strokeBorder(theme.textColor.opacity(0.16), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, prefs.horizontalPadding)
                .padding(.top, 8)
                Spacer()
            }
        )
    }

    private func returnPointOverlay(_ rp: (chapterIndex: Int, title: String, pageIndex: Int, utf16Offset: Int?)) -> AnyView {
        AnyView(
            VStack {
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        let target = rp
                        session.returnPoint = nil
                        Task {
                            if target.chapterIndex != session.currentIndex || session.pages.isEmpty {
                                await loadChapter(at: target.chapterIndex)
                            }
                            guard session.currentIndex == target.chapterIndex else { return }
                            jumpToInChapterPosition(pageIndex: target.pageIndex, utf16Offset: target.utf16Offset)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.caption.weight(.semibold))
                            Text("回到刚才 · \(rp.title)")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(ReadingTheme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(ReadingTheme.accentFill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        session.returnPoint = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .frame(width: 26, height: 26)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, prefs.showFooter ? 42 : 20)
            }
        )
    }

    private var autoReadControlBar: AnyView {
        AnyView(
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    Button {
                        prefs.autoReadSpeed = max(15.0, prefs.autoReadSpeed - 5.0)
                    } label: {
                        Image(systemName: "tortoise")
                            .font(.subheadline)
                            .frame(width: 30, height: 30)
                    }
                    Button {
                        session.autoReadPaused.toggle()
                    } label: {
                        Image(systemName: session.autoReadPaused ? "play.fill" : "pause.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .background(ReadingTheme.accentFill, in: Circle())
                            .foregroundStyle(ReadingTheme.onAccent)
                    }
                    Button {
                        prefs.autoReadSpeed = min(140.0, prefs.autoReadSpeed + 5.0)
                    } label: {
                        Image(systemName: "hare")
                            .font(.subheadline)
                            .frame(width: 30, height: 30)
                    }
                    Text("速度 \(Int(prefs.autoReadSpeed))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Button("停止") {
                        stopAutoRead()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                }
                .foregroundStyle(ReadingTheme.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(ReadingTheme.separator, lineWidth: 0.6))
                .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
                .padding(.bottom, session.showChrome ? 186 : 44)
            }
        )
    }

    private func readerChromeAndDrawersLayer() -> AnyView {
        AnyView(
            ZStack {
                readerChromeAndPanelsSubLayer()
                readerEdgeAndAudioSubLayer()
            }
        )
    }

    private func readerChromeAndPanelsSubLayer() -> AnyView {
        AnyView(
            ZStack {
                chromeOverlay

                tocDrawerOverlay

                if session.showTapZoneEditor {
                    PureReadTapZoneOverlayView(config: $session.tapZoneConfig) {
                        session.tapZoneConfig.save()
                        session.showTapZoneEditor = false
                        Toast.show("点击区域设置已保存")
                    }
                }

                // 页内底部阅读设置面板（拖动任意排版/边距/亮度滑块时自动淡隐面板，100% 无遮挡实时预览真实书页）
                if session.showSettingsSheet {
                    settingsPanelOverlay
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(chromeMotion, value: session.showChrome)
            .animation(chromeMotion, value: session.showSettingsSheet)
        )
    }

    private func readerEdgeAndAudioSubLayer() -> AnyView {
        AnyView(
            ZStack {
                // 仅在独立模态呈现时挂载页内侧边阻尼返回（有菜单/抽屉/设置/选区时禁用，绝不吞噬边缘控件点击）
                if !usesNavigationPush {
                    PureReadDampedEdgeBackOverlay(
                        enabled: !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet && !session.showTapZoneEditor && session.activeSelectedText == nil,
                        allowRightEdge: true,
                        onTriggerBack: {
                            animatedExitReader()
                        }
                    )
                    .ignoresSafeArea()
                }

                let listening = hasAudioOverlayForThisBook
                let showOrb = session.showChrome && prefs.showAudioFloatingOrb && !isReaderOverlayCoveringChrome
                let showsAudioCapsule = listening || showOrb
                let capsuleVisible = !session.showTOCDrawer && !session.showSettingsSheet && !session.showAudioSheet && session.activeSelectedText == nil
                ZStack {
                    if showsAudioCapsule {
                        let isAway = isViewingDifferentSpeechPosition
                        let canReturn = !isAnyReaderOverlayPresented && !session.isDraggingPage
                            && session.previewLayout.liveView?.isDragging != true
                            && !session.isLoading && !session.isAutoReading && !session.pendingJumpToSpokenSegment
                        PureReadReaderFloatingAudioCapsule(
                            audio: container.audioController,
                            book: activeBook,
                            isListening: listening,
                            isViewingDifferentPosition: isAway,
                            surfaceColor: audioCapsuleSurfaceColor,
                            inkColor: theme.textColor,
                            bottomChromeHeight: session.showChrome ? bottomChromeHeight : nil,
                            footerClearance: prefs.showFooter ? 34 : 16,
                            isVisible: capsuleVisible,
                            idleReturnToken: canReturn ? speechBrowseActivity : nil,
                            onExpandFullScreen: { session.showAudioSheet = true },
                            onReturnToSpokenPosition: returnToSpokenPosition,
                            onSpeakFromCurrentPage: startListeningFromPage
                        )
                        .opacity(capsuleVisible ? 1 : 0)
                        .allowsHitTesting(capsuleVisible && showsAudioCapsule)
                        .transition(.opacity)
                        .onChange(of: isAway) { away in
                            if !away && !session.speechFollowsUserPage {
                                session.speechFollowsUserPage = true
                            }
                        }
                    }
                }
                .animation(chromeMotion, value: showsAudioCapsule)
                .animation(chromeMotion, value: capsuleVisible)
            }
        )
    }

    private func readerTopmostOverlaysLayer() -> AnyView {
        AnyView(
            ZStack {
                // EPUB 气泡脚注浮卡（点外部即刻关闭，非全屏模态）
                if let fn = session.activeFootnote {
                    footnoteBubbleOverlay(footnote: fn)
                }

                // EPUB 内联插图全屏捏合缩放灯箱
                if session.showLightbox, let image = session.lightboxImage {
                    PureReadImageLightboxOverlay(
                        image: image,
                        caption: session.lightboxCaption,
                        defaultSoftenInDark: isDarkReadingCanvas,
                        onClose: {
                            withAnimation(PRMotion.snappy) {
                                session.showLightbox = false
                                session.lightboxImage = nil
                            }
                        }
                    )
                }

                // 护眼暖光滤镜置于最顶层（非阻断触控），确保分页与滚动正文区域完整生效
                if prefs.eyeCareEnabled && theme != .eink {
                    Color(red: 1.0, green: 0.72, blue: 0.32)
                        .opacity(min(max(prefs.eyeCareWarmth, 0.04), 0.45))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
        )
    }

    private func attachPrimarySheets(to base: AnyView) -> AnyView {
        attachPrimarySheetsPartB(to: attachPrimarySheetsPartA(to: base))
    }

    private func attachPrimarySheetsPartA(to base: AnyView) -> AnyView {
        AnyView(
            base
                .sheet(isPresented: $session.showSearchSheet) { searchSheet }
                .sheet(isPresented: $session.showDownloadSheet) { downloadSheet }
                .fullScreenCover(isPresented: $session.showBookCoverPage) {
                    PureReadBookCoverPageView(
                        book: activeBook,
                        totalChapters: session.chapters.count,
                        currentChapterIndex: session.currentIndex,
                        themeBackground: theme.backgroundColor,
                        themeText: theme.textColor,
                        onStartReading: {
                            session.showBookCoverPage = false
                        },
                        onCloseReader: {
                            session.showBookCoverPage = false
                            dismiss()
                        }
                    )
                }
                .fullScreenCover(isPresented: $session.showBookEndPage, onDismiss: {
                    guard session.pendingOpenAICompletionAfterBookEndDismiss else { return }
                    session.pendingOpenAICompletionAfterBookEndDismiss = false
                    let current = companionContext()
                    // 完结页要手动翻过去，不再要求页面跟随朗读。
                    if confirmedListeningTarget(for: current.anchor, ignoresPageFollow: true) != nil {
                        openCompanion(opening: .recap, ignoresPageFollow: true)
                    } else {
                        companion = .init(opening: .completion)
                    }
                }) {
                    PureReadBookEndRitualView(
                        book: activeBook,
                        totalChapters: session.chapters.count,
                        highlightCount: session.tocHighlights.count,
                        bookmarkCount: session.tocBookmarks.count,
                        themeBackground: theme.backgroundColor,
                        themeText: theme.textColor,
                        onOpenAICompletion: activeBook.isPrivate ? nil : {
                            session.pendingOpenAICompletionAfterBookEndDismiss = true
                            session.showBookEndPage = false
                        },
                        onReturnToBookshelf: {
                            session.showBookEndPage = false
                            dismiss()
                        }
                    )
                    .environmentObject(container)
                }
                .sheet(isPresented: $session.showReplaceRuleSheet) { replaceRuleSheet }
                .sheet(isPresented: Binding(
                    get: { session.typoFixOriginal != nil },
                    set: { if !$0 { session.typoFixOriginal = nil } }
                )) { typoFixSheet }
                .sheet(isPresented: $session.showHighlightSheet) { highlightSheet }
        )
    }

    private func discussPassage(_ text: String, range: NSRange?, opening: PureReadCompanionPanel.Opening) {
        let context = companionContext(selection: range)
        context.track(.askFromSelection)
        clearSelection()
        companion = .init(opening: opening, reference: .passage(text.trimmingCharacters(in: .whitespacesAndNewlines)), anchor: context.anchor)
    }

    private func saveCompanionNote(_ turn: PureReadAskTurn, quote: String) {
        let chapter = turn.anchor.chapterIndex
        guard session.chapters.indices.contains(chapter) else { return }
        let highlight = ReadingHighlight(
            bookUrl: activeBook.bookUrl, bookName: activeBook.name, bookAuthor: activeBook.author,
            chapterIndex: chapter, chapterTitle: session.chapters[chapter].title,
            startOffset: max(0, turn.anchor.charOffset - quote.count), length: quote.count, quote: quote,
            note: PureReadCitedAnswer.parse(turn.answer).body, tags: ["AI轻解"], color: .sky, style: .marker
        )
        Task {
            do {
                try await container.highlightStore.upsert(highlight)
                await reloadTOCHighlights()
                Toast.show("已保存到知识库")
            } catch { Toast.show("笔记保存失败", kind: .warning) }
        }
    }

    /// 返回与听书锚点同坐标系（净化后朗读正文）的章正文；跨章、非本书或拿不到时返回 nil，避免排版标题或差异导致越界。
    private func listeningChapterText(
        for listeningAnchor: PureReadReadingAnchor,
        matchingChapter referenceChapter: Int?
    ) -> String? {
        let audio = container.audioController
        guard let referenceChapter,
              listeningAnchor.chapterIndex == referenceChapter,
              audio.activeBook?.bookUrl == activeBook.bookUrl,
              audio.currentChapterIndex == listeningAnchor.chapterIndex,
              !audio.activeChapterBody.isEmpty else {
            return nil
        }
        return audio.activeChapterBody
    }

    /// 听书防剧透生效时，返回确认锚点及与其同坐标系的当前章正文；未命中时返回 nil。
    /// 播完全书或“播完本章停止”会清空听书会话，此时只要还停在停播那一章且未确认，仍然生效。
    private func confirmedListeningTarget(
        for currentAnchor: PureReadReadingAnchor,
        ignoresPageFollow: Bool = false
    ) -> (anchor: PureReadReadingAnchor, chapterText: String?)? {
        let audio = container.audioController
        guard let record = audio.listeningTracker.record(bookKey: companionBookKey) else { return nil }
        let endedHere = !hasAudioOverlayForThisBook && record.stopAnchor?.chapterIndex == currentAnchor.chapterIndex
        guard hasAudioOverlayForThisBook || endedHere,
              let confirmed = record.confirmedAnchorForCompanion(
                  currentAnchor: currentAnchor,
                  isPlaying: hasAudioOverlayForThisBook && audio.isPlaying,
                  followsPlayback: endedHere || ignoresPageFollow || session.speechFollowsUserPage
              ) else {
            return nil
        }
        return (
            anchor: confirmed,
            chapterText: listeningChapterText(for: confirmed, matchingChapter: currentAnchor.chapterIndex)
        )
    }

    /// “听到这里了”：会话还在时记朗读位置，已播完清空时记当前页位置。
    private func confirmListeningProgress() {
        let audio = container.audioController
        if hasAudioOverlayForThisBook {
            audio.noteListeningInteraction()
        } else {
            audio.listeningTracker.noteInteraction(bookKey: companionBookKey, anchor: companionContext().anchor, sentence: "")
        }
    }

    private func openCompanion(
        opening: PureReadCompanionPanel.Opening = .chat,
        ignoresPageFollow: Bool = false
    ) {
        let current = companionContext()
        if let target = confirmedListeningTarget(for: current.anchor, ignoresPageFollow: ignoresPageFollow) {
            companion = .init(
                opening: opening,
                confirmedListeningAnchor: target.anchor,
                confirmedListeningChapterText: target.chapterText
            )
            return
        }
        companion = .init(opening: opening)
    }

    private func companionPanel(_ item: CompanionPresentation, docked: Bool) -> some View {
        let current = companionContext()
        let panelContext: PureReadCompanionContext
        let onConfirmListeningProgress: (() -> Void)?
        if let confirmed = item.confirmedListeningAnchor {
            // 听书防剧透生效时，iPhone 弹窗与 iPad 停靠侧栏均锁定打开时的确认锚点，不随自动翻页前进。
            panelContext = current.withAnchor(confirmed, currentChapterText: item.confirmedListeningChapterText)
            onConfirmListeningProgress = {
                confirmListeningProgress()
                companion?.confirmedListeningAnchor = nil
                companion?.confirmedListeningChapterText = nil
            }
        } else {
            let anchor = item.anchor.flatMap { !docked || item.opening == .recap || $0.chapterIndex == current.anchor.chapterIndex ? $0 : nil }
            if let anchor {
                panelContext = item.usesExplicitAnchorChapterText
                    ? current.withAnchor(anchor, currentChapterText: item.explicitAnchorChapterText)
                    : current.withAnchor(anchor)
            } else {
                panelContext = current
            }
            onConfirmListeningProgress = nil
        }
        return PureReadCompanionPanel(
            context: panelContext,
            opening: item.opening, initialReference: item.reference,
            onClose: docked ? { companion = nil } : nil,
            onSaveAsHighlight: saveCompanionNote,
            conversation: session.companionConversation,
            notesInProgress: session.companionAnalysisRunning,
            onConfirmListeningProgress: onConfirmListeningProgress,
            onRetryActivityChange: { running in
                if current.bookKey == companionBookKey { session.companionRetryRunning = running }
            },
            onNotesRetried: { await reloadKnownCharacters() }
        )
    }

    private func attachPrimarySheetsPartB(to base: AnyView) -> AnyView {
        AnyView(
            base
                .onChange(of: companion?.id) { id in
                    if id == nil { prefs.syncExternalDefaults() }
                    else if usesCompanionSidebar { session.showChrome = false }
                }
                .sheet(item: Binding(
                    get: { usesCompanionSidebar ? nil : companion },
                    set: { if !usesCompanionSidebar { companion = $0 } }
                )) { item in
                    companionPanel(companion ?? item, docked: false)
                }
                .fullScreenCover(isPresented: $session.showAudioSheet, onDismiss: {
                    if session.pendingOpenTOCAfterAudioDismiss {
                        session.pendingOpenTOCAfterAudioDismiss = false
                        withAnimation(chromeMotion) {
                            session.showTOCDrawer = true
                        }
                    }
                }) {
                    PureReadImmersiveAudioSheet(
                        audio: container.audioController,
                        book: activeBook,
                        chapterTitle: currentChapter?.title ?? activeBook.name,
                        chapterBody: Self.stripImageTokensForTTS(session.chapterBody),
                        onRequestPreviousChapter: {
                            let baseIdx = container.audioController.currentChapterIndex ?? session.currentIndex
                            let prevIdx = baseIdx - 1
                            guard session.chapters.indices.contains(prevIdx) else { return nil }
                            return await loadChapterPayloadForBackgroundSpeech(at: prevIdx, syncReaderIfFollowing: session.speechFollowsUserPage)
                        },
                        onRequestNextChapter: nextListeningChapter,
                        onOpenTOC: {
                            session.pendingOpenTOCAfterAudioDismiss = true
                            session.showAudioSheet = false
                        }
                    )
                    .environmentObject(container)
                }
        )
    }

    private func attachSecondarySheets(to base: AnyView) -> AnyView {
        attachSecondarySheetsPartB(to: attachSecondarySheetsPartA(to: base))
    }

    private func attachSecondarySheetsPartA(to base: AnyView) -> AnyView {
        AnyView(
            base
                .sheet(isPresented: $session.showChangeSourceSheet) {
                    PureReadChangeSourceSheet(
                        currentBook: activeBook,
                        currentChapterIndex: session.currentIndex,
                        currentChapterTitle: currentChapter?.title,
                        totalChapters: session.chapters.count,
                        onSwitchCompleted: { newBook, newChapters, targetIndex in
                            session.prefetchTask?.cancel()
                            session.prefetchedBodies.removeAll()
                            session.prefetchedLayouts.removeAll()
                            session.prefetchedLayoutSpecs.removeAll()
                            session.readingSpeechLoadTask?.cancel()
                            session.readingSpeechInsight = nil
                            session.readingSpeechInsightChapter = nil
                            session.expandedDigestParagraphs.removeAll()
                            session.currentBookOverride = newBook
                            session.chapters = newChapters
                            Task {
                                await refreshOfflineAndReadState()
                                await reloadTOCHighlights()
                                await reloadKnownCharacters()
                                await loadChapter(at: targetIndex)
                            }
                        }
                    )
                    .environmentObject(container)
                }
                .sheet(isPresented: $session.showQuickRateSheet) {
                    PureReadQuickRateHalfSheet(audio: container.audioController)
                }
                .sheet(isPresented: $session.showQuickTimerSheet) {
                    PureReadQuickTimerHalfSheet(audio: container.audioController)
                }
                .sheet(isPresented: $session.showQuickAmbientSheet) {
                    PureReadQuickAmbientHalfSheet(ambient: AmbientNoisePlayer.shared)
                }
                .sheet(isPresented: $session.showQuickSpeechLevels) {
                    ReadingNavigationStack {
                        PureReadSpeechModePicker(audio: container.audioController, book: activeBook, context: speechPickerContext)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { session.showQuickSpeechLevels = false }
                                }
                            }
                    }
                    .environmentObject(container)
                    .readingScrollableHalfSheet(fraction: 0.78)
                }
                .sheet(isPresented: $session.showQuickTTSSettingsSheet) {
                    ReadingNavigationStack {
                        PureReadTTSSettingsView(book: activeBook)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { session.showQuickTTSSettingsSheet = false }
                                }
                            }
                    }
                    .environmentObject(container)
                    .readingScrollableHalfSheet(fraction: 0.68)
                }
        )
    }

    private func attachSecondarySheetsPartB(to base: AnyView) -> AnyView {
        AnyView(
            base
                .sheet(isPresented: Binding(
                    get: { session.dictionaryTerm != nil },
                    set: { if !$0 { session.dictionaryTerm = nil } }
                )) {
                    if let term = session.dictionaryTerm {
                        PureReadDictionarySheet(term: term)
                            .ignoresSafeArea()
                    }
                }
                .sheet(isPresented: Binding(
                    get: { session.quoteCardText != nil },
                    set: { if !$0 { session.quoteCardText = nil } }
                )) {
                    if let quote = session.quoteCardText {
                        PureReadReaderQuoteCardSheet(
                            bookName: activeBook.name,
                            author: activeBook.author,
                            chapterTitle: displayedCurrentChapterTitle ?? "第 \(session.currentIndex + 1) 章",
                            quote: quote
                        )
                    }
                }
                .sheet(isPresented: $session.showEditContentSheet) {
                    editContentSheet
                }
                .sheet(isPresented: $session.showKnowledgeHub) {
                    ReadingNavigationStack {
                        PureReadKnowledgeHubView()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { session.showKnowledgeHub = false }
                                }
                            }
                    }
                }
                .sheet(item: $session.activeParaCommentRequest) { req in
                    if #available(iOS 16.0, *) {
                        PureReadParagraphCommentSheet(request: req)
                            .presentationDetents([.fraction(0.68), .large])
                            .presentationDragIndicator(.visible)
                    } else {
                        PureReadParagraphCommentSheet(request: req)
                    }
                }
        )
    }

    // MARK: - 页眉与页脚（6 槽位自由自定义 + 独立分隔线开关）

    private func headerFooterSlot(_ raw: String, fallback: PureReadHeaderFooterSlot) -> PureReadHeaderFooterSlot {
        PureReadHeaderFooterSlot(rawValue: raw) ?? fallback
    }

    @ViewBuilder
    private func renderHeaderFooterSlot(_ slot: PureReadHeaderFooterSlot, isHeader: Bool, now: Date = Date()) -> some View {
        let hideDuplicateChapterTitle = isHeader && prefs.titleMode != 2 && pageMode.isPaginated && session.currentPageIndex == 0
        switch slot {
        case .none:
            EmptyView()
        case .bookTitle:
            Text(activeBook.name)
                .font(.system(size: 11))
                .foregroundStyle(theme.textColor.opacity(0.52))
                .lineLimit(1)
        case .chapterTitle:
            Text(hideDuplicateChapterTitle ? activeBook.name : (displayedCurrentChapterTitle ?? activeBook.name))
                .font(.system(size: 11))
                .foregroundStyle(theme.textColor.opacity(0.52))
                .lineLimit(1)
        case .chapterPage:
            if !session.pages.isEmpty {
                Text("\(session.currentPageIndex + 1)/\(session.pages.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.textColor.opacity(0.52))
                    .fixedSize()
                    .accessibilityIdentifier("reader.pageIndicator")
            } else {
                Text("\(session.currentIndex + 1)/\(max(1, session.chapters.count))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.textColor.opacity(0.52))
                    .fixedSize()
                    .accessibilityIdentifier("reader.pageIndicator")
            }
        case .remainingPages:
            if !session.pages.isEmpty {
                let left = max(0, session.pages.count - 1 - session.currentPageIndex)
                Text(left == 0 ? "本章末页" : "本章余 \(left) 页")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.textColor.opacity(0.52))
                    .fixedSize()
            } else {
                Text("共 \(max(1, session.chapters.count)) 章")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.textColor.opacity(0.52))
                    .fixedSize()
            }
        case .chapterProgress:
            let pct: Int = if !session.pages.isEmpty {
                Int((Double(session.currentPageIndex + 1) / Double(session.pages.count) * 100).rounded())
            } else {
                100
            }
            Text("本章 \(pct)%")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(theme.textColor.opacity(0.52))
                .fixedSize()
        case .bookProgress:
            let pct = Int((Double(session.currentIndex + 1) / Double(max(1, session.chapters.count)) * 100).rounded())
            Text("\(pct)%")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(theme.textColor.opacity(0.52))
                .fixedSize()
        case .time:
            Text(Self.footerTimeFormatter.string(from: now))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(theme.textColor.opacity(0.52))
                .fixedSize()
        case .battery:
            Image(systemName: batteryIconName)
                .font(.system(size: 11))
                .foregroundStyle(theme.textColor.opacity(0.52))
        case .timeAndBattery:
            HStack(spacing: 5) {
                Text(Self.footerTimeFormatter.string(from: now))
                    .font(.system(size: 11).monospacedDigit())
                Image(systemName: batteryIconName)
                    .font(.system(size: 11))
            }
            .foregroundStyle(theme.textColor.opacity(0.52))
            .fixedSize()
        }
    }

    private func slotNeedsMinuteClock(_ slot: PureReadHeaderFooterSlot) -> Bool {
        slot == .time || slot == .battery || slot == .timeAndBattery
    }

    private func renderHeaderBarContent(
        leftSlot: PureReadHeaderFooterSlot,
        centerSlot: PureReadHeaderFooterSlot,
        rightSlot: PureReadHeaderFooterSlot,
        now: Date
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                renderHeaderFooterSlot(leftSlot, isHeader: true, now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if centerSlot != .none {
                    renderHeaderFooterSlot(centerSlot, isHeader: true, now: now)
                        .layoutPriority(1)
                }

                HStack(spacing: 8) {
                    if prefs.returnToChapterStart {
                        Button {
                            jumpToChapterStart()
                        } label: {
                            Label("章首", systemImage: "arrow.up.to.line")
                                .font(.caption2)
                                .foregroundStyle(theme.textColor.opacity(0.65))
                        }
                        .buttonStyle(.plain)
                    }
                    renderHeaderFooterSlot(rightSlot, isHeader: true, now: now)
                }
                .frame(maxWidth: centerSlot == .none ? nil : .infinity, alignment: .trailing)
            }
            .padding(.leading, prefs.marginLeft)
            .padding(.trailing, prefs.marginRight)
            .padding(.top, 8)
            .padding(.bottom, 5)

            if prefs.showHeaderDivider {
                Rectangle()
                    .fill(theme.textColor.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.leading, prefs.marginLeft)
                    .padding(.trailing, prefs.marginRight)
            }
        }
    }

    private var readerHeaderBar: AnyView {
        let leftSlot = headerFooterSlot(prefs.headerLeftSlotRaw, fallback: .chapterTitle)
        let centerSlot = headerFooterSlot(prefs.headerCenterSlotRaw, fallback: .none)
        let rightSlot = headerFooterSlot(prefs.headerRightSlotRaw, fallback: .none)
        let needsClock = slotNeedsMinuteClock(leftSlot) || slotNeedsMinuteClock(centerSlot) || slotNeedsMinuteClock(rightSlot)
        if needsClock {
            return AnyView(TimelineView(.everyMinute) { ctx in
                renderHeaderBarContent(leftSlot: leftSlot, centerSlot: centerSlot, rightSlot: rightSlot, now: ctx.date)
            })
        }
        return AnyView(renderHeaderBarContent(leftSlot: leftSlot, centerSlot: centerSlot, rightSlot: rightSlot, now: Date()))
    }

    private func renderFooterBarContent(
        leftSlot: PureReadHeaderFooterSlot,
        centerSlot: PureReadHeaderFooterSlot,
        rightSlot: PureReadHeaderFooterSlot,
        now: Date
    ) -> some View {
        VStack(spacing: 0) {
            if prefs.showFooterDivider {
                Rectangle()
                    .fill(theme.textColor.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.leading, prefs.marginLeft)
                    .padding(.trailing, prefs.marginRight)
            }

            HStack(spacing: 8) {
                renderHeaderFooterSlot(leftSlot, isHeader: false, now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if centerSlot != .none {
                    renderHeaderFooterSlot(centerSlot, isHeader: false, now: now)
                        .layoutPriority(1)
                }

                renderHeaderFooterSlot(rightSlot, isHeader: false, now: now)
                    .frame(maxWidth: centerSlot == .none ? nil : .infinity, alignment: .trailing)
            }
            .padding(.leading, prefs.marginLeft)
            .padding(.trailing, prefs.marginRight)
            .padding(.vertical, 7)
        }
    }

    private var readerFooterBar: AnyView {
        let leftSlot = headerFooterSlot(prefs.footerLeftSlotRaw, fallback: .chapterTitle)
        let centerSlot = headerFooterSlot(prefs.footerCenterSlotRaw, fallback: .chapterPage)
        let rightSlot = headerFooterSlot(prefs.footerRightSlotRaw, fallback: .timeAndBattery)
        let needsClock = slotNeedsMinuteClock(leftSlot) || slotNeedsMinuteClock(centerSlot) || slotNeedsMinuteClock(rightSlot)
        if needsClock {
            return AnyView(TimelineView(.everyMinute) { ctx in
                renderFooterBarContent(leftSlot: leftSlot, centerSlot: centerSlot, rightSlot: rightSlot, now: ctx.date)
            })
        }
        return AnyView(renderFooterBarContent(leftSlot: leftSlot, centerSlot: centerSlot, rightSlot: rightSlot, now: Date()))
    }

    // MARK: - 正文视口（滚动 / 覆盖 / 平滑 / 仿真 3D）

    private func contentViewport(size: CGSize) -> AnyView {
        if session.isLoading {
            return contentViewportLoadingView
        } else if let errorMessage = session.errorMessage {
            return contentViewportErrorView(errorMessage)
        } else {
            return contentViewportTextCanvas(size: size)
        }
    }

    private var contentViewportLoadingView: AnyView {
        AnyView(
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载章节…")
                    .font(.caption)
                    .foregroundStyle(theme.textColor.opacity(0.65))
                Button("返回书架") {
                    dismiss()
                }
                .font(.caption)
                .foregroundStyle(theme.textColor.opacity(0.55))
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                session.showChrome.toggle()
            }
        )
    }

    private func contentViewportErrorView(_ errorMessage: String) -> AnyView {
        AnyView(
            Group {
                if let host = session.circuitHost, let retryUntil = session.circuitRetryUntil {
                    circuitBreakerErrorView(host: host, retryUntil: retryUntil)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(theme.textColor.opacity(0.75))
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(theme.textColor)
                            .multilineTextAlignment(.center)
                        Text("支持直接左滑进入下一章，或右滑返回上一章")
                            .font(.caption2)
                            .foregroundStyle(theme.textColor.opacity(0.55))
                        HStack(spacing: 12) {
                            Button("重试") {
                                Task { await loadChapter(at: session.currentIndex) }
                            }
                            .readingProminentButtonStyle()
                            if !activeBook.isLocal {
                                Button("换源") {
                                    session.showChangeSourceSheet = true
                                }
                                .readingSecondaryButtonStyle()
                            }
                            if session.currentIndex + 1 < session.chapters.count {
                                Button("下一章") {
                                    Task { await goChapter(session.currentIndex + 1) }
                                }
                                .readingSecondaryButtonStyle()
                            }
                        }
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                guard Date().timeIntervalSince(session.lastDragEndedAt) > 0.22 else { return }
                session.showChrome.toggle()
            }
            .highPriorityGesture(abnormalChapterSwipeGesture)
        )
    }

    private func contentViewportTextCanvas(size: CGSize) -> AnyView {
        // 统一单引擎正文画布（覆盖 / 平滑 / 仿真 3D / 滚动 / 自动阅读全部共享 TextKit 1 排版、高亮与长按选区，100% 样式一致）
        let isFreeScroll = (pageMode == .scroll) || session.isAutoReading
        let showCurlOverlay = !isFreeScroll && pageMode == .curl3D && !isLowPowerMode && MetalPageCurlPipeline.isAvailable && session.isDraggingCurl && session.pages.indices.contains(session.currentPageIndex)
        return AnyView(
            ZStack(alignment: .top) {
                if session.pages.indices.contains(session.currentPageIndex) && session.viewportSize.width > 40 {
                    contentViewportPaginatedOrScrollLayer(size: size, isFreeScroll: isFreeScroll)
                }
                if showCurlOverlay {
                    contentViewportCurlLayer()
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            // 仅处理四周边距点击（正文区内由 PureReadSelectableTextCanvas 原生单击手势精准处理选区取消、实体卡片与翻页，绝不抢占/误清选区）
            .readingSpatialTap { loc in
                guard !session.isDraggingPage,
                      !session.isDraggingCurl,
                      Date().timeIntervalSince(session.lastDragEndedAt) > 0.25 else { return }
                let inHorizontalMargin = loc.x < prefs.marginLeft || loc.x > size.width - prefs.marginRight
                let inVerticalMargin = loc.y < prefs.marginTop || loc.y > size.height - prefs.marginBottom
                guard inHorizontalMargin || inVerticalMargin else { return }
                if session.activeSelectedText != nil {
                    clearSelection()
                    return
                }
                if isFreeScroll {
                    session.showChrome.toggle()
                } else {
                    handleTap(location: loc, in: size)
                }
            }
            // 分页模式拖页已完全移交 PureReadSelectableTextCanvas 原生 UIPanGestureRecognizer，彻底消除与系统长按/拖柄选区的手势竞争；
            // 仅在滚动模式保留水平切章手势。
            .simultaneousGesture(
                (pageMode == .scroll && !session.isAutoReading && session.activeSelectedText == nil && !session.showChrome && !session.showTOCDrawer)
                    ? AnyGesture(abnormalChapterSwipeGesture.map { _ in () })
                    : nil
            )
        )
    }

    private static let twoColumnSpreadGap: CGFloat = 36

    private var isTwoColumnSpreadActive: Bool {
        prefs.iPadTwoColumnSpread
            && pageMode.isPaginated
            && pageMode != .curl3D
            && !session.isAutoReading
            && session.viewportSize.width >= 680
    }

    private func contentViewportCurlLayer() -> AnyView {
        let targetIndex = session.curlForward ? min(session.pages.count - 1, session.currentPageIndex + 1) : max(0, session.currentPageIndex - 1)
        return AnyView(
            PureReadMotionObserver(motion: session.motion) { motion in
                PureReadMetalCurlCanvasView(
                    fullText: session.chapterRenderText,
                    chapterTextKey: session.previewTextKey,
                    previewLayout: session.previewLayout,
                    listeningParagraphs: session.listeningParagraphs,
                    chapterTitle: session.chapterLayoutTitle,
                    frontPage: session.pages[session.currentPageIndex],
                    backPage: session.pages[targetIndex],
                    fraction: motion.curlDragFraction,
                    anchorY: session.curlAnchorY,
                    forward: session.curlForward,
                    spec: typographySpec,
                    backgroundColor: theme.uiBackgroundColor,
                    textColor: theme.uiTextColor,
                    insets: contentEdgeInsets,
                    highlights: currentChapterInlineHighlights,
                    activeSpokenText: activeSpokenSentenceForCurrentChapter,
                    activeSpokenAnchor: activeSpokenAnchorForCurrentChapter,
                    isDark: isDarkReadingCanvas,
                    focusedParagraphIndex: prefs.focusDimmingEnabled ? session.focusedParagraphIndex : nil,
                    entityMarks: session.chapterEntityMarks,
                    frontIsLastPage: session.currentPageIndex + 1 >= session.pages.count,
                    backIsLastPage: targetIndex + 1 >= session.pages.count
                )
            }
        )
    }

    private func makeSingleColumnSelectableCanvas(
        slice: PureReadPageSlice,
        sliceIndex: Int,
        columnWidth: CGFloat,
        columnXOffset: CGFloat,
        size: CGSize,
        isFreeScroll: Bool
    ) -> some View {
        let effectiveOriginY = isFreeScroll ? session.autoReadScrollY : slice.originY
        return PureReadSelectableTextCanvas(
            fullText: session.chapterRenderText,
            chapterTextKey: session.chapterTextKey,
            listeningParagraphs: session.listeningParagraphs,
            previewLayout: session.previewLayout,
            chapterTitle: session.chapterLayoutTitle,
            pageRange: slice.range,
            isLastPage: sliceIndex + 1 >= session.pages.count,
            pageOriginY: effectiveOriginY,
            pageVisibleHeight: slice.visibleHeight,
            viewportWidth: columnWidth,
            spec: typographySpec,
            textColor: theme.uiTextColor,
            highlights: currentChapterHighlights,
            activeSpokenText: activeSpokenSentenceForCurrentChapter,
            activeSpokenAnchor: activeSpokenAnchorForCurrentChapter,
            followSpokenInScroll: hasAudioOverlayForThisBook && session.speechFollowsUserPage && isViewingSpokenChapter,
            showParagraphPlayButtons: hasAudioOverlayForThisBook && !isFreeScroll,
            isDark: isDarkReadingCanvas,
            isScrollMode: pageMode == .scroll,
            isAutoReading: session.isAutoReading,
            autoReadPaused: session.autoReadPaused || session.showChrome || session.showTOCDrawer || session.showSettingsSheet || session.activeSelectedText != nil,
            autoReadSpeed: CGFloat(prefs.autoReadSpeed),
            focusedParagraphIndex: (isFreeScroll || prefs.focusDimmingEnabled) ? session.focusedParagraphIndex : nil,
            focusDimmingEnabled: prefs.focusDimmingEnabled,
            canPullPrevious: previousReadableChapterIndex(before: session.currentIndex) != nil,
            canPullNext: nextReadableChapterIndex(after: session.currentIndex) != nil,
            selectedText: $session.activeSelectedText,
            selectedRect: $session.activeSelectedRect,
            onSelectionRange: { session.activeSelectionRange = $0 },
            clearSelectionToken: session.clearSelectionToken,
            scrollToTopToken: session.scrollToTopToken,
            scrollToOriginToken: session.scrollToOriginToken,
            focusScrollToken: session.focusScrollToken,
            spokenScrollToken: session.spokenScrollToken,
            onTap: { localPoint in
                guard session.activeSelectedText == nil,
                      !session.isDraggingPage,
                      !session.isDraggingCurl,
                      Date().timeIntervalSince(session.lastDragEndedAt) > 0.22 else {
                    return
                }
                if isFreeScroll {
                    session.showChrome.toggle()
                    return
                }
                let mapped = CGPoint(
                    x: localPoint.x + prefs.marginLeft + columnXOffset,
                    y: localPoint.y + prefs.marginTop
                )
                handleTap(location: mapped, in: size)
            },
            onTapFootnote: { label in
                handleTapFootnote(label: label)
            },
            onTapImage: { filename, alt in
                handleTapImage(filename: filename, alt: alt)
            },
            onTapParagraph: { paraIdx, localPt in
                handleTapParagraphForFocus(
                    paraIdx: paraIdx,
                    localPoint: CGPoint(x: localPt.x + columnXOffset, y: localPt.y),
                    in: size
                )
            },
            onTapListeningParagraph: tapListeningParagraph,
            onPlayMarked: playListeningParagraph,
            onSpeakParagraph: { para in
                session.speechFollowsUserPage = true
                startSpeakingCurrentChapter(fromExcerpt: para)
            },
            onToggleCurrentSpeech: {
                container.audioController.togglePlayPause()
            },
            onScrollWheelTurn: { delta in
                guard !isFreeScroll && !session.showChrome && !session.showTOCDrawer && session.activeSelectedText == nil else { return }
                turnPage(delta: delta)
            },
            onAutoReadOffsetChanged: { newY in
                session.autoReadScrollY = newY
                syncPageIndexFromScrollOffset(newY)
            },
            onAutoReadReachedEnd: {
                handleAutoReadChapterEnd()
            },
            onPullNextChapter: {
                guard !session.isLoading, let nextIdx = nextReadableChapterIndex(after: session.currentIndex) else { return }
                session.scrollBoundaryPullHint = nil
                Task { await goChapter(nextIdx) }
            },
            onPullPreviousChapter: {
                guard !session.isLoading, let prevIdx = previousReadableChapterIndex(before: session.currentIndex) else { return }
                session.scrollBoundaryPullHint = nil
                Task { await goChapter(prevIdx) }
            },
            onBoundaryPullHintChanged: { hint in
                session.scrollBoundaryPullHint = hint
            },
            onScrollBottomStateChanged: { atBottom in
                session.isScrollAtBottomOrShort = atBottom
            },
            onUserManualScroll: { spokenSentenceVisible in
                guard hasAudioOverlayForThisBook else { return }
                session.speechFollowsUserPage = spokenSentenceVisible && isViewingSpokenChapter
                noteSpeechBrowseActivity()
            },
            entityMarks: session.chapterEntityMarks,
            onTapEntityMention: { entityID, tappedEnd in
                guard !session.showChrome && !session.showTOCDrawer && session.activeSelectedText == nil else { return }
                handleTapInlineEntityMention(entityID, tappedEnd: tappedEnd)
            },
            paraCommentBadges: prefs.showParagraphComments ? (session.chapterParaCommentSummary?.items ?? []) : [],
            onTapParagraphComment: { badge, paragraphText in
                guard !session.showChrome && !session.showTOCDrawer && session.activeSelectedText == nil else { return }
                handleTapParagraphComment(badge: badge, paragraphText: paragraphText)
            },
            isInteractivePagingEnabled: !isFreeScroll && session.activeSelectedText == nil && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet,
            onPaginatedPanChanged: { dx, startLoc in
                handleUIKitPaginatedPanChanged(
                    dx: dx,
                    startLocation: CGPoint(x: startLoc.x + columnXOffset, y: startLoc.y),
                    size: size
                )
            },
            onPaginatedPanEnded: { dx, velocity in
                handleUIKitPaginatedPanEnded(dx: dx, velocity: velocity, size: size)
            },
            isPullDownBookmarkEnabled: prefs.pullDownBookmarkEnabled && !isFreeScroll && session.activeSelectedText == nil && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet,
            onPullDownBookmarkChanged: { dy in
                handlePullDownBookmarkChanged(dy: dy)
            },
            onPullDownBookmarkEnded: { dy in
                handlePullDownBookmarkEnded(dy: dy)
            },
            isDoubleTapParagraphEnabled: prefs.doubleTapParagraphToSpeak && hasAudioOverlayForThisBook && session.activeSelectedText == nil && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet,
            onDoubleTapParagraph: { paragraph in
                guard hasAudioOverlayForThisBook, prefs.doubleTapParagraphToSpeak else { return }
                PureReadIdleTimerCoordinator.shared.refreshLeaseTimeout("reader")
                session.speechFollowsUserPage = true
                startSpeakingCurrentChapter(fromExcerpt: paragraph)
            }
        )
    }

    private func contentViewportPaginatedOrScrollLayer(size: CGSize, isFreeScroll: Bool) -> AnyView {
        let twoCol = !isFreeScroll && isTwoColumnSpreadActive
        let pageStep = twoCol ? 2 : 1
        let slice = session.pages[session.currentPageIndex]
        let totalTextWidth = max(60, size.width - prefs.marginLeft - prefs.marginRight)
        let singleColWidth = twoCol ? max(120, floor((totalTextWidth - Self.twoColumnSpreadGap) / 2)) : totalTextWidth
        let _ = session.spokenHighlightRevision

        return AnyView(
            PureReadMotionObserver(motion: session.motion) { motion in
                let dragX = motion.pageDragOffset
                let pullY = motion.pullBookmarkOffset
                let isInteractiveDrag = !isFreeScroll && (pageMode == .cover || pageMode == .slide) && abs(dragX) > 0.1
                let adjacentIndex = dragX < 0 ? (session.currentPageIndex + pageStep) : (session.currentPageIndex - pageStep)
                let hasAdjacent = session.pages.indices.contains(adjacentIndex)

                ZStack(alignment: .top) {
                    if isInteractiveDrag && hasAdjacent && !twoCol && (pageMode == .slide || dragX < 0) {
                        staticPreviewPage(index: adjacentIndex, size: size)
                            .offset(x: pageMode == .slide ? (dragX + (dragX < 0 ? size.width : -size.width)) : 0)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        if isAbnormalShortChapter {
                            abnormalShortBanner
                        }
                        if twoCol {
                            HStack(alignment: .top, spacing: 0) {
                                makeSingleColumnSelectableCanvas(
                                    slice: slice,
                                    sliceIndex: session.currentPageIndex,
                                    columnWidth: singleColWidth,
                                    columnXOffset: 0,
                                    size: size,
                                    isFreeScroll: false
                                )
                                .frame(maxHeight: .infinity, alignment: .topLeading)
                                .frame(width: singleColWidth)

                                Rectangle()
                                    .fill(theme.textColor.opacity(0.08))
                                    .frame(width: 0.5)
                                    .padding(.vertical, 8)
                                    .frame(width: Self.twoColumnSpreadGap)

                                if session.pages.indices.contains(session.currentPageIndex + 1) {
                                    makeSingleColumnSelectableCanvas(
                                        slice: session.pages[session.currentPageIndex + 1],
                                        sliceIndex: session.currentPageIndex + 1,
                                        columnWidth: singleColWidth,
                                        columnXOffset: singleColWidth + Self.twoColumnSpreadGap,
                                        size: size,
                                        isFreeScroll: false
                                    )
                                    .frame(maxHeight: .infinity, alignment: .topLeading)
                                    .frame(width: singleColWidth)
                                } else {
                                    Color.clear
                                        .frame(maxHeight: .infinity)
                                        .frame(width: singleColWidth)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        } else {
                            makeSingleColumnSelectableCanvas(
                                slice: slice,
                                sliceIndex: session.currentPageIndex,
                                columnWidth: singleColWidth,
                                columnXOffset: 0,
                                size: size,
                                isFreeScroll: isFreeScroll
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                    .padding(.leading, prefs.marginLeft)
                    .padding(.trailing, prefs.marginRight)
                    .padding(.top, prefs.marginTop)
                    .padding(.bottom, prefs.marginBottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background {
                        ZStack {
                            effectivePageCanvasBackground
                            if !isFreeScroll {
                                PureReadMarginPanBackdrop(
                                    isEnabled: session.activeSelectedText == nil && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet,
                                    onChanged: { dx, startLoc in
                                        handleUIKitPaginatedPanChanged(dx: dx, startLocation: startLoc, size: size)
                                    },
                                    onEnded: { dx, velocity in
                                        handleUIKitPaginatedPanEnded(dx: dx, velocity: velocity, size: size)
                                    }
                                )
                            }
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if isInteractiveDrag && hasAdjacent && pageMode == .cover && dragX < 0 {
                            coverPageEdgeShadow.offset(x: 14)
                        }
                    }
                    .offset(
                        x: isFreeScroll ? 0 : ((pageMode == .cover && dragX > 0 && hasAdjacent && !twoCol) ? 0 : dragX),
                        y: isFreeScroll ? 0 : min(52, pullY * 0.36)
                    )

                    if isInteractiveDrag && hasAdjacent && !twoCol && pageMode == .cover && dragX > 0 {
                        staticPreviewPage(index: adjacentIndex, size: size)
                            .overlay(alignment: .trailing) {
                                coverPageEdgeShadow.offset(x: 14)
                            }
                            .offset(x: -size.width + dragX)
                    }
                }
                .clipped()
            }
        )
    }

    private var coverPageEdgeShadow: some View {
        LinearGradient(
            colors: [Color.black.opacity(0.18), Color.black.opacity(0.06), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: 14)
        .allowsHitTesting(false)
    }

    /// 与主正文 `PureReadSelectableTextCanvas` 共用完全一致的 TextKit 1 `NSLayoutManager` 整章排版渲染邻页位图，携带高亮与暗色状态，彻底消除拖页闪烁。
    private func renderPreviewPageImage(index: Int, size: CGSize) -> UIImage? {
        guard session.pages.indices.contains(index), size.width > 1, size.height > 1 else { return nil }
        let slice = session.pages[index]
        return PureReadPaginator.renderPageImage(
            fullText: session.chapterRenderText,
            chapterTextKey: session.previewTextKey,
            previewLayout: session.previewLayout,
            listeningParagraphs: session.listeningParagraphs,
            chapterTitle: session.chapterLayoutTitle,
            page: slice,
            isLastPage: index + 1 >= session.pages.count,
            size: size,
            spec: typographySpec,
            backgroundColor: theme.uiBackgroundColor,
            textColor: theme.uiTextColor,
            insets: contentEdgeInsets,
            highlights: currentChapterInlineHighlights,
            activeSpokenText: activeSpokenSentenceForCurrentChapter,
            activeSpokenAnchor: activeSpokenAnchorForCurrentChapter,
            isDark: isDarkReadingCanvas,
            focusedParagraphIndex: prefs.focusDimmingEnabled ? slice.firstParagraphIndex : nil,
            entityMarks: session.chapterEntityMarks
        )
    }

    @ViewBuilder
    private func staticPreviewPage(index: Int, size: CGSize) -> some View {
        if let img = renderPreviewPageImage(index: index, size: size) {
            Image(uiImage: img)
                .resizable()
                .frame(width: size.width, height: size.height)
        }
    }

    private var abnormalShortBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(theme.textColor.opacity(0.75))
            VStack(alignment: .leading, spacing: 2) {
                Text("本章内容过短或识别异常")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.textColor)
                Text("可直接左滑进入下一章，或点击重试")
                    .font(.caption2)
                    .foregroundStyle(theme.textColor.opacity(0.62))
            }
            Spacer(minLength: 4)
            Button("重试") {
                Task { await loadChapter(at: session.currentIndex) }
            }
            .font(.caption2.weight(.medium))
            .readingSecondaryButtonStyle()
            if !activeBook.isLocal {
                Button("换源") {
                    session.showChangeSourceSheet = true
                }
                .font(.caption2.weight(.medium))
                .readingSecondaryButtonStyle()
            }
            if session.currentIndex + 1 < session.chapters.count {
                Button("下一章") {
                    Task { await goChapter(session.currentIndex + 1) }
                }
                .font(.caption2.weight(.medium))
                .readingProminentButtonStyle()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(theme.textColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.textColor.opacity(0.18), lineWidth: 0.6)
        }
    }

    private func flushPendingPageDragCommitIfNeeded() {
        guard let targetIndex = session.pendingPageTurnTarget else { return }
        session.pendingPageTurnTarget = nil
        session.pageSettleAnimator.stop()
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            if session.pages.indices.contains(targetIndex) {
                session.currentPageIndex = targetIndex
            }
            session.pageDragOffset = 0
        }
    }

    private func resetInteractivePageTurn() {
        session.pageSettleAnimator.stop()
        session.pendingPageTurnTarget = nil
        session.pageDragOffset = 0
        session.isDraggingCurl = false
        session.curlDragFraction = 0
        session.isDraggingPage = false
        session.paginatedPanStartLocation = nil
    }

    private func handleUIKitPaginatedPanChanged(dx: CGFloat, startLocation: CGPoint, size: CGSize) {
        if session.paginatedPanStartLocation == nil {
            flushPendingPageDragCommitIfNeeded()
            resetInteractivePageTurn()
            session.paginatedPanStartLocation = startLocation
            session.isDraggingPage = true
            if pageMode == .curl3D {
                let anchorY = (startLocation.y + prefs.marginTop) / max(1, size.height)
                session.curlAnchorY = min(0.92, max(0.08, anchorY))
            }
        }
        let forward = dx < 0
        let pageStep = isTwoColumnSpreadActive ? 2 : 1
        let adjacentIndex = session.currentPageIndex + (forward ? pageStep : -pageStep)
        let canTurnInChapter = session.pages.indices.contains(adjacentIndex) || (!forward && session.currentPageIndex > 0)
        switch pageMode {
        case .curl3D where !isLowPowerMode && MetalPageCurlPipeline.isAvailable:
            let curls = canTurnInChapter && dx != 0
            if session.isDraggingCurl != curls { session.isDraggingCurl = curls }
            if session.curlForward != forward { session.curlForward = forward }
            session.curlDragFraction = curls ? min(0.98, abs(dx) / max(1, size.width)) : 0
            let offset = canTurnInChapter ? 0 : PRMotion.rubberBand(dx, dimension: size.width)
            if session.pageDragOffset != offset { session.pageDragOffset = offset }
        case .cover, .slide, .curl3D:
            if session.isDraggingCurl { session.isDraggingCurl = false }
            session.pageDragOffset = canTurnInChapter ? dx : PRMotion.rubberBand(dx, dimension: size.width)
        default:
            break
        }
    }

    private func handleUIKitPaginatedPanEnded(dx: CGFloat, velocity: CGFloat, size: CGSize) {
        guard session.paginatedPanStartLocation != nil else { return }
        session.paginatedPanStartLocation = nil
        session.isDraggingPage = false
        // 无论滑动是否达到翻页阈值，都阻断随后误触的点击。
        session.lastDragEndedAt = Date()

        let predictedEndDX = dx + velocity * 0.22
        let effectiveDX = abs(dx) > 1 ? dx : predictedEndDX
        let forward = effectiveDX < 0
        let shouldFlip = forward
            ? (dx < -34 || predictedEndDX < -72) && predictedEndDX <= 40
            : (dx > 34 || predictedEndDX > 72) && predictedEndDX >= -40

        let delta = forward ? 1 : -1
        let pageStep = isTwoColumnSpreadActive ? 2 : 1
        let adjacentIndex = forward
            ? (session.currentPageIndex + pageStep)
            : max(0, session.currentPageIndex - pageStep)
        if pageMode == .curl3D && session.isDraggingCurl {
            let curlDirection: CGFloat = session.curlForward ? -1 : 1
            settleCurlAnimation(
                commit: shouldFlip && forward == session.curlForward,
                forward: session.curlForward,
                velocity: curlDirection * velocity / max(1, size.width)
            )
            return
        }

        if (pageMode == .cover || pageMode == .slide),
           shouldFlip,
           adjacentIndex != session.currentPageIndex,
           session.pages.indices.contains(adjacentIndex) {
            recordPageTurnActivity()
            if hasAudioOverlayForThisBook {
                session.speechFollowsUserPage = false
            }
            session.lastTurnDelta = delta
            finishPageTurn(to: adjacentIndex, offset: forward ? -size.width : size.width,
                           velocity: velocity)
            return
        }

        // 在章节边缘先收回越界位移，再按原有翻页阈值切章。
        let offset = session.pageDragOffset
        if abs(offset) > 0.5 {
            let offsetNeighbor = session.currentPageIndex + (offset < 0 ? 1 : -1)
            let releaseVelocity = session.pages.indices.contains(offsetNeighbor)
                ? velocity
                : PRMotion.rubberBandVelocity(velocity, at: dx, dimension: size.width)
            session.pageSettleAnimator.run(from: offset, to: 0, velocity: releaseVelocity) { [weak session] value in
                session?.pageDragOffset = value
            } completion: {
                if shouldFlip { turnPageAfterPan(delta: delta) }
            }
        } else {
            session.pageDragOffset = 0
            if shouldFlip { turnPageAfterPan(delta: delta) }
        }
    }

    private func turnPageAfterPan(delta: Int) {
        if delta > 0, isAbnormalShortChapter, session.currentPageIndex + 1 >= session.pages.count {
            Task { await goChapter(session.currentIndex + 1) }
        } else {
            turnPage(delta: delta)
        }
    }

    private func settleCurlAnimation(commit: Bool, forward: Bool, velocity: CGFloat) {
        let target: CGFloat = commit ? 1 : 0
        session.pageSettleAnimator.run(from: session.curlDragFraction, to: target, velocity: velocity) { [weak session] fraction in
            session?.curlDragFraction = min(1, max(0, fraction))
        } completion: {
            session.isDraggingCurl = false
            session.curlDragFraction = 0
            if commit {
                recordPageTurnActivity()
                if hasAudioOverlayForThisBook {
                    session.speechFollowsUserPage = false
                }
                let delta = forward ? 1 : -1
                session.lastTurnDelta = delta
                let nextIndex = session.currentPageIndex + delta
                if session.pages.indices.contains(nextIndex) {
                    session.currentPageIndex = nextIndex
                }
            }
        }
    }

    private var abnormalChapterSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .onEnded { value in
                let screenW = UIScreen.main.bounds.width
                guard value.startLocation.x > 28 && value.startLocation.x < screenW - 28 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                session.lastDragEndedAt = Date()
                guard abs(dx) > abs(dy) * 1.35 else { return }
                if dx < -46 || value.predictedEndTranslation.width < -95 {
                    if session.currentIndex + 1 < session.chapters.count {
                        Task { await goChapter(session.currentIndex + 1) }
                    } else {
                        Toast.show("已是最后一章")
                    }
                } else if dx > 46 || value.predictedEndTranslation.width > 95 {
                    if session.currentIndex > 0 {
                        Task { await goChapter(session.currentIndex - 1, landOnLastPage: pageMode.isPaginated) }
                    } else {
                        Toast.show("已是第一章")
                    }
                }
            }
    }

    private func clearSelection() {
        session.activeSelectedText = nil
        session.activeSelectedRect = nil
        session.activeSelectionRange = nil
        session.clearSelectionToken = UUID()
    }

    private var pageTransition: AnyTransition {
        if theme == .eink || pageMode == .none {
            return .identity
        }
        let forward = session.lastTurnDelta >= 0
        switch pageMode {
        case .cover:
            return forward
                ? .asymmetric(insertion: .identity, removal: .move(edge: .leading))
                : .asymmetric(insertion: .move(edge: .leading), removal: .identity)
        case .slide:
            return forward
                ? .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
                : .asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing))
        case .curl3D, .scroll:
            return .opacity
        case .none:
            return .identity
        }
    }

    private func paragraphView(_ paragraph: String) -> some View {
        let displayParagraph = prefs.paragraphIndent
            ? (paragraph.hasPrefix("\u{3000}") ? paragraph : "\u{3000}\u{3000}\(paragraph)")
            : paragraph
        let spokenProbe = activeSpokenSentenceForCurrentChapter.map { String($0.prefix(min(14, $0.count))) } ?? ""
        let isSpeakingParagraph = !spokenProbe.isEmpty && paragraph.contains(spokenProbe)

        let btnSize: CGFloat = min(20, max(16, round(prefs.fontSize * 0.92)))
        let secondIndentX: CGFloat = prefs.paragraphIndent ? round(prefs.fontSize + max(0, (prefs.fontSize - btnSize) * 0.5)) : 0

        return ZStack(alignment: .topLeading) {
            Text(displayParagraph)
                .font(Font(typographySpec.bodyUIFont()))
                .lineSpacing(prefs.lineSpacing)
                .foregroundStyle(theme.textColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, isSpeakingParagraph ? 4 : 0)
                .padding(.horizontal, isSpeakingParagraph ? 6 : 0)
                .background(
                    isSpeakingParagraph
                        ? Color(red: 0.95, green: 0.78, blue: 0.32).opacity(isDarkReadingCanvas ? 0.24 : 0.28)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )

            if hasAudioOverlayForThisBook {
                Button {
                    PRHaptics.tap()
                    if isSpeakingParagraph {
                        container.audioController.togglePlayPause()
                    } else {
                        session.speechFollowsUserPage = true
                        startSpeakingCurrentChapter(fromExcerpt: paragraph)
                    }
                } label: {
                    Image(systemName: isSpeakingParagraph ? "waveform" : "play.fill")
                        .font(.system(size: isSpeakingParagraph ? 9.5 : 8, weight: .bold))
                        .foregroundStyle(isSpeakingParagraph ? ReadingTheme.coral : theme.textColor.opacity(0.55))
                        .frame(width: btnSize, height: btnSize)
                        .background(
                            isSpeakingParagraph ? ReadingTheme.coral.opacity(0.18) : theme.textColor.opacity(0.08),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .padding(.leading, secondIndentX + (isSpeakingParagraph ? 6 : 0))
                .padding(.top, max(2, (prefs.fontSize - btnSize) * 0.5 + 2 + (isSpeakingParagraph ? 4 : 0)))
                .accessibilityLabel(isSpeakingParagraph ? "暂停或继续此段" : "从本段开始朗读")
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = paragraph
                Toast.show("已复制段落")
            } label: {
                Label("复制正文", systemImage: "doc.on.doc")
            }
            Button {
                session.selectedParagraph = paragraph
                session.replaceDraftName = "净化：\(paragraph.prefix(12))"
                session.replaceDraftPattern = paragraph
                session.replaceDraftReplacement = ""
                session.replaceDraftIsRegex = false
                session.showReplaceRuleSheet = true
            } label: {
                Label("添加净化规则", systemImage: "wand.and.stars")
            }
            Button {
                discussPassage(paragraph, range: nil, opening: .explain)
            } label: {
                Label("解释与讨论", systemImage: "sparkles")
            }
            Button {
                session.selectedParagraph = paragraph
                session.highlightDraftRange = nil
                session.highlightDraftNote = ""
                session.highlightDraftColor = .amber
                session.showHighlightSheet = true
            } label: {
                Label("划线 / 写批注", systemImage: "highlighter")
            }
        }
    }

    // MARK: - 跟手选区菜单定位器

    private func anchoredSelectionOverlay(picked: String) -> AnyView {
        AnyView(GeometryReader { geo in
            let matchedCharacter: String? = activeBook.isPrivate ? nil : knownCharacterName(matching: picked)
            let showRecommendedAction = !activeBook.isPrivate
            let canAskWho = showRecommendedAction && session.activeSelectionRange != nil
                && session.characterIndexChapter == session.currentIndex
                && session.characterIndex.matchesDescriptor(picked)
            let term = picked.trimmingCharacters(in: .whitespacesAndNewlines)
            let canLookUp = showRecommendedAction && !canAskWho && session.activeSelectionRange != nil
                && (2...12).contains(term.count) && term.allSatisfy { $0.isLetter || $0.isNumber || $0 == "·" }
            let entity = matchedCharacter ?? (canLookUp ? term : nil)
            let extraBannerHeight: CGFloat = showRecommendedAction ? 40 : 0
            let menuHeight: CGFloat = 164 + extraBannerHeight
            let headerOffset: CGFloat = prefs.showHeader ? 34 : 0
            let bannerOffset: CGFloat = isAbnormalShortChapter ? 68 : 0
            let topOffset = headerOffset + prefs.marginTop + bannerOffset
            let selRect = session.activeSelectedRect ?? CGRect(x: geo.size.width * 0.5 - 60, y: geo.size.height * 0.45, width: 120, height: 28)
            let mappedMinY = topOffset + selRect.minY
            let mappedMaxY = topOffset + selRect.maxY
            let canPlaceAbove = mappedMinY - 24 - menuHeight > max(geo.safeAreaInsets.top + 8, 24)
            let targetY: CGFloat = canPlaceAbove
                ? (mappedMinY - 24 - menuHeight / 2)
                : min(geo.size.height - menuHeight / 2 - 24, mappedMaxY + 28 + menuHeight / 2)

            PureReadFloatingSelectionCallout(
                selectedText: picked,
                activeColor: rememberedHighlightColor,
                activeStyle: rememberedHighlightStyle,
                onQuickHighlight: { color, style in
                    prefs.lastHighlightColorRaw = color.rawValue
                    prefs.lastHighlightStyleRaw = style.rawValue
                    let selRange = session.activeSelectionRange
                    clearSelection()
                    Task { await saveQuickHighlight(quote: picked, selectionRange: selRange, color: color, style: style) }
                },
                onCopy: {
                    UIPasteboard.general.string = picked
                    clearSelection()
                    Toast.show("已复制选中内容")
                },
                onNote: {
                    session.selectedParagraph = picked
                    session.highlightDraftRange = session.activeSelectionRange
                    session.highlightDraftNote = ""
                    session.highlightDraftColor = rememberedHighlightColor
                    session.highlightDraftStyle = rememberedHighlightStyle
                    clearSelection()
                    session.showHighlightSheet = true
                },
                onAIExplain: {
                    discussPassage(picked, range: session.activeSelectionRange, opening: .explain)
                },
                onAIDiscuss: {
                    discussPassage(picked, range: session.activeSelectionRange, opening: .chat)
                },
                onDictionary: {
                    let term = String(picked.prefix(32))
                    clearSelection()
                    session.dictionaryTerm = term
                },
                onSpeak: {
                    clearSelection()
                    startSpeakingCurrentChapter(fromExcerpt: picked)
                },
                onQuoteCard: {
                    clearSelection()
                    session.quoteCardText = picked
                },
                onSearchInBook: {
                    session.ftsQuery = String(picked.prefix(24))
                    clearSelection()
                    session.showSearchSheet = true
                    Task { await runFTSSearch() }
                },
                onReplaceRule: {
                    session.selectedParagraph = picked
                    session.replaceDraftName = "净化：\(picked.prefix(12))"
                    session.replaceDraftPattern = picked
                    session.replaceDraftReplacement = ""
                    session.replaceDraftIsRegex = false
                    clearSelection()
                    session.showReplaceRuleSheet = true
                },
                onTypoFix: {
                    let clean = picked.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    session.typoFixOriginal = clean
                    session.typoFixReplacement = clean
                    session.typoFixCurrentBookOnly = true
                    clearSelection()
                },
                onCancel: {
                    clearSelection()
                },
                showRecommendedAction: showRecommendedAction,
                onAskWho: canAskWho ? { askWho(picked) } : nil,
                matchedEntityLabel: matchedCharacter == nil ? "查来历" : "人物卡",
                onOpenEntityCard: entity.map { name in
                    {
                        let location = session.activeSelectionRange?.location ?? 0
                        clearSelection()
                        openCharacterCard(name: name, at: location)
                    }
                }
            )
            .position(x: geo.size.width / 2, y: max(menuHeight / 2 + 16, targetY))
        })
    }

    private var maxReadChapterIndex: Int {
        max(session.currentIndex, session.readIndices.max() ?? session.currentIndex)
    }

    private func resolveHighlightAnchor(
        quote: String,
        selectionRange: NSRange?
    ) -> (startOffset: Int, length: Int, prefix: String, suffix: String) {
        let layoutText = session.chapterLayoutText
        let ns = layoutText as NSString
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = selectionRange,
           range.location != NSNotFound,
           range.location >= 0,
           range.length > 0,
           NSMaxRange(range) <= ns.length {
            var resolved = range
            if !trimmed.isEmpty {
                let sub = ns.range(of: trimmed, options: [], range: range)
                if sub.location != NSNotFound, sub.length > 0 {
                    resolved = sub
                }
            }
            let anchors = ReadingHighlight.contextAnchors(in: layoutText, range: resolved)
            return (resolved.location, resolved.length, anchors.prefix, anchors.suffix)
        }
        if !trimmed.isEmpty, ns.length > 0 {
            let found = ns.range(of: trimmed, options: [])
            if found.location != NSNotFound, found.length > 0 {
                let anchors = ReadingHighlight.contextAnchors(in: layoutText, range: found)
                return (found.location, found.length, anchors.prefix, anchors.suffix)
            }
        }
        return (0, (trimmed as NSString).length, "", "")
    }

    private func saveQuickHighlight(
        quote: String,
        selectionRange: NSRange? = nil,
        color: HighlightColor,
        style: HighlightStyle
    ) async {
        let anchor = resolveHighlightAnchor(quote: quote, selectionRange: selectionRange)
        let hl = ReadingHighlight(
            bookUrl: activeBook.bookUrl,
            bookName: activeBook.name,
            bookAuthor: activeBook.author,
            chapterIndex: session.currentIndex,
            chapterTitle: displayedCurrentChapterTitle ?? "第 \(session.currentIndex + 1) 章",
            startOffset: anchor.startOffset,
            length: anchor.length,
            quote: quote,
            prefix: anchor.prefix,
            suffix: anchor.suffix,
            note: "",
            tags: [],
            color: color,
            style: style
        )
        try? await container.highlightStore.upsert(hl)
        await reloadTOCHighlights()
        Toast.show("已添加\(color.displayName)\(style.shortName)")
    }

    private static let pullBookmarkThreshold: CGFloat = 68

    private func handlePullDownBookmarkChanged(dy: CGFloat) {
        let clamped = max(0, min(140, dy))
        session.pullBookmarkOffset = clamped
        let isReady = clamped >= Self.pullBookmarkThreshold
        if isReady && !session.pullBookmarkReadyHapticFired {
            session.pullBookmarkReadyHapticFired = true
            PRHaptics.selection()
        } else if !isReady && session.pullBookmarkReadyHapticFired {
            session.pullBookmarkReadyHapticFired = false
        }
    }

    private func handlePullDownBookmarkEnded(dy: CGFloat) {
        let shouldTrigger = dy >= Self.pullBookmarkThreshold
        session.pullBookmarkReadyHapticFired = false
        withAnimation(PRMotion.adaptive(PRMotion.snappy, reduceMotion: reduceMotion)) {
            session.pullBookmarkOffset = 0
        }
        if shouldTrigger {
            PureReadIdleTimerCoordinator.shared.refreshLeaseTimeout("reader")
            Task { await toggleCurrentChapterBookmark() }
        }
    }

    private func pullDownBookmarkOverlay(offset: CGFloat) -> some View {
        let progress = min(1, offset / Self.pullBookmarkThreshold)
        let ready = offset >= Self.pullBookmarkThreshold
        let bookmarked = isCurrentChapterBookmarked
        let label: String
        if ready {
            label = bookmarked ? "松手移除书签" : "松手添加书签"
        } else {
            label = bookmarked ? "下拉移除书签" : "下拉添加书签"
        }
        let iconName = bookmarked
            ? (ready ? "bookmark.slash.fill" : "bookmark.fill")
            : (ready ? "bookmark.fill" : "bookmark")
        return VStack {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ready ? ReadingTheme.coral : theme.textColor.opacity(0.72))
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ready ? theme.textColor : theme.textColor.opacity(0.75))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(
                    ready ? ReadingTheme.coral.opacity(0.45) : theme.textColor.opacity(0.14),
                    lineWidth: 0.75
                )
            }
            .opacity(Double(min(1, progress * 1.25)))
            .scaleEffect(0.92 + 0.08 * progress)
            .padding(.top, max(12, min(42, offset * 0.3)))
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private func toggleCurrentChapterBookmark() async {
        if let existing = session.tocBookmarks.first(where: {
            $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == session.currentIndex
        }) {
            try? await container.libraryStore.deleteBookmark(id: existing.id)
            await reloadTOCHighlights()
            Toast.show("已移除本章书签", minimumBarHeight: session.showChrome ? 176 : 0)
        } else {
            let excerpt: String
            if session.pages.indices.contains(session.currentPageIndex) {
                excerpt = String(PureReadListeningParagraph.strippingMarkers(session.pages[session.currentPageIndex].text).trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
            } else {
                excerpt = String(session.chapterBody.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
            }
            let title = displayedCurrentChapterTitle ?? "第 \(session.currentIndex + 1) 章"
            let bm = PureReadBookmark(
                bookUrl: activeBook.bookUrl,
                bookName: activeBook.name,
                bookAuthor: activeBook.author,
                chapterIndex: session.currentIndex,
                chapterPosition: session.currentPageIndex,
                chapterTitle: title,
                excerpt: excerpt.isEmpty ? title : excerpt,
                note: ""
            )
            try? await container.libraryStore.upsertBookmark(bm)
            await reloadTOCHighlights()
            Toast.show("已添加书签", minimumBarHeight: session.showChrome ? 176 : 0)
        }
    }

    private func nextListeningChapter(
        at index: Int, mode: PureReadAudioPlaybackController.ChapterLoad
    ) async -> (title: String, body: String)? {
        guard container.audioController.activeBook?.bookUrl == activeBook.bookUrl else { return nil }
        return await loadChapterPayloadForBackgroundSpeech(
            at: index, syncReaderIfFollowing: mode == .playback && session.speechFollowsUserPage
        )
    }

    private func loadChapterPayloadForBackgroundSpeech(
        at index: Int,
        syncReaderIfFollowing: Bool
    ) async -> (title: String, body: String)? {
        guard session.chapters.indices.contains(index) else { return nil }
        if syncReaderIfFollowing {
            await loadChapter(at: index)
            guard session.errorMessage == nil else { return nil }
            let title = session.chapters.indices.contains(index) ? session.chapters[index].title : activeBook.name
            return (title: title, body: Self.stripImageTokensForTTS(session.chapterBody))
        }
        // 预缓存或脱离跟随时只读正文，不翻页、不写入阅读进度。
        let title = session.chapters[index].title
        if let cached = session.prefetchedBodies[index], !cached.isEmpty {
            return (title, Self.stripImageTokensForTTS(cached))
        }
        guard let raw = try? await fetchOrReadRawChapter(at: index), !Task.isCancelled else { return nil }
        let body = Self.stripImageTokensForTTS(applyReplaceRules(raw))
        return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (title, body)
    }

    // MARK: - 听书睡着补救

    @ViewBuilder
    private var sleepRecoveryOverlay: some View {
        if let record = session.sleepRecoveryRecord {
            PureReadSleepRecoveryCard(
                record: record,
                onJumpBack: {
                    resolveSleepRecovery()
                    Task { await resumeSpeech(at: record.lastInteractionAnchor, sentence: record.lastInteractionSentence) }
                },
                onContinueFromStop: {
                    resolveSleepRecovery()
                    guard let stop = record.stopAnchor else { return }
                    Task { await resumeSpeech(at: stop, sentence: nil) }
                },
                onRecap: {
                    resolveSleepRecovery()
                    let anchor = record.lastInteractionAnchor
                    let chapterText = listeningChapterText(
                        for: anchor,
                        matchingChapter: record.stopAnchor?.chapterIndex
                    )
                    companion = .init(
                        opening: .recap,
                        anchor: anchor,
                        usesExplicitAnchorChapterText: true,
                        explicitAnchorChapterText: chapterText
                    )
                },
                onDismiss: resolveSleepRecovery
            )
            .padding(.horizontal, 16)
            .padding(.top, 56)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func resolveSleepRecovery() {
        container.audioController.acknowledgeSleepRecovery(for: activeBook)
        withAnimation(PRMotion.fade) { session.sleepRecoveryRecord = nil }
    }

    /// 跳到锚点所在章，并从锚点句开始朗读（朗读跟随翻页，阅读位置随之定位）。
    private func resumeSpeech(at anchor: PureReadReadingAnchor, sentence: String?) async {
        if anchor.chapterIndex != session.currentIndex {
            await goChapter(anchor.chapterIndex)
        }
        let body = Self.stripImageTokensForTTS(session.chapterBody)
        let excerpt = sentence ?? PureReadAudioPlaybackController.excerpt(in: body, atCharOffset: anchor.charOffset)
        startSpeakingCurrentChapter(fromExcerpt: excerpt.isEmpty ? nil : excerpt)
    }

    private func startSpeakingCurrentChapter(fromExcerpt excerpt: String?) {
        stopAutoRead()
        session.speechStartTask?.cancel()
        // 先暂停音量键翻页，避免其持有的 .ambient 音频会话与即将启动的 .playback 朗读会话冲突
        session.volumeKeyController.update(
            enabled: prefs.volumeKeyEnabled,
            suspended: true,
            invertDirection: prefs.volumeKeyInvert
        )
        let startChapterIdx = session.currentIndex
        let startChapterTitle = currentChapter?.title ?? activeBook.name
        let fullChapterBody = Self.stripImageTokensForTTS(session.chapterBody)
        let cleanExcerpt: String? = excerpt
            .map { Self.stripImageTokensForTTS($0) }
            .flatMap { $0.isEmpty || $0.hasPrefix("🖼 点击查看插图") ? nil : $0 }
        session.speechFollowsUserPage = true

        session.speechStartTask = Task {
            let engine = container.defaultTTSEngine
            let apiKey: String?
            if let id = engine?.id {
                apiKey = await container.ttsConfigStore.loadAPIKey(forEngineId: id)
            } else {
                apiKey = nil
            }
            guard !Task.isCancelled else { return }
            container.audioController.onRequestNextChapter = nextListeningChapter
            container.audioController.onRequestPreviousChapter = {
                let baseIdx = container.audioController.currentChapterIndex ?? startChapterIdx
                let prevIdx = baseIdx - 1
                guard session.chapters.indices.contains(prevIdx) else { return nil }
                return await loadChapterPayloadForBackgroundSpeech(at: prevIdx, syncReaderIfFollowing: session.speechFollowsUserPage)
            }
            container.audioController.startReading(
                book: activeBook,
                bookTitle: activeBook.name,
                chapterTitle: startChapterTitle,
                chapterIndex: startChapterIdx,
                text: fullChapterBody,
                engine: engine,
                apiKey: apiKey,
                startingAtText: cleanExcerpt
            )
            syncVolumeKeyState()
            Toast.show(
                cleanExcerpt == nil ? "已开始朗读本章" : "已从当前位置开始朗读",
                minimumBarHeight: session.showChrome ? 248 : 0
            )
        }
    }

    // MARK: - 顶部 / 底部菜单栏

    private var chromeOverlay: AnyView {
        AnyView(
            GeometryReader { geo in
                let topInset = geo.safeAreaInsets.top
                let bottomInset = geo.safeAreaInsets.bottom

                Color.clear
                    .allowsHitTesting(false)
                    .overlay {
                        if session.showChrome {
                            // 留出左侧 24pt 给系统/侧边阻尼返回手势。
                            Color.clear
                                .contentShape(Rectangle())
                                .padding(.leading, 24)
                                .onTapGesture { session.showChrome = false }
                                .transition(.identity)
                        }
                    }
                    .overlay(alignment: .top) {
                        if session.showChrome {
                            chromeTopBar
                                .transition(PRMotion.chromeTransition(.top, safeAreaInset: topInset, reduceMotion: reduceMotion))
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if session.showChrome {
                            VStack(spacing: 0) {
                                if session.isScrubbingSlider {
                                    chromeScrubPreviewCard
                                }
                                chromeBottomBar
                            }
                            .background {
                                GeometryReader { barGeo in
                                    Color.clear
                                        .onAppear { bottomChromeHeight = barGeo.size.height }
                                        .onChange(of: barGeo.size.height) { bottomChromeHeight = $0 }
                                }
                            }
                            .transition(PRMotion.chromeTransition(.bottom, safeAreaInset: bottomInset, reduceMotion: reduceMotion))
                        }
                    }
            }
            .allowsHitTesting(session.showChrome)
        )
    }

    private var chromeTopBar: AnyView {
        let isDarkReading = (theme == .slate || theme == .oled || (theme == .system && colorScheme == .dark))

        return AnyView(HStack(spacing: 6) {
            Button { animatedExitReader() } label: {
                Image(systemName: "chevron.backward")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("返回")
            VStack(alignment: .leading, spacing: 2) {
                Text(activeBook.name)
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .lineLimit(1)
                if let title = displayedCurrentChapterTitle, !title.isEmpty {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)

            Button {
                Task { await toggleCurrentChapterBookmark() }
            } label: {
                Image(systemName: isCurrentChapterBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(isCurrentChapterBookmarked ? ReadingTheme.coral : ReadingTheme.ink)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(isCurrentChapterBookmarked ? "移除书签" : "添加书签")
            .accessibilityIdentifier("reader.bookmarkButton")

            chromeMoreMenu(isDarkReading: isDarkReading)
        }
        .foregroundStyle(ReadingTheme.ink)
        .buttonStyle(PureReadPressStyle())
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .readingChromeSurface(separator: .bottom))
    }

    private func chromeMoreMenu(isDarkReading: Bool) -> AnyView {
        AnyView(Menu {
            Button {
                session.showChrome = false
                session.showBookCoverPage = true
            } label: {
                Label("书籍封面页", systemImage: "book.closed")
            }
            Button { session.showSearchSheet = true } label: {
                Label("搜索正文", systemImage: "magnifyingglass")
            }
            Button {
                openCompanion()
            } label: {
                Label("AI 伴读", systemImage: "sparkles")
            }
            if !prefs.showAudioFloatingOrb && !hasAudioOverlayForThisBook {
                Button(action: startListeningFromPage) {
                    Label("听书", systemImage: "headphones")
                }
            }
            Button {
                session.tocActiveTab = .highlights
                session.showChrome = false
                session.showTOCDrawer = true
            } label: {
                Label("划线与笔记", systemImage: "highlighter")
            }
            Button {
                session.tocActiveTab = .bookmarks
                session.showChrome = false
                session.showTOCDrawer = true
            } label: {
                Label("书签列表", systemImage: "bookmark")
            }
            if !activeBook.isLocal {
                Button { session.showChangeSourceSheet = true } label: {
                    Label("切换书源", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            Button {
                toggleAutoRead()
            } label: {
                Label(session.isAutoReading ? "停止自动阅读" : "自动阅读", systemImage: session.isAutoReading ? "pause.circle" : "play.circle")
            }
            Button {
                session.editContentDraft = session.chapterBody
                session.showChrome = false
                session.showEditContentSheet = true
            } label: {
                Label("编辑本章正文", systemImage: "square.and.pencil")
            }
            Button {
                prefs.enableReplaceRules.toggle()
                Toast.show(prefs.enableReplaceRules ? "已开启正文净化" : "已暂停正文净化")
            } label: {
                Label(prefs.enableReplaceRules ? "暂停正文净化" : "启用正文净化", systemImage: "wand.and.stars")
            }
            Button { session.showDownloadSheet = true } label: {
                Label("离线下载管理", systemImage: "arrow.down.circle")
            }
            Button {
                Task {
                    await loadChapter(at: session.currentIndex, countReadingWords: false, refresh: !activeBook.isLocal)
                }
            } label: {
                Label("重新获取本章", systemImage: "arrow.clockwise")
            }
            Divider()
            Button {
                prefs.themeRaw = isDarkReading ? PureReadTheme.paper.rawValue : PureReadTheme.slate.rawValue
            } label: {
                Label(isDarkReading ? "切换为日间" : "切换为夜间", systemImage: isDarkReading ? "sun.max" : "moon")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("更多阅读选项"))
    }

    private var chromeScrubPreviewCard: AnyView {
        let totalCh = max(1, session.chapters.count)
        let previewIdx = session.scrubbingChapterIndex ?? session.currentIndex
        let previewTitle = session.chapters.indices.contains(previewIdx)
            ? applyTitleReplaceRules(session.chapters[previewIdx].title)
            : (displayedCurrentChapterTitle ?? "")
        return AnyView(VStack(spacing: 3) {
            if session.scrubCurrentChapterMode && pageMode.isPaginated && !session.pages.isEmpty {
                let pagePct = Int((Double(session.currentPageIndex + 1) / Double(max(1, session.pages.count)) * 100).rounded())
                Text("本章 \(pagePct)% · 第 \(session.currentPageIndex + 1)/\(session.pages.count) 页")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)
            } else {
                Text("第 \(previewIdx + 1) / \(totalCh) 章 · \(previewTitle)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(1)
                Text("松手跳转到该章节开头")
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ReadingTheme.separator, lineWidth: 0.5)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 10))
    }

    private var chromeSpeechControlSection: AnyView {
        let audio = container.audioController
        let ambientKind = AmbientNoisePlayer.shared.kind
        let timerTitle: String = {
            if audio.stopAfterCurrentChapter { return "本章末" }
            if let mins = audio.sleepMinutesRemaining { return "\(mins)分" }
            return "定时"
        }()
        let columnCount = typeSize >= .xxLarge && horizontalSizeClass != .regular ? 3 : 6
        return AnyView(VStack(spacing: PRSpacing.xs) {
            if let err = audio.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusWarning)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(2)
                    Spacer()
                    Button("重试朗读") {
                        audio.seekToSegment(audio.currentSegmentIndex)
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, PRSpacing.sm)
                .padding(.vertical, PRSpacing.xs)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
            }

            let firstRow = HStack(spacing: 0) {
                PureReadSpeechTool(label: "倍速") {
                    Text(String(format: "%.1f×", audio.speechRate))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                } action: { session.showQuickRateSheet = true }

                PureReadSpeechTool(label: timerTitle) {
                    Image(systemName: "timer")
                } action: { session.showQuickTimerSheet = true }

                PureReadSpeechTool(label: ambientKind == .off ? "氛围" : ambientKind.title) {
                    Image(systemName: ambientKind == .off ? "cloud.rain" : "cloud.rain.fill")
                } action: { session.showQuickAmbientSheet = true }
            }
            let secondRow = HStack(spacing: 0) {
                PureReadSpeechModeButton(audio: audio, book: activeBook, isPresented: $session.showQuickSpeechLevels, presentsSheet: false)

                PureReadSpeechTool(label: "沉浸听书") {
                    Image(systemName: "waveform.circle")
                } action: { session.showAudioSheet = true }

                PureReadSpeechTool(label: "朗读设置") {
                    Image(systemName: "slider.horizontal.3")
                } action: { session.showQuickTTSSettingsSheet = true }
            }

            if columnCount == 3 {
                VStack(spacing: PRSpacing.xs) {
                    firstRow
                    secondRow
                }
            } else {
                HStack(spacing: 0) {
                    firstRow
                    secondRow
                }
            }
        })
    }

    private var chromeBottomBar: AnyView {
        let totalCh = max(1, session.chapters.count)
        let displayChapterIdx = session.scrubbingChapterIndex ?? session.currentIndex
        let showSpeechRow = hasAudioOverlayForThisBook || container.audioController.lastError != nil

        return AnyView(VStack(spacing: 12) {
            if showSpeechRow {
                chromeSpeechControlSection
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
            }

            HStack(spacing: 8) {
                Text("第 \(displayChapterIdx + 1) / \(totalCh) 章")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
                if pageMode.isPaginated && session.pages.count > 1 {
                    Button {
                        session.scrubCurrentChapterMode.toggle()
                    } label: {
                        Text(session.scrubCurrentChapterMode ? "本章进度" : "全书进度")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(ReadingTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(PureReadPressStyle())
                }
            }

            chromeBottomProgressSliderRow

            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)

            chromeBottomActionGrid
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .readingChromeSurface(separator: .top))
    }

    private var chromeBottomProgressSliderRow: AnyView {
        AnyView(
            HStack(spacing: 10) {
                Button {
                    Task { await goChapter(session.currentIndex - 1) }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .disabled(session.currentIndex <= 0)

                if session.scrubCurrentChapterMode && pageMode.isPaginated && session.pages.count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(session.currentPageIndex) },
                            set: { session.currentPageIndex = Int($0.rounded()) }
                        ),
                        in: 0...Double(max(1, session.pages.count - 1)),
                        step: 1
                    ) { editing in
                        session.isScrubbingSlider = editing
                    }
                    .tint(ReadingTheme.accent)
                } else if session.chapters.count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(session.scrubbingChapterIndex ?? session.currentIndex) },
                            set: { session.scrubbingChapterIndex = Int($0.rounded()) }
                        ),
                        in: 0...Double(session.chapters.count - 1),
                        step: 1
                    ) { editing in
                        session.isScrubbingSlider = editing
                        if !editing {
                            let target = session.scrubbingChapterIndex ?? session.currentIndex
                            session.scrubbingChapterIndex = nil
                            if target != session.currentIndex {
                                recordReturnPointIfNeeded(targetChapterIndex: target)
                                Task { await loadChapter(at: target) }
                            }
                        }
                    }
                    .tint(ReadingTheme.accent)
                } else {
                    ProgressView(value: 1).tint(ReadingTheme.accent)
                }

                Button {
                    Task { await goChapter(session.currentIndex + 1) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .disabled(session.currentIndex + 1 >= session.chapters.count)
            }
            .foregroundStyle(ReadingTheme.ink)
            .buttonStyle(PureReadPressStyle())
        )
    }

    private var chromeBottomActionGrid: AnyView {
        let audio = container.audioController
        let speechMode = bookSpeechSettings.mode
        let digestActive = speechMode != .full
        let digestTitle = digestActive ? speechMode.title : "精读"
        let digestLoading = isViewingSpokenChapter ? audio.isLoadingSpeechMarks : session.isLoadingReadingSpeechMarks
        return AnyView(
            HStack(spacing: 0) {
                toolbarButton(title: "目录", icon: "list.bullet") {
                    session.tocActiveTab = .catalog
                    withAnimation(chromeMotion) {
                        session.showChrome = false
                        session.showTOCDrawer = true
                    }
                }
                if !activeBook.isLocal {
                    toolbarButton(title: "换源", icon: "arrow.triangle.2.circlepath") {
                        session.showChangeSourceSheet = true
                    }
                    .accessibilityIdentifier("reader.changeSourceButton")
                } else {
                    toolbarButton(title: "搜索正文", icon: "magnifyingglass") {
                        session.showSearchSheet = true
                    }
                }
                toolbarButton(
                    title: digestTitle,
                    icon: digestActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                    showsProgress: digestLoading,
                    highlighted: digestActive
                ) {
                    session.showQuickSpeechLevels = true
                }
                .accessibilityLabel("AI 精读")
                .accessibilityValue(speechMode.title)
                .accessibilityIdentifier("reader.digestButton")
                toolbarButton(title: "AI 伴读", icon: "sparkles", showsProgress: companionToolbarStatus != nil) {
                    openCompanion()
                }
                .accessibilityValue(companionToolbarStatus ?? "")
                .accessibilityIdentifier("reader.aiButton")
                toolbarButton(title: "设置", icon: "gearshape") {
                    session.showChrome = false
                    session.showMoreSettings = false
                    session.showSettingsSheet = true
                }
            }
        )
    }

    private var companionToolbarStatus: String? {
        if session.companionAnswerRunning { return "正在回答" }
        if isCompanionAnalyzing { return "正在分析章节" }
        return nil
    }

    private func startListeningFromPage() {
        stopAutoRead()
        startSpeakingCurrentChapter(fromExcerpt: currentPageFirstReadableSnippet)
    }

    private func toolbarButton(
        title: String,
        icon: String,
        showsProgress: Bool = false,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if showsProgress && !reduceMotion {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: showsProgress ? "hourglass" : icon)
                    }
                }
                .font(.system(size: 19, weight: .regular))
                .frame(height: 22)
                .accessibilityHidden(true)
                .animation(PRMotion.quickFade, value: showsProgress)
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(highlighted ? ReadingTheme.accent : ReadingTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(PureReadPressStyle())
    }

    // MARK: - 左侧全高边缘抽屉目录（目录 / 书签 / 划线 + 筛选菜单 + 离线下载）

    private var tocDrawerOverlay: AnyView {
        AnyView(
            GeometryReader { geo in
                let drawerWidth: CGFloat = horizontalSizeClass == .regular
                    ? min(420, geo.size.width * 0.52)
                    : geo.size.width * 0.84
                PRSideDrawer(
                    isPresented: $session.showTOCDrawer,
                    width: drawerWidth,
                    hasSwipeActions: session.tocActiveTab != .catalog
                ) {
                    let safeInsets = Self.windowSafeAreaInsets
                    ScrollViewReader { proxy in
                        VStack(spacing: 0) {
                            tocDrawerHeader(topInset: max(PRSpacing.md, safeInsets.top + PRSpacing.xs))

                            if session.tocActiveTab == .catalog {
                                tocCatalogTabContent(proxy: proxy)
                            } else if session.tocActiveTab == .bookmarks {
                                tocBookmarksTabContent
                            } else {
                                tocHighlightsTabContent
                            }
                        }
                        .padding(.bottom, max(PRSpacing.md, safeInsets.bottom + PRSpacing.xs))
                    }
                    .frame(width: drawerWidth, height: geo.size.height)
                    .background(ReadingTheme.canvas)
                    .clipShape(PureReadTrailingRoundedRect(radius: PRRadius.card))
                    .shadow(color: .black.opacity(0.08), radius: 8, x: 2)
                }
            }
            .ignoresSafeArea(edges: .vertical)
        )
    }

    private func tocDrawerHeader(topInset: CGFloat) -> AnyView {
        AnyView(
            VStack(spacing: 0) {
                // 顶部三标签分栏 + 圆形关闭按钮
                HStack(spacing: PRSpacing.xs) {
                    Picker("抽屉标签", selection: $session.tocActiveTab) {
                        ForEach(TOCDrawerTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    Button {
                        session.showTOCDrawer = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .frame(width: 30, height: 30)
                            .background(ReadingTheme.flatCard, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭目录")
                }
                .padding(.horizontal, PRSpacing.md)
                .padding(.top, topInset)
                .padding(.bottom, PRSpacing.sm)

                // 书名与章数概览
                HStack(alignment: .firstTextBaseline) {
                    Text(activeBook.name)
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("共 \(session.chapters.count) 章")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .padding(.horizontal, PRSpacing.md)
                .padding(.bottom, PRSpacing.xs)
            }
        )
    }

    private func tocCatalogTabContent(proxy: ScrollViewProxy) -> AnyView {
        let chapters = filteredTOCChapters
        let hasFilters = !session.tocSearch.isEmpty || session.tocReadFilter != .all || session.tocOfflineFilter != .all
        return AnyView(
            VStack(spacing: 0) {
                // 全宽胶囊搜索栏
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .accessibilityHidden(true)
                    TextField("搜索章节标题", text: $session.tocSearch)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !session.tocSearch.isEmpty {
                        Button { session.tocSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, PRSpacing.sm)
                .frame(minHeight: 44)
                .background(ReadingTheme.flatCard, in: Capsule())
                .padding(.horizontal, PRSpacing.md)
                .padding(.bottom, PRSpacing.xs)

                let separateFilter = typeSize >= .xxLarge || (session.tocReadFilter != .all && session.tocOfflineFilter != .all)
                HStack(spacing: PRSpacing.xxs) {
                    Button {
                        proxy.scrollTo(session.currentIndex, anchor: .center)
                    } label: {
                        Text("当前").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }

                    if let latestIdx = session.chapters.lastIndex(where: { !$0.isVolume }) {
                        Button {
                            proxy.scrollTo(latestIdx, anchor: .bottom)
                        } label: {
                            Text("最新").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                    }

                    if !separateFilter { tocFilterMenu }
                    Spacer(minLength: 0)

                    Button {
                        session.tocReversed.toggle()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(session.tocReversed ? "正序排列" : "倒序排列")

                    Button {
                        session.showDownloadSheet = true
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("离线下载")
                }
                .buttonStyle(PureReadPressStyle())
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ReadingTheme.ink)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .padding(.horizontal, PRSpacing.sm)

                if separateFilter {
                    tocFilterMenu
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PRSpacing.md)
                }

                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)

                List(chapters) { chapter in
                    let isCurrent = chapter.index == session.currentIndex
                    let isRead = session.readIndices.contains(chapter.index)
                    let isDownloaded = session.downloadedIndices.contains(chapter.index)
                    let isCollapsed = session.collapsedVolumeIndices.contains(chapter.index)
                    Button {
                        if chapter.isVolume {
                            withAnimation(PRMotion.snappy) {
                                if isCollapsed {
                                    session.collapsedVolumeIndices.remove(chapter.index)
                                } else {
                                    session.collapsedVolumeIndices.insert(chapter.index)
                                }
                            }
                        } else {
                            recordReturnPointIfNeeded(targetChapterIndex: chapter.index)
                            session.showTOCDrawer = false
                            Task { await loadChapter(at: chapter.index) }
                        }
                    } label: {
                        let epubIndent = chapter.isVolume
                            ? 0
                            : CGFloat(min(3, session.epubExtras[chapter.index]?.indentLevel ?? 0)) * 12
                        HStack(spacing: 10) {
                            if chapter.isVolume {
                                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(applyTitleReplaceRules(chapter.title))
                                    .font(chapter.isVolume ? .caption.weight(.bold) : (isCurrent ? .subheadline.weight(.semibold) : .subheadline))
                                    .foregroundStyle(chapter.isVolume ? ReadingTheme.secondaryInk : (isCurrent ? ReadingTheme.accent : (isRead ? ReadingTheme.secondaryInk : ReadingTheme.ink)))
                                    .lineLimit(1)
                                if !chapter.isVolume {
                                    Text(readBadgeLabel(for: chapter.index))
                                        .font(.caption2)
                                        .foregroundStyle(isCurrent ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                                }
                            }
                            Spacer(minLength: 8)
                            if !chapter.isVolume, isDownloaded {
                                Label("已下载", systemImage: "checkmark.circle")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                        }
                        .padding(.leading, epubIndent)
                        .padding(.vertical, 3)
                    }
                    .listRowBackground(chapter.isVolume ? ReadingTheme.flatCard.opacity(0.6) : (isCurrent ? ReadingTheme.flatCard : Color.clear))
                    .id(chapter.index)
                }
                .listStyle(.plain)
                .overlay {
                    if chapters.isEmpty {
                        VStack(spacing: 8) {
                            Text(hasFilters ? "没有符合条件的章节" : "暂无章节")
                                .font(.subheadline)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            if hasFilters {
                                Button("清除筛选") {
                                    session.tocSearch = ""
                                    session.tocReadFilter = .all
                                    session.tocOfflineFilter = .all
                                }
                                .readingSecondaryButtonStyle()
                            }
                        }
                        .padding(16)
                    }
                }
                .onAppear {
                    proxy.scrollTo(session.currentIndex, anchor: .center)
                }
            }
        )
    }

    private var tocBookmarksTabContent: AnyView {
        AnyView(
            VStack(spacing: 0) {
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                if session.tocBookmarks.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "bookmark")
                            .font(.title2)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                        Text("暂无书签")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("点击阅读顶栏右上角书签图标即可收藏当前章节位置")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Spacer()
                    }
                } else {
                    List {
                        ForEach(session.tocBookmarks) { item in
                            Button {
                                recordReturnPointIfNeeded(targetChapterIndex: item.chapterIndex)
                                session.showTOCDrawer = false
                                Task {
                                    if item.chapterIndex != session.currentIndex || session.pages.isEmpty {
                                        await loadChapter(at: item.chapterIndex)
                                    }
                                    guard session.currentIndex == item.chapterIndex else { return }
                                    jumpToInChapterPosition(pageIndex: item.chapterPosition)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.chapterTitle)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                    Text(item.excerpt.isEmpty ? item.chapterTitle : item.excerpt)
                                        .font(.subheadline)
                                        .foregroundStyle(ReadingTheme.ink)
                                        .lineLimit(2)
                                }
                                .padding(.vertical, 3)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task {
                                        try? await container.libraryStore.deleteBookmark(id: item.id)
                                        await reloadTOCHighlights()
                                    }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
        )
    }

    private var tocHighlightsTabContent: AnyView {
        AnyView(
            VStack(spacing: 0) {
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                if session.tocHighlights.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "highlighter")
                            .font(.title2)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                        Text("暂无划线与笔记")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("长按或拖动选中正文即可添加彩色划线与想法")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Spacer()
                    }
                } else {
                    List {
                        ForEach(session.tocHighlights) { item in
                            Button {
                                recordReturnPointIfNeeded(targetChapterIndex: item.chapterIndex)
                                session.showTOCDrawer = false
                                Task {
                                    if item.chapterIndex != session.currentIndex || session.pages.isEmpty {
                                        await loadChapter(at: item.chapterIndex)
                                    }
                                    guard session.currentIndex == item.chapterIndex else { return }
                                    if let resolved = PureReadPaginator.resolveHighlightRange(
                                        quote: item.quote,
                                        startOffset: item.startOffset,
                                        length: item.length,
                                        prefix: item.prefix,
                                        suffix: item.suffix,
                                        in: session.chapterLayoutText
                                    ) {
                                        jumpToInChapterPosition(pageIndex: 0, utf16Offset: resolved.location)
                                    } else {
                                        let probe = String(item.quote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
                                        if !probe.isEmpty, let pageIdx = session.pages.firstIndex(where: { $0.text.contains(probe) }) {
                                            jumpToInChapterPosition(pageIndex: pageIdx)
                                        }
                                    }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.chapterTitle)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                    Text(item.quote)
                                        .font(.subheadline)
                                        .foregroundStyle(ReadingTheme.ink)
                                        .lineLimit(2)
                                    if !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text(item.note)
                                            .font(.caption)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task {
                                        try? await container.highlightStore.delete(id: item.id, bookUrl: item.bookUrl)
                                        await reloadTOCHighlights()
                                    }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
        )
    }

    private var tocFilterMenu: some View {
        Menu {
            Section("阅读状态") {
                ForEach(TOCReadFilter.allCases) { f in
                    Button {
                        session.tocReadFilter = f
                    } label: {
                        if session.tocReadFilter == f {
                            Label(f.rawValue, systemImage: "checkmark")
                        } else {
                            Text(f.rawValue)
                        }
                    }
                }
            }
            Section("离线状态") {
                ForEach(TOCOfflineFilter.allCases) { f in
                    Button {
                        session.tocOfflineFilter = f
                    } label: {
                        if session.tocOfflineFilter == f {
                            Label(f.rawValue, systemImage: "checkmark")
                        } else {
                            Text(f.rawValue)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: PRSpacing.xxs) {
                Text(tocFilterMenuTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .foregroundStyle(ReadingTheme.ink)
            .padding(.horizontal, PRSpacing.xs)
            .padding(.vertical, PRSpacing.xxs)
            .background(ReadingTheme.flatCard, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("toc.filterMenu")
    }

    private var tocFilterMenuTitle: String {
        if session.tocReadFilter == .all && session.tocOfflineFilter == .all { return "全部章节" }
        var parts: [String] = []
        if session.tocReadFilter != .all { parts.append(session.tocReadFilter.rawValue) }
        if session.tocOfflineFilter != .all { parts.append(session.tocOfflineFilter.rawValue) }
        return parts.joined(separator: " · ")
    }

    private func reloadTOCHighlights() async {
        let bookURL = activeBook.bookUrl
        async let highlights = container.highlightStore.highlights(forBookUrl: bookURL)
        async let bookmarks = container.libraryStore.loadBookmarks(bookUrl: bookURL)
        let loadedHighlights = (try? await highlights) ?? []
        let loadedBookmarks = (try? await bookmarks) ?? []
        guard !Task.isCancelled, activeBook.bookUrl == bookURL else { return }
        session.tocHighlights = loadedHighlights.sorted { $0.updatedAt > $1.updatedAt }
        session.tocBookmarks = loadedBookmarks
    }

    private func recordReturnPointIfNeeded(targetChapterIndex: Int) {
        guard targetChapterIndex != session.currentIndex else { return }
        if hasAudioOverlayForThisBook {
            session.speechFollowsUserPage = false
            session.returnPoint = nil
            return
        }
        let anchor = captureCurrentLayoutPositionAnchor()
        session.returnPoint = (
            chapterIndex: session.currentIndex,
            title: displayedCurrentChapterTitle ?? "第 \(session.currentIndex + 1) 章",
            pageIndex: session.currentPageIndex,
            utf16Offset: anchor?.utf16Offset
        )
    }

    private func readBadgeLabel(for index: Int) -> String {
        if index == session.currentIndex { return "正在阅读" }
        if session.readIndices.contains(index) { return "已读" }
        return "未读"
    }

    private var filteredTOCChapters: [PureReadChapter] {
        let q = session.tocSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        var visible: [PureReadChapter] = []
        var activeVolumeCollapsed = false
        for ch in session.chapters {
            if ch.isVolume {
                activeVolumeCollapsed = session.collapsedVolumeIndices.contains(ch.index)
                if q.isEmpty || ch.title.localizedCaseInsensitiveContains(q) || applyTitleReplaceRules(ch.title).localizedCaseInsensitiveContains(q) {
                    visible.append(ch)
                }
                continue
            }
            if activeVolumeCollapsed && q.isEmpty { continue }
            visible.append(ch)
        }

        var list = session.tocReversed ? Array(visible.reversed()) : visible
        if !q.isEmpty {
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(q)
                    || applyTitleReplaceRules($0.title).localizedCaseInsensitiveContains(q)
            }
        }
        switch session.tocReadFilter {
        case .all: break
        case .reading: list = list.filter { $0.index == session.currentIndex }
        case .read: list = list.filter { session.readIndices.contains($0.index) }
        case .unread: list = list.filter { $0.index != session.currentIndex && !session.readIndices.contains($0.index) }
        }
        switch session.tocOfflineFilter {
        case .all: break
        case .downloaded: list = list.filter { session.downloadedIndices.contains($0.index) }
        case .available: list = list.filter { !$0.isVolume && !session.downloadedIndices.contains($0.index) }
        }
        return list
    }

    // MARK: - 阅读设置（页内浮动底板：拖动任意滑块即淡隐面板实时预览真实书页）

    private var settingsPanelOverlay: AnyView {
        let isPreviewing = session.activePreviewSlider != nil
        return AnyView(
            GeometryReader { geo in
                let maxPanelHeight = geo.size.height * (session.showMoreSettings ? 0.68 : 0.56)
                ZStack(alignment: .bottom) {
                    // 轻遮罩：拖动滑块实时预览时完全透明，100% 露出背后真实书页
                    Color.black
                        .opacity(isPreviewing ? 0.0 : 0.24)
                        .ignoresSafeArea()
                        .allowsHitTesting(!isPreviewing)
                        .onTapGesture {
                            withAnimation(PRMotion.standard) {
                                session.showSettingsSheet = false
                                session.activePreviewSlider = nil
                                session.settingsSheetDragOffset = 0
                            }
                        }

                    VStack(spacing: 10) {
                        if let badge = activeSliderBadgeText {
                            Text(badge)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(ReadingTheme.onAccent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(ReadingTheme.accentFill, in: Capsule())
                                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        }

                        VStack(spacing: 0) {
                            // 顶部拖拽抓手（下拉关闭面板）
                            Capsule()
                                .fill(ReadingTheme.separator)
                                .frame(width: 36, height: 4)
                                .padding(.top, 9)
                                .padding(.bottom, 2)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 8)
                                        .onChanged { value in
                                            if value.translation.height > 0 {
                                                session.settingsSheetDragOffset = value.translation.height
                                            }
                                        }
                                        .onEnded { value in
                                            if value.translation.height > 80 || value.predictedEndTranslation.height > 180 {
                                                withAnimation(PRMotion.standard) {
                                                    session.showSettingsSheet = false
                                                    session.activePreviewSlider = nil
                                                    session.settingsSheetDragOffset = 0
                                                }
                                            } else {
                                                withAnimation(PRMotion.snappy) {
                                                    session.settingsSheetDragOffset = 0
                                                }
                                            }
                                        }
                                )

                            if session.showMoreSettings {
                                moreSettingsContent
                            } else {
                                quickSettingsContent
                            }
                        }
                        .frame(maxWidth: horizontalSizeClass == .regular ? 540 : .infinity)
                        .frame(maxHeight: maxPanelHeight)
                        .background(ReadingTheme.canvas.opacity(isPreviewing ? 0.10 : 0.98))
                        .clipShape(PureReadTopRoundedRect(radius: 22))
                        .overlay {
                            PureReadTopRoundedRect(radius: 22)
                                .stroke(ReadingTheme.separator.opacity(isPreviewing ? 0.16 : 0.5), lineWidth: 0.5)
                        }
                        .shadow(color: .black.opacity(isPreviewing ? 0.0 : 0.18), radius: 20, y: -4)
                        .opacity(isPreviewing ? 0.16 : 1.0)
                        .modifier(PureReadSettingsSheetDragOffsetModifier(motion: session.motion))
                    }
                    .animation(PRMotion.snappy, value: isPreviewing)

                    PureReadDampedEdgeBackOverlay(
                        enabled: PureReadEdgeBackSettings.isEnabled && !isPreviewing,
                        allowRightEdge: PureReadEdgeBackSettings.allowBothSides
                    ) {
                        withAnimation(PRMotion.standard) {
                            if session.showMoreSettings {
                                session.showMoreSettings = false
                            } else {
                                session.showSettingsSheet = false
                                session.activePreviewSlider = nil
                                session.settingsSheetDragOffset = 0
                            }
                        }
                    }
                    .ignoresSafeArea()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var quickSettingsContent: AnyView {
        AnyView(
            VStack(spacing: 0) {
                HStack {
                    Text("阅读设置")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Button("完成") {
                        withAnimation(PRMotion.standard) {
                            session.showSettingsSheet = false
                            session.activePreviewSlider = nil
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 10)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        quickSettingsBrightnessAndFontCards
                        quickSettingsThemeAndPagingCards
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, max(26, Self.windowSafeAreaInsets.bottom + 14))
                }
            }
        )
    }

    private var quickSettingsBrightnessAndFontCards: AnyView {
        AnyView(
            VStack(spacing: 12) {
                // 1. 亮度调节（含超暗微光连续区段，固定标题行避免拖动跳变）+ 内联跟随系统开关
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Text("亮度")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        if isExtraDimActive {
                            Text("超暗 -\(Int(round(min(0.72, prefs.extraDimOpacity) * 100)))%")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(ReadingTheme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(ReadingTheme.accentSoft, in: Capsule())
                            Text("12h 自动复原")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                                .lineLimit(1)
                        } else {
                            Text("\(Int((prefs.useSystemBrightness ? Double(UIScreen.main.brightness) : prefs.manualBrightness) * 100))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            Text("· 刻度左侧为超暗")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(height: 20)

                    HStack(spacing: 10) {
                        Image(systemName: isExtraDimActive ? "moon.zzz" : "sun.min")
                            .font(.subheadline)
                            .foregroundStyle(isExtraDimActive ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                            .frame(width: 18)
                        unifiedBrightnessSlider
                        Image(systemName: "sun.max")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)

                        Button {
                            prefs.useSystemBrightness.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                if prefs.useSystemBrightness {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                Text("系统")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(prefs.useSystemBrightness ? ReadingTheme.onAccent : ReadingTheme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                prefs.useSystemBrightness ? ReadingTheme.accentFill : ReadingTheme.canvas,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // 2. 字号快捷调节 + 字体快速切换
                HStack(spacing: 8) {
                    Text("字号")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .frame(width: 38, alignment: .leading)

                    Button {
                        prefs.fontSize = max(12, prefs.fontSize - 1)
                    } label: {
                        Text("A−")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(ReadingTheme.canvas, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Text("\(Int(prefs.fontSize))")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ReadingTheme.ink)
                        .frame(width: 30)

                    Button {
                        prefs.fontSize = min(40, prefs.fontSize + 1)
                    } label: {
                        Text("A+")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(ReadingTheme.canvas, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        let _ = session.customFontsRevision
                        ForEach(PureReadReaderFont.allCases) { f in
                            Button {
                                prefs.readerFontName = f.rawValue
                            } label: {
                                if prefs.readerFontName == f.rawValue {
                                    Label(f.displayName, systemImage: "checkmark")
                                } else {
                                    Text(f.displayName)
                                }
                            }
                        }
                        let customFonts = PureReadFontManager.shared.customFonts
                        if !customFonts.isEmpty {
                            Divider()
                            ForEach(customFonts) { cf in
                                Button {
                                    prefs.readerFontName = cf.postScriptName
                                } label: {
                                    if prefs.readerFontName == cf.postScriptName {
                                        Label(cf.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(cf.displayName)
                                    }
                                }
                            }
                        }
                        Divider()
                        Button {
                            session.showCustomFontImporter = true
                        } label: {
                            Label("导入字体 (.ttf / .otf)…", systemImage: "plus.circle")
                        }
                    } label: {
                        let _ = session.customFontsRevision
                        Text(PureReadReaderFont.displayName(for: prefs.readerFontName))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(ReadingTheme.canvas, in: Capsule())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        )
    }

    private var quickSettingsThemeAndPagingCards: AnyView {
        AnyView(
            VStack(spacing: 12) {
                // 3. 圆形主题色板 + 纸张纹理
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(PureReadTheme.allCases) { item in
                            let selected = theme == item
                            Button {
                                prefs.themeRaw = item.rawValue
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack {
                                        Circle()
                                            .fill(item.backgroundColor)
                                            .frame(width: 38, height: 38)
                                            .overlay {
                                                Circle().strokeBorder(
                                                    selected ? ReadingTheme.accent : Color.primary.opacity(0.24),
                                                    lineWidth: selected ? 2.2 : 0.9
                                                )
                                            }
                                        if item == .system {
                                            Image(systemName: "circle.lefthalf.filled")
                                                .font(.footnote)
                                                .foregroundStyle(item.textColor)
                                        } else if selected {
                                            Image(systemName: "checkmark")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(item.textColor)
                                        }
                                    }
                                    Text(item == .oled ? "纯黑" : (item == .system ? "自动" : item.rawValue))
                                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        ForEach(PureReadPaperTexture.allCases) { tex in
                            let active = paperTexture == tex
                            let chipTextColor: Color = tex == .none
                                ? (active ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                : Color(red: 0.16, green: 0.14, blue: 0.12)
                            Button {
                                prefs.paperTextureRaw = tex.rawValue
                            } label: {
                                Text(tex.rawValue)
                                    .font(.caption.weight(active ? .semibold : .medium))
                                    .foregroundStyle(chipTextColor)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(
                                        tex == .none ? ReadingTheme.canvas : tex.tintColor,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(
                                                active ? ReadingTheme.accent : Color.primary.opacity(0.16),
                                                lineWidth: active ? 1.8 : 0.7
                                            )
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // 4. 翻页方式分段条
                HStack(spacing: 10) {
                    Text("翻页")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                    Picker("翻页方式", selection: $prefs.pageModeRaw) {
                        ForEach(PureReadPageMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                // 5. 精简底行：小巧自动阅读图标入口 + 更多设置入口（间距/边距/中英文自动间距统一收拢进更多设置）
                HStack(spacing: 10) {
                    Button {
                        session.showSettingsSheet = false
                        session.showChrome = false
                        toggleAutoRead()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: session.isAutoReading ? "stop.circle.fill" : "play.circle")
                                .font(.system(size: 16, weight: .medium))
                            Text(session.isAutoReading ? "停止自动" : "自动阅读")
                                .font(.subheadline.weight(.medium))
                        }
                        .foregroundStyle(session.isAutoReading ? .red : ReadingTheme.ink)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        session.settingsTab = .text
                        withAnimation(PRMotion.standard) {
                            session.showMoreSettings = true
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("更多设置")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("排版 · 页眉页脚")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                        }
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reader.moreSettingsButton")
                }
            }
        )
    }

    private var moreSettingsContent: AnyView {
        AnyView(
            VStack(spacing: 0) {
                HStack {
                    Button {
                        withAnimation(PRMotion.standard) {
                            session.showMoreSettings = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.subheadline.weight(.semibold))
                            Text("返回")
                                .font(.subheadline)
                        }
                        .foregroundStyle(ReadingTheme.ink)
                    }
                    .buttonStyle(.plain)

                    Spacer()
                    Text("更多设置")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()

                    Button("重置") {
                        prefs.resetTypographyDefaults()
                        Toast.show("已恢复默认排版设置")
                    }
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 10)

                Picker("设置分类", selection: $session.settingsTab) {
                    ForEach(ReaderSettingsTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        switch session.settingsTab {
                        case .text:
                            moreSettingsTextTab
                        case .layout:
                            moreSettingsLayoutTab
                        case .appearance:
                            moreSettingsAppearanceTab
                        case .paging:
                            moreSettingsPagingTab
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, max(24, Self.windowSafeAreaInsets.bottom + 12))
                }
            }
        )
    }

    private var moreSettingsTextTab: AnyView {
        AnyView(
            VStack(spacing: 12) {
                moreSettingsTextBasicCard
                moreSettingsTextDetailsCard
                moreSettingsTextTitleCard
            }
        )
    }

    private var moreSettingsTextBasicCard: AnyView {
        AnyView(
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Text("字号")
                        .font(.subheadline)
                        .frame(width: 56, alignment: .leading)
                    Button { prefs.fontSize = max(12, prefs.fontSize - 1) } label: {
                        Text("A−")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(ReadingTheme.canvas, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Text("\(Int(prefs.fontSize))")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(width: 34)
                    Button { prefs.fontSize = min(40, prefs.fontSize + 1) } label: {
                        Text("A+")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(ReadingTheme.canvas, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Divider()
                HStack {
                    Text("行间距").font(.subheadline).frame(width: 56, alignment: .leading)
                    Slider(value: $prefs.lineSpacing, in: 0...40, step: 1) { editing in
                        session.activePreviewSlider = editing ? .lineSpacing : nil
                    }.tint(ReadingTheme.accent)
                    Text("\(Int(prefs.lineSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                }
                Divider()
                HStack {
                    Text("段间距").font(.subheadline).frame(width: 56, alignment: .leading)
                    Slider(value: $prefs.paragraphSpacing, in: 0...40, step: 1) { editing in
                        session.activePreviewSlider = editing ? .paragraphSpacing : nil
                    }.tint(ReadingTheme.accent)
                    Text("\(Int(prefs.paragraphSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                }
            }
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
    }

    private var moreSettingsTextDetailsCard: AnyView {
        AnyView(
            DisclosureGroup("字体与段落", isExpanded: $session.showParagraphDetails) {
                VStack(spacing: 12) {
                    Divider().padding(.top, 6)
                    HStack(spacing: 10) {
                        Text("字体").font(.subheadline).frame(width: 56, alignment: .leading)
                        Spacer()
                        let _ = session.customFontsRevision
                        Menu {
                            ForEach(PureReadReaderFont.allCases) { f in
                                Button {
                                    prefs.readerFontName = f.rawValue
                                } label: {
                                    if prefs.readerFontName == f.rawValue {
                                        Label(f.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(f.displayName)
                                    }
                                }
                            }
                            let customFonts = PureReadFontManager.shared.customFonts
                            if !customFonts.isEmpty {
                                Divider()
                                ForEach(customFonts) { cf in
                                    Button {
                                        prefs.readerFontName = cf.postScriptName
                                    } label: {
                                        if prefs.readerFontName == cf.postScriptName {
                                            Label(cf.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(cf.displayName)
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button {
                                session.showCustomFontImporter = true
                            } label: {
                                Label("导入本地字体 (.ttf / .otf)…", systemImage: "folder.badge.plus")
                            }
                            if PureReadReaderFont(rawValue: prefs.readerFontName) == nil,
                               !prefs.readerFontName.isEmpty {
                                Button(role: .destructive) {
                                    let removing = prefs.readerFontName
                                    prefs.readerFontName = ""
                                    PureReadFontManager.shared.deleteCustomFont(postScriptName: removing)
                                    Toast.show("已移除自定义字体")
                                } label: {
                                    Label("删除当前自定义字体", systemImage: "trash")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(PureReadReaderFont.displayName(for: prefs.readerFontName))
                                    .font(.subheadline)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                            }
                            .foregroundStyle(ReadingTheme.accent)
                        }
                    }
                    Divider()
                    HStack {
                        Text("字重").font(.subheadline).frame(width: 56, alignment: .leading)
                        Picker("字重", selection: $prefs.fontWeightMode) {
                            Text("细体").tag(-1)
                            Text("正常").tag(0)
                            Text("粗体").tag(1)
                        }
                        .pickerStyle(.segmented)
                    }
                    Divider()
                    HStack {
                        Text("字间距").font(.subheadline).frame(width: 56, alignment: .leading)
                        Slider(value: $prefs.letterSpacing, in: -2.0...6.0, step: 0.5) { editing in
                            session.activePreviewSlider = editing ? .letterSpacing : nil
                        }.tint(ReadingTheme.accent)
                        Text(String(format: "%.1f", prefs.letterSpacing)).font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 32, alignment: .trailing)
                    }
                    Divider()
                    HStack {
                        Text("下划线").font(.subheadline).frame(width: 56, alignment: .leading)
                        Picker("下划线", selection: $prefs.underlineMode) {
                            Text("关闭").tag(0)
                            Text("实线").tag(1)
                            Text("虚线").tag(2)
                        }
                        .pickerStyle(.segmented)
                    }
                    Divider()
                    Toggle("首行缩进（两字符）", isOn: $prefs.paragraphIndent)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                    Divider()
                    Toggle("正文两端对齐", isOn: $prefs.justifiedText)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                    Divider()
                    Toggle("中英文自动间距", isOn: $prefs.cjkAutoSpacing)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                    Divider()
                    Toggle("显示段评角标", isOn: $prefs.showParagraphComments)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                        .onChange(of: prefs.showParagraphComments) { enabled in
                            if enabled {
                                loadParagraphCommentSummaryIfNeeded()
                            } else {
                                session.paraCommentLoadTask?.cancel()
                                session.paraCommentLoadTask = nil
                                session.chapterParaCommentSummary = nil
                            }
                        }
                    if !activeBook.isLocal,
                       let chSummary = session.chapterParaCommentSummary,
                       (chSummary.totalComments > 0 || !chSummary.items.isEmpty),
                       let chapter = currentChapter,
                       let src = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }),
                       PureReadBookSourceService.supportsParagraphComments(source: src) {
                        Button {
                            session.showSettingsSheet = false
                            session.activeParaCommentRequest = PureReadParagraphCommentSheetRequest(
                                badge: PureReadParagraphCommentBadge(
                                    paragraphIndex: 0,
                                    paragraphKey: "__chapter__",
                                    count: chSummary.totalComments
                                ),
                                paragraphText: chapter.title,
                                chapter: chapter,
                                book: activeBook,
                                source: src
                            )
                        } label: {
                            HStack {
                                Label("查看本章热评", systemImage: "bubble.left.and.bubble.right")
                                    .font(.subheadline)
                                Spacer()
                                Text("\(chSummary.totalComments) 条")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                        }
                    }
                    if session.viewportSize.width >= 680 || horizontalSizeClass == .regular {
                        Divider()
                        Toggle("宽屏双栏对开（iPad 横屏推荐）", isOn: $prefs.iPadTwoColumnSpread)
                            .font(.subheadline)
                            .tint(ReadingTheme.toggleTint)
                    }
                    Divider()
                    HStack {
                        Text("简繁转换").font(.subheadline)
                        Spacer()
                        Picker("简繁转换", selection: $prefs.zhConvertModeRaw) {
                            ForEach(PureReadChineseConvertMode.allCases) { m in
                                Text(m.rawValue).tag(m.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 200)
                    }
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(ReadingTheme.ink)
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
    }

    private var moreSettingsTextTitleCard: AnyView {
        AnyView(
            DisclosureGroup("章节标题", isExpanded: $session.showTitleDetails) {
                VStack(spacing: 12) {
                    Divider().padding(.top, 6)
                    HStack {
                        Text("标题模式").font(.subheadline).frame(width: 68, alignment: .leading)
                        Picker("标题模式", selection: $prefs.titleMode) {
                            Text("左对齐").tag(0)
                            Text("居中").tag(1)
                            Text("隐藏").tag(2)
                        }
                        .pickerStyle(.segmented)
                    }
                    if prefs.titleMode != 2 {
                        Divider()
                        HStack {
                            Text("字号增量").font(.subheadline).frame(width: 68, alignment: .leading)
                            Slider(value: $prefs.titleFontDelta, in: -4...16, step: 1) { editing in
                                session.activePreviewSlider = editing ? .titleFontDelta : nil
                            }.tint(ReadingTheme.accent)
                            Text("\(prefs.titleFontDelta >= 0 ? "+" : "")\(Int(prefs.titleFontDelta))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 30, alignment: .trailing)
                        }
                        Divider()
                        HStack {
                            Text("标题上距").font(.subheadline).frame(width: 68, alignment: .leading)
                            Slider(value: $prefs.titleTopSpacing, in: 0...60, step: 2) { editing in
                                session.activePreviewSlider = editing ? .titleTopSpacing : nil
                            }.tint(ReadingTheme.accent)
                            Text("\(Int(prefs.titleTopSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 30, alignment: .trailing)
                        }
                        Divider()
                        HStack {
                            Text("标题下距").font(.subheadline).frame(width: 68, alignment: .leading)
                            Slider(value: $prefs.titleBottomSpacing, in: 4...60, step: 2) { editing in
                                session.activePreviewSlider = editing ? .titleBottomSpacing : nil
                            }.tint(ReadingTheme.accent)
                            Text("\(Int(prefs.titleBottomSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 30, alignment: .trailing)
                        }
                    }
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(ReadingTheme.ink)
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
    }

    private var moreSettingsLayoutTab: AnyView {
        AnyView(
            VStack(spacing: 14) {
                HStack {
                    Text("左右边距").font(.subheadline).frame(width: 68, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { prefs.horizontalPadding },
                            set: { val in
                                prefs.horizontalPadding = val
                                prefs.marginLeft = val
                                prefs.marginRight = val
                            }
                        ),
                        in: 6...64,
                        step: 1
                    ) { editing in
                        session.activePreviewSlider = editing ? .horizontalPadding : nil
                    }.tint(ReadingTheme.accent)
                    Text("\(Int(prefs.horizontalPadding))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                }
                Divider()
                DisclosureGroup("分别调整四边", isExpanded: $session.showFourMargins) {
                    VStack(spacing: 12) {
                        Divider().padding(.top, 6)
                        HStack {
                            Text("左边距").font(.subheadline).frame(width: 56, alignment: .leading)
                            Slider(value: $prefs.marginLeft, in: 0...64, step: 1) { editing in
                                session.activePreviewSlider = editing ? .marginLeft : nil
                            }.tint(ReadingTheme.accent)
                            Text("\(Int(prefs.marginLeft))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                        }
                        HStack {
                            Text("右边距").font(.subheadline).frame(width: 56, alignment: .leading)
                            Slider(value: $prefs.marginRight, in: 0...64, step: 1) { editing in
                                session.activePreviewSlider = editing ? .marginRight : nil
                            }.tint(ReadingTheme.accent)
                            Text("\(Int(prefs.marginRight))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                        }
                        HStack {
                            Text("上边距").font(.subheadline).frame(width: 56, alignment: .leading)
                            Slider(value: $prefs.marginTop, in: 0...48, step: 1) { editing in
                                session.activePreviewSlider = editing ? .marginTop : nil
                            }.tint(ReadingTheme.accent)
                            Text("\(Int(prefs.marginTop))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                        }
                        HStack {
                            Text("下边距").font(.subheadline).frame(width: 56, alignment: .leading)
                            Slider(value: $prefs.marginBottom, in: 0...48, step: 1) { editing in
                                session.activePreviewSlider = editing ? .marginBottom : nil
                            }.tint(ReadingTheme.accent)
                            Text("\(Int(prefs.marginBottom))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                        }
                    }
                }
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.ink)
                Divider()
                Toggle("显示页眉", isOn: $prefs.showHeader)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                if prefs.showHeader {
                    DisclosureGroup("页眉自定义（左 / 中 / 右与分隔线）", isExpanded: $session.showHeaderCustomize) {
                        VStack(spacing: 10) {
                            Divider().padding(.top, 4)
                            slotPickerRow("页眉左", selection: $prefs.headerLeftSlotRaw)
                            slotPickerRow("页眉中", selection: $prefs.headerCenterSlotRaw)
                            slotPickerRow("页眉右", selection: $prefs.headerRightSlotRaw)
                            Toggle("页眉底部分隔线", isOn: $prefs.showHeaderDivider)
                                .font(.caption)
                                .tint(ReadingTheme.toggleTint)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Divider()
                Toggle("显示页脚", isOn: $prefs.showFooter)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                if prefs.showFooter {
                    DisclosureGroup("页脚自定义（左 / 中 / 右与分隔线）", isExpanded: $session.showFooterCustomize) {
                        VStack(spacing: 10) {
                            Divider().padding(.top, 4)
                            slotPickerRow("页脚左", selection: $prefs.footerLeftSlotRaw)
                            slotPickerRow("页脚中", selection: $prefs.footerCenterSlotRaw)
                            slotPickerRow("页脚右", selection: $prefs.footerRightSlotRaw)
                            Toggle("页脚顶部分隔线", isOn: $prefs.showFooterDivider)
                                .font(.caption)
                                .tint(ReadingTheme.toggleTint)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Divider()
                Toggle("菜单打开时显示听书悬浮球", isOn: $prefs.showAudioFloatingOrb)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)

                Toggle("沉浸阅读隐藏状态栏", isOn: $prefs.hideStatusBar)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
            }
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
    }

    private var moreSettingsAppearanceTab: AnyView {
        AnyView(
            VStack(spacing: 12) {
                VStack(spacing: 14) {
                    VStack(spacing: 8) {
                        HStack {
                            Text("亮度与超暗微光")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            Spacer()
                            if isExtraDimActive {
                                Text("超暗 -\(Int(round(min(0.72, prefs.extraDimOpacity) * 100)))%")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(ReadingTheme.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(ReadingTheme.accentSoft, in: Capsule())
                            } else {
                                Text("\(Int((prefs.useSystemBrightness ? Double(UIScreen.main.brightness) : prefs.manualBrightness) * 100))%")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                        }
                        .frame(height: 20)

                        HStack(spacing: 10) {
                            Image(systemName: isExtraDimActive ? "moon.zzz" : "sun.min")
                                .font(.caption)
                                .foregroundStyle(isExtraDimActive ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                                .frame(width: 16)
                            unifiedBrightnessSlider
                            Image(systemName: "sun.max")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    }
                    Divider()
                    Toggle("使用系统亮度", isOn: $prefs.useSystemBrightness)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                    Divider()
                    Toggle("护眼暖光滤镜", isOn: $prefs.eyeCareEnabled)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                    if prefs.eyeCareEnabled {
                        HStack {
                            Text("暖光浓度").font(.subheadline).frame(width: 68, alignment: .leading)
                            Slider(value: $prefs.eyeCareWarmth, in: 0.06...0.40, step: 0.02) { editing in
                                session.activePreviewSlider = editing ? .eyeCareWarmth : nil
                            }
                            .tint(ReadingTheme.coral)
                            Text("\(Int(prefs.eyeCareWarmth * 100))%").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 34, alignment: .trailing)
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("段落专注模式", isOn: $prefs.focusDimmingEnabled)
                            .font(.subheadline)
                            .tint(ReadingTheme.toggleTint)
                        Text("开启后柔和淡化非聚焦段落，轻点段落或右下角步进钮切换聚焦。")
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    Divider()
                    HStack {
                        Text("阅读熄屏时间")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        Picker("阅读熄屏时间", selection: $prefs.screenLockDurationRaw) {
                            ForEach(PureReadScreenLockDuration.allCases) { option in
                                Text(option.displayName).tag(option.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(ReadingTheme.secondaryInk)
                    }
                }
                .padding(14)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                Text("向左拖过刻度线（0% 硬件最低亮度）即可进入超暗微光，12 小时后自动复原为系统亮度。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        )
    }

    private var moreSettingsPagingTab: AnyView {
        AnyView(
            VStack(spacing: 14) {
                Picker("翻页方式", selection: $prefs.pageModeRaw) {
                    ForEach(PureReadPageMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Divider()
                HStack {
                    Text("自动滚动速度").font(.subheadline)
                    Spacer()
                    Text("\(Int(prefs.autoReadSpeed)) pt/s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Slider(value: $prefs.autoReadSpeed, in: 15.0...140.0, step: 5.0)
                    .tint(ReadingTheme.accent)
                Button {
                    session.showSettingsSheet = false
                    session.showChrome = false
                    toggleAutoRead()
                } label: {
                    HStack {
                        Label(session.isAutoReading ? "停止自动阅读" : "立即开启自动阅读", systemImage: session.isAutoReading ? "stop.circle" : "play.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
                Divider()
                Toggle("首页前滑出封面页", isOn: $prefs.showBookCoverPageEnabled)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                Divider()
                Toggle("下拉页面快捷书签", isOn: $prefs.pullDownBookmarkEnabled)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("听书时双击段落朗读", isOn: $prefs.doubleTapParagraphToSpeak)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                    Text("仅在听书状态下生效：双击正文任意段落，立即从该段继续朗读。")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Divider()
                Toggle("顶部返回章首按钮", isOn: $prefs.returnToChapterStart)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                Divider()
                Toggle("音量键翻页", isOn: $prefs.volumeKeyEnabled)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                if prefs.volumeKeyEnabled {
                    Text("朗读时自动暂停音量键翻页，物理音量键仅调节音量")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Divider()
                    Toggle("反转音量键翻页方向", isOn: $prefs.volumeKeyInvert)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
                }
                Divider()
                Button {
                    session.showSettingsSheet = false
                    session.showChrome = false
                    session.showTapZoneEditor = true
                } label: {
                    HStack {
                        Text("自定义点击区域（正文九宫格）")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
    }

    private func slotPickerRow(_ title: String, selection: Binding<String>) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(ReadingTheme.ink)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(PureReadHeaderFooterSlot.allCases) { slot in
                    Text(slot.rawValue).tag(slot.rawValue)
                }
            }
            .pickerStyle(.menu)
            .font(.caption)
        }
    }

    // MARK: - 离线下载面板

    private var downloadSheet: AnyView {
        AnyView(
            ReadingNavigationStack {
                Form {
                    if let snap = container.downloadSnapshots[activeBook.bookUrl] {
                        Section("当前任务进度") {
                            PureReadLabeledRow("任务状态", value: downloadStateText(snap.state))
                            PureReadLabeledRow("成功 / 目标", value: "\(snap.completedCount) / \(snap.totalTargetCount) 章")
                            if snap.promotedFromCacheCount > 0 {
                                PureReadLabeledRow("复用已缓存", value: "\(snap.promotedFromCacheCount) 章")
                            }
                            if snap.failedCount > 0 {
                                PureReadLabeledRow("失败章节", value: "\(snap.failedCount) 章（未计入成功数）")
                            }
                            ProgressView(value: snap.progress)
                            HStack(spacing: 12) {
                                if snap.state == .running {
                                    Button("暂停") {
                                        Task { await container.downloadManager.pause(bookUrl: activeBook.bookUrl) }
                                    }
                                    .buttonStyle(.bordered)
                                } else if snap.state == .paused {
                                    Button("继续") {
                                        Task { await container.downloadManager.resume(bookUrl: activeBook.bookUrl) }
                                    }
                                    .buttonStyle(.bordered)
                                }
                                if snap.failedCount > 0 {
                                    Button("重试失败章节") {
                                        Task { await container.downloadManager.retryFailed(bookUrl: activeBook.bookUrl) }
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }

                    Section("选择离线下载范围（自动跳过卷标题）") {
                        Button("下载整本书（从首章开始）") {
                            Task {
                                await container.startBookDownload(book: activeBook, chapters: session.chapters, scope: .wholeBook)
                                await refreshOfflineAndReadState()
                                Toast.show("已开始整本离线下载")
                            }
                        }
                        Button("从当前章起下载 50 章") {
                            Task {
                                await container.startBookDownload(book: activeBook, chapters: session.chapters, scope: .fromChapter(startIndex: session.currentIndex, count: 50))
                                Toast.show("已开始下载后续 50 章")
                            }
                        }
                        Button("从当前章起下载 100 章") {
                            Task {
                                await container.startBookDownload(book: activeBook, chapters: session.chapters, scope: .fromChapter(startIndex: session.currentIndex, count: 100))
                                Toast.show("已开始下载后续 100 章")
                            }
                        }
                    }

                    Section {
                        Text("主动下载的正文保存在 Application Support 永久目录，独立于临时阅读缓存，清理缓存或重启后仍可离线阅读。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("离线下载")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            Task { await refreshOfflineAndReadState() }
                            session.showDownloadSheet = false
                        }
                    }
                }
            }
            .readingScrollableHalfSheet(fraction: 0.56)
        )
    }

    private func downloadStateText(_ state: PureReadDownloadState) -> String {
        switch state {
        case .idle: return "空闲"
        case .running: return "下载中"
        case .paused: return "已暂停"
        case .completed: return "全部完成"
        case .completedWithFailures: return "结束（存在失败章节）"
        case .cancelled: return "已取消"
        }
    }

    // MARK: - 章节内 FTS5 搜索 / 净化规则 / 划线弹窗

    private var searchSheet: AnyView {
        AnyView(
            ReadingNavigationStack {
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        HStack {
                            TextField("搜索本书内容…", text: $session.ftsQuery)
                                .textFieldStyle(.roundedBorder)
                                .submitLabel(.search)
                                .onSubmit {
                                    Task { await runFTSSearch() }
                                }
                            Button("搜索") {
                                Task { await runFTSSearch() }
                            }
                            .readingProminentButtonStyle()
                            .disabled(session.ftsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.ftsIsSearching)
                        }

                        Toggle("仅搜已读章节（防剧透）", isOn: $session.ftsReadOnlyScope)
                            .font(.caption)
                            .tint(ReadingTheme.toggleTint)
                            .onChange(of: session.ftsReadOnlyScope) { _ in
                                if session.ftsHasSearched,
                                   !session.ftsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Task { await runFTSSearch() }
                                }
                            }
                    }
                    .padding(.horizontal)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                    Divider()

                    if session.ftsIsSearching {
                        VStack(spacing: 10) {
                            Spacer()
                            ProgressView("正在检索…")
                                .font(.caption)
                            Spacer()
                        }
                    } else if session.ftsHasSearched && session.ftsHits.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            Image(systemName: "magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                            Text("未找到包含「\(session.ftsLastQuery)」的章节")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                            Text(session.ftsReadOnlyScope
                                 ? "可尝试关闭「仅搜已读章节」扩大范围，或更换关键词"
                                 : "仅支持检索已加载或已下载到本地的章节，可更换关键词重试")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                            Spacer()
                        }
                    } else {
                        List(session.ftsHits) { hit in
                            Button {
                                let keyword = session.ftsLastQuery.isEmpty
                                    ? session.ftsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                                    : session.ftsLastQuery
                                recordReturnPointIfNeeded(targetChapterIndex: hit.index)
                                session.showSearchSheet = false
                                Task {
                                    if hit.index != session.currentIndex || session.pages.isEmpty {
                                        await loadChapter(at: hit.index)
                                    }
                                    guard session.currentIndex == hit.index else { return }
                                    if let range = findKeywordRange(in: session.chapterLayoutText, query: keyword) {
                                        jumpToInChapterPosition(pageIndex: 0, utf16Offset: range.location)
                                        let matched = (session.chapterLayoutText as NSString).substring(with: range)
                                        triggerPulseHighlight(quote: matched, range: range, chapterIndex: hit.index)
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Text(applyTitleReplaceRules(hit.title))
                                        .font(.subheadline)
                                        .foregroundStyle(ReadingTheme.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text("第 \(hit.index + 1) 章")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(ReadingTheme.tertiaryInk)
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                }
                .onChange(of: session.ftsQuery) { q in
                    if q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        session.ftsHasSearched = false
                        session.ftsHits = []
                    }
                }
                .navigationTitle("书内全文搜索")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { session.showSearchSheet = false }
                    }
                }
            }
            .readingScrollableHalfSheet(fraction: 0.64)
        )
    }

    private var typoFixSheet: AnyView {
        let wrong = session.typoFixOriginal ?? ""
        let trimmedRight = session.typoFixReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
        return AnyView(
            ReadingNavigationStack {
                Form {
                    Section("原文错字") {
                        Text(wrong)
                            .font(.body)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .textSelection(.enabled)
                    }

                    Section {
                        TextField("输入修正后的正确文字", text: $session.typoFixReplacement)
                            .autocorrectionDisabled()
                        Toggle("仅对《\(activeBook.name)》生效", isOn: $session.typoFixCurrentBookOnly)
                            .tint(ReadingTheme.toggleTint)
                    } header: {
                        Text("替换为").textCase(nil)
                    } footer: {
                        Text("保存后将创建单书精确替换规则并立即生效，支持 7 秒内一键撤销。")
                    }
                }
                .prFormBackground()
                .navigationTitle("划词纠错")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { session.typoFixOriginal = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("应用纠错") {
                            let original = wrong
                            let replacement = session.typoFixReplacement
                            let bookOnly = session.typoFixCurrentBookOnly
                            session.typoFixOriginal = nil
                            Task {
                                await applyQuickTypoFix(original: original, replacement: replacement, currentBookOnly: bookOnly)
                            }
                        }
                        .disabled(wrong.isEmpty || trimmedRight == wrong.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            }
            .readingScrollableHalfSheet(fraction: 0.44)
        )
    }

    private func applyQuickTypoFix(original: String, replacement: String, currentBookOnly: Bool) async {
        let cleanOrig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOrig.isEmpty else { return }
        let rule = PureReadReplaceRule(
            name: "纠错：\(cleanOrig.prefix(8))→\(replacement.prefix(8))",
            pattern: cleanOrig,
            replacement: replacement,
            isRegex: false,
            scope: currentBookOnly ? activeBook.name : nil
        )
        let preservedPage = session.currentPageIndex
        await container.saveReplaceRule(rule)
        if !prefs.enableReplaceRules {
            prefs.enableReplaceRules = true
        }
        session.prefetchedBodies.removeAll()
        session.prefetchedLayouts.removeAll()
        session.prefetchedLayoutSpecs.removeAll()
        session.pendingInitialPageIndex = preservedPage
        await loadChapter(at: session.currentIndex, countReadingWords: false)

        withAnimation(PRMotion.fade) {
            session.lastAppliedReplaceRule = rule
        }
        session.undoReplaceDismissTask?.cancel()
        session.undoReplaceDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard !Task.isCancelled else { return }
            if session.lastAppliedReplaceRule?.id == rule.id {
                withAnimation(PRMotion.standard) {
                    session.lastAppliedReplaceRule = nil
                }
            }
        }
        Toast.show("已纠错「\(cleanOrig.prefix(8))」→「\(replacement.prefix(8))」")
    }

    private var replaceRuleSheet: AnyView {
        AnyView(
            ReadingNavigationStack {
                Form {
                    replaceRuleAISection
                    Section("净化规则（已按字面预填选中文字）") {
                        TextField("规则名称", text: $session.replaceDraftName)
                        TextField(session.replaceDraftIsRegex ? "匹配正则" : "匹配文本", text: $session.replaceDraftPattern)
                            .font(.system(.caption, design: .monospaced))
                        TextField("替换为（留空即删除）", text: $session.replaceDraftReplacement)
                    }
                    Section("匹配方式与作用域") {
                        Toggle("使用正则表达式", isOn: $session.replaceDraftIsRegex)
                            .tint(ReadingTheme.toggleTint)
                        Toggle("仅对本书生效（\(activeBook.name)）", isOn: $session.replaceDraftCurrentBookOnly)
                            .tint(ReadingTheme.toggleTint)
                    }
                    replaceRuleLiveValidationSection
                }
                .navigationTitle("添加净化规则")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { session.showReplaceRuleSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存并应用") {
                            let pattern = session.replaceDraftPattern
                            let replacement = session.replaceDraftReplacement
                            let isRegex = session.replaceDraftIsRegex
                            let name = session.replaceDraftName
                            let explanation = session.replaceAISuggestion?.explanation ?? ""
                            let sampleText = session.chapterBody
                            Task {
                                let evaluated = await Task.detached(priority: .userInitiated) {
                                    Self.evaluateReplaceDraft(
                                        pattern: pattern,
                                        replacement: replacement,
                                        isRegex: isRegex,
                                        name: name,
                                        explanation: explanation,
                                        sampleText: sampleText
                                    )
                                }.value
                                session.replaceLiveValidation = evaluated
                                if evaluated.isHighRisk {
                                    session.showHighRiskRegexConfirm = true
                                } else {
                                    await commitReplaceRule()
                                }
                            }
                        }
                        .disabled(session.replaceDraftPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.replaceAIRunning)
                    }
                }
                .alert("高风险净化规则确认", isPresented: $session.showHighRiskRegexConfirm) {
                    Button("返回修改", role: .cancel) {}
                    Button("仍要应用", role: .destructive) {
                        Task { await commitReplaceRule() }
                    }
                } message: {
                    Text(session.replaceLiveValidation?.validationWarning ?? "当前规则命中比例较高或存在语法/回溯风险，可能导致正文被误删。确认继续应用吗？")
                }
                .task {
                    session.replaceAIError = nil
                    session.replaceAISuggestion = nil
                    session.replaceAIRunning = false
                    session.showHighRiskRegexConfirm = false
                    let key = await container.aiService.loadAPIKey()
                    session.hasAIKeyForReplace = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    recomputeReplaceLiveValidation(debounceMs: 0)
                }
                .onDisappear {
                    session.replaceValidationTask?.cancel()
                    session.replaceValidationTask = nil
                }
                .onChange(of: session.replaceDraftPattern) { _ in recomputeReplaceLiveValidation() }
                .onChange(of: session.replaceDraftReplacement) { _ in recomputeReplaceLiveValidation() }
                .onChange(of: session.replaceDraftIsRegex) { _ in recomputeReplaceLiveValidation() }
            }
        )
    }

    private var replaceRuleAISection: AnyView {
        AnyView(
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Button {
                            triggerAIRegexSuggestion()
                        } label: {
                            HStack(spacing: 6) {
                                if session.replaceAIRunning {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "sparkles")
                                        .font(.caption.weight(.semibold))
                                }
                                Text(session.replaceAIRunning ? "正在识别广告规律…" : "AI 智能生成过滤规则")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(session.hasAIKeyForReplace ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                (session.hasAIKeyForReplace ? ReadingTheme.accentSoft : ReadingTheme.flatCard),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(session.replaceAIRunning || (session.selectedParagraph?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) && session.replaceDraftPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()
                    }

                    if let suggestion = session.replaceAISuggestion, !suggestion.explanation.isEmpty {
                        Text(suggestion.explanation)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    } else if !session.hasAIKeyForReplace {
                        Text("配置 AI API Key 后可自动泛化数字/域名变体广告；当前仍可手动编写规则并实时预览命中。")
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                    }

                    if let aiErr = session.replaceAIError {
                        Text(aiErr)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 2)
            }
        )
    }

    private var replaceRuleLiveValidationSection: AnyView {
        guard let preview = session.replaceLiveValidation,
              !session.replaceDraftPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return AnyView(EmptyView())
        }
        return AnyView(
            Section("本章命中预览") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Label("命中 \(preview.matchCount) 处", systemImage: "text.magnifyingglass")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(preview.isHighRisk ? .red : ReadingTheme.ink)
                        Spacer()
                        Text("移除 \(preview.removedChars) 字（\(String(format: "%.1f", preview.removedRatio * 100))%）")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(preview.isHighRisk ? .red : ReadingTheme.secondaryInk)
                    }

                    if preview.isHighRisk {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.subheadline)
                                .foregroundStyle(.red)
                            Text(preview.validationWarning ?? "该规则命中范围过高（可能误删 >30% 正文或存在安全风险），保存前请务必核对！")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.8)
                        )
                    } else if let warning = preview.validationWarning, !warning.isEmpty {
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if !preview.matchedSamples.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("命中片段示例")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            ForEach(Array(preview.matchedSamples.prefix(3).enumerated()), id: \.offset) { _, snippet in
                                Text("「\(snippet)」")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .lineLimit(2)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    } else if preview.matchCount == 0 && !preview.isHighRisk {
                        Text("当前章节未命中该模式（保存后仍会在后续匹配的章节生效）。")
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                .padding(.vertical, 2)
            }
        )
    }

    private var editContentSheet: AnyView {
        AnyView(
            ReadingNavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $session.editContentDraft)
                        .font(.system(size: 16))
                        .padding(12)
                }
                .navigationTitle("编辑本章正文")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { session.showEditContentSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let cleaned = session.editContentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            let currentIdx = session.currentIndex
                            let editingChapter = session.chapters.indices.contains(currentIdx) ? session.chapters[currentIdx] : nil
                            let chapterIdx = editingChapter?.index ?? currentIdx
                            let chapterTitle = editingChapter?.title ?? "第 \(currentIdx + 1) 章"
                            let chapterUrl = editingChapter?.url ?? "\(activeBook.bookUrl)#\(chapterIdx)"
                            let isVolume = editingChapter?.isVolume ?? false
                            let footnotes = session.epubExtras[chapterIdx]?.footnotes
                                ?? session.epubExtras[currentIdx]?.footnotes
                                ?? []
                            let bookSnapshot = activeBook
                            Task {
                                let cache = container.chapterCacheStore
                                if await cache.isDownloaded(bookUrl: bookSnapshot.bookUrl, chapterIndex: currentIdx) {
                                    try? await cache.savePermanentDownload(
                                        bookUrl: bookSnapshot.bookUrl,
                                        chapterIndex: currentIdx,
                                        content: cleaned
                                    )
                                } else {
                                    try? await cache.saveTemporaryCache(
                                        bookUrl: bookSnapshot.bookUrl,
                                        chapterIndex: currentIdx,
                                        content: cleaned
                                    )
                                }
                                let displayBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
                                session.prefetchedBodies[currentIdx] = displayBody
                                session.prefetchedLayouts.removeValue(forKey: currentIdx)
                                session.prefetchedLayoutSpecs.removeValue(forKey: currentIdx)
                                session.chapterBody = displayBody
                                repaginate()
                                session.showEditContentSheet = false
                                Toast.show("本章正文已更新")
                                if !cleaned.isEmpty || !footnotes.isEmpty {
                                    try? await container.libraryStore.fts.indexChapterContent(
                                        bookUrl: bookSnapshot.bookUrl,
                                        chapterUrl: chapterUrl,
                                        chapterIndex: chapterIdx,
                                        title: chapterTitle,
                                        content: cleaned
                                    )
                                }
                            }
                        }
                    }
                }
            }
        )
    }

    private var highlightSheet: AnyView {
        AnyView(
            ReadingNavigationStack {
                Form {
                    if let quote = session.selectedParagraph {
                        Section("摘录原文") {
                            Text(quote).font(.subheadline)
                            Button {
                                session.showHighlightSheet = false
                                session.quoteCardText = quote
                            } label: {
                                Label("生成金句卡片", systemImage: "quote.opening")
                                    .font(.caption.weight(.medium))
                            }
                        }
                    }
                    Section("高亮颜色与样式") {
                        HStack(spacing: 12) {
                            ForEach(HighlightColor.allCases, id: \.self) { c in
                                let rgb = c.rgb(isDark: colorScheme == .dark)
                                let active = session.highlightDraftColor == c
                                Button {
                                    session.highlightDraftColor = c
                                } label: {
                                    Circle()
                                        .fill(Color(red: rgb.red, green: rgb.green, blue: rgb.blue))
                                        .frame(width: 26, height: 26)
                                        .overlay {
                                            if active {
                                                Circle()
                                                    .strokeBorder(ReadingTheme.ink, lineWidth: 2)
                                                    .padding(-3)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)

                        Picker("样式", selection: $session.highlightDraftStyle) {
                            ForEach(HighlightStyle.allCases, id: \.self) { st in
                                Text(st.displayName).tag(st)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    Section("个人想法（可选）") {
                        TextEditor(text: $session.highlightDraftNote)
                            .frame(minHeight: 90)
                    }
                }
                .navigationTitle("写想法与划线")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { session.showHighlightSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            guard let quote = session.selectedParagraph, !quote.isEmpty else { return }
                            prefs.lastHighlightColorRaw = session.highlightDraftColor.rawValue
                            prefs.lastHighlightStyleRaw = session.highlightDraftStyle.rawValue
                            let anchor = resolveHighlightAnchor(quote: quote, selectionRange: session.highlightDraftRange)
                            session.highlightDraftRange = nil
                            let hl = ReadingHighlight(
                                bookUrl: activeBook.bookUrl,
                                bookName: activeBook.name,
                                bookAuthor: activeBook.author,
                                chapterIndex: session.currentIndex,
                                chapterTitle: displayedCurrentChapterTitle ?? "第 \(session.currentIndex + 1) 章",
                                startOffset: anchor.startOffset,
                                length: anchor.length,
                                quote: quote,
                                prefix: anchor.prefix,
                                suffix: anchor.suffix,
                                note: session.highlightDraftNote,
                                tags: [],
                                color: session.highlightDraftColor,
                                style: session.highlightDraftStyle
                            )
                            Task {
                                try? await container.highlightStore.upsert(hl)
                                await reloadTOCHighlights()
                                session.showHighlightSheet = false
                                Toast.show("已保存到笔记与摘录")
                            }
                        }
                    }
                }
            }
            .readingScrollableHalfSheet(fraction: 0.64)
        )
    }

    // MARK: - 自动阅读与九宫格交互

    private func toggleAutoRead() {
        if session.isAutoReading {
            stopAutoRead()
            Toast.show("已停止自动阅读")
        } else {
            if container.audioController.isPlaying {
                container.audioController.pause()
            }
            session.autoReadScrollY = session.pages.indices.contains(session.currentPageIndex) ? session.pages[session.currentPageIndex].originY : 0
            session.isAutoReading = true
            session.autoReadPaused = false
            Toast.show("已开启自动滚动阅读")
        }
    }

    private func stopAutoRead() {
        guard session.isAutoReading else { return }
        syncPageIndexFromScrollOffset(session.autoReadScrollY)
        session.isAutoReading = false
        session.autoReadPaused = false
    }

    private func syncPageIndexFromScrollOffset(_ offsetY: CGFloat) {
        guard !session.pages.isEmpty else { return }
        var matched = 0
        for (idx, slice) in session.pages.enumerated() {
            if slice.originY <= offsetY + 12 {
                matched = idx
            } else {
                break
            }
        }
        if matched != session.currentPageIndex {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                session.currentPageIndex = matched
            }
        }
    }

    private func handleAutoReadChapterEnd() {
        guard session.isAutoReading, !session.autoReadPaused else { return }
        if let nextIdx = nextReadableChapterIndex(after: session.currentIndex) {
            session.autoReadScrollY = 0
            Task { await goChapter(nextIdx) }
        } else {
            stopAutoRead()
            Toast.show("已读到全书末尾")
        }
    }

    private func nextReadableChapterIndex(after idx: Int) -> Int? {
        var cursor = idx + 1
        while session.chapters.indices.contains(cursor) {
            if !session.chapters[cursor].isVolume { return cursor }
            cursor += 1
        }
        return nil
    }

    private func previousReadableChapterIndex(before idx: Int) -> Int? {
        var cursor = idx - 1
        while session.chapters.indices.contains(cursor) {
            if !session.chapters[cursor].isVolume { return cursor }
            cursor -= 1
        }
        return nil
    }

    // MARK: - 交互、翻页与章节加载

    private func handleTap(location: CGPoint, in size: CGSize) {
        noteSpeechBrowseActivity()
        flushPendingPageDragCommitIfNeeded()
        if session.showChrome {
            session.showChrome = false
            return
        }
        let nx = location.x / max(1, size.width)
        let ny = location.y / max(1, size.height)
        let action = session.tapZoneConfig.action(at: CGPoint(x: nx, y: ny))
        switch action {
        case .prevPage:
            if pageMode.isPaginated { turnPage(delta: -1) }
            else { session.showChrome = true }
        case .nextPage:
            if pageMode.isPaginated { turnPage(delta: 1) }
            else { session.showChrome = true }
        case .toggleMenu:
            session.showChrome.toggle()
        case .prevChapter:
            if session.currentIndex > 0 { Task { await goChapter(session.currentIndex - 1) } }
        case .nextChapter:
            if session.currentIndex + 1 < session.chapters.count { Task { await goChapter(session.currentIndex + 1) } }
        case .openTOC:
            session.tocActiveTab = .catalog
            session.showTOCDrawer = true
        case .openSearch:
            session.showSearchSheet = true
        case .toggleBookmark:
            Task { await toggleCurrentChapterBookmark() }
        case .toggleSpeech:
            if hasAudioOverlayForThisBook {
                container.audioController.togglePlayPause()
            } else {
                startSpeakingCurrentChapter(fromExcerpt: currentPageFirstReadableSnippet)
            }
        case .editContent:
            session.editContentDraft = session.chapterBody
            session.showEditContentSheet = true
        case .toggleReplaceRules:
            prefs.enableReplaceRules.toggle()
            Toast.show(prefs.enableReplaceRules ? "已开启正文净化" : "已暂停正文净化")
        case .none:
            break
        }
    }

    private func recordPageTurnActivity() {
        let now = Date()
        session.recentTurnTimestamps = session.recentTurnTimestamps.filter { now.timeIntervalSince($0) <= 12 } + [now]
        PureReadIdleTimerCoordinator.shared.refreshLeaseTimeout("reader")
    }

    private func turnPage(delta: Int) {
        guard !session.isDraggingCurl else { return }
        if session.pendingPageTurnTarget != nil {
            flushPendingPageDragCommitIfNeeded()
        } else if session.pageSettleAnimator.isRunning {
            return
        }
        recordPageTurnActivity()
        session.lastTurnDelta = delta >= 0 ? 1 : -1
        guard pageMode.isPaginated else {
            if delta > 0 { Task { await goChapter(session.currentIndex + 1) } }
            else if delta < 0 { Task { await goChapter(session.currentIndex - 1) } }
            return
        }
        let step = isTwoColumnSpreadActive ? (delta * 2) : delta
        let target: Int
        if step < 0 && session.currentPageIndex > 0 && session.currentPageIndex + step < 0 {
            target = 0
        } else {
            target = session.currentPageIndex + step
        }
        if target != session.currentPageIndex && session.pages.indices.contains(target) {
            if hasAudioOverlayForThisBook { session.speechFollowsUserPage = false }
            if theme == .eink || pageMode == .none || pageMode == .curl3D || session.viewportSize.width <= 40 {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    session.currentPageIndex = target
                    session.pageDragOffset = 0
                }
            } else {
                let width = session.viewportSize.width
                let forward = delta > 0
                finishPageTurn(to: target, offset: forward ? -width : width)
            }
        } else if delta > 0, session.currentIndex + 1 < session.chapters.count {
            Task { await goChapter(session.currentIndex + 1) }
        } else if delta > 0 {
            PRHaptics.selection()
            session.showBookEndPage = true
        } else if delta < 0, session.currentIndex > 0 {
            Task { await goChapter(session.currentIndex - 1, landOnLastPage: true) }
        } else if delta < 0, prefs.showBookCoverPageEnabled {
            PRHaptics.selection()
            session.showBookCoverPage = true
        }
    }

    private func finishPageTurn(to target: Int, offset: CGFloat, velocity: CGFloat = 0) {
        let from = session.pageDragOffset
        let distance = abs(offset - from)
        guard distance > 0.5 else {
            session.pendingPageTurnTarget = target
            flushPendingPageDragCommitIfNeeded()
            return
        }
        // 在启动帧动画前预热邻页位图缓存，避免首帧同步排版/绘制造成开头停顿。
        _ = renderPreviewPageImage(index: target, size: session.viewportSize)
        let width = max(1, abs(offset))
        let remainingRatio = min(1, distance / width)
        let duration: CFTimeInterval = (abs(from) <= 0.5 && velocity == 0)
            ? PRMotion.standardDuration
            : max(0.18, PRMotion.standardDuration * (0.45 + 0.55 * remainingRatio))
        // 避免松手瞬间微小反向速度把页面往回拉。
        let directedVelocity: CGFloat = offset < from ? min(0, velocity) : max(0, velocity)
        session.pendingPageTurnTarget = target
        session.pageSettleAnimator.run(
            from: from,
            to: offset,
            velocity: directedVelocity,
            duration: duration
        ) { [weak session] value in
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                session?.pageDragOffset = value
            }
        } completion: {
            flushPendingPageDragCommitIfNeeded()
        }
    }

    private func jumpToChapterStart() {
        if pageMode.isPaginated {
            session.lastTurnDelta = -1
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                session.currentPageIndex = 0
                session.pageDragOffset = 0
            }
        } else {
            session.scrollToTopToken = UUID()
        }
    }

    private struct LayoutPositionAnchor {
        let utf16Offset: Int
        let oldTextLength: Int
        let scrollRatio: CGFloat?
    }

    private func captureCurrentLayoutPositionAnchor() -> LayoutPositionAnchor? {
        guard session.chapterLayoutChapterIndex == session.currentIndex,
              !session.pages.isEmpty,
              !session.chapterLayoutText.isEmpty,
              session.pendingLayoutAnchor == nil,
              session.pendingInitialPageIndex == nil,
              !session.pendingLandOnLastPage,
              !session.pendingJumpToSpokenSegment else {
            return nil
        }
        let totalUTF16 = (session.chapterLayoutText as NSString).length
        guard totalUTF16 > 0 else { return nil }
        let isFreeScroll = (pageMode == .scroll) || session.isAutoReading
        if isFreeScroll {
            let y = max(0, session.autoReadScrollY)
            var matchedIdx = 0
            for (idx, slice) in session.pages.enumerated() {
                if slice.originY <= y + 1 {
                    matchedIdx = idx
                } else {
                    break
                }
            }
            let slice = session.pages[matchedIdx]
            let nextOriginY: CGFloat = (matchedIdx + 1 < session.pages.count)
                ? session.pages[matchedIdx + 1].originY
                : (slice.originY + max(1, slice.visibleHeight))
            let spanY = max(1, nextOriginY - slice.originY)
            let frac = min(1, max(0, (y - slice.originY) / spanY))
            let offset = min(max(0, slice.range.location + Int(round(CGFloat(slice.range.length) * frac))), max(0, totalUTF16 - 1))
            let lastSlice = session.pages[session.pages.count - 1]
            let oldContentH = max(1, lastSlice.originY + lastSlice.visibleHeight)
            let ratio = min(1, max(0, y / oldContentH))
            return LayoutPositionAnchor(utf16Offset: offset, oldTextLength: totalUTF16, scrollRatio: ratio)
        } else {
            let safeIdx = min(max(0, session.currentPageIndex), session.pages.count - 1)
            let range = session.pages[safeIdx].range
            let offset: Int
            if let saved = session.companionPageAnchor,
               saved.chapter == session.currentIndex,
               NSLocationInRange(saved.offset, range) {
                offset = saved.offset
            } else {
                offset = range.location
            }
            return LayoutPositionAnchor(utf16Offset: offset, oldTextLength: totalUTF16, scrollRatio: nil)
        }
    }

    private func jumpToInChapterPosition(pageIndex: Int, utf16Offset: Int? = nil) {
        guard !session.pages.isEmpty else { return }
        let targetPage: Int
        if let offset = utf16Offset,
           let matched = session.pages.firstIndex(where: { NSLocationInRange(offset, $0.range) }) {
            targetPage = matched
        } else if let offset = utf16Offset,
                  let nearest = session.pages.enumerated().min(by: {
                      abs($0.element.range.location - offset) < abs($1.element.range.location - offset)
                  })?.offset {
            targetPage = nearest
        } else {
            targetPage = min(max(0, pageIndex), session.pages.count - 1)
        }
        let slice = session.pages[targetPage]
        let targetY: CGFloat
        if let offset = utf16Offset, slice.range.length > 0 {
            let nextOriginY: CGFloat = (targetPage + 1 < session.pages.count)
                ? session.pages[targetPage + 1].originY
                : (slice.originY + max(1, slice.visibleHeight))
            let spanY = max(1, nextOriginY - slice.originY)
            let frac = min(1, max(0, CGFloat(offset - slice.range.location) / CGFloat(slice.range.length)))
            targetY = max(0, slice.originY + spanY * frac)
        } else {
            targetY = slice.originY
        }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            session.currentPageIndex = targetPage
            session.autoReadScrollY = targetY
            session.focusedParagraphIndex = slice.firstParagraphIndex
            session.pageDragOffset = 0
            if pageMode == .scroll || session.isAutoReading {
                session.scrollToOriginToken = UUID()
            }
        }
    }

    private func updateViewport(_ newSize: CGSize) {
        guard newSize.width > 40, newSize.height > 40 else { return }
        let sizeChanged = abs(newSize.width - session.viewportSize.width) > 1 || abs(newSize.height - session.viewportSize.height) > 1
        let needsInitialLayout = session.pages.isEmpty && !session.chapterBody.isEmpty
        guard sizeChanged || needsInitialLayout else { return }
        // 所有视口尺寸变化（常规旋转、分屏、侧栏伴读等）统一按当前 UTF-16 字符偏移锚定，防止跳页或滚动回顶。
        let positionAnchor = sizeChanged ? captureCurrentLayoutPositionAnchor() : nil
        if usesCompanionSidebar, companion != nil {
            if let anchor = positionAnchor {
                session.companionPageAnchor = (session.currentIndex, anchor.utf16Offset)
            }
        } else {
            session.companionPageAnchor = nil
        }
        session.viewportSize = newSize
        if sizeChanged {
            session.prefetchedLayouts.removeAll()
            session.prefetchedLayoutSpecs.removeAll()
        }
        if !session.chapterBody.isEmpty {
            let landLast = session.pendingLandOnLastPage
            session.pendingLandOnLastPage = false
            repaginate(landOnLastPage: landLast, positionAnchor: positionAnchor)
        }
    }

    private func effectiveContentSize() -> CGSize? {
        guard session.viewportSize.width > 40 && session.viewportSize.height > 40 else { return nil }
        let fullW = max(60, session.viewportSize.width - prefs.marginLeft - prefs.marginRight)
        let effectiveW = isTwoColumnSpreadActive
            ? max(120, floor((fullW - Self.twoColumnSpreadGap) / 2))
            : fullW
        return CGSize(
            width: effectiveW,
            height: max(80, session.viewportSize.height - prefs.marginTop - prefs.marginBottom)
        )
    }

    private final class CachedChapterLayout {
        let layout: PureReadChapterLayout

        init(_ layout: PureReadChapterLayout) {
            self.layout = layout
        }
    }

    private static let recentChapterLayouts: NSCache<NSNumber, CachedChapterLayout> = {
        let cache = NSCache<NSNumber, CachedChapterLayout>()
        cache.countLimit = 4
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    private func buildChapterLayout(
        title: String,
        body: String,
        prepared: (title: String, body: String)? = nil,
        listeningParagraphs: [Int: PureReadListeningParagraph] = [:]
    ) -> PureReadChapterLayout? {
        guard let contentSize = effectiveContentSize() else { return nil }
        let spec = typographySpec
        let layoutKey: NSNumber? = if activeBook.isPrivate {
            nil
        } else {
            NSNumber(value: [
                PureReadPaginator.chapterTextKey(body, title: title),
                contentSize.width.hashValue, contentSize.height.hashValue, spec.hashValue,
                prefs.paragraphIndent.hashValue, zhConvertMode.hashValue,
                listeningParagraphs.isEmpty ? 0 : listeningParagraphs.hashValue
            ].hashValue)
        }
        if let layoutKey, let cached = Self.recentChapterLayouts.object(forKey: layoutKey) {
            return cached.layout
        }
        let resolved = prepared ?? PureReadPaginator.prepareChapterText(
            title: title,
            body: body,
            convertMode: zhConvertMode,
            paragraphIndent: prefs.paragraphIndent,
            cjkAutoSpacing: spec.cjkAutoSpacing
        )
        let layout = PureReadPaginator.layoutChapter(
            title: resolved.title,
            body: resolved.body,
            spec: spec,
            contentSize: contentSize,
            preSpaced: true,
            listeningParagraphs: listeningParagraphs
        )
        if let layoutKey {
            let textBytes = layout.fullText.utf8.count
            let cost = 4 * textBytes + layout.pages.count * MemoryLayout<PureReadPageSlice>.stride
            Self.recentChapterLayouts.setObject(CachedChapterLayout(layout), forKey: layoutKey, cost: cost)
        }
        return layout
    }

    private struct DigestTransform {
        let displayLines: [String]
        let marks: [Int: PureReadListeningParagraph]
        let displayToRaw: [Int]
        let transformsBody: Bool
    }

    private var bookSpeechSettings: PureReadBookSpeechSettings {
        container.audioController.speechSettings(for: activeBook)
    }

    private var speechPickerContext: PureReadSpeechPickerContext {
        let audio = container.audioController
        let settings = bookSpeechSettings
        let mode = settings.mode
        let spokenBody = Self.stripImageTokensForTTS(session.chapterBody)
        if isViewingSpokenChapter {
            let uniqueFirsts = Set(audio.speechBriefs.values.map(\.first))
            let covered = uniqueFirsts.reduce(0) { acc, first in
                acc + (audio.speechBriefs[first]?.paragraphRange.count ?? 1)
            }
            return PureReadSpeechPickerContext(
                isPrivateBook: activeBook.isPrivate,
                isLoading: audio.isLoadingSpeechMarks,
                hasMarks: audio.hasSpeechMarks,
                error: audio.speechMarksError,
                skippedCount: audio.speechCuts.values.filter { mode.skips($0) }.count,
                briefsCount: uniqueFirsts.count,
                briefCoveredParagraphs: covered,
                isListening: true,
                onReanalyze: { audio.refreshAIPlans(forceRefresh: true) }
            )
        }
        let insight = (session.readingSpeechInsightChapter == session.currentIndex
            && session.readingSpeechInsight?.matchesSpeechSource(spokenBody) == true)
            ? session.readingSpeechInsight : nil
        let hasMarks = insight?.hasSpeechPlans(for: mode) == true
        let cuts = PureReadSpeechPlanner.cuts(in: spokenBody, insight: insight)
        let briefEntries: [(start: Int, span: Int)] = {
            guard mode != .full, let briefs = insight?.speechBriefs else { return [] }
            let paragraphs = PureReadSpeechPlanner.paragraphs(in: spokenBody)
            var result: [(Int, Int)] = []
            var covered = Set<Int>()
            for start in briefs.keys.sorted() {
                let span = insight?.briefSpan(at: start) ?? 1
                let range = start...(start + span - 1)
                guard paragraphs.indices.contains(start), paragraphs.indices.contains(start + span - 1),
                      !range.contains(where: { cuts[$0] != nil || covered.contains($0) }) else { continue }
                covered.formUnion(range)
                result.append((start, span))
            }
            return result
        }()
        return PureReadSpeechPickerContext(
            isPrivateBook: activeBook.isPrivate,
            isLoading: session.isLoadingReadingSpeechMarks,
            hasMarks: hasMarks,
            error: session.readingSpeechMarksError,
            skippedCount: cuts.values.filter { mode.skips($0) }.count,
            briefsCount: briefEntries.count,
            briefCoveredParagraphs: briefEntries.reduce(0) { $0 + $1.span },
            isListening: false,
            onReanalyze: { loadReadingSpeechMarksIfNeeded(forceRefresh: true) }
        )
    }

    /// 统一生成精读 / 精听排版变换：阅读与听书共用同一套折叠略过与 AI 简述展示，展开后均可直接阅读或点播补听。
    /// `revealing`：要跳转的原文。它若落在折叠段里，该组直接展开。
    private func buildDigestTransform(hasTitle: Bool, revealing quote: String? = nil) -> DigestTransform {
        let audio = container.audioController
        let mode = bookSpeechSettings.mode
        let rawLines = PureReadSpeechPlanner.paragraphs(in: session.chapterBody)
        let titleOffset = hasTitle ? 1 : 0
        let identityMap = (hasTitle ? [-1] : []) + Array(rawLines.indices)
        guard !rawLines.isEmpty else {
            return DigestTransform(displayLines: rawLines, marks: [:], displayToRaw: identityMap, transformsBody: false)
        }
        let spokenBody = Self.stripImageTokensForTTS(session.chapterBody)
        guard !spokenBody.isEmpty else {
            return DigestTransform(displayLines: rawLines, marks: [:], displayToRaw: identityMap, transformsBody: false)
        }

        let spokenToRaw = rawLines.indices.filter { !Self.stripImageTokensForTTS(rawLines[$0]).isEmpty }
        var rawToSpoken: [Int: Int] = [:]
        rawToSpoken.reserveCapacity(spokenToRaw.count)
        for (spokenIdx, rawIdx) in spokenToRaw.enumerated() {
            rawToSpoken[rawIdx] = spokenIdx
        }

        var segmentBySpoken: [Int: Int] = [:]
        var skippedSpoken = Set<Int>()
        var briefBySpokenStart: [Int: (span: Int, text: String, segment: Int?)] = [:]

        if isViewingSpokenChapter {
            guard audio.activeChapterBody == spokenBody,
                  !audio.speechCuts.isEmpty || !audio.speechBriefs.isEmpty else {
                return DigestTransform(displayLines: rawLines, marks: [:], displayToRaw: identityMap, transformsBody: false)
            }
            for (i, entry) in audio.speechEntries.enumerated() {
                let p = entry.paragraphIndex
                if segmentBySpoken[p] == nil {
                    segmentBySpoken[p] = i
                }
                if mode != .full, let brief = audio.transcriptBrief(at: i), brief.first == i {
                    briefBySpokenStart[brief.paragraphRange.lowerBound] = (brief.paragraphRange.count, brief.text, i)
                }
            }
            for (p, seg) in segmentBySpoken {
                if audio.transcriptBrief(at: seg) == nil,
                   let threshold = audio.speechCuts[p],
                   mode.skips(threshold) {
                    skippedSpoken.insert(p)
                }
            }
        } else {
            let insight = (session.readingSpeechInsightChapter == session.currentIndex
                && session.readingSpeechInsight?.matchesSpeechSource(spokenBody) == true)
                ? session.readingSpeechInsight : nil
            let cuts = PureReadSpeechPlanner.cuts(in: spokenBody, insight: insight)
            for (p, threshold) in cuts where mode.skips(threshold) {
                skippedSpoken.insert(p)
            }
            if mode != .full, let briefs = insight?.speechBriefs {
                var covered = Set<Int>()
                for start in briefs.keys.sorted() {
                    guard let text = briefs[start] else { continue }
                    let span = insight?.briefSpan(at: start) ?? 1
                    let range = start...(start + span - 1)
                    guard spokenToRaw.indices.contains(start), spokenToRaw.indices.contains(start + span - 1),
                          !range.contains(where: { cuts[$0] != nil || covered.contains($0) }) else { continue }
                    covered.formUnion(range)
                    briefBySpokenStart[start] = (span, text, nil)
                }
            }
        }

        guard !skippedSpoken.isEmpty || !briefBySpokenStart.isEmpty else {
            return DigestTransform(displayLines: rawLines, marks: [:], displayToRaw: identityMap, transformsBody: false)
        }

        var displayLines: [String] = []
        displayLines.reserveCapacity(rawLines.count)
        var displayToRaw: [Int] = hasTitle ? [-1] : []
        displayToRaw.reserveCapacity(rawLines.count + titleOffset)
        var marks: [Int: PureReadListeningParagraph] = [:]
        var transformsBody = false

        func revealsQuote(_ start: Int, _ count: Int) -> Bool {
            guard let quote, !quote.isEmpty else { return false }
            return rawLines[start..<min(start + count, rawLines.count)].contains { $0.contains(quote) }
        }

        var rawIdx = 0
        while rawIdx < rawLines.count {
            if let spoken = rawToSpoken[rawIdx], let brief = briefBySpokenStart[spoken] {
                var canCoverAll = rawIdx + brief.span <= rawLines.count
                if canCoverAll {
                    for offset in 0..<brief.span {
                        let lineIdx = rawIdx + offset
                        if rawToSpoken[lineIdx] != spoken + offset || rawLines[lineIdx].contains("[[IMG:") {
                            canCoverAll = false
                            break
                        }
                    }
                }
                if canCoverAll {
                    let expanded = session.expandedDigestParagraphs.contains(spoken) || revealsQuote(rawIdx, brief.span)
                    let displayIdx = displayLines.count + titleOffset
                    let mark = PureReadListeningParagraph(
                        kind: .brief(text: brief.text, span: brief.span),
                        sourceParagraph: spoken,
                        segment: brief.segment,
                        expanded: expanded
                    )
                    marks[displayIdx] = mark
                    transformsBody = true
                    if expanded {
                        if brief.span <= 1 {
                            displayLines.append(rawLines[rawIdx] + " " + mark.label)
                            displayToRaw.append(rawIdx)
                        } else {
                            displayLines.append(rawLines[rawIdx])
                            displayToRaw.append(rawIdx)
                            for offset in 1..<brief.span {
                                let isLast = (offset == brief.span - 1)
                                let childIdx = displayLines.count + titleOffset
                                let childMark = PureReadListeningParagraph(
                                    kind: .briefExpandedContinuation(isLast: isLast, span: brief.span),
                                    sourceParagraph: spoken + offset,
                                    groupStartParagraph: spoken,
                                    segment: segmentBySpoken[spoken + offset] ?? brief.segment,
                                    expanded: true
                                )
                                marks[childIdx] = childMark
                                displayLines.append(isLast ? (rawLines[rawIdx + offset] + " " + childMark.label) : rawLines[rawIdx + offset])
                                displayToRaw.append(rawIdx + offset)
                            }
                        }
                    } else {
                        displayLines.append(brief.text + " " + mark.label)
                        displayToRaw.append(rawIdx)
                    }
                    rawIdx += brief.span
                    continue
                }
            }

            if let spoken = rawToSpoken[rawIdx], !rawLines[rawIdx].contains("[[IMG:"), skippedSpoken.contains(spoken) {
                var span = 1
                while rawIdx + span < rawLines.count,
                      let nextSpoken = rawToSpoken[rawIdx + span],
                      nextSpoken == spoken + span,
                      !rawLines[rawIdx + span].contains("[[IMG:"),
                      briefBySpokenStart[nextSpoken] == nil,
                      skippedSpoken.contains(nextSpoken) {
                    span += 1
                }
                let replayingInside = isViewingSpokenChapter && (audio.replayingParagraph.map {
                    spoken <= $0 && $0 < spoken + span
                } ?? false)
                let expanded = session.expandedDigestParagraphs.contains(spoken) || replayingInside || revealsQuote(rawIdx, span)
                // 收起时不占行：挂到上一段末尾。章首或紧跟插图时没有可挂的段落，才单独占一行。
                if !expanded, let host = displayLines.last, !host.contains("[[IMG:"),
                   marks[displayLines.count + titleOffset - 1]?.isCollapsedSkip != true {
                    let mark = PureReadListeningParagraph(
                        kind: .skippedTail(count: span),
                        sourceParagraph: spoken,
                        segment: segmentBySpoken[spoken],
                        expanded: false
                    )
                    marks[PureReadListeningParagraph.tailKey(after: displayLines.count + titleOffset - 1)] = mark
                    displayLines[displayLines.count - 1] = host + " " + mark.label
                    transformsBody = true
                    rawIdx += span
                    continue
                }
                let displayIdx = displayLines.count + titleOffset
                let mark = PureReadListeningParagraph(
                    kind: .skippedFolded(count: span),
                    sourceParagraph: spoken,
                    groupStartParagraph: spoken,
                    segment: segmentBySpoken[spoken],
                    expanded: expanded
                )
                marks[displayIdx] = mark
                transformsBody = true
                if expanded {
                    if span <= 1 {
                        displayLines.append(rawLines[rawIdx] + " " + mark.label)
                        displayToRaw.append(rawIdx)
                    } else {
                        displayLines.append(rawLines[rawIdx])
                        displayToRaw.append(rawIdx)
                        for offset in 1..<span {
                            let isLast = (offset == span - 1)
                            let childIdx = displayLines.count + titleOffset
                            let childMark = PureReadListeningParagraph(
                                kind: .skippedExpandedContinuation(isLast: isLast, count: span),
                                sourceParagraph: spoken + offset,
                                groupStartParagraph: spoken,
                                segment: segmentBySpoken[spoken + offset],
                                expanded: true
                            )
                            marks[childIdx] = childMark
                            displayLines.append(isLast ? (rawLines[rawIdx + offset] + " " + childMark.label) : rawLines[rawIdx + offset])
                            displayToRaw.append(rawIdx + offset)
                        }
                    }
                } else {
                    displayLines.append(mark.label)
                    displayToRaw.append(rawIdx)
                }
                rawIdx += span
                continue
            }

            displayLines.append(rawLines[rawIdx])
            displayToRaw.append(rawIdx)
            rawIdx += 1
        }

        return DigestTransform(
            displayLines: displayLines,
            marks: marks,
            displayToRaw: displayToRaw,
            transformsBody: transformsBody
        )
    }

    /// 纯阅读模式按当前精读档位加载本章标注，并静默预分析下一章；与听书共享 PureReadInsightStore 缓存。
    private func loadReadingSpeechMarksIfNeeded(forceRefresh: Bool = false) {
        session.readingSpeechLoadTask?.cancel()
        session.readingSpeechLoadTask = nil
        session.isLoadingReadingSpeechMarks = false
        session.readingSpeechMarksError = nil

        guard !isViewingSpokenChapter else { return }
        let chapter = session.currentIndex
        guard session.chapters.indices.contains(chapter), !session.chapterBody.isEmpty else { return }
        let spokenBody = Self.stripImageTokensForTTS(session.chapterBody)
        guard !spokenBody.isEmpty else { return }

        let audio = container.audioController
        let settings = bookSpeechSettings
        let mode = settings.mode
        let useAI = settings.aiOptimizationEnabled && !activeBook.isPrivate
        let book = activeBook
        let bookKey = companionBookKey
        let chapters = session.chapters
        let engine = container.companionEngine
        let ai = container.aiService
        let scopedRules: [PureReadReplaceRule] = prefs.enableReplaceRules
            ? container.replaceRules.filter {
                $0.isEnabled && $0.scopeContent && $0.matchesScope(bookName: book.name, sourceUrl: book.origin)
            }
            : []

        if !useAI {
            session.readingSpeechInsight = nil
            session.readingSpeechInsightChapter = chapter
            refreshListeningParagraphs()
            return
        }

        if session.readingSpeechInsightChapter != chapter || forceRefresh {
            session.readingSpeechInsight = nil
            session.readingSpeechInsightChapter = chapter
            refreshListeningParagraphs()
        }

        session.readingSpeechLoadTask = Task { @MainActor in
            defer {
                if !Task.isCancelled, session.currentIndex == chapter {
                    session.isLoadingReadingSpeechMarks = false
                }
            }
            let store = await engine.store
            var current = forceRefresh ? nil : await store.speechInsight(bookKey: bookKey, chapterIndex: chapter)
            guard !Task.isCancelled, session.currentIndex == chapter, companionBookKey == bookKey,
                  audio.speechSettings(for: book) == settings else { return }

            if let cached = current, cached.matchesSpeechSource(spokenBody) {
                session.readingSpeechInsight = cached
                session.readingSpeechInsightChapter = chapter
                refreshListeningParagraphs()
            }

            let needsFetch = forceRefresh
                || current?.hasSpeechPlans(for: mode) != true
                || current?.matchesSpeechSource(spokenBody) != true

            if needsFetch {
                let apiKey = await ai.loadAPIKey()
                guard !Task.isCancelled, session.currentIndex == chapter, companionBookKey == bookKey,
                      audio.speechSettings(for: book) == settings else { return }
                if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    session.isLoadingReadingSpeechMarks = true
                    session.readingSpeechMarksError = nil
                    let source = container.companionChapterSource(book: book, chapters: chapters, allowFetch: false)
                    let error = await engine.prepareSpeech(
                        bookKey: bookKey,
                        source: source,
                        chapter: chapter,
                        preferredText: spokenBody,
                        mode: mode,
                        forceRefresh: forceRefresh
                    )
                    current = await store.speechInsight(bookKey: bookKey, chapterIndex: chapter)
                    guard !Task.isCancelled, session.currentIndex == chapter, companionBookKey == bookKey,
                          audio.speechSettings(for: book) == settings else { return }
                    session.isLoadingReadingSpeechMarks = false
                    if let current, current.matchesSpeechSource(spokenBody),
                       current.hasSpeechPlans(for: mode) {
                        session.readingSpeechInsight = current
                        session.readingSpeechInsightChapter = chapter
                        session.readingSpeechMarksError = nil
                        refreshListeningParagraphs()
                    } else {
                        session.readingSpeechMarksError = error
                    }
                }
            }

            // 后台静默预分析下一章（确保翻章零等待，严格最多超前 1 章）
            guard useAI, !Task.isCancelled, !PureReadPowerPolicy.shouldPauseBackgroundHeavyWork,
                  let next = nextReadableChapterIndex(after: chapter),
                  chapters.indices.contains(next) else { return }
            let apiKey = await ai.loadAPIKey()
            guard !Task.isCancelled, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let nextBody: String?
            if let prefetched = session.prefetchedBodies[next], !prefetched.isEmpty {
                nextBody = Self.stripImageTokensForTTS(prefetched)
            } else if let rawNext = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: next), !rawNext.isEmpty {
                var cleaned = rawNext
                for rule in scopedRules { cleaned = rule.apply(to: cleaned) }
                nextBody = Self.stripImageTokensForTTS(cleaned)
            } else {
                nextBody = nil
            }
            guard let nextBody, !nextBody.isEmpty, !Task.isCancelled,
                  audio.speechSettings(for: book) == settings else { return }
            if let cachedNext = await store.speechInsight(bookKey: bookKey, chapterIndex: next),
               cachedNext.matchesSpeechSource(nextBody),
               cachedNext.hasSpeechPlans(for: mode) {
                return
            }
            let nextSource = container.companionChapterSource(book: book, chapters: chapters, allowFetch: false)
            _ = await engine.prepareSpeech(
                bookKey: bookKey,
                source: nextSource,
                chapter: next,
                preferredText: nextBody,
                mode: mode,
                forceRefresh: false
            )
        }
    }

    private func playListeningParagraph(_ mark: PureReadListeningParagraph) {
        if isViewingSpokenChapter, let segment = mark.segment {
            session.speechFollowsUserPage = true
            container.audioController.seekToSegment(segment, includeSkipped: true)
            return
        }
        let spokenParagraphs = PureReadSpeechPlanner.paragraphs(in: Self.stripImageTokensForTTS(session.chapterBody))
        guard spokenParagraphs.indices.contains(mark.sourceParagraph) else { return }
        session.speechFollowsUserPage = true
        startSpeakingCurrentChapter(fromExcerpt: String(spokenParagraphs[mark.sourceParagraph].prefix(36)))
    }

    private func tapListeningParagraph(_ index: Int) {
        guard let mark = session.listeningParagraphs[index] else { return }
        if isViewingSpokenChapter { noteSpeechBrowseActivity() }
        if mark.expanded {
            session.expandedDigestParagraphs.remove(mark.groupStartParagraph)
        } else {
            session.expandedDigestParagraphs.insert(mark.groupStartParagraph)
        }
        refreshListeningParagraphs(keeping: PureReadListeningParagraph.hostParagraph(of: index))
    }

    private struct DigestRepaginateAnchor {
        let targetRawParagraph: Int?
        let fallbackDisplayParagraph: Int
        let previousPageIndex: Int
        let preferSpokenPage: Bool
        let preserveScrollY: CGFloat?
    }

    private func refreshListeningParagraphs(keeping paragraph: Int? = nil) {
        guard session.chapterLayoutChapterIndex == session.currentIndex, session.activeSelectedText == nil,
              session.pages.indices.contains(session.currentPageIndex) else { return }
        let previous = session.listeningParagraphs
        let transform = buildDigestTransform(hasTitle: session.chapterLayoutTitle != nil)
        guard transform.marks != previous else { return }
        let oldPage = session.pages[session.currentPageIndex]
        let oldDisplayAnchor = paragraph ?? oldPage.firstParagraphIndex
        let oldMap = session.displayState.displayToRawParagraph
        let targetRaw: Int? = oldMap.indices.contains(oldDisplayAnchor) ? oldMap[oldDisplayAnchor] : nil
        let anchor = DigestRepaginateAnchor(
            targetRawParagraph: targetRaw,
            fallbackDisplayParagraph: oldDisplayAnchor,
            previousPageIndex: oldPage.index,
            preferSpokenPage: paragraph == nil && isViewingSpokenChapter && session.speechFollowsUserPage,
            preserveScrollY: pageMode == .scroll ? session.autoReadScrollY : nil
        )
        repaginate(digestAnchor: anchor)
    }

    private func applyLayout(
        _ original: PureReadChapterLayout,
        landOnLastPage: Bool,
        digestAnchor: DigestRepaginateAnchor? = nil,
        positionAnchor: LayoutPositionAnchor? = nil
    ) {
        session.isApplyingLayout = true
        defer { session.isApplyingLayout = false }
        let enteringChapter = session.chapterLayoutChapterIndex != session.currentIndex
        if enteringChapter { session.expandedDigestParagraphs.removeAll() }
        let revealedQuote = session.pendingLayoutAnchorChapterIndex == session.currentIndex
            ? session.pendingLayoutAnchor?.quote.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let transform = buildDigestTransform(hasTitle: original.chapterTitle != nil, revealing: revealedQuote)
        if revealedQuote != nil {
            session.expandedDigestParagraphs.formUnion(
                transform.marks.values.filter(\.expanded).map(\.groupStartParagraph)
            )
        }
        if !transform.marks.values.contains(where: \.expanded) { session.expandedDigestParagraphs.removeAll() }
        // 仅替换当前显示视图的排版输入，预取、正文、TTS 均保留原文。
        var layout = original
        if transform.transformsBody {
            layout = buildChapterLayout(
                title: displayedCurrentChapterTitle ?? "",
                body: transform.displayLines.joined(separator: "\n"),
                listeningParagraphs: transform.marks
            ) ?? original
        }
        session.pageSettleAnimator.stop()
        session.pendingPageTurnTarget = nil
        let anchorMatchesChapter = session.pendingLayoutAnchorChapterIndex == nil
            || session.pendingLayoutAnchorChapterIndex == session.currentIndex
        let pendingAnchor: CorpusAnchor?
        if let candidate = session.pendingLayoutAnchor {
            if !anchorMatchesChapter {
                session.pendingLayoutAnchor = nil
                session.pendingLayoutAnchorChapterIndex = nil
                pendingAnchor = nil
            } else if !layout.pages.isEmpty && !layout.fullText.isEmpty {
                session.pendingLayoutAnchor = nil
                session.pendingLayoutAnchorChapterIndex = nil
                session.pendingInitialAnchor = nil
                pendingAnchor = candidate
            } else {
                pendingAnchor = nil
            }
        } else {
            pendingAnchor = nil
        }
        let anchorResolution: (pageIndex: Int, quote: String, range: NSRange?)? = pendingAnchor.flatMap {
            resolveAnchorInLayout($0, layoutText: layout.fullText, pages: layout.pages)
        }

        let textChanged = !session.chapterRenderText.utf8.elementsEqual(layout.rawText.utf8)
            || !session.chapterLayoutText.utf8.elementsEqual(layout.fullText.utf8)
        let nextTextKey = (textChanged || session.chapterLayoutTitle != layout.chapterTitle)
            ? PureReadPaginator.chapterTextKey(layout.rawText, title: layout.chapterTitle)
            : session.chapterTextKey

        let isFreeScroll = (pageMode == .scroll) || session.isAutoReading
        var nextPageIndex = session.currentPageIndex
        var nextScrollY = session.autoReadScrollY
        var triggerSpokenScroll = false
        var triggerFocusScroll = false
        var triggerOriginScroll = false
        if session.pendingJumpToSpokenSegment {
            session.pendingJumpToSpokenSegment = false
            if let target = spokenPageIndex(in: layout.fullText, pages: layout.pages, listeningMarks: transform.marks),
               layout.pages.indices.contains(target) {
                nextPageIndex = target
            } else {
                nextPageIndex = 0
            }
            nextScrollY = layout.pages.indices.contains(nextPageIndex) ? layout.pages[nextPageIndex].originY : 0
            triggerSpokenScroll = (pageMode == .scroll)
        } else if let anchorResolution, layout.pages.indices.contains(anchorResolution.pageIndex) {
            session.pendingInitialPageIndex = nil
            nextPageIndex = anchorResolution.pageIndex
            nextScrollY = layout.pages[anchorResolution.pageIndex].originY
            triggerFocusScroll = (pageMode == .scroll)
        } else if let restoredPage = session.pendingInitialPageIndex {
            session.pendingInitialPageIndex = nil
            nextPageIndex = min(max(0, restoredPage), max(0, layout.pages.count - 1))
            nextScrollY = layout.pages.indices.contains(nextPageIndex) ? layout.pages[nextPageIndex].originY : 0
            triggerOriginScroll = isFreeScroll
        } else if landOnLastPage {
            nextPageIndex = max(0, layout.pages.count - 1)
            nextScrollY = layout.pages.indices.contains(nextPageIndex) ? layout.pages[nextPageIndex].originY : 0
            triggerOriginScroll = isFreeScroll
        } else if let digestAnchor {
            if let preservedY = digestAnchor.preserveScrollY {
                nextPageIndex = min(session.currentPageIndex, max(0, layout.pages.count - 1))
                nextScrollY = preservedY
                triggerOriginScroll = isFreeScroll
            } else {
                let newMap = transform.displayToRaw
                let anchorIdx: Int
                if let targetRaw = digestAnchor.targetRawParagraph, targetRaw >= 0 {
                    anchorIdx = newMap.firstIndex(where: { $0 >= targetRaw }) ?? max(0, newMap.count - 1)
                } else {
                    anchorIdx = digestAnchor.fallbackDisplayParagraph
                }
                let followed = digestAnchor.preferSpokenPage
                    ? spokenPageIndex(in: layout.fullText, pages: layout.pages, listeningMarks: transform.marks)
                    : nil
                if followed == nil, layout.pages.indices.contains(digestAnchor.previousPageIndex),
                   layout.pages[digestAnchor.previousPageIndex].firstParagraphIndex <= anchorIdx,
                   anchorIdx <= layout.pages[digestAnchor.previousPageIndex].lastParagraphIndex {
                    nextPageIndex = digestAnchor.previousPageIndex
                } else if let page = followed ?? layout.pages.firstIndex(where: {
                    $0.firstParagraphIndex <= anchorIdx && anchorIdx <= $0.lastParagraphIndex
                }) {
                    nextPageIndex = page
                } else {
                    nextPageIndex = min(session.currentPageIndex, max(0, layout.pages.count - 1))
                }
                nextScrollY = layout.pages.indices.contains(nextPageIndex) ? layout.pages[nextPageIndex].originY : 0
                triggerOriginScroll = isFreeScroll
            }
        } else if !enteringChapter, let positionAnchor, !layout.pages.isEmpty {
            let newTextLen = (layout.fullText as NSString).length
            let targetOffset: Int
            if positionAnchor.oldTextLength > 0 && newTextLen > 0 {
                if positionAnchor.oldTextLength == newTextLen {
                    targetOffset = min(max(0, positionAnchor.utf16Offset), max(0, newTextLen - 1))
                } else {
                    let ratio = Double(positionAnchor.utf16Offset) / Double(positionAnchor.oldTextLength)
                    targetOffset = min(max(0, Int(round(ratio * Double(newTextLen)))), max(0, newTextLen - 1))
                }
            } else {
                targetOffset = 0
            }
            if let exactPage = layout.pages.firstIndex(where: { NSLocationInRange(targetOffset, $0.range) }) {
                nextPageIndex = exactPage
            } else if let nearestPage = layout.pages.enumerated().min(by: {
                abs($0.element.range.location - targetOffset) < abs($1.element.range.location - targetOffset)
            })?.offset {
                nextPageIndex = nearestPage
            } else {
                nextPageIndex = min(session.currentPageIndex, max(0, layout.pages.count - 1))
            }
            let slice = layout.pages[nextPageIndex]
            if positionAnchor.scrollRatio != nil {
                let nextOriginY: CGFloat = (nextPageIndex + 1 < layout.pages.count)
                    ? layout.pages[nextPageIndex + 1].originY
                    : (slice.originY + max(1, slice.visibleHeight))
                let spanY = max(1, nextOriginY - slice.originY)
                let inPageFrac: CGFloat = slice.range.length > 0
                    ? min(1, max(0, CGFloat(targetOffset - slice.range.location) / CGFloat(slice.range.length)))
                    : 0
                nextScrollY = max(0, slice.originY + spanY * inPageFrac)
            } else {
                nextScrollY = slice.originY
            }
            triggerOriginScroll = isFreeScroll
        } else {
            nextPageIndex = min(session.currentPageIndex, max(0, layout.pages.count - 1))
            if enteringChapter || textChanged {
                nextScrollY = layout.pages.indices.contains(nextPageIndex) ? layout.pages[nextPageIndex].originY : 0
                if isFreeScroll {
                    triggerOriginScroll = true
                }
            }
        }

        let nextDisplayState = PureReadReaderSession.ChapterDisplayState(
            rawText: layout.rawText,
            text: layout.fullText,
            title: layout.chapterTitle,
            textKey: nextTextKey,
            pages: layout.pages,
            currentPageIndex: nextPageIndex,
            listeningParagraphs: transform.marks,
            displayToRawParagraph: transform.displayToRaw
        )

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            session.previewLayout.liveSnapshot = nil
            session.chapterLayoutChapterIndex = session.currentIndex
            session.displayState = nextDisplayState
            session.autoReadScrollY = nextScrollY
            if triggerSpokenScroll {
                session.spokenScrollToken = UUID()
            }
            if triggerFocusScroll {
                session.focusScrollToken = UUID()
            }
            if triggerOriginScroll {
                session.scrollToOriginToken = UUID()
            }
            if pageMode == .scroll, let position = anchorResolution?.range?.location,
               let paragraph = PureReadPaginator.paragraphRanges(in: layout.fullText).firstIndex(where: { NSLocationInRange(position, $0) }) {
                session.focusedParagraphIndex = paragraph
            } else {
                session.focusedParagraphIndex = layout.pages.indices.contains(nextPageIndex)
                    ? layout.pages[nextPageIndex].firstParagraphIndex
                    : 0
            }
            session.pageDragOffset = 0
        }
        // 直接从目录切回朗读章时没有滚动手势，按新排版的落点恢复跟随。
        if enteringChapter, pageMode == .scroll, !session.speechFollowsUserPage,
           spokenPageIndex == session.currentPageIndex {
            session.speechFollowsUserPage = true
        }
        if let anchorResolution {
            if !layout.pages.isEmpty {
                persistPagePositionOnly(
                    index: session.currentIndex,
                    pageIndex: session.currentPageIndex,
                    title: currentChapter?.title ?? ""
                )
            }
            triggerPulseHighlight(
                quote: anchorResolution.quote,
                range: anchorResolution.range,
                chapterIndex: session.currentIndex
            )
        }
        recomputeChapterEntityMarks()
        loadParagraphCommentSummaryIfNeeded()
        scheduleLowDensityLookahead(force: false)
        evaluateBookCompletionNudge()
    }

    private func loadParagraphCommentSummaryIfNeeded() {
        session.paraCommentLoadTask?.cancel()
        session.paraCommentLoadTask = nil
        guard prefs.showParagraphComments,
              !activeBook.isLocal,
              let chapter = currentChapter,
              let source = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }),
              PureReadBookSourceService.supportsParagraphComments(source: source) else {
            if session.chapterParaCommentSummary != nil {
                session.chapterParaCommentSummary = nil
            }
            return
        }
        if session.chapterParaCommentSummary?.chapterUrl == chapter.url {
            return
        }
        let targetChapterIndex = session.currentIndex
        let targetChapter = chapter
        let targetBook = activeBook
        session.paraCommentLoadTask = Task {
            do {
                let summary = try await container.sourceService.fetchParagraphCommentSummary(
                    chapter: targetChapter,
                    book: targetBook,
                    source: source
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard session.currentIndex == targetChapterIndex,
                          prefs.showParagraphComments else { return }
                    session.chapterParaCommentSummary = summary
                }
            } catch {
                // 段评为渐进增强能力，静默失败绝不干扰正常正文阅读
            }
        }
    }

    private func handleTapParagraphComment(badge: PureReadParagraphCommentBadge, paragraphText: String) {
        guard !activeBook.isLocal,
              let chapter = currentChapter,
              let source = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }),
              PureReadBookSourceService.supportsParagraphComments(source: source) else {
            return
        }
        session.activeParaCommentRequest = PureReadParagraphCommentSheetRequest(
            badge: badge,
            paragraphText: paragraphText,
            chapter: chapter,
            book: activeBook,
            source: source
        )
    }

    // MARK: - AI 伴读接入（人物下划线 / 人物卡 / 章节预处理）

    private var isCompanionAnalyzing: Bool {
        session.companionAnalysisRunning || session.companionRetryRunning
    }

    private var companionBookKey: String {
        PureReadAppContainer.companionBookKey(for: activeBook)
    }

    /// 当前阅读位置对应的伴读上下文；锚点偏移与 `currentChapterText` 同为排版文本，按字符计。
    private func companionContext(selection: NSRange? = nil) -> PureReadCompanionContext {
        let layoutText = session.chapterLayoutText.isEmpty ? session.chapterBody : session.chapterLayoutText
        let isScrolling = pageMode == .scroll || session.isAutoReading
        let reachedEnd = !session.pages.isEmpty
            && (isScrolling ? session.isScrollAtBottomOrShort : session.currentPageIndex == session.pages.count - 1)
        let readEnd = selection.map(NSMaxRange)
            ?? (reachedEnd ? layoutText.utf16.count : min(currentVisibleEndUTF16Offset ?? 0, layoutText.utf16.count))
        let text: String
        let charOffset: Int
        if session.listeningParagraphs.isEmpty {
            text = layoutText
            charOffset = String(decoding: layoutText.utf16.prefix(readEnd), as: UTF16.self).count
        } else {
            // 精简 / 速览的正文里有 AI 简述，不能当原文引用；换回原文，并按段落对应到同一阅读位置。
            let raw = PureReadSpeechPlanner.paragraphs(in: session.chapterBody).map(Self.stripImageTokensForTTS)
            let map = session.displayState.displayToRawParagraph
            let next = PureReadPaginator.paragraphRanges(in: layoutText).firstIndex {
                selection == nil ? NSMaxRange($0) > readEnd : $0.location >= readEnd
            }
            let readCount = next.flatMap { map.indices.contains($0) ? max(0, map[$0]) : nil } ?? raw.count
            text = raw.joined(separator: "\n")
            charOffset = readCount >= raw.count ? text.count : raw.prefix(readCount).joined(separator: "\n").count
        }
        let source = container.companionChapterSource(book: activeBook, chapters: session.chapters)
        return PureReadCompanionContext(
            engine: container.companionEngine,
            aiService: container.aiService,
            bookKey: companionBookKey,
            bookTitle: activeBook.name,
            isPrivate: activeBook.isPrivate,
            source: source,
            anchor: PureReadReadingAnchor(chapterIndex: session.currentIndex, charOffset: charOffset),
            currentChapterText: text.isEmpty ? nil : text,
            lastReadAt: session.companionLastReadAt,
            typography: typographySpec,
            onJumpToText: jumpToCompanionText, highlights: session.tocHighlights
        )
    }

    private var characterPaper: PureReadCharacterPaperStyle {
        PureReadCharacterPaperStyle(theme: theme, isDark: isDarkReadingCanvas)
    }

    private func reloadKnownCharacters() async {
        let chapter = session.currentIndex
        let key = companionBookKey
        let insights = activeBook.isPrivate ? [] : await container.companionEngine.store.insights(bookKey: key, upToChapter: chapter)
        guard !Task.isCancelled, key == companionBookKey, chapter == session.currentIndex else { return }
        session.companionInsights = insights
        session.characterIndexChapter = chapter
        rebuildCharacterIndex()
    }

    private func rebuildCharacterIndex() {
        guard session.characterIndexChapter == session.currentIndex else { return }
        let chapter = session.currentIndex
        let filtered = readCharacterInsights
        session.characterIndexTask?.cancel()
        session.characterIndexGeneration &+= 1
        let generation = session.characterIndexGeneration
        if filtered.isEmpty {
            session.characterIndex = PureReadCharacterIndex(insights: [])
            recomputeChapterEntityMarks()
            return
        }
        session.characterIndexTask = Task { @MainActor in
            let built = await Task.detached(priority: .userInitiated) {
                PureReadCharacterIndex(insights: filtered)
            }.value
            guard !Task.isCancelled,
                  session.characterIndexGeneration == generation,
                  session.characterIndexChapter == chapter,
                  session.currentIndex == chapter else { return }
            session.characterIndex = built
            recomputeChapterEntityMarks()
        }
    }

    private var readCharacterInsights: [PureReadChapterInsight] {
        let chapter = session.currentIndex
        guard session.characterIndexChapter == chapter, !activeBook.isPrivate else { return [] }
        // 当前位置之前都算已读。严格只纳入当前章之前的章节笔记：当前章即使已有缓存笔记，也绝不能提前将章末揭晓的别名/真身灌入整章虚线索引造成剧透。
        return session.companionInsights.filter { $0.chapterIndex < chapter }
    }

    private func visibleCharacterInsights(_ ctx: PureReadCompanionContext) -> [PureReadChapterInsight] {
        guard session.characterIndexChapter == session.currentIndex, !activeBook.isPrivate else { return [] }
        let anchorChapter = ctx.anchor.chapterIndex
        // 严格以上下文锚点所在章为边界（听书防剧透时可能早于当前页），绝不带入锚点之后的章节笔记。
        let prior = session.companionInsights.filter { $0.chapterIndex < anchorChapter }
        let currentText = ctx.currentChapterText ?? ""
        // 读至章中任意位置均严格遵守反剧透边界，仅在到达锚点所在章末尾时才纳入该章完整笔记。
        guard !currentText.isEmpty, ctx.anchor.charOffset >= currentText.count else {
            return prior
        }
        let withAnchorChapter = session.companionInsights.filter { $0.chapterIndex <= anchorChapter }
        return PureReadCharacterLookup.visibleInsights(
            withAnchorChapter, anchor: ctx.anchor, currentText: currentText
        )
    }

    private func recomputeChapterEntityMarks() {
        session.entityMarkTask?.cancel()
        session.entityMarkGeneration &+= 1
        let generation = session.entityMarkGeneration
        let chapter = session.currentIndex
        let identities = session.characterIndex.identities
        let returning = Set(identities.filter { $0.reunion(at: chapter, appearsHere: true) != nil }.map(\.name))
        guard prefs.aiEntityLinksEnabled, !activeBook.isPrivate,
              session.characterIndexChapter == chapter,
              session.chapterLayoutChapterIndex == chapter,
              !returning.isEmpty, !session.chapterLayoutText.isEmpty else {
            if !session.chapterEntityMarks.isEmpty { session.chapterEntityMarks = [] }
            return
        }
        let text = session.chapterLayoutText
        let title = session.chapterLayoutTitle ?? ""
        let titlePrefixLen = !title.isEmpty && text.hasPrefix(title) ? (title as NSString).length : 0
        session.entityMarkTask = Task { @MainActor in
            let marks = await Task.detached(priority: .utility) {
                PureReadEntityMentionMatcher.matchEntities(in: text, characters: identities.map(\.asCharacter))
                    .filter { $0.range.location >= titlePrefixLen && returning.contains($0.entityID) }
                    .map { PureReadInlineEntityMark(entityID: $0.entityID, isLore: false, range: $0.range) }
            }.value
            guard !Task.isCancelled, session.entityMarkGeneration == generation else { return }
            if session.chapterEntityMarks != marks { session.chapterEntityMarks = marks }
        }
    }

    /// 正文标记已经关联到人物身份，必要时用被点中的称呼作为卡片标题。
    private func handleTapInlineEntityMention(_ entityID: String, tappedEnd: Int) {
        let mark = session.chapterEntityMarks.first {
            $0.entityID == entityID && $0.range.location < tappedEnd && tappedEnd <= NSMaxRange($0.range)
        }
        let text = session.chapterLayoutText as NSString
        let tapped: String
        if let mark, NSMaxRange(mark.range) <= text.length {
            tapped = text.substring(with: mark.range)
        } else {
            tapped = entityID
        }
        openCharacterCard(name: tapped, at: mark?.range.location ?? max(0, tappedEnd - 1), entityID: entityID)
    }

    /// 选中文本恰好是已知人物的某个称呼时返回该称呼。
    private func knownCharacterName(matching picked: String) -> String? {
        let trimmed = picked.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 12 else { return nil }
        return session.characterIndexChapter == session.currentIndex
            && !session.characterIndex.identities(matching: trimmed).isEmpty ? trimmed : nil
    }

    private func openCharacterCard(name: String, at utf16Location: Int, entityID: String? = nil) {
        guard !activeBook.isPrivate else { return }
        let currentCtx = companionContext(selection: NSRange(location: utf16Location, length: (name as NSString).length))
        // 当前句仅用于从已知候选中消歧“点的是谁”，不写入上下文也不传给模型。
        let tappedLayout = session.chapterLayoutText.isEmpty ? session.chapterBody : session.chapterLayoutText
        let tappedEnd = min(tappedLayout.utf16.count, max(0, utf16Location + (name as NSString).length))
        let tappedPrefix = String(decoding: tappedLayout.utf16.prefix(tappedEnd), as: UTF16.self)
        let tappedSentence = Self.sentence(in: tappedPrefix, around: utf16Location)

        let listeningLimit = confirmedListeningTarget(for: currentCtx.anchor)
        let ctx: PureReadCompanionContext
        let onConfirmListeningProgress: (() -> Void)?
        if let listeningLimit {
            ctx = currentCtx.withAnchor(listeningLimit.anchor, currentChapterText: listeningLimit.chapterText)
            onConfirmListeningProgress = {
                confirmListeningProgress()
                openCharacterCard(name: name, at: utf16Location, entityID: entityID)
            }
        } else {
            ctx = currentCtx
            onConfirmListeningProgress = nil
        }

        let insights = visibleCharacterInsights(ctx)
        let index = PureReadCharacterIndex(insights: insights)
        guard let person = entityID.flatMap({ id in
                index.identities.first { $0.name == id && $0.allNames.contains(name) }
            })
            ?? PureReadCharacterLookup.resolve(
                tapped: name, contextSentence: tappedSentence,
                anchorChapter: ctx.anchor.chapterIndex, index: index
            ) else {
            let term = insights.reversed().lazy.compactMap { $0.terms.first { $0.term == name } }.first
            // 听书防剧透生效时，若确认位置前未出现该人物，不得落入词条检索或带出后文信息，直接显示空状态。
            let isUnseenCharacterUnderLimit = listeningLimit != nil && term == nil
                && (entityID != nil || knownCharacterName(matching: name) != nil)
            session.characterCardRequest = PureReadCharacterCardRequest(
                title: name,
                reminder: nil,
                context: ctx,
                term: isUnseenCharacterUnderLimit ? nil : (term ?? .init(term: name, explanation: "")),
                onConfirmListeningProgress: onConfirmListeningProgress
            )
            return
        }
        let title = insights.contains(where: { note in note.characters.contains { $0.name == person.name } })
            ? person.name : name
        // 确认位置更早时，不能假定人物已在确认锚点处出场，需按确认位置前已读正文核对，避免虚报久别重逢。
        let confirmedRead = PureReadAnchoredContext.readPrefix(ctx.currentChapterText ?? "", offset: ctx.anchor.charOffset)
        let appearsHere = listeningLimit == nil ? true : person.allNames.contains { confirmedRead.contains($0) }
        session.characterCardRequest = PureReadCharacterCardRequest(
            title: title,
            reminder: PureReadCharacterLookup.reminder(
                for: person, at: ctx.anchor.chapterIndex, insights: insights, appearsHere: appearsHere
            ),
            context: ctx,
            onConfirmListeningProgress: onConfirmListeningProgress
        )
    }

    private func askWho(_ picked: String) {
        guard !activeBook.isPrivate, let range = session.activeSelectionRange else { return }
        let selection = String(picked.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let current = companionContext()
        guard !selection.isEmpty, let text = current.currentChapterText else { return }
        let ns = text as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return }
        let readEnd = ns.substring(to: NSMaxRange(range)).count
        let ctx = current.withAnchor(.init(chapterIndex: current.anchor.chapterIndex, charOffset: readEnd))
        let read = PureReadAnchoredContext.readPrefix(text, offset: readEnd) as NSString
        let paragraphRange = read.paragraphRange(for: range)
        let paragraph = read.substring(with: paragraphRange).trimmingCharacters(in: .whitespacesAndNewlines)
        let insights = visibleCharacterInsights(ctx)
        let index = PureReadCharacterIndex(insights: insights)
        clearSelection()
        session.askWhoRequest = PureReadAskWhoRequest(
            selection: selection, paragraph: paragraph, paragraphStart: read.substring(to: paragraphRange.location).count,
            context: ctx, known: index.identities, index: index, insights: insights
        )
    }

    /// 取 UTF-16 位置所在的句子（按中文句末标点和换行切分）。
    static func sentence(in text: String, around utf16Location: Int) -> String {
        let ns = text as NSString
        guard ns.length > 0 else { return "" }
        let loc = min(max(0, utf16Location), ns.length - 1)
        let stops = CharacterSet(charactersIn: "。！？!?\n")
        var start = loc
        while start > 0, let scalar = UnicodeScalar(ns.character(at: start - 1)), !stops.contains(scalar) {
            start -= 1
        }
        var end = loc
        while end < ns.length, let scalar = UnicodeScalar(ns.character(at: end)), !stops.contains(scalar) {
            end += 1
        }
        if end < ns.length { end += 1 }
        return ns.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 翻章后只整理最近读过的一章。跳章不触发整本补齐，也不预读未来章节。
    private func scheduleCompanionPreprocess() {
        session.companionPreprocessTask?.cancel()
        session.companionAnalysisRunning = false
        let current = session.currentIndex
        guard automaticNotes, !activeBook.isPrivate, !session.chapters.isEmpty,
              let previous = session.readIndices.filter({ $0 < current }).max() else { return }
        let engine = container.companionEngine
        let ai = container.aiService
        let key = companionBookKey
        let source = container.companionChapterSource(book: activeBook, chapters: session.chapters)
        session.companionPreprocessTask = Task(priority: .background) { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, !(await ai.loadAPIKey()).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            defer {
                if !Task.isCancelled, key == companionBookKey { session.companionAnalysisRunning = false }
            }
            let produced = await engine.preprocess(bookKey: key, source: source, chapters: [previous]) {
                guard !Task.isCancelled, key == companionBookKey else { return }
                session.companionAnalysisRunning = true
            }
            guard !Task.isCancelled, key == companionBookKey, !produced.isEmpty else { return }
            await reloadKnownCharacters()
        }
    }

    private var isNearEndOfChapter: Bool {
        guard !session.isLoading, !session.chapters.isEmpty else { return false }
        if pageMode.isPaginated {
            return !session.pages.isEmpty && session.currentPageIndex >= max(0, session.pages.count - 2)
        }
        return session.isScrollAtBottomOrShort
    }

    private var activeReadingLowDensityRun: PureReadLowDensityRun? {
        guard lowDensityHintEnabled,
              !activeBook.isPrivate,
              isNearEndOfChapter,
              !session.showBookCompletionNudge,
              session.reentryGapDays == nil,
              !session.showChrome, !session.showTOCDrawer, !session.showSettingsSheet, !session.isLoading,
              let run = session.upcomingLowDensityRun,
              run.afterChapter == session.currentIndex else { return nil }
        let dismissKey = "\(companionBookKey)#\(run.dismissalKey)"
        return session.dismissedLowDensityKeys.contains(dismissKey) ? nil : run
    }

    private func dismissReadingLowDensityHint(_ run: PureReadLowDensityRun) {
        session.dismissedLowDensityKeys.insert("\(companionBookKey)#\(run.dismissalKey)")
        withAnimation(PRMotion.fade) {
            if session.upcomingLowDensityRun == run {
                session.upcomingLowDensityRun = nil
            }
        }
    }

    /// 开启「水章提示」后，进入第 N 章时后台评估 N+1…N+3 的密度（仅存密度与指纹，绝不剧透）。
    private func scheduleLowDensityLookahead(force: Bool) {
        let current = session.currentIndex
        let key = companionBookKey
        let chapterKey = "\(key)#\(current)"
        if !force, session.lastLowDensityChapterKey == chapterKey {
            return
        }
        session.lowDensityLookaheadTask?.cancel()
        session.lowDensityLookaheadTask = nil
        session.upcomingLowDensityRun = nil
        guard lowDensityHintEnabled, !activeBook.isPrivate, !session.chapters.isEmpty else {
            session.lastLowDensityChapterKey = nil
            return
        }
        session.lastLowDensityChapterKey = chapterKey
        let engine = container.companionEngine
        let ai = container.aiService
        let source = container.companionChapterSource(book: activeBook, chapters: session.chapters, allowFetch: false)
        session.lowDensityLookaheadTask = Task(priority: .background) { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled,
                  !(await ai.loadAPIKey()).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let run = await engine.evaluateUpcomingDensities(
                bookKey: key,
                source: source,
                afterChapter: current
            )
            guard !Task.isCancelled, key == companionBookKey, session.currentIndex == current else { return }
            if let run, !session.dismissedLowDensityKeys.contains("\(key)#\(run.dismissalKey)") {
                session.upcomingLowDensityRun = run
            } else {
                session.upcomingLowDensityRun = nil
            }
        }
    }

    /// 首次打开书时识别书籍类型（已有则跳过，手动设定不会被覆盖）。
    private func ensureCompanionGenre() {
        guard automaticNotes, !activeBook.isPrivate, !session.chapters.isEmpty, session.companionGenreTask == nil else { return }
        let engine = container.companionEngine
        let ai = container.aiService
        let key = companionBookKey
        let book = activeBook
        let ctx = companionContext()
        session.companionGenreTask = Task(priority: .background) {
            guard await engine.store.genre(bookKey: key) == nil else { return }
            let apiKey = await ai.loadAPIKey()
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard !Task.isCancelled else { return }
            let firstReadable: String
            if ctx.anchor.chapterIndex == 0 {
                firstReadable = String((ctx.currentChapterText ?? "").prefix(ctx.anchor.charOffset))
            } else if ctx.source.isRead(0, at: ctx.anchor) {
                firstReadable = await ctx.source.loadText(0) ?? ""
            } else {
                firstReadable = ""
            }
            guard !Task.isCancelled else { return }
            _ = await engine.ensureGenre(
                bookKey: key, bookTitle: book.name, author: book.author,
                intro: book.intro ?? "", opening: String(firstReadable.prefix(3000))
            )
        }
    }

    private func repaginate(
        landOnLastPage: Bool = false,
        digestAnchor: DigestRepaginateAnchor? = nil,
        positionAnchor: LayoutPositionAnchor? = nil
    ) {
        let resolvedAnchor = positionAnchor
            ?? ((!landOnLastPage && digestAnchor == nil) ? captureCurrentLayoutPositionAnchor() : nil)
        guard let layout = buildChapterLayout(title: displayedCurrentChapterTitle ?? "", body: session.chapterBody) else {
            session.pendingLandOnLastPage = landOnLastPage
            return
        }
        applyLayout(
            layout,
            landOnLastPage: landOnLastPage,
            digestAnchor: digestAnchor,
            positionAnchor: resolvedAnchor
        )
    }

    private func applyBrightnessIfNeeded() {
        if prefs.useSystemBrightness {
            if let original = session.savedSystemBrightness {
                UIScreen.main.brightness = original
            }
        } else {
            UIScreen.main.brightness = CGFloat(prefs.manualBrightness)
        }
    }

    private func syncVolumeKeyState() {
        session.volumeKeyController.update(
            enabled: prefs.volumeKeyEnabled,
            suspended: isAnyReaderOverlayPresented || isReadAloudVolumeKeySuspended,
            invertDirection: prefs.volumeKeyInvert
        )
    }

    private func bootstrap() async {
        session.isBootstrapping = true
        defer { session.isBootstrapping = false }
        session.isLoading = true
        resetStaleExtraDimIfNeeded()
        let previousLastReadAt = activeBook.lastReadAt
        do {
            var stored = try await container.libraryStore.loadChapters(bookUrl: activeBook.bookUrl)
            if stored.isEmpty && !activeBook.isLocal,
               let source = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }) {
                stored = try await container.sourceService.fetchChapters(book: activeBook, source: source)
                try await container.libraryStore.replaceChapters(stored, forBookUrl: activeBook.bookUrl)
            }
            session.chapters = stored
            let coldAnchor = session.pendingInitialAnchor ?? initialCorpusAnchor
            session.companionLastReadAt = previousLastReadAt
            if activeBook.isLocal {
                let bookDir = await container.localBookStore.bookDirectory(for: activeBook.bookUrl)
                PureReadInlineImageCache.shared.setActiveLocalBook(
                    bookUrl: activeBook.bookUrl,
                    imagesDirectory: bookDir.appendingPathComponent("images", isDirectory: true)
                )
                session.epubExtras = await container.localBookStore.loadChapterExtras(bookUrl: activeBook.bookUrl)
            } else {
                PureReadInlineImageCache.shared.setActiveLocalBook(bookUrl: activeBook.bookUrl, imagesDirectory: nil)
            }
            guard !stored.isEmpty else {
                session.isLoading = false
                session.errorMessage = "本书暂无可读章节"
                PureReadDiagnostics.shared.record(
                    .warning,
                    category: "reader",
                    message: "《\(activeBook.name)》目录为空，无法加载正文"
                )
                return
            }
            if let coldAnchor,
               let anchorTargetIdx = await resolveTargetChapterIndex(for: coldAnchor) {
                session.currentIndex = anchorTargetIdx
            } else {
                let initialIdx = min(max(0, activeBook.currentChapterIndex), stored.count - 1)
                session.currentIndex = stored[initialIdx].isVolume
                    ? (nextReadableChapterIndex(after: initialIdx) ?? initialIdx)
                    : initialIdx
            }
            if session.pendingInitialAnchor == nil, activeBook.currentChapterPosition > 0 {
                session.pendingInitialPageIndex = activeBook.currentChapterPosition
            }
            if let coldAnchor, (coldAnchor.footnoteLabel?.isEmpty ?? true) {
                session.pendingLayoutAnchor = coldAnchor
                session.pendingLayoutAnchorChapterIndex = session.currentIndex
            }
            let targetIndex = session.currentIndex
            let bookURL = activeBook.bookUrl
            async let readIndicesLoad = container.chapterCacheStore.readIndices(bookUrl: bookURL)
            async let highlightsLoad: Void = reloadTOCHighlights()
            async let chapterLoad: Void = loadChapter(at: targetIndex)
            let loadedReadIndices = await readIndicesLoad
            _ = await (highlightsLoad, chapterLoad)
            if !loadedReadIndices.isEmpty {
                session.readIndices.formUnion(loadedReadIndices)
            }
            if let prevRead = previousLastReadAt {
                let gap = Date().timeIntervalSince(prevRead)
                if gap > 14 * 86_400 && session.currentIndex >= 5 && !activeBook.isPrivate {
                    session.reentryUsesDeepCatchUp = true
                    showReentryRecapPill(days: max(14, Int(gap / 86_400)))
                } else if gap > 7 * 86_400 && session.currentIndex > 0 && !activeBook.isPrivate {
                    let hasAPIKey = !(await container.aiService.loadAPIKey())
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty
                    if hasAPIKey {
                        session.reentryUsesDeepCatchUp = false
                        showReentryRecapPill(days: max(7, Int(gap / 86_400)))
                    }
                }
            }
            session.isBootstrapping = false
            Task { await reloadKnownCharacters() }
            ensureCompanionGenre()
            scheduleCompanionPreprocess()
            if let pendingAnchor = session.pendingInitialAnchor {
                await performJumpToCorpusAnchor(pendingAnchor, recordReturnPoint: false)
            }
        } catch {
            session.errorMessage = error.localizedDescription
            session.isLoading = false
            PureReadDiagnostics.shared.record(
                .error,
                category: "reader",
                message: "初始化《\(activeBook.name)》章节目录失败：\(error.localizedDescription)"
            )
        }
    }

    private func goChapter(_ index: Int, landOnLastPage: Bool = false) async {
        guard session.chapters.indices.contains(index) else { return }
        recordPageTurnActivity()
        var resolved = index
        if session.chapters[resolved].isVolume {
            let goingForward = index >= session.currentIndex
            if goingForward, let next = nextReadableChapterIndex(after: resolved) {
                resolved = next
            } else if !goingForward, let prev = previousReadableChapterIndex(before: resolved) {
                resolved = prev
            }
        }
        if hasAudioOverlayForThisBook && !session.pendingJumpToSpokenSegment {
            let spokenIdx = container.audioController.currentChapterIndex
            if spokenIdx != nil && spokenIdx != resolved {
                session.speechFollowsUserPage = false
            }
        }
        await loadChapter(at: resolved, landOnLastPage: landOnLastPage)
    }

    /// 后台异步写入全文搜索 FTS5 索引（严禁阻塞主线程翻页）。
    private func scheduleFTSIndex(for chapter: PureReadChapter, bookURL: String, rawBody: String) {
        guard !rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let ftsStore = container.libraryStore.fts
        Task(priority: .utility) {
            try? await ftsStore.indexChapterContent(
                bookUrl: bookURL,
                chapterUrl: chapter.url,
                chapterIndex: chapter.index,
                title: chapter.title,
                content: rawBody
            )
        }
    }

    /// 在目标引文上触发 2 秒柔和双相脉冲临时高亮（不写入永久 `PureReadHighlightStore`）。
    private func triggerPulseHighlight(quote: String, range: NSRange?, chapterIndex: Int) {
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        session.pulseHighlightTask?.cancel()
        session.pulseHighlightChapterIndex = chapterIndex
        session.pulseHighlightRange = range
        session.pulseHighlightQuote = trimmed
        session.pulseHighlightPhase = 0
        session.pulseHighlightTask = Task { @MainActor [weak session] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let session else { return }
            session.pulseHighlightPhase = 1
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            session.pulseHighlightPhase = 0
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled else { return }
            session.pulseHighlightQuote = nil
            session.pulseHighlightRange = nil
            session.pulseHighlightChapterIndex = nil
            session.pulseHighlightTask = nil
        }
    }

    /// 在给定排版正文与页切片内执行 5 级容错锚点页码与高亮区间解析。
    private func resolveAnchorInLayout(
        _ anchor: CorpusAnchor,
        layoutText: String,
        pages: [PureReadPageSlice]
    ) -> (pageIndex: Int, quote: String, range: NSRange?)? {
        guard !layoutText.isEmpty, !pages.isEmpty else { return nil }
        if let layoutResolved = anchor.resolve(in: layoutText) {
            let matchedRange = layoutResolved.range
            let matchedText = (layoutText as NSString).substring(with: matchedRange)
            let targetLoc = matchedRange.location
            let targetPage: Int
            if let matchedPage = pages.firstIndex(where: { page in
                targetLoc >= page.range.location && targetLoc < NSMaxRange(page.range)
            }) {
                targetPage = matchedPage
            } else if let nearestPage = pages.enumerated().min(by: {
                abs($0.element.range.location - targetLoc) < abs($1.element.range.location - targetLoc)
            })?.offset {
                targetPage = nearestPage
            } else {
                targetPage = 0
            }
            return (pageIndex: targetPage, quote: matchedText, range: matchedRange)
        }

        if layoutText != session.chapterBody,
           let bodyResolved = anchor.resolve(in: session.chapterBody) {
            let matchedRange = bodyResolved.range
            let matchedText = zhConvertMode.convert((session.chapterBody as NSString).substring(with: matchedRange))
            let approxPage: Int
            if pages.isEmpty {
                approxPage = 0
            } else {
                let bodyLen = max(1, (session.chapterBody as NSString).length)
                let ratio = min(1.0, max(0.0, Double(matchedRange.location) / Double(bodyLen)))
                approxPage = min(pages.count - 1, max(0, Int(ratio * Double(pages.count))))
            }
            return (pageIndex: approxPage, quote: matchedText, range: matchedRange)
        }

        let trimmedQuote = anchor.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuote.isEmpty {
            let fallbackQuote = zhConvertMode.convert(trimmedQuote)
            let approxPage: Int
            if !pages.isEmpty, anchor.para > 0 {
                let paraCount = max(1, PureReadPaginator.paragraphRanges(in: layoutText).count)
                let ratio = min(1.0, max(0.0, Double(anchor.para) / Double(paraCount)))
                approxPage = min(pages.count - 1, max(0, Int(ratio * Double(pages.count))))
            } else {
                approxPage = session.currentPageIndex
            }
            return (pageIndex: approxPage, quote: fallbackQuote, range: nil)
        }

        return nil
    }

    private func jumpToCompanionText(chapter: Int, quote: String) {
        guard session.chapters.indices.contains(chapter),
              chapter <= session.currentIndex || session.readIndices.contains(chapter) else { return }
        closeCharacterCard()
        companion = nil
        if quote.isEmpty {
            recordReturnPointIfNeeded(targetChapterIndex: chapter)
            Task {
                if chapter != session.currentIndex { await goChapter(chapter) }
                if session.currentIndex == chapter { jumpToChapterStart() }
            }
        } else {
            let ord = Int32(clamping: session.chapters[chapter].index * 1024)
            jumpToCorpusAnchor(.init(ord: ord, quote: quote))
        }
    }

    /// 响应 AI 原文引用卡「定位至阅读器正文」：压入返回点 -> 解析 `ord` 跨源章号 -> 跳章 -> 脚注直弹或 5 级容错重定位 + 2 秒脉冲高亮。
    private func jumpToCorpusAnchor(_ anchor: CorpusAnchor) {
        companion = nil
        Task { @MainActor in
            await performJumpToCorpusAnchor(anchor, recordReturnPoint: true)
        }
    }

    @MainActor
    private func clearStaleChapterLayout() {
        resetInteractivePageTurn()
        session.previewLayout = PureReadPreviewLayout()
        session.displayState = PureReadReaderSession.ChapterDisplayState()
        session.chapterLayoutChapterIndex = nil
        session.chapterEntityMarks = []
        session.chapterParaCommentSummary = nil
        session.paraCommentLoadTask?.cancel()
        session.paraCommentLoadTask = nil
        session.chapterBody = ""
    }

    @MainActor
    private func resolveTargetChapterIndex(for anchor: CorpusAnchor) async -> Int? {
        guard !session.chapters.isEmpty else { return nil }
        let fallbackIdx = min(max(0, Int(anchor.ord / 1024)), session.chapters.count - 1)
        let rawTarget = fallbackIdx
        let targetIdx = session.chapters.firstIndex(where: { $0.index == rawTarget })
            ?? min(max(0, rawTarget), session.chapters.count - 1)
        return session.chapters[targetIdx].isVolume
            ? (nextReadableChapterIndex(after: targetIdx) ?? targetIdx)
            : targetIdx
    }

    @MainActor
    private func performJumpToCorpusAnchor(_ anchor: CorpusAnchor, recordReturnPoint: Bool) async {
        guard !session.chapters.isEmpty else { return }
        guard let targetIdx = await resolveTargetChapterIndex(for: anchor) else { return }

        if recordReturnPoint {
            recordReturnPointIfNeeded(targetChapterIndex: targetIdx)
        }
        let hasFootnote = !(anchor.footnoteLabel?.isEmpty ?? true)
        if !hasFootnote {
            session.pendingLayoutAnchor = anchor
            session.pendingLayoutAnchorChapterIndex = targetIdx
        }
        if targetIdx != session.currentIndex || (session.chapterBody.isEmpty && session.errorMessage == nil) {
            if targetIdx != session.currentIndex {
                clearStaleChapterLayout()
            }
            await goChapter(targetIdx)
            guard session.currentIndex == targetIdx else { return }
        }

        if let fn = anchor.footnoteLabel, !fn.isEmpty {
            session.pendingInitialAnchor = nil
            handleTapFootnote(label: fn)
            return
        }

        if session.pendingLayoutAnchor == nil && session.chapterLayoutChapterIndex == targetIdx {
            session.pendingInitialAnchor = nil
            return
        }

        let hasMatchingLayout = !session.pages.isEmpty
            && !session.chapterLayoutText.isEmpty
            && session.chapterLayoutChapterIndex == targetIdx
            && session.currentIndex == targetIdx
        guard hasMatchingLayout else {
            session.pendingLayoutAnchor = anchor
            session.pendingLayoutAnchorChapterIndex = targetIdx
            return
        }

        let quote = anchor.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !session.listeningParagraphs.isEmpty, !quote.isEmpty,
           !session.chapterLayoutText.contains(quote), session.chapterBody.contains(quote) {
            // 引文在折叠段里：重排时展开所在的组，再由待定锚点定位。
            session.pendingLayoutAnchor = anchor
            session.pendingLayoutAnchorChapterIndex = targetIdx
            repaginate()
            return
        }

        session.pendingLayoutAnchor = nil
        session.pendingLayoutAnchorChapterIndex = nil
        session.pendingInitialAnchor = nil
        let layoutTarget = session.chapterLayoutText
        if let resolved = resolveAnchorInLayout(anchor, layoutText: layoutTarget, pages: session.pages) {
            if session.pages.indices.contains(resolved.pageIndex) {
                session.currentPageIndex = resolved.pageIndex
                session.autoReadScrollY = session.pages[resolved.pageIndex].originY
                session.focusedParagraphIndex = session.pages[resolved.pageIndex].firstParagraphIndex
                if pageMode == .scroll {
                    if let position = resolved.range?.location,
                       let paragraph = PureReadPaginator.paragraphRanges(in: layoutTarget).firstIndex(where: { NSLocationInRange(position, $0) }) {
                        session.focusedParagraphIndex = paragraph
                    }
                    session.focusScrollToken = UUID()
                }
                persistPagePositionOnly(
                    index: session.currentIndex,
                    pageIndex: session.currentPageIndex,
                    title: currentChapter?.title ?? ""
                )
            }
            triggerPulseHighlight(
                quote: resolved.quote,
                range: resolved.range,
                chapterIndex: session.currentIndex
            )
        }
    }

    private func fetchOrReadRawChapter(at index: Int) async throws -> String {
        guard session.chapters.indices.contains(index) else { return "" }
        let chapter = session.chapters[index]
        let book = activeBook
        let nextURL = session.chapters.indices.contains(index + 1) ? session.chapters[index + 1].url : nil
        let cached = await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: index)
        try Task.checkCancellation()
        let body: String
        if let cached { body = cached }
        else if book.isLocal { body = "" }
        else { body = try await fetchRemoteChapter(chapter, at: index, book: book, nextURL: nextURL) }
        scheduleFTSIndex(for: chapter, bookURL: book.bookUrl, rawBody: body)
        return body
    }

    private func fetchRemoteChapter(
        _ chapter: PureReadChapter, at index: Int, book: PureReadBook, nextURL: String?, refresh: Bool = false
    ) async throws -> String {
        guard let source = container.sources.first(where: { $0.bookSourceUrl == book.origin }) else {
            throw NSError(domain: "PureReadSource", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该书对应的书源"])
        }
        let body = try await container.sourceService.fetchChapterContent(
            chapter: chapter, book: book, source: source, nextChapterUrl: nextURL
        )
        try Task.checkCancellation()
        let cache = container.chapterCacheStore
        if refresh && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw NSError(domain: "PureReadSource", code: 404, userInfo: [NSLocalizedDescriptionKey: "书源返回的正文为空"])
        }
        if refresh, await cache.isDownloaded(bookUrl: book.bookUrl, chapterIndex: index) {
            try await cache.savePermanentDownload(bookUrl: book.bookUrl, chapterIndex: index, content: body)
        } else {
            try? await cache.saveTemporaryCache(bookUrl: book.bookUrl, chapterIndex: index, content: body)
        }
        return body
    }

    private func loadChapter(
        at index: Int,
        landOnLastPage: Bool = false,
        countReadingWords: Bool = true,
        refresh: Bool = false
    ) async {
        guard session.chapters.indices.contains(index) else {
            session.isLoading = false
            return
        }
        if session.pendingLayoutAnchorChapterIndex != index {
            session.pendingLayoutAnchor = nil
            session.pendingLayoutAnchorChapterIndex = nil
        }
        let isSwitchingChapter = index != session.currentIndex
            || (session.chapterLayoutChapterIndex != nil && session.chapterLayoutChapterIndex != index)
        if isSwitchingChapter {
            clearStaleChapterLayout()
            session.currentIndex = index
        }
        if session.pulseHighlightChapterIndex != nil && session.pulseHighlightChapterIndex != index {
            session.pulseHighlightTask?.cancel()
            session.pulseHighlightTask = nil
            session.pulseHighlightQuote = nil
            session.pulseHighlightRange = nil
            session.pulseHighlightChapterIndex = nil
        }
        session.loadGeneration &+= 1
        let myGen = session.loadGeneration
        session.errorMessage = nil
        session.circuitRetryUntil = nil
        session.circuitHost = nil
        let chapter = session.chapters[index]
        PureReadCrashReporter.shared.setBreadcrumb(
            "reader.chapter 《\(activeBook.name)》 ch=\(index + 1)/\(session.chapters.count) \(chapter.title)"
        )
        let layoutSig = currentLayoutCacheSignature

        if !refresh, let memoBody = session.prefetchedBodies[index] {
            guard session.loadGeneration == myGen else { return }
            session.currentIndex = index
            session.chapterBody = memoBody
            if countReadingWords { session.sessionWordsRead += memoBody.count }
            if let memoLayout = session.prefetchedLayouts[index],
               session.prefetchedLayoutSpecs[index] == layoutSig,
               !memoLayout.pages.isEmpty {
                session.currentPageIndex = 0
                applyLayout(memoLayout, landOnLastPage: landOnLastPage)
            } else {
                session.currentPageIndex = 0
                if let layout = buildChapterLayout(title: applyTitleReplaceRules(chapter.title), body: memoBody) {
                    session.prefetchedLayouts[index] = layout
                    session.prefetchedLayoutSpecs[index] = layoutSig
                    applyLayout(layout, landOnLastPage: landOnLastPage)
                } else {
                    session.pendingLandOnLastPage = landOnLastPage
                }
            }
            session.isLoading = false
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
            loadReadingSpeechMarksIfNeeded()
            return
        }

        let book = activeBook
        let nextURL = session.chapters.indices.contains(index + 1) ? session.chapters[index + 1].url : nil
        let cached = refresh ? nil : await container.loadCachedOrLocalChapterBody(book: book, chapterIndex: index)
        guard session.loadGeneration == myGen else { return }
        defer {
            if session.loadGeneration == myGen {
                session.isLoading = false
            }
        }

        do {
            let rawText: String
            if let cached { rawText = cached }
            else if book.isLocal { rawText = "" }
            else {
                if !refresh { session.isLoading = true }
                rawText = try await fetchRemoteChapter(chapter, at: index, book: book, nextURL: nextURL, refresh: refresh)
            }
            guard session.loadGeneration == myGen else { return }
            if refresh {
                session.pendingInitialPageIndex = session.currentPageIndex
                session.prefetchedLayouts[index] = nil
                session.prefetchedLayoutSpecs[index] = nil
            }
            scheduleFTSIndex(for: chapter, bookURL: book.bookUrl, rawBody: rawText)
            let scopedRules: [PureReadReplaceRule] = prefs.enableReplaceRules
                ? container.replaceRules.filter {
                    $0.isEnabled && $0.scopeContent && $0.matchesScope(bookName: book.name, sourceUrl: book.origin)
                }
                : []
            let convertMode = zhConvertMode
            let paragraphIndent = prefs.paragraphIndent
            let cjkAutoSpacing = typographySpec.cjkAutoSpacing
            let chapterTitle = applyTitleReplaceRules(chapter.title)
            let processed = await Task.detached(priority: .userInitiated) { () -> (finalBody: String, prepared: (title: String, body: String)) in
                var cleaned = rawText
                for rule in scopedRules {
                    if Task.isCancelled { break }
                    cleaned = rule.apply(to: cleaned)
                }
                let finalBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
                let prepared = PureReadPaginator.prepareChapterText(
                    title: chapterTitle,
                    body: finalBody,
                    convertMode: convertMode,
                    paragraphIndent: paragraphIndent,
                    cjkAutoSpacing: cjkAutoSpacing
                )
                return (finalBody, prepared)
            }.value
            guard !Task.isCancelled, session.loadGeneration == myGen else { return }
            let finalBody = processed.finalBody
            session.prefetchedBodies[index] = finalBody
            session.chapterBody = finalBody
            if countReadingWords { session.sessionWordsRead += finalBody.count }
            session.currentPageIndex = 0
            if let layout = buildChapterLayout(title: chapterTitle, body: finalBody, prepared: processed.prepared) {
                session.prefetchedLayouts[index] = layout
                session.prefetchedLayoutSpecs[index] = layoutSig
                applyLayout(layout, landOnLastPage: landOnLastPage)
            } else {
                session.pendingLandOnLastPage = landOnLastPage
            }
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
            loadReadingSpeechMarksIfNeeded()
        } catch {
            guard session.loadGeneration == myGen else { return }
            if refresh, !session.chapterBody.isEmpty {
                Toast.show("重新获取失败，已保留原文：\(error.localizedDescription)")
                return
            }
            if let netErr = error as? PureReadNetworkError,
               case .circuitOpen(let host, let retryAfter) = netErr {
                session.circuitHost = host
                session.circuitRetryUntil = Date().addingTimeInterval(max(1, retryAfter))
            } else if !activeBook.isLocal {
                let candidateHost = URL(string: chapter.url)?.host ?? URL(string: activeBook.origin)?.host
                if let host = candidateHost, !host.isEmpty {
                    let snap = await container.networkStack.flowController.snapshot(for: host)
                    if let openUntil = snap.circuitOpenUntil, openUntil > Date() {
                        session.circuitHost = host
                        session.circuitRetryUntil = openUntil
                    }
                }
            }
            session.errorMessage = error.localizedDescription
            PureReadDiagnostics.shared.record(
                .error,
                category: "reader",
                message: "加载《\(activeBook.name)》第 \(index + 1) 章（\(chapter.title)）失败：\(error.localizedDescription)"
            )
        }
    }

    private func persistPagePositionOnly(index: Int, pageIndex: Int, title: String) {
        // 防抖落库且不再在每次章内翻页时修改 @Published container.books（避免向整个 App 广播重绘），退章/退页/退后台时立即刷盘并同步书架。
        let bookUrl = activeBook.bookUrl
        let clampedPage = max(0, pageIndex)
        session.persistPagePositionTask?.cancel()
        session.persistPagePositionTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            try? await container.libraryStore.updateReadingProgress(
                bookUrl: bookUrl,
                chapterIndex: index,
                chapterPosition: clampedPage,
                chapterTitle: title
            )
        }
    }

    private func applyPendingShelfSyncIfNeeded() {
        guard let pending = session.pendingShelfSync else { return }
        session.pendingShelfSync = nil
        if let shelfIdx = container.books.firstIndex(where: { $0.bookUrl == pending.bookUrl }) {
            var book = container.books[shelfIdx]
            book.currentChapterIndex = pending.index
            book.currentChapterPosition = pending.pagePos
            book.currentChapterTitle = pending.title
            book.lastReadAt = pending.readAt
            container.books[shelfIdx] = book
        }
    }

    private func flushPendingPagePositionNow() {
        session.persistPagePositionTask?.cancel()
        session.persistPagePositionTask = nil
        applyPendingShelfSyncIfNeeded()
        guard let title = currentChapter?.title else { return }
        let bookUrl = activeBook.bookUrl
        let idx = session.currentIndex
        let clampedPage = max(0, session.currentPageIndex)
        if let shelfIdx = container.books.firstIndex(where: { $0.bookUrl == bookUrl }),
           container.books[shelfIdx].currentChapterPosition != clampedPage {
            container.books[shelfIdx].currentChapterPosition = clampedPage
        }
        let store = container.libraryStore
        Task {
            try? await store.updateReadingProgress(
                bookUrl: bookUrl,
                chapterIndex: idx,
                chapterPosition: clampedPage,
                chapterTitle: title
            )
        }
    }

    private func persistChapterProgressInBackground(index: Int, title: String) {
        session.persistPagePositionTask?.cancel()
        session.persistPagePositionTask = nil
        let bookUrl = activeBook.bookUrl
        let pagePos = max(0, session.currentPageIndex)
        session.pendingShelfSync = (bookUrl, index, pagePos, title, Date())
        if usesNavigationPush {
            // 推入动画尚未结束时延迟回写 @Published container.books，避免底层书架在转场尾帧重排并在左缘闪出白线。
            let sess = session
            let appContainer = container
            pureReadAfterNavigationTransition {
                guard let pending = sess.pendingShelfSync else { return }
                sess.pendingShelfSync = nil
                if let shelfIdx = appContainer.books.firstIndex(where: { $0.bookUrl == pending.bookUrl }) {
                    var book = appContainer.books[shelfIdx]
                    book.currentChapterIndex = pending.index
                    book.currentChapterPosition = pending.pagePos
                    book.currentChapterTitle = pending.title
                    book.lastReadAt = pending.readAt
                    appContainer.books[shelfIdx] = book
                }
            }
        } else {
            applyPendingShelfSyncIfNeeded()
        }
        if !session.readIndices.contains(index) {
            session.readIndices.insert(index)
        }
        Task {
            await container.chapterCacheStore.markChapterRead(bookUrl: bookUrl, chapterIndex: index)
            try? await container.libraryStore.updateReadingProgress(
                bookUrl: bookUrl,
                chapterIndex: index,
                chapterPosition: pagePos,
                chapterTitle: title
            )
        }
    }

    private func scheduleAdjacentPrefetch(around anchorIndex: Int) {
        session.prefetchTask?.cancel()
        guard prefs.prefetchChapterCount > 0 else { return }
        let now = Date()
        let recentTurns = session.recentTurnTimestamps.filter { now.timeIntervalSince($0) <= 12 }.count
        let configuredAhead = min(10, prefs.prefetchChapterCount)
        let dynamicAhead = recentTurns >= 4 ? min(10, configuredAhead + 1) : configuredAhead
        let baseAhead = container.isOnWiFi ? dynamicAhead : min(1, configuredAhead)
        let effectiveAhead = PureReadPowerPolicy.shouldThrottleHeavyWork ? min(1, baseAhead) : baseAhead

        var targets: [Int] = []
        if let next1 = nextReadableChapterIndex(after: anchorIndex) {
            targets.append(next1)
        }
        if let prev1 = previousReadableChapterIndex(before: anchorIndex) {
            targets.append(prev1)
        }
        if effectiveAhead >= 2 {
            var cursor = targets.first ?? anchorIndex
            for _ in 2...effectiveAhead {
                guard let nextMore = nextReadableChapterIndex(after: cursor) else { break }
                targets.append(nextMore)
                cursor = nextMore
            }
        }
        let immediateLayoutTargets = PureReadPowerPolicy.shouldThrottleHeavyWork
            ? Set(targets.prefix(1))
            : Set(targets.prefix(2))
        let layoutSig = currentLayoutCacheSignature
        let keepRadius = max(6, effectiveAhead + 2)
        let enableReplace = prefs.enableReplaceRules
        let scopedRules: [PureReadReplaceRule] = enableReplace
            ? container.replaceRules.filter {
                $0.isEnabled && $0.scopeContent && $0.matchesScope(bookName: activeBook.name, sourceUrl: activeBook.origin)
            }
            : []

        let convertMode = zhConvertMode
        let paragraphIndent = prefs.paragraphIndent
        let cjkAutoSpacing = typographySpec.cjkAutoSpacing
        let deferForPush = usesNavigationPush

        session.prefetchTask = Task {
            if deferForPush {
                await pureReadWaitForNavigationTransition()
                if Task.isCancelled { return }
            }
            let keepRange = max(0, anchorIndex - 6)...min(max(0, session.chapters.count - 1), anchorIndex + keepRadius)
            for key in Array(session.prefetchedBodies.keys) where !keepRange.contains(key) {
                session.prefetchedBodies.removeValue(forKey: key)
                session.prefetchedLayouts.removeValue(forKey: key)
                session.prefetchedLayoutSpecs.removeValue(forKey: key)
            }

            for targetIdx in targets {
                if Task.isCancelled { return }
                let bodyText: String
                if let existing = session.prefetchedBodies[targetIdx] {
                    bodyText = existing
                } else if let raw = try? await fetchOrReadRawChapter(at: targetIdx) {
                    if Task.isCancelled { return }
                    let cleaned: String
                    if scopedRules.isEmpty {
                        cleaned = raw
                    } else {
                        cleaned = await Task.detached(priority: .utility) {
                            var output = raw
                            for rule in scopedRules {
                                if Task.isCancelled { break }
                                output = rule.apply(to: output)
                            }
                            return output
                        }.value
                    }
                    if Task.isCancelled { return }
                    bodyText = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
                    session.prefetchedBodies[targetIdx] = bodyText
                } else {
                    continue
                }
                let needsLayout = immediateLayoutTargets.contains(targetIdx)
                    && (session.prefetchedLayouts[targetIdx] == nil || session.prefetchedLayoutSpecs[targetIdx] != layoutSig)
                if needsLayout {
                    let chTitle = applyTitleReplaceRules(session.chapters[targetIdx].title)
                    let prepared = await Task.detached(priority: .utility) {
                        PureReadPaginator.prepareChapterText(
                            title: chTitle,
                            body: bodyText,
                            convertMode: convertMode,
                            paragraphIndent: paragraphIndent,
                            cjkAutoSpacing: cjkAutoSpacing
                        )
                    }.value
                    if Task.isCancelled { return }
                    if let layout = buildChapterLayout(title: chTitle, body: bodyText, prepared: prepared) {
                        session.prefetchedLayouts[targetIdx] = layout
                        session.prefetchedLayoutSpecs[targetIdx] = layoutSig
                    }
                }
            }
        }
    }

    private func refreshOfflineAndReadState() async {
        let bookURL = activeBook.bookUrl
        let read = await container.chapterCacheStore.readIndices(bookUrl: bookURL)
        let downloaded = await container.chapterCacheStore.downloadedIndices(bookUrl: bookURL)
        guard activeBook.bookUrl == bookURL else { return }
        if session.readIndices != read { session.readIndices = read }
        if session.downloadedIndices != downloaded { session.downloadedIndices = downloaded }
    }

    private func applyReplaceRules(_ text: String) -> String {
        guard prefs.enableReplaceRules else { return text }
        var result = text
        for rule in container.replaceRules where rule.isEnabled && rule.scopeContent {
            guard rule.matchesScope(bookName: activeBook.name, sourceUrl: activeBook.origin) else { continue }
            result = rule.apply(to: result)
        }
        return result
    }

    private func runFTSSearch() async {
        let q = session.ftsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            session.ftsHits = []
            session.ftsHasSearched = false
            session.ftsLastQuery = ""
            return
        }
        session.ftsIsSearching = true
        session.ftsLastQuery = q
        defer { session.ftsIsSearching = false }
        let maxIndex: Int? = session.ftsReadOnlyScope ? maxReadChapterIndex : nil
        if let urls = try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: activeBook.bookUrl,
            query: q,
            limit: 60,
            maxChapterIndex: maxIndex,
            orderByRelevance: true
        ) {
            var chapterByURL: [String: PureReadChapter] = [:]
            chapterByURL.reserveCapacity(session.chapters.count)
            for ch in session.chapters where chapterByURL[ch.url] == nil {
                chapterByURL[ch.url] = ch
            }
            // 严格保留 FTS5 BM25 相关性排序，不再按目录顺序覆写
            session.ftsHits = urls.compactMap { chapterByURL[$0] }
        } else {
            session.ftsHits = []
        }
        session.ftsHasSearched = true
    }

    private func findKeywordRange(in text: String, query: String) -> NSRange? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.isEmpty else { return nil }
        let ns = text as NSString
        let direct = ns.range(of: trimmed, options: [.caseInsensitive])
        if direct.location != NSNotFound, direct.length > 0 {
            return direct
        }
        let foldedText = PureReadCJKFolder.foldSimplifiedLengthPreserving(text) as NSString
        let foldedQuery = PureReadCJKFolder.foldSimplifiedLengthPreserving(trimmed)
        if foldedText.length == ns.length {
            let foldedFound = foldedText.range(of: foldedQuery, options: [.caseInsensitive])
            if foldedFound.location != NSNotFound, foldedFound.length > 0 {
                return foldedFound
            }
        }
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        for token in tokens {
            let r = ns.range(of: token, options: [.caseInsensitive])
            if r.location != NSNotFound, r.length > 0 {
                return r
            }
            if foldedText.length == ns.length {
                let fr = foldedText.range(of: PureReadCJKFolder.foldSimplifiedLengthPreserving(token), options: [.caseInsensitive])
                if fr.location != NSNotFound, fr.length > 0 {
                    return fr
                }
            }
        }
        return nil
    }

    // MARK: - 滚动阻尼跨章、熔断透明提示、EPUB 气泡脚注、聚光灯与 AI 正则净化辅助

    private func scrollBoundaryHintOverlay(hint: String) -> AnyView {
        let isTop = hint.contains("上一章")
        let isReady = hint.hasPrefix("松手")
        let icon = isTop ? (isReady ? "arrow.down.circle.fill" : "arrow.down") : (isReady ? "arrow.up.circle.fill" : "arrow.up")
        return AnyView(
            VStack {
                if !isTop { Spacer() }
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.caption.weight(.semibold))
                    Text(hint)
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(isReady ? theme.backgroundColor : theme.textColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    isReady ? theme.textColor : theme.backgroundColor.opacity(0.96),
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(theme.textColor.opacity(0.18), lineWidth: 0.6))
                .overlay {
                    if isExtraDimActive {
                        Capsule()
                            .fill(Color.black.opacity(min(0.72, prefs.extraDimOpacity) * 0.65))
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(.top, isTop ? (prefs.showHeader ? 46 : 16) : 0)
                .padding(.bottom, isTop ? 0 : (prefs.showFooter ? 42 : 20))
                if isTop { Spacer() }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
            .animation(PRMotion.fade, value: hint)
        )
    }

    private func scrollChapterEndPill(nextIndex: Int) -> AnyView {
        let nextTitle = session.chapters.indices.contains(nextIndex)
            ? applyTitleReplaceRules(session.chapters[nextIndex].title)
            : "下一章"
        return AnyView(
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        guard !session.isLoading else { return }
                        session.scrollBoundaryPullHint = nil
                        Task { await goChapter(nextIndex) }
                    } label: {
                        HStack(spacing: 6) {
                            Text("下一章 · \(nextTitle)")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(theme.textColor.opacity(0.84))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(theme.backgroundColor.opacity(0.95), in: Capsule())
                        .overlay(Capsule().strokeBorder(theme.textColor.opacity(0.18), lineWidth: 0.6))
                        .overlay {
                            if isExtraDimActive {
                                Capsule()
                                    .fill(Color.black.opacity(min(0.72, prefs.extraDimOpacity) * 0.65))
                                    .allowsHitTesting(false)
                            }
                        }
                        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, prefs.showFooter ? 42 : 20)
            }
            .transition(.opacity)
        )
    }

    private func circuitBreakerErrorView(host: String, retryUntil: Date) -> AnyView {
        // 有限时间点调度：倒计时归零后自动停止，绝不无限每秒空转唤醒 CPU/GPU。
        let now = Date()
        let remainingSec = max(0, min(180, Int(ceil(retryUntil.timeIntervalSince(now)))))
        let scheduleDates: [Date] = (0...remainingSec).map { now.addingTimeInterval(TimeInterval($0)) }
        return AnyView(
            TimelineView(.explicit(scheduleDates)) { context in
                let remaining = max(0, Int(ceil(retryUntil.timeIntervalSince(context.date))))
                VStack(spacing: 14) {
                    Image(systemName: remaining > 0 ? "bolt.shield" : "arrow.clockwise.circle")
                        .font(.title2)
                        .foregroundStyle(remaining > 0 ? ReadingTheme.statusWarning : ReadingTheme.accent)

                    Text(remaining > 0
                         ? "该书源暂时访问受限（约 \(remaining) 秒后可重试），建议先换源"
                         : "该书源已可重新访问，可立即重试或换源")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.textColor)
                        .multilineTextAlignment(.center)
                        .monospacedDigit()

                    Text("已自动暂停向 \(host) 的频繁重试，避免触发进一步访问限制。")
                        .font(.caption2)
                        .foregroundStyle(theme.textColor.opacity(0.58))
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        if !activeBook.isLocal {
                            Button("一键换源") {
                                session.showChangeSourceSheet = true
                            }
                            .readingProminentButtonStyle()
                        }
                        Button(remaining > 0 ? "稍后重试(\(remaining)s)" : "立即重试") {
                            Task { await loadChapter(at: session.currentIndex) }
                        }
                        .readingSecondaryButtonStyle()
                        .disabled(remaining > 0)

                        if let nextIdx = nextReadableChapterIndex(after: session.currentIndex) {
                            Button("下一章") {
                                Task { await goChapter(nextIdx) }
                            }
                            .readingSecondaryButtonStyle()
                        }
                    }
                }
                .padding(18)
                .background(theme.textColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(theme.textColor.opacity(0.12), lineWidth: 0.6)
                )
                .padding(.horizontal, 12)
            }
        )
    }

    private func handleTapFootnote(label: String) {
        let chapterKey = session.chapters.indices.contains(session.currentIndex) ? session.chapters[session.currentIndex].index : session.currentIndex
        let notes = session.epubExtras[chapterKey]?.footnotes ?? session.epubExtras[session.currentIndex]?.footnotes ?? []
        let normalized = label.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if let matched = notes.first(where: {
            $0.label == normalized || "[\($0.label)]" == label || $0.id == normalized
        }) {
            withAnimation(PRMotion.snappy) {
                session.activeFootnote = matched
            }
        } else {
            Toast.show("未找到「\(normalized)」对应的脚注说明")
        }
    }

    private func handleTapImage(filename: String, alt: String) {
        let expectedBookUrl = activeBook.bookUrl
        let expectedChapterIndex = session.currentIndex
        let cleanAlt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocalBook = activeBook.isLocal
        Task {
            var resolvedImage: UIImage? = nil
            if isLocalBook,
               !filename.lowercased().hasPrefix("http://"),
               !filename.lowercased().hasPrefix("https://"),
               let data = await container.localBookStore.loadBookImageData(bookUrl: expectedBookUrl, filename: filename) {
                resolvedImage = UIImage(data: data)
            }
            if resolvedImage == nil {
                resolvedImage = await PureReadInlineImageCache.shared.loadFullResolutionImage(token: filename)
            }
            guard !Task.isCancelled,
                  activeBook.bookUrl == expectedBookUrl,
                  session.currentIndex == expectedChapterIndex else { return }
            if let img = resolvedImage {
                session.lightboxImage = img
                session.lightboxCaption = cleanAlt
                withAnimation(PRMotion.standard) {
                    session.showLightbox = true
                }
            } else {
                Toast.show("插图文件缺失或无法加载", kind: .warning)
            }
        }
    }

    private func footnoteBubbleOverlay(footnote: PureReadEPUBFootnote) -> AnyView {
        AnyView(
            ZStack {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(PRMotion.fade) {
                            session.activeFootnote = nil
                    session.activeParaCommentRequest = nil
                    session.chapterParaCommentSummary = nil
                    session.paraCommentLoadTask?.cancel()
                    session.paraCommentLoadTask = nil
                        }
                    }

                VStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("[\(footnote.label)]")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.textColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(theme.textColor.opacity(0.10), in: Capsule())
                            Text("注释")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.textColor)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = footnote.text
                                Toast.show("已复制注释")
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(theme.textColor.opacity(0.68))
                            }
                            .buttonStyle(.plain)
                            Button {
                                withAnimation(PRMotion.fade) {
                                    session.activeFootnote = nil
                    session.activeParaCommentRequest = nil
                    session.chapterParaCommentSummary = nil
                    session.paraCommentLoadTask?.cancel()
                    session.paraCommentLoadTask = nil
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(theme.textColor.opacity(0.50))
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭注释")
                        }

                        Rectangle()
                            .fill(theme.textColor.opacity(0.12))
                            .frame(height: 0.6)

                        ScrollView {
                            Text(footnote.text)
                                .font(.subheadline)
                                .lineSpacing(5)
                                .foregroundStyle(theme.textColor.opacity(0.92))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 200)
                    }
                    .padding(16)
                    .background(theme.backgroundColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(theme.textColor.opacity(0.16), lineWidth: 0.6)
                    )
                    .overlay {
                        if isExtraDimActive {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.black.opacity(min(0.72, prefs.extraDimOpacity) * 0.65))
                                .allowsHitTesting(false)
                        }
                    }
                    .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 64)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        )
    }

    private func handleTapParagraphForFocus(paraIdx: Int, localPoint: CGPoint, in size: CGSize) -> Bool {
        guard prefs.focusDimmingEnabled, !session.showChrome, session.activeSelectedText == nil else { return false }
        let mapped = CGPoint(x: localPoint.x + prefs.marginLeft, y: localPoint.y + prefs.marginTop)
        let nx = mapped.x / max(1, size.width)
        let ny = mapped.y / max(1, size.height)
        let action = session.tapZoneConfig.action(at: CGPoint(x: nx, y: ny))

        // 仅在点击中区（或滚动模式）且命中非当前聚焦段时切换专注段，绝不破坏左右翻页热区与点击当前段呼出菜单
        if (action == .toggleMenu || pageMode == .scroll) && paraIdx != session.focusedParagraphIndex {
            noteSpeechBrowseActivity()
            session.focusedParagraphIndex = paraIdx
            return true
        }
        return false
    }

    private var focusStepOverlay: some View {
        let baseBottom: CGFloat = prefs.showFooter ? 36 : 14
        let audioLift: CGFloat = hasAudioOverlayForThisBook ? 64 : 0
        return VStack {
            Spacer()
            HStack {
                Spacer()
                Button {
                    advanceFocusedParagraph()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textColor.opacity(0.72))
                        .frame(width: 32, height: 32)
                        .background(theme.backgroundColor.opacity(0.92), in: Circle())
                        .overlay(Circle().strokeBorder(theme.textColor.opacity(0.18), lineWidth: 0.6))
                        .overlay {
                            if isExtraDimActive {
                                Circle()
                                    .fill(Color.black.opacity(min(0.72, prefs.extraDimOpacity) * 0.65))
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("聚焦下一段")
                .padding(.trailing, 8)
                .padding(.bottom, baseBottom + audioLift)
            }
        }
    }

    private func advanceFocusedParagraph() {
        if pageMode == .scroll {
            let paraCount = PureReadPaginator.paragraphRanges(in: session.chapterLayoutText).count
            guard paraCount > 0 else { return }
            let nextPara = session.focusedParagraphIndex + 1
            if nextPara < paraCount {
                session.focusedParagraphIndex = nextPara
                session.focusScrollToken = UUID()
            } else if !session.isLoading, let nextIdx = nextReadableChapterIndex(after: session.currentIndex) {
                Task { await goChapter(nextIdx) }
            }
            return
        }
        guard session.pages.indices.contains(session.currentPageIndex) else { return }
        let slice = session.pages[session.currentPageIndex]
        let nextPara = session.focusedParagraphIndex + 1
        if nextPara <= slice.lastParagraphIndex {
            session.focusedParagraphIndex = nextPara
        } else {
            turnPage(delta: 1)
        }
    }

    private func triggerAIRegexSuggestion() {
        guard !session.replaceAIRunning else { return }
        guard session.hasAIKeyForReplace else {
            session.replaceAIError = "尚未配置 AI API Key，请先在「我的 → AI 阅读助手」中填写后再使用智能生成。"
            return
        }
        let seed = (session.selectedParagraph?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? (session.selectedParagraph ?? session.replaceDraftPattern)
            : session.replaceDraftPattern
        guard !seed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        session.replaceAIRunning = true
        session.replaceAIError = nil
        let sampleChapter = session.chapterBody
        let bookTitle = activeBook.name
        let bookUrl = activeBook.bookUrl

        Task {
            do {
                let suggestion = try await container.aiService.suggestPurificationRegex(
                    selectedText: seed,
                    chapterText: sampleChapter,
                    bookTitle: bookTitle,
                    bookUrl: bookUrl
                )
                await MainActor.run {
                    self.session.replaceValidationTask?.cancel()
                    self.session.replaceValidationGeneration = UUID()
                    self.session.replaceDraftName = suggestion.name
                    self.session.replaceDraftPattern = suggestion.pattern
                    self.session.replaceDraftReplacement = suggestion.replacement
                    self.session.replaceDraftIsRegex = true
                    self.session.replaceAISuggestion = suggestion
                    self.session.replaceLiveValidation = suggestion
                    self.session.replaceAIRunning = false
                }
            } catch {
                await MainActor.run {
                    self.session.replaceAIError = "AI 生成失败：\(error.localizedDescription)"
                    self.session.replaceAIRunning = false
                }
            }
        }
    }

    private nonisolated static func evaluateReplaceDraft(
        pattern: String,
        replacement: String,
        isRegex: Bool,
        name: String,
        explanation: String,
        sampleText: String
    ) -> PureReadAIRegexSuggestion {
        if isRegex {
            return PureReadAIRegexValidator.evaluate(
                pattern: pattern,
                replacement: replacement,
                sampleText: sampleText,
                name: name.isEmpty ? "正则净化" : name,
                explanation: explanation
            )
        }
        let ns = sampleText as NSString
        var count = 0
        var samples: [String] = []
        var removed = 0
        var searchRange = NSRange(location: 0, length: ns.length)
        while searchRange.location < ns.length && count < 200 {
            let found = ns.range(of: pattern, options: [], range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }
            count += 1
            let matched = ns.substring(with: found)
            let delta = matched.count - replacement.count
            if delta > 0 { removed += delta }
            if samples.count < 3 { samples.append(String(matched.prefix(80))) }
            let nextLoc = found.location + found.length
            searchRange = NSRange(location: nextLoc, length: max(0, ns.length - nextLoc))
        }
        let ratio = min(1.0, Double(removed) / Double(max(1, sampleText.count)))
        let highRisk = ratio > 0.30
        return PureReadAIRegexSuggestion(
            name: name.isEmpty ? "正文净化" : name,
            pattern: pattern,
            replacement: replacement,
            explanation: "",
            matchCount: count,
            matchedSamples: samples,
            removedChars: removed,
            removedRatio: ratio,
            isHighRisk: highRisk,
            validationWarning: highRisk ? "该规则将删除本章 \(Int(round(ratio * 100)))% 正文，超过 30% 安全阈值，请核对后再保存。" : nil
        )
    }

    private func recomputeReplaceLiveValidation(debounceMs: UInt64 = 150) {
        session.replaceValidationTask?.cancel()
        let pattern = session.replaceDraftPattern
        guard !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            session.replaceValidationGeneration = UUID()
            session.replaceLiveValidation = nil
            return
        }
        let generation = UUID()
        session.replaceValidationGeneration = generation
        let replacement = session.replaceDraftReplacement
        let isRegex = session.replaceDraftIsRegex
        let name = session.replaceDraftName
        let explanation = session.replaceAISuggestion?.explanation ?? ""
        let sampleText = session.chapterBody

        session.replaceValidationTask = Task.detached(priority: .userInitiated) {
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: debounceMs * 1_000_000)
            }
            guard !Task.isCancelled else { return }
            let evaluated = Self.evaluateReplaceDraft(
                pattern: pattern,
                replacement: replacement,
                isRegex: isRegex,
                name: name,
                explanation: explanation,
                sampleText: sampleText
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.session.replaceValidationGeneration == generation else { return }
                self.session.replaceLiveValidation = evaluated
            }
        }
    }

    private func commitReplaceRule() async {
        let trimmedName = session.replaceDraftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = PureReadReplaceRule(
            name: trimmedName.isEmpty ? "正文净化" : trimmedName,
            pattern: session.replaceDraftPattern,
            replacement: session.replaceDraftReplacement,
            isRegex: session.replaceDraftIsRegex,
            scope: session.replaceDraftCurrentBookOnly ? activeBook.name : nil
        )
        let preservedPage = session.currentPageIndex
        await container.saveReplaceRule(rule)
        session.pendingInitialPageIndex = preservedPage
        if !prefs.enableReplaceRules {
            prefs.enableReplaceRules = true
        }
        session.prefetchedBodies.removeAll()
        session.prefetchedLayouts.removeAll()
        session.prefetchedLayoutSpecs.removeAll()
        session.showReplaceRuleSheet = false
        session.pendingInitialPageIndex = preservedPage
        await loadChapter(at: session.currentIndex, countReadingWords: false)

        withAnimation(PRMotion.fade) {
            session.lastAppliedReplaceRule = rule
        }
        session.undoReplaceDismissTask?.cancel()
        session.undoReplaceDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard !Task.isCancelled else { return }
            if session.lastAppliedReplaceRule?.id == rule.id {
                withAnimation(PRMotion.standard) {
                    session.lastAppliedReplaceRule = nil
                }
            }
        }
    }

    private func undoLastSavedReplaceRule(_ rule: PureReadReplaceRule) async {
        let preservedPage = session.currentPageIndex
        await container.deleteReplaceRule(rule)
        session.prefetchedBodies.removeAll()
        session.prefetchedLayouts.removeAll()
        session.prefetchedLayoutSpecs.removeAll()
        session.pendingInitialPageIndex = preservedPage
        await loadChapter(at: session.currentIndex, countReadingWords: false)
        Toast.show("已撤销「\(rule.name)」")
    }

    private func undoReplaceRuleBanner(rule: PureReadReplaceRule) -> AnyView {
        AnyView(
            VStack {
                Spacer()
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.statusHealthy)
                    Text("已应用「\(rule.name)」")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.textColor)
                        .lineLimit(1)
                    Rectangle()
                        .fill(theme.textColor.opacity(0.18))
                        .frame(width: 0.6, height: 12)
                    Button("撤销") {
                        session.undoReplaceDismissTask?.cancel()
                        withAnimation(PRMotion.fade) {
                            session.lastAppliedReplaceRule = nil
                        }
                        Task {
                            await undoLastSavedReplaceRule(rule)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.coral)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.backgroundColor.opacity(0.96), in: Capsule())
                .overlay(Capsule().strokeBorder(theme.textColor.opacity(0.16), lineWidth: 0.6))
                .overlay {
                    if isExtraDimActive {
                        Capsule()
                            .fill(Color.black.opacity(min(0.72, prefs.extraDimOpacity) * 0.65))
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                .padding(.horizontal, 20)
                .padding(.bottom, prefs.showFooter ? 42 : 20)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        )
    }

    private var isAtEndOfBook: Bool {
        guard !session.isLoading, !session.chapters.isEmpty else { return false }
        guard nextReadableChapterIndex(after: session.currentIndex) == nil else { return false }
        if pageMode.isPaginated {
            return !session.pages.isEmpty && session.currentPageIndex >= session.pages.count - 1
        }
        return session.isScrollAtBottomOrShort
    }

    private func evaluateBookCompletionNudge() {
        let shouldShow = isAtEndOfBook
            && !session.bookCompletionNudgeDismissedForBook
            && !activeBook.isPrivate
        if shouldShow && !session.showBookCompletionNudge {
            withAnimation(PRMotion.fade) {
                session.showBookCompletionNudge = true
            }
        } else if !shouldShow && session.showBookCompletionNudge {
            withAnimation(PRMotion.fade) {
                session.showBookCompletionNudge = false
            }
        }
    }

    private func showReentryRecapPill(days: Int) {
        withAnimation(PRMotion.fade) {
            session.reentryGapDays = days
        }
        let durationNs: UInt64 = session.reentryUsesDeepCatchUp ? 12_000_000_000 : 8_000_000_000
        session.reentryDismissTask?.cancel()
        session.reentryDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            withAnimation(PRMotion.standard) {
                session.reentryGapDays = nil
            }
        }
    }

    private func reentryRecapBanner(days: Int) -> AnyView {
        let isDeepCatchUp = session.reentryUsesDeepCatchUp
        return AnyView(
            VStack {
                HStack(spacing: 4) {
                    Button {
                        session.reentryDismissTask?.cancel()
                        session.reentryGapDays = nil
                        openCompanion(opening: .recap)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isDeepCatchUp ? "clock.arrow.circlepath" : "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.coral)
                            Text(isDeepCatchUp
                                 ? "距上次阅读 \(days) 天 · 看看上次读到哪儿"
                                 : "距离上次阅读已过 \(days) 天 · 回顾前情")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(theme.textColor)
                                .lineLimit(1)
                        }
                        .padding(.leading, 14)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)

                    Button {
                        session.reentryDismissTask?.cancel()
                        withAnimation(PRMotion.fade) {
                            session.reentryGapDays = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(theme.textColor.opacity(0.55))
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭回顾提示")
                    .padding(.trailing, 4)
                }
                .background(theme.backgroundColor.opacity(0.96), in: Capsule())
                .overlay(Capsule().strokeBorder(theme.textColor.opacity(0.16), lineWidth: 0.6))
                .overlay {
                    if isExtraDimActive {
                        Capsule()
                            .fill(Color.black.opacity(min(0.72, prefs.extraDimOpacity) * 0.65))
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .padding(.top, prefs.showHeader ? 42 : 14)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        )
    }

    private func bookCompletionNudgeBanner() -> AnyView {
        AnyView(
            VStack {
                HStack(spacing: 4) {
                    Button {
                        session.showBookCompletionNudge = false
                        session.bookCompletionNudgeDismissedForBook = true
                        session.showBookEndPage = true
                    } label: {
                        HStack(spacing: 6) {
                            Text("已读完本书 · 查看完结纪念")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.textColor)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ReadingTheme.coral)
                        }
                        .padding(.leading, 14)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(PRMotion.fade) {
                            session.showBookCompletionNudge = false
                            session.bookCompletionNudgeDismissedForBook = true
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(theme.textColor.opacity(0.55))
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭完结提示")
                    .padding(.trailing, 4)
                }
                .background(theme.backgroundColor.opacity(0.96), in: Capsule())
                .overlay(Capsule().strokeBorder(ReadingTheme.coral.opacity(0.45), lineWidth: 0.9))
                .overlay {
                    if isExtraDimActive {
                        Capsule()
                            .fill(Color.black.opacity(min(0.72, prefs.extraDimOpacity) * 0.65))
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .padding(.top, prefs.showHeader ? 42 : 14)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        )
    }

}
