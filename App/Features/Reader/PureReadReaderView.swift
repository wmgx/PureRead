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

    @State private var chapters: [PureReadChapter] = []
    @State private var currentIndex: Int = 0
    @State private var chapterBody: String = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    // 分页与 3D 翻页状态
    @State private var pages: [PureReadPageSlice] = []
    @State private var currentPageIndex: Int = 0
    @State private var viewportSize: CGSize = .zero
    @State private var curlDragFraction: CGFloat = 0
    @State private var curlForward: Bool = true
    @State private var curlAnchorY: CGFloat? = nil
    @State private var isDraggingCurl = false
    @State private var scrollToTopToken = UUID()

    // 菜单与弹窗
    @State private var showChrome = false
    @State private var showTOCDrawer = false
    @State private var showSettingsSheet = false
    @State private var showSearchSheet = false
    @State private var showDownloadSheet = false
    @State private var showTapZoneEditor = false
    @State private var showKnowledgeHub = false
    @State private var showAudioSheet = false
    @State private var showAICompanion = false
    @State private var aiExcerptDraft: String? = nil
    @State private var showQuickExplain = false
    @State private var quickExplainText = ""
    @State private var activeSelectedText: String? = nil
    @State private var clearSelectionToken = UUID()
    @State private var isDraggingPage = false
    @State private var lastDragEndedAt: Date = .distantPast
    @State private var sessionStartedAt: Date = Date()
    @State private var settingsTab: ReaderSettingsTab = .text
    @State private var showMoreSettings: Bool = false

    // 目录搜索、排序、独立阅读/离线状态筛选与抽屉跟手位移
    @State private var tocActiveTab: TOCDrawerTab = .catalog
    @State private var tocHighlights: [ReadingHighlight] = []
    @State private var tocSearch = ""
    @State private var tocReversed = false
    @State private var tocReadFilter: TOCReadFilter = .all
    @State private var tocOfflineFilter: TOCOfflineFilter = .all
    @State private var tocDragOffset: CGFloat = 0
    @State private var scrubCurrentChapterMode = false
    @State private var readIndices: Set<Int> = []
    @State private var downloadedIndices: Set<Int> = []

    // 章节内搜索
    @State private var ftsQuery = ""
    @State private var ftsHits: [PureReadChapter] = []

    // 长按段落动作（复制 / 添加净化规则 / 划线笔记）
    @State private var selectedParagraph: String? = nil
    @State private var showReplaceRuleSheet = false
    @State private var replaceDraftName = ""
    @State private var replaceDraftPattern = ""
    @State private var replaceDraftReplacement = ""
    @State private var showHighlightSheet = false
    @State private var highlightDraftNote = ""
    @State private var highlightDraftColor: HighlightColor = .amber

    // 排版、外观、翻页持久化设置
    @AppStorage("pureread.fontSize") private var fontSize: Double = 19
    @AppStorage("pureread.lineSpacing") private var lineSpacing: Double = 10
    @AppStorage("pureread.paragraphSpacing") private var paragraphSpacing: Double = 12
    @AppStorage("pureread.horizontalPadding") private var horizontalPadding: Double = 22
    @AppStorage("pureread.showHeader") private var showHeader: Bool = true
    @AppStorage("pureread.showFooter") private var showFooter: Bool = true
    @AppStorage("pureread.theme") private var themeRaw: String = PureReadTheme.system.rawValue
    @AppStorage("pureread.paperTexture") private var paperTextureRaw: String = PureReadPaperTexture.none.rawValue
    @AppStorage("pureread.pageMode") private var pageModeRaw: String = PureReadPageMode.cover.rawValue
    @AppStorage("pureread.returnToChapterStart") private var returnToChapterStart: Bool = false
    @AppStorage("pureread.useSystemBrightness") private var useSystemBrightness: Bool = true
    @AppStorage("pureread.manualBrightness") private var manualBrightness: Double = 0.6
    @AppStorage(ReaderVolumeKeyController.enabledStorageKey) private var volumeKeyEnabled: Bool = false
    @AppStorage(ReaderVolumeKeyController.invertStorageKey) private var volumeKeyInvert: Bool = false

    @State private var savedSystemBrightness: CGFloat? = nil
    @State private var tapZoneConfig = PureReadTapZoneConfig()
    @StateObject private var speechHelper = PureReadSpeechHelper()
    @StateObject private var volumeKeyController = ReaderVolumeKeyController()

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

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()
            if paperTexture != .none && theme != .slate && theme != .oled {
                paperTexture.tintColor
                    .opacity(paperTexture.overlayOpacity)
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

            if let picked = activeSelectedText, !picked.isEmpty, !showChrome, !showTOCDrawer {
                VStack {
                    Spacer()
                    PureReadSelectionActionBar(
                        selectedText: picked,
                        onCopy: {
                            UIPasteboard.general.string = picked
                            clearSelection()
                            Toast.show("已复制选中内容")
                        },
                        onHighlight: {
                            selectedParagraph = picked
                            highlightDraftNote = ""
                            highlightDraftColor = .amber
                            clearSelection()
                            showHighlightSheet = true
                        },
                        onReplaceRule: {
                            selectedParagraph = picked
                            replaceDraftName = "净化：\(picked.prefix(12))"
                            replaceDraftPattern = NSRegularExpression.escapedPattern(for: picked)
                            replaceDraftReplacement = ""
                            clearSelection()
                            showReplaceRuleSheet = true
                        },
                        onAIExplain: {
                            quickExplainText = picked
                            clearSelection()
                            showQuickExplain = true
                        },
                        onCancel: {
                            clearSelection()
                        }
                    )
                    .padding(.bottom, showFooter ? 36 : 16)
                }
                .animation(.easeOut(duration: 0.16), value: activeSelectedText != nil)
            }

            if showChrome {
                chromeOverlay
            }

            if showTOCDrawer {
                tocDrawerOverlay
            }

            if showTapZoneEditor {
                PureReadTapZoneOverlayView(config: $tapZoneConfig) {
                    showTapZoneEditor = false
                    Toast.show("点击区域设置已保存")
                }
            }
        }
        .statusBar(hidden: !showChrome && !showTOCDrawer)
        .task {
            sessionStartedAt = Date()
            savedSystemBrightness = UIScreen.main.brightness
            applyBrightnessIfNeeded()
            volumeKeyController.onTurnPage = { delta in
                turnPage(delta: delta)
            }
            syncVolumeKeyState()
            await bootstrap()
        }
        .onChange(of: volumeKeyEnabled) { _ in syncVolumeKeyState() }
        .onChange(of: volumeKeyInvert) { _ in syncVolumeKeyState() }
        .onChange(of: showChrome) { _ in syncVolumeKeyState() }
        .onChange(of: showTOCDrawer) { _ in syncVolumeKeyState() }
        .onChange(of: showSettingsSheet) { _ in syncVolumeKeyState() }
        .onChange(of: useSystemBrightness) { _ in applyBrightnessIfNeeded() }
        .onChange(of: manualBrightness) { _ in applyBrightnessIfNeeded() }
        .onChange(of: fontSize) { _ in repaginate() }
        .onChange(of: lineSpacing) { _ in repaginate() }
        .onChange(of: paragraphSpacing) { _ in repaginate() }
        .onChange(of: horizontalPadding) { _ in repaginate() }
        .onDisappear {
            let elapsed = Int(Date().timeIntervalSince(sessionStartedAt))
            if elapsed >= 5 {
                let session = PureReadReadingSession(
                    bookUrl: book.bookUrl,
                    bookTitle: book.name,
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
        .sheet(isPresented: $showSettingsSheet) {
            settingsSheet
        }
        .sheet(isPresented: $showSearchSheet) {
            searchSheet
        }
        .sheet(isPresented: $showDownloadSheet) {
            downloadSheet
        }
        .sheet(isPresented: $showReplaceRuleSheet) {
            replaceRuleSheet
        }
        .sheet(isPresented: $showHighlightSheet) {
            highlightSheet
        }
        .onChange(of: currentIndex) { _ in clearSelection() }
        .onChange(of: currentPageIndex) { _ in clearSelection() }
        .sheet(isPresented: $showQuickExplain) {
            PureReadQuickExplainSheet(
                book: book,
                chapterTitle: currentChapter?.title ?? book.name,
                chapterIndex: currentIndex,
                chapterBody: chapterBody,
                selectedText: quickExplainText
            )
            .environmentObject(container)
        }
        .sheet(isPresented: $showAICompanion) {
            PureReadAICompanionSheet(
                book: book,
                chapters: chapters,
                chapterTitle: currentChapter?.title ?? book.name,
                chapterIndex: currentIndex,
                chapterBody: chapterBody,
                initialExcerpt: aiExcerptDraft,
                onJumpToChapter: { idx in
                    showAICompanion = false
                    Task { await goChapter(idx) }
                }
            )
            .environmentObject(container)
        }
        .fullScreenCover(isPresented: $showAudioSheet) {
            PureReadImmersiveAudioSheet(
                audio: container.audioController,
                book: book,
                chapterTitle: currentChapter?.title ?? book.name,
                chapterBody: chapterBody,
                onRequestNextChapter: {
                    let nextIdx = currentIndex + 1
                    guard chapters.indices.contains(nextIdx) else { return nil }
                    await loadChapter(at: nextIdx)
                    guard errorMessage == nil else { return nil }
                    let title = chapters.indices.contains(nextIdx) ? chapters[nextIdx].title : book.name
                    return (title: title, body: chapterBody)
                },
                onOpenTOC: {
                    showAudioSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showTOCDrawer = true
                        }
                    }
                }
            )
            .environmentObject(container)
        }
        .onChange(of: showTOCDrawer) { opened in
            if opened {
                Task { await reloadTOCHighlights() }
            }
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        if let title = currentChapter?.title {
                            Text(title)
                                .font(.system(size: fontSize + 4, weight: .bold))
                                .foregroundStyle(theme.textColor)
                                .padding(.bottom, 6)
                        }
                        ForEach(Array(currentParagraphs.enumerated()), id: \.offset) { _, paragraph in
                            paragraphView(paragraph)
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
                .contentShape(Rectangle())
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard Date().timeIntervalSince(lastDragEndedAt) > 0.22 else { return }
                        withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() }
                    }
                )
                .simultaneousGesture(isAbnormalShortChapter ? abnormalChapterSwipeGesture : nil)
            }
        } else {
            // 分页模式（覆盖 / 平滑 / 仿真 3D）：原生跟手选词 + 防误触滑动/点击分离 + 异常短章直滑
            ZStack(alignment: .top) {
                if pageMode == .curl3D && isDraggingCurl && pages.indices.contains(currentPageIndex) {
                    let targetIndex = curlForward ? min(pages.count - 1, currentPageIndex + 1) : max(0, currentPageIndex - 1)
                    PureReadMetalCurlCanvasView(
                        frontText: pages[currentPageIndex].text,
                        backText: pages[targetIndex].text,
                        fraction: curlDragFraction,
                        anchorY: curlAnchorY,
                        forward: curlForward,
                        fontSize: fontSize,
                        lineSpacing: lineSpacing,
                        backgroundColor: theme.uiBackgroundColor,
                        textColor: theme.uiTextColor,
                        horizontalPadding: horizontalPadding
                    )
                } else if pages.indices.contains(currentPageIndex) {
                    let slice = pages[currentPageIndex]
                    VStack(alignment: .leading, spacing: 10) {
                        if isAbnormalShortChapter {
                            abnormalShortBanner
                        }
                        PureReadSelectableTextCanvas(
                            text: slice.text,
                            chapterTitle: currentPageIndex == 0 ? currentChapter?.title : nil,
                            fontSize: fontSize,
                            lineSpacing: lineSpacing,
                            paragraphSpacing: paragraphSpacing,
                            textColor: theme.uiTextColor,
                            selectedText: $activeSelectedText,
                            clearSelectionToken: clearSelectionToken,
                            onTap: { localPoint in
                                guard activeSelectedText == nil,
                                      !isDraggingPage,
                                      Date().timeIntervalSince(lastDragEndedAt) > 0.22 else {
                                    return
                                }
                                let mapped = CGPoint(
                                    x: localPoint.x + horizontalPadding,
                                    y: localPoint.y + 10
                                )
                                handleTap(location: mapped, in: size)
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id("\(currentIndex)-\(currentPageIndex)")
                    .transition(pageTransition)
                }
            }
            .contentShape(Rectangle())
            // 有活跃选区时禁用翻页拖动手势，确保拖动选区手柄 100% 跟手不冲突
            .simultaneousGesture(activeSelectedText == nil ? paginatedSwipeGesture(size: size) : nil)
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
                let dx = value.translation.width
                let dy = value.translation.height
                // 严格水平轴锁定：排除纵向抖动，避免误触发
                guard abs(dx) > abs(dy) * 1.35 else { return }
                isDraggingPage = true
                if pageMode == .curl3D {
                    isDraggingCurl = true
                    curlForward = dx < 0
                    curlAnchorY = value.location.y
                    let ratio = abs(dx) / max(1, size.width)
                    curlDragFraction = min(1, max(0, ratio))
                }
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let predictedDx = value.predictedEndTranslation.width
                isDraggingPage = false
                // 无论滑动是否达到翻页阈值，都写入冷却时间戳，彻底阻断“滑动被误判为点击”
                lastDragEndedAt = Date()
                if pageMode == .curl3D {
                    isDraggingCurl = false
                    curlDragFraction = 0
                }
                guard abs(dx) > abs(dy) * 1.35 else { return }
                let shouldFlip = abs(dx) > 42 || abs(predictedDx) > 95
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

    private var abnormalChapterSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                lastDragEndedAt = Date()
                guard abs(dx) > abs(dy) * 1.35 else { return }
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
        clearSelectionToken = UUID()
    }

    private var pageTransition: AnyTransition {
        switch pageMode {
        case .cover:
            return .move(edge: .trailing)
        case .slide:
            return .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
        case .curl3D, .scroll:
            return .opacity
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

    // MARK: - 顶部 / 底部菜单栏

    private var chromeOverlay: some View {
        let totalCh = max(1, chapters.count)
        let wholePct = Int((Double(currentIndex + 1) / Double(totalCh) * 100).rounded())
        let isDarkReading = (theme == .slate || theme == .oled || (theme == .system && colorScheme == .dark))

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.title3.weight(.semibold))
                        .frame(width: 32, height: 34)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.name)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(currentChapter?.title ?? "")
                            .lineLimit(1)
                        Text("· 全书 \(wholePct)%")
                            .fixedSize()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button {
                    themeRaw = isDarkReading ? PureReadTheme.paper.rawValue : PureReadTheme.slate.rawValue
                } label: {
                    Image(systemName: isDarkReading ? "sun.max" : "moon")
                        .frame(width: 32, height: 34)
                }
                Button {
                    aiExcerptDraft = nil
                    showAICompanion = true
                } label: {
                    Image(systemName: "sparkles")
                        .frame(width: 32, height: 34)
                }
                .accessibilityIdentifier("reader.aiButton")
                Button { showSearchSheet = true } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 32, height: 34)
                }
                Menu {
                    Button { showKnowledgeHub = true } label: {
                        Label("笔记与摘录", systemImage: "highlighter")
                    }
                    Button { showDownloadSheet = true } label: {
                        Label("离线下载管理", systemImage: "arrow.down.circle")
                    }
                    Button {
                        Task { await loadChapter(at: currentIndex) }
                    } label: {
                        Label("重新加载本章", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 32, height: 34)
                }
            }
            .foregroundStyle(ReadingTheme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .overlay(alignment: .bottom) {
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
            }

            Spacer()

            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    Text("第 \(currentIndex + 1) / \(totalCh) 章")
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
                        )
                        .tint(ReadingTheme.accent)
                    } else if chapters.count > 1 {
                        Slider(
                            value: Binding(
                                get: { Double(currentIndex) },
                                set: { currentIndex = Int($0.rounded()) }
                            ),
                            in: 0...Double(chapters.count - 1),
                            step: 1
                        ) { editing in
                            if !editing {
                                Task { await loadChapter(at: currentIndex) }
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

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 0) {
                    toolbarButton(title: "目录", icon: "list.bullet") {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showChrome = false
                            showTOCDrawer = true
                        }
                    }
                    toolbarButton(title: container.audioController.isPlaying ? "听书中" : "朗读", icon: container.audioController.isPlaying ? "waveform" : "headphones") {
                        showAudioSheet = true
                    }
                    .accessibilityIdentifier("reader.audioButton")
                    toolbarButton(title: "下载", icon: "arrow.down.circle") {
                        showDownloadSheet = true
                    }
                    toolbarButton(title: "设置", icon: "textformat.size") {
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
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) { showTOCDrawer = false }
                                    Task { await loadChapter(at: chapter.index) }
                                } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(chapter.title)
                                                .font(chapter.isVolume ? .caption.weight(.bold) : (isCurrent ? .subheadline.weight(.semibold) : .subheadline))
                                                .foregroundStyle(isCurrent ? ReadingTheme.accent : (isRead ? ReadingTheme.secondaryInk : ReadingTheme.ink))
                                                .lineLimit(1)
                                            Text(readBadgeLabel(for: chapter.index))
                                                .font(.caption2)
                                                .foregroundStyle(isCurrent ? ReadingTheme.accent : ReadingTheme.tertiaryInk)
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
                                .listRowBackground(isCurrent ? ReadingTheme.flatCard : Color.clear)
                                .id(chapter.index)
                            }
                            .listStyle(.plain)
                            .onAppear {
                                proxy.scrollTo(currentIndex, anchor: .center)
                            }
                        } else if tocActiveTab == .bookmarks {
                            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                            let bookmarked = tocHighlights.filter { $0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                            if bookmarked.isEmpty {
                                VStack(spacing: 10) {
                                    Spacer()
                                    Image(systemName: "bookmark")
                                        .font(.title2)
                                        .foregroundStyle(ReadingTheme.tertiaryInk)
                                    Text("暂无书签")
                                        .font(.subheadline)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                    Text("在正文中选中文字并点击「划线」即可快速收藏位置")
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.tertiaryInk)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 24)
                                    Spacer()
                                }
                            } else {
                                List(bookmarked) { item in
                                    Button {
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
                                        }
                                        .padding(.vertical, 3)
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
                .gesture(
                    DragGesture(minimumDistance: 14)
                        .onChanged { value in
                            if value.translation.width < 0 {
                                tocDragOffset = value.translation.width
                            }
                        }
                        .onEnded { value in
                            if value.translation.width < -65 || value.predictedEndTranslation.width < -140 {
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
        tocHighlights = all.filter { $0.bookUrl == book.bookUrl }
    }

    private func readBadgeLabel(for index: Int) -> String {
        if index == currentIndex { return "正在阅读" }
        if readIndices.contains(index) { return "已读" }
        return "未读"
    }

    private var filteredTOCChapters: [PureReadChapter] {
        var list = tocReversed ? Array(chapters.reversed()) : chapters
        let q = tocSearch.trimmingCharacters(in: .whitespacesAndNewlines)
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
        .readingScrollableHalfSheet(fraction: showMoreSettings ? 0.66 : 0.56)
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

                    // 2. 字号快捷调节
                    HStack(spacing: 10) {
                        Text("字号")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(width: 40, alignment: .leading)

                        Button {
                            fontSize = max(13, fontSize - 1)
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
                            .frame(width: 34)

                        Button {
                            fontSize = min(32, fontSize + 1)
                        } label: {
                            Text("A+")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(ReadingTheme.canvas, in: Capsule())
                        }
                        .buttonStyle(.plain)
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

                    // 5. 更多设置入口
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showMoreSettings = true
                        }
                    } label: {
                        HStack {
                            Text("更多设置")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                            Spacer()
                            Text("排版 · 页眉页脚 · 亮度 · 点击区域")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reader.moreSettingsButton")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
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
                    lineSpacing = 10
                    paragraphSpacing = 12
                    horizontalPadding = 22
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
                    switch settingsTab {
                    case .text:
                        VStack(spacing: 14) {
                            HStack(spacing: 10) {
                                Text("字号")
                                    .font(.subheadline)
                                    .frame(width: 56, alignment: .leading)
                                Button { fontSize = max(13, fontSize - 1) } label: {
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
                                Button { fontSize = min(32, fontSize + 1) } label: {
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
                                Slider(value: $lineSpacing, in: 4...24, step: 1).tint(ReadingTheme.accent)
                                Text("\(Int(lineSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                            }
                            Divider()
                            HStack {
                                Text("段间距").font(.subheadline).frame(width: 56, alignment: .leading)
                                Slider(value: $paragraphSpacing, in: 4...28, step: 2).tint(ReadingTheme.accent)
                                Text("\(Int(paragraphSpacing))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                            }
                        }
                        .padding(14)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    case .layout:
                        VStack(spacing: 14) {
                            HStack {
                                Text("左右边距").font(.subheadline).frame(width: 68, alignment: .leading)
                                Slider(value: $horizontalPadding, in: 10...44, step: 2).tint(ReadingTheme.accent)
                                Text("\(Int(horizontalPadding))").font(.caption.monospacedDigit()).foregroundStyle(ReadingTheme.secondaryInk).frame(width: 28, alignment: .trailing)
                            }
                            Divider()
                            Toggle("显示页眉（章节名）", isOn: $showHeader)
                                .font(.subheadline)
                                .tint(ReadingTheme.toggleTint)
                            Divider()
                            Toggle("显示页脚（页码与时钟电量）", isOn: $showFooter)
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
    }

    private var replaceRuleSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("净化规则（已按字面预填选中文字）") {
                    TextField("规则名称", text: $replaceDraftName)
                    TextField("匹配正则", text: $replaceDraftPattern)
                        .font(.system(.caption, design: .monospaced))
                    TextField("替换为（留空即删除）", text: $replaceDraftReplacement)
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
                            replacement: replaceDraftReplacement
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

    private var highlightSheet: some View {
        ReadingNavigationStack {
            Form {
                if let quote = selectedParagraph {
                    Section("摘录原文") {
                        Text(quote).font(.subheadline)
                    }
                }
                Section("高亮颜色") {
                    Picker("颜色", selection: $highlightDraftColor) {
                        ForEach(HighlightColor.allCases, id: \.self) { c in
                            Text(c.displayName).tag(c)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("个人批注（可选）") {
                    TextEditor(text: $highlightDraftNote)
                        .frame(minHeight: 90)
                }
            }
            .navigationTitle("添加划线与批注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showHighlightSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let quote = selectedParagraph, !quote.isEmpty else { return }
                        let hl = ReadingHighlight(
                            bookUrl: book.bookUrl,
                            bookName: book.name,
                            bookAuthor: book.author,
                            chapterIndex: currentIndex,
                            chapterTitle: currentChapter?.title ?? "第 \(currentIndex + 1) 章",
                            startOffset: 0,
                            length: quote.count,
                            quote: quote,
                            note: highlightDraftNote,
                            tags: [],
                            color: highlightDraftColor,
                            style: .marker
                        )
                        Task {
                            try? await container.highlightStore.upsert(hl)
                            showHighlightSheet = false
                            Toast.show("已保存到知识库")
                        }
                    }
                }
            }
        }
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
        case .none:
            break
        }
    }

    private func turnPage(delta: Int) {
        guard pageMode.isPaginated else {
            if delta > 0 { Task { await goChapter(currentIndex + 1) } }
            else if delta < 0 { Task { await goChapter(currentIndex - 1) } }
            return
        }
        let target = currentPageIndex + delta
        if pages.indices.contains(target) {
            withAnimation(.easeInOut(duration: 0.22)) {
                currentPageIndex = target
            }
        } else if delta > 0, currentIndex + 1 < chapters.count {
            Task { await goChapter(currentIndex + 1) }
        } else if delta < 0, currentIndex > 0 {
            Task { await goChapter(currentIndex - 1, landOnLastPage: true) }
        }
    }

    private func jumpToChapterStart() {
        if pageMode.isPaginated {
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
        repaginate()
    }

    private func repaginate(landOnLastPage: Bool = false) {
        guard viewportSize.width > 40, viewportSize.height > 40 else { return }
        let contentSize = CGSize(
            width: max(60, viewportSize.width - horizontalPadding * 2),
            height: max(80, viewportSize.height - 24)
        )
        let indentedBody = chapterBody
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("\u{3000}") ? $0 : "\u{3000}\u{3000}\($0)" }
            .joined(separator: "\n")
        pages = PureReadPaginator.paginate(
            title: currentChapter?.title ?? "",
            body: indentedBody.isEmpty ? chapterBody : indentedBody,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing,
            contentSize: contentSize
        )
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
        let suspended = showChrome || showTOCDrawer || showSettingsSheet || showDownloadSheet || showSearchSheet
        volumeKeyController.update(
            enabled: volumeKeyEnabled,
            suspended: suspended,
            invertDirection: volumeKeyInvert
        )
    }

    private func bootstrap() async {
        isLoading = true
        defer { isLoading = false }
        do {
            var stored = try await container.libraryStore.loadChapters(bookUrl: book.bookUrl)
            if stored.isEmpty && !book.isLocal,
               let source = container.sources.first(where: { $0.bookSourceUrl == book.origin }) {
                stored = try await container.sourceService.fetchChapters(book: book, source: source)
                try await container.libraryStore.replaceChapters(stored, forBookUrl: book.bookUrl)
            }
            chapters = stored
            currentIndex = min(max(0, book.currentChapterIndex), max(0, stored.count - 1))
            await refreshOfflineAndReadState()
            await loadChapter(at: currentIndex)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func goChapter(_ index: Int, landOnLastPage: Bool = false) async {
        guard chapters.indices.contains(index) else { return }
        await loadChapter(at: index, landOnLastPage: landOnLastPage)
    }

    private func loadChapter(at index: Int, landOnLastPage: Bool = false) async {
        guard chapters.indices.contains(index) else { return }
        isLoading = true
        errorMessage = nil
        currentIndex = index
        let chapter = chapters[index]
        defer { isLoading = false }

        do {
            let rawText: String
            // 1. 优先读取永久离线下载或临时阅读缓存
            if let cached = await container.chapterCacheStore.readChapter(bookUrl: book.bookUrl, chapterIndex: index) {
                rawText = cached
            } else if book.isLocal {
                rawText = await container.localBookStore.loadChapterContent(bookUrl: book.bookUrl, chapterIndex: index) ?? ""
            } else if let source = container.sources.first(where: { $0.bookSourceUrl == book.origin }) {
                let fetched = try await container.sourceService.fetchChapterContent(chapter: chapter, book: book, source: source)
                try? await container.chapterCacheStore.saveTemporaryCache(bookUrl: book.bookUrl, chapterIndex: index, content: fetched)
                rawText = fetched
            } else {
                throw NSError(domain: "PureReadSource", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该书对应的书源"])
            }

            let cleaned = applyReplaceRules(rawText)
            chapterBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
            currentPageIndex = 0
            repaginate(landOnLastPage: landOnLastPage)

            // 记录已读章节（只累计实际阅读的章节，不把跳过章节视为已读）
            await container.chapterCacheStore.markChapterRead(bookUrl: book.bookUrl, chapterIndex: index)
            await refreshOfflineAndReadState()

            try? await container.libraryStore.updateReadingProgress(
                bookUrl: book.bookUrl,
                chapterIndex: index,
                chapterPosition: 0,
                chapterTitle: chapter.title
            )
            await container.reloadAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshOfflineAndReadState() async {
        readIndices = await container.chapterCacheStore.readIndices(bookUrl: book.bookUrl)
        downloadedIndices = await container.chapterCacheStore.downloadedIndices(bookUrl: book.bookUrl)
    }

    private func applyReplaceRules(_ text: String) -> String {
        var result = text
        for rule in container.replaceRules where rule.isEnabled {
            if let regex = try? NSRegularExpression(pattern: rule.pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: rule.replacement)
            }
        }
        return result
    }

    private func runFTSSearch() async {
        let q = ftsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { ftsHits = []; return }
        if let urls = try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: book.bookUrl,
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
