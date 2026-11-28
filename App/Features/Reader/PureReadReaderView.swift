import AVFoundation
import PureReadAI
import PureReadFoundation
import PureReadLibrary
import PureReadModels
import PureReadRuleEngine
import SwiftUI
import UIKit

enum PureReadTheme: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case paper = "纸色"
    case cream = "羊皮"
    case sage = "护眼绿"
    case slate = "深灰"
    case oled = "OLED 纯黑"
    case eink = "墨水屏"

    var id: String { rawValue }

    var backgroundColor: Color { Color(uiColor: uiBackgroundColor) }
    var textColor: Color { Color(uiColor: uiTextColor) }

    var uiBackgroundColor: UIColor {
        switch self {
        case .system:
            return UIColor { traits in
                if traits.userInterfaceStyle == .dark {
                    return ReadingTheme.usesOLEDPureBlackChrome ? .black : UIColor(red: 0.12, green: 0.13, blue: 0.14, alpha: 1)
                }
                return UIColor(red: 0.98, green: 0.97, blue: 0.95, alpha: 1)
            }
        case .paper: return UIColor(red: 0.98, green: 0.97, blue: 0.95, alpha: 1)
        case .cream: return UIColor(red: 0.95, green: 0.91, blue: 0.83, alpha: 1)
        case .sage: return UIColor(red: 0.88, green: 0.93, blue: 0.88, alpha: 1)
        case .slate: return UIColor(red: 0.12, green: 0.13, blue: 0.14, alpha: 1)
        case .oled: return .black
        case .eink: return .white
        }
    }

    var uiTextColor: UIColor {
        switch self {
        case .system:
            return UIColor { traits in
                if traits.userInterfaceStyle == .dark {
                    return ReadingTheme.usesOLEDPureBlackChrome
                        ? UIColor(red: 0.78, green: 0.78, blue: 0.78, alpha: 1)
                        : UIColor(red: 0.84, green: 0.85, blue: 0.86, alpha: 1)
                }
                return UIColor(red: 0.14, green: 0.14, blue: 0.14, alpha: 1)
            }
        case .paper, .cream, .sage: return UIColor(red: 0.14, green: 0.14, blue: 0.14, alpha: 1)
        case .slate: return UIColor(red: 0.84, green: 0.85, blue: 0.86, alpha: 1)
        case .oled: return UIColor(red: 0.78, green: 0.78, blue: 0.78, alpha: 1)
        case .eink: return .black
        }
    }
}

private enum ReaderSettingsTab: String, CaseIterable, Identifiable {
    case text = "文字"
    case layout = "布局"
    case appearance = "外观"
    case paging = "翻页"
    var id: String { rawValue }
}

private enum TOCReadFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case reading = "正在阅读"
    case read = "已读"
    case unread = "未读"
    var id: String { rawValue }
}

private enum TOCOfflineFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case downloaded = "已下载"
    case available = "可下载"
    var id: String { rawValue }
}

private enum TOCDrawerTab: String, CaseIterable, Identifiable {
    case catalog = "目录"
    case bookmarks = "书签"
    case highlights = "划线"
    var id: String { rawValue }
}

private enum PureReadPaperTexture: String, CaseIterable, Identifiable {
    case none = "无"
    case xuan = "宣纸"
    case kraft = "牛皮纸"
    case parchment = "羊皮纸"
    var id: String { rawValue }

    var tintColor: Color {
        switch self {
        case .none: return Color(uiColor: .secondarySystemGroupedBackground)
        case .xuan: return Color(red: 0.96, green: 0.94, blue: 0.89)
        case .kraft: return Color(red: 0.89, green: 0.84, blue: 0.74)
        case .parchment: return Color(red: 0.95, green: 0.91, blue: 0.81)
        }
    }

    var overlayOpacity: Double {
        switch self {
        case .none: return 0
        case .xuan: return 0.14
        case .kraft: return 0.18
        case .parchment: return 0.16
        }
    }
}

private struct PureReadTrailingRoundedRect: Shape {
    var radius: CGFloat = 18
    func path(in rect: CGRect) -> Path {
        let bezier = UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: [.topRight, .bottomRight],
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(bezier.cgPath)
    }
}

@MainActor
final class PureReadSpeechHelper: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var isSpeaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(text: String) {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            isSpeaking = false
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
        isSpeaking = true
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}

