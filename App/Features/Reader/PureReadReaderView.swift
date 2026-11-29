import AVFoundation
import PureReadAI
import PureReadFoundation
import PureReadLibrary
import PureReadLocalBook
import PureReadModels
import PureReadNetwork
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

private enum ReaderPreviewSlider: Equatable {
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

/// 页眉与页脚 6 槽位可自定义内容项。
private enum PureReadHeaderFooterSlot: String, CaseIterable, Identifiable {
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

private struct PureReadTopRoundedRect: Shape {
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
        didSet { UserDefaults.standard.set(keepScreenOn, forKey: "pureread.keepScreenOn") }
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
    @Published var showAIFloatingOrb: Bool {
        didSet { UserDefaults.standard.set(showAIFloatingOrb, forKey: "pureread.aiShowFloatingOrb") }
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
        self.keepScreenOn = Self.loadBool(defaults, key: "pureread.keepScreenOn", default: false)
        self.hideStatusBar = Self.loadBool(defaults, key: "pureread.hideStatusBar", default: true)
        self.enableReplaceRules = Self.loadBool(defaults, key: "pureread.enableReplaceRules", default: true)
        self.autoReadSpeed = Self.loadDouble(defaults, key: "pureread.autoReadSpeed", default: 38.0)
        self.showAIFloatingOrb = Self.loadBool(defaults, key: "pureread.aiShowFloatingOrb", default: true)
        self.aiEntityLinksEnabled = Self.loadBool(defaults, key: "pureread.aiEntityLinksEnabled", default: true)
        self.volumeKeyEnabled = Self.loadBool(defaults, key: ReaderVolumeKeyController.enabledStorageKey, default: false)
        self.volumeKeyInvert = Self.loadBool(defaults, key: ReaderVolumeKeyController.invertStorageKey, default: false)
    }

    /// Re-reads preferences that may be edited outside the reader (e.g. Settings or AI settings).
    func syncExternalDefaults(defaults: UserDefaults = .standard) {
        let next_prefetchChapterCount = Self.loadInt(defaults, key: "pureread.prefetchChapterCount", default: 3)
        if prefetchChapterCount != next_prefetchChapterCount { prefetchChapterCount = next_prefetchChapterCount }
        let next_showAIFloatingOrb = Self.loadBool(defaults, key: "pureread.aiShowFloatingOrb", default: true)
        if showAIFloatingOrb != next_showAIFloatingOrb { showAIFloatingOrb = next_showAIFloatingOrb }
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
        underlineMode = 0
        titleMode = 0
        titleFontDelta = 4
        titleTopSpacing = 0
        titleBottomSpacing = 20
        zhConvertModeRaw = PureReadChineseConvertMode.original.rawValue
        paperTextureRaw = PureReadPaperTexture.none.rawValue
    }
}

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
    @Published var chapterLayoutText: String = ""
    @Published var chapterLayoutTitle: String? = nil
    @Published var pages: [PureReadPageSlice] = []
    @Published var currentPageIndex: Int = 0
    @Published var viewportSize: CGSize = .zero
    @Published var pageDragOffset: CGFloat = 0
    @Published var curlDragFraction: CGFloat = 0
    @Published var curlForward: Bool = true
    @Published var curlAnchorY: CGFloat? = nil
    @Published var isDraggingCurl = false
    @Published var scrubbingChapterIndex: Int? = nil
    @Published var scrollToTopToken = UUID()
    @Published var exitSlideOffset: CGFloat = 0
    @Published var isExitingReader = false
    @Published var showParagraphDetails = false
    @Published var showTitleDetails = false
    @Published var showFourMargins = false
    @Published var showHeaderCustomize = false
    @Published var showFooterCustomize = false
    @Published var settingsSheetDragOffset: CGFloat = 0
    @Published var showChrome = false
    @Published var showTOCDrawer = false
    @Published var showSettingsSheet = false
    @Published var showSearchSheet = false
    @Published var showDownloadSheet = false
    @Published var showTapZoneEditor = false
    @Published var showKnowledgeHub = false
    @Published var showAudioSheet = false
    @Published var showChangeSourceSheet = false
    @Published var showQuickRateSheet = false
    @Published var showQuickTimerSheet = false
    @Published var showQuickAmbientSheet = false
    @Published var showQuickTTSSettingsSheet = false
    @Published var showAICompanion = false
    @Published var aiExcerptDraft: String? = nil
    @Published var aiQuestionDraft: String? = nil
    @Published var aiStartOnRecap: Bool = false
    @Published var aiStartOnWiki: Bool = false
    @Published var activeWiki: PureReadBookWiki? = nil
    @Published var chapterEntityMarks: [PureReadInlineEntityMark] = []
    @Published var activeEntityPeekID: String? = nil
    @Published var showQuickExplain = false
    @Published var quickExplainText = ""
    @Published var quickExplainMode: PureReadQuickExplainMode = .explain
    @Published var dictionaryTerm: String? = nil
    @Published var quoteCardText: String? = nil
    @Published var activeSelectedText: String? = nil
    @Published var activeSelectedRect: CGRect? = nil
    @Published var clearSelectionToken = UUID()
    @Published var isDraggingPage = false
    @Published var isScrubbingSlider = false
    @Published fileprivate var settingsTab: ReaderSettingsTab = .text
    @Published var showMoreSettings: Bool = false
    @Published fileprivate var tocActiveTab: TOCDrawerTab = .catalog
    @Published var tocHighlights: [ReadingHighlight] = []
    @Published var tocBookmarks: [PureReadBookmark] = []
    @Published var collapsedVolumeIndices: Set<Int> = []
    @Published var tocSearch = ""
    @Published var tocReversed = false
    @Published fileprivate var tocReadFilter: TOCReadFilter = .all
    @Published fileprivate var tocOfflineFilter: TOCOfflineFilter = .all
    @Published var tocDragOffset: CGFloat = 0
    @Published var scrubCurrentChapterMode = false
    @Published var readIndices: Set<Int> = []
    @Published var downloadedIndices: Set<Int> = []
    @Published var returnPoint: (chapterIndex: Int, title: String, pageIndex: Int)? = nil
    @Published var showEditContentSheet = false
    @Published var editContentDraft = ""
    @Published var isAutoReading = false
    @Published var autoReadPaused = false
    @Published var autoReadScrollY: CGFloat = 0
    @Published fileprivate var activePreviewSlider: ReaderPreviewSlider? = nil
    @Published var ftsQuery = ""
    @Published var ftsHits: [PureReadChapter] = []
    @Published var selectedParagraph: String? = nil
    @Published var showReplaceRuleSheet = false
    @Published var replaceDraftName = ""
    @Published var replaceDraftPattern = ""
    @Published var replaceDraftReplacement = ""
    @Published var replaceDraftIsRegex = false
    @Published var replaceDraftCurrentBookOnly = false
    @Published var showHighlightSheet = false
    @Published var highlightDraftNote = ""
    @Published var highlightDraftColor: HighlightColor = .amber
    @Published var highlightDraftStyle: HighlightStyle = .marker
    @Published var tapZoneConfig = PureReadTapZoneConfig.load()

    // MARK: - Non-UI Runtime Caches, Tasks & Helpers (non-@Published)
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
    var isAnimatingTapTurn: Bool = false
    var pendingLandOnLastPage: Bool = false
    var curlSettleTask: Task<Void, Never>? = nil
    var pendingOpenTOCAfterAudioDismiss = false
    var speechFollowsUserPage: Bool = true
    var pendingJumpToSpokenSegment: Bool = false
    var lastDragEndedAt: Date = .distantPast
    var paginatedPanStartLocation: CGPoint? = nil
    var pendingPageDragCommit: (targetIndex: Int, workItem: DispatchWorkItem)? = nil
    var sessionStartedAt: Date = Date()
    var pendingInitialPageIndex: Int? = nil
    var loadGeneration: Int = 0
    var sessionWordsRead: Int = 0
    var savedSystemBrightness: CGFloat? = nil
    let speechHelper = PureReadSpeechHelper()
    let volumeKeyController = ReaderVolumeKeyController()
}

struct PureReadReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    var usesNavigationPush: Bool = false

    @StateObject private var prefs = PureReadReaderPreferences()
    @StateObject private var session = PureReadReaderSession()

    private var activeBook: PureReadBook { session.currentBookOverride ?? book }

