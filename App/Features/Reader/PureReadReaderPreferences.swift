import AVFoundation
import PureReadFoundation
import PureReadModels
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

enum ReaderPreviewSlider: Equatable {
    case brightness
    case lineSpacing
    case paragraphSpacing
    case letterSpacing
    case titleFontDelta
    case titleTopSpacing
    case titleBottomSpacing
    case horizontalPadding
    case marginLeft
    case marginRight
    case marginTop
    case marginBottom
    case eyeCareWarmth
}

enum ReaderSettingsTab: String, CaseIterable, Identifiable {
    case text = "文字"
    case layout = "布局"
    case appearance = "外观"
    case paging = "翻页"
    var id: String { rawValue }
}

enum TOCReadFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case reading = "正在阅读"
    case read = "已读"
    case unread = "未读"
    var id: String { rawValue }
}

enum TOCOfflineFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case downloaded = "已下载"
    case available = "可下载"
    var id: String { rawValue }
}

enum TOCDrawerTab: String, CaseIterable, Identifiable {
    case catalog = "目录"
    case bookmarks = "书签"
    case highlights = "划线"
    var id: String { rawValue }
}

enum PureReadPaperTexture: String, CaseIterable, Identifiable {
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

/// 页眉与页脚 6 槽位可自定义内容项。
enum PureReadHeaderFooterSlot: String, CaseIterable, Identifiable {
    case none = "无"
    case bookTitle = "书名"
    case chapterTitle = "章节名"
    case chapterPage = "本章页码"
    case remainingPages = "本章剩余页"
    case chapterProgress = "本章进度"
    case bookProgress = "全书进度"
    case time = "时间"
    case battery = "电量"
    case timeAndBattery = "时间与电量"

    var id: String { rawValue }
}

struct PureReadTopRoundedRect: Shape {
    var radius: CGFloat = 22
    func path(in rect: CGRect) -> Path {
        let bezier = UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(bezier.cgPath)
    }
}

struct PureReadTrailingRoundedRect: Shape {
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

/// 隔离 60–120Hz 手势与 `CADisplayLink` 回弹动画的高频位移状态，
/// 避免每帧触发 `PureReadReaderSession.objectWillChange` 导致整棵万行阅读器视图树重排求值。
@MainActor
final class PureReadReaderMotionState: ObservableObject {
    @Published var pageDragOffset: CGFloat = 0
    @Published var pullBookmarkOffset: CGFloat = 0
    @Published var curlDragFraction: CGFloat = 0
    @Published var settingsSheetDragOffset: CGFloat = 0
}

struct PureReadMotionObserver<Content: View>: View {
    @ObservedObject var motion: PureReadReaderMotionState
    private let content: (PureReadReaderMotionState) -> Content

    init(
        motion: PureReadReaderMotionState,
        @ViewBuilder content: @escaping (PureReadReaderMotionState) -> Content
    ) {
        self.motion = motion
        self.content = content
    }

    var body: some View {
        content(motion)
    }
}

struct PureReadSettingsSheetDragOffsetModifier: ViewModifier {
    @ObservedObject var motion: PureReadReaderMotionState