struct PureReadReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    var usesNavigationPush: Bool = false
    @State private var currentBookOverride: PureReadBook? = nil
    private var activeBook: PureReadBook { currentBookOverride ?? book }

    @State private var chapters: [PureReadChapter] = []
    @State private var currentIndex: Int = 0
    @State private var chapterBody: String = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    // 三层预读缓存（内存正文 + 预分页表 + 后台窗口任务）
    @State private var prefetchedBodies: [Int: String] = [:]
    @State private var prefetchedPages: [Int: [PureReadPageSlice]] = [:]
    @State private var prefetchTask: Task<Void, Never>? = nil

    // 分页与 3D 翻页状态
    @State private var pages: [PureReadPageSlice] = []
    @State private var currentPageIndex: Int = 0
    @State private var viewportSize: CGSize = .zero
    @State private var lastTurnDelta: Int = 1
    @State private var pageDragOffset: CGFloat = 0
    @State private var curlDragFraction: CGFloat = 0
    @State private var curlForward: Bool = true
    @State private var curlAnchorY: CGFloat? = nil
    @State private var isDraggingCurl = false
    @State private var curlSettleTask: Task<Void, Never>? = nil
    @State private var scrubbingChapterIndex: Int? = nil
    @State private var pendingOpenTOCAfterAudioDismiss = false
    @State private var scrollToTopToken = UUID()
    @State private var exitSlideOffset: CGFloat = 0
    @State private var isExitingReader = false
    @State private var showParagraphDetails = false
    @State private var showTitleDetails = false
    @State private var showFourMargins = false

    // 菜单与弹窗
    @State private var showChrome = false
    @State private var showTOCDrawer = false
    @State private var showSettingsSheet = false
    @State private var showSearchSheet = false
    @State private var showDownloadSheet = false
    @State private var showTapZoneEditor = false
    @State private var showKnowledgeHub = false
    @State private var showAudioSheet = false
    @State private var showChangeSourceSheet = false
    @State private var showQuickRateSheet = false
    @State private var showQuickTimerSheet = false
    @State private var showQuickAmbientSheet = false
    @State private var showQuickTTSSettingsSheet = false
    @State private var showAICompanion = false
    @State private var aiExcerptDraft: String? = nil
    @State private var showQuickExplain = false
    @State private var quickExplainText = ""
    @State private var quickExplainMode: PureReadQuickExplainMode = .explain
    @State private var dictionaryTerm: String? = nil
    @State private var quoteCardText: String? = nil
    @State private var activeSelectedText: String? = nil
    @State private var activeSelectedRect: CGRect? = nil
    @State private var clearSelectionToken = UUID()
    @State private var isDraggingPage = false
    @State private var isScrubbingSlider = false
    @State private var lastDragEndedAt: Date = .distantPast
    @State private var sessionStartedAt: Date = Date()
    @State private var settingsTab: ReaderSettingsTab = .text
    @State private var showMoreSettings: Bool = false
    @AppStorage("pureread.lastHighlightColor") private var lastHighlightColorRaw: String = HighlightColor.amber.rawValue
    @AppStorage("pureread.lastHighlightStyle") private var lastHighlightStyleRaw: String = HighlightStyle.marker.rawValue

    // 目录搜索、排序、独立阅读/离线状态筛选与抽屉跟手位移
    @State private var tocActiveTab: TOCDrawerTab = .catalog
    @State private var tocHighlights: [ReadingHighlight] = []
    @State private var tocBookmarks: [PureReadBookmark] = []
    @State private var collapsedVolumeIndices: Set<Int> = []
    @State private var tocSearch = ""
    @State private var tocReversed = false
    @State private var tocReadFilter: TOCReadFilter = .all
    @State private var tocOfflineFilter: TOCOfflineFilter = .all
    @State private var tocDragOffset: CGFloat = 0
    @State private var scrubCurrentChapterMode = false
    @State private var readIndices: Set<Int> = []
    @State private var downloadedIndices: Set<Int> = []

    // 回到刚才 / 自动阅读 / 编辑正文 / 实时滑杆预览
    @State private var returnPoint: (chapterIndex: Int, title: String, pageIndex: Int)? = nil
    @State private var showEditContentSheet = false
    @State private var editContentDraft = ""
    @State private var isAutoReading = false
    @State private var autoReadPaused = false
    @State private var autoReadTask: Task<Void, Never>? = nil
    @State private var activeSliderBadge: String? = nil

    // 章节内搜索
    @State private var ftsQuery = ""
    @State private var ftsHits: [PureReadChapter] = []

    // 长按段落动作（复制 / 添加净化规则 / 划线笔记）
    @State private var selectedParagraph: String? = nil
    @State private var showReplaceRuleSheet = false
    @State private var replaceDraftName = ""
    @State private var replaceDraftPattern = ""
    @State private var replaceDraftReplacement = ""
    @State private var replaceDraftIsRegex = true
    @State private var replaceDraftCurrentBookOnly = false
    @State private var showHighlightSheet = false
    @State private var highlightDraftNote = ""
    @State private var highlightDraftColor: HighlightColor = .amber
    @State private var highlightDraftStyle: HighlightStyle = .marker

    // 排版、外观、翻页持久化设置
    @AppStorage("pureread.fontSize") private var fontSize: Double = 19
    @AppStorage("pureread.readerFontName") private var readerFontName: String = ""
    @AppStorage("pureread.fontWeightMode") private var fontWeightMode: Int = 0
    @AppStorage("pureread.lineSpacing") private var lineSpacing: Double = 10
    @AppStorage("pureread.paragraphSpacing") private var paragraphSpacing: Double = 12
    @AppStorage("pureread.letterSpacing") private var letterSpacing: Double = 0
    @AppStorage("pureread.horizontalPadding") private var horizontalPadding: Double = 22
    @AppStorage("pureread.verticalPadding") private var verticalPadding: Double = 10
    @AppStorage("pureread.marginLeft") private var marginLeft: Double = 22
    @AppStorage("pureread.marginRight") private var marginRight: Double = 22
    @AppStorage("pureread.marginTop") private var marginTop: Double = 10
    @AppStorage("pureread.marginBottom") private var marginBottom: Double = 10
    @AppStorage("pureread.paragraphIndent") private var paragraphIndent: Bool = true
    @AppStorage("pureread.justifiedText") private var justifiedText: Bool = true
    @AppStorage("pureread.cjkAutoSpacing") private var cjkAutoSpacing: Bool = true
    @AppStorage("pureread.underlineMode") private var underlineMode: Int = 0
    @AppStorage("pureread.titleMode") private var titleMode: Int = 0
    @AppStorage("pureread.titleFontDelta") private var titleFontDelta: Double = 4
    @AppStorage("pureread.titleTopSpacing") private var titleTopSpacing: Double = 0
    @AppStorage("pureread.titleBottomSpacing") private var titleBottomSpacing: Double = 20
    @AppStorage("pureread.zhConvertMode") private var zhConvertModeRaw: String = PureReadChineseConvertMode.original.rawValue
    @AppStorage("pureread.showHeader") private var showHeader: Bool = true
    @AppStorage("pureread.showFooter") private var showFooter: Bool = true
    @AppStorage("pureread.theme") private var themeRaw: String = PureReadTheme.system.rawValue
    @AppStorage("pureread.paperTexture") private var paperTextureRaw: String = PureReadPaperTexture.none.rawValue
    @AppStorage("pureread.eyeCareEnabled") private var eyeCareEnabled: Bool = false
    @AppStorage("pureread.eyeCareWarmth") private var eyeCareWarmth: Double = 0.22
    @AppStorage("pureread.pageMode") private var pageModeRaw: String = PureReadPageMode.cover.rawValue
    @AppStorage("pureread.returnToChapterStart") private var returnToChapterStart: Bool = false
    @AppStorage("pureread.useSystemBrightness") private var useSystemBrightness: Bool = true
    @AppStorage("pureread.manualBrightness") private var manualBrightness: Double = 0.6
    @AppStorage("pureread.keepScreenOn") private var keepScreenOn: Bool = false
    @AppStorage("pureread.hideStatusBar") private var hideStatusBar: Bool = true
    @AppStorage("pureread.enableReplaceRules") private var enableReplaceRules: Bool = true
    @AppStorage("pureread.autoReadInterval") private var autoReadInterval: Double = 6.0
    @AppStorage("pureread.aiShowFloatingOrb") private var showAIFloatingOrb: Bool = true
    @AppStorage(ReaderVolumeKeyController.enabledStorageKey) private var volumeKeyEnabled: Bool = false
    @AppStorage(ReaderVolumeKeyController.invertStorageKey) private var volumeKeyInvert: Bool = false

    @State private var savedSystemBrightness: CGFloat? = nil
    @State private var tapZoneConfig = PureReadTapZoneConfig.load()
    @StateObject private var speechHelper = PureReadSpeechHelper()
    @StateObject private var volumeKeyController = ReaderVolumeKeyController()

    private var typographySpec: PureReadTypographySpec {
        PureReadTypographySpec(
            fontSize: fontSize,
            fontName: readerFontName,
            fontWeightMode: fontWeightMode,
            lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing,
            letterSpacing: letterSpacing,
            justified: justifiedText,
            cjkAutoSpacing: cjkAutoSpacing,
            underlineMode: underlineMode,
            titleMode: titleMode,
            titleFontDelta: titleFontDelta,
            titleTopSpacing: titleTopSpacing,
            titleBottomSpacing: titleBottomSpacing
        )
    }

    private var contentEdgeInsets: UIEdgeInsets {
        UIEdgeInsets(top: marginTop, left: marginLeft, bottom: marginBottom, right: marginRight)
    }

    private var theme: PureReadTheme {
        PureReadTheme(rawValue: themeRaw) ?? .system
    }

    private var paperTexture: PureReadPaperTexture {
        PureReadPaperTexture(rawValue: paperTextureRaw) ?? .none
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
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        if level < 0 { return "battery.100" }
        switch level {
        case ..<0.2: return "battery.25"
        case ..<0.55: return "battery.50"
        case ..<0.85: return "battery.75"
        default: return "battery.100"
        }
    }

    private var pageMode: PureReadPageMode {
        PureReadPageMode(rawValue: pageModeRaw) ?? .cover
    }

    private var currentChapter: PureReadChapter? {
        guard chapters.indices.contains(currentIndex) else { return nil }
        return chapters[currentIndex]
    }

    private var currentParagraphs: [String] {
        chapterBody
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var isAbnormalShortChapter: Bool {
        guard !isLoading, errorMessage == nil else { return false }
        let trimmed = chapterBody.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count < 60 || trimmed == "（本章暂无正文内容）"
    }

    private var rememberedHighlightColor: HighlightColor {
        HighlightColor(rawValue: lastHighlightColorRaw) ?? .amber
    }

    private var rememberedHighlightStyle: HighlightStyle {
        HighlightStyle(rawValue: lastHighlightStyleRaw) ?? .marker
    }

    private var isCurrentChapterBookmarked: Bool {
        tocBookmarks.contains {
            $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == currentIndex
        }
    }

    private var currentChapterHighlights: [ReadingHighlight] {
        tocHighlights.filter { $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == currentIndex }
    }

    private var isDarkReadingCanvas: Bool {
        theme == .slate || theme == .oled || (theme == .system && colorScheme == .dark)
    }

    private var zhConvertMode: PureReadChineseConvertMode {
        PureReadChineseConvertMode(rawValue: zhConvertModeRaw) ?? .original
    }

    private var hasAudioOverlayForThisBook: Bool {
        let audio = container.audioController
        let active = audio.isPlaying || audio.isSynthesizing || !audio.segments.isEmpty
        guard active else { return false }
        return audio.activeBook?.bookUrl == activeBook.bookUrl || audio.currentBookTitle == activeBook.name
    }

    private var isAnyReaderOverlayPresented: Bool {
        showChrome || showTOCDrawer || showSettingsSheet || showDownloadSheet || showSearchSheet
            || showChangeSourceSheet || showAudioSheet || showAICompanion || showQuickExplain
            || showEditContentSheet || showHighlightSheet || showReplaceRuleSheet
            || showQuickRateSheet || showQuickTimerSheet || showQuickAmbientSheet
            || showQuickTTSSettingsSheet || showTapZoneEditor || showKnowledgeHub
            || dictionaryTerm != nil || quoteCardText != nil
    }

    var body: some View {
        attachSecondarySheets(
            to: attachPrimarySheets(
                to: readerMainStage
                    .offset(x: exitSlideOffset)
                    .background(keyboardShortcutBindings)
                    .navigationBarBackButtonHidden(true)
                    .readingHideNavBar()
                    .readingHideTabBar()
                    .statusBar(hidden: hideStatusBar && !showChrome && !showTOCDrawer)
                    .onAppear {
                        container.isReaderPresented = true
                    }
                    .task {
                        sessionStartedAt = Date()
                        savedSystemBrightness = UIScreen.main.brightness
                        applyBrightnessIfNeeded()
                        UIApplication.shared.isIdleTimerDisabled = keepScreenOn
                        volumeKeyController.onTurnPage = { delta in
                            turnPage(delta: delta)
                        }
                        syncVolumeKeyState()
                        await bootstrap()
                    }
                    .onChange(of: keepScreenOn) { enabled in
                        UIApplication.shared.isIdleTimerDisabled = enabled
                    }
                    .onChange(of: volumeKeyEnabled) { _ in syncVolumeKeyState() }
                    .onChange(of: volumeKeyInvert) { _ in syncVolumeKeyState() }
                    .onChange(of: isAnyReaderOverlayPresented) { _ in syncVolumeKeyState() }
                    .onChange(of: useSystemBrightness) { _ in applyBrightnessIfNeeded() }
                    .onChange(of: manualBrightness) { _ in applyBrightnessIfNeeded() }
                    .onChange(of: typographySpec) { _ in
                        prefetchedPages.removeAll()
                        repaginate()
                    }
                    .onChange(of: marginLeft) { _ in
                        prefetchedPages.removeAll()
                        repaginate()
                    }
                    .onChange(of: marginRight) { _ in
                        prefetchedPages.removeAll()
                        repaginate()
                    }
                    .onChange(of: marginTop) { _ in
                        prefetchedPages.removeAll()
                        repaginate()
                    }
                    .onChange(of: marginBottom) { _ in
                        prefetchedPages.removeAll()
                        repaginate()
                    }
                    .onChange(of: paragraphIndent) { _ in
                        prefetchedPages.removeAll()
                        repaginate()
                    }
                    .onChange(of: zhConvertModeRaw) { _ in
                        prefetchedPages.removeAll()
                        repaginate()
                    }
                    .onChange(of: enableReplaceRules) { _ in
                        prefetchedBodies.removeAll()
                        prefetchedPages.removeAll()
                        Task { await loadChapter(at: currentIndex) }
                    }
                    .onChange(of: currentIndex) { _ in clearSelection() }
                    .onChange(of: currentPageIndex) { _ in clearSelection() }
                    .onChange(of: showTOCDrawer) { opened in
                        if opened {
                            Task { await reloadTOCHighlights() }
                        }
                    }
                    .onDisappear { handleReaderDisappear() }
            )
        )
    }

    private func animatedExitReader() {
        guard !isExitingReader else { return }
        if usesNavigationPush {
            dismiss()
            return
        }
        isExitingReader = true
        let screenW = UIScreen.main.bounds.width
        withAnimation(.easeOut(duration: 0.22)) {
            exitSlideOffset = screenW
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                dismiss()
            }
        }
    }

    private var keyboardShortcutBindings: some View {
        Group {
            Button("") {
                guard !isAnyReaderOverlayPresented, activeSelectedText == nil else { return }
                turnPage(delta: 1)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])

            Button("") {
                guard !isAnyReaderOverlayPresented, activeSelectedText == nil else { return }
                turnPage(delta: 1)
            }
            .keyboardShortcut(.downArrow, modifiers: [])

            Button("") {
                guard !isAnyReaderOverlayPresented, activeSelectedText == nil else { return }
                turnPage(delta: 1)
            }
            .keyboardShortcut(.space, modifiers: [])

            Button("") {
                guard !isAnyReaderOverlayPresented, activeSelectedText == nil else { return }
                turnPage(delta: -1)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button("") {
                guard !isAnyReaderOverlayPresented, activeSelectedText == nil else { return }
                turnPage(delta: -1)
            }
            .keyboardShortcut(.upArrow, modifiers: [])

            Button("") {
                if activeSelectedText != nil {
                    clearSelection()
                } else if showTOCDrawer {
                    withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                } else if showChrome {
                    withAnimation(.easeInOut(duration: 0.18)) { showChrome = false }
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
    }

    private func handleReaderDisappear() {
        container.isReaderPresented = false
        curlSettleTask?.cancel()
        curlSettleTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        stopAutoRead()
        UIApplication.shared.isIdleTimerDisabled = false
        let elapsed = Int(Date().timeIntervalSince(sessionStartedAt))
        if elapsed >= 5 {
            let session = PureReadReadingSession(
                bookUrl: activeBook.bookUrl,
                bookTitle: activeBook.name,
                startedAt: sessionStartedAt,
                durationSeconds: elapsed,
                wordsRead: chapterBody.count
            )
            let stats = container.statsStore
            Task { await stats.recordSession(session) }
        }
        speechHelper.stop()
        volumeKeyController.update(enabled: false, suspended: true, invertDirection: volumeKeyInvert)
        if let original = savedSystemBrightness {
            UIScreen.main.brightness = original
        }
    }

    private var readerMainStage: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()
            if paperTexture != .none && theme != .slate && theme != .oled && theme != .eink {
                paperTexture.tintColor
                    .opacity(paperTexture.overlayOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            if eyeCareEnabled && theme != .eink {
                Color(red: 1.0, green: 0.72, blue: 0.32)
                    .opacity(min(max(eyeCareWarmth, 0.04), 0.45))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                if showHeader {
                    readerHeaderBar
                }

                GeometryReader { geo in
                    contentViewport(size: geo.size)
                        .onAppear {
                            updateViewport(geo.size)
                        }
                        .onChange(of: geo.size) { newSize in
                            updateViewport(newSize)
                        }
                }

                if showFooter {
                    readerFooterBar
                }
            }
            .ignoresSafeArea(.keyboard)

            // 隐藏页眉时依然遵守“顶部返回章首按钮”独立开关
            if returnToChapterStart && !showHeader && !showChrome && !showTOCDrawer && !isLoading {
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
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, 8)
                    Spacer()
                }
            }

            // 锚定在选区正上方/下方的完整跟手浮窗菜单（5 色圆点 + 3 样式 + 10 项操作）
            if let picked = activeSelectedText, !picked.isEmpty, !showChrome, !showTOCDrawer {
                anchoredSelectionOverlay(picked: picked)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .animation(.easeOut(duration: 0.16), value: activeSelectedText != nil)
            }

            // 阅读页内悬浮朗读胶囊（菜单收起时显示，避免与底栏 5 键朗读条重复；可上下拖动、贴边收起耳标）
            if hasAudioOverlayForThisBook && !showChrome && !showTOCDrawer && !showSettingsSheet && !showAudioSheet && activeSelectedText == nil {
                PureReadReaderFloatingAudioCapsule(
                    audio: container.audioController,
                    book: activeBook,
                    currentChapterTitle: currentChapter?.title,
                    liftForBottomChrome: showChrome,
                    onExpandFullScreen: { showAudioSheet = true },
                    onReturnToSpokenChapter: {
                        let spokenTitle = container.audioController.currentChapterTitle
                        if let idx = chapters.firstIndex(where: { $0.title == spokenTitle }) {
                            Task { await goChapter(idx) }
                        }
                    },
                    onSpeakFromCurrentPage: {
                        startSpeakingCurrentChapter(fromExcerpt: nil)
                    }
                )
            }

            // 回到刚才定位胶囊（从目录/搜索/书签跳转后展示）
            if let rp = returnPoint, !showChrome, !showTOCDrawer, !isAutoReading {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Button {
                            let target = rp
                            returnPoint = nil
                            Task {
                                await loadChapter(at: target.chapterIndex)
                                if pageMode.isPaginated, pages.indices.contains(target.pageIndex) {
                                    currentPageIndex = target.pageIndex
                                }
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
                            returnPoint = nil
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
                    .padding(.bottom, showFooter ? 42 : 20)
                }
            }

            // 自动阅读浮窗控制条
            if isAutoReading && !showTOCDrawer {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Button {
                            autoReadInterval = min(20.0, autoReadInterval + 1.0)
                        } label: {
                            Image(systemName: "tortoise")
                                .font(.subheadline)
                                .frame(width: 30, height: 30)
                        }
                        Button {
                            autoReadPaused.toggle()
                        } label: {
                            Image(systemName: autoReadPaused ? "play.fill" : "pause.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 34, height: 34)
                                .background(ReadingTheme.accentFill, in: Circle())
                                .foregroundStyle(ReadingTheme.onAccent)
                        }
                        Button {
                            autoReadInterval = max(1.5, autoReadInterval - 1.0)
                        } label: {
                            Image(systemName: "hare")
                                .font(.subheadline)
                                .frame(width: 30, height: 30)
                        }
                        Text(String(format: "%.1fs/页", autoReadInterval))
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
                    .padding(.bottom, showChrome ? 186 : 44)
                }
            }

            if showChrome {
                chromeOverlay
            }

            // 呼出菜单时展示可拖拽贴边 AI 悬浮球（正常阅读时自动隐退，可在 AI 设置中开关）
            if showChrome && showAIFloatingOrb && !showTOCDrawer && !showSettingsSheet && !showAudioSheet && !showTapZoneEditor {
                PureReadFloatingAIOrb(
                    isRunningJob: container.aiJobSnapshots[book.bookUrl]?.state == .running,
                    isDarkCanvas: isDarkReadingCanvas
                ) {
                    aiExcerptDraft = nil
                    withAnimation(.easeInOut(duration: 0.16)) { showChrome = false }
                    showAICompanion = true
                }
                .transition(.opacity.combined(with: .scale(scale: 0.88)))
            }

            if showTOCDrawer {
                tocDrawerOverlay
            }

            if showTapZoneEditor {
                PureReadTapZoneOverlayView(config: $tapZoneConfig) {
                    tapZoneConfig.save()
                    showTapZoneEditor = false
                    Toast.show("点击区域设置已保存")
                }
            }

            // 仅在独立模态呈现时挂载页内侧边阻尼返回（导航栈 Push 路径由全局 ReadingNavigationStack 统一提供阻尼返回）
            if !usesNavigationPush {
                PureReadDampedEdgeBackOverlay(
                    enabled: !showTOCDrawer && !showSettingsSheet && !showTapZoneEditor && activeSelectedText == nil,
                    allowRightEdge: false,
                    onTriggerBack: {
                        animatedExitReader()
                    }
                )
                .ignoresSafeArea()
            }
        }
    }

    private func attachPrimarySheets<V: View>(to base: V) -> some View {
        base
            .sheet(isPresented: $showSettingsSheet) { settingsSheet }
            .sheet(isPresented: $showSearchSheet) { searchSheet }
            .sheet(isPresented: $showDownloadSheet) { downloadSheet }
            .sheet(isPresented: $showReplaceRuleSheet) { replaceRuleSheet }
            .sheet(isPresented: $showHighlightSheet) { highlightSheet }
            .sheet(isPresented: $showQuickExplain) {
                PureReadQuickExplainSheet(
                    book: activeBook,
                    chapterTitle: currentChapter?.title ?? activeBook.name,
                    chapterIndex: currentIndex,
                    chapterBody: chapterBody,
                    selectedText: quickExplainText,
                    mode: quickExplainMode
                )
                .environmentObject(container)
            }
            .sheet(isPresented: $showAICompanion) {
                PureReadAICompanionSheet(
                    book: activeBook,
                    chapters: chapters,
                    chapterTitle: currentChapter?.title ?? activeBook.name,
                    chapterIndex: currentIndex,
                    chapterBody: chapterBody,
                    initialExcerpt: aiExcerptDraft,
                    onJumpToChapter: { idx in
                        recordReturnPointIfNeeded(targetChapterIndex: idx)
                        showAICompanion = false
                        Task { await goChapter(idx) }
                    }
                )
                .environmentObject(container)
            }
            .fullScreenCover(isPresented: $showAudioSheet, onDismiss: {
                if pendingOpenTOCAfterAudioDismiss {
                    pendingOpenTOCAfterAudioDismiss = false
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showTOCDrawer = true
                    }
                }
            }) {
                PureReadImmersiveAudioSheet(
                    audio: container.audioController,
                    book: activeBook,
                    chapterTitle: currentChapter?.title ?? activeBook.name,
                    chapterBody: chapterBody,
                    onRequestNextChapter: {
                        let nextIdx = currentIndex + 1
                        guard chapters.indices.contains(nextIdx) else { return nil }
                        await loadChapter(at: nextIdx)
                        guard errorMessage == nil else { return nil }
                        let title = chapters.indices.contains(nextIdx) ? chapters[nextIdx].title : activeBook.name
                        return (title: title, body: chapterBody)
                    },
                    onOpenTOC: {
                        pendingOpenTOCAfterAudioDismiss = true
                        showAudioSheet = false
                    }
                )
                .environmentObject(container)
            }
    }

    private func attachSecondarySheets<V: View>(to base: V) -> some View {
        base
            .sheet(isPresented: $showChangeSourceSheet) {
                PureReadChangeSourceSheet(
                    currentBook: activeBook,
                    currentChapterIndex: currentIndex,
                    currentChapterTitle: currentChapter?.title,
                    totalChapters: chapters.count,
                    onSwitchCompleted: { newBook, newChapters, targetIndex in
                        currentBookOverride = newBook
                        chapters = newChapters
                        Task { await loadChapter(at: targetIndex) }
                    }
                )
                .environmentObject(container)
            }
            .sheet(isPresented: $showQuickRateSheet) {
                PureReadQuickRateHalfSheet(audio: container.audioController)
            }
            .sheet(isPresented: $showQuickTimerSheet) {
                PureReadQuickTimerHalfSheet(audio: container.audioController)
            }
            .sheet(isPresented: $showQuickAmbientSheet) {
                PureReadQuickAmbientHalfSheet(ambient: AmbientNoisePlayer.shared)
            }
            .sheet(isPresented: $showQuickTTSSettingsSheet) {
                ReadingNavigationStack {
                    PureReadTTSSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showQuickTTSSettingsSheet = false }
                            }
                        }
                }
                .environmentObject(container)
                .readingScrollableHalfSheet(fraction: 0.68)
            }
            .sheet(isPresented: Binding(
                get: { dictionaryTerm != nil },
                set: { if !$0 { dictionaryTerm = nil } }
            )) {
                if let term = dictionaryTerm {
                    PureReadDictionarySheet(term: term)
                        .ignoresSafeArea()
                }
            }
            .sheet(isPresented: Binding(
                get: { quoteCardText != nil },
                set: { if !$0 { quoteCardText = nil } }
            )) {
                if let quote = quoteCardText {
                    PureReadReaderQuoteCardSheet(
                        bookName: activeBook.name,
                        author: activeBook.author,
                        chapterTitle: currentChapter?.title ?? "第 \(currentIndex + 1) 章",
                        quote: quote
                    )
                }
            }
            .sheet(isPresented: $showEditContentSheet) {
                editContentSheet
            }
            .sheet(isPresented: $showKnowledgeHub) {
                ReadingNavigationStack {
                    PureReadKnowledgeHubView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showKnowledgeHub = false }
                            }
                        }
                }
            }
    }

    // MARK: - 页眉与页脚

    private var readerHeaderBar: some View {
        let hideDuplicateTitle = pageMode.isPaginated && currentPageIndex == 0
        return HStack(spacing: 8) {
            Text(hideDuplicateTitle ? book.name : (currentChapter?.title ?? book.name))
                .font(.caption2)
                .foregroundStyle(theme.textColor.opacity(0.52))
                .lineLimit(1)
            Spacer()
            if let snap = container.aiJobSnapshots[book.bookUrl], snap.state == .running {
                Button {
                    showAICompanion = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                        Text("AI \(snap.completedChapters)/\(snap.totalTargetChapters)")
                            .monospacedDigit()
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(ReadingTheme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(ReadingTheme.accent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            if returnToChapterStart {
                Button {
                    jumpToChapterStart()
                } label: {
                    Label("章首", systemImage: "arrow.up.to.line")
                        .font(.caption2)
                        .foregroundStyle(theme.textColor.opacity(0.65))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var readerFooterBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(theme.textColor.opacity(0.08))
                .frame(height: 0.5)
                .padding(.horizontal, horizontalPadding)

            HStack(spacing: 8) {
                Text(currentChapter?.title ?? book.name)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.textColor.opacity(0.5))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if pageMode.isPaginated && !pages.isEmpty {
                    Text("\(currentPageIndex + 1)/\(pages.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(theme.textColor.opacity(0.52))
                } else {
                    Text("\(currentIndex + 1)/\(max(1, chapters.count))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(theme.textColor.opacity(0.52))
                }
                Text(Self.footerTimeFormatter.string(from: Date()))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(theme.textColor.opacity(0.52))
                Image(systemName: batteryIconName)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.textColor.opacity(0.52))
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 7)
        }
    }

    // MARK: - 正文视口（滚动 / 覆盖 / 平滑 / 仿真 3D）

    @ViewBuilder
    private func contentViewport(size: CGSize) -> some View {
        if isLoading {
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
                withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
            }
        } else if let errorMessage {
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
                        Task { await loadChapter(at: currentIndex) }
                    }
                    .readingProminentButtonStyle()
                    if !activeBook.isLocal {
                        Button("换源") {
                            showChangeSourceSheet = true
                        }
                        .readingSecondaryButtonStyle()
                    }
                    if currentIndex + 1 < chapters.count {
                        Button("下一章") {
                            Task { await goChapter(currentIndex + 1) }
                        }
                        .readingSecondaryButtonStyle()
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                guard Date().timeIntervalSince(lastDragEndedAt) > 0.22 else { return }
                withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
            }
            .highPriorityGesture(abnormalChapterSwipeGesture)
        } else if pageMode == .scroll {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: paragraphSpacing) {
                        Color.clear.frame(height: 1).id("chapterTop")
                        if isAbnormalShortChapter {
                            abnormalShortBanner
                        }
                        VStack(alignment: .leading, spacing: paragraphSpacing) {
                            if let title = currentChapter?.title {
                                Text(title)
                                    .font(.system(size: fontSize + 4, weight: .bold))
                                    .foregroundStyle(theme.textColor)
                                    .padding(.bottom, 6)
                            }
                            ForEach(Array(currentParagraphs.enumerated()), id: \.offset) { _, paragraph in
                                paragraphView(paragraph)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard Date().timeIntervalSince(lastDragEndedAt) > 0.22 else { return }
                            withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
                        }

                        HStack {
                            Button("上一章") {
                                Task { await goChapter(currentIndex - 1) }
                            }
                            .disabled(currentIndex <= 0)
                            Spacer()
                            Button("下一章") {
                                Task { await goChapter(currentIndex + 1) }
                            }
                            .disabled(currentIndex + 1 >= chapters.count)
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 24)
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, 12)
                }
                .onChange(of: scrollToTopToken) { _ in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo("chapterTop", anchor: .top)
                    }
                }
                .simultaneousGesture(!showChrome && !showTOCDrawer ? abnormalChapterSwipeGesture : nil)
            }
        } else {
            // 分页模式（覆盖 / 平滑 / 仿真 3D）：1:1 跟手翻页 + 原生跟手选词 + 防误触滑动/点击分离
            ZStack(alignment: .top) {
                if pageMode == .curl3D && isDraggingCurl && pages.indices.contains(currentPageIndex) {
                    let targetIndex = curlForward ? min(pages.count - 1, currentPageIndex + 1) : max(0, currentPageIndex - 1)
                    PureReadMetalCurlCanvasView(
                        frontText: pages[currentPageIndex].text,
                        backText: pages[targetIndex].text,
                        frontChapterTitle: currentPageIndex == 0 ? currentChapter?.title : nil,
                        backChapterTitle: targetIndex == 0 ? currentChapter?.title : nil,
                        fraction: curlDragFraction,
                        anchorY: curlAnchorY,
                        forward: curlForward,
                        spec: typographySpec,
                        backgroundColor: theme.uiBackgroundColor,
                        textColor: theme.uiTextColor,
                        insets: contentEdgeInsets
                    )
                } else if pages.indices.contains(currentPageIndex) {
                    let isInteractiveDrag = (pageMode == .cover || pageMode == .slide) && abs(pageDragOffset) > 0.5
                    let adjacentIndex = pageDragOffset < 0 ? (currentPageIndex + 1) : (currentPageIndex - 1)
                    let hasAdjacent = pages.indices.contains(adjacentIndex)

                    ZStack(alignment: .top) {
                        // 覆盖向后（左滑）或平滑拖动时，底层的像素一致邻页快照预览
                        if isInteractiveDrag && hasAdjacent && (pageMode == .slide || pageDragOffset < 0) {
                            staticPreviewPage(index: adjacentIndex, size: size)
                                .offset(x: pageMode == .slide ? (pageDragOffset + (pageDragOffset < 0 ? size.width : -size.width)) : 0)
                        }

                        // 当前页正文（支持原生选词与鼠标滚轮/触控板翻页）
                        let slice = pages[currentPageIndex]
                        VStack(alignment: .leading, spacing: 10) {
                            if isAbnormalShortChapter {
                                abnormalShortBanner
                            }
                            PureReadSelectableTextCanvas(
                                text: slice.text,
                                chapterTitle: currentPageIndex == 0 ? currentChapter?.title : nil,
                                spec: typographySpec,
                                textColor: theme.uiTextColor,
                                highlights: currentChapterHighlights,
                                isDark: isDarkReadingCanvas,
                                selectedText: $activeSelectedText,
                                selectedRect: $activeSelectedRect,
                                clearSelectionToken: clearSelectionToken,
                                onTap: { localPoint in
                                    guard activeSelectedText == nil,
                                          !isDraggingPage,
                                          Date().timeIntervalSince(lastDragEndedAt) > 0.22 else {
                                        return
                                    }
                                    let mapped = CGPoint(
                                        x: localPoint.x + marginLeft,
                                        y: localPoint.y + marginTop
                                    )
                                    handleTap(location: mapped, in: size)
                                },
                                onScrollWheelTurn: { delta in
                                    guard !showChrome && !showTOCDrawer && activeSelectedText == nil else { return }
                                    turnPage(delta: delta)
                                }
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        .padding(.leading, marginLeft)
                        .padding(.trailing, marginRight)
                        .padding(.top, marginTop)
                        .padding(.bottom, marginBottom)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(theme.backgroundColor)
                        .offset(x: (pageMode == .cover && pageDragOffset > 0 && hasAdjacent) ? 0 : pageDragOffset)
                        .shadow(
                            color: (pageMode == .cover && pageDragOffset < -1) ? Color.black.opacity(0.18) : .clear,
                            radius: 10, x: 4, y: 0
                        )
                        .id("\(currentIndex)-\(currentPageIndex)")
                        .transition(pageTransition)

                        // 覆盖向前（右滑回上一页）时，上一页从左侧覆入
                        if isInteractiveDrag && hasAdjacent && pageMode == .cover && pageDragOffset > 0 {
                            staticPreviewPage(index: adjacentIndex, size: size)
                                .offset(x: -size.width + pageDragOffset)
                                .shadow(color: Color.black.opacity(0.22), radius: 12, x: 5, y: 0)
                        }
                    }
                    .clipped()
                }
            }
            .contentShape(Rectangle())
            // 四周边距点击同样生效，且有活跃选区时轻点边距可取消选区
            .readingSpatialTap { loc in
                guard !isDraggingPage,
                      Date().timeIntervalSince(lastDragEndedAt) > 0.22 else { return }
                if activeSelectedText != nil {
                    clearSelection()
                    return
                }
                let inHorizontalMargin = loc.x < marginLeft || loc.x > size.width - marginRight
                let inVerticalMargin = loc.y < marginTop || loc.y > size.height - marginBottom
                if inHorizontalMargin || inVerticalMargin {
                    handleTap(location: loc, in: size)
                }
            }
            // 有活跃选区或菜单/抽屉展开时禁用翻页拖动手势，确保选区手柄与菜单操作零冲突
            .simultaneousGesture((activeSelectedText == nil && !showChrome && !showTOCDrawer) ? paginatedSwipeGesture(size: size) : nil)
        }
    }

    /// 与主正文 `PureReadSelectableTextCanvas` 共用完全一致的 `PureReadPaginator.buildAttributedString` 渲染邻页位图，彻底消除拖页松手后的行距/段距跳变。
    @ViewBuilder
    private func staticPreviewPage(index: Int, size: CGSize) -> some View {
        if pages.indices.contains(index) {
            let slice = pages[index]
            let img = PureReadPaginator.renderPageImage(
                text: slice.text,
                chapterTitle: index == 0 ? currentChapter?.title : nil,
                size: size,
                spec: typographySpec,
                backgroundColor: theme.uiBackgroundColor,
                textColor: theme.uiTextColor,
                insets: contentEdgeInsets
            )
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
                Task { await loadChapter(at: currentIndex) }
            }
            .font(.caption2.weight(.medium))
            .readingSecondaryButtonStyle()
            if !activeBook.isLocal {
                Button("换源") {
                    showChangeSourceSheet = true
                }
                .font(.caption2.weight(.medium))
                .readingSecondaryButtonStyle()
            }
            if currentIndex + 1 < chapters.count {
                Button("下一章") {
                    Task { await goChapter(currentIndex + 1) }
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

    private func paginatedSwipeGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .onChanged { value in
                // 左侧 24pt 热区保留给系统/侧边阻尼返回手势，避免翻页抢占返回
                guard value.startLocation.x > 24 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                // 严格水平轴锁定：排除纵向抖动，避免误触发
                guard abs(dx) > abs(dy) * 1.35 else { return }
                curlSettleTask?.cancel()
                isDraggingPage = true
                let forward = dx < 0
                if pageMode == .curl3D {
                    let canCurlInChapter = forward
                        ? (currentPageIndex + 1 < pages.count)
                        : (currentPageIndex > 0)
                    if canCurlInChapter {
                        isDraggingCurl = true
                        curlForward = forward
                        curlAnchorY = min(0.92, max(0.08, value.location.y / max(1, size.height)))
                        let ratio = abs(dx) / max(1, size.width)
                        curlDragFraction = min(0.98, max(0.02, ratio))
                    } else {
                        isDraggingCurl = false
                    }
                } else if pageMode == .cover || pageMode == .slide {
                    let canDragInChapter = forward
                        ? (currentPageIndex + 1 < pages.count)
                        : (currentPageIndex > 0)
                    pageDragOffset = canDragInChapter ? dx : (dx * 0.28)
                }
            }
            .onEnded { value in
                guard value.startLocation.x > 24 else {
                    isDraggingPage = false
                    pageDragOffset = 0
                    return
                }
                let dx = value.translation.width
                let dy = value.translation.height
                let predictedDx = value.predictedEndTranslation.width
                isDraggingPage = false
                // 无论滑动是否达到翻页阈值，都写入冷却时间戳，彻底阻断“滑动被误判为点击”
                lastDragEndedAt = Date()

                let isHorizontal = abs(dx) > abs(dy) * 1.35
                let shouldFlip = isHorizontal && (abs(dx) > 42 || abs(predictedDx) > 95)

                if pageMode == .curl3D && isDraggingCurl {
                    settleCurlAnimation(commit: shouldFlip, forward: dx < 0)
                    return
                }

                if pageMode == .cover || pageMode == .slide {
                    let forward = dx < 0
                    let targetInChapter = forward ? (currentPageIndex + 1) : (currentPageIndex - 1)
                    if shouldFlip && pages.indices.contains(targetInChapter) {
                        lastTurnDelta = forward ? 1 : -1
                        withAnimation(.easeOut(duration: 0.18)) {
                            pageDragOffset = forward ? -size.width : size.width
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) {
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                currentPageIndex = targetInChapter
                                pageDragOffset = 0
                            }
                        }
                        return
                    } else {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                            pageDragOffset = 0
                        }
                    }
                }

                guard shouldFlip else { return }
                if dx < 0 {
                    if isAbnormalShortChapter && currentPageIndex + 1 >= pages.count {
                        Task { await goChapter(currentIndex + 1) }
                    } else {
                        turnPage(delta: 1)
                    }
                } else {
                    turnPage(delta: -1)
                }
            }
    }

    private func settleCurlAnimation(commit: Bool, forward: Bool) {
        curlSettleTask?.cancel()
        let start = curlDragFraction
        let target: CGFloat = commit ? 1.0 : 0.0
        let steps = 8
        curlSettleTask = Task { @MainActor in
            for step in 1...steps {
                if Task.isCancelled { return }
                let t = CGFloat(step) / CGFloat(steps)
                let eased = 1 - pow(1 - t, 2)
                curlDragFraction = start + (target - start) * eased
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            if commit {
                let delta = forward ? 1 : -1
                lastTurnDelta = delta
                let nextIdx = currentPageIndex + delta
                if pages.indices.contains(nextIdx) {
                    currentPageIndex = nextIdx
                }
            }
            isDraggingCurl = false
            curlDragFraction = 0
        }
    }

    private var abnormalChapterSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                lastDragEndedAt = Date()
                guard abs(dx) > abs(dy) * 1.35 else { return }
                if currentIndex == 0 && value.startLocation.x < 34 && dx > 76 {
                    dismiss()
                    return
                }
                if dx < -46 || value.predictedEndTranslation.width < -95 {
                    if currentIndex + 1 < chapters.count {
                        Task { await goChapter(currentIndex + 1) }
                    } else {
                        Toast.show("已是最后一章")
                    }
                } else if dx > 46 || value.predictedEndTranslation.width > 95 {
                    if currentIndex > 0 {
                        Task { await goChapter(currentIndex - 1, landOnLastPage: pageMode.isPaginated) }
                    } else {
                        Toast.show("已是第一章")
                    }
                }
            }
    }

    private func clearSelection() {
        activeSelectedText = nil
        activeSelectedRect = nil
        clearSelectionToken = UUID()
    }

    private var pageTransition: AnyTransition {
        if theme == .eink || pageMode == .none {
            return .identity
        }
        let forward = lastTurnDelta >= 0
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
        let displayParagraph = paragraph.hasPrefix("\u{3000}") ? paragraph : "\u{3000}\u{3000}\(paragraph)"
        return Text(displayParagraph)
            .font(.system(size: fontSize))
            .lineSpacing(lineSpacing)
            .foregroundStyle(theme.textColor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu {
                Button {
                    UIPasteboard.general.string = paragraph
                    Toast.show("已复制段落")
                } label: {
                    Label("复制正文", systemImage: "doc.on.doc")
                }
                Button {
                    selectedParagraph = paragraph
                    replaceDraftName = "净化：\(paragraph.prefix(12))"
                    replaceDraftPattern = NSRegularExpression.escapedPattern(for: paragraph)
                    replaceDraftReplacement = ""
                    showReplaceRuleSheet = true
                } label: {
                    Label("添加净化规则", systemImage: "wand.and.stars")
                }
                Button {
                    quickExplainText = paragraph
                    showQuickExplain = true
                } label: {
                    Label("AI 轻解这段", systemImage: "sparkles")
                }
                Button {
                    selectedParagraph = paragraph
                    highlightDraftNote = ""
                    highlightDraftColor = .amber
                    showHighlightSheet = true
                } label: {
                    Label("划线 / 写批注", systemImage: "highlighter")
                }
            }
    }

    // MARK: - 跟手选区菜单定位器

    private func anchoredSelectionOverlay(picked: String) -> some View {
        GeometryReader { geo in
            let menuHeight: CGFloat = 164
            let headerOffset: CGFloat = showHeader ? 34 : 0
            let bannerOffset: CGFloat = isAbnormalShortChapter ? 68 : 0
            let topOffset = headerOffset + verticalPadding + bannerOffset
            let selRect = activeSelectedRect ?? CGRect(x: geo.size.width * 0.5 - 60, y: geo.size.height * 0.45, width: 120, height: 28)
            let mappedMinY = topOffset + selRect.minY
            let mappedMaxY = topOffset + selRect.maxY
            let canPlaceAbove = mappedMinY - 14 - menuHeight > max(geo.safeAreaInsets.top + 8, 24)
            let targetY: CGFloat = canPlaceAbove
                ? (mappedMinY - 14 - menuHeight / 2)
                : min(geo.size.height - menuHeight / 2 - 24, mappedMaxY + 24 + menuHeight / 2)

            PureReadFloatingSelectionCallout(
                selectedText: picked,
                activeColor: rememberedHighlightColor,
                activeStyle: rememberedHighlightStyle,
                onQuickHighlight: { color, style in
                    lastHighlightColorRaw = color.rawValue
                    lastHighlightStyleRaw = style.rawValue
                    clearSelection()
                    Task { await saveQuickHighlight(quote: picked, color: color, style: style) }
                },
                onCopy: {
                    UIPasteboard.general.string = picked
                    clearSelection()
                    Toast.show("已复制选中内容")
                },
                onNote: {
                    selectedParagraph = picked
                    highlightDraftNote = ""
                    highlightDraftColor = rememberedHighlightColor
                    highlightDraftStyle = rememberedHighlightStyle
                    clearSelection()
                    showHighlightSheet = true
                },
                onAIExplain: {
                    quickExplainText = picked
                    quickExplainMode = .explain
                    clearSelection()
                    showQuickExplain = true
                },
                onDictionary: {
                    let term = String(picked.prefix(32))
                    clearSelection()
                    dictionaryTerm = term
                },
                onTranslate: {
                    quickExplainText = picked
                    quickExplainMode = .translate
                    clearSelection()
                    showQuickExplain = true
                },
                onSpeak: {
                    clearSelection()
                    startSpeakingCurrentChapter(fromExcerpt: picked)
                },
                onQuoteCard: {
                    clearSelection()
                    quoteCardText = picked
                },
                onSearchInBook: {
                    ftsQuery = String(picked.prefix(24))
                    clearSelection()
                    showSearchSheet = true
                    Task { await runFTSSearch() }
                },
                onReplaceRule: {
                    selectedParagraph = picked
                    replaceDraftName = "净化：\(picked.prefix(12))"
                    replaceDraftPattern = NSRegularExpression.escapedPattern(for: picked)
                    replaceDraftReplacement = ""
                    clearSelection()
                    showReplaceRuleSheet = true
                },
                onCancel: {
                    clearSelection()
                }
            )
            .position(x: geo.size.width / 2, y: max(menuHeight / 2 + 16, targetY))
        }
    }

    private func saveQuickHighlight(quote: String, color: HighlightColor, style: HighlightStyle) async {
        let hl = ReadingHighlight(
            bookUrl: activeBook.bookUrl,
            bookName: activeBook.name,
            bookAuthor: activeBook.author,
            chapterIndex: currentIndex,
            chapterTitle: currentChapter?.title ?? "第 \(currentIndex + 1) 章",
            startOffset: 0,
            length: quote.count,
            quote: quote,
            note: "",
            tags: [],
            color: color,
            style: style
        )
        try? await container.highlightStore.upsert(hl)
        await reloadTOCHighlights()
        Toast.show("已添加\(color.displayName)\(style.shortName)")
    }

    private func toggleCurrentChapterBookmark() async {
        if let existing = tocBookmarks.first(where: {
            $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == currentIndex
        }) {
            try? await container.libraryStore.deleteBookmark(id: existing.id)
            await reloadTOCHighlights()
            Toast.show("已移除本章书签", minimumBarHeight: showChrome ? 176 : 0)
        } else {
            let excerpt: String
            if pageMode.isPaginated, pages.indices.contains(currentPageIndex) {
                excerpt = String(pages[currentPageIndex].text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
            } else {
                excerpt = String(chapterBody.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
            }
            let bm = PureReadBookmark(
                bookUrl: activeBook.bookUrl,
                bookName: activeBook.name,
                bookAuthor: activeBook.author,
                chapterIndex: currentIndex,
                chapterPosition: currentPageIndex,
                chapterTitle: currentChapter?.title ?? "第 \(currentIndex + 1) 章",
                excerpt: excerpt.isEmpty ? (currentChapter?.title ?? "书签") : excerpt,
                note: ""
            )
            try? await container.libraryStore.upsertBookmark(bm)
            await reloadTOCHighlights()
            Toast.show("已添加书签", minimumBarHeight: showChrome ? 176 : 0)
        }
    }

    private func startSpeakingCurrentChapter(fromExcerpt excerpt: String?) {
        let spokenBody: String
        if let excerpt, !excerpt.isEmpty, let range = chapterBody.range(of: excerpt) {
            spokenBody = String(chapterBody[range.lowerBound...])
        } else {
            spokenBody = chapterBody
        }
        Task {
            let engine = container.ttsEngines.first(where: \.isDefault) ?? container.ttsEngines.first
            let apiKey: String?
            if let id = engine?.id {
                apiKey = await container.ttsConfigStore.loadAPIKey(forEngineId: id)
            } else {
                apiKey = nil
            }
            container.audioController.onRequestNextChapter = {
                let nextIdx = currentIndex + 1
                guard chapters.indices.contains(nextIdx) else { return nil }
                await loadChapter(at: nextIdx)
                guard errorMessage == nil else { return nil }
                let title = chapters.indices.contains(nextIdx) ? chapters[nextIdx].title : activeBook.name
                return (title: title, body: chapterBody)
            }
            container.audioController.startReading(
                book: activeBook,
                bookTitle: activeBook.name,
                chapterTitle: currentChapter?.title ?? activeBook.name,
                text: spokenBody,
                engine: engine,
                apiKey: apiKey
            )
            Toast.show(
                excerpt == nil ? "已开始朗读本章" : "已从选中位置开始朗读",
                minimumBarHeight: showChrome ? 248 : 0
            )
        }
    }

    // MARK: - 顶部 / 底部菜单栏

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            chromeTopBar
            // 留出左侧 24pt 给系统/侧边阻尼返回手势
            Color.clear
                .contentShape(Rectangle())
                .padding(.leading, 24)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.18)) { showChrome = false }
                }
            if isScrubbingSlider {
                chromeScrubPreviewCard
            }
            chromeBottomBar
        }
    }

    private var chromeTopBar: some View {
        let totalCh = max(1, chapters.count)
        let wholePct = Int((Double(currentIndex + 1) / Double(totalCh) * 100).rounded())
        let isDarkReading = (theme == .slate || theme == .oled || (theme == .system && colorScheme == .dark))

        return HStack(spacing: 6) {
            Button { animatedExitReader() } label: {
                Image(systemName: "chevron.backward")
                    .font(.title3.weight(.semibold))
                    .frame(width: 34, height: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(activeBook.name)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let chTitle = currentChapter?.title, !chTitle.isEmpty {
                        Text(chTitle)
                            .lineLimit(1)
                        Text("· 全书 \(wholePct)%")
                            .fixedSize()
                    } else {
                        Text("全书 \(wholePct)%")
                            .fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)

            if !showAIFloatingOrb {
                Button {
                    aiExcerptDraft = nil
                    showAICompanion = true
                } label: {
                    Image(systemName: "sparkles")
                        .frame(width: 34, height: 36)
                }
                .accessibilityIdentifier("reader.aiButton")
            }

            Button {
                Task { await toggleCurrentChapterBookmark() }
            } label: {
                Image(systemName: isCurrentChapterBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(isCurrentChapterBookmarked ? ReadingTheme.coral : ReadingTheme.ink)
                    .frame(width: 34, height: 36)
            }
            .accessibilityIdentifier("reader.bookmarkButton")

            chromeMoreMenu(isDarkReading: isDarkReading)
        }
        .foregroundStyle(ReadingTheme.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    private func chromeMoreMenu(isDarkReading: Bool) -> some View {
        Menu {
            Button { showSearchSheet = true } label: {
                Label("搜索正文", systemImage: "magnifyingglass")
            }
            Button {
                aiExcerptDraft = nil
                showAICompanion = true
            } label: {
                Label("AI 伴读", systemImage: "sparkles")
            }
            Button {
                tocActiveTab = .highlights
                withAnimation(.easeInOut(duration: 0.22)) {
                    showChrome = false
                    showTOCDrawer = true
                }
            } label: {
                Label("划线与笔记", systemImage: "highlighter")
            }
            Button {
                tocActiveTab = .bookmarks
                withAnimation(.easeInOut(duration: 0.22)) {
                    showChrome = false
                    showTOCDrawer = true
                }
            } label: {
                Label("书签列表", systemImage: "bookmark")
            }
            if !activeBook.isLocal {
                Button { showChangeSourceSheet = true } label: {
                    Label("切换书源", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            Button {
                toggleAutoRead()
            } label: {
                Label(isAutoReading ? "停止自动阅读" : "自动阅读", systemImage: isAutoReading ? "pause.circle" : "play.circle")
            }
            Button {
                editContentDraft = chapterBody
                showChrome = false
                showEditContentSheet = true
            } label: {
                Label("编辑本章正文", systemImage: "square.and.pencil")
            }
            Button {
                enableReplaceRules.toggle()
                Toast.show(enableReplaceRules ? "已开启正文净化" : "已暂停正文净化")
            } label: {
                Label(enableReplaceRules ? "暂停正文净化" : "启用正文净化", systemImage: "wand.and.stars")
            }
            Button { showDownloadSheet = true } label: {
                Label("离线下载管理", systemImage: "arrow.down.circle")
            }
            Button {
                Task { await loadChapter(at: currentIndex) }
            } label: {
                Label("重新获取本章", systemImage: "arrow.clockwise")
            }
            Divider()
            Button {
                themeRaw = isDarkReading ? PureReadTheme.paper.rawValue : PureReadTheme.slate.rawValue
            } label: {
                Label(isDarkReading ? "切换为日间" : "切换为夜间", systemImage: isDarkReading ? "sun.max" : "moon")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .frame(width: 34, height: 36)
        }
    }

    private var chromeScrubPreviewCard: some View {
        let totalCh = max(1, chapters.count)
        let previewIdx = scrubbingChapterIndex ?? currentIndex
        let previewTitle = chapters.indices.contains(previewIdx) ? chapters[previewIdx].title : (currentChapter?.title ?? "")
        return VStack(spacing: 3) {
            if scrubCurrentChapterMode && pageMode.isPaginated && !pages.isEmpty {
                let pagePct = Int((Double(currentPageIndex + 1) / Double(max(1, pages.count)) * 100).rounded())
                Text("本章 \(pagePct)% · 第 \(currentPageIndex + 1)/\(pages.count) 页")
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
        .padding(.bottom, 10)
    }

    private var chromeSpeechControlSection: some View {
        let audio = container.audioController
        let ambientKind = AmbientNoisePlayer.shared.kind
        let timerTitle: String = {
            if audio.stopAfterCurrentChapter { return "本章末" }
            if let mins = audio.sleepMinutesRemaining { return "\(mins)分" }
            return "定时"
        }()
        return VStack(spacing: 8) {
            if let err = audio.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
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
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 0) {
                speechRowButton(
                    title: String(format: "%.1f×", audio.speechRate),
                    subtitle: "倍速",
                    icon: nil
                ) { showQuickRateSheet = true }

                speechRowButton(
                    title: timerTitle,
                    subtitle: nil,
                    icon: "timer"
                ) { showQuickTimerSheet = true }

                speechRowButton(
                    title: ambientKind == .off ? "氛围" : ambientKind.title,
                    subtitle: nil,
                    icon: ambientKind == .off ? "cloud.rain" : "cloud.rain.fill"
                ) { showQuickAmbientSheet = true }

                speechRowButton(
                    title: "沉浸听书",
                    subtitle: nil,
                    icon: "waveform.circle"
                ) { showAudioSheet = true }

                speechRowButton(
                    title: "朗读设置",
                    subtitle: nil,
                    icon: "slider.horizontal.3"
                ) { showQuickTTSSettingsSheet = true }
            }
        }
    }

    private var chromeBottomBar: some View {
        let totalCh = max(1, chapters.count)
        let displayChapterIdx = scrubbingChapterIndex ?? currentIndex
        let showSpeechRow = hasAudioOverlayForThisBook || container.audioController.lastError != nil

        return VStack(spacing: 12) {
            if showSpeechRow {
                chromeSpeechControlSection
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
            }

            HStack(spacing: 8) {
                Text("第 \(displayChapterIdx + 1) / \(totalCh) 章")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
                if pageMode.isPaginated && pages.count > 1 {
                    Button {
                        scrubCurrentChapterMode.toggle()
                    } label: {
                        Text(scrubCurrentChapterMode ? "本章进度" : "全书进度")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(ReadingTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await goChapter(currentIndex - 1) }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                }
                .disabled(currentIndex <= 0)

                if scrubCurrentChapterMode && pageMode.isPaginated && pages.count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(currentPageIndex) },
                            set: { currentPageIndex = Int($0.rounded()) }
                        ),
                        in: 0...Double(max(1, pages.count - 1)),
                        step: 1
                    ) { editing in
                        isScrubbingSlider = editing
                    }
                    .tint(ReadingTheme.accent)
                } else if chapters.count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(scrubbingChapterIndex ?? currentIndex) },
                            set: { scrubbingChapterIndex = Int($0.rounded()) }
                        ),
                        in: 0...Double(chapters.count - 1),
                        step: 1
                    ) { editing in
                        isScrubbingSlider = editing
                        if !editing {
                            let target = scrubbingChapterIndex ?? currentIndex
                            scrubbingChapterIndex = nil
                            if target != currentIndex {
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
                    Task { await goChapter(currentIndex + 1) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                }
                .disabled(currentIndex + 1 >= chapters.count)
            }
            .foregroundStyle(ReadingTheme.ink)

            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 0) {
                toolbarButton(title: "目录", icon: "list.bullet") {
                    tocActiveTab = .catalog
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showChrome = false
                        showTOCDrawer = true
                    }
                }
                if !activeBook.isLocal {
                    toolbarButton(title: "换源", icon: "arrow.triangle.2.circlepath") {
                        showChangeSourceSheet = true
                    }
                    .accessibilityIdentifier("reader.changeSourceButton")
                } else {
                    toolbarButton(title: "AI 伴读", icon: "sparkles") {
                        aiExcerptDraft = nil
                        showAICompanion = true
                    }
                }
                toolbarButton(
                    title: hasAudioOverlayForThisBook ? (container.audioController.isPlaying ? "暂停朗读" : "继续朗读") : "朗读",
                    icon: container.audioController.isPlaying ? "pause.circle" : "headphones"
                ) {
                    stopAutoRead()
                    if hasAudioOverlayForThisBook {
                        container.audioController.togglePlayPause()
                    } else {
                        startSpeakingCurrentChapter(fromExcerpt: nil)
                    }
                }
                .accessibilityIdentifier("reader.audioButton")
                toolbarButton(title: "设置", icon: "gearshape") {
                    showChrome = false
                    showMoreSettings = false
                    showSettingsSheet = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    private func speechRowButton(title: String, subtitle: String?, icon: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .regular))
                        .frame(height: 18)
                    Text(title)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                } else {
                    Text(title)
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                        .frame(height: 18)
                    Text(subtitle ?? "")
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(ReadingTheme.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toolbarButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .regular))
                    .frame(height: 22)
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(ReadingTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 左侧全高边缘抽屉目录（目录 / 书签 / 划线 + 筛选菜单 + 离线下载）

    private var tocDrawerOverlay: some View {
        let safeInsets = Self.windowSafeAreaInsets
        return GeometryReader { geo in
            let drawerWidth: CGFloat = horizontalSizeClass == .regular
                ? min(420, geo.size.width * 0.52)
                : geo.size.width * 0.84
            let topInset = max(16, safeInsets.top + 8)
            let bottomInset = max(16, safeInsets.bottom + 8)

            ZStack(alignment: .leading) {
                Color.black.opacity(max(0.0, 0.36 * (1.0 + Double(tocDragOffset / max(1, drawerWidth)))))
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showTOCDrawer = false
                            tocDragOffset = 0
                        }
                    }

                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        // 顶部三标签分栏 + 圆形关闭按钮
                        HStack(spacing: 10) {
                            Picker("抽屉标签", selection: $tocActiveTab) {
                                ForEach(TOCDrawerTab.allCases) { tab in
                                    Text(tab.rawValue).tag(tab)
                                }
                            }
                            .pickerStyle(.segmented)

                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .frame(width: 30, height: 30)
                                    .background(ReadingTheme.flatCard, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭目录")
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, topInset)
                        .padding(.bottom, 12)

                        // 书名与章数概览
                        HStack(alignment: .firstTextBaseline) {
                            Text(book.name)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("共 \(chapters.count) 章")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)

                        if tocActiveTab == .catalog {
                            // 全宽胶囊搜索栏
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.subheadline)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                TextField("搜索章节标题", text: $tocSearch)
                                    .font(.subheadline)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                if !tocSearch.isEmpty {
                                    Button { tocSearch = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(ReadingTheme.flatCard, in: Capsule())
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)

                            // 单行紧凑工具条：定位、状态筛选菜单、正倒序、离线下载
                            HStack(spacing: 8) {
                                Button {
                                    proxy.scrollTo(currentIndex, anchor: .center)
                                } label: {
                                    Label("当前", systemImage: "location")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(ReadingTheme.ink)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(ReadingTheme.flatCard, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                if let latestIdx = chapters.lastIndex(where: { !$0.isVolume }) {
                                    Button {
                                        proxy.scrollTo(latestIdx, anchor: .bottom)
                                    } label: {
                                        Text("最新")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(ReadingTheme.ink)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 6)
                                            .background(ReadingTheme.flatCard, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }

                                Menu {
                                    Section("阅读状态") {
                                        ForEach(TOCReadFilter.allCases) { f in
                                            Button {
                                                tocReadFilter = f
                                            } label: {
                                                if tocReadFilter == f {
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
                                                tocOfflineFilter = f
                                            } label: {
                                                if tocOfflineFilter == f {
                                                    Label(f.rawValue, systemImage: "checkmark")
                                                } else {
                                                    Text(f.rawValue)
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(tocFilterMenuTitle)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .foregroundStyle(ReadingTheme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(ReadingTheme.flatCard, in: Capsule())
                                }
                                .accessibilityIdentifier("toc.filterMenu")

                                Spacer(minLength: 4)

                                Button {
                                    tocReversed.toggle()
                                } label: {
                                    Image(systemName: "arrow.up.arrow.down")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(ReadingTheme.ink)
                                        .frame(width: 30, height: 30)
                                        .background(ReadingTheme.flatCard, in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(tocReversed ? "正序排列" : "倒序排列")

                                Button {
                                    showDownloadSheet = true
                                } label: {
                                    Image(systemName: "arrow.down.circle")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(ReadingTheme.ink)
                                        .frame(width: 30, height: 30)
                                        .background(ReadingTheme.flatCard, in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("离线下载")
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)

                            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)

                            List(filteredTOCChapters) { chapter in
                                let isCurrent = chapter.index == currentIndex
                                let isRead = readIndices.contains(chapter.index)
                                let isDownloaded = downloadedIndices.contains(chapter.index)
                                let isCollapsed = collapsedVolumeIndices.contains(chapter.index)
                                Button {
                                    if chapter.isVolume {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            if isCollapsed {
                                                collapsedVolumeIndices.remove(chapter.index)
                                            } else {
                                                collapsedVolumeIndices.insert(chapter.index)
                                            }
                                        }
                                    } else {
                                        recordReturnPointIfNeeded(targetChapterIndex: chapter.index)
                                        withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                                        Task { await loadChapter(at: chapter.index) }
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        if chapter.isVolume {
                                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(ReadingTheme.secondaryInk)
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(chapter.title)
                                                .font(chapter.isVolume ? .caption.weight(.bold) : (isCurrent ? .subheadline.weight(.semibold) : .subheadline))
                                                .foregroundStyle(chapter.isVolume ? ReadingTheme.secondaryInk : (isCurrent ? ReadingTheme.accent : (isRead ? ReadingTheme.secondaryInk : ReadingTheme.ink)))
                                                .lineLimit(1)
                                            if !chapter.isVolume {
                                                Text(readBadgeLabel(for: chapter.index))
                                                    .font(.caption2)
                                                    .foregroundStyle(isCurrent ? ReadingTheme.accent : ReadingTheme.tertiaryInk)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        if !chapter.isVolume {
                                            HStack(spacing: 3) {
                                                if isDownloaded {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 9, weight: .bold))
                                                }
                                                Text(isDownloaded ? "已下载" : "可下载")
                                                    .font(.caption2)
                                            }
                                            .foregroundStyle(isDownloaded ? ReadingTheme.secondaryInk : ReadingTheme.tertiaryInk)
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
                                .listRowBackground(chapter.isVolume ? ReadingTheme.flatCard.opacity(0.6) : (isCurrent ? ReadingTheme.flatCard : Color.clear))
                                .id(chapter.index)
                            }
                            .listStyle(.plain)
                            .onAppear {
                                proxy.scrollTo(currentIndex, anchor: .center)
                            }
                        } else if tocActiveTab == .bookmarks {
                            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                            if tocBookmarks.isEmpty {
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
                                    ForEach(tocBookmarks) { item in
                                        Button {
                                            recordReturnPointIfNeeded(targetChapterIndex: item.chapterIndex)
                                            withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                                            Task { await loadChapter(at: item.chapterIndex) }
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
                        } else {
                            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                            if tocHighlights.isEmpty {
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
                                List(tocHighlights) { item in
                                    Button {
                                        recordReturnPointIfNeeded(targetChapterIndex: item.chapterIndex)
                                        withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                                        Task { await loadChapter(at: item.chapterIndex) }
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
                                }
                                .listStyle(.plain)
                            }
                        }
                    }
                    .padding(.bottom, bottomInset)
                }
                .frame(width: drawerWidth, height: geo.size.height)
                .background(ReadingTheme.canvas)
                .clipShape(PureReadTrailingRoundedRect(radius: 18))
                .shadow(color: .black.opacity(0.16), radius: 18, x: 4, y: 0)
                .offset(x: min(0, tocDragOffset))
                // 严格水平轴锁定且在书签页停用，避免与书签左滑删除（swipeActions）冲突
                .simultaneousGesture(
                    tocActiveTab == .bookmarks ? nil : DragGesture(minimumDistance: 16)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard dx < 0, abs(dx) > abs(dy) * 1.5 else { return }
                            tocDragOffset = dx
                        }
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if dx < 0 && abs(dx) > abs(dy) * 1.4 && (dx < -65 || value.predictedEndTranslation.width < -140) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showTOCDrawer = false
                                    tocDragOffset = 0
                                }
                            } else {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    tocDragOffset = 0
                                }
                            }
                        }
                )
            }
            .ignoresSafeArea(edges: .vertical)
        }
        .ignoresSafeArea(edges: .vertical)
    }

    private var tocFilterMenuTitle: String {
        if tocReadFilter == .all && tocOfflineFilter == .all { return "全部章节" }
        var parts: [String] = []
        if tocReadFilter != .all { parts.append(tocReadFilter.rawValue) }
        if tocOfflineFilter != .all { parts.append(tocOfflineFilter.rawValue) }
        return parts.joined(separator: " · ")
    }

    private func reloadTOCHighlights() async {
        let all = (try? await container.highlightStore.allHighlights()) ?? []
        tocHighlights = all.filter { $0.bookUrl == activeBook.bookUrl }
        tocBookmarks = (try? await container.libraryStore.loadBookmarks(bookUrl: activeBook.bookUrl)) ?? []
    }

    private func recordReturnPointIfNeeded(targetChapterIndex: Int) {
        guard targetChapterIndex != currentIndex else { return }
        returnPoint = (
            chapterIndex: currentIndex,
            title: currentChapter?.title ?? "第 \(currentIndex + 1) 章",
            pageIndex: currentPageIndex
        )
    }

    private func readBadgeLabel(for index: Int) -> String {
        if index == currentIndex { return "正在阅读" }
        if readIndices.contains(index) { return "已读" }
        return "未读"
    }

    private var filteredTOCChapters: [PureReadChapter] {
        let q = tocSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        var visible: [PureReadChapter] = []
        var activeVolumeCollapsed = false
        for ch in chapters {
            if ch.isVolume {
                activeVolumeCollapsed = collapsedVolumeIndices.contains(ch.index)
                if q.isEmpty || ch.title.localizedCaseInsensitiveContains(q) {
                    visible.append(ch)
                }
                continue
            }
            if activeVolumeCollapsed && q.isEmpty { continue }
            visible.append(ch)
        }

        var list = tocReversed ? Array(visible.reversed()) : visible
        if !q.isEmpty {
            list = list.filter { $0.title.localizedCaseInsensitiveContains(q) }
        }
        switch tocReadFilter {
        case .all: break
        case .reading: list = list.filter { $0.index == currentIndex }
        case .read: list = list.filter { readIndices.contains($0.index) }
        case .unread: list = list.filter { $0.index != currentIndex && !readIndices.contains($0.index) }
        }
        switch tocOfflineFilter {
        case .all: break
        case .downloaded: list = list.filter { downloadedIndices.contains($0.index) }
        case .available: list = list.filter { !$0.isVolume && !downloadedIndices.contains($0.index) }
        }
        return list
    }

    // MARK: - 阅读设置（两级面板：快捷设置 -> 更多设置 4 分类）

    private var settingsSheet: some View {
        Group {
            if showMoreSettings {
                moreSettingsContent
            } else {
                quickSettingsContent
            }
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .readingScrollableHalfSheet(fraction: showMoreSettings ? 0.72 : 0.68)
    }

    private var quickSettingsContent: some View {
        VStack(spacing: 0) {
            // 顶部拖拽指示条 + 标题/完成
            HStack {
                Text("阅读设置")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Button("完成") {
                    showSettingsSheet = false
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 10)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    // 1. 亮度调节 + 内联跟随系统开关
                    HStack(spacing: 10) {
                        Image(systemName: "sun.min")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Slider(
                            value: Binding(
                                get: { manualBrightness },
                                set: { val in
                                    if useSystemBrightness { useSystemBrightness = false }
                                    manualBrightness = val
                                }
                            ),
                            in: 0.05...1.0
                        )
                        .tint(ReadingTheme.accent)
                        Image(systemName: "sun.max")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)

                        Button {
                            useSystemBrightness.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                if useSystemBrightness {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                Text("系统")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(useSystemBrightness ? ReadingTheme.onAccent : ReadingTheme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                useSystemBrightness ? ReadingTheme.accentFill : ReadingTheme.canvas,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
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
                            fontSize = max(12, fontSize - 1)
                        } label: {
                            Text("A−")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(ReadingTheme.canvas, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Text("\(Int(fontSize))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(width: 30)

                        Button {
                            fontSize = min(40, fontSize + 1)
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
                            ForEach(PureReadReaderFont.allCases) { f in
                                Button {
                                    readerFontName = f.rawValue
                                } label: {
                                    if readerFontName == f.rawValue {
                                        Label(f.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(f.displayName)
                                    }
                                }
                            }
                        } label: {
                            Text(PureReadReaderFont.resolve(readerFontName).displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(ReadingTheme.canvas, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // 3. 圆形主题色板
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 4) {
                            ForEach(PureReadTheme.allCases) { item in
                                let selected = theme == item
                                Button {
                                    themeRaw = item.rawValue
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

                        // 纸张纹理 4 卡（亮色纸面固定深墨字，避免暗色模式对比度丢失）
                        HStack(spacing: 8) {
                            ForEach(PureReadPaperTexture.allCases) { tex in
                                let active = paperTexture == tex
                                let chipTextColor: Color = tex == .none
                                    ? (active ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                    : Color(red: 0.16, green: 0.14, blue: 0.12)
                                Button {
                                    paperTextureRaw = tex.rawValue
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
                        Picker("翻页方式", selection: $pageModeRaw) {
                            ForEach(PureReadPageMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // 5. 间距直达 + 更多设置双胶囊
                    HStack(spacing: 10) {
                        Button {
                            settingsTab = .layout
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showMoreSettings = true
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.up.and.down.text.horizontal")
                                    .font(.caption)
                                Text("间距与边距")
                                    .font(.subheadline.weight(.medium))
                            }
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            settingsTab = .text
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showMoreSettings = true
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text("更多设置")
                                    .font(.subheadline.weight(.medium))
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.tertiaryInk)
                            }
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("reader.moreSettingsButton")
                    }

                    // 6. 中英文自动间距 + 自动阅读按钮
                    VStack(spacing: 10) {
                        Toggle("中英文自动间距", isOn: $cjkAutoSpacing)
                            .font(.subheadline)
                            .tint(ReadingTheme.toggleTint)
                        Divider()
                        Button {
                            showSettingsSheet = false
                            showChrome = false
                            toggleAutoRead()
                        } label: {
                            Text(isAutoReading ? "停止自动阅读" : "开启自动阅读")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(isAutoReading ? .red : ReadingTheme.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
    }

    private var moreSettingsContent: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showMoreSettings = false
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
                    fontSize = 19
                    fontWeightMode = 0
                    lineSpacing = 10
                    paragraphSpacing = 12
                    letterSpacing = 0
                    horizontalPadding = 22
                    verticalPadding = 10
                    marginLeft = 22
                    marginRight = 22
                    marginTop = 10
                    marginBottom = 10
                    cjkAutoSpacing = true
                    underlineMode = 0
                    titleMode = 0
                    titleFontDelta = 4
                    titleTopSpacing = 0
                    titleBottomSpacing = 20
                    paperTextureRaw = PureReadPaperTexture.none.rawValue
                    Toast.show("已恢复默认排版设置")
                }
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 10)

            Picker("设置分类", selection: $settingsTab) {
                ForEach(ReaderSettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    if let badge = activeSliderBadge {
                        Text(badge)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(ReadingTheme.onAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(ReadingTheme.accentFill, in: Capsule())
                    }
                    switch settingsTab {
                    case .text:
                        // 1. 字号与行距（默认展开）
                        VStack(spacing: 14) {
                            HStack(spacing: 10) {
                                Text("字号")
                                    .font(.subheadline)
                                    .frame(width: 56, alignment: .leading)
                                Button { fontSize = max(12, fontSize - 1) } label: {
                                    Text("A−")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 7)
                                        .background(ReadingTheme.canvas, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                Text("\(Int(fontSize))")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .frame(width: 34)
                                Button { fontSize = min(40, fontSize + 1) } label: {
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
                                Slider(value: $lineSpacing, in: 0...40, step: 1) { editing in
                                    activeSliderBadge = editing ? "行间距 \(Int(lineSpacing)) pt" : nil
                                }.tint(ReadingTheme.accent)
                                Text("\(Int(lineSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                            }
                            Divider()
                            HStack {
                                Text("段间距").font(.subheadline).frame(width: 56, alignment: .leading)
                                Slider(value: $paragraphSpacing, in: 0...40, step: 1) { editing in
                                    activeSliderBadge = editing ? "段间距 \(Int(paragraphSpacing)) pt" : nil
                                }.tint(ReadingTheme.accent)
                                Text("\(Int(paragraphSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                            }
                        }
                        .padding(14)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                        // 2. 字体与段落细调（可折叠）
                        DisclosureGroup("字体与段落", isExpanded: $showParagraphDetails) {
                            VStack(spacing: 12) {
                                Divider().padding(.top, 6)
                                HStack(spacing: 10) {
                                    Text("字体").font(.subheadline).frame(width: 56, alignment: .leading)
                                    Spacer()
                                    Picker("字体", selection: $readerFontName) {
                                        ForEach(PureReadReaderFont.allCases) { f in
                                            Text(f.displayName).tag(f.rawValue)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                }
                                Divider()
                                HStack {
                                    Text("字重").font(.subheadline).frame(width: 56, alignment: .leading)
                                    Picker("字重", selection: $fontWeightMode) {
                                        Text("细体").tag(-1)
                                        Text("正常").tag(0)
                                        Text("粗体").tag(1)
                                    }
                                    .pickerStyle(.segmented)
                                }
                                Divider()
                                HStack {
                                    Text("字间距").font(.subheadline).frame(width: 56, alignment: .leading)
                                    Slider(value: $letterSpacing, in: -2.0...6.0, step: 0.5) { editing in
                                        activeSliderBadge = editing ? String(format: "字间距 %.1f pt", letterSpacing) : nil
                                    }.tint(ReadingTheme.accent)
                                    Text(String(format: "%.1f", letterSpacing)).font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 32, alignment: .trailing)
                                }
                                Divider()
                                HStack {
                                    Text("下划线").font(.subheadline).frame(width: 56, alignment: .leading)
                                    Picker("下划线", selection: $underlineMode) {
                                        Text("关闭").tag(0)
                                        Text("实线").tag(1)
                                        Text("虚线").tag(2)
                                    }
                                    .pickerStyle(.segmented)
                                }
                                Divider()
                                Toggle("首行缩进（两字符）", isOn: $paragraphIndent)
                                    .font(.subheadline)
                                    .tint(ReadingTheme.toggleTint)
                                Divider()
                                Toggle("正文两端对齐", isOn: $justifiedText)
                                    .font(.subheadline)
                                    .tint(ReadingTheme.toggleTint)
                                Divider()
                                Toggle("中英文自动间距", isOn: $cjkAutoSpacing)
                                    .font(.subheadline)
                                    .tint(ReadingTheme.toggleTint)
                                Divider()
                                HStack {
                                    Text("简繁转换").font(.subheadline)
                                    Spacer()
                                    Picker("简繁转换", selection: $zhConvertModeRaw) {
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

                        // 3. 章节标题细调（可折叠）
                        DisclosureGroup("章节标题", isExpanded: $showTitleDetails) {
                            VStack(spacing: 12) {
                                Divider().padding(.top, 6)
                                HStack {
                                    Text("标题模式").font(.subheadline).frame(width: 68, alignment: .leading)
                                    Picker("标题模式", selection: $titleMode) {
                                        Text("左对齐").tag(0)
                                        Text("居中").tag(1)
                                        Text("隐藏").tag(2)
                                    }
                                    .pickerStyle(.segmented)
                                }
                                if titleMode != 2 {
                                    Divider()
                                    HStack {
                                        Text("字号增量").font(.subheadline).frame(width: 68, alignment: .leading)
                                        Slider(value: $titleFontDelta, in: -4...16, step: 1) { editing in
                                            activeSliderBadge = editing ? "标题字号 \(titleFontDelta >= 0 ? "+" : "")\(Int(titleFontDelta)) pt" : nil
                                        }.tint(ReadingTheme.accent)
                                        Text("\(titleFontDelta >= 0 ? "+" : "")\(Int(titleFontDelta))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 30, alignment: .trailing)
                                    }
                                    Divider()
                                    HStack {
                                        Text("标题上距").font(.subheadline).frame(width: 68, alignment: .leading)
                                        Slider(value: $titleTopSpacing, in: 0...60, step: 2) { editing in
                                            activeSliderBadge = editing ? "标题上间距 \(Int(titleTopSpacing)) pt" : nil
                                        }.tint(ReadingTheme.accent)
                                        Text("\(Int(titleTopSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 30, alignment: .trailing)
                                    }
                                    Divider()
                                    HStack {
                                        Text("标题下距").font(.subheadline).frame(width: 68, alignment: .leading)
                                        Slider(value: $titleBottomSpacing, in: 4...60, step: 2) { editing in
                                            activeSliderBadge = editing ? "标题下间距 \(Int(titleBottomSpacing)) pt" : nil
                                        }.tint(ReadingTheme.accent)
                                        Text("\(Int(titleBottomSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 30, alignment: .trailing)
                                    }
                                }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(14)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    case .layout:
                        VStack(spacing: 14) {
                            HStack {
                                Text("左右边距").font(.subheadline).frame(width: 68, alignment: .leading)
                                Slider(
                                    value: Binding(
                                        get: { horizontalPadding },
                                        set: { val in
                                            horizontalPadding = val
                                            marginLeft = val
                                            marginRight = val
                                        }
                                    ),
                                    in: 6...64,
                                    step: 1
                                ) { editing in
                                    activeSliderBadge = editing ? "左右边距 \(Int(horizontalPadding)) pt" : nil
                                }.tint(ReadingTheme.accent)
                                Text("\(Int(horizontalPadding))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                            }
                            Divider()
                            DisclosureGroup("分别调整四边", isExpanded: $showFourMargins) {
                                VStack(spacing: 12) {
                                    Divider().padding(.top, 6)
                                    HStack {
                                        Text("左边距").font(.subheadline).frame(width: 56, alignment: .leading)
                                        Slider(value: $marginLeft, in: 0...64, step: 1) { editing in
                                            activeSliderBadge = editing ? "左边距 \(Int(marginLeft)) pt" : nil
                                        }.tint(ReadingTheme.accent)
                                        Text("\(Int(marginLeft))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                                    }
                                    HStack {
                                        Text("右边距").font(.subheadline).frame(width: 56, alignment: .leading)
                                        Slider(value: $marginRight, in: 0...64, step: 1) { editing in
                                            activeSliderBadge = editing ? "右边距 \(Int(marginRight)) pt" : nil
                                        }.tint(ReadingTheme.accent)
                                        Text("\(Int(marginRight))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                                    }
                                    HStack {
                                        Text("上边距").font(.subheadline).frame(width: 56, alignment: .leading)
                                        Slider(value: $marginTop, in: 0...48, step: 1) { editing in
                                            activeSliderBadge = editing ? "上边距 \(Int(marginTop)) pt" : nil
                                        }.tint(ReadingTheme.accent)
                                        Text("\(Int(marginTop))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                                    }
                                    HStack {
                                        Text("下边距").font(.subheadline).frame(width: 56, alignment: .leading)
                                        Slider(value: $marginBottom, in: 0...48, step: 1) { editing in
                                            activeSliderBadge = editing ? "下边距 \(Int(marginBottom)) pt" : nil
                                        }.tint(ReadingTheme.accent)
                                        Text("\(Int(marginBottom))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                                    }
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.ink)
                            Divider()
                            Toggle("显示页眉（章节名）", isOn: $showHeader)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                            Divider()
                            Toggle("显示页脚（页码与时钟电量）", isOn: $showFooter)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                            Divider()
                            Toggle("沉浸阅读隐藏状态栏", isOn: $hideStatusBar)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                        }
                        .padding(14)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    case .appearance:
                        VStack(spacing: 14) {
                            HStack(spacing: 10) {
                                Image(systemName: "sun.min").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                                Slider(
                                    value: Binding(
                                        get: { manualBrightness },
                                        set: { val in
                                            if useSystemBrightness { useSystemBrightness = false }
                                            manualBrightness = val
                                        }
                                    ),
                                    in: 0.05...1.0
                                )
                                .tint(ReadingTheme.accent)
                                Image(systemName: "sun.max").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            Divider()
                            Toggle("使用系统亮度", isOn: $useSystemBrightness)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                            Divider()
                            Toggle("护眼暖光滤镜", isOn: $eyeCareEnabled)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                            if eyeCareEnabled {
                                HStack {
                                    Text("暖光浓度").font(.subheadline).frame(width: 68, alignment: .leading)
                                    Slider(value: $eyeCareWarmth, in: 0.06...0.40, step: 0.02)
                                        .tint(ReadingTheme.coral)
                                    Text("\(Int(eyeCareWarmth * 100))%").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 34, alignment: .trailing)
                                }
                            }
                            Divider()
                            Toggle("阅读时保持屏幕常亮", isOn: $keepScreenOn)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                        }
                        .padding(14)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                        Text("手动拖动亮度仅作用于阅读期间，退出阅读自动恢复系统亮度。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)

                    case .paging:
                        VStack(spacing: 14) {
                            Picker("翻页方式", selection: $pageModeRaw) {
                                ForEach(PureReadPageMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode.rawValue)
                                }
                            }
                            .pickerStyle(.segmented)
                            Divider()
                            HStack {
                                Text("自动阅读翻页间隔").font(.subheadline)
                                Spacer()
                                Text(String(format: "%.1f 秒", autoReadInterval))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            Slider(value: $autoReadInterval, in: 1.5...20.0, step: 0.5)
                                .tint(ReadingTheme.accent)
                            Button {
                                showSettingsSheet = false
                                showChrome = false
                                toggleAutoRead()
                            } label: {
                                HStack {
                                    Label(isAutoReading ? "停止自动阅读" : "立即开启自动阅读", systemImage: isAutoReading ? "stop.circle" : "play.circle")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(ReadingTheme.ink)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            Divider()
                            Toggle("顶部返回章首按钮", isOn: $returnToChapterStart)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                            Divider()
                            Toggle("音量键翻页", isOn: $volumeKeyEnabled)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                            if volumeKeyEnabled {
                                Divider()
                                Toggle("反转音量键翻页方向", isOn: $volumeKeyInvert)
                                    .font(.subheadline)
                                    .tint(ReadingTheme.toggleTint)
                            }
                            Divider()
                            Button {
                                showSettingsSheet = false
                                showChrome = false
                                showTapZoneEditor = true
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
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
            }
            .opacity(activeSliderBadge == nil ? 1.0 : 0.72)
        }
    }

    // MARK: - 离线下载面板

    private var downloadSheet: some View {
        ReadingNavigationStack {
            Form {
                if let snap = container.downloadSnapshots[book.bookUrl] {
                    Section("当前任务进度") {
                        PureReadLabeledRow("任务状态", value: downloadStateText(snap.state))
                        PureReadLabeledRow("成功 / 目标", value: "\(snap.completedCount) / \(snap.totalTargetCount) 章")
                        if snap.promotedFromCacheCount > 0 {
                            PureReadLabeledRow("缓存直转永久", value: "\(snap.promotedFromCacheCount) 章（零网络请求）")
                        }
                        if snap.failedCount > 0 {
                            PureReadLabeledRow("失败章节", value: "\(snap.failedCount) 章（未计入成功数）")
                        }
                        ProgressView(value: snap.progress)
                        HStack {
                            if snap.state == .running {
                                Button("暂停") {
                                    Task { await container.downloadManager.pause(bookUrl: book.bookUrl) }
                                }
                            } else if snap.state == .paused {
                                Button("继续") {
                                    Task { await container.downloadManager.resume(bookUrl: book.bookUrl) }
                                }
                            }
                            if snap.failedCount > 0 {
                                Button("重试失败章节") {
                                    Task { await container.downloadManager.retryFailed(bookUrl: book.bookUrl) }
                                }
                            }
                        }
                    }
                }

                Section("选择离线下载范围（自动跳过卷标题）") {
                    Button("下载整本书（从首章开始）") {
                        Task {
                            await container.startBookDownload(book: book, chapters: chapters, scope: .wholeBook)
                            await refreshOfflineAndReadState()
                            Toast.show("已开始整本离线下载")
                        }
                    }
                    Button("从当前章起下载 50 章") {
                        Task {
                            await container.startBookDownload(book: book, chapters: chapters, scope: .fromChapter(startIndex: currentIndex, count: 50))
                            Toast.show("已开始下载后续 50 章")
                        }
                    }
                    Button("从当前章起下载 100 章") {
                        Task {
                            await container.startBookDownload(book: book, chapters: chapters, scope: .fromChapter(startIndex: currentIndex, count: 100))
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
                        showDownloadSheet = false
                    }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.56)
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

    private var searchSheet: some View {
        ReadingNavigationStack {
            VStack {
                HStack {
                    TextField("全文搜索（支持防剧透与繁简）…", text: $ftsQuery)
                        .textFieldStyle(.roundedBorder)
                    Button("搜索") {
                        Task { await runFTSSearch() }
                    }
                    .readingProminentButtonStyle()
                }
                .padding()

                List(ftsHits) { hit in
                    Button {
                        recordReturnPointIfNeeded(targetChapterIndex: hit.index)
                        showSearchSheet = false
                        Task { await loadChapter(at: hit.index) }
                    } label: {
                        Text(hit.title)
                    }
                }
            }
            .navigationTitle("书内全文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showSearchSheet = false }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.64)
    }

    private var replaceRuleSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("净化规则（已按字面预填选中文字）") {
                    TextField("规则名称", text: $replaceDraftName)
                    TextField(replaceDraftIsRegex ? "匹配正则" : "匹配文本", text: $replaceDraftPattern)
                        .font(.system(.caption, design: .monospaced))
                    TextField("替换为（留空即删除）", text: $replaceDraftReplacement)
                }
                Section("匹配方式与作用域") {
                    Toggle("使用正则表达式", isOn: $replaceDraftIsRegex)
                        .tint(ReadingTheme.toggleTint)
                    Toggle("仅对本书生效（\(activeBook.name)）", isOn: $replaceDraftCurrentBookOnly)
                        .tint(ReadingTheme.toggleTint)
                }
            }
            .navigationTitle("添加净化规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showReplaceRuleSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存并应用") {
                        let rule = PureReadReplaceRule(
                            name: replaceDraftName.isEmpty ? "正文净化" : replaceDraftName,
                            pattern: replaceDraftPattern,
                            replacement: replaceDraftReplacement,
                            isRegex: replaceDraftIsRegex,
                            scope: replaceDraftCurrentBookOnly ? activeBook.name : nil
                        )
                        Task {
                            await container.saveReplaceRule(rule)
                            showReplaceRuleSheet = false
                            await loadChapter(at: currentIndex)
                            Toast.show("净化规则已应用到当前章")
                        }
                    }
                    .disabled(replaceDraftPattern.isEmpty)
                }
            }
        }
    }

    private var editContentSheet: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                TextEditor(text: $editContentDraft)
                    .font(.system(size: 16))
                    .padding(12)
            }
            .navigationTitle("编辑本章正文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showEditContentSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleaned = editContentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            try? await container.chapterCacheStore.saveTemporaryCache(
                                bookUrl: activeBook.bookUrl,
                                chapterIndex: currentIndex,
                                content: cleaned
                            )
                            chapterBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
                            repaginate()
                            showEditContentSheet = false
                            Toast.show("本章正文已更新")
                        }
                    }
                }
            }
        }
    }

    private var highlightSheet: some View {
        ReadingNavigationStack {
            Form {
                if let quote = selectedParagraph {
                    Section("摘录原文") {
                        Text(quote).font(.subheadline)
                        Button {
                            showHighlightSheet = false
                            quoteCardText = quote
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
                            let active = highlightDraftColor == c
                            Button {
                                highlightDraftColor = c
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

                    Picker("样式", selection: $highlightDraftStyle) {
                        ForEach(HighlightStyle.allCases, id: \.self) { st in
                            Text(st.displayName).tag(st)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("个人想法（可选）") {
                    TextEditor(text: $highlightDraftNote)
                        .frame(minHeight: 90)
                }
            }
            .navigationTitle("写想法与划线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showHighlightSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let quote = selectedParagraph, !quote.isEmpty else { return }
                        lastHighlightColorRaw = highlightDraftColor.rawValue
                        lastHighlightStyleRaw = highlightDraftStyle.rawValue
                        let hl = ReadingHighlight(
                            bookUrl: activeBook.bookUrl,
                            bookName: activeBook.name,
                            bookAuthor: activeBook.author,
                            chapterIndex: currentIndex,
                            chapterTitle: currentChapter?.title ?? "第 \(currentIndex + 1) 章",
                            startOffset: 0,
                            length: quote.count,
                            quote: quote,
                            note: highlightDraftNote,
                            tags: [],
                            color: highlightDraftColor,
                            style: highlightDraftStyle
                        )
                        Task {
                            try? await container.highlightStore.upsert(hl)
                            await reloadTOCHighlights()
                            showHighlightSheet = false
                            Toast.show("已保存到笔记与摘录")
                        }
                    }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.64)
    }

    // MARK: - 自动阅读与九宫格交互

    private func toggleAutoRead() {
        if isAutoReading {
            stopAutoRead()
            Toast.show("已停止自动阅读")
        } else {
            isAutoReading = true
            autoReadPaused = false
            autoReadTask?.cancel()
            autoReadTask = Task { @MainActor in
                while !Task.isCancelled && isAutoReading {
                    let waitNs = UInt64(max(1.0, autoReadInterval) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: waitNs)
                    guard !Task.isCancelled, isAutoReading else { break }
                    if !autoReadPaused && !showChrome && !showTOCDrawer && !showSettingsSheet {
                        turnPage(delta: 1)
                    }
                }
            }
            Toast.show("已开启自动阅读")
        }
    }

    private func stopAutoRead() {
        isAutoReading = false
        autoReadPaused = false
        autoReadTask?.cancel()
        autoReadTask = nil
    }

    // MARK: - 交互、翻页与章节加载

    private func handleTap(location: CGPoint, in size: CGSize) {
        if showChrome {
            withAnimation(.easeInOut(duration: 0.18)) { showChrome = false }
            return
        }
        let nx = location.x / max(1, size.width)
        let ny = location.y / max(1, size.height)
        let action = tapZoneConfig.action(at: CGPoint(x: nx, y: ny))
        switch action {
        case .prevPage:
            if pageMode.isPaginated { turnPage(delta: -1) }
            else { withAnimation(.easeInOut(duration: 0.18)) { showChrome = true } }
        case .nextPage:
            if pageMode.isPaginated { turnPage(delta: 1) }
            else { withAnimation(.easeInOut(duration: 0.18)) { showChrome = true } }
        case .toggleMenu:
            withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
        case .prevChapter:
            if currentIndex > 0 { Task { await goChapter(currentIndex - 1) } }
        case .nextChapter:
            if currentIndex + 1 < chapters.count { Task { await goChapter(currentIndex + 1) } }
        case .openTOC:
            tocActiveTab = .catalog
            withAnimation(.easeInOut(duration: 0.22)) { showTOCDrawer = true }
        case .openSearch:
            showSearchSheet = true
        case .toggleBookmark:
            Task { await toggleCurrentChapterBookmark() }
        case .toggleSpeech:
            if container.audioController.isPlaying {
                container.audioController.pause()
            } else {
                startSpeakingCurrentChapter(fromExcerpt: nil)
            }
        case .editContent:
            editContentDraft = chapterBody
            showEditContentSheet = true
        case .toggleReplaceRules:
            enableReplaceRules.toggle()
            Toast.show(enableReplaceRules ? "已开启正文净化" : "已暂停正文净化")
        case .none:
            break
        }
    }

    private func turnPage(delta: Int) {
        lastTurnDelta = delta >= 0 ? 1 : -1
        guard pageMode.isPaginated else {
            if delta > 0 { Task { await goChapter(currentIndex + 1) } }
            else if delta < 0 { Task { await goChapter(currentIndex - 1) } }
            return
        }
        let target = currentPageIndex + delta
        if pages.indices.contains(target) {
            if theme == .eink || pageMode == .none {
                currentPageIndex = target
            } else {
                withAnimation(.easeInOut(duration: 0.22)) {
                    currentPageIndex = target
                }
            }
        } else if delta > 0, currentIndex + 1 < chapters.count {
            Task { await goChapter(currentIndex + 1) }
        } else if delta < 0, currentIndex > 0 {
            Task { await goChapter(currentIndex - 1, landOnLastPage: true) }
        }
    }

    private func jumpToChapterStart() {
        if pageMode.isPaginated {
            lastTurnDelta = -1
            withAnimation(.easeInOut(duration: 0.2)) {
                currentPageIndex = 0
            }
        } else {
            scrollToTopToken = UUID()
        }
    }

    private func updateViewport(_ newSize: CGSize) {
        guard abs(newSize.width - viewportSize.width) > 1 || abs(newSize.height - viewportSize.height) > 1 else { return }
        viewportSize = newSize
        prefetchedPages.removeAll()
        repaginate()
    }

    private func effectiveContentSize() -> CGSize {
        let baseSize: CGSize
        if viewportSize.width > 40 && viewportSize.height > 40 {
            baseSize = viewportSize
        } else {
            let screen = UIScreen.main.bounds.size
            let insets = Self.windowSafeAreaInsets
            let headerH: CGFloat = showHeader ? 28 : 0
            let footerH: CGFloat = showFooter ? 30 : 0
            baseSize = CGSize(
                width: max(200, screen.width),
                height: max(260, screen.height - insets.top - insets.bottom - headerH - footerH)
            )
        }
        return CGSize(
            width: max(60, baseSize.width - marginLeft - marginRight),
            height: max(80, baseSize.height - marginTop - marginBottom - 4)
        )
    }

    private func paginateText(title: String, body: String) -> [PureReadPageSlice] {
        let contentSize = effectiveContentSize()
        let convertedBody = zhConvertMode.convert(body)
        let convertedTitle = zhConvertMode.convert(title)
        let formattedBody = convertedBody
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { line -> String in
                guard paragraphIndent else { return line }
                return line.hasPrefix("\u{3000}") ? line : "\u{3000}\u{3000}\(line)"
            }
            .joined(separator: "\n")
        return PureReadPaginator.paginate(
            title: convertedTitle,
            body: formattedBody.isEmpty ? convertedBody : formattedBody,
            spec: typographySpec,
            contentSize: contentSize
        )
    }

    private func repaginate(landOnLastPage: Bool = false) {
        pages = paginateText(title: currentChapter?.title ?? "", body: chapterBody)
        if landOnLastPage {
            currentPageIndex = max(0, pages.count - 1)
        } else {
            currentPageIndex = min(currentPageIndex, max(0, pages.count - 1))
        }
    }

    private func applyBrightnessIfNeeded() {
        if useSystemBrightness {
            if let original = savedSystemBrightness {
                UIScreen.main.brightness = original
            }
        } else {
            UIScreen.main.brightness = CGFloat(manualBrightness)
        }
    }

    private func syncVolumeKeyState() {
        volumeKeyController.update(
            enabled: volumeKeyEnabled,
            suspended: isAnyReaderOverlayPresented,
            invertDirection: volumeKeyInvert
        )
    }

    private func bootstrap() async {
        isLoading = true
        do {
            var stored = try await container.libraryStore.loadChapters(bookUrl: activeBook.bookUrl)
            if stored.isEmpty && !activeBook.isLocal,
               let source = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }) {
                stored = try await container.sourceService.fetchChapters(book: activeBook, source: source)
                try await container.libraryStore.replaceChapters(stored, forBookUrl: activeBook.bookUrl)
            }
            chapters = stored
            currentIndex = min(max(0, activeBook.currentChapterIndex), max(0, stored.count - 1))
            await refreshOfflineAndReadState()
            await reloadTOCHighlights()
            await loadChapter(at: currentIndex)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func goChapter(_ index: Int, landOnLastPage: Bool = false) async {
        guard chapters.indices.contains(index) else { return }
        await loadChapter(at: index, landOnLastPage: landOnLastPage)
    }

    private func fetchOrReadRawChapter(at index: Int) async throws -> String {
        guard chapters.indices.contains(index) else { return "" }
        let chapter = chapters[index]
        if let cached = await container.chapterCacheStore.readChapter(bookUrl: activeBook.bookUrl, chapterIndex: index) {
            return cached
        } else if activeBook.isLocal {
            return await container.localBookStore.loadChapterContent(bookUrl: activeBook.bookUrl, chapterIndex: index) ?? ""
        } else if let source = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }) {
            let nextUrl = chapters.indices.contains(index + 1) ? chapters[index + 1].url : nil
            let fetched = try await container.sourceService.fetchChapterContent(
                chapter: chapter,
                book: activeBook,
                source: source,
                nextChapterUrl: nextUrl
            )
            try? await container.chapterCacheStore.saveTemporaryCache(bookUrl: activeBook.bookUrl, chapterIndex: index, content: fetched)
            return fetched
        } else {
            throw NSError(domain: "PureReadSource", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该书对应的书源"])
        }
    }

    private func loadChapter(at index: Int, landOnLastPage: Bool = false) async {
        guard chapters.indices.contains(index) else { return }
        errorMessage = nil
        let chapter = chapters[index]

        // 1. 内存预读极速命中：零转圈、零跳变直接切换正文与预分页表
        if let memoBody = prefetchedBodies[index] {
            currentIndex = index
            chapterBody = memoBody
            if let memoPages = prefetchedPages[index], !memoPages.isEmpty {
                pages = memoPages
                currentPageIndex = landOnLastPage ? max(0, memoPages.count - 1) : 0
            } else {
                currentPageIndex = 0
                repaginate(landOnLastPage: landOnLastPage)
            }
            isLoading = false
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
            return
        }

        // 2. 磁盘缓存或本地书快速读取（先查盘不闪转圈，仅真正需要联网时才展示加载态）
        if let diskCached = await container.chapterCacheStore.readChapter(bookUrl: activeBook.bookUrl, chapterIndex: index) {
            let cleaned = applyReplaceRules(diskCached)
            let finalBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
            prefetchedBodies[index] = finalBody
            currentIndex = index
            chapterBody = finalBody
            currentPageIndex = 0
            repaginate(landOnLastPage: landOnLastPage)
            prefetchedPages[index] = pages
            isLoading = false
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
            return
        } else if activeBook.isLocal {
            let raw = await container.localBookStore.loadChapterContent(bookUrl: activeBook.bookUrl, chapterIndex: index) ?? ""
            let cleaned = applyReplaceRules(raw)
            let finalBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
            prefetchedBodies[index] = finalBody
            currentIndex = index
            chapterBody = finalBody
            currentPageIndex = 0
            repaginate(landOnLastPage: landOnLastPage)
            prefetchedPages[index] = pages
            isLoading = false
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
            return
        }

        // 3. 远端网络拉取
        isLoading = true
        currentIndex = index
        defer { isLoading = false }

        do {
            let rawText = try await fetchOrReadRawChapter(at: index)
            let cleaned = applyReplaceRules(rawText)
            let finalBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
            prefetchedBodies[index] = finalBody
            chapterBody = finalBody
            currentPageIndex = 0
            repaginate(landOnLastPage: landOnLastPage)
            prefetchedPages[index] = pages
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 异步持久化阅读进度并仅原地更新内存书架条目（不再阻塞全库 reloadAll，彻底消除切章顿挫）。
    private func persistChapterProgressInBackground(index: Int, title: String) {
        let bookUrl = activeBook.bookUrl
        if let shelfIdx = container.books.firstIndex(where: { $0.bookUrl == bookUrl }) {
            container.books[shelfIdx].currentChapterIndex = index
            container.books[shelfIdx].currentChapterTitle = title
            container.books[shelfIdx].lastReadAt = Date()
        }
        readIndices.insert(index)
        Task {
            await container.chapterCacheStore.markChapterRead(bookUrl: bookUrl, chapterIndex: index)
            try? await container.libraryStore.updateReadingProgress(
                bookUrl: bookUrl,
                chapterIndex: index,
                chapterPosition: 0,
                chapterTitle: title
            )
            await refreshOfflineAndReadState()
        }
    }

    /// 三层无感预读：当前章展示后静默预读前 1 章 + 后 3 章正文并预计算紧邻上下章分页表。
    private func scheduleAdjacentPrefetch(around anchorIndex: Int) {
        prefetchTask?.cancel()
        let windowOffsets = [1, -1, 2, 3]
        let targets: [Int] = windowOffsets.compactMap { offset in
            let idx = anchorIndex + offset
            guard chapters.indices.contains(idx), !chapters[idx].isVolume else { return nil }
            return idx
        }
        prefetchTask = Task {
            // 回收距离过远的内存缓存（保留窗口前后 6 章）
            let keepRange = max(0, anchorIndex - 6)...min(max(0, chapters.count - 1), anchorIndex + 6)
            for key in Array(prefetchedBodies.keys) where !keepRange.contains(key) {
                prefetchedBodies.removeValue(forKey: key)
                prefetchedPages.removeValue(forKey: key)
            }

            for targetIdx in targets {
                if Task.isCancelled { return }
                let bodyText: String
                if let existing = prefetchedBodies[targetIdx] {
                    bodyText = existing
                } else if let raw = try? await fetchOrReadRawChapter(at: targetIdx) {
                    if Task.isCancelled { return }
                    let cleaned = applyReplaceRules(raw)
                    bodyText = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
                    prefetchedBodies[targetIdx] = bodyText
                } else {
                    continue
                }
                // 紧邻上下章预计算分页表，实现翻页跨章瞬间无等待
                if abs(targetIdx - anchorIndex) <= 1 && prefetchedPages[targetIdx] == nil {
                    let chTitle = chapters[targetIdx].title
                    prefetchedPages[targetIdx] = paginateText(title: chTitle, body: bodyText)
                }
            }
        }
    }

    private func refreshOfflineAndReadState() async {
        readIndices = await container.chapterCacheStore.readIndices(bookUrl: activeBook.bookUrl)
        downloadedIndices = await container.chapterCacheStore.downloadedIndices(bookUrl: activeBook.bookUrl)
    }

    private func applyReplaceRules(_ text: String) -> String {
        guard enableReplaceRules else { return text }
        var result = text
        for rule in container.replaceRules where rule.isEnabled && rule.scopeContent {
            guard rule.matchesScope(bookName: activeBook.name, sourceUrl: activeBook.origin) else { continue }
            result = rule.apply(to: result)
        }
        return result
    }

    private func runFTSSearch() async {
        let q = ftsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { ftsHits = []; return }
        if let urls = try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: activeBook.bookUrl,
            query: q,
            limit: 40,
            maxChapterIndex: currentIndex,
            orderByRelevance: true
        ) {
            let urlSet = Set(urls)
            ftsHits = chapters.filter { urlSet.contains($0.url) }
        }
    }
}