    private var typographySpec: PureReadTypographySpec {
        PureReadTypographySpec(
            fontSize: prefs.fontSize,
            fontName: prefs.readerFontName,
            fontWeightMode: prefs.fontWeightMode,
            lineSpacing: prefs.lineSpacing,
            paragraphSpacing: prefs.paragraphSpacing,
            letterSpacing: prefs.letterSpacing,
            justified: prefs.justifiedText,
            cjkAutoSpacing: prefs.cjkAutoSpacing,
            underlineMode: prefs.underlineMode,
            titleMode: prefs.titleMode,
            titleFontDelta: prefs.titleFontDelta,
            titleTopSpacing: prefs.titleTopSpacing,
            titleBottomSpacing: prefs.titleBottomSpacing
        )
    }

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
        PureReadPageMode(rawValue: prefs.pageModeRaw) ?? .cover
    }

    private var currentChapter: PureReadChapter? {
        guard session.chapters.indices.contains(session.currentIndex) else { return nil }
        return session.chapters[session.currentIndex]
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
        session.tocHighlights.filter { $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == session.currentIndex }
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

    private var activeSpokenSentenceForCurrentChapter: String? {
        guard isViewingSpokenChapter else { return nil }
        let seg = container.audioController.currentSegmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        return seg.isEmpty ? nil : seg
    }

    private var spokenPageIndex: Int? {
        guard isViewingSpokenChapter, pageMode.isPaginated, !session.pages.isEmpty else { return nil }
        guard let seg = activeSpokenSentenceForCurrentChapter else { return nil }
        if let direct = session.pages.firstIndex(where: { $0.text.contains(seg) }) {
            return direct
        }
        let probe = String(seg.prefix(min(14, seg.count)))
        guard probe.count >= 3 else { return nil }
        return session.pages.firstIndex(where: { $0.text.contains(probe) })
    }

    private var isViewingDifferentSpeechPosition: Bool {
        guard hasAudioOverlayForThisBook else { return false }
        if !isViewingSpokenChapter { return true }
        if pageMode.isPaginated, let targetPage = spokenPageIndex, targetPage != session.currentPageIndex {
            return true
        }
        return false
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
            return PureReadInlineHighlight(quote: hl.quote, styleRaw: styleRaw, tint: tint)
        }
    }

    private var currentPageFirstReadableSnippet: String? {
        guard pageMode.isPaginated, session.pages.indices.contains(session.currentPageIndex) else { return nil }
        let raw = session.pages[session.currentPageIndex].text
        let title = (currentChapter?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        "\(typographySpec.signature)|\(Int(session.viewportSize.width))x\(Int(session.viewportSize.height))|\(Int(prefs.marginLeft))-\(Int(prefs.marginRight))-\(Int(prefs.marginTop))-\(Int(prefs.marginBottom))|\(prefs.paragraphIndent)|\(prefs.zhConvertModeRaw)"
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
        guard pageMode.isPaginated, session.pages.indices.contains(session.currentPageIndex) else {
            return nil
        }
        return NSMaxRange(session.pages[session.currentPageIndex].range)
    }

    private var isAnyReaderOverlayPresented: Bool {
        session.showChrome || session.showTOCDrawer || session.showSettingsSheet || session.showDownloadSheet || session.showSearchSheet
            || session.showChangeSourceSheet || session.showAudioSheet || session.showAICompanion || session.showQuickExplain
            || session.showEditContentSheet || session.showHighlightSheet || session.showReplaceRuleSheet
            || session.showQuickRateSheet || session.showQuickTimerSheet || session.showQuickAmbientSheet
            || session.showQuickTTSSettingsSheet || session.showTapZoneEditor || session.showKnowledgeHub
            || session.dictionaryTerm != nil || session.quoteCardText != nil
            || session.activeEntityPeekID != nil
            || session.activeFootnote != nil || session.showLightbox
    }

    var body: some View {
        attachSecondarySheets(
            to: attachPrimarySheets(
                to: attachNavigationAndAudioObservers(
                    to: attachLayoutAndTypographyObservers(
                        to: attachSystemAndBrightnessObservers(
                            to: attachBasePresentationModifiers(
                                to: readerMainStage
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
                .background(keyboardShortcutBindings)
                .navigationBarBackButtonHidden(true)
                .readingHideNavBar()
                .readingHideTabBar()
                .preferredColorScheme(preferredReaderColorScheme)
                .statusBar(hidden: prefs.hideStatusBar && !session.showChrome && !session.showTOCDrawer)
                .onAppear {
                    container.isReaderPresented = true
                    prefs.syncExternalDefaults()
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
                    session.sessionStartedAt = Date()
                    session.savedSystemBrightness = UIScreen.main.brightness
                    resetStaleExtraDimIfNeeded()
                    applyBrightnessIfNeeded()
                    UIApplication.shared.isIdleTimerDisabled = prefs.keepScreenOn
                    session.volumeKeyController.onTurnPage = { delta in
                        turnPage(delta: delta)
                    }
                    syncVolumeKeyState()
                    await bootstrap()
                }
        )
    }

    private func attachSystemAndBrightnessObservers(to base: AnyView) -> AnyView {
        AnyView(
            base
                .onChange(of: prefs.keepScreenOn) { enabled in
                    UIApplication.shared.isIdleTimerDisabled = enabled
                }
                .onChange(of: prefs.volumeKeyEnabled) { _ in syncVolumeKeyState() }
                .onChange(of: prefs.volumeKeyInvert) { _ in syncVolumeKeyState() }
                .onChange(of: isAnyReaderOverlayPresented) { presented in
                    syncVolumeKeyState()
                    PureReadEdgeBackSettings.suppressGlobalEdgeBack = presented || session.activeSelectedText != nil
                }
                .onChange(of: session.activeSelectedText) { picked in
                    PureReadEdgeBackSettings.suppressGlobalEdgeBack = isAnyReaderOverlayPresented || picked != nil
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
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    let currentScreenBrightness = UIScreen.main.brightness
                    if prefs.useSystemBrightness || abs(currentScreenBrightness - CGFloat(prefs.manualBrightness)) > 0.02 {
                        session.savedSystemBrightness = currentScreenBrightness
                    }
                    resetStaleExtraDimIfNeeded()
                    if !prefs.useSystemBrightness {
                        applyBrightnessIfNeeded()
                    }
                }
        )
    }

    private func attachLayoutAndTypographyObservers(to base: AnyView) -> AnyView {
        AnyView(
            base
                .onChange(of: typographySpec) { _ in
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    repaginate()
                }
                .onChange(of: prefs.marginLeft) { _ in
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    repaginate()
                }
                .onChange(of: prefs.marginRight) { _ in
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    repaginate()
                }
                .onChange(of: prefs.marginTop) { _ in
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    repaginate()
                }
                .onChange(of: prefs.marginBottom) { _ in
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    repaginate()
                }
                .onChange(of: prefs.paragraphIndent) { _ in
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    repaginate()
                }
                .onChange(of: prefs.zhConvertModeRaw) { _ in
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    repaginate()
                }
        )
    }

    private func attachNavigationAndAudioObservers(to base: AnyView) -> AnyView {
        AnyView(
            base
                .onChange(of: prefs.enableReplaceRules) { _ in
                    let preservedPage = session.currentPageIndex
                    session.prefetchedBodies.removeAll()
                    session.prefetchedLayouts.removeAll()
                    session.prefetchedLayoutSpecs.removeAll()
                    session.pendingInitialPageIndex = preservedPage
                    Task { await loadChapter(at: session.currentIndex, countReadingWords: false) }
                }
                .onChange(of: prefs.pageModeRaw) { _ in
                    session.scrollBoundaryPullHint = nil
                    session.isScrollAtBottomOrShort = false
                }
                .onChange(of: prefs.focusDimmingEnabled) { enabled in
                    if enabled, session.pages.indices.contains(session.currentPageIndex) {
                        session.focusedParagraphIndex = session.pages[session.currentPageIndex].firstParagraphIndex
                        if pageMode == .scroll {
                            session.focusScrollToken = UUID()
                        }
                    }
                }
                .onChange(of: session.currentIndex) { _ in
                    clearSelection()
                    session.scrollBoundaryPullHint = nil
                    session.activeFootnote = nil
                    recomputeChapterEntityMarks()
                }
                .onChange(of: container.aiWikiRevision) { _ in
                    Task { await reloadWikiAndEntityMarks() }
                }
                .onChange(of: prefs.aiEntityLinksEnabled) { _ in
                    Task { await reloadWikiAndEntityMarks() }
                }
                .onChange(of: session.currentPageIndex) { newPage in
                    clearSelection()
                    if pageMode.isPaginated, session.pages.indices.contains(newPage) {
                        session.focusedParagraphIndex = session.pages[newPage].firstParagraphIndex
                    }
                    if let title = currentChapter?.title {
                        persistPagePositionOnly(index: session.currentIndex, pageIndex: newPage, title: title)
                    }
                }
                .onChange(of: session.showTOCDrawer) { opened in
                    if opened {
                        Task { await reloadTOCHighlights() }
                    }
                }
                .onChange(of: container.audioController.currentSegmentIndex) { _ in
                    guard hasAudioOverlayForThisBook, session.speechFollowsUserPage, isViewingSpokenChapter else { return }
                    if pageMode.isPaginated, let targetPage = spokenPageIndex, targetPage != session.currentPageIndex, session.pages.indices.contains(targetPage) {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            session.currentPageIndex = targetPage
                            session.pageDragOffset = 0
                        }
                    }
                }
                .onDisappear { handleReaderDisappear() }
        )
    }

    private func animatedExitReader() {
        guard !session.isExitingReader else { return }
        if usesNavigationPush {
            dismiss()
            return
        }
        session.isExitingReader = true
        let screenW = UIScreen.main.bounds.width
        withAnimation(.easeOut(duration: 0.22)) {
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
                        withAnimation(.easeInOut(duration: 0.2)) { session.showTOCDrawer = false }
                    } else if session.showChrome {
                        withAnimation(.easeInOut(duration: 0.18)) { session.showChrome = false }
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
        session.curlSettleTask?.cancel()
        session.curlSettleTask = nil
        session.pendingPageDragCommit?.workItem.cancel()
        session.pendingPageDragCommit = nil
        session.prefetchTask?.cancel()
        session.prefetchTask = nil
        session.replaceValidationTask?.cancel()
        session.replaceValidationTask = nil
        session.undoReplaceDismissTask?.cancel()
        session.undoReplaceDismissTask = nil
        session.reentryDismissTask?.cancel()
        session.reentryDismissTask = nil
        stopAutoRead()
        UIApplication.shared.isIdleTimerDisabled = false
        if let title = currentChapter?.title {
            persistPagePositionOnly(index: session.currentIndex, pageIndex: session.currentPageIndex, title: title)
        }
        let elapsed = Int(Date().timeIntervalSince(session.sessionStartedAt))
        PureReadCrashReporter.shared.setBreadcrumb("bookshelf")
        PureReadDiagnostics.shared.record(
            .info,
            category: "reader",
            message: "离开阅读器：《\(activeBook.name)》（停留 \(elapsed)s，停在第 \(session.currentIndex + 1) 章）"
        )
        let recordDurationEnabled = UserDefaults.standard.object(forKey: "pureread.recordReadingDuration") as? Bool ?? true
        if recordDurationEnabled && elapsed >= 5 {
            let readingSession = PureReadReadingSession(
                bookUrl: activeBook.bookUrl,
                bookTitle: activeBook.name,
                startedAt: session.sessionStartedAt,
                durationSeconds: elapsed,
                wordsRead: max(session.sessionWordsRead, session.chapterBody.count)
            )
            let stats = container.statsStore
            Task { await stats.recordSession(readingSession) }
        }
        session.speechHelper.stop()
        session.volumeKeyController.update(enabled: false, suspended: true, invertDirection: prefs.volumeKeyInvert)
        if !prefs.useSystemBrightness, let original = session.savedSystemBrightness {
            UIScreen.main.brightness = original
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

    private var readerMainStage: AnyView {
        AnyView(
            ZStack {
                readerCoreCanvasLayer()
                readerInlineBannersLayer()
                readerChromeAndDrawersLayer()
                readerTopmostOverlaysLayer()
            }
        )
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
                                    if session.pages.isEmpty && !session.chapterBody.isEmpty && geo.size.width > 40 {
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

                // 滚动模式触底/短章快捷切章悬浮胶囊（置于外层 ZStack 浮层，绝不挤压正文 UITextView 引起跳变）
                if pageMode == .scroll && !session.isAutoReading && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet && !session.isLoading
                    && session.isScrollAtBottomOrShort && session.scrollBoundaryPullHint == nil && session.activeSelectedText == nil,
                   let nextIdx = nextReadableChapterIndex(after: session.currentIndex) {
                    scrollChapterEndPill(nextIndex: nextIdx)
                }

                // 后台 AI 分析/总结完成轻提示胶囊（不抢焦点，点击直达对应标签页）
                if let notice = container.aiBackgroundNotice,
                   notice.bookUrl == activeBook.bookUrl,
                   !session.showAICompanion,
                   !session.showTOCDrawer,
                   !session.showSettingsSheet {
                    aiBackgroundNoticeBanner(notice)
                }

                // 久别重逢（>7 天）非阻塞回顾前情轻提示胶囊（零自动消耗 Token，点按直接打开回顾标签页）
                if let gapDays = session.reentryGapDays,
                   container.aiBackgroundNotice?.bookUrl != activeBook.bookUrl,
                   !session.showChrome, !session.showTOCDrawer, !session.showSettingsSheet, !session.isLoading {
                    reentryRecapBanner(days: gapDays)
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

                // 锚定在选区正上方/下方的完整跟手浮窗菜单（5 色圆点 + 3 样式 + 10 项操作）
                if let picked = session.activeSelectedText, !picked.isEmpty, !session.showChrome, !session.showTOCDrawer {
                    anchoredSelectionOverlay(picked: picked)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .animation(.easeOut(duration: 0.16), value: session.activeSelectedText != nil)
                }

                // 回到刚才定位胶囊（从目录/搜索/书签跳转后展示；与朗读回位胶囊互斥避免重叠）
                if let rp = session.returnPoint, !session.showChrome, !session.showTOCDrawer, !session.isAutoReading, !isViewingDifferentSpeechPosition {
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

    private func returnPointOverlay(_ rp: (chapterIndex: Int, title: String, pageIndex: Int)) -> AnyView {
        AnyView(
            VStack {
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        let target = rp
                        session.returnPoint = nil
                        Task {
                            await loadChapter(at: target.chapterIndex)
                            if pageMode.isPaginated, session.pages.indices.contains(target.pageIndex) {
                                session.currentPageIndex = target.pageIndex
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
                if session.showChrome {
                    chromeOverlay
                }

                // 呼出菜单时展示可拖拽贴边 AI 悬浮球（正常阅读时自动隐退，可在 AI 设置中开关）
                if session.showChrome && prefs.showAIFloatingOrb && !session.showTOCDrawer && !session.showSettingsSheet && !session.showAudioSheet && !session.showTapZoneEditor {
                    PureReadFloatingAIOrb(
                        isRunningJob: container.aiJobSnapshots[activeBook.bookUrl]?.state == .running,
                        isDarkCanvas: isDarkReadingCanvas
                    ) {
                        session.aiExcerptDraft = nil
                        session.aiQuestionDraft = nil
                        session.aiStartOnRecap = false
                        session.aiStartOnWiki = false
                        withAnimation(.easeInOut(duration: 0.16)) { session.showChrome = false }
                        session.showAICompanion = true
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
                }

                if session.showTOCDrawer {
                    tocDrawerOverlay
                }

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
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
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

                // 阅读页内悬浮朗读胶囊（保持挂载并通过透明度/交互切换隐藏，避免进出沉浸听书后位置重置）
                if hasAudioOverlayForThisBook {
                    let capsuleVisible = !session.showTOCDrawer && !session.showSettingsSheet && !session.showAudioSheet && session.activeSelectedText == nil
                    PureReadReaderFloatingAudioCapsule(
                        audio: container.audioController,
                        book: activeBook,
                        isViewingDifferentPosition: isViewingDifferentSpeechPosition,
                        surfaceColor: audioCapsuleSurfaceColor,
                        inkColor: theme.textColor,
                        liftForBottomChrome: session.showChrome,
                        footerClearance: prefs.showFooter ? 34 : 16,
                        onExpandFullScreen: { session.showAudioSheet = true },
                        onReturnToSpokenPosition: {
                            session.speechFollowsUserPage = true
                            let audio = container.audioController
                            if isViewingSpokenChapter {
                                if pageMode.isPaginated, let targetPage = spokenPageIndex, session.pages.indices.contains(targetPage) {
                                    var tx = Transaction()
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        session.currentPageIndex = targetPage
                                        session.pageDragOffset = 0
                                    }
                                }
                            } else if let idx = audio.currentChapterIndex ?? session.chapters.firstIndex(where: { $0.title == audio.currentChapterTitle }) {
                                session.pendingJumpToSpokenSegment = true
                                Task { await goChapter(idx) }
                            }
                        },
                        onSpeakFromCurrentPage: {
                            session.speechFollowsUserPage = true
                            startSpeakingCurrentChapter(fromExcerpt: currentPageFirstReadableSnippet)
                        }
                    )
                    .opacity(capsuleVisible ? 1 : 0)
                    .allowsHitTesting(capsuleVisible)
                }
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
                            withAnimation(.easeInOut(duration: 0.18)) {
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
                .sheet(isPresented: $session.showReplaceRuleSheet) { replaceRuleSheet }
                .sheet(isPresented: $session.showHighlightSheet) { highlightSheet }
        )
    }

    private func attachPrimarySheetsPartB(to base: AnyView) -> AnyView {
        AnyView(
            base
                .sheet(isPresented: $session.showQuickExplain) {
                    PureReadQuickExplainSheet(
                        book: activeBook,
                        chapterTitle: currentChapter?.title ?? activeBook.name,
                        chapterIndex: session.currentIndex,
                        chapterBody: session.chapterLayoutText.isEmpty ? session.chapterBody : session.chapterLayoutText,
                        selectedText: session.quickExplainText,
                        initialMode: session.quickExplainMode,
                        visibleEndUTF16Offset: currentVisibleEndUTF16Offset,
                        onSaveAsHighlight: { quote, note in
                            Task {
                                let hl = ReadingHighlight(
                                    bookUrl: activeBook.bookUrl,
                                    bookName: activeBook.name,
                                    bookAuthor: activeBook.author,
                                    chapterIndex: session.currentIndex,
                                    chapterTitle: currentChapter?.title ?? "第 \(session.currentIndex + 1) 章",
                                    startOffset: 0,
                                    length: quote.count,
                                    quote: quote,
                                    note: note,
                                    tags: ["AI轻解"],
                                    color: .sky,
                                    style: .marker
                                )
                                try? await container.highlightStore.upsert(hl)
                                await reloadTOCHighlights()
                                Toast.show("已保存到知识库")
                            }
                        },
                        onContinueInDiscussion: { excerpt, question in
                            session.showQuickExplain = false
                            session.aiExcerptDraft = excerpt
                            session.aiQuestionDraft = question
                            session.aiStartOnRecap = false
                            session.aiStartOnWiki = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                session.showAICompanion = true
                            }
                        }
                    )
                    .environmentObject(container)
                }
                .sheet(isPresented: $session.showAICompanion, onDismiss: {
                    session.aiStartOnRecap = false
                    session.aiStartOnWiki = false
                    session.aiQuestionDraft = nil
                    prefs.syncExternalDefaults()
                }) {
                    PureReadAICompanionSheet(
                        book: activeBook,
                        chapters: session.chapters,
                        currentChapterIndex: session.currentIndex,
                        currentChapterTitle: currentChapter?.title ?? activeBook.name,
                        currentChapterBody: session.chapterBody,
                        initialExcerpt: session.aiExcerptDraft,
                        initialQuestion: session.aiQuestionDraft,
                        startOnRecap: session.aiStartOnRecap,
                        startOnWiki: session.aiStartOnWiki,
                        visibleEndUTF16Offset: currentVisibleEndUTF16Offset,
                        onJumpToChapter: { idx in
                            recordReturnPointIfNeeded(targetChapterIndex: idx)
                            session.showAICompanion = false
                            Task { await goChapter(idx) }
                        }
                    )
                    .environmentObject(container)
                }
                .fullScreenCover(isPresented: $session.showAudioSheet, onDismiss: {
                    if session.pendingOpenTOCAfterAudioDismiss {
                        session.pendingOpenTOCAfterAudioDismiss = false
                        withAnimation(.easeInOut(duration: 0.22)) {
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
                        onRequestNextChapter: {
                            let baseIdx = container.audioController.currentChapterIndex ?? session.currentIndex
                            let nextIdx = baseIdx + 1
                            guard session.chapters.indices.contains(nextIdx) else { return nil }
                            return await loadChapterPayloadForBackgroundSpeech(at: nextIdx, syncReaderIfFollowing: session.speechFollowsUserPage)
                        },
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
                            session.currentBookOverride = newBook
                            session.chapters = newChapters
                            Task {
                                await refreshOfflineAndReadState()
                                await reloadTOCHighlights()
                                await reloadWikiAndEntityMarks()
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
                .sheet(isPresented: $session.showQuickTTSSettingsSheet) {
                    ReadingNavigationStack {
                        PureReadTTSSettingsView()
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
                            chapterTitle: currentChapter?.title ?? "第 \(session.currentIndex + 1) 章",
                            quote: quote
                        )
                    }
                }
                .sheet(isPresented: Binding(
                    get: { session.activeEntityPeekID != nil },
                    set: { if !$0 { session.activeEntityPeekID = nil } }
                )) {
                    if let entityID = session.activeEntityPeekID {
                        AnyView(
                            PureReadEntityPeekSheet(
                                book: activeBook,
                                chapters: session.chapters,
                                currentChapterIndex: session.currentIndex,
                                entityID: entityID,
                                onJumpToChapter: { idx in
                                    recordReturnPointIfNeeded(targetChapterIndex: idx)
                                    session.activeEntityPeekID = nil
                                    Task { await goChapter(idx) }
                                },
                                onAskAI: { question in
                                    session.activeEntityPeekID = nil
                                    session.aiExcerptDraft = nil
                                    session.aiQuestionDraft = question
                                    session.aiStartOnRecap = false
                                    session.aiStartOnWiki = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                        session.showAICompanion = true
                                    }
                                },
                                onOpenFullWiki: {
                                    session.activeEntityPeekID = nil
                                    session.aiExcerptDraft = nil
                                    session.aiQuestionDraft = nil
                                    session.aiStartOnRecap = false
                                    session.aiStartOnWiki = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                        session.showAICompanion = true
                                    }
                                }
                            )
                            .environmentObject(container)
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
            Text(hideDuplicateChapterTitle ? activeBook.name : (currentChapter?.title ?? activeBook.name))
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

    private var readerHeaderBar: AnyView {
        let leftSlot = headerFooterSlot(prefs.headerLeftSlotRaw, fallback: .chapterTitle)
        let centerSlot = headerFooterSlot(prefs.headerCenterSlotRaw, fallback: .none)
        let rightSlot = headerFooterSlot(prefs.headerRightSlotRaw, fallback: .none)

        return AnyView(TimelineView(.everyMinute) { ctx in
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    renderHeaderFooterSlot(leftSlot, isHeader: true, now: ctx.date)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if centerSlot != .none {
                        renderHeaderFooterSlot(centerSlot, isHeader: true, now: ctx.date)
                            .layoutPriority(1)
                    }

                    HStack(spacing: 8) {
                        if let snap = container.aiJobSnapshots[activeBook.bookUrl], snap.state == .running {
                            Button {
                                session.aiExcerptDraft = nil
                                session.aiQuestionDraft = nil
                                session.aiStartOnRecap = false
                                session.aiStartOnWiki = false
                                session.showAICompanion = true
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
                        renderHeaderFooterSlot(rightSlot, isHeader: true, now: ctx.date)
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
        })
    }

    private var readerFooterBar: AnyView {
        let leftSlot = headerFooterSlot(prefs.footerLeftSlotRaw, fallback: .chapterTitle)
        let centerSlot = headerFooterSlot(prefs.footerCenterSlotRaw, fallback: .chapterPage)
        let rightSlot = headerFooterSlot(prefs.footerRightSlotRaw, fallback: .timeAndBattery)

        return AnyView(TimelineView(.everyMinute) { ctx in
            VStack(spacing: 0) {
                if prefs.showFooterDivider {
                    Rectangle()
                        .fill(theme.textColor.opacity(0.08))
                        .frame(height: 0.5)
                        .padding(.leading, prefs.marginLeft)
                        .padding(.trailing, prefs.marginRight)
                }

                HStack(spacing: 8) {
                    renderHeaderFooterSlot(leftSlot, isHeader: false, now: ctx.date)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if centerSlot != .none {
                        renderHeaderFooterSlot(centerSlot, isHeader: false, now: ctx.date)
                            .layoutPriority(1)
                    }

                    renderHeaderFooterSlot(rightSlot, isHeader: false, now: ctx.date)
                        .frame(maxWidth: centerSlot == .none ? nil : .infinity, alignment: .trailing)
                }
                .padding(.leading, prefs.marginLeft)
                .padding(.trailing, prefs.marginRight)
                .padding(.vertical, 7)
            }
        })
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
                withAnimation(.easeInOut(duration: 0.18)) { session.showChrome.toggle() }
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
                withAnimation(.easeInOut(duration: 0.18)) { session.showChrome.toggle() }
            }
            .highPriorityGesture(abnormalChapterSwipeGesture)
        )
    }

    private func contentViewportTextCanvas(size: CGSize) -> AnyView {
        // 统一单引擎正文画布（覆盖 / 平滑 / 仿真 3D / 滚动 / 自动阅读全部共享 TextKit 1 排版、高亮与长按选区，100% 样式一致）
        let isFreeScroll = (pageMode == .scroll) || session.isAutoReading
        let showCurlOverlay = !isFreeScroll && pageMode == .curl3D && session.isDraggingCurl && session.pages.indices.contains(session.currentPageIndex)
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
                      !session.isAnimatingTapTurn,
                      Date().timeIntervalSince(session.lastDragEndedAt) > 0.25 else { return }
                let inHorizontalMargin = loc.x < prefs.marginLeft || loc.x > size.width - prefs.marginRight
                let inVerticalMargin = loc.y < prefs.marginTop || loc.y > size.height - prefs.marginBottom
                guard inHorizontalMargin || inVerticalMargin else { return }
                if session.activeSelectedText != nil {
                    clearSelection()
                    return
                }
                if isFreeScroll {
                    withAnimation(.easeInOut(duration: 0.18)) { session.showChrome.toggle() }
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

    private func contentViewportCurlLayer() -> AnyView {
        let targetIndex = session.curlForward ? min(session.pages.count - 1, session.currentPageIndex + 1) : max(0, session.currentPageIndex - 1)
        return AnyView(
            PureReadMetalCurlCanvasView(
                fullText: session.chapterLayoutText,
                chapterTitle: session.chapterLayoutTitle,
                frontPage: session.pages[session.currentPageIndex],
                backPage: session.pages[targetIndex],
                fraction: session.curlDragFraction,
                anchorY: session.curlAnchorY,
                forward: session.curlForward,
                spec: typographySpec,
                backgroundColor: theme.uiBackgroundColor,
                textColor: theme.uiTextColor,
                insets: contentEdgeInsets,
                highlights: currentChapterInlineHighlights,
                activeSpokenText: activeSpokenSentenceForCurrentChapter,
                isDark: isDarkReadingCanvas,
                focusedParagraphIndex: prefs.focusDimmingEnabled ? session.focusedParagraphIndex : nil,
                entityMarks: session.chapterEntityMarks
            )
        )
    }

    private func contentViewportPaginatedOrScrollLayer(size: CGSize, isFreeScroll: Bool) -> AnyView {
        let isInteractiveDrag = !isFreeScroll && (pageMode == .cover || pageMode == .slide) && abs(session.pageDragOffset) > 0.5
        let adjacentIndex = session.pageDragOffset < 0 ? (session.currentPageIndex + 1) : (session.currentPageIndex - 1)
        let hasAdjacent = session.pages.indices.contains(adjacentIndex)
        let slice = session.pages[session.currentPageIndex]
        let textCanvasWidth = max(60, size.width - prefs.marginLeft - prefs.marginRight)
        let effectiveOriginY = isFreeScroll ? session.autoReadScrollY : slice.originY

        return AnyView(
            ZStack(alignment: .top) {
                // 覆盖向后（左滑）或平滑拖动时，底层的 TextKit 1 像素级邻页快照
                if isInteractiveDrag && hasAdjacent && (pageMode == .slide || session.pageDragOffset < 0) {
                    staticPreviewPage(index: adjacentIndex, size: size)
                        .offset(x: pageMode == .slide ? (session.pageDragOffset + (session.pageDragOffset < 0 ? size.width : -size.width)) : 0)
                }

                // 当前页持久化正文画布（分页态锁偏移精准裁切；滚动/自动阅读态流畅连续滚动）
                VStack(alignment: .leading, spacing: 10) {
                    if isAbnormalShortChapter {
                        abnormalShortBanner
                    }
                    PureReadSelectableTextCanvas(
                        fullText: session.chapterLayoutText,
                        chapterTitle: session.chapterLayoutTitle,
                        pageRange: slice.range,
                        isLastPage: session.currentPageIndex + 1 >= session.pages.count,
                        pageOriginY: effectiveOriginY,
                        pageVisibleHeight: slice.visibleHeight,
                        viewportWidth: textCanvasWidth,
                        spec: typographySpec,
                        textColor: theme.uiTextColor,
                        highlights: currentChapterHighlights,
                        activeSpokenText: activeSpokenSentenceForCurrentChapter,
                        showParagraphPlayButtons: hasAudioOverlayForThisBook && !isFreeScroll,
                        isDark: isDarkReadingCanvas,
                        isScrollMode: pageMode == .scroll,
                        isAutoReading: session.isAutoReading,
                        autoReadPaused: session.autoReadPaused || session.showChrome || session.showTOCDrawer || session.showSettingsSheet || session.activeSelectedText != nil,
                        autoReadSpeed: CGFloat(prefs.autoReadSpeed),
                        focusedParagraphIndex: prefs.focusDimmingEnabled ? session.focusedParagraphIndex : nil,
                        focusDimmingEnabled: prefs.focusDimmingEnabled,
                        canPullPrevious: previousReadableChapterIndex(before: session.currentIndex) != nil,
                        canPullNext: nextReadableChapterIndex(after: session.currentIndex) != nil,
                        selectedText: $session.activeSelectedText,
                        selectedRect: $session.activeSelectedRect,
                        clearSelectionToken: session.clearSelectionToken,
                        scrollToTopToken: session.scrollToTopToken,
                        focusScrollToken: session.focusScrollToken,
                        onTap: { localPoint in
                            guard session.activeSelectedText == nil,
                                  !session.isDraggingPage,
                                  !session.isAnimatingTapTurn,
                                  Date().timeIntervalSince(session.lastDragEndedAt) > 0.22 else {
                                return
                            }
                            if isFreeScroll {
                                withAnimation(.easeInOut(duration: 0.18)) { session.showChrome.toggle() }
                                return
                            }
                            let mapped = CGPoint(
                                x: localPoint.x + prefs.marginLeft,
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
                            handleTapParagraphForFocus(paraIdx: paraIdx, localPoint: localPt, in: size)
                        },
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
                        entityMarks: session.chapterEntityMarks,
                        onTapEntityMention: { entityID in
                            guard !session.showChrome && !session.showTOCDrawer && session.activeSelectedText == nil else { return }
                            session.activeEntityPeekID = entityID
                        },
                        isInteractivePagingEnabled: !isFreeScroll && session.activeSelectedText == nil && !session.showChrome && !session.showTOCDrawer && !session.showSettingsSheet,
                        onPaginatedPanChanged: { dx, startLoc in
                            handleUIKitPaginatedPanChanged(dx: dx, startLocation: startLoc, size: size)
                        },
                        onPaginatedPanEnded: { dx, predictedEndDX in
                            handleUIKitPaginatedPanEnded(dx: dx, predictedEndDX: predictedEndDX, size: size)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                                onEnded: { dx, predictedEndDX in
                                    handleUIKitPaginatedPanEnded(dx: dx, predictedEndDX: predictedEndDX, size: size)
                                }
                            )
                        }
                    }
                }
                .offset(x: isFreeScroll ? 0 : ((pageMode == .cover && session.pageDragOffset > 0 && hasAdjacent) ? 0 : session.pageDragOffset))
                .shadow(
                    color: (!isFreeScroll && pageMode == .cover && session.pageDragOffset < -1) ? Color.black.opacity(0.18) : .clear,
                    radius: 10, x: 4, y: 0
                )

                // 覆盖向前（右滑回上一页）时，上一页从左侧覆入
                if isInteractiveDrag && hasAdjacent && pageMode == .cover && session.pageDragOffset > 0 {
                    staticPreviewPage(index: adjacentIndex, size: size)
                        .offset(x: -size.width + session.pageDragOffset)
                        .shadow(color: Color.black.opacity(0.22), radius: 12, x: 5, y: 0)
                }
            }
            .clipped()
        )
    }

    /// 与主正文 `PureReadSelectableTextCanvas` 共用完全一致的 TextKit 1 `NSLayoutManager` 整章排版渲染邻页位图，携带高亮与暗色状态，彻底消除拖页闪烁。
    @ViewBuilder
    private func staticPreviewPage(index: Int, size: CGSize) -> some View {
        if session.pages.indices.contains(index) {
            let slice = session.pages[index]
            let img = PureReadPaginator.renderPageImage(
                fullText: session.chapterLayoutText,
                chapterTitle: session.chapterLayoutTitle,
                page: slice,
                size: size,
                spec: typographySpec,
                backgroundColor: theme.uiBackgroundColor,
                textColor: theme.uiTextColor,
                insets: contentEdgeInsets,
                highlights: currentChapterInlineHighlights,
                activeSpokenText: activeSpokenSentenceForCurrentChapter,
                isDark: isDarkReadingCanvas,
                focusedParagraphIndex: prefs.focusDimmingEnabled ? slice.firstParagraphIndex : nil,
                entityMarks: session.chapterEntityMarks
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
        guard let pending = session.pendingPageDragCommit else { return }
        pending.workItem.cancel()
        session.pendingPageDragCommit = nil
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            if session.pages.indices.contains(pending.targetIndex) {
                session.currentPageIndex = pending.targetIndex
            }
            session.pageDragOffset = 0
        }
    }

    private func handleUIKitPaginatedPanChanged(dx: CGFloat, startLocation: CGPoint, size: CGSize) {
        flushPendingPageDragCommitIfNeeded()
        if session.paginatedPanStartLocation == nil {
            session.paginatedPanStartLocation = startLocation
        }
        session.curlSettleTask?.cancel()
        session.isDraggingPage = true
        let forward = dx < 0
        if pageMode == .curl3D {
            let canCurlInChapter = forward
                ? (session.currentPageIndex + 1 < session.pages.count)
                : (session.currentPageIndex > 0)
            if canCurlInChapter {
                session.isDraggingCurl = true
                session.curlForward = forward
                let anchorYPoint = (session.paginatedPanStartLocation?.y ?? startLocation.y) + prefs.marginTop
                session.curlAnchorY = min(0.92, max(0.08, anchorYPoint / max(1, size.height)))
                let ratio = abs(dx) / max(1, size.width)
                session.curlDragFraction = min(0.98, max(0.02, ratio))
            } else {
                session.isDraggingCurl = false
            }
        } else if pageMode == .cover || pageMode == .slide {
            let canDragInChapter = forward
                ? (session.currentPageIndex + 1 < session.pages.count)
                : (session.currentPageIndex > 0)
            session.pageDragOffset = canDragInChapter ? dx : (dx * 0.28)
        }
    }

    private func handleUIKitPaginatedPanEnded(dx: CGFloat, predictedEndDX: CGFloat, size: CGSize) {
        session.paginatedPanStartLocation = nil
        session.isDraggingPage = false
        // 无论滑动是否达到翻页阈值，都写入冷却时间戳，彻底阻断“滑动被误判为点击”
        session.lastDragEndedAt = Date()

        let effectiveDX = abs(dx) > 1 ? dx : predictedEndDX
        let forward = effectiveDX < 0
        let shouldFlip: Bool
        if dx == 0 && predictedEndDX == 0 {
            shouldFlip = false
        } else if forward {
            shouldFlip = (dx < -34 || predictedEndDX < -72) && predictedEndDX <= 40
        } else {
            shouldFlip = (dx > 34 || predictedEndDX > 72) && predictedEndDX >= -40
        }

        if pageMode == .curl3D && session.isDraggingCurl {
            let commitCurl = shouldFlip && (forward == session.curlForward)
            settleCurlAnimation(commit: commitCurl, forward: session.curlForward)
            return
        }

        if pageMode == .cover || pageMode == .slide {
            let targetInChapter = forward ? (session.currentPageIndex + 1) : (session.currentPageIndex - 1)
            if shouldFlip && session.pages.indices.contains(targetInChapter) {
                recordPageTurnActivity()
                if hasAudioOverlayForThisBook {
                    session.speechFollowsUserPage = false
                }
                session.lastTurnDelta = forward ? 1 : -1
                withAnimation(.easeOut(duration: 0.18)) {
                    session.pageDragOffset = forward ? -size.width : size.width
                }
                session.pendingPageDragCommit?.workItem.cancel()
                let work = DispatchWorkItem { [session] in
                    session.pendingPageDragCommit = nil
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        if session.pages.indices.contains(targetInChapter) {
                            session.currentPageIndex = targetInChapter
                        }
                        session.pageDragOffset = 0
                    }
                }
                session.pendingPageDragCommit = (targetInChapter, work)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.17, execute: work)
                return
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    session.pageDragOffset = 0
                }
            }
        }

        guard shouldFlip else { return }
        if forward {
            if isAbnormalShortChapter && session.currentPageIndex + 1 >= session.pages.count {
                Task { await goChapter(session.currentIndex + 1) }
            } else {
                turnPage(delta: 1)
            }
        } else {
            turnPage(delta: -1)
        }
    }

    private func settleCurlAnimation(commit: Bool, forward: Bool) {
        session.curlSettleTask?.cancel()
        let start = session.curlDragFraction
        let target: CGFloat = commit ? 1.0 : 0.0
        let steps = 8
        session.curlSettleTask = Task { @MainActor in
            defer {
                session.isDraggingCurl = false
                session.curlDragFraction = 0
            }
            for step in 1...steps {
                if Task.isCancelled { return }
                let t = CGFloat(step) / CGFloat(steps)
                let eased = 1 - pow(1 - t, 2)
                session.curlDragFraction = start + (target - start) * eased
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            if commit {
                recordPageTurnActivity()
                if hasAudioOverlayForThisBook {
                    session.speechFollowsUserPage = false
                }
                let delta = forward ? 1 : -1
                session.lastTurnDelta = delta
                let nextIdx = session.currentPageIndex + delta
                if session.pages.indices.contains(nextIdx) {
                    session.currentPageIndex = nextIdx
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
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                session.quickExplainText = paragraph
                session.showQuickExplain = true
            } label: {
                Label("AI 轻解这段", systemImage: "sparkles")
            }
            Button {
                session.selectedParagraph = paragraph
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
            let matchedEntity = (session.activeWiki != nil && !activeBook.isPrivate)
                ? PureReadEntityMentionMatcher.lookupEntity(
                    matchingSelectedText: picked,
                    wiki: session.activeWiki!,
                    maxChapterIndex: session.currentIndex
                )
                : nil
            let menuHeight: CGFloat = matchedEntity != nil ? 204 : 164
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
                    clearSelection()
                    Task { await saveQuickHighlight(quote: picked, color: color, style: style) }
                },
                onCopy: {
                    UIPasteboard.general.string = picked
                    clearSelection()
                    Toast.show("已复制选中内容")
                },
                onNote: {
                    session.selectedParagraph = picked
                    session.highlightDraftNote = ""
                    session.highlightDraftColor = rememberedHighlightColor
                    session.highlightDraftStyle = rememberedHighlightStyle
                    clearSelection()
                    session.showHighlightSheet = true
                },
                onAIExplain: {
                    session.quickExplainText = picked
                    session.quickExplainMode = .explain
                    clearSelection()
                    session.showQuickExplain = true
                },
                onDictionary: {
                    let term = String(picked.prefix(32))
                    clearSelection()
                    session.dictionaryTerm = term
                },
                onTranslate: {
                    session.quickExplainText = picked
                    session.quickExplainMode = .translate
                    clearSelection()
                    session.showQuickExplain = true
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
                onCancel: {
                    clearSelection()
                },
                matchedEntityLabel: matchedEntity?.label,
                onOpenEntityCard: matchedEntity.map { entity in
                    {
                        clearSelection()
                        session.activeEntityPeekID = entity.entityID
                    }
                }
            )
            .position(x: geo.size.width / 2, y: max(menuHeight / 2 + 16, targetY))
        })
    }

    private func saveQuickHighlight(quote: String, color: HighlightColor, style: HighlightStyle) async {
        let hl = ReadingHighlight(
            bookUrl: activeBook.bookUrl,
            bookName: activeBook.name,
            bookAuthor: activeBook.author,
            chapterIndex: session.currentIndex,
            chapterTitle: currentChapter?.title ?? "第 \(session.currentIndex + 1) 章",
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
        if let existing = session.tocBookmarks.first(where: {
            $0.bookUrl == activeBook.bookUrl && $0.chapterIndex == session.currentIndex
        }) {
            try? await container.libraryStore.deleteBookmark(id: existing.id)
            await reloadTOCHighlights()
            Toast.show("已移除本章书签", minimumBarHeight: session.showChrome ? 176 : 0)
        } else {
            let excerpt: String
            if pageMode.isPaginated, session.pages.indices.contains(session.currentPageIndex) {
                excerpt = String(session.pages[session.currentPageIndex].text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
            } else {
                excerpt = String(session.chapterBody.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
            }
            let bm = PureReadBookmark(
                bookUrl: activeBook.bookUrl,
                bookName: activeBook.name,
                bookAuthor: activeBook.author,
                chapterIndex: session.currentIndex,
                chapterPosition: session.currentPageIndex,
                chapterTitle: currentChapter?.title ?? "第 \(session.currentIndex + 1) 章",
                excerpt: excerpt.isEmpty ? (currentChapter?.title ?? "书签") : excerpt,
                note: ""
            )
            try? await container.libraryStore.upsertBookmark(bm)
            await reloadTOCHighlights()
            Toast.show("已添加书签", minimumBarHeight: session.showChrome ? 176 : 0)
        }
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
        // 脱离跟随时在后台静默加载「朗读章 ± 1」，绝不打断或拉走用户当前浏览的书页！
        let targetChapter = session.chapters[index]
        if let cached = session.prefetchedBodies[index], !cached.isEmpty {
            return (title: targetChapter.title, body: Self.stripImageTokensForTTS(cached))
        }
        if let local = await container.loadCachedOrLocalChapterBody(book: activeBook, chapterIndex: index), !local.isEmpty {
            return (title: targetChapter.title, body: Self.stripImageTokensForTTS(local))
        }
        if !activeBook.isLocal,
           let source = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }),
           let fetched = try? await container.sourceService.fetchChapterContent(chapter: targetChapter, book: activeBook, source: source),
           !fetched.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
            try? await container.chapterCacheStore.saveTemporaryCache(bookUrl: activeBook.bookUrl, chapterIndex: index, content: fetched)
            return (title: targetChapter.title, body: Self.stripImageTokensForTTS(fetched))
        }
        return nil
    }

    private func startSpeakingCurrentChapter(fromExcerpt excerpt: String?) {
        let startChapterIdx = session.currentIndex
        let startChapterTitle = currentChapter?.title ?? activeBook.name
        let fullChapterBody = Self.stripImageTokensForTTS(session.chapterBody)
        let cleanExcerpt: String? = excerpt
            .map { Self.stripImageTokensForTTS($0) }
            .flatMap { $0.isEmpty || $0.hasPrefix("🖼 点击查看插图") ? nil : $0 }
        session.speechFollowsUserPage = true

        Task {
            let engine = container.defaultTTSEngine
            let apiKey: String?
            if let id = engine?.id {
                apiKey = await container.ttsConfigStore.loadAPIKey(forEngineId: id)
            } else {
                apiKey = nil
            }
            container.audioController.onRequestNextChapter = {
                let baseIdx = container.audioController.currentChapterIndex ?? startChapterIdx
                let nextIdx = baseIdx + 1
                guard session.chapters.indices.contains(nextIdx) else { return nil }
                return await loadChapterPayloadForBackgroundSpeech(at: nextIdx, syncReaderIfFollowing: session.speechFollowsUserPage)
            }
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
            Toast.show(
                cleanExcerpt == nil ? "已开始朗读本章" : "已从当前位置开始朗读",
                minimumBarHeight: session.showChrome ? 248 : 0
            )
        }
    }

    // MARK: - 顶部 / 底部菜单栏

    private var chromeOverlay: AnyView {
        AnyView(
            VStack(spacing: 0) {
                chromeTopBar
                // 留出左侧 24pt 给系统/侧边阻尼返回手势
                Color.clear
                    .contentShape(Rectangle())
                    .padding(.leading, 24)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) { session.showChrome = false }
                    }
                if session.isScrubbingSlider {
                    chromeScrubPreviewCard
                }
                chromeBottomBar
            }
        )
    }

    private var chromeTopBar: AnyView {
        let totalCh = max(1, session.chapters.count)
        let wholePct = Int((Double(session.currentIndex + 1) / Double(totalCh) * 100).rounded())
        let isDarkReading = (theme == .slate || theme == .oled || (theme == .system && colorScheme == .dark))

        return AnyView(HStack(spacing: 6) {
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

            if !prefs.showAIFloatingOrb {
                Button {
                    session.aiExcerptDraft = nil
                    session.aiQuestionDraft = nil
                    session.aiStartOnRecap = false
                    session.aiStartOnWiki = false
                    session.showAICompanion = true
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
        })
    }

    private func chromeMoreMenu(isDarkReading: Bool) -> AnyView {
        AnyView(Menu {
            Button { session.showSearchSheet = true } label: {
                Label("搜索正文", systemImage: "magnifyingglass")
            }
            Button {
                session.aiExcerptDraft = nil
                session.aiQuestionDraft = nil
                session.aiStartOnRecap = false
                session.aiStartOnWiki = false
                session.showAICompanion = true
            } label: {
                Label("AI 伴读", systemImage: "sparkles")
            }
            Button {
                session.tocActiveTab = .highlights
                withAnimation(.easeInOut(duration: 0.22)) {
                    session.showChrome = false
                    session.showTOCDrawer = true
                }
            } label: {
                Label("划线与笔记", systemImage: "highlighter")
            }
            Button {
                session.tocActiveTab = .bookmarks
                withAnimation(.easeInOut(duration: 0.22)) {
                    session.showChrome = false
                    session.showTOCDrawer = true
                }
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
                Task { await loadChapter(at: session.currentIndex) }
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
                .frame(width: 34, height: 36)
        })
    }

    private var chromeScrubPreviewCard: AnyView {
        let totalCh = max(1, session.chapters.count)
        let previewIdx = session.scrubbingChapterIndex ?? session.currentIndex
        let previewTitle = session.chapters.indices.contains(previewIdx) ? session.chapters[previewIdx].title : (currentChapter?.title ?? "")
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
        return AnyView(VStack(spacing: 8) {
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
                ) { session.showQuickRateSheet = true }

                speechRowButton(
                    title: timerTitle,
                    subtitle: nil,
                    icon: "timer"
                ) { session.showQuickTimerSheet = true }

                speechRowButton(
                    title: ambientKind == .off ? "氛围" : ambientKind.title,
                    subtitle: nil,
                    icon: ambientKind == .off ? "cloud.rain" : "cloud.rain.fill"
                ) { session.showQuickAmbientSheet = true }

                speechRowButton(
                    title: "沉浸听书",
                    subtitle: nil,
                    icon: "waveform.circle"
                ) { session.showAudioSheet = true }

                speechRowButton(
                    title: "朗读设置",
                    subtitle: nil,
                    icon: "slider.horizontal.3"
                ) { session.showQuickTTSSettingsSheet = true }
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
                    .buttonStyle(.plain)
                }
            }

            chromeBottomProgressSliderRow

            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)

            chromeBottomActionGrid
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        })
    }

    private var chromeBottomProgressSliderRow: AnyView {
        AnyView(
            HStack(spacing: 10) {
                Button {
                    Task { await goChapter(session.currentIndex - 1) }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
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
                        .frame(width: 36, height: 36)
                }
                .disabled(session.currentIndex + 1 >= session.chapters.count)
            }
            .foregroundStyle(ReadingTheme.ink)
        )
    }

    private var chromeBottomActionGrid: AnyView {
        AnyView(
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 0) {
                toolbarButton(title: "目录", icon: "list.bullet") {
                    session.tocActiveTab = .catalog
                    withAnimation(.easeInOut(duration: 0.22)) {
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
                    toolbarButton(title: "AI 伴读", icon: "sparkles") {
                        session.aiExcerptDraft = nil
                        session.aiQuestionDraft = nil
                        session.aiStartOnRecap = false
                        session.aiStartOnWiki = false
                        session.showAICompanion = true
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
                        startSpeakingCurrentChapter(fromExcerpt: currentPageFirstReadableSnippet)
                    }
                }
                .accessibilityIdentifier("reader.audioButton")
                toolbarButton(title: "设置", icon: "gearshape") {
                    session.showChrome = false
                    session.showMoreSettings = false
                    session.showSettingsSheet = true
                }
            }
        )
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

    private var tocDrawerOverlay: AnyView {
        let safeInsets = Self.windowSafeAreaInsets
        return AnyView(
            GeometryReader { geo in
                let drawerWidth: CGFloat = horizontalSizeClass == .regular
                    ? min(420, geo.size.width * 0.52)
                    : geo.size.width * 0.84
                let topInset = max(16, safeInsets.top + 8)
                let bottomInset = max(16, safeInsets.bottom + 8)

                ZStack(alignment: .leading) {
                    Color.black.opacity(max(0.0, 0.36 * (1.0 + Double(session.tocDragOffset / max(1, drawerWidth)))))
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                session.showTOCDrawer = false
                                session.tocDragOffset = 0
                            }
                        }

                    ScrollViewReader { proxy in
                        VStack(spacing: 0) {
                            tocDrawerHeader(topInset: topInset)

                            if session.tocActiveTab == .catalog {
                                tocCatalogTabContent(proxy: proxy)
                            } else if session.tocActiveTab == .bookmarks {
                                tocBookmarksTabContent
                            } else {
                                tocHighlightsTabContent
                            }
                        }
                        .padding(.bottom, bottomInset)
                    }
                    .frame(width: drawerWidth, height: geo.size.height)
                    .background(ReadingTheme.canvas)
                    .clipShape(PureReadTrailingRoundedRect(radius: 18))
                    .shadow(color: .black.opacity(0.16), radius: 18, x: 4, y: 0)
                    .offset(x: min(0, session.tocDragOffset))
                    // 严格水平轴锁定且在书签/划线页停用，避免与左滑删除（swipeActions）冲突
                    .simultaneousGesture(
                        (session.tocActiveTab == .bookmarks || session.tocActiveTab == .highlights) ? nil : DragGesture(minimumDistance: 16)
                            .onChanged { value in
                                let dx = value.translation.width
                                let dy = value.translation.height
                                guard dx < 0, abs(dx) > abs(dy) * 1.5 else { return }
                                session.tocDragOffset = dx
                            }
                            .onEnded { value in
                                let dx = value.translation.width
                                let dy = value.translation.height
                                if dx < 0 && abs(dx) > abs(dy) * 1.4 && (dx < -65 || value.predictedEndTranslation.width < -140) {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        session.showTOCDrawer = false
                                        session.tocDragOffset = 0
                                    }
                                } else {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                        session.tocDragOffset = 0
                                    }
                                }
                            }
                    )
                }
                .ignoresSafeArea(edges: .vertical)
            }
            .ignoresSafeArea(edges: .vertical)
        )
    }

    private func tocDrawerHeader(topInset: CGFloat) -> AnyView {
        AnyView(
            VStack(spacing: 0) {
                // 顶部三标签分栏 + 圆形关闭按钮
                HStack(spacing: 10) {
                    Picker("抽屉标签", selection: $session.tocActiveTab) {
                        ForEach(TOCDrawerTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { session.showTOCDrawer = false }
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
                    Text(activeBook.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("共 \(session.chapters.count) 章")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        )
    }

    private func tocCatalogTabContent(proxy: ScrollViewProxy) -> AnyView {
        AnyView(
            VStack(spacing: 0) {
                // 全宽胶囊搜索栏
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    TextField("搜索章节标题", text: $session.tocSearch)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !session.tocSearch.isEmpty {
                        Button { session.tocSearch = "" } label: {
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
                        proxy.scrollTo(session.currentIndex, anchor: .center)
                    } label: {
                        Label("当前", systemImage: "location")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(ReadingTheme.flatCard, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if let latestIdx = session.chapters.lastIndex(where: { !$0.isVolume }) {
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
                        session.tocReversed.toggle()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ReadingTheme.ink)
                            .frame(width: 30, height: 30)
                            .background(ReadingTheme.flatCard, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(session.tocReversed ? "正序排列" : "倒序排列")

                    Button {
                        session.showDownloadSheet = true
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
                    let isCurrent = chapter.index == session.currentIndex
                    let isRead = session.readIndices.contains(chapter.index)
                    let isDownloaded = session.downloadedIndices.contains(chapter.index)
                    let isCollapsed = session.collapsedVolumeIndices.contains(chapter.index)
                    Button {
                        if chapter.isVolume {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if isCollapsed {
                                    session.collapsedVolumeIndices.remove(chapter.index)
                                } else {
                                    session.collapsedVolumeIndices.insert(chapter.index)
                                }
                            }
                        } else {
                            recordReturnPointIfNeeded(targetChapterIndex: chapter.index)
                            withAnimation(.easeInOut(duration: 0.2)) { session.showTOCDrawer = false }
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
                                Text(chapter.title)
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
                            if !chapter.isVolume {
                                HStack(spacing: 3) {
                                    if isDownloaded {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    Text(isDownloaded ? "已下载" : "可下载")
                                        .font(.caption2)
                                }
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
                                withAnimation(.easeInOut(duration: 0.2)) { session.showTOCDrawer = false }
                                Task {
                                    await loadChapter(at: item.chapterIndex)
                                    if pageMode.isPaginated, session.pages.indices.contains(item.chapterPosition) {
                                        var tx = Transaction()
                                        tx.disablesAnimations = true
                                        withTransaction(tx) { session.currentPageIndex = item.chapterPosition }
                                    }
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
                                withAnimation(.easeInOut(duration: 0.2)) { session.showTOCDrawer = false }
                                Task {
                                    await loadChapter(at: item.chapterIndex)
                                    if pageMode.isPaginated {
                                        let probe = String(item.quote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
                                        if !probe.isEmpty, let pageIdx = session.pages.firstIndex(where: { $0.text.contains(probe) }) {
                                            var tx = Transaction()
                                            tx.disablesAnimations = true
                                            withTransaction(tx) { session.currentPageIndex = pageIdx }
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

    private var tocFilterMenuTitle: String {
        if session.tocReadFilter == .all && session.tocOfflineFilter == .all { return "全部章节" }
        var parts: [String] = []
        if session.tocReadFilter != .all { parts.append(session.tocReadFilter.rawValue) }
        if session.tocOfflineFilter != .all { parts.append(session.tocOfflineFilter.rawValue) }
        return parts.joined(separator: " · ")
    }

    private func reloadTOCHighlights() async {
        let all = (try? await container.highlightStore.allHighlights()) ?? []
        session.tocHighlights = all.filter { $0.bookUrl == activeBook.bookUrl }
        session.tocBookmarks = (try? await container.libraryStore.loadBookmarks(bookUrl: activeBook.bookUrl)) ?? []
    }

    private func recordReturnPointIfNeeded(targetChapterIndex: Int) {
        guard targetChapterIndex != session.currentIndex else { return }
        session.returnPoint = (
            chapterIndex: session.currentIndex,
            title: currentChapter?.title ?? "第 \(session.currentIndex + 1) 章",
            pageIndex: session.currentPageIndex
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
                if q.isEmpty || ch.title.localizedCaseInsensitiveContains(q) {
                    visible.append(ch)
                }
                continue
            }
            if activeVolumeCollapsed && q.isEmpty { continue }
            visible.append(ch)
        }

        var list = session.tocReversed ? Array(visible.reversed()) : visible
        if !q.isEmpty {
            list = list.filter { $0.title.localizedCaseInsensitiveContains(q) }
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
                            withAnimation(.easeInOut(duration: 0.2)) {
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
                                                withAnimation(.easeInOut(duration: 0.2)) {
                                                    session.showSettingsSheet = false
                                                    session.activePreviewSlider = nil
                                                    session.settingsSheetDragOffset = 0
                                                }
                                            } else {
                                                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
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
                        .offset(y: max(0, session.settingsSheetDragOffset))
                    }
                    .animation(.easeInOut(duration: 0.18), value: isPreviewing)

                    PureReadDampedEdgeBackOverlay(
                        enabled: PureReadEdgeBackSettings.isEnabled && !isPreviewing,
                        allowRightEdge: PureReadEdgeBackSettings.allowBothSides
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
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
                        withAnimation(.easeInOut(duration: 0.2)) {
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
                    } label: {
                        Text(PureReadReaderFont.resolve(prefs.readerFontName).displayName)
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
                        withAnimation(.easeInOut(duration: 0.2)) {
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
                        withAnimation(.easeInOut(duration: 0.2)) {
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
                        Picker("字体", selection: $prefs.readerFontName) {
                            ForEach(PureReadReaderFont.allCases) { f in
                                Text(f.displayName).tag(f.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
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
                    Toggle("阅读时保持屏幕常亮", isOn: $prefs.keepScreenOn)
                        .font(.subheadline)
                        .tint(ReadingTheme.toggleTint)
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
                Toggle("顶部返回章首按钮", isOn: $prefs.returnToChapterStart)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                Divider()
                Toggle("音量键翻页", isOn: $prefs.volumeKeyEnabled)
                    .font(.subheadline)
                    .tint(ReadingTheme.toggleTint)
                if prefs.volumeKeyEnabled {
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
                VStack {
                    HStack {
                        TextField("搜索本书内容…", text: $session.ftsQuery)
                            .textFieldStyle(.roundedBorder)
                        Button("搜索") {
                            Task { await runFTSSearch() }
                        }
                        .readingProminentButtonStyle()
                    }
                    .padding()

                    List(session.ftsHits) { hit in
                        Button {
                            recordReturnPointIfNeeded(targetChapterIndex: hit.index)
                            session.showSearchSheet = false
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
                        Button("关闭") { session.showSearchSheet = false }
                    }
                }
            }
            .readingScrollableHalfSheet(fraction: 0.64)
        )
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
                            Task {
                                try? await container.chapterCacheStore.saveTemporaryCache(
                                    bookUrl: activeBook.bookUrl,
                                    chapterIndex: session.currentIndex,
                                    content: cleaned
                                )
                                session.chapterBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
                                repaginate()
                                session.showEditContentSheet = false
                                Toast.show("本章正文已更新")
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
                            let hl = ReadingHighlight(
                                bookUrl: activeBook.bookUrl,
                                bookName: activeBook.name,
                                bookAuthor: activeBook.author,
                                chapterIndex: session.currentIndex,
                                chapterTitle: currentChapter?.title ?? "第 \(session.currentIndex + 1) 章",
                                startOffset: 0,
                                length: quote.count,
                                quote: quote,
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
        if session.showChrome {
            withAnimation(.easeInOut(duration: 0.18)) { session.showChrome = false }
            return
        }
        let nx = location.x / max(1, size.width)
        let ny = location.y / max(1, size.height)
        let action = session.tapZoneConfig.action(at: CGPoint(x: nx, y: ny))
        switch action {
        case .prevPage:
            if pageMode.isPaginated { turnPage(delta: -1) }
            else { withAnimation(.easeInOut(duration: 0.18)) { session.showChrome = true } }
        case .nextPage:
            if pageMode.isPaginated { turnPage(delta: 1) }
            else { withAnimation(.easeInOut(duration: 0.18)) { session.showChrome = true } }
        case .toggleMenu:
            withAnimation(.easeInOut(duration: 0.18)) { session.showChrome.toggle() }
        case .prevChapter:
            if session.currentIndex > 0 { Task { await goChapter(session.currentIndex - 1) } }
        case .nextChapter:
            if session.currentIndex + 1 < session.chapters.count { Task { await goChapter(session.currentIndex + 1) } }
        case .openTOC:
            session.tocActiveTab = .catalog
            withAnimation(.easeInOut(duration: 0.22)) { session.showTOCDrawer = true }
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
    }

    private func turnPage(delta: Int) {
        flushPendingPageDragCommitIfNeeded()
        recordPageTurnActivity()
        if hasAudioOverlayForThisBook {
            session.speechFollowsUserPage = false
        }
        session.lastTurnDelta = delta >= 0 ? 1 : -1
        guard pageMode.isPaginated else {
            if delta > 0 { Task { await goChapter(session.currentIndex + 1) } }
            else if delta < 0 { Task { await goChapter(session.currentIndex - 1) } }
            return
        }
        let target = session.currentPageIndex + delta
        if session.pages.indices.contains(target) {
            if theme == .eink || pageMode == .none || pageMode == .curl3D || session.viewportSize.width <= 40 {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    session.currentPageIndex = target
                    session.pageDragOffset = 0
                }
            } else {
                guard !session.isAnimatingTapTurn else { return }
                session.isAnimatingTapTurn = true
                let width = session.viewportSize.width
                let forward = delta > 0
                session.pageDragOffset = forward ? -1.0 : 1.0
                withAnimation(.easeOut(duration: 0.20)) {
                    session.pageDragOffset = forward ? -width : width
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        session.currentPageIndex = target
                        session.pageDragOffset = 0
                        session.isAnimatingTapTurn = false
                    }
                }
            }
        } else if delta > 0, session.currentIndex + 1 < session.chapters.count {
            Task { await goChapter(session.currentIndex + 1) }
        } else if delta < 0, session.currentIndex > 0 {
            Task { await goChapter(session.currentIndex - 1, landOnLastPage: true) }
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

    private func updateViewport(_ newSize: CGSize) {
        guard newSize.width > 40, newSize.height > 40 else { return }
        let sizeChanged = abs(newSize.width - session.viewportSize.width) > 1 || abs(newSize.height - session.viewportSize.height) > 1
        let needsInitialLayout = session.pages.isEmpty && !session.chapterBody.isEmpty
        guard sizeChanged || needsInitialLayout else { return }
        session.viewportSize = newSize
        if sizeChanged {
            session.prefetchedLayouts.removeAll()
            session.prefetchedLayoutSpecs.removeAll()
        }
        if !session.chapterBody.isEmpty {
            let landLast = session.pendingLandOnLastPage
            session.pendingLandOnLastPage = false
            repaginate(landOnLastPage: landLast)
        }
    }

    private func effectiveContentSize() -> CGSize? {
        guard session.viewportSize.width > 40 && session.viewportSize.height > 40 else { return nil }
        return CGSize(
            width: max(60, session.viewportSize.width - prefs.marginLeft - prefs.marginRight),
            height: max(80, session.viewportSize.height - prefs.marginTop - prefs.marginBottom)
        )
    }

    private func buildChapterLayout(title: String, body: String) -> PureReadChapterLayout? {
        guard let contentSize = effectiveContentSize() else { return nil }
        let convertedBody = zhConvertMode.convert(body)
        let convertedTitle = zhConvertMode.convert(title)
        let formattedBody = convertedBody
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { line -> String in
                guard prefs.paragraphIndent else { return line }
                if line.hasPrefix("\u{3000}") || line.hasPrefix("▎") || line.hasPrefix("[[IMG:") {
                    return line
                }
                return "\u{3000}\u{3000}\(line)"
            }
            .joined(separator: "\n")
        return PureReadPaginator.layoutChapter(
            title: convertedTitle,
            body: formattedBody.isEmpty ? convertedBody : formattedBody,
            spec: typographySpec,
            contentSize: contentSize
        )
    }

    private func applyLayout(_ layout: PureReadChapterLayout, landOnLastPage: Bool) {
        session.pendingPageDragCommit?.workItem.cancel()
        session.pendingPageDragCommit = nil
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            let textChanged = session.chapterLayoutText != layout.fullText
            session.chapterLayoutText = layout.fullText
            session.chapterLayoutTitle = layout.chapterTitle
            session.pages = layout.pages
            if session.pendingJumpToSpokenSegment {
                session.pendingJumpToSpokenSegment = false
                if let target = spokenPageIndex, layout.pages.indices.contains(target) {
                    session.currentPageIndex = target
                } else {
                    session.currentPageIndex = 0
                }
                session.autoReadScrollY = layout.pages.indices.contains(session.currentPageIndex) ? layout.pages[session.currentPageIndex].originY : 0
            } else if let restoredPage = session.pendingInitialPageIndex {
                session.pendingInitialPageIndex = nil
                session.currentPageIndex = min(max(0, restoredPage), max(0, layout.pages.count - 1))
                session.autoReadScrollY = layout.pages.indices.contains(session.currentPageIndex) ? layout.pages[session.currentPageIndex].originY : 0
            } else if landOnLastPage {
                session.currentPageIndex = max(0, layout.pages.count - 1)
                session.autoReadScrollY = layout.pages.indices.contains(session.currentPageIndex) ? layout.pages[session.currentPageIndex].originY : 0
            } else {
                session.currentPageIndex = min(session.currentPageIndex, max(0, layout.pages.count - 1))
                if textChanged {
                    session.autoReadScrollY = 0
                }
            }
            session.focusedParagraphIndex = layout.pages.indices.contains(session.currentPageIndex)
                ? layout.pages[session.currentPageIndex].firstParagraphIndex
                : 0
            session.pageDragOffset = 0
        }
        recomputeChapterEntityMarks()
    }

    private func reloadWikiAndEntityMarks() async {
        guard !activeBook.isPrivate else {
            session.activeWiki = nil
            if !session.chapterEntityMarks.isEmpty {
                session.chapterEntityMarks = []
            }
            return
        }
        let wiki = await container.aiService.loadWiki(bookUrl: activeBook.bookUrl)
        session.activeWiki = wiki
        recomputeChapterEntityMarks()
    }

    private func recomputeChapterEntityMarks() {
        guard prefs.aiEntityLinksEnabled,
              !activeBook.isPrivate,
              !session.chapterLayoutText.isEmpty,
              let wiki = session.activeWiki else {
            if !session.chapterEntityMarks.isEmpty {
                session.chapterEntityMarks = []
            }
            return
        }
        let titlePrefixLen: Int
        if let title = session.chapterLayoutTitle,
           !title.isEmpty,
           session.chapterLayoutText.hasPrefix(title) {
            titlePrefixLen = (title as NSString).length
        } else {
            titlePrefixLen = 0
        }
        let matches = PureReadEntityMentionMatcher.matchEntities(
            in: session.chapterLayoutText,
            wiki: wiki,
            maxChapterIndex: session.currentIndex
        )
        let marks = matches.compactMap { match -> PureReadInlineEntityMark? in
            guard match.range.location >= titlePrefixLen else { return nil }
            return PureReadInlineEntityMark(
                entityID: match.entityID,
                isLore: match.isLore,
                range: match.range
            )
        }
        if session.chapterEntityMarks != marks {
            session.chapterEntityMarks = marks
        }
    }

    private func repaginate(landOnLastPage: Bool = false) {
        guard let layout = buildChapterLayout(title: currentChapter?.title ?? "", body: session.chapterBody) else {
            session.pendingLandOnLastPage = landOnLastPage
            return
        }
        applyLayout(layout, landOnLastPage: landOnLastPage)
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
            suspended: isAnyReaderOverlayPresented,
            invertDirection: prefs.volumeKeyInvert
        )
    }

    private func bootstrap() async {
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
            if activeBook.isLocal {
                session.epubExtras = await container.localBookStore.loadChapterExtras(bookUrl: activeBook.bookUrl)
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
            let initialIdx = min(max(0, activeBook.currentChapterIndex), stored.count - 1)
            session.currentIndex = stored[initialIdx].isVolume
                ? (nextReadableChapterIndex(after: initialIdx) ?? initialIdx)
                : initialIdx
            if activeBook.currentChapterPosition > 0 {
                session.pendingInitialPageIndex = activeBook.currentChapterPosition
            }
            if let prevRead = previousLastReadAt, session.currentIndex > 0 {
                let gap = Date().timeIntervalSince(prevRead)
                if gap > 7 * 86_400 {
                    let hasAPIKey = !(await container.aiService.loadAPIKey())
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty
                    let recapScopes = ["全部已读", "近 3 章", "近 5 章", "近 10 章", "recent3"]
                    let hasCachedRecap = recapScopes.contains {
                        PureReadAICompanionCache.loadRecap(bookUrl: activeBook.bookUrl, scope: $0) != nil
                    }
                    let hasWikiRecap: Bool
                    if hasAPIKey || hasCachedRecap {
                        hasWikiRecap = false
                    } else {
                        let wiki = await container.aiService.loadWiki(bookUrl: activeBook.bookUrl)
                        hasWikiRecap = !wiki.overallRecap.isEmpty
                    }
                    if hasAPIKey || hasCachedRecap || hasWikiRecap {
                        showReentryRecapPill(days: max(7, Int(gap / 86_400)))
                    }
                }
            }
            await refreshOfflineAndReadState()
            await reloadTOCHighlights()
            await reloadWikiAndEntityMarks()
            await loadChapter(at: session.currentIndex)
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

    private func fetchOrReadRawChapter(at index: Int) async throws -> String {
        guard session.chapters.indices.contains(index) else { return "" }
        let chapter = session.chapters[index]
        if let cached = await container.chapterCacheStore.readChapter(bookUrl: activeBook.bookUrl, chapterIndex: index) {
            return cached
        } else if activeBook.isLocal {
            return await container.localBookStore.loadChapterContent(bookUrl: activeBook.bookUrl, chapterIndex: index) ?? ""
        } else if let source = container.sources.first(where: { $0.bookSourceUrl == activeBook.origin }) {
            let nextUrl = session.chapters.indices.contains(index + 1) ? session.chapters[index + 1].url : nil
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

    private func loadChapter(
        at index: Int,
        landOnLastPage: Bool = false,
        countReadingWords: Bool = true
    ) async {
        guard session.chapters.indices.contains(index) else {
            session.isLoading = false
            return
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

        if let memoBody = session.prefetchedBodies[index] {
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
                if let layout = buildChapterLayout(title: chapter.title, body: memoBody) {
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
            return
        }

        if let diskCached = await container.chapterCacheStore.readChapter(bookUrl: activeBook.bookUrl, chapterIndex: index) {
            guard session.loadGeneration == myGen else { return }
            let cleaned = applyReplaceRules(diskCached)
            let finalBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
            session.prefetchedBodies[index] = finalBody
            session.currentIndex = index
            session.chapterBody = finalBody
            if countReadingWords { session.sessionWordsRead += finalBody.count }
            session.currentPageIndex = 0
            if let layout = buildChapterLayout(title: chapter.title, body: finalBody) {
                session.prefetchedLayouts[index] = layout
                session.prefetchedLayoutSpecs[index] = layoutSig
                applyLayout(layout, landOnLastPage: landOnLastPage)
            } else {
                session.pendingLandOnLastPage = landOnLastPage
            }
            session.isLoading = false
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
            return
        } else if activeBook.isLocal {
            let raw = await container.localBookStore.loadChapterContent(bookUrl: activeBook.bookUrl, chapterIndex: index) ?? ""
            guard session.loadGeneration == myGen else { return }
            let cleaned = applyReplaceRules(raw)
            let finalBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
            session.prefetchedBodies[index] = finalBody
            session.currentIndex = index
            session.chapterBody = finalBody
            if countReadingWords { session.sessionWordsRead += finalBody.count }
            session.currentPageIndex = 0
            if let layout = buildChapterLayout(title: chapter.title, body: finalBody) {
                session.prefetchedLayouts[index] = layout
                session.prefetchedLayoutSpecs[index] = layoutSig
                applyLayout(layout, landOnLastPage: landOnLastPage)
            } else {
                session.pendingLandOnLastPage = landOnLastPage
            }
            session.isLoading = false
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
            return
        }

        session.isLoading = true
        session.currentIndex = index
        defer {
            if session.loadGeneration == myGen {
                session.isLoading = false
            }
        }

        do {
            let rawText = try await fetchOrReadRawChapter(at: index)
            guard session.loadGeneration == myGen else { return }
            let cleaned = applyReplaceRules(rawText)
            let finalBody = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
            session.prefetchedBodies[index] = finalBody
            session.chapterBody = finalBody
            if countReadingWords { session.sessionWordsRead += finalBody.count }
            session.currentPageIndex = 0
            if let layout = buildChapterLayout(title: chapter.title, body: finalBody) {
                session.prefetchedLayouts[index] = layout
                session.prefetchedLayoutSpecs[index] = layoutSig
                applyLayout(layout, landOnLastPage: landOnLastPage)
            } else {
                session.pendingLandOnLastPage = landOnLastPage
            }
            persistChapterProgressInBackground(index: index, title: chapter.title)
            scheduleAdjacentPrefetch(around: index)
        } catch {
            guard session.loadGeneration == myGen else { return }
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
        let bookUrl = activeBook.bookUrl
        if let shelfIdx = container.books.firstIndex(where: { $0.bookUrl == bookUrl }) {
            container.books[shelfIdx].currentChapterPosition = max(0, pageIndex)
        }
        Task {
            try? await container.libraryStore.updateReadingProgress(
                bookUrl: bookUrl,
                chapterIndex: index,
                chapterPosition: max(0, pageIndex),
                chapterTitle: title
            )
        }
    }

    private func persistChapterProgressInBackground(index: Int, title: String) {
        let bookUrl = activeBook.bookUrl
        let pagePos = max(0, session.currentPageIndex)
        if let shelfIdx = container.books.firstIndex(where: { $0.bookUrl == bookUrl }) {
            container.books[shelfIdx].currentChapterIndex = index
            container.books[shelfIdx].currentChapterPosition = pagePos
            container.books[shelfIdx].currentChapterTitle = title
            container.books[shelfIdx].lastReadAt = Date()
        }
        session.readIndices.insert(index)
        Task {
            await container.chapterCacheStore.markChapterRead(bookUrl: bookUrl, chapterIndex: index)
            try? await container.libraryStore.updateReadingProgress(
                bookUrl: bookUrl,
                chapterIndex: index,
                chapterPosition: pagePos,
                chapterTitle: title
            )
            await refreshOfflineAndReadState()
        }
    }

    private func scheduleAdjacentPrefetch(around anchorIndex: Int) {
        session.prefetchTask?.cancel()
        guard prefs.prefetchChapterCount > 0 else { return }
        let now = Date()
        let recentTurns = session.recentTurnTimestamps.filter { now.timeIntervalSince($0) <= 12 }.count
        let configuredAhead = min(10, prefs.prefetchChapterCount)
        let dynamicAhead = recentTurns >= 4 ? min(10, configuredAhead + 1) : configuredAhead
        let effectiveAhead = container.isOnWiFi ? dynamicAhead : min(1, configuredAhead)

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
        let immediateLayoutTargets = Set(targets.prefix(2))
        let layoutSig = currentLayoutCacheSignature
        let keepRadius = max(6, effectiveAhead + 2)

        session.prefetchTask = Task {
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
                    let cleaned = applyReplaceRules(raw)
                    bodyText = cleaned.isEmpty ? "（本章暂无正文内容）" : cleaned
                    session.prefetchedBodies[targetIdx] = bodyText
                } else {
                    continue
                }
                let needsLayout = immediateLayoutTargets.contains(targetIdx)
                    && (session.prefetchedLayouts[targetIdx] == nil || session.prefetchedLayoutSpecs[targetIdx] != layoutSig)
                if needsLayout {
                    let chTitle = session.chapters[targetIdx].title
                    if let layout = buildChapterLayout(title: chTitle, body: bodyText) {
                        session.prefetchedLayouts[targetIdx] = layout
                        session.prefetchedLayoutSpecs[targetIdx] = layoutSig
                    }
                }
            }
        }
    }

    private func refreshOfflineAndReadState() async {
        session.readIndices = await container.chapterCacheStore.readIndices(bookUrl: activeBook.bookUrl)
        session.downloadedIndices = await container.chapterCacheStore.downloadedIndices(bookUrl: activeBook.bookUrl)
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
        guard !q.isEmpty else { session.ftsHits = []; return }
        if let urls = try? await container.libraryStore.fts.searchChapterURLs(
            bookUrl: activeBook.bookUrl,
            query: q,
            limit: 40,
            maxChapterIndex: session.currentIndex,
            orderByRelevance: true
        ) {
            let urlSet = Set(urls)
            session.ftsHits = session.chapters.filter { urlSet.contains($0.url) }
        }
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
            .animation(.easeOut(duration: 0.14), value: hint)
        )
    }

    private func scrollChapterEndPill(nextIndex: Int) -> AnyView {
        let nextTitle = session.chapters.indices.contains(nextIndex) ? session.chapters[nextIndex].title : "下一章"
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
        AnyView(
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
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
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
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
        Task {
            if let data = await container.localBookStore.loadBookImageData(bookUrl: expectedBookUrl, filename: filename),
               let img = UIImage(data: data) {
                guard !Task.isCancelled,
                      activeBook.bookUrl == expectedBookUrl,
                      session.currentIndex == expectedChapterIndex else { return }
                session.lightboxImage = img
                session.lightboxCaption = cleanAlt
                withAnimation(.easeInOut(duration: 0.2)) {
                    session.showLightbox = true
                }
            } else {
                guard !Task.isCancelled,
                      activeBook.bookUrl == expectedBookUrl,
                      session.currentIndex == expectedChapterIndex else { return }
                Toast.show("插图文件缺失或无法显示", kind: .warning)
            }
        }
    }

    private func footnoteBubbleOverlay(footnote: PureReadEPUBFootnote) -> AnyView {
        AnyView(
            ZStack {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.16)) {
                            session.activeFootnote = nil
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
                                withAnimation(.easeOut(duration: 0.16)) {
                                    session.activeFootnote = nil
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

        withAnimation(.easeOut(duration: 0.2)) {
            session.lastAppliedReplaceRule = rule
        }
        session.undoReplaceDismissTask?.cancel()
        session.undoReplaceDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard !Task.isCancelled else { return }
            if session.lastAppliedReplaceRule?.id == rule.id {
                withAnimation(.easeInOut(duration: 0.2)) {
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
                        withAnimation(.easeOut(duration: 0.16)) {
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

    private func showReentryRecapPill(days: Int) {
        withAnimation(.easeOut(duration: 0.22)) {
            session.reentryGapDays = days
        }
        session.reentryDismissTask?.cancel()
        session.reentryDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.22)) {
                session.reentryGapDays = nil
            }
        }
    }

    private func reentryRecapBanner(days: Int) -> AnyView {
        AnyView(
            VStack {
                HStack(spacing: 4) {
                    Button {
                        session.reentryDismissTask?.cancel()
                        session.reentryGapDays = nil
                        session.aiExcerptDraft = nil
                        session.aiQuestionDraft = nil
                        session.aiStartOnRecap = true
                        session.aiStartOnWiki = false
                        session.showAICompanion = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.coral)
                            Text("距离上次阅读已过 \(days) 天 · 回顾前情")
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
                        withAnimation(.easeOut(duration: 0.16)) {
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

    private func aiBackgroundNoticeBanner(_ notice: PureReadAIBackgroundNotice) -> AnyView {
        let trimmedPreview = notice.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return AnyView(
            VStack {
                HStack(spacing: 4) {
                    Button {
                        session.aiExcerptDraft = nil
                        session.aiQuestionDraft = nil
                        session.aiStartOnRecap = notice.openOnRecap
                        session.aiStartOnWiki = false
                        container.dismissAIBackgroundNotice()
                        if session.showChrome {
                            withAnimation(.easeInOut(duration: 0.16)) { session.showChrome = false }
                        }
                        session.showAICompanion = true
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(notice.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(theme.textColor)
                                    .lineLimit(1)
                                if !trimmedPreview.isEmpty {
                                    Text(trimmedPreview)
                                        .font(.caption2)
                                        .foregroundStyle(theme.textColor.opacity(0.68))
                                        .lineLimit(1)
                                }
                            }
                        }
                        .padding(.leading, 14)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            container.dismissAIBackgroundNotice()
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(theme.textColor.opacity(0.55))
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭 AI 完成提示")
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
                .padding(.horizontal, 16)
                .padding(.top, prefs.showHeader ? 42 : 14)
                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityIdentifier("reader.aiBackgroundNoticeBanner")
        )
    }
}
