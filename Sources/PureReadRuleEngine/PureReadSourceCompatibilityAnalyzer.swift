import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadModels
#endif

/// 书源在 PureRead（iOS / JavaScriptCore）中的兼容能力分级。
public enum PureReadSourceCompatibilityTier: String, Codable, Equatable, Hashable, Sendable {
    case fullySupported
    case requiresWebView
    case requiresLogin
    case unsupportedRhinoJVM
}

/// 书源静态兼容能力分析报告（用于书源详情提示、导入预检与健康诊断归因）。
public struct PureReadSourceCompatibilityReport: Equatable, Hashable, Sendable {
    public let tier: PureReadSourceCompatibilityTier
    public let usesWebView: Bool
    public let hasLoginUI: Bool
    public let hasWebLoginURL: Bool
    public let hasJSLoginScript: Bool
    public let usesRhinoJVM: Bool
    public let rhinoSymbols: [String]
    public let badges: [String]
    public let summaryText: String

    public init(
        tier: PureReadSourceCompatibilityTier,
        usesWebView: Bool,
        hasLoginUI: Bool,
        hasWebLoginURL: Bool,
        hasJSLoginScript: Bool,
        usesRhinoJVM: Bool,
        rhinoSymbols: [String],
        badges: [String],
        summaryText: String
    ) {
        self.tier = tier
        self.usesWebView = usesWebView
        self.hasLoginUI = hasLoginUI
        self.hasWebLoginURL = hasWebLoginURL
        self.hasJSLoginScript = hasJSLoginScript
        self.usesRhinoJVM = usesRhinoJVM
        self.rhinoSymbols = rhinoSymbols
        self.badges = badges
        self.summaryText = summaryText
    }

    public var requiresAuth: Bool {
        hasLoginUI || hasWebLoginURL || hasJSLoginScript
    }
}

/// 书源兼容能力分析器：静态识别 WebView 渲染需求、登录态需求与 Android Rhino JVM 专有扩展依赖。
public enum PureReadSourceCompatibilityAnalyzer {
    private static let rhinoPattern = try? NSRegularExpression(
        pattern: #"\b(Packages\.[A-Za-z0-9_$.]+|JavaImporter|javax\.[A-Za-z0-9_$.]+|java\.(?:lang|util|io|net|security|math|text)\.[A-Za-z0-9_$.]+|android\.[A-Za-z0-9_$.]+|okhttp3\.[A-Za-z0-9_$.]+|cn\.hutool\.[A-Za-z0-9_$.]+|com\.google\.(?:gson|common)\.[A-Za-z0-9_$.]+)\b"#,
        options: []
    )

    public static func analyze(_ source: PureReadBookSource) -> PureReadSourceCompatibilityReport {
        var allTexts: [String] = []
        let topFields: [String?] = [
            source.searchUrl, source.exploreUrl, source.header,
            source.jsLib, source.loginUrl, source.loginCheckJs,
            source.extraFields["loginUi"]?.stringValue
        ]
        allTexts.append(contentsOf: topFields.compactMap { $0 })

        if let rs = source.ruleSearch {
            allTexts.append(contentsOf: [rs.bookList, rs.name, rs.author, rs.kind, rs.wordCount, rs.lastChapter, rs.intro, rs.coverUrl, rs.bookUrl].compactMap { $0 })
        }
        if let re = source.ruleExplore {
            allTexts.append(contentsOf: [re.bookList, re.name, re.author, re.kind, re.wordCount, re.lastChapter, re.intro, re.coverUrl, re.bookUrl].compactMap { $0 })
        }
        if let rbi = source.ruleBookInfo {
            allTexts.append(contentsOf: [rbi.initializeRule, rbi.name, rbi.author, rbi.kind, rbi.wordCount, rbi.lastChapter, rbi.intro, rbi.coverUrl, rbi.tocUrl].compactMap { $0 })
        }
        if let rt = source.ruleToc {
            allTexts.append(contentsOf: [rt.chapterList, rt.chapterName, rt.chapterUrl, rt.isVolume, rt.nextTocUrl, rt.formatJs].compactMap { $0 })
        }
        if let rc = source.ruleContent {
            allTexts.append(contentsOf: [rc.content, rc.title, rc.nextContentUrl, rc.replaceRegex, rc.sourceRegex, rc.webJs].compactMap { $0 })
        }

        let joined = allTexts.joined(separator: "\n")
        let lower = joined.lowercased()

        // 1. 检测 Android Rhino JVM 专有调用（注：`org.jsoup.Jsoup` 已在 PureRead 原生桥接，不计入不兼容）
        var rhinoSet = Set<String>()
        if let regex = rhinoPattern {
            let range = NSRange(joined.startIndex..., in: joined)
            for match in regex.matches(in: joined, range: range) {
                if let r = Range(match.range(at: 1), in: joined) {
                    rhinoSet.insert(String(joined[r]))
                }
            }
        }
        let rhinoSymbols = rhinoSet.sorted()
        let usesRhinoJVM = !rhinoSymbols.isEmpty

        // 2. 检测 WebView 渲染需求
        let usesWebView = lower.contains("webview")
            || !(source.ruleContent?.webJs?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(source.ruleContent?.sourceRegex?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        // 3. 检测登录需求
        let hasLoginUI = !(source.extraFields["loginUi"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasWebLoginURL = PureReadSourceAuthStore.webLoginURL(for: source) != nil
        let hasJSLoginScript = PureReadSourceAuthStore.isJSLoginScript(source.loginUrl)

        var badges: [String] = []
        if usesRhinoJVM {
            badges.append("含 Android Rhino 扩展")
        }
        if usesWebView {
            badges.append("需 WebView 渲染")
        }
        if hasLoginUI {
            badges.append("支持表单登录")
        } else if hasWebLoginURL || hasJSLoginScript {
            badges.append("需网页/脚本登录")
        }

        let tier: PureReadSourceCompatibilityTier
        let summaryText: String
        if usesRhinoJVM {
            tier = .unsupportedRhinoJVM
            let sample = rhinoSymbols.prefix(2).joined(separator: ", ")
            summaryText = "依赖 Android Rhino JVM 扩展（\(sample)），iOS/JavaScriptCore 暂不支持"
        } else if hasLoginUI || hasWebLoginURL || hasJSLoginScript {
            tier = .requiresLogin
            summaryText = hasLoginUI
                ? "支持表单/Token 登录，可在书源详情页填写凭证后使用"
                : "需登录或 Cookie 验证后方可正常拉取完整内容"
        } else if usesWebView {
            tier = .requiresWebView
            summaryText = "依赖 WebView 动态渲染或过盾，将通过离屏 WebView 自动加载"
        } else {
            tier = .fullySupported
            summaryText = "原生规则引擎完整兼容"
        }

        return PureReadSourceCompatibilityReport(
            tier: tier,
            usesWebView: usesWebView,
            hasLoginUI: hasLoginUI,
            hasWebLoginURL: hasWebLoginURL,
            hasJSLoginScript: hasJSLoginScript,
            usesRhinoJVM: usesRhinoJVM,
            rhinoSymbols: rhinoSymbols,
            badges: badges,
            summaryText: summaryText
        )
    }
}