    func body(content: Content) -> some View {
        content.offset(y: max(0, motion.settingsSheetDragOffset))
    }
}

@MainActor
final class PureReadReaderPreferences: ObservableObject {
    @Published var lastHighlightColorRaw: String {
        didSet { UserDefaults.standard.set(lastHighlightColorRaw, forKey: "pureread.lastHighlightColor") }
    }
    @Published var lastHighlightStyleRaw: String {
        didSet { UserDefaults.standard.set(lastHighlightStyleRaw, forKey: "pureread.lastHighlightStyle") }
    }
    @Published var fontSize: Double {
        didSet { UserDefaults.standard.set(fontSize, forKey: "pureread.fontSize") }
    }
    @Published var readerFontName: String {
        didSet { UserDefaults.standard.set(readerFontName, forKey: "pureread.readerFontName") }
    }
    @Published var fontWeightMode: Int {
        didSet { UserDefaults.standard.set(fontWeightMode, forKey: "pureread.fontWeightMode") }
    }
    @Published var lineSpacing: Double {
        didSet { UserDefaults.standard.set(lineSpacing, forKey: "pureread.lineSpacing") }
    }
    @Published var paragraphSpacing: Double {
        didSet { UserDefaults.standard.set(paragraphSpacing, forKey: "pureread.paragraphSpacing") }
    }
    @Published var letterSpacing: Double {
        didSet { UserDefaults.standard.set(letterSpacing, forKey: "pureread.letterSpacing") }
    }
    @Published var horizontalPadding: Double {
        didSet { UserDefaults.standard.set(horizontalPadding, forKey: "pureread.horizontalPadding") }
    }
    @Published var verticalPadding: Double {
        didSet { UserDefaults.standard.set(verticalPadding, forKey: "pureread.verticalPadding") }
    }
    @Published var marginLeft: Double {
        didSet { UserDefaults.standard.set(marginLeft, forKey: "pureread.marginLeft") }
    }
    @Published var marginRight: Double {
        didSet { UserDefaults.standard.set(marginRight, forKey: "pureread.marginRight") }
    }
    @Published var marginTop: Double {
        didSet { UserDefaults.standard.set(marginTop, forKey: "pureread.marginTop") }
    }
    @Published var marginBottom: Double {
        didSet { UserDefaults.standard.set(marginBottom, forKey: "pureread.marginBottom") }
    }
    @Published var paragraphIndent: Bool {
        didSet { UserDefaults.standard.set(paragraphIndent, forKey: "pureread.paragraphIndent") }
    }
    @Published var justifiedText: Bool {
        didSet { UserDefaults.standard.set(justifiedText, forKey: "pureread.justifiedText") }
    }
    @Published var cjkAutoSpacing: Bool {
        didSet { UserDefaults.standard.set(cjkAutoSpacing, forKey: "pureread.cjkAutoSpacing") }
    }
    @Published var showParagraphComments: Bool {
        didSet { UserDefaults.standard.set(showParagraphComments, forKey: "pureread.showParagraphComments") }
    }
    @Published var iPadTwoColumnSpread: Bool {
        didSet { UserDefaults.standard.set(iPadTwoColumnSpread, forKey: "pureread.iPadTwoColumnSpread") }
    }
    @Published var underlineMode: Int {
        didSet { UserDefaults.standard.set(underlineMode, forKey: "pureread.underlineMode") }
    }
    @Published var titleMode: Int {
        didSet { UserDefaults.standard.set(titleMode, forKey: "pureread.titleMode") }
    }
    @Published var titleFontDelta: Double {
        didSet { UserDefaults.standard.set(titleFontDelta, forKey: "pureread.titleFontDelta") }
    }
    @Published var titleTopSpacing: Double {
        didSet { UserDefaults.standard.set(titleTopSpacing, forKey: "pureread.titleTopSpacing") }
    }
    @Published var titleBottomSpacing: Double {
        didSet { UserDefaults.standard.set(titleBottomSpacing, forKey: "pureread.titleBottomSpacing") }
    }
    @Published var zhConvertModeRaw: String {
        didSet { UserDefaults.standard.set(zhConvertModeRaw, forKey: "pureread.zhConvertMode") }
    }
    @Published var showHeader: Bool {
        didSet { UserDefaults.standard.set(showHeader, forKey: "pureread.showHeader") }
    }
    @Published var showFooter: Bool {
        didSet { UserDefaults.standard.set(showFooter, forKey: "pureread.showFooter") }
    }
    @Published var showHeaderDivider: Bool {
        didSet { UserDefaults.standard.set(showHeaderDivider, forKey: "pureread.showHeaderDivider") }
    }
    @Published var showFooterDivider: Bool {
        didSet { UserDefaults.standard.set(showFooterDivider, forKey: "pureread.showFooterDivider") }
    }
    @Published var headerLeftSlotRaw: String {
        didSet { UserDefaults.standard.set(headerLeftSlotRaw, forKey: "pureread.headerLeftSlot") }
    }
    @Published var headerCenterSlotRaw: String {
        didSet { UserDefaults.standard.set(headerCenterSlotRaw, forKey: "pureread.headerCenterSlot") }
    }
    @Published var headerRightSlotRaw: String {
        didSet { UserDefaults.standard.set(headerRightSlotRaw, forKey: "pureread.headerRightSlot") }
    }
    @Published var footerLeftSlotRaw: String {
        didSet { UserDefaults.standard.set(footerLeftSlotRaw, forKey: "pureread.footerLeftSlot") }
    }
    @Published var footerCenterSlotRaw: String {
        didSet { UserDefaults.standard.set(footerCenterSlotRaw, forKey: "pureread.footerCenterSlot") }
    }
    @Published var footerRightSlotRaw: String {
        didSet { UserDefaults.standard.set(footerRightSlotRaw, forKey: "pureread.footerRightSlot") }
    }
    @Published var themeRaw: String {
        didSet { UserDefaults.standard.set(themeRaw, forKey: "pureread.theme") }
    }
    @Published var paperTextureRaw: String {
        didSet { UserDefaults.standard.set(paperTextureRaw, forKey: "pureread.paperTexture") }
    }
    @Published var eyeCareEnabled: Bool {
        didSet { UserDefaults.standard.set(eyeCareEnabled, forKey: "pureread.eyeCareEnabled") }
    }
    @Published var eyeCareWarmth: Double {
        didSet { UserDefaults.standard.set(eyeCareWarmth, forKey: "pureread.eyeCareWarmth") }
    }
    @Published var pageModeRaw: String {
        didSet { UserDefaults.standard.set(pageModeRaw, forKey: "pureread.pageMode") }
    }
    @Published var returnToChapterStart: Bool {
        didSet { UserDefaults.standard.set(returnToChapterStart, forKey: "pureread.returnToChapterStart") }
    }
    @Published var useSystemBrightness: Bool {
        didSet { UserDefaults.standard.set(useSystemBrightness, forKey: "pureread.useSystemBrightness") }
    }
    @Published var manualBrightness: Double {
        didSet { UserDefaults.standard.set(manualBrightness, forKey: "pureread.manualBrightness") }
    }
    @Published var preExtraDimBrightness: Double {
        didSet { UserDefaults.standard.set(preExtraDimBrightness, forKey: "pureread.preExtraDimBrightness") }
    }
    @Published var extraDimOpacity: Double {
        didSet { UserDefaults.standard.set(extraDimOpacity, forKey: "pureread.extraDimOpacity") }
    }
    @Published var extraDimUpdatedAt: Double {
        didSet { UserDefaults.standard.set(extraDimUpdatedAt, forKey: "pureread.extraDimUpdatedAt") }
    }
    @Published var focusDimmingEnabled: Bool {
        didSet { UserDefaults.standard.set(focusDimmingEnabled, forKey: "pureread.focusDimmingEnabled") }
    }
    @Published var prefetchChapterCount: Int {
        didSet { UserDefaults.standard.set(prefetchChapterCount, forKey: "pureread.prefetchChapterCount") }
    }
    @Published var keepScreenOn: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenOn, forKey: "pureread.keepScreenOn")
            let expected: Int = keepScreenOn ? PureReadScreenLockDuration.never.rawValue : PureReadScreenLockDuration.system.rawValue
            if (keepScreenOn && screenLockDurationRaw == PureReadScreenLockDuration.system.rawValue)
                || (!keepScreenOn && screenLockDurationRaw == PureReadScreenLockDuration.never.rawValue) {
                screenLockDurationRaw = expected
            }
        }
    }
    @Published var screenLockDurationRaw: Int {
        didSet {
            UserDefaults.standard.set(screenLockDurationRaw, forKey: "pureread.screenLockDuration")
            let isNever = (screenLockDurationRaw == PureReadScreenLockDuration.never.rawValue)
            if keepScreenOn != isNever {
                keepScreenOn = isNever
            }
        }
    }
    @Published var pullDownBookmarkEnabled: Bool {
        didSet { UserDefaults.standard.set(pullDownBookmarkEnabled, forKey: "pureread.pullDownBookmarkEnabled") }
    }
    @Published var doubleTapParagraphToSpeak: Bool {
        didSet { UserDefaults.standard.set(doubleTapParagraphToSpeak, forKey: "pureread.doubleTapParagraphToSpeak") }
    }
    @Published var showBookCoverPageEnabled: Bool {
        didSet { UserDefaults.standard.set(showBookCoverPageEnabled, forKey: "pureread.showBookCoverPageEnabled") }
    }
    @Published var hideStatusBar: Bool {
        didSet { UserDefaults.standard.set(hideStatusBar, forKey: "pureread.hideStatusBar") }
    }
    @Published var enableReplaceRules: Bool {
        didSet { UserDefaults.standard.set(enableReplaceRules, forKey: "pureread.enableReplaceRules") }
    }
    @Published var autoReadSpeed: Double {
        didSet { UserDefaults.standard.set(autoReadSpeed, forKey: "pureread.autoReadSpeed") }
    }
    @Published var showAudioFloatingOrb: Bool {
        didSet { UserDefaults.standard.set(showAudioFloatingOrb, forKey: "pureread.aiShowFloatingOrb") }
    }
    @Published var aiEntityLinksEnabled: Bool {
        didSet { UserDefaults.standard.set(aiEntityLinksEnabled, forKey: "pureread.aiEntityLinksEnabled") }
    }
    @Published var volumeKeyEnabled: Bool {
        didSet { UserDefaults.standard.set(volumeKeyEnabled, forKey: ReaderVolumeKeyController.enabledStorageKey) }
    }
    @Published var volumeKeyInvert: Bool {
        didSet { UserDefaults.standard.set(volumeKeyInvert, forKey: ReaderVolumeKeyController.invertStorageKey) }
    }

    private static func loadBool(_ defaults: UserDefaults, key: String, default fallback: Bool) -> Bool {
        defaults.object(forKey: key) != nil ? defaults.bool(forKey: key) : fallback
    }

    private static func loadDouble(_ defaults: UserDefaults, key: String, default fallback: Double) -> Double {
        defaults.object(forKey: key) != nil ? defaults.double(forKey: key) : fallback
    }

    private static func loadInt(_ defaults: UserDefaults, key: String, default fallback: Int) -> Int {
        defaults.object(forKey: key) != nil ? defaults.integer(forKey: key) : fallback
    }

    private static func loadString(_ defaults: UserDefaults, key: String, default fallback: String) -> String {
        defaults.string(forKey: key) ?? fallback
    }

    init(defaults: UserDefaults = .standard) {
        self.lastHighlightColorRaw = Self.loadString(defaults, key: "pureread.lastHighlightColor", default: HighlightColor.amber.rawValue)
        self.lastHighlightStyleRaw = Self.loadString(defaults, key: "pureread.lastHighlightStyle", default: HighlightStyle.marker.rawValue)
        self.fontSize = Self.loadDouble(defaults, key: "pureread.fontSize", default: 19)
        self.readerFontName = Self.loadString(defaults, key: "pureread.readerFontName", default: "")
        self.fontWeightMode = Self.loadInt(defaults, key: "pureread.fontWeightMode", default: 0)
        self.lineSpacing = Self.loadDouble(defaults, key: "pureread.lineSpacing", default: 10)
        self.paragraphSpacing = Self.loadDouble(defaults, key: "pureread.paragraphSpacing", default: 12)
        self.letterSpacing = Self.loadDouble(defaults, key: "pureread.letterSpacing", default: 0)
        self.horizontalPadding = Self.loadDouble(defaults, key: "pureread.horizontalPadding", default: 22)
        self.verticalPadding = Self.loadDouble(defaults, key: "pureread.verticalPadding", default: 10)
        self.marginLeft = Self.loadDouble(defaults, key: "pureread.marginLeft", default: 22)
        self.marginRight = Self.loadDouble(defaults, key: "pureread.marginRight", default: 22)
        self.marginTop = Self.loadDouble(defaults, key: "pureread.marginTop", default: 10)
        self.marginBottom = Self.loadDouble(defaults, key: "pureread.marginBottom", default: 10)
        self.paragraphIndent = Self.loadBool(defaults, key: "pureread.paragraphIndent", default: true)
        self.justifiedText = Self.loadBool(defaults, key: "pureread.justifiedText", default: true)
        self.cjkAutoSpacing = Self.loadBool(defaults, key: "pureread.cjkAutoSpacing", default: true)
        self.showParagraphComments = Self.loadBool(defaults, key: "pureread.showParagraphComments", default: true)
        self.iPadTwoColumnSpread = Self.loadBool(defaults, key: "pureread.iPadTwoColumnSpread", default: false)
        self.underlineMode = Self.loadInt(defaults, key: "pureread.underlineMode", default: 0)
        self.titleMode = Self.loadInt(defaults, key: "pureread.titleMode", default: 0)
        self.titleFontDelta = Self.loadDouble(defaults, key: "pureread.titleFontDelta", default: 4)
        self.titleTopSpacing = Self.loadDouble(defaults, key: "pureread.titleTopSpacing", default: 0)
        self.titleBottomSpacing = Self.loadDouble(defaults, key: "pureread.titleBottomSpacing", default: 20)
        self.zhConvertModeRaw = Self.loadString(defaults, key: "pureread.zhConvertMode", default: PureReadChineseConvertMode.original.rawValue)
        self.showHeader = Self.loadBool(defaults, key: "pureread.showHeader", default: true)
        self.showFooter = Self.loadBool(defaults, key: "pureread.showFooter", default: true)
        self.showHeaderDivider = Self.loadBool(defaults, key: "pureread.showHeaderDivider", default: false)
        self.showFooterDivider = Self.loadBool(defaults, key: "pureread.showFooterDivider", default: true)
        self.headerLeftSlotRaw = Self.loadString(defaults, key: "pureread.headerLeftSlot", default: PureReadHeaderFooterSlot.chapterTitle.rawValue)
        self.headerCenterSlotRaw = Self.loadString(defaults, key: "pureread.headerCenterSlot", default: PureReadHeaderFooterSlot.none.rawValue)
        self.headerRightSlotRaw = Self.loadString(defaults, key: "pureread.headerRightSlot", default: PureReadHeaderFooterSlot.none.rawValue)
        self.footerLeftSlotRaw = Self.loadString(defaults, key: "pureread.footerLeftSlot", default: PureReadHeaderFooterSlot.chapterTitle.rawValue)
        self.footerCenterSlotRaw = Self.loadString(defaults, key: "pureread.footerCenterSlot", default: PureReadHeaderFooterSlot.chapterPage.rawValue)
        self.footerRightSlotRaw = Self.loadString(defaults, key: "pureread.footerRightSlot", default: PureReadHeaderFooterSlot.timeAndBattery.rawValue)
        self.themeRaw = Self.loadString(defaults, key: "pureread.theme", default: PureReadTheme.system.rawValue)
        self.paperTextureRaw = Self.loadString(defaults, key: "pureread.paperTexture", default: PureReadPaperTexture.none.rawValue)
        self.eyeCareEnabled = Self.loadBool(defaults, key: "pureread.eyeCareEnabled", default: false)
        self.eyeCareWarmth = Self.loadDouble(defaults, key: "pureread.eyeCareWarmth", default: 0.22)
        self.pageModeRaw = Self.loadString(defaults, key: "pureread.pageMode", default: PureReadPageMode.cover.rawValue)
        self.returnToChapterStart = Self.loadBool(defaults, key: "pureread.returnToChapterStart", default: false)
        self.useSystemBrightness = Self.loadBool(defaults, key: "pureread.useSystemBrightness", default: true)
        self.manualBrightness = Self.loadDouble(defaults, key: "pureread.manualBrightness", default: 0.6)
        self.preExtraDimBrightness = Self.loadDouble(defaults, key: "pureread.preExtraDimBrightness", default: 0.5)
        self.extraDimOpacity = Self.loadDouble(defaults, key: "pureread.extraDimOpacity", default: 0)
        self.extraDimUpdatedAt = Self.loadDouble(defaults, key: "pureread.extraDimUpdatedAt", default: 0)
        self.focusDimmingEnabled = Self.loadBool(defaults, key: "pureread.focusDimmingEnabled", default: false)
        self.prefetchChapterCount = Self.loadInt(defaults, key: "pureread.prefetchChapterCount", default: 3)
        let legacyKeepOn = Self.loadBool(defaults, key: "pureread.keepScreenOn", default: false)
        self.keepScreenOn = legacyKeepOn
        if defaults.object(forKey: "pureread.screenLockDuration") != nil {
            self.screenLockDurationRaw = defaults.integer(forKey: "pureread.screenLockDuration")
        } else {
            self.screenLockDurationRaw = legacyKeepOn
                ? PureReadScreenLockDuration.never.rawValue
                : PureReadScreenLockDuration.system.rawValue
        }
        self.pullDownBookmarkEnabled = Self.loadBool(defaults, key: "pureread.pullDownBookmarkEnabled", default: true)
        self.doubleTapParagraphToSpeak = Self.loadBool(defaults, key: "pureread.doubleTapParagraphToSpeak", default: true)
        self.showBookCoverPageEnabled = Self.loadBool(defaults, key: "pureread.showBookCoverPageEnabled", default: true)
        self.hideStatusBar = Self.loadBool(defaults, key: "pureread.hideStatusBar", default: true)
        self.enableReplaceRules = Self.loadBool(defaults, key: "pureread.enableReplaceRules", default: true)
        self.autoReadSpeed = Self.loadDouble(defaults, key: "pureread.autoReadSpeed", default: 38.0)
        self.showAudioFloatingOrb = Self.loadBool(defaults, key: "pureread.aiShowFloatingOrb", default: true)
        self.aiEntityLinksEnabled = Self.loadBool(defaults, key: "pureread.aiEntityLinksEnabled", default: true)
        self.volumeKeyEnabled = Self.loadBool(defaults, key: ReaderVolumeKeyController.enabledStorageKey, default: false)
        self.volumeKeyInvert = Self.loadBool(defaults, key: ReaderVolumeKeyController.invertStorageKey, default: false)
    }

    var typographySpec: PureReadTypographySpec {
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

    /// Re-reads preferences that may be edited outside the reader (e.g. Settings or AI settings).
    func syncExternalDefaults(defaults: UserDefaults = .standard) {
        let next_prefetchChapterCount = Self.loadInt(defaults, key: "pureread.prefetchChapterCount", default: 3)
        if prefetchChapterCount != next_prefetchChapterCount { prefetchChapterCount = next_prefetchChapterCount }
        let next_showAudioFloatingOrb = Self.loadBool(defaults, key: "pureread.aiShowFloatingOrb", default: true)
        if showAudioFloatingOrb != next_showAudioFloatingOrb { showAudioFloatingOrb = next_showAudioFloatingOrb }
        let next_aiEntityLinksEnabled = Self.loadBool(defaults, key: "pureread.aiEntityLinksEnabled", default: true)
        if aiEntityLinksEnabled != next_aiEntityLinksEnabled { aiEntityLinksEnabled = next_aiEntityLinksEnabled }
        let next_themeRaw = Self.loadString(defaults, key: "pureread.theme", default: PureReadTheme.system.rawValue)
        if themeRaw != next_themeRaw { themeRaw = next_themeRaw }
        let next_useSystemBrightness = Self.loadBool(defaults, key: "pureread.useSystemBrightness", default: true)
        if useSystemBrightness != next_useSystemBrightness { useSystemBrightness = next_useSystemBrightness }
        let next_enableReplaceRules = Self.loadBool(defaults, key: "pureread.enableReplaceRules", default: true)
        if enableReplaceRules != next_enableReplaceRules { enableReplaceRules = next_enableReplaceRules }
        let next_autoReadSpeed = Self.loadDouble(defaults, key: "pureread.autoReadSpeed", default: 38.0)
        if autoReadSpeed != next_autoReadSpeed { autoReadSpeed = next_autoReadSpeed }
        let next_volumeKeyEnabled = Self.loadBool(defaults, key: ReaderVolumeKeyController.enabledStorageKey, default: false)
        if volumeKeyEnabled != next_volumeKeyEnabled { volumeKeyEnabled = next_volumeKeyEnabled }
        let next_volumeKeyInvert = Self.loadBool(defaults, key: ReaderVolumeKeyController.invertStorageKey, default: false)
        if volumeKeyInvert != next_volumeKeyInvert { volumeKeyInvert = next_volumeKeyInvert }
        let next_pullDownBookmark = Self.loadBool(defaults, key: "pureread.pullDownBookmarkEnabled", default: true)
        if pullDownBookmarkEnabled != next_pullDownBookmark { pullDownBookmarkEnabled = next_pullDownBookmark }
        let next_doubleTapSpeak = Self.loadBool(defaults, key: "pureread.doubleTapParagraphToSpeak", default: true)
        if doubleTapParagraphToSpeak != next_doubleTapSpeak { doubleTapParagraphToSpeak = next_doubleTapSpeak }
        if defaults.object(forKey: "pureread.screenLockDuration") != nil {
            let nextLock = defaults.integer(forKey: "pureread.screenLockDuration")
            if screenLockDurationRaw != nextLock { screenLockDurationRaw = nextLock }
        }
    }

    func resetTypographyDefaults() {
        fontSize = 19
        readerFontName = ""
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
        paragraphIndent = true
        justifiedText = true
        cjkAutoSpacing = true
        showParagraphComments = true
        iPadTwoColumnSpread = false
        underlineMode = 0
        titleMode = 0
        titleFontDelta = 4
        titleTopSpacing = 0
        titleBottomSpacing = 20
        zhConvertModeRaw = PureReadChineseConvertMode.original.rawValue
        paperTextureRaw = PureReadPaperTexture.none.rawValue
    }
}
