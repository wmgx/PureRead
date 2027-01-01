import CoreText
import PureReadFoundation
import PureReadNetwork
import PureReadTTS
import SwiftUI
import UIKit

/// 阅读翻页模式：覆盖、平滑、滚动、仿真 3D、无动画。
enum PureReadPageMode: String, CaseIterable, Identifiable, Sendable {
    case cover = "覆盖"
    case slide = "平滑"
    case scroll = "滚动"
    case curl3D = "仿真 3D"
    case none = "无动画"

    var id: String { rawValue }
    var isPaginated: Bool { self != .scroll }
}

/// 阅读器可选内置字体族（搭配 `PureReadFontManager` 同时支持 iOS 按需下载系统汉字字体与用户导入 `.ttf/.otf` 字体）。
enum PureReadReaderFont: String, CaseIterable, Identifiable, Sendable {
    case system = ""
    case pingFang = "PingFangSC-Regular"
    case songti = "Songti SC"
    case kaiti = "Kaiti SC"
    case heiti = "Heiti SC"
    case yuanti = "Yuanti SC"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "系统默认"
        case .pingFang: return "苹方"
        case .songti: return "宋体"
        case .kaiti: return "楷体"
        case .heiti: return "黑体"
        case .yuanti: return "圆体"
        }
    }

    private var candidatePostScriptAndFamilyNames: [String] {
        switch self {
        case .system: return []
        case .pingFang: return ["PingFangSC-Regular", "PingFang SC"]
        case .songti: return ["STSongti-SC-Regular", "Songti SC", "HiraMinProN-W3"]
        case .kaiti: return ["STKaitiSC-Regular", "Kaiti SC"]
        case .heiti: return ["STHeitiSC-Light", "Heiti SC", "PingFangSC-Medium"]
        case .yuanti: return ["STYuanti-SC-Regular", "Yuanti SC"]
        }
    }

    func uiFont(size: CGFloat, bold: Bool = false) -> UIFont {
        if self == .system {
            return bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
        }
        if let resolved = PureReadFontManager.shared.resolveFont(
            candidates: candidatePostScriptAndFamilyNames,
            downloadFamilyName: rawValue,
            size: size,
            bold: bold
        ) {
            return resolved
        }
        return bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
    }

    static func resolve(_ raw: String) -> PureReadReaderFont {
        PureReadReaderFont(rawValue: raw) ?? .system
    }

    static func displayName(for rawFontName: String) -> String {
        if let preset = PureReadReaderFont(rawValue: rawFontName) {
            return preset.displayName
        }
        if let custom = PureReadFontManager.shared.customFonts.first(where: { $0.postScriptName == rawFontName }) {
            return custom.displayName
        }
        return rawFontName.isEmpty ? PureReadReaderFont.system.displayName : rawFontName
    }

    static func makeUIFont(rawFontName: String, size: CGFloat, weightMode: Int) -> UIFont {
        let isBold = weightMode > 0
        if let preset = PureReadReaderFont(rawValue: rawFontName) {
            if weightMode < 0 && preset == .system {
                return UIFont.systemFont(ofSize: size, weight: .light)
            }
            return preset.uiFont(size: size, bold: isBold)
        }
        if let custom = PureReadFontManager.shared.resolveFont(
            candidates: [rawFontName],
            downloadFamilyName: nil,
            size: size,
            bold: isBold
        ) {
            return custom
        }
        return isBold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
    }
}

struct PureReadCustomFontItem: Codable, Hashable, Identifiable, Sendable {
    var id: String { postScriptName }
    let postScriptName: String
    let displayName: String
    let fileName: String
}

/// 阅读器字体管理器：
/// 1. 自动按需请求 iOS 可下载中文字体（宋体 / 楷体 / 圆体等），下载完成后广播刷新排版；
/// 2. 管理用户导入的 `.ttf` / `.otf` / `.ttc` 自定义字体（落盘 `Application Support/PureRead/Fonts` 并自动注册进程级 CoreText 字体）。
final class PureReadFontManager: @unchecked Sendable {
    static let shared = PureReadFontManager()
    static let fontsDidChangeNotification = Notification.Name("PureReadFontsDidChangeNotification")
    private static let storageKey = "pureread.customFontsJSON.v1"

    private let lock = NSLock()
    private var requestedSystemFamilies: Set<String> = []
    private var storedCustomFonts: [PureReadCustomFontItem] = []

    let fontsDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PureRead/Fonts", isDirectory: true)
    }()

    private init() {
        reloadAndRegisterSavedFonts()
    }

    var customFonts: [PureReadCustomFontItem] {
        lock.lock()
        defer { lock.unlock() }
        return storedCustomFonts
    }

    func reloadAndRegisterSavedFonts() {
        let fm = FileManager.default
        try? fm.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
        var loaded: [PureReadCustomFontItem] = []
        if let raw = UserDefaults.standard.string(forKey: Self.storageKey),
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([PureReadCustomFontItem].self, from: data) {
            for item in decoded {
                let fileURL = fontsDirectory.appendingPathComponent(item.fileName)
                guard fm.fileExists(atPath: fileURL.path) else { continue }
                CTFontManagerRegisterFontsForURL(fileURL as CFURL, .process, nil)
                loaded.append(item)
            }
        }
        lock.lock()
        storedCustomFonts = loaded
        lock.unlock()
    }

    @discardableResult
    func importFontFile(from sourceURL: URL) throws -> PureReadCustomFontItem {
        let data = try PureReadLocalBookStore.readCoordinatedData(from: sourceURL)
        let ext = sourceURL.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext), !data.isEmpty else {
            throw NSError(domain: "PureReadFontManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "仅支持 .ttf / .otf / .ttc 字体文件"])
        }
        let fm = FileManager.default
        try fm.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
        let safeFileName = "\(UUID().uuidString.prefix(8))-\(sourceURL.lastPathComponent)"
        let destURL = fontsDirectory.appendingPathComponent(safeFileName)
        try data.write(to: destURL, options: .atomic)

        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(destURL as CFURL) as? [CTFontDescriptor],
              let firstDesc = descriptors.first,
              let psName = CTFontDescriptorCopyAttribute(firstDesc, kCTFontNameAttribute) as? String,
              !psName.isEmpty else {
            try? fm.removeItem(at: destURL)
            throw NSError(domain: "PureReadFontManager", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法识别该字体文件的有效字形表"])
        }

        CTFontManagerRegisterFontsForURL(destURL as CFURL, .process, nil)
        let display = (CTFontDescriptorCopyAttribute(firstDesc, kCTFontDisplayNameAttribute) as? String)
            ?? (CTFontDescriptorCopyAttribute(firstDesc, kCTFontFamilyNameAttribute) as? String)
            ?? sourceURL.deletingPathExtension().lastPathComponent
        let item = PureReadCustomFontItem(postScriptName: psName, displayName: display, fileName: safeFileName)

        lock.lock()
        if let oldIdx = storedCustomFonts.firstIndex(where: { $0.postScriptName == psName }) {
            let oldURL = fontsDirectory.appendingPathComponent(storedCustomFonts[oldIdx].fileName)
            CTFontManagerUnregisterFontsForURL(oldURL as CFURL, .process, nil)
            try? fm.removeItem(at: oldURL)
            storedCustomFonts[oldIdx] = item
        } else {
            storedCustomFonts.append(item)
        }
        let snapshot = storedCustomFonts
        lock.unlock()
        persistCustomFonts(snapshot)

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.fontsDidChangeNotification, object: nil)
        }
        return item
    }

    func deleteCustomFont(postScriptName: String) {
        lock.lock()
        guard let idx = storedCustomFonts.firstIndex(where: { $0.postScriptName == postScriptName }) else {
            lock.unlock()
            return
        }
        let removed = storedCustomFonts.remove(at: idx)
        let snapshot = storedCustomFonts
        lock.unlock()

        let fileURL = fontsDirectory.appendingPathComponent(removed.fileName)
        CTFontManagerUnregisterFontsForURL(fileURL as CFURL, .process, nil)
        try? FileManager.default.removeItem(at: fileURL)
        persistCustomFonts(snapshot)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.fontsDidChangeNotification, object: nil)
        }
    }

    private func persistCustomFonts(_ items: [PureReadCustomFontItem]) {
        if let data = try? JSONEncoder().encode(items),
           let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: Self.storageKey)
        }
    }

    func resolveFont(
        candidates: [String],
        downloadFamilyName: String?,
        size: CGFloat,
        bold: Bool
    ) -> UIFont? {
        for name in candidates where !name.isEmpty {
            if let direct = UIFont(name: name, size: size) {
                if bold, let boldDesc = direct.fontDescriptor.withSymbolicTraits(.traitBold) {
                    return UIFont(descriptor: boldDesc, size: size)
                }
                return direct
            }
            let familyNames = UIFont.fontNames(forFamilyName: name)
            if let firstInFamily = familyNames.first, let familyFont = UIFont(name: firstInFamily, size: size) {
                if bold, let boldDesc = familyFont.fontDescriptor.withSymbolicTraits(.traitBold) {
                    return UIFont(descriptor: boldDesc, size: size)
                }
                return familyFont
            }
        }
        if let family = downloadFamilyName, !family.isEmpty {
            requestSystemFontDownloadIfNeeded(familyName: family)
        }
        return nil
    }

    private func requestSystemFontDownloadIfNeeded(familyName: String) {
        lock.lock()
        let shouldStart = requestedSystemFamilies.insert(familyName).inserted
        lock.unlock()
        guard shouldStart else { return }

        let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: familyName]
        let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
        let descs = [desc] as CFArray
        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(descs, nil) { state, _ in
            if state == .didFinish {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.fontsDidChangeNotification, object: familyName)
                }
            }
            return true
        }
    }
}

/// 阅读器正文内联插图缓存（支持本地 EPUB/DOCX `images/` 零延迟内联缩略图与在线章节 `http(s)://` 异步下载刷新）。
final class PureReadInlineImageCache: @unchecked Sendable {
    static let shared = PureReadInlineImageCache()
    static let didLoadImageNotification = Notification.Name("PureReadInlineImageDidLoadNotification")

    private let memoryCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 96
        c.totalCostLimit = 36 * 1024 * 1024
        return c
    }()
    private let lock = NSLock()
    private var activeLocalImagesDir: URL?
    private var activeBookKey: String = ""
    private var inFlightRemoteTokens: Set<String> = []
    private let remoteDiskDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("PureReadInlineImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {}

    func setActiveLocalBook(bookUrl: String, imagesDirectory: URL?) {
        lock.lock()
        activeBookKey = bookUrl
        activeLocalImagesDir = imagesDirectory
        lock.unlock()
    }

    func resolveInlineImage(token: String, maxPixelDimension: CGFloat = 960) -> UIImage? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let isRemote = lower.hasPrefix("http://") || lower.hasPrefix("https://")

        lock.lock()
        let bookKey = activeBookKey
        let localDir = activeLocalImagesDir
        lock.unlock()

        let cacheKey = (isRemote ? "remote|\(trimmed)" : "local|\(bookKey)|\(trimmed)") as NSString
        if let hit = memoryCache.object(forKey: cacheKey) {
            return hit
        }

        if isRemote {
            let diskFile = remoteDiskURL(for: trimmed)
            if FileManager.default.fileExists(atPath: diskFile.path),
               let img = Self.downsample(at: diskFile, maxPixel: maxPixelDimension) {
                let cost = Int(img.size.width * img.size.height * 4)
                memoryCache.setObject(img, forKey: cacheKey, cost: max(1, cost))
                return img
            }
            prefetchRemoteIfNeeded(urlString: trimmed)
            return nil
        } else if let localDir {
            let safeName = (trimmed as NSString).lastPathComponent
            let fileURL = localDir.appendingPathComponent(safeName)
            if FileManager.default.fileExists(atPath: fileURL.path),
               let img = Self.downsample(at: fileURL, maxPixel: maxPixelDimension) {
                let cost = Int(img.size.width * img.size.height * 4)
                memoryCache.setObject(img, forKey: cacheKey, cost: max(1, cost))
                return img
            }
        }
        return nil
    }

    func loadFullResolutionImage(token: String) async -> UIImage? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            let diskFile = remoteDiskURL(for: trimmed)
            if let data = try? Data(contentsOf: diskFile), let img = UIImage(data: data) {
                return img
            }
            guard let url = URL(string: trimmed),
                  let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let img = UIImage(data: data) else {
                return nil
            }
            try? data.write(to: diskFile, options: .atomic)
            return img
        }
        guard let localDir = currentLocalImagesDir() else { return nil }
        let fileURL = localDir.appendingPathComponent((trimmed as NSString).lastPathComponent)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return UIImage(data: data)
    }

    private func currentLocalImagesDir() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return activeLocalImagesDir
    }

    private func finishInFlightRemote(_ urlString: String) {
        lock.lock()
        inFlightRemoteTokens.remove(urlString)
        lock.unlock()
    }

    private func remoteDiskURL(for urlString: String) -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in urlString.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return remoteDiskDir.appendingPathComponent("img-\(String(hash, radix: 16)).bin")
    }

    private func prefetchRemoteIfNeeded(urlString: String) {
        lock.lock()
        let inserted = inFlightRemoteTokens.insert(urlString).inserted
        lock.unlock()
        guard inserted, let url = URL(string: urlString) else { return }

        let diskFile = remoteDiskURL(for: urlString)
        Task.detached(priority: .utility) { [weak self] in
            defer {
                self?.finishInFlightRemote(urlString)
            }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue(PureReadURLSessionTransport.Options.defaultMobileBrowserUserAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  !data.isEmpty,
                  UIImage(data: data) != nil else {
                return
            }
            try? data.write(to: diskFile, options: .atomic)
            await MainActor.run {
                NotificationCenter.default.post(name: PureReadInlineImageCache.didLoadImageNotification, object: urlString)
            }
        }
    }

    private static func downsample(at url: URL, maxPixel: CGFloat) -> UIImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts) else {
            return UIImage(contentsOfFile: url.path)
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(240, Int(maxPixel))
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(contentsOfFile: url.path)
    }
}

/// 简繁转换模式（自动保护 `[[IMG:...]]` 插图标记与 `[注N]` 脚注标记不被误转）。
enum PureReadChineseConvertMode: String, CaseIterable, Identifiable, Sendable {
    case original = "原文"
    case simplified = "转简体"
    case traditional = "转繁体"

    var id: String { rawValue }

    private static let protectedTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:[^\]]+\]\]|\[注\d+\]"#)

    func convert(_ text: String) -> String {
        let transformName: CFString
        switch self {
        case .original: return text
        case .simplified: transformName = "Traditional-Simplified" as CFString
        case .traditional: transformName = "Simplified-Traditional" as CFString
        }
        guard !text.isEmpty else { return text }

        func transformPlain(_ segment: String) -> String {
            guard !segment.isEmpty else { return segment }
            let mutable = NSMutableString(string: segment)
            CFStringTransform(mutable, nil, transformName, false)
            return mutable as String
        }

        if (text.contains("[[IMG:") || text.contains("[注")), let regex = Self.protectedTokenRegex {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var result = ""
                result.reserveCapacity(text.count)
                var cursor = 0
                for match in matches {
                    if match.range.location > cursor {
                        let segment = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                        result += transformPlain(segment)
                    }
                    result += ns.substring(with: match.range)
                    cursor = NSMaxRange(match.range)
                }
                if cursor < ns.length {
                    result += transformPlain(ns.substring(from: cursor))
                }
                return result
            }
        }
        return transformPlain(text)
    }
}

/// 统一排版规格（分页、主正文 UITextView、跟手拖页快照、3D 卷页四端严格共用，彻底消除首帧与翻页行距/段距跳变）。
struct PureReadTypographySpec: Hashable, Sendable {
    var fontSize: CGFloat = 19
    var fontName: String = ""
    /// -1 细体，0 正常，1 粗体
    var fontWeightMode: Int = 0
    var lineSpacing: CGFloat = 10
    var paragraphSpacing: CGFloat = 12
    var letterSpacing: CGFloat = 0
    var justified: Bool = true
    var cjkAutoSpacing: Bool = true
    /// 0 关闭，1 实线，2 虚线
    var underlineMode: Int = 0
    /// 0 左对齐，1 居中，2 隐藏
    var titleMode: Int = 0
    var titleFontDelta: CGFloat = 4
    var titleTopSpacing: CGFloat = 0
    var titleBottomSpacing: CGFloat = 20
    var inlineImageMaxWidth: CGFloat = 280
    var inlineImageMaxHeight: CGFloat = 250

    var signature: String {
        "\(fontName)|\(fontWeightMode)|\(Int(fontSize * 10))|\(Int(lineSpacing * 10))|\(Int(paragraphSpacing * 10))|\(Int(letterSpacing * 10))|\(justified)|\(cjkAutoSpacing)|\(underlineMode)|\(titleMode)|\(Int(titleFontDelta * 10))|\(Int(titleTopSpacing * 10))|\(Int(titleBottomSpacing * 10))|\(Int(inlineImageMaxWidth))|\(Int(inlineImageMaxHeight))"
    }

    func bodyUIFont() -> UIFont {
        PureReadReaderFont.makeUIFont(rawFontName: fontName, size: fontSize, weightMode: fontWeightMode)
    }

    func titleUIFont() -> UIFont {
        PureReadReaderFont.makeUIFont(rawFontName: fontName, size: max(12, fontSize + titleFontDelta), weightMode: 1)
    }
}

extension NSAttributedString.Key {
    static let pureReadFootnoteLabel = NSAttributedString.Key("PureReadFootnoteLabel")
    static let pureReadImageFilename = NSAttributedString.Key("PureReadImageFilename")
    static let pureReadImageAlt = NSAttributedString.Key("PureReadImageAlt")
    static let pureReadListeningParagraph = NSAttributedString.Key("PureReadListeningParagraph")
    /// 原位展开原文的左侧淡竖线颜色（同组多段连续绘制）。
    static let pureReadExpandedRailColor = NSAttributedString.Key("PureReadExpandedRailColor")
    /// 原位展开原文左侧竖线对应的可点击收起段号。
    static let pureReadListeningRailParagraph = NSAttributedString.Key("PureReadListeningRailParagraph")
    /// 折叠态「已略过 N 段」两侧极细分隔线颜色。
    static let pureReadSkippedDividerColor = NSAttributedString.Key("PureReadSkippedDividerColor")
}

/// 正文中的精读 / 精听段落标记：阅读与听书共用一套展示逻辑（单段/多段合并 AI 简述与连续略过折叠条）。
struct PureReadListeningParagraph: Hashable {
    enum Kind: Hashable {
        case brief(text: String, span: Int)
        case briefExpandedContinuation(isLast: Bool, span: Int)
        case skippedFolded(count: Int)
        case skippedExpandedContinuation(isLast: Bool, count: Int)
        /// 略过的段落不占行，只在上一段末尾留「⋯N」。以 `tailKey(after:)` 为键，不影响上一段自身的标记。
        case skippedTail(count: Int)
    }

    /// 段尾略过标记的字典键：负数，与正文段号互不冲突。
    static func tailKey(after paragraph: Int) -> Int { -paragraph - 1 }
    /// 标记所在的显示段号。
    static func hostParagraph(of key: Int) -> Int { key < 0 ? -key - 1 : key }

    private static let markerRegex = try? NSRegularExpression(
        pattern: #"[ \t]*(?:收起[^\n▴]{0,12}▴|(?:已略[过過]|[简簡]述)?[ \d]{0,8}段? ?▾|⋯\u2060?\d+)(?=[ \t\n]|$)"#
    )

    /// 去掉排版时加在段尾的标记，供朗读定位、选字、书签和 AI 取用正文。
    static func strippingMarkers(_ text: String) -> String {
        guard text.contains("⋯") || text.contains("▾") || text.contains("▴"), let regex = markerRegex else { return text }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: ""
        )
    }

    let kind: Kind
    /// 对应去插图后原文的段号（0-based），用于定位与补听。
    let sourceParagraph: Int
    /// 所属折叠/简述分组的首段原文段号，用于从组内任意段落快捷收起整组。
    let groupStartParagraph: Int
    /// 听书模式下对应的首朗读片段下标；纯阅读模式为 nil。
    let segment: Int?
    let expanded: Bool

    init(
        kind: Kind,
        sourceParagraph: Int,
        groupStartParagraph: Int? = nil,
        segment: Int?,
        expanded: Bool
    ) {
        self.kind = kind
        self.sourceParagraph = sourceParagraph
        self.groupStartParagraph = groupStartParagraph ?? sourceParagraph
        self.segment = segment
        self.expanded = expanded
    }

    var brief: String? {
        if case .brief(let text, _) = kind { return text }
        return nil
    }

    var isCollapsedSkip: Bool {
        if case .skippedFolded = kind { return !expanded }
        return false
    }

    /// 当前段落是否处于展开态分组的末尾段（用于在段尾缀轻量「收起 ▴」并截断竖线）。
    var isLastInExpandedGroup: Bool {
        switch kind {
        case .brief(_, let span):
            return expanded && span <= 1
        case .briefExpandedContinuation(let isLast, _):
            return isLast
        case .skippedFolded(let count):
            return expanded && count <= 1
        case .skippedExpandedContinuation(let isLast, _):
            return isLast
        case .skippedTail:
            return false
        }
    }

    var label: String {
        switch kind {
        case .brief(_, let span):
            if expanded {
                return span > 1 ? "" : "收起 ▴"
            } else {
                return span > 1 ? "\(span)段▾" : "简述▾"
            }
        case .briefExpandedContinuation(let isLast, _):
            guard isLast else { return "" }
            return "收起 ▴"
        case .skippedFolded(let count):
            if expanded {
                return count > 1 ? "" : "收起 ▴"
            } else {
                return "已略过 \(count) 段 ▾"
            }
        case .skippedExpandedContinuation(let isLast, _):
            guard isLast else { return "" }
            return "收起 ▴"
        case .skippedTail(let count):
            return "⋯\u{2060}\(count)" // 词连接符，避免“⋯”与数字被拆到两行
        }
    }

    /// 匹配段尾极轻角标（兼容简繁转换与中英文自动间距）。
    func matchedBadgeSuffix(in line: String) -> String? {
        let expected = label
        guard !expected.isEmpty else { return nil }
        if line.hasSuffix(expected) { return expected }
        let marker: Character = expanded ? "▴" : "▾"
        guard let endIdx = line.lastIndex(of: marker) else { return nil }
        let targetNonWS = expected.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        guard targetNonWS > 0 else { return nil }
        var count = 0
        var startIdx = endIdx
        var cursor = endIdx
        while true {
            let ch = line[cursor]
            let scalars = ch.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            if scalars > 0 {
                count += scalars
                startIdx = cursor
                if count >= targetNonWS { break }
            }
            if cursor == line.startIndex { break }
            cursor = line.index(before: cursor)
        }
        guard count == targetNonWS else { return nil }
        return String(line[startIdx...endIdx])
    }
}

/// 正文中已识别实体（人物 / 势力 / 器物 / 设定）的非重排虚线下划线标记（UTF-16 `NSRange` 坐标与整章 `fullText` 一致）。
struct PureReadInlineEntityMark: Hashable, Sendable {
    let entityID: String
    let isLore: Bool
    let range: NSRange
}

/// 非重排实体虚线下划线 `NSLayoutManager`：
/// 在 `drawBackground` 阶段紧贴字符行底绘制 1pt 圆帽虚线，绝不改动 `textStorage`，零重排、零行高跳动；
/// 同时服务于主正文 `UITextView` 与离屏分页/3D 卷页快照。
final class PureReadEntityUnderlineLayoutManager: NSLayoutManager {
    private var entityMarks: [PureReadInlineEntityMark] = []
    var hasEntityMarks: Bool { !entityMarks.isEmpty }
    private var underlineColor: UIColor = UIColor.label.withAlphaComponent(0.38)
    private var loreUnderlineColor: UIColor = PureReadEntityUnderlineLayoutManager.derivedLoreColor(
        from: UIColor.label.withAlphaComponent(0.38)
    )
    private var lastColorKey: String = ""

    func updateEntityMarks(_ marks: [PureReadInlineEntityMark], color: UIColor) {
        let colorKey = PureReadPaginator.rgbaCacheKey(color)
        guard marks != entityMarks || colorKey != lastColorKey else { return }
        entityMarks = marks
        underlineColor = color
        loreUnderlineColor = Self.derivedLoreColor(from: color)
        lastColorKey = colorKey
        if let storage = textStorage, storage.length > 0 {
            invalidateDisplay(forCharacterRange: NSRange(location: 0, length: storage.length))
        }
    }

    func entityID(atCharacterIndex charIndex: Int) -> String? {
        guard charIndex >= 0, !entityMarks.isEmpty else { return nil }
        for mark in entityMarks {
            if mark.range.location != NSNotFound,
               mark.range.length > 0,
               NSLocationInRange(charIndex, mark.range) {
                return mark.entityID
            }
        }
        return nil
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard glyphsToShow.length > 0,
              let storage = textStorage,
              storage.length > 0,
              let ctx = UIGraphicsGetCurrentContext() else {
            return
        }

        let visibleCharRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard visibleCharRange.location != NSNotFound, visibleCharRange.length > 0 else { return }
        let visibleEnd = NSMaxRange(visibleCharRange)
        let totalGlyphs = numberOfGlyphs
        guard totalGlyphs > 0 else { return }

        // 1. 实体提及圆点虚线下划线
        if !entityMarks.isEmpty {
            var savedState = false
            for mark in entityMarks {
                guard mark.range.location != NSNotFound, mark.range.length > 0 else { continue }
                let clampedLoc = max(0, min(mark.range.location, storage.length))
                let clampedEnd = max(clampedLoc, min(NSMaxRange(mark.range), storage.length))
                guard clampedEnd > clampedLoc else { continue }
                guard clampedEnd > visibleCharRange.location && clampedLoc < visibleEnd else { continue }

                let intersectLoc = max(clampedLoc, visibleCharRange.location)
                let intersectEnd = min(clampedEnd, visibleEnd)
                let safeCharRange = NSRange(location: intersectLoc, length: intersectEnd - intersectLoc)
                guard safeCharRange.length > 0 else { continue }

                let markGlyphRange = glyphRange(forCharacterRange: safeCharRange, actualCharacterRange: nil)
                guard markGlyphRange.location != NSNotFound,
                      markGlyphRange.length > 0,
                      NSMaxRange(markGlyphRange) <= totalGlyphs else {
                    continue
                }
                guard let container = textContainer(forGlyphAt: markGlyphRange.location, effectiveRange: nil) ?? textContainers.first else {
                    continue
                }

                if !savedState {
                    ctx.saveGState()
                    ctx.setLineWidth(1.0)
                    ctx.setLineCap(.round)
                    ctx.setLineDash(phase: 0, lengths: [1.5, 2.5])
                    savedState = true
                }

                let fontLineH = (storage.attribute(.font, at: clampedLoc, effectiveRange: nil) as? UIFont)?.lineHeight
                var strokeColor = mark.isLore ? loreUnderlineColor : underlineColor
                if let fg = storage.attribute(.foregroundColor, at: clampedLoc, effectiveRange: nil) as? UIColor {
                    let fgAlpha = fg.cgColor.alpha
                    if fgAlpha < 0.8 {
                        strokeColor = strokeColor.withAlphaComponent(strokeColor.cgColor.alpha * max(0.35, fgAlpha))
                    }
                }
                ctx.setStrokeColor(strokeColor.cgColor)

                enumerateEnclosingRects(
                    forGlyphRange: markGlyphRange,
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                    in: container
                ) { rect, _ in
                    guard rect.width > 1, rect.height > 1 else { return }
                    let lineH = fontLineH.map { min(rect.height, $0) } ?? rect.height
                    // 下移到字形下方留出间隙，避免被汉字笔画遮挡；不超出本行矩形。
                    let y = origin.y + rect.minY + min(lineH + 2.5, rect.height - 0.5)
                    let x1 = origin.x + rect.minX + 0.5
                    let x2 = origin.x + rect.maxX - 0.5
                    guard x2 > x1 else { return }
                    ctx.move(to: CGPoint(x: x1, y: y))
                    ctx.addLine(to: CGPoint(x: x2, y: y))
                    ctx.strokePath()
                }
            }

            if savedState {
                ctx.restoreGState()
            }
        }

        // 2. 原位展开原文左侧连续淡竖线
        storage.enumerateAttribute(.pureReadExpandedRailColor, in: visibleCharRange, options: []) { value, runRange, _ in
            guard let color = value as? UIColor, runRange.length > 0 else { return }
            var effectiveRange = runRange
            let nsStr = storage.string as NSString
            while effectiveRange.length > 0 {
                let lastChar = nsStr.character(at: NSMaxRange(effectiveRange) - 1)
                if lastChar == 0x0A || lastChar == 0x0D {
                    effectiveRange.length -= 1
                } else {
                    break
                }
            }
            guard effectiveRange.length > 0 else { return }
            let runGlyphRange = glyphRange(forCharacterRange: effectiveRange, actualCharacterRange: nil)
            guard runGlyphRange.location != NSNotFound,
                  runGlyphRange.length > 0,
                  NSMaxRange(runGlyphRange) <= totalGlyphs else {
                return
            }

            let firstRect = lineFragmentUsedRect(forGlyphAt: runGlyphRange.location, effectiveRange: nil)
            let lastGlyph = max(runGlyphRange.location, NSMaxRange(runGlyphRange) - 1)
            let lastRect = lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            let yTop = origin.y + firstRect.minY + 3.0
            let yBottom = origin.y + lastRect.maxY - 3.0
            guard yBottom > yTop + 2 else { return }

            let railX = origin.x + 2.0
            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2.0)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: railX, y: yTop))
            ctx.addLine(to: CGPoint(x: railX, y: yBottom))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 3. 折叠态「已略过 N 段 ▾」两侧极细书页分隔线
        storage.enumerateAttribute(.pureReadSkippedDividerColor, in: visibleCharRange, options: []) { value, runRange, _ in
            guard let color = value as? UIColor, runRange.length > 0 else { return }
            let runGlyphRange = glyphRange(forCharacterRange: runRange, actualCharacterRange: nil)
            guard runGlyphRange.location != NSNotFound,
                  runGlyphRange.length > 0,
                  NSMaxRange(runGlyphRange) <= totalGlyphs,
                  let container = textContainer(forGlyphAt: runGlyphRange.location, effectiveRange: nil) ?? textContainers.first else {
                return
            }

            let usedRect = lineFragmentUsedRect(forGlyphAt: runGlyphRange.location, effectiveRange: nil)
            guard usedRect.width > 4, usedRect.height > 1 else { return }
            let midY = round(origin.y + usedRect.midY) + 0.25
            let gap: CGFloat = 10
            let ruleLen: CGFloat = 26
            let leftEnd = origin.x + usedRect.minX - gap
            let leftStart = max(origin.x + 8, leftEnd - ruleLen)
            let rightStart = origin.x + usedRect.maxX + gap
            let rightEnd = min(origin.x + container.size.width - 8, rightStart + ruleLen)

            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(0.5)
            ctx.setLineCap(.round)
            if leftEnd - leftStart >= 6 {
                ctx.move(to: CGPoint(x: leftStart, y: midY))
                ctx.addLine(to: CGPoint(x: leftEnd, y: midY))
            }
            if rightEnd - rightStart >= 6 {
                ctx.move(to: CGPoint(x: rightStart, y: midY))
                ctx.addLine(to: CGPoint(x: rightEnd, y: midY))
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private static func derivedLoreColor(from base: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if !base.getRed(&r, green: &g, blue: &b, alpha: &a) {
            var w: CGFloat = 0
            if base.getWhite(&w, alpha: &a) {
                r = w; g = w; b = w
            } else {
                return base
            }
        }
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        let warmR: CGFloat = luminance > 0.5 ? 0.88 : 0.62
        let warmG: CGFloat = luminance > 0.5 ? 0.72 : 0.44
        let warmB: CGFloat = luminance > 0.5 ? 0.44 : 0.18
        let blend: CGFloat = 0.35
        return UIColor(
            red: r * (1 - blend) + warmR * blend,
            green: g * (1 - blend) + warmG * blend,
            blue: b * (1 - blend) + warmB * blend,
            alpha: min(1.0, a + 0.04)
        )
    }
}

/// 单个分页片段（保存 TextKit 1 `NSLayoutManager` 精确行框垂直窗口，确保分页、正文视图与快照 100% 像素一致）。
struct PureReadPageSlice: Identifiable, Hashable, Sendable {
    let index: Int
    let range: NSRange
    let text: String
    let originY: CGFloat
    let visibleHeight: CGFloat
    var firstParagraphIndex: Int = 0
    var lastParagraphIndex: Int = 0
    var id: Int { index }
}

/// 整章排版结果（保留原始输入与排版后的真实可见文本，确保插图渲染与 UTF-16 偏移坐标严格对齐）。
struct PureReadChapterLayout: Sendable {
    /// 保留 `[[IMG:filename|alt]]` 原始标记的排版输入（仅供 `buildAttributedString` 渲染插图胶囊）。
    let rawText: String
    /// 与 `NSLayoutManager` / `UITextView.textStorage` 及 `PureReadPageSlice.range` 完全一致的 UTF-16 可见文本。
    let fullText: String
    let chapterTitle: String?
    let pages: [PureReadPageSlice]
}

@MainActor
final class PureReadPreviewLayout {
    weak var liveView: UITextView? {
        didSet {
            if liveView !== oldValue { liveInput = nil }
        }
    }
    var liveInput: NSAttributedString? {
        didSet { liveKey = nil }
    }

    fileprivate struct Key: Equatable {
        let chapterTextKey: Int
        let size: CGSize
        let spec: PureReadTypographySpec
        let foreground: UIColor
        let isDark: Bool
        let highlights: [PureReadInlineHighlight]
        let spokenText: String?
        let spokenAnchor: PureReadSpokenAnchor?
        let focusedParagraph: Int?
        let entityMarks: [PureReadInlineEntityMark]
        let listeningHash: Int
    }

    fileprivate var measurement: (
        key: Key,
        view: UITextView,
        container: NSTextContainer,
        storage: NSTextStorage
    )?
    fileprivate var liveKey: Key?
    var liveSnapshot: (key: NSString, image: UIImage)?
}

/// 基于 TextKit 1 (`NSLayoutManager`) 的单引擎精确分页与渲染器：
/// 分页表、主正文 `UITextView`、跟手拖页快照与 3D 卷页全部共用同一套 `NSLayoutManager` 整章排版，彻底杜绝行距/段距/两端对齐跳变。
enum PureReadPaginator {
    private static let imageTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:([^|\]]+)(?:\|([^\]]*))?\]\]"#)
    private static let footnoteMarkerRegex = try? NSRegularExpression(pattern: #"\[注\d+\]"#)
    private static let protectedTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:[^\]]+\]\]|\[注\d+\]"#)

    @MainActor
    private static let snapshotCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    static func chapterTextKey(_ text: String, title: String?) -> Int {
        var hasher = Hasher()
        var text = text
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        hasher.combine(title)
        return hasher.finalize()
    }

    /// 纯文本预处理（简繁转换 + 段落首行缩进 + 中英数字混排间距），可安全在后台线程执行，避免阻塞主线程与导航推入转场。
    static func prepareChapterText(
        title: String,
        body: String,
        convertMode: PureReadChineseConvertMode,
        paragraphIndent: Bool,
        cjkAutoSpacing: Bool
    ) -> (title: String, body: String) {
        let convertedBody = convertMode.convert(body)
        let convertedTitle = convertMode.convert(title)
        let hasCodeFence = convertedBody.contains("```")
        let formattedBody: String
        if hasCodeFence {
            var outLines: [String] = []
            var inCodeBlock = false
            for rawLine in convertedBody.components(separatedBy: .newlines) {
                let trimmedAll = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedAll.hasPrefix("```") {
                    if inCodeBlock {
                        outLines.append("```")
                        inCodeBlock = false
                    } else {
                        outLines.append(trimmedAll)
                        inCodeBlock = true
                    }
                    continue
                }
                if inCodeBlock {
                    // 保留代码块内的缩进与空行，不施加中文首行缩进
                    let rightTrimmed = rawLine.replacingOccurrences(of: #"[ \t\r]+$"#, with: "", options: .regularExpression)
                    outLines.append(rightTrimmed)
                } else {
                    guard !trimmedAll.isEmpty else { continue }
                    if paragraphIndent && !trimmedAll.hasPrefix("\u{3000}") && !trimmedAll.hasPrefix("▎") && !trimmedAll.hasPrefix("[[IMG:") {
                        outLines.append("\u{3000}\u{3000}\(trimmedAll)")
                    } else {
                        outLines.append(trimmedAll)
                    }
                }
            }
            formattedBody = outLines.joined(separator: "\n")
        } else {
            formattedBody = convertedBody
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { line -> String in
                    guard paragraphIndent else { return line }
                    if line.hasPrefix("\u{3000}") || line.hasPrefix("▎") || line.hasPrefix("[[IMG:") {
                        return line
                    }
                    return "\u{3000}\u{3000}\(line)"
                }
                .joined(separator: "\n")
        }
        let baseBody = formattedBody.isEmpty ? convertedBody : formattedBody
        let spacedBody = cjkAutoSpacing ? applyCJKAutoSpacing(baseBody) : baseBody
        return (convertedTitle, spacedBody)
    }

    /// 在中英文与数字边界自动插入轻量间距（保护 EPUB `[[IMG:...]]`、`[注N]` 与围栏代码块不被改写）。
    static func applyCJKAutoSpacing(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var protectedRanges: [NSRange] = []
        if text.contains("```") {
            protectedRanges.append(contentsOf: PureReadCodeHighlighter.findFencedCodeBlocks(in: text).map(\.fullRange))
        }
        if (text.contains("[[IMG:") || text.contains("[注")), let regex = protectedTokenRegex {
            let ns = text as NSString
            protectedRanges.append(contentsOf: regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range))
        }
        if !protectedRanges.isEmpty {
            let ns = text as NSString
            protectedRanges.sort { $0.location < $1.location }
            var merged: [NSRange] = []
            for r in protectedRanges {
                if let last = merged.last, r.location <= NSMaxRange(last) {
                    let end = max(NSMaxRange(last), NSMaxRange(r))
                    merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
                } else {
                    merged.append(r)
                }
            }
            var result = ""
            result.reserveCapacity(text.count + text.count / 16)
            var cursor = 0
            for range in merged {
                if range.location > cursor {
                    let segment = ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
                    result += applyCJKAutoSpacingPlain(segment)
                }
                result += ns.substring(with: range)
                cursor = NSMaxRange(range)
            }
            if cursor < ns.length {
                result += applyCJKAutoSpacingPlain(ns.substring(from: cursor))
            }
            return result
        }
        return applyCJKAutoSpacingPlain(text)
    }

    private static func applyCJKAutoSpacingPlain(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let scalars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count + scalars.count / 16)
        func isCJK(_ s: UnicodeScalar) -> Bool {
            (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
        }
        func isLatinOrDigit(_ s: UnicodeScalar) -> Bool {
            (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
        }
        for i in scalars.indices {
            let cur = scalars[i]
            if i > 0 {
                let prev = scalars[i - 1]
                if (isCJK(prev) && isLatinOrDigit(cur)) || (isLatinOrDigit(prev) && isCJK(cur)) {
                    out.append(" ")
                }
            }
            out.append(cur)
        }
        return String(out)
    }

    /// 返回按换行切分的 UTF-16 段落范围数组（用于逐段聚光灯与段落点击定位）。
    static func paragraphRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        let total = ns.length
        guard total > 0 else { return [] }
        var ranges: [NSRange] = []
        var cursor = 0
        while cursor < total {
            let para = ns.paragraphRange(for: NSRange(location: cursor, length: 0))
            guard para.length > 0 else { break }
            ranges.append(para)
            cursor = NSMaxRange(para)
        }
        return ranges
    }

    /// 在整章正文内精确定位当前朗读句与所属切片的 UTF-16 范围：
    /// 先结合 `progressHint` 锁定最接近当前进度的所属段/切片，再在其内部定位当前句，
    /// 彻底避免短句（如“好。”、“怎么了？”）在整章内多次出现时高亮错位或误跳页。
    static func findSpokenRange(
        in nsText: NSString,
        anchor: PureReadSpokenAnchor?,
        fallbackText: String? = nil
    ) -> (sentenceRange: NSRange, segmentRange: NSRange?)? {
        let totalLen = nsText.length
        guard totalLen > 0 else { return nil }
        let fullScope = NSRange(location: 0, length: totalLen)

        if let anchor {
            let sentenceRaw = anchor.sentenceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let segmentRaw = anchor.segmentText.trimmingCharacters(in: .whitespacesAndNewlines)
            let preferredChapterLoc = Int(anchor.progressHint * Double(totalLen))

            var locatedSegment: NSRange? = nil
            if !segmentRaw.isEmpty {
                locatedSegment = closestOccurrence(of: segmentRaw, in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc)
                    ?? closestOccurrence(of: applyCJKAutoSpacing(segmentRaw), in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc)
                if locatedSegment == nil && segmentRaw.count >= 6 {
                    let probe = String(segmentRaw.prefix(min(18, segmentRaw.count)))
                    if let approx = closestOccurrence(of: probe, in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc)
                        ?? closestOccurrence(of: applyCJKAutoSpacing(probe), in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc) {
                        let extendLen = min(totalLen - approx.location, max(approx.length, (segmentRaw as NSString).length + 4))
                        locatedSegment = NSRange(location: approx.location, length: extendLen)
                    }
                }
            }

            if !sentenceRaw.isEmpty {
                if let segRange = locatedSegment {
                    let preferredInSeg = segRange.location + min(segRange.length, anchor.sentenceUTF16OffsetInSegment)
                    if let exact = closestOccurrence(of: sentenceRaw, in: nsText, scope: segRange, preferredLocation: preferredInSeg)
                        ?? closestOccurrence(of: applyCJKAutoSpacing(sentenceRaw), in: nsText, scope: segRange, preferredLocation: preferredInSeg) {
                        return (exact, segRange)
                    }
                    if sentenceRaw.count >= 4 {
                        let probe = String(sentenceRaw.prefix(min(14, sentenceRaw.count)))
                        if let approx = closestOccurrence(of: probe, in: nsText, scope: segRange, preferredLocation: preferredInSeg)
                            ?? closestOccurrence(of: applyCJKAutoSpacing(probe), in: nsText, scope: segRange, preferredLocation: preferredInSeg) {
                            let maxLen = NSMaxRange(segRange) - approx.location
                            let extendLen = min(maxLen, max(approx.length, (sentenceRaw as NSString).length))
                            return (NSRange(location: approx.location, length: extendLen), segRange)
                        }
                    }
                    return (segRange, segRange)
                }

                if let direct = closestOccurrence(of: sentenceRaw, in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc)
                    ?? closestOccurrence(of: applyCJKAutoSpacing(sentenceRaw), in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc) {
                    return (direct, nil)
                }
                if sentenceRaw.count >= 4 {
                    let probe = String(sentenceRaw.prefix(min(14, sentenceRaw.count)))
                    if let approx = closestOccurrence(of: probe, in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc)
                        ?? closestOccurrence(of: applyCJKAutoSpacing(probe), in: nsText, scope: fullScope, preferredLocation: preferredChapterLoc) {
                        let extendLen = min(totalLen - approx.location, max(approx.length, (sentenceRaw as NSString).length))
                        return (NSRange(location: approx.location, length: extendLen), nil)
                    }
                }
            } else if let segRange = locatedSegment {
                return (segRange, segRange)
            }
        }

        if let spokenRaw = fallbackText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !spokenRaw.isEmpty {
            let directRange = nsText.range(of: spokenRaw, options: [])
            if directRange.location != NSNotFound, directRange.length > 0 {
                return (directRange, nil)
            }
            let spacedRange = nsText.range(of: applyCJKAutoSpacing(spokenRaw), options: [])
            if spacedRange.location != NSNotFound, spacedRange.length > 0 {
                return (spacedRange, nil)
            }
            let probe = String(spokenRaw.prefix(min(18, spokenRaw.count)))
            if probe.count >= 4 {
                let approx = nsText.range(of: probe, options: [])
                if approx.location != NSNotFound {
                    let extendLen = min(totalLen - approx.location, max(approx.length, (spokenRaw as NSString).length))
                    return (NSRange(location: approx.location, length: extendLen), nil)
                }
            }
        }
        return nil
    }

    private static func closestOccurrence(
        of needle: String,
        in nsText: NSString,
        scope: NSRange,
        preferredLocation: Int
    ) -> NSRange? {
        guard !needle.isEmpty, scope.location >= 0, NSMaxRange(scope) <= nsText.length, scope.length > 0 else {
            return nil
        }
        var best: NSRange? = nil
        var bestDist = Int.max
        let scopeEnd = NSMaxRange(scope)
        var cursor = scope.location
        while cursor < scopeEnd {
            let search = NSRange(location: cursor, length: scopeEnd - cursor)
            let found = nsText.range(of: needle, options: [], range: search)
            guard found.location != NSNotFound, found.length > 0 else { break }
            let dist = abs(found.location - preferredLocation)
            if dist < bestDist {
                bestDist = dist
                best = found
                if dist == 0 { break }
            }
            cursor = found.location + max(1, found.length)
        }
        return best
    }

    /// 唯一规范的富文本构造器（分页器、UITextView、跟手拖页与 3D 卷页全部共用）。
    static func buildAttributedString(
        text: String,
        chapterTitle: String? = nil,
        spec: PureReadTypographySpec,
        textColor: UIColor,
        highlights: [PureReadInlineHighlight] = [],
        activeSpokenText: String? = nil,
        activeSpokenAnchor: PureReadSpokenAnchor? = nil,
        isDark: Bool = false,
        focusedParagraphIndex: Int? = nil,
        listeningParagraphs: [Int: PureReadListeningParagraph] = [:]
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spec.lineSpacing
        style.paragraphSpacing = spec.paragraphSpacing
        style.alignment = spec.justified ? .justified : .left
        style.lineBreakMode = .byWordWrapping

        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: spec.bodyUIFont(),
            .foregroundColor: textColor,
            .paragraphStyle: style
        ]
        if abs(spec.letterSpacing) > 0.05 {
            baseAttrs[.kern] = spec.letterSpacing
        }
        if spec.underlineMode == 1 {
            baseAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            baseAttrs[.underlineColor] = textColor.withAlphaComponent(0.32)
        } else if spec.underlineMode == 2 {
            baseAttrs[.underlineStyle] = (NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue)
            baseAttrs[.underlineColor] = textColor.withAlphaComponent(0.36)
        }

        let attributed = NSMutableAttributedString(string: text, attributes: baseAttrs)

        // 1. EPUB / DOCX / 在线章节插图标记 [[IMG:filenameOrURL|alt]] -> 已就绪时内联渲染 NSTextAttachment 缩略图（点击可全屏缩放），远程未就绪时回退胶囊
        if text.contains("[[IMG:"), let imgRegex = imageTokenRegex {
            let rawNS = attributed.string as NSString
            let matches = imgRegex.matches(in: attributed.string, range: NSRange(location: 0, length: rawNS.length))
            let imgTint = isDark
                ? UIColor(red: 0.62, green: 0.78, blue: 0.98, alpha: 1.0)
                : UIColor(red: 0.15, green: 0.43, blue: 0.75, alpha: 1.0)
            let imgBg = textColor.withAlphaComponent(isDark ? 0.14 : 0.07)
            let imgFont = UIFont.systemFont(ofSize: max(12, spec.fontSize - 2), weight: .medium)
            let captionFont = UIFont.systemFont(ofSize: max(11, spec.fontSize - 4), weight: .regular)
            let imgParaStyle = NSMutableParagraphStyle()
            imgParaStyle.lineSpacing = max(4, spec.lineSpacing * 0.6)
            imgParaStyle.paragraphSpacingBefore = 6
            imgParaStyle.paragraphSpacing = max(10, spec.paragraphSpacing)
            imgParaStyle.alignment = .center
            imgParaStyle.firstLineHeadIndent = 0
            imgParaStyle.headIndent = 0

            let maxW = max(120, spec.inlineImageMaxWidth)
            let maxH = max(100, spec.inlineImageMaxHeight)

            for match in matches.reversed() {
                let filenameRange = match.range(at: 1)
                guard filenameRange.location != NSNotFound else { continue }
                let filename = rawNS.substring(with: filenameRange).trimmingCharacters(in: .whitespacesAndNewlines)
                let altRange = match.range(at: 2)
                let alt: String
                if altRange.location != NSNotFound, altRange.length > 0 {
                    alt = rawNS.substring(with: altRange).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    alt = ""
                }

                if let uiImage = PureReadInlineImageCache.shared.resolveInlineImage(token: filename),
                   uiImage.size.width > 1, uiImage.size.height > 1 {
                    let scale = min(1.0, min(maxW / uiImage.size.width, maxH / uiImage.size.height))
                    let drawW = max(48, floor(uiImage.size.width * scale))
                    let drawH = max(36, floor(uiImage.size.height * scale))
                    let attachment = NSTextAttachment()
                    attachment.image = uiImage
                    attachment.bounds = CGRect(x: 0, y: 0, width: drawW, height: drawH)

                    let inlinePiece = NSMutableAttributedString(attachment: attachment)
                    inlinePiece.addAttributes([
                        .paragraphStyle: imgParaStyle,
                        .underlineStyle: 0,
                        .pureReadImageFilename: filename,
                        .pureReadImageAlt: alt
                    ], range: NSRange(location: 0, length: inlinePiece.length))

                    if !alt.isEmpty {
                        let altLine = NSAttributedString(
                            string: "\n\(alt)",
                            attributes: [
                                .font: captionFont,
                                .foregroundColor: textColor.withAlphaComponent(0.62),
                                .paragraphStyle: imgParaStyle,
                                .underlineStyle: 0,
                                .pureReadImageFilename: filename,
                                .pureReadImageAlt: alt
                            ]
                        )
                        inlinePiece.append(altLine)
                    }
                    attributed.replaceCharacters(in: match.range, with: inlinePiece)
                } else {
                    let isRemote = filename.lowercased().hasPrefix("http://") || filename.lowercased().hasPrefix("https://")
                    let baseLabel = isRemote ? "插图加载中（点击查看）" : "点击查看插图"
                    let caption = alt.isEmpty ? " 🖼 \(baseLabel) " : " 🖼 \(baseLabel)：\(alt) "
                    let pillAttrs: [NSAttributedString.Key: Any] = [
                        .font: imgFont,
                        .foregroundColor: imgTint,
                        .backgroundColor: imgBg,
                        .paragraphStyle: imgParaStyle,
                        .underlineStyle: 0,
                        .pureReadImageFilename: filename,
                        .pureReadImageAlt: alt
                    ]
                    attributed.replaceCharacters(in: match.range, with: NSAttributedString(string: caption, attributes: pillAttrs))
                }
            }
        }

        let finalString = attributed.string
        let nsText = finalString as NSString

        // 2. 章节标题样式
        var titleEndLocation = 0
        if spec.titleMode != 2, let title = chapterTitle, !title.isEmpty, finalString.hasPrefix(title) {
            let titleRange = NSRange(location: 0, length: (title as NSString).length)
            titleEndLocation = NSMaxRange(titleRange)
            let titleStyle = NSMutableParagraphStyle()
            titleStyle.lineSpacing = max(4, spec.lineSpacing * 0.5)
            titleStyle.paragraphSpacingBefore = spec.titleTopSpacing
            titleStyle.paragraphSpacing = max(spec.paragraphSpacing, spec.titleBottomSpacing)
            titleStyle.alignment = spec.titleMode == 1 ? .center : .left
            var titleAttrs: [NSAttributedString.Key: Any] = [
                .font: spec.titleUIFont(),
                .foregroundColor: textColor,
                .paragraphStyle: titleStyle,
                .underlineStyle: 0
            ]
            if abs(spec.letterSpacing) > 0.05 {
                titleAttrs[.kern] = spec.letterSpacing
            }
            attributed.addAttributes(titleAttrs, range: titleRange)
        }

        // 3. EPUB / Markdown 引文块（"▎ " 前缀行）与子标题（"§ " 前缀行）
        let hasQuoteBlocks = finalString.contains("▎")
        let hasSubheadings = finalString.contains("§ ")
        let allParagraphs = hasQuoteBlocks || hasSubheadings || focusedParagraphIndex != nil || !listeningParagraphs.isEmpty
            ? paragraphRanges(in: finalString) : []
        if hasSubheadings {
            let subFont = PureReadReaderFont.makeUIFont(rawFontName: spec.fontName, size: spec.fontSize + 2, weightMode: 1)
            let subStyle = NSMutableParagraphStyle()
            subStyle.lineSpacing = max(4, spec.lineSpacing * 0.65)
            subStyle.paragraphSpacingBefore = max(8, spec.paragraphSpacing * 0.6)
            subStyle.paragraphSpacing = max(8, spec.paragraphSpacing * 0.85)
            subStyle.alignment = .left
            subStyle.firstLineHeadIndent = 0
            for paraRange in allParagraphs where paraRange.location >= titleEndLocation {
                let paraStr = nsText.substring(with: paraRange)
                let trimmedLeading = paraStr.drop(while: { $0 == "\u{3000}" || $0 == " " || $0 == "\t" })
                if trimmedLeading.hasPrefix("§ ") {
                    attributed.addAttributes([
                        .font: subFont,
                        .foregroundColor: textColor,
                        .paragraphStyle: subStyle,
                        .underlineStyle: 0
                    ], range: paraRange)
                    let markRange = nsText.range(of: "§ ", options: [], range: paraRange)
                    if markRange.location != NSNotFound {
                        attributed.addAttribute(.foregroundColor, value: textColor.withAlphaComponent(0.45), range: markRange)
                    }
                }
            }
        }
        if hasQuoteBlocks {
            let quoteStyle = NSMutableParagraphStyle()
            quoteStyle.lineSpacing = spec.lineSpacing
            quoteStyle.paragraphSpacing = spec.paragraphSpacing
            quoteStyle.headIndent = 14
            quoteStyle.firstLineHeadIndent = 10
            quoteStyle.alignment = spec.justified ? .justified : .left
            quoteStyle.lineBreakMode = .byWordWrapping
            let quoteColor = textColor.withAlphaComponent(0.82)
            let barColor = textColor.withAlphaComponent(0.46)

            for paraRange in allParagraphs {
                if paraRange.location < titleEndLocation { continue }
                let paraStr = nsText.substring(with: paraRange)
                let trimmedLeading = paraStr.drop(while: { $0 == "\u{3000}" || $0 == " " || $0 == "\t" })
                if trimmedLeading.hasPrefix("▎") {
                    attributed.addAttributes([
                        .paragraphStyle: quoteStyle,
                        .foregroundColor: quoteColor
                    ], range: paraRange)
                    let barRange = nsText.range(of: "▎", options: [], range: paraRange)
                    if barRange.location != NSNotFound {
                        attributed.addAttribute(.foregroundColor, value: barColor, range: barRange)
                    }
                }
            }
        }

        // 3.5 技术书围栏代码块（等宽字体 + 柔和代码块底色 + 轻量词法语法高亮，严格保持字符偏移不变）
        if finalString.contains("```") {
            let codeBlocks = PureReadCodeHighlighter.findFencedCodeBlocks(in: finalString)
            if !codeBlocks.isEmpty {
                let codeFont = UIFont.monospacedSystemFont(ofSize: max(11, spec.fontSize - 2.5), weight: .regular)
                let fenceFont = UIFont.monospacedSystemFont(ofSize: max(10, spec.fontSize - 4.5), weight: .medium)
                let codeBg = textColor.withAlphaComponent(isDark ? 0.13 : 0.055)
                let codeInk = textColor.withAlphaComponent(isDark ? 0.92 : 0.88)
                let fenceInk = textColor.withAlphaComponent(isDark ? 0.48 : 0.42)

                let openFenceStyle = NSMutableParagraphStyle()
                openFenceStyle.lineSpacing = 2
                openFenceStyle.paragraphSpacingBefore = max(6, spec.paragraphSpacing * 0.55)
                openFenceStyle.paragraphSpacing = 2
                openFenceStyle.headIndent = 10
                openFenceStyle.firstLineHeadIndent = 10
                openFenceStyle.tailIndent = -10
                openFenceStyle.alignment = .left

                let codeBodyStyle = NSMutableParagraphStyle()
                codeBodyStyle.lineSpacing = max(2, spec.lineSpacing * 0.42)
                codeBodyStyle.paragraphSpacing = 0
                codeBodyStyle.headIndent = 12
                codeBodyStyle.firstLineHeadIndent = 12
                codeBodyStyle.tailIndent = -12
                codeBodyStyle.alignment = .left
                codeBodyStyle.lineBreakMode = .byWordWrapping

                let closeFenceStyle = NSMutableParagraphStyle()
                closeFenceStyle.lineSpacing = 1
                closeFenceStyle.paragraphSpacing = max(8, spec.paragraphSpacing)
                closeFenceStyle.headIndent = 10
                closeFenceStyle.firstLineHeadIndent = 10
                closeFenceStyle.tailIndent = -10
                closeFenceStyle.alignment = .left

                let palette: [PureReadCodeTokenKind: UIColor] = isDark
                    ? [
                        .keyword: UIColor(red: 0.95, green: 0.48, blue: 0.72, alpha: 1.0),
                        .type: UIColor(red: 0.49, green: 0.85, blue: 0.92, alpha: 1.0),
                        .string: UIColor(red: 0.98, green: 0.55, blue: 0.46, alpha: 1.0),
                        .comment: UIColor(red: 0.53, green: 0.60, blue: 0.56, alpha: 1.0),
                        .number: UIColor(red: 0.78, green: 0.73, blue: 0.99, alpha: 1.0),
                        .attribute: UIColor(red: 0.96, green: 0.76, blue: 0.44, alpha: 1.0)
                    ]
                    : [
                        .keyword: UIColor(red: 0.61, green: 0.14, blue: 0.58, alpha: 1.0),
                        .type: UIColor(red: 0.09, green: 0.42, blue: 0.53, alpha: 1.0),
                        .string: UIColor(red: 0.72, green: 0.17, blue: 0.13, alpha: 1.0),
                        .comment: UIColor(red: 0.40, green: 0.46, blue: 0.42, alpha: 1.0),
                        .number: UIColor(red: 0.11, green: 0.25, blue: 0.74, alpha: 1.0),
                        .attribute: UIColor(red: 0.50, green: 0.30, blue: 0.08, alpha: 1.0)
                    ]

                for block in codeBlocks where block.fullRange.location >= titleEndLocation {
                    attributed.addAttributes([
                        .font: codeFont,
                        .foregroundColor: codeInk,
                        .backgroundColor: codeBg,
                        .paragraphStyle: codeBodyStyle,
                        .kern: 0,
                        .underlineStyle: 0
                    ], range: block.fullRange)

                    attributed.addAttributes([
                        .font: fenceFont,
                        .foregroundColor: fenceInk,
                        .paragraphStyle: openFenceStyle
                    ], range: block.openingFenceRange)

                    attributed.addAttributes([
                        .font: fenceFont,
                        .foregroundColor: fenceInk.withAlphaComponent(0.65),
                        .paragraphStyle: closeFenceStyle
                    ], range: block.closingFenceRange)

                    if block.bodyRange.length > 0 {
                        let codeStr = nsText.substring(with: block.bodyRange)
                        let tokens = PureReadCodeHighlighter.tokenize(codeStr, language: block.language)
                        for token in tokens {
                            guard let color = palette[token.kind] else { continue }
                            let absRange = NSRange(
                                location: block.bodyRange.location + token.range.location,
                                length: token.range.length
                            )
                            if NSMaxRange(absRange) <= nsText.length {
                                attributed.addAttribute(.foregroundColor, value: color, range: absRange)
                            }
                        }
                    }
                }
            }
        }

        // 4. EPUB 脚注标记 [注N]（强调色 + 轻点下划线 + 点击属性）
        if finalString.contains("[注"), let fnRegex = footnoteMarkerRegex {
            let fnTint = isDark
                ? UIColor(red: 0.56, green: 0.77, blue: 0.99, alpha: 1.0)
                : UIColor(red: 0.14, green: 0.44, blue: 0.78, alpha: 1.0)
            let fnFont = UIFont.systemFont(ofSize: max(11, spec.fontSize - 2), weight: .semibold)
            let matches = fnRegex.matches(in: finalString, range: NSRange(location: 0, length: nsText.length))
            for match in matches {
                let rawToken = nsText.substring(with: match.range)
                let cleanLabel = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                attributed.addAttributes([
                    .font: fnFont,
                    .foregroundColor: fnTint,
                    .underlineStyle: (NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue),
                    .underlineColor: fnTint.withAlphaComponent(0.65),
                    .baselineOffset: 1.0,
                    .pureReadFootnoteLabel: cleanLabel
                ], range: match.range)
            }
        }

        // 5. 划线高亮（严格按偏移/前后文锚定单处匹配，并兼容简繁转换与中英自动间距切换）
        if !highlights.isEmpty {
            var cachedCompactIndex: CompactFoldedIndex? = nil
            for hl in highlights {
                guard let found = resolveHighlightRange(
                    quote: hl.quote,
                    startOffset: hl.startOffset,
                    length: hl.length,
                    prefix: hl.prefix,
                    suffix: hl.suffix,
                    in: finalString,
                    nsText: nsText,
                    compactIndex: &cachedCompactIndex
                ), found.location != NSNotFound, found.length > 0, NSMaxRange(found) <= nsText.length else {
                    continue
                }
                switch hl.styleRaw {
                case 0:
                    attributed.addAttribute(
                        .backgroundColor,
                        value: hl.tint.withAlphaComponent(isDark ? 0.34 : 0.36),
                        range: found
                    )
                case 1:
                    attributed.addAttributes([
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: hl.tint
                    ], range: found)
                default:
                    attributed.addAttributes([
                        .underlineStyle: (NSUnderlineStyle.patternDot.rawValue | NSUnderlineStyle.thick.rawValue),
                        .underlineColor: hl.tint
                    ], range: found)
                }
            }
        }

        // 6. 朗读句级背景高亮（多句段落叠加极轻段底色 + 当前正在朗读句清晰暖色高亮）
        if let match = findSpokenRange(in: nsText, anchor: activeSpokenAnchor, fallbackText: activeSpokenText) {
            let sentenceBg = isDark
                ? UIColor(red: 0.92, green: 0.72, blue: 0.30, alpha: 0.28)
                : UIColor(red: 0.95, green: 0.78, blue: 0.32, alpha: 0.32)
            if let segRange = match.segmentRange, segRange.length > match.sentenceRange.length + 2 {
                let segWash = isDark
                    ? UIColor(red: 0.92, green: 0.72, blue: 0.30, alpha: 0.08)
                    : UIColor(red: 0.95, green: 0.78, blue: 0.32, alpha: 0.09)
                attributed.addAttribute(.backgroundColor, value: segWash, range: segRange)
            }
            attributed.addAttribute(.backgroundColor, value: sentenceBg, range: match.sentenceRange)
        }

        // 7. 逐段聚光灯（非聚焦段平滑淡化至 0.36 墨色，不改变行高与字形排版）
        if let focusIdx = focusedParagraphIndex, allParagraphs.indices.contains(focusIdx) {
            let dimmedBase = textColor.withAlphaComponent(0.36)
            for (idx, paraRange) in allParagraphs.enumerated() where idx != focusIdx {
                attributed.enumerateAttribute(.foregroundColor, in: paraRange, options: []) { value, subRange, _ in
                    if let existing = value as? UIColor {
                        attributed.addAttribute(.foregroundColor, value: existing.withAlphaComponent(0.36), range: subRange)
                    } else {
                        attributed.addAttribute(.foregroundColor, value: dimmedBase, range: subRange)
                    }
                }
            }
        }

        // 精读 / 精听段落标记：简述与正文同色，只用段尾极轻角标区分 + 原位展开左侧淡竖线与收起。
        let expandedStyle = NSMutableParagraphStyle()
        expandedStyle.lineSpacing = spec.lineSpacing
        expandedStyle.paragraphSpacing = spec.paragraphSpacing
        expandedStyle.headIndent = 11
        expandedStyle.firstLineHeadIndent = 11
        expandedStyle.alignment = spec.justified ? .justified : .left
        expandedStyle.lineBreakMode = .byWordWrapping

        let briefBadgeTint = isDark
            ? UIColor(red: 0.58, green: 0.76, blue: 0.94, alpha: 0.72)
            : UIColor(red: 0.22, green: 0.45, blue: 0.68, alpha: 0.68)
        let briefRailColor = isDark
            ? UIColor(red: 0.56, green: 0.74, blue: 0.92, alpha: 0.34)
            : UIColor(red: 0.24, green: 0.48, blue: 0.72, alpha: 0.30)
        let skippedRailColor = textColor.withAlphaComponent(isDark ? 0.26 : 0.22)
        let microBadgeSize = min(12.5, max(10, round(spec.fontSize * 0.54)))
        let microBadgeFont = UIFont.systemFont(ofSize: microBadgeSize, weight: .medium)
        let microLift = max(0.5, round((spec.fontSize - microBadgeSize) * 0.10))

        for (index, mark) in listeningParagraphs where allParagraphs.indices.contains(index) {
            let paragraph = allParagraphs[index]
            var line = nsText.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines)
            if let tail = listeningParagraphs[PureReadListeningParagraph.tailKey(after: index)], line.hasSuffix(tail.label) {
                line = String(line.dropLast(tail.label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !line.isEmpty else { continue }
            let range = nsText.range(of: line, options: .literal, range: paragraph)
            guard range.location != NSNotFound else { continue }

            func applyTrailingBadge(tint: UIColor) -> NSRange? {
                guard let matched = mark.matchedBadgeSuffix(in: line) else { return nil }
                let badgeLen = matched.utf16.count
                guard badgeLen > 0, badgeLen <= range.length else { return nil }
                let badgeRange = NSRange(location: NSMaxRange(range) - badgeLen, length: badgeLen)
                attributed.addAttributes([
                    .foregroundColor: tint,
                    .font: microBadgeFont,
                    .baselineOffset: microLift
                ], range: badgeRange)
                return badgeRange
            }

            let railRange = mark.isLastInExpandedGroup
                ? NSRange(location: paragraph.location, length: max(0, NSMaxRange(range) - paragraph.location))
                : paragraph

            switch mark.kind {
            case .brief:
                if mark.expanded {
                    attributed.addAttribute(.paragraphStyle, value: expandedStyle, range: paragraph)
                    attributed.addAttributes([
                        .pureReadExpandedRailColor: briefRailColor,
                        .pureReadListeningRailParagraph: index
                    ], range: railRange)
                    if let badgeRange = applyTrailingBadge(tint: briefBadgeTint) {
                        attributed.addAttribute(.pureReadListeningParagraph, value: index, range: badgeRange)
                    }
                } else {
                    // 只有角标可点，点正文仍是翻页和呼出菜单。
                    let badgeRange = applyTrailingBadge(tint: briefBadgeTint)
                    attributed.addAttribute(.pureReadListeningParagraph, value: index, range: badgeRange ?? range)
                }

            case .briefExpandedContinuation:
                attributed.addAttribute(.paragraphStyle, value: expandedStyle, range: paragraph)
                attributed.addAttributes([
                    .pureReadExpandedRailColor: briefRailColor,
                    .pureReadListeningRailParagraph: index
                ], range: railRange)
                if let badgeRange = applyTrailingBadge(tint: briefBadgeTint) {
                    attributed.addAttribute(.pureReadListeningParagraph, value: index, range: badgeRange)
                }

            case .skippedFolded:
                if mark.expanded {
                    attributed.addAttribute(.paragraphStyle, value: expandedStyle, range: paragraph)
                    attributed.addAttribute(.foregroundColor, value: textColor.withAlphaComponent(isDark ? 0.72 : 0.68), range: range)
                    attributed.addAttributes([
                        .pureReadExpandedRailColor: skippedRailColor,
                        .pureReadListeningRailParagraph: index
                    ], range: railRange)
                    if let badgeRange = applyTrailingBadge(tint: textColor.withAlphaComponent(isDark ? 0.54 : 0.48)) {
                        attributed.addAttribute(.pureReadListeningParagraph, value: index, range: badgeRange)
                    }
                } else {
                    let compactStyle = NSMutableParagraphStyle()
                    compactStyle.lineSpacing = 0
                    // 上一段已带行距与段距，这里只补下方，使提示条上下等距。
                    compactStyle.paragraphSpacing = spec.paragraphSpacing + spec.lineSpacing
                    compactStyle.alignment = .center
                    compactStyle.lineBreakMode = .byWordWrapping
                    attributed.addAttribute(.paragraphStyle, value: compactStyle, range: paragraph)
                    // 隐藏前置全角缩进（不改字符偏移），使略过提示居中对称
                    if range.location > paragraph.location {
                        let leadingIndent = NSRange(location: paragraph.location, length: range.location - paragraph.location)
                        attributed.addAttributes([
                            .font: UIFont.systemFont(ofSize: 0.01),
                            .foregroundColor: UIColor.clear
                        ], range: leadingIndent)
                    }
                    let skipSize = min(12.5, max(10.5, round(spec.fontSize * 0.56)))
                    attributed.addAttributes([
                        .foregroundColor: textColor.withAlphaComponent(isDark ? 0.46 : 0.44),
                        .font: UIFont.systemFont(ofSize: skipSize, weight: .regular),
                        .pureReadSkippedDividerColor: textColor.withAlphaComponent(isDark ? 0.18 : 0.15)
                    ], range: range)
                    attributed.addAttribute(.pureReadListeningParagraph, value: index, range: NSRange(location: paragraph.location, length: max(0, NSMaxRange(range) - paragraph.location)))
                }

            case .skippedExpandedContinuation:
                attributed.addAttribute(.paragraphStyle, value: expandedStyle, range: paragraph)
                attributed.addAttribute(.foregroundColor, value: textColor.withAlphaComponent(isDark ? 0.72 : 0.68), range: range)
                attributed.addAttributes([
                    .pureReadExpandedRailColor: skippedRailColor,
                    .pureReadListeningRailParagraph: index
                ], range: railRange)
                if let badgeRange = applyTrailingBadge(tint: textColor.withAlphaComponent(isDark ? 0.54 : 0.48)) {
                    attributed.addAttribute(.pureReadListeningParagraph, value: index, range: badgeRange)
                }

            case .skippedTail:
                break
            }
        }

        for (key, mark) in listeningParagraphs where key < 0 {
            let host = PureReadListeningParagraph.hostParagraph(of: key)
            guard allParagraphs.indices.contains(host) else { continue }
            let badge = nsText.range(of: mark.label, options: [.literal, .backwards], range: allParagraphs[host])
            guard badge.location != NSNotFound else { continue }
            attributed.addAttributes([
                .foregroundColor: textColor.withAlphaComponent(isDark ? 0.50 : 0.46),
                .font: microBadgeFont,
                .baselineOffset: microLift,
                .pureReadListeningParagraph: key
            ], range: badge)
        }
        return attributed
    }

    /// 单引擎 TextKit 1 整章排版分页：与 `UITextView(usingTextLayoutManager: false)` 使用完全一致的 `NSLayoutManager` 行框测量。
    @MainActor
    static func layoutChapter(
        title: String,
        body: String,
        spec: PureReadTypographySpec,
        contentSize: CGSize,
        preSpaced: Bool = false,
        listeningParagraphs: [Int: PureReadListeningParagraph] = [:]
    ) -> PureReadChapterLayout {
        let processedBody = (!preSpaced && spec.cjkAutoSpacing) ? applyCJKAutoSpacing(body) : body
        let trimmed = processedBody.trimmingCharacters(in: .newlines)
        let effectiveTitle = spec.titleMode == 2 ? "" : title
        let chapterTitle: String? = effectiveTitle.isEmpty ? nil : effectiveTitle
        let rawText = effectiveTitle.isEmpty ? trimmed : "\(effectiveTitle)\n\(trimmed)"

        var effectiveSpec = spec
        if contentSize.width > 40 && contentSize.height > 40 {
            effectiveSpec.inlineImageMaxWidth = min(540, max(120, contentSize.width - 8))
            effectiveSpec.inlineImageMaxHeight = min(420, max(100, floor(contentSize.height * 0.56)))
        }

        let attr = buildAttributedString(
            text: rawText,
            chapterTitle: chapterTitle,
            spec: effectiveSpec,
            textColor: .label,
            listeningParagraphs: listeningParagraphs
        )
        let renderedText = attr.string

        guard !rawText.isEmpty, contentSize.width > 40, contentSize.height > 40 else {
            let paraCount = paragraphRanges(in: renderedText).count
            return PureReadChapterLayout(
                rawText: rawText,
                fullText: renderedText,
                chapterTitle: chapterTitle,
                pages: [
                    PureReadPageSlice(
                        index: 0,
                        range: NSRange(location: 0, length: (renderedText as NSString).length),
                        text: renderedText,
                        originY: 0,
                        visibleHeight: max(1, contentSize.height),
                        firstParagraphIndex: 0,
                        lastParagraphIndex: max(0, paraCount - 1)
                    )
                ]
            )
        }
        let layoutManager = NSLayoutManager()
        let measuring = makeTextKit1MeasuringTextView(
            attributedText: attr,
            width: contentSize.width,
            viewportHeight: contentSize.height,
            layoutManager: layoutManager
        )

        struct LineBox {
            let rect: CGRect
            let usedRect: CGRect
            let charRange: NSRange
        }
        var lines: [LineBox] = []
        lines.reserveCapacity(128)
        withExtendedLifetime(measuring) {
            let fullGlyphRange = measuring.textView.layoutManager.glyphRange(for: measuring.textView.textContainer)
            layoutManager.enumerateLineFragments(forGlyphRange: fullGlyphRange) { rect, usedRect, _, glyphRange, _ in
                let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                lines.append(LineBox(rect: rect, usedRect: usedRect, charRange: charRange))
            }
        }

        guard !lines.isEmpty else {
            let paraCount = paragraphRanges(in: renderedText).count
            return PureReadChapterLayout(
                rawText: rawText,
                fullText: renderedText,
                chapterTitle: chapterTitle,
                pages: [
                    PureReadPageSlice(
                        index: 0,
                        range: NSRange(location: 0, length: (renderedText as NSString).length),
                        text: renderedText,
                        originY: 0,
                        visibleHeight: contentSize.height,
                        firstParagraphIndex: 0,
                        lastParagraphIndex: max(0, paraCount - 1)
                    )
                ]
            )
        }

        let nsText = renderedText as NSString
        let paraRanges = paragraphRanges(in: renderedText)
        let hasLeadingTitlePara = (spec.titleMode != 2 && !(chapterTitle ?? "").isEmpty && paraRanges.count > 1)
        var pages: [PureReadPageSlice] = []
        var lineIdx = 0
        var paragraphIdx = 0
        while lineIdx < lines.count {
            let startIdx = lineIdx
            let pageTop = startIdx == 0 ? 0 : floor(lines[startIdx].rect.minY)
            var endIdx = startIdx

            while endIdx + 1 < lines.count {
                let candidateBottom = lines[endIdx + 1].usedRect.maxY - pageTop
                if candidateBottom <= contentSize.height {
                    endIdx += 1
                } else {
                    break
                }
            }

            let firstRange = lines[startIdx].charRange
            let lastRange = lines[endIdx].charRange
            let charLoc = min(nsText.length, firstRange.location)
            let charEnd = min(nsText.length, lastRange.location + lastRange.length)
            let pageRange = NSRange(location: charLoc, length: max(0, charEnd - charLoc))
            let sliceText = nsText.substring(with: pageRange).trimmingCharacters(in: .newlines)

            let isLastPage = (endIdx + 1 >= lines.count)
            let visibleHeight: CGFloat
            if isLastPage {
                // 本章末页下方无下一页内容，保留完整视口高度，彻底杜绝末行字形或下延被遮罩裁切
                visibleHeight = contentSize.height
            } else {
                // 精准裁切在下一页首行上沿之前 2pt（TextKit 1 行距位于行底，此处既完整保留本页末行，又绝不露出下一页首行像素）
                let nextLineTop = lines[endIdx + 1].rect.minY - pageTop
                let cutY = nextLineTop > 4 ? (floor(nextLineTop) - 2) : floor(nextLineTop)
                visibleHeight = max(1, min(contentSize.height, cutY))
            }

            // 计算本页覆盖的首末段落索引（供逐段聚光灯快速定位与翻页重置）
            var firstParaIdx = 0
            var lastParaIdx = max(0, paraRanges.count - 1)
            let pageEnd = NSMaxRange(pageRange)
            while paragraphIdx < paraRanges.count, NSMaxRange(paraRanges[paragraphIdx]) <= pageRange.location {
                paragraphIdx += 1
            }
            if paragraphIdx < paraRanges.count, paraRanges[paragraphIdx].location < pageEnd {
                firstParaIdx = paragraphIdx
                while paragraphIdx + 1 < paraRanges.count, paraRanges[paragraphIdx + 1].location < pageEnd {
                    paragraphIdx += 1
                }
                lastParaIdx = paragraphIdx
                if pages.isEmpty && hasLeadingTitlePara && firstParaIdx == 0 && lastParaIdx > 0 {
                    firstParaIdx = 1
                }
            }

            pages.append(
                PureReadPageSlice(
                    index: pages.count,
                    range: pageRange,
                    text: sliceText,
                    originY: pageTop,
                    visibleHeight: visibleHeight,
                    firstParagraphIndex: firstParaIdx,
                    lastParagraphIndex: lastParaIdx
                )
            )
            lineIdx = endIdx + 1
        }

        return PureReadChapterLayout(
            rawText: rawText,
            fullText: renderedText,
            chapterTitle: chapterTitle,
            pages: pages
        )
    }

    private struct CompactFoldedIndex {
        let compactNS: NSString
        let originalUTF16Indices: [Int]
    }

    private static func buildCompactFoldedIndex(for text: String) -> CompactFoldedIndex {
        let folded = PureReadCJKFolder.foldSimplifiedLengthPreserving(text)
        let ns = folded as NSString
        var chars: [unichar] = []
        var indices: [Int] = []
        chars.reserveCapacity(ns.length)
        indices.reserveCapacity(ns.length)
        let ws = CharacterSet.whitespacesAndNewlines
        for idx in 0..<ns.length {
            let cu = ns.character(at: idx)
            if let scalar = UnicodeScalar(cu), ws.contains(scalar) { continue }
            chars.append(cu)
            indices.append(idx)
        }
        return CompactFoldedIndex(
            compactNS: NSString(characters: chars, length: chars.count),
            originalUTF16Indices: indices
        )
    }

    static func resolveHighlightRange(
        quote: String,
        startOffset: Int,
        length: Int,
        prefix: String = "",
        suffix: String = "",
        in text: String
    ) -> NSRange? {
        var cachedCompact: CompactFoldedIndex? = nil
        return resolveHighlightRange(
            quote: quote,
            startOffset: startOffset,
            length: length,
            prefix: prefix,
            suffix: suffix,
            in: text,
            nsText: text as NSString,
            compactIndex: &cachedCompact
        )
    }

    private static func resolveHighlightRange(
        quote: String,
        startOffset: Int,
        length: Int,
        prefix: String,
        suffix: String,
        in text: String,
        nsText: NSString,
        compactIndex: inout CompactFoldedIndex?
    ) -> NSRange? {
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, nsText.length > 0 else { return nil }

        // 1. O(1) 快速路径：UTF-16 偏移与长度直接命中
        if startOffset >= 0, length > 0, startOffset + length <= nsText.length {
            let direct = NSRange(location: startOffset, length: length)
            let slice = nsText.substring(with: direct)
            if slice == quote || slice.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                return direct
            }
        }

        // 2. 精确子串匹配：按偏移与前后文锚点择优返回唯一一处
        var exactMatches: [NSRange] = []
        var cursor = 0
        while cursor < nsText.length {
            let found = nsText.range(
                of: trimmed,
                options: [],
                range: NSRange(location: cursor, length: nsText.length - cursor)
            )
            guard found.location != NSNotFound, found.length > 0 else { break }
            exactMatches.append(found)
            cursor = found.location + max(1, found.length)
        }
        if !exactMatches.isEmpty {
            return pickBestHighlightCandidate(
                exactMatches,
                in: nsText,
                preferredOffset: startOffset,
                prefix: prefix,
                suffix: suffix
            )
        }

        // 3. 简繁折叠 + 去空白联合容错（兼容简繁切换与中英自动间距开关）
        if compactIndex == nil {
            compactIndex = buildCompactFoldedIndex(for: text)
        }
        if let compact = compactIndex {
            let compactNeedle = PureReadCJKFolder.foldSimplifiedLengthPreserving(trimmed)
                .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            if !compactNeedle.isEmpty, compact.compactNS.length > 0 {
                var mappedMatches: [NSRange] = []
                var cCursor = 0
                while cCursor < compact.compactNS.length {
                    let found = compact.compactNS.range(
                        of: compactNeedle,
                        options: [.caseInsensitive],
                        range: NSRange(location: cCursor, length: compact.compactNS.length - cCursor)
                    )
                    guard found.location != NSNotFound, found.length > 0 else { break }
                    let endIdx = NSMaxRange(found) - 1
                    if found.location < compact.originalUTF16Indices.count,
                       endIdx < compact.originalUTF16Indices.count {
                        let origStart = compact.originalUTF16Indices[found.location]
                        let origEnd = compact.originalUTF16Indices[endIdx] + 1
                        if origEnd > origStart, origEnd <= nsText.length {
                            mappedMatches.append(NSRange(location: origStart, length: origEnd - origStart))
                        }
                    }
                    cCursor = found.location + max(1, found.length)
                }
                if !mappedMatches.isEmpty {
                    return pickBestHighlightCandidate(
                        mappedMatches,
                        in: nsText,
                        preferredOffset: startOffset,
                        prefix: prefix,
                        suffix: suffix
                    )
                }
            }
        }

        // 4. 兜底走 ReadingHighlight 五级容错（含模糊 LCS）
        let probe = ReadingHighlight(
            bookUrl: "",
            bookName: "",
            chapterIndex: 0,
            startOffset: startOffset,
            length: length,
            quote: quote,
            prefix: prefix,
            suffix: suffix
        )
        return probe.resolvedRange(in: text)
    }

    private static func pickBestHighlightCandidate(
        _ candidates: [NSRange],
        in nsText: NSString,
        preferredOffset: Int,
        prefix: String,
        suffix: String
    ) -> NSRange? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }

        let wantedPrefix = PureReadCJKFolder.foldSimplifiedLengthPreserving(
            prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        ).replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let wantedSuffix = PureReadCJKFolder.foldSimplifiedLengthPreserving(
            suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        ).replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)

        if wantedPrefix.isEmpty && wantedSuffix.isEmpty {
            if preferredOffset > 0 {
                return candidates.min { abs($0.location - preferredOffset) < abs($1.location - preferredOffset) }
            }
            return candidates[0]
        }

        func contextScore(for range: NSRange) -> Int {
            var score = 0
            if !wantedPrefix.isEmpty {
                let pStart = max(0, range.location - max(32, (prefix as NSString).length + 8))
                let actualP = PureReadCJKFolder.foldSimplifiedLengthPreserving(
                    nsText.substring(with: NSRange(location: pStart, length: range.location - pStart))
                ).replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
                let commonLen = min(actualP.count, wantedPrefix.count)
                if commonLen > 0, actualP.suffix(commonLen) == wantedPrefix.suffix(commonLen) {
                    score += commonLen * 3
                }
            }
            if !wantedSuffix.isEmpty {
                let sStart = NSMaxRange(range)
                let sLen = min(nsText.length - sStart, max(32, (suffix as NSString).length + 8))
                let actualS = PureReadCJKFolder.foldSimplifiedLengthPreserving(
                    nsText.substring(with: NSRange(location: sStart, length: sLen))
                ).replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
                let commonLen = min(actualS.count, wantedSuffix.count)
                if commonLen > 0, actualS.prefix(commonLen) == wantedSuffix.prefix(commonLen) {
                    score += commonLen * 3
                }
            }
            return score
        }

        return candidates.max { lhs, rhs in
            let ls = contextScore(for: lhs)
            let rs = contextScore(for: rhs)
            if ls != rs { return ls < rs }
            if preferredOffset > 0 {
                return abs(lhs.location - preferredOffset) > abs(rhs.location - preferredOffset)
            }
            return lhs.location > rhs.location
        }
    }

    static func rgbaCacheKey(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return "\(Int(round(r * 255)))-\(Int(round(g * 255)))-\(Int(round(b * 255)))-\(Int(round(a * 255)))"
        }
        var w: CGFloat = 0
        if color.getWhite(&w, alpha: &a) {
            let v = Int(round(w * 255))
            return "\(v)-\(v)-\(v)-\(Int(round(a * 255)))"
        }
        return color.description
    }

    static func highlightsCacheKey(_ highlights: [PureReadInlineHighlight], trait: UITraitCollection) -> String {
        guard !highlights.isEmpty else { return "" }
        return highlights.map { hl in
            let resolvedTint = hl.tint.resolvedColor(with: trait)
            return "\(hl.quote.hashValue):\(hl.quote.count):\(hl.startOffset):\(hl.length):\(hl.prefix.hashValue):\(hl.suffix.hashValue):\(hl.styleRaw):\(rgbaCacheKey(resolvedTint))"
        }.joined(separator: ",")
    }

    static func entityMarksCacheKey(_ marks: [PureReadInlineEntityMark]) -> String {
        guard !marks.isEmpty else { return "" }
        return "\(marks.count):\(marks.hashValue)"
    }

    @MainActor
    private static func makeTextKit1MeasuringTextView(
        attributedText: NSAttributedString,
        width: CGFloat,
        viewportHeight: CGFloat,
        layoutManager: NSLayoutManager
    ) -> (textView: UITextView, textContainer: NSTextContainer, textStorage: NSTextStorage) {
        let storage = NSTextStorage()
        layoutManager.usesFontLeading = true
        layoutManager.hyphenationFactor = 0
        layoutManager.allowsNonContiguousLayout = false
        let safeWidth = max(1, width)
        let safeHeight = max(1, viewportHeight)
        let container = NSTextContainer(size: CGSize(width: safeWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)

        let tv = UITextView(frame: CGRect(x: 0, y: 0, width: safeWidth, height: safeHeight), textContainer: container)
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = true
        tv.contentInsetAdjustmentBehavior = .never
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = false
        tv.layoutManager.usesFontLeading = true
        tv.layoutManager.hyphenationFactor = 0
        tv.layoutManager.allowsNonContiguousLayout = false
        tv.attributedText = attributedText
        tv.textContainer.size = CGSize(width: safeWidth, height: .greatestFiniteMagnitude)
        tv.layoutManager.ensureLayout(for: tv.textContainer)
        return (tv, container, storage)
    }

    @MainActor
    static func resolveLivePageWindow(
        layoutManager: NSLayoutManager,
        textLength: Int,
        pageRange: NSRange,
        isLastPage: Bool,
        fallbackOriginY: CGFloat,
        fallbackVisibleHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> (originY: CGFloat, visibleHeight: CGFloat) {
        let glyphCount = layoutManager.numberOfGlyphs
        guard textLength > 0, pageRange.length > 0, glyphCount > 0 else {
            return (fallbackOriginY, max(1, min(viewportHeight, fallbackVisibleHeight)))
        }

        let startLoc = min(max(0, pageRange.location), max(0, textLength - 1))
        let startGlyph = min(glyphCount - 1, layoutManager.glyphIndexForCharacter(at: startLoc))
        let liveOriginY: CGFloat = startLoc == 0
            ? 0
            : floor(layoutManager.lineFragmentRect(forGlyphAt: startGlyph, effectiveRange: nil).minY)

        if isLastPage {
            return (liveOriginY, viewportHeight)
        }
        let endChar = min(textLength, pageRange.location + pageRange.length)
        if endChar < textLength {
            let nextGlyph = min(glyphCount - 1, layoutManager.glyphIndexForCharacter(at: endChar))
            let nextLineTop = layoutManager.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil).minY - liveOriginY
            let cutY = nextLineTop > 4 ? (floor(nextLineTop) - 2) : floor(nextLineTop)
            let liveClipH = max(1, min(viewportHeight, cutY))
            return (liveOriginY, liveClipH)
        }
        return (liveOriginY, viewportHeight)
    }

    /// 使用与 `UITextView` 完全一致的 TextKit 1 `NSLayoutManager` 整章排版渲染指定页位图，确保拖页/卷页与落页零跳变。
    @MainActor
    static func renderPageImage(
        fullText: String,
        chapterTextKey: Int,
        previewLayout: PureReadPreviewLayout,
        listeningParagraphs: [Int: PureReadListeningParagraph] = [:],
        chapterTitle: String? = nil,
        page: PureReadPageSlice,
        isLastPage: Bool = false,
        size: CGSize,
        spec: PureReadTypographySpec,
        backgroundColor: UIColor,
        textColor: UIColor,
        insets: UIEdgeInsets,
        highlights: [PureReadInlineHighlight] = [],
        activeSpokenText: String? = nil,
        activeSpokenAnchor: PureReadSpokenAnchor? = nil,
        isDark: Bool = false,
        focusedParagraphIndex: Int? = nil,
        entityMarks: [PureReadInlineEntityMark] = [],
        cacheAcrossTurns: Bool = false
    ) -> UIImage {
        let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolvedBg = backgroundColor.resolvedColor(with: trait)
        let resolvedFg = textColor.resolvedColor(with: trait)
        let bgSig = rgbaCacheKey(resolvedBg)
        let fgSig = rgbaCacheKey(resolvedFg)
        let hlSig = highlightsCacheKey(highlights, trait: trait)
        let spokenSig: String = if let anchor = activeSpokenAnchor {
            "\(anchor.sentenceText.hashValue):\(anchor.segmentText.hashValue):\(anchor.sentenceUTF16OffsetInSegment):\(Int(anchor.progressHint * 1000))"
        } else {
            activeSpokenText.map { "\($0.hashValue):\($0.count)" } ?? ""
        }
        let focusSig = focusedParagraphIndex.map(String.init) ?? "none"
        let entitySig = entityMarksCacheKey(entityMarks)
        let sizeSig = "\(Int(round(size.width * 10)))x\(Int(round(size.height * 10)))"
        let insetsSig = "\(Int(round(insets.top * 10)))-\(Int(round(insets.left * 10)))-\(Int(round(insets.bottom * 10)))-\(Int(round(insets.right * 10)))"
        let lpHash = listeningParagraphs.hashValue
        let cacheKey = "\(chapterTextKey)|p\(page.index)|r\(page.range.location)-\(page.range.length)|last:\(isLastPage)|\(Int(page.originY * 10))|\(Int(page.visibleHeight * 10))|\(sizeSig)|\(spec.signature)|\(insetsSig)|bg:\(bgSig)|fg:\(fgSig)|\(isDark)|hl:\(hlSig)|sp:\(spokenSig)|f:\(focusSig)|em:\(entitySig)|lp:\(lpHash)" as NSString
        if !cacheAcrossTurns, let current = previewLayout.liveSnapshot, current.key == cacheKey {
            return current.image
        }
        if let cached = snapshotCache.object(forKey: cacheKey) {
            return cached
        }

        let safeSize = CGSize(width: max(1, size.width), height: max(1, size.height))
        let drawWidth = max(1, safeSize.width - insets.left - insets.right)
        let viewportHeight = max(1, safeSize.height - insets.top - insets.bottom)
        let layoutKey = PureReadPreviewLayout.Key(
            chapterTextKey: chapterTextKey,
            size: CGSize(width: drawWidth, height: viewportHeight),
            spec: spec,
            foreground: resolvedFg,
            isDark: isDark,
            highlights: highlights,
            spokenText: activeSpokenText,
            spokenAnchor: activeSpokenAnchor,
            focusedParagraph: focusedParagraphIndex,
            entityMarks: entityMarks,
            listeningHash: lpHash
        )
        let measuring: (key: PureReadPreviewLayout.Key, view: UITextView, container: NSTextContainer, storage: NSTextStorage)
        let liveView = previewLayout.liveView.flatMap { view -> UITextView? in
            guard entityMarks.isEmpty, activeSpokenText == nil, activeSpokenAnchor == nil,
                  view.selectedRange.length == 0, view.textContainer.size.width == drawWidth,
                  let manager = view.layoutManager as? PureReadEntityUnderlineLayoutManager,
                  !manager.hasEntityMarks else { return nil }
            return view
        }
        if let liveView, previewLayout.liveKey == layoutKey {
            measuring = (layoutKey, liveView, liveView.textContainer, liveView.textStorage)
        } else if let cached = previewLayout.measurement, cached.key == layoutKey {
            measuring = cached
        } else {
            let attributed = buildAttributedString(
                text: fullText,
                chapterTitle: chapterTitle,
                spec: spec,
                textColor: resolvedFg,
                highlights: highlights,
                activeSpokenText: activeSpokenText,
                activeSpokenAnchor: activeSpokenAnchor,
                isDark: isDark,
                focusedParagraphIndex: focusedParagraphIndex,
                listeningParagraphs: listeningParagraphs
            )
            // UITextView 会为字形补充字体属性，比较排版前的原始输入。
            if let liveView, previewLayout.liveInput?.isEqual(to: attributed) == true {
                previewLayout.liveKey = layoutKey
                measuring = (layoutKey, liveView, liveView.textContainer, liveView.textStorage)
            } else {
                let layoutManager = PureReadEntityUnderlineLayoutManager()
                let prepared = makeTextKit1MeasuringTextView(
                    attributedText: attributed,
                    width: drawWidth,
                    viewportHeight: viewportHeight,
                    layoutManager: layoutManager
                )
                layoutManager.updateEntityMarks(
                    entityMarks,
                    color: resolvedFg.withAlphaComponent(isDark ? 0.44 : 0.38)
                )
                measuring = (layoutKey, prepared.textView, prepared.textContainer, prepared.textStorage)
                previewLayout.measurement = measuring
            }
        }
        let layoutManager = measuring.view.layoutManager
        let liveWindow = resolveLivePageWindow(
            layoutManager: layoutManager,
            textLength: measuring.storage.length,
            pageRange: page.range,
            isLastPage: isLastPage,
            fallbackOriginY: page.originY,
            fallbackVisibleHeight: page.visibleHeight,
            viewportHeight: viewportHeight
        )
        let liveOriginY = liveWindow.originY
        let liveClipH = liveWindow.visibleHeight

        let img = withExtendedLifetime(measuring) { () -> UIImage in
            let visibleBoundingRect = CGRect(
                x: 0,
                y: max(0, liveOriginY - 40),
                width: drawWidth,
                height: liveClipH + 80
            )
            let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: visibleBoundingRect, in: measuring.container)
            let renderer = UIGraphicsImageRenderer(size: safeSize)
            return renderer.image { ctx in
                resolvedBg.setFill()
                ctx.fill(CGRect(origin: .zero, size: safeSize))
                ctx.cgContext.saveGState()
                ctx.cgContext.clip(to: CGRect(x: insets.left, y: insets.top, width: drawWidth, height: liveClipH))
                let drawOrigin = CGPoint(x: insets.left, y: insets.top - liveOriginY)
                if visibleGlyphRange.length > 0 {
                    layoutManager.drawBackground(forGlyphRange: visibleGlyphRange, at: drawOrigin)
                    layoutManager.drawGlyphs(forGlyphRange: visibleGlyphRange, at: drawOrigin)
                }
                ctx.cgContext.restoreGState()
            }
        }
        if !cacheAcrossTurns, measuring.view === liveView {
            // 本页复用正文排版，位图仅服务当前手势。
            previewLayout.liveSnapshot = (cacheKey, img)
        } else {
            let byteCost = img.cgImage.map { $0.bytesPerRow * $0.height }
                ?? Int(img.size.width * img.scale * img.size.height * img.scale * 4)
            snapshotCache.setObject(img, forKey: cacheKey, cost: max(1, byteCost))
        }
        return img
    }

    @MainActor
    static func renderPageSnapshot(
        fullText: String,
        chapterTextKey: Int,
        previewLayout: PureReadPreviewLayout,
        listeningParagraphs: [Int: PureReadListeningParagraph] = [:],
        chapterTitle: String? = nil,
        page: PureReadPageSlice,
        isLastPage: Bool = false,
        size: CGSize,
        spec: PureReadTypographySpec,
        backgroundColor: UIColor,
        textColor: UIColor,
        insets: UIEdgeInsets,
        highlights: [PureReadInlineHighlight] = [],
        activeSpokenText: String? = nil,
        activeSpokenAnchor: PureReadSpokenAnchor? = nil,
        isDark: Bool = false,
        focusedParagraphIndex: Int? = nil,
        entityMarks: [PureReadInlineEntityMark] = []
    ) -> UIImageView {
        let img = renderPageImage(
            fullText: fullText,
            chapterTextKey: chapterTextKey,
            previewLayout: previewLayout,
            listeningParagraphs: listeningParagraphs,
            chapterTitle: chapterTitle,
            page: page,
            isLastPage: isLastPage,
            size: size,
            spec: spec,
            backgroundColor: backgroundColor,
            textColor: textColor,
            insets: insets,
            highlights: highlights,
            activeSpokenText: activeSpokenText,
            activeSpokenAnchor: activeSpokenAnchor,
            isDark: isDark,
            focusedParagraphIndex: focusedParagraphIndex,
            entityMarks: entityMarks,
            cacheAcrossTurns: true
        )
        let iv = UIImageView(image: img)
        iv.frame = CGRect(origin: .zero, size: size)
        return iv
    }
}

/// 轻量内联高亮描述（解耦 `PureReadPaginator` 与外部存储模型）。
struct PureReadInlineHighlight: Equatable {
    let quote: String
    var startOffset: Int = 0
    var length: Int = 0
    var prefix: String = ""
    var suffix: String = ""
    /// 0 荧光标记，1 单下划线，2 波浪/点线
    let styleRaw: Int
    let tint: UIColor
}

/// 驱动已迁入的 `MetalPageCurlRenderer` 的 SwiftUI 3D 翻页载体视图（复用整章 TextKit 1 像素级快照，零跳变）。
struct PureReadMetalCurlCanvasView: UIViewRepresentable {
    let fullText: String
    let chapterTextKey: Int
    let previewLayout: PureReadPreviewLayout
    var listeningParagraphs: [Int: PureReadListeningParagraph] = [:]
    let chapterTitle: String?
    let frontPage: PureReadPageSlice
    let backPage: PureReadPageSlice
    let fraction: CGFloat
    let anchorY: CGFloat?
    let forward: Bool
    let spec: PureReadTypographySpec
    let backgroundColor: UIColor
    let textColor: UIColor
    let insets: UIEdgeInsets
    var highlights: [PureReadInlineHighlight] = []
    var activeSpokenText: String? = nil
    var activeSpokenAnchor: PureReadSpokenAnchor? = nil
    var isDark: Bool = false
    var focusedParagraphIndex: Int? = nil
    var entityMarks: [PureReadInlineEntityMark] = []
    var frontIsLastPage: Bool = false
    var backIsLastPage: Bool = false

    final class Coordinator {
        var rig: ReaderPageCurlRigProtocol?
        var lastKey: String = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .clear
        host.isHidden = !MetalPageCurlPipeline.isAvailable
        host.clipsToBounds = true
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let size = uiView.bounds.size
        guard size.width > 10, size.height > 10 else { return }
        guard MetalPageCurlPipeline.isAvailable else {
            context.coordinator.rig?.teardown()
            context.coordinator.rig = nil
            context.coordinator.lastKey = ""
            uiView.isHidden = true
            uiView.backgroundColor = .clear
            return
        }
        let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolvedBg = backgroundColor.resolvedColor(with: trait)
        let resolvedFg = textColor.resolvedColor(with: trait)

        let movingPage = forward ? frontPage : backPage
        let underPage = forward ? backPage : frontPage
        let movingIsLastPage = forward ? frontIsLastPage : backIsLastPage
        let underIsLastPage = forward ? backIsLastPage : frontIsLastPage
        let effectiveFraction = forward ? fraction : max(0, min(1, 1 - fraction))
        let frontFocus = focusedParagraphIndex
        let backFocus = focusedParagraphIndex != nil ? backPage.firstParagraphIndex : nil
        let movingFocus = forward ? frontFocus : backFocus
        let underFocus = forward ? backFocus : frontFocus

        let bgSig = PureReadPaginator.rgbaCacheKey(resolvedBg)
        let fgSig = PureReadPaginator.rgbaCacheKey(resolvedFg)
        let hlSig = PureReadPaginator.highlightsCacheKey(highlights, trait: trait)
        let spokenSig: String = if let anchor = activeSpokenAnchor {
            "\(anchor.sentenceText.hashValue):\(anchor.segmentText.hashValue):\(anchor.sentenceUTF16OffsetInSegment):\(Int(anchor.progressHint * 1000))"
        } else {
            activeSpokenText.map { "\($0.hashValue):\($0.count)" } ?? ""
        }
        let entitySig = PureReadPaginator.entityMarksCacheKey(entityMarks)
        let key = "\(chapterTextKey)-p\(movingPage.index)-p\(underPage.index)-\(movingIsLastPage)-\(underIsLastPage)-\(Int(size.width))x\(Int(size.height))-\(forward)-\(spec.signature)-\(Int(insets.top))-\(Int(insets.left))-\(Int(insets.bottom))-\(Int(insets.right))-bg:\(bgSig)-fg:\(fgSig)-\(isDark)-hl:\(hlSig)-sp:\(spokenSig)-mf:\(movingFocus.map(String.init) ?? "none")-uf:\(underFocus.map(String.init) ?? "none")-em:\(entitySig)-lp:\(listeningParagraphs.hashValue)"
        if context.coordinator.lastKey != key || context.coordinator.rig == nil {
            context.coordinator.rig?.teardown()
            let moving = PureReadPaginator.renderPageSnapshot(
                fullText: fullText,
                chapterTextKey: chapterTextKey,
                previewLayout: previewLayout,
                listeningParagraphs: listeningParagraphs,
                chapterTitle: chapterTitle,
                page: movingPage,
                isLastPage: movingIsLastPage,
                size: size,
                spec: spec,
                backgroundColor: resolvedBg,
                textColor: resolvedFg,
                insets: insets,
                highlights: highlights,
                activeSpokenText: activeSpokenText,
                activeSpokenAnchor: activeSpokenAnchor,
                isDark: isDark,
                focusedParagraphIndex: movingFocus,
                entityMarks: entityMarks
            )
            let underneath = PureReadPaginator.renderPageSnapshot(
                fullText: fullText,
                chapterTextKey: chapterTextKey,
                previewLayout: previewLayout,
                listeningParagraphs: listeningParagraphs,
                chapterTitle: chapterTitle,
                page: underPage,
                isLastPage: underIsLastPage,
                size: size,
                spec: spec,
                backgroundColor: resolvedBg,
                textColor: resolvedFg,
                insets: insets,
                highlights: highlights,
                activeSpokenText: activeSpokenText,
                activeSpokenAnchor: activeSpokenAnchor,
                isDark: isDark,
                focusedParagraphIndex: underFocus,
                entityMarks: entityMarks
            )
            context.coordinator.rig = MetalPageCurlRig(
                in: uiView,
                frontPage: moving,
                underPage: underneath,
                paperColor: resolvedBg
            )
            context.coordinator.lastKey = key
        }
        if let rig = context.coordinator.rig {
            uiView.isHidden = false
            uiView.backgroundColor = resolvedBg
            rig.layout(fraction: effectiveFraction, anchorY: anchorY)
        } else {
            uiView.isHidden = true
            uiView.backgroundColor = .clear
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.rig?.teardown()
        coordinator.rig = nil
    }
}

/// 点击区域九宫格动作（覆盖翻页、切章、目录、搜索、书签、朗读、编辑正文与净化开关）。
enum PureReadTapAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case prevPage = "上一页"
    case nextPage = "下一页"
    case toggleMenu = "呼出菜单"
    case prevChapter = "上一章"
    case nextChapter = "下一章"
    case openTOC = "打开目录"
    case openSearch = "书内搜索"
    case toggleBookmark = "添加书签"
    case toggleSpeech = "朗读开关"
    case editContent = "编辑正文"
    case toggleReplaceRules = "开关净化"
    case none = "无动作"

    var id: String { rawValue }
}

/// 常用阅读热区一键预设（标准 / 两侧均翻下一页 / 右手单手 / 左手单手）。
enum PureReadTapZonePreset: String, CaseIterable, Identifiable {
    case standard = "标准"
    case bothSidesNext = "两侧翻下页"
    case rightHand = "右手单手"
    case leftHand = "左手单手"

    var id: String { rawValue }

    var config: PureReadTapZoneConfig {
        switch self {
        case .standard:
            return PureReadTapZoneConfig()
        case .bothSidesNext:
            return PureReadTapZoneConfig(
                leftSplit: 0.30,
                rightSplit: 0.70,
                topSplit: 0.25,
                bottomSplit: 0.72,
                actions: [
                    .prevPage, .prevPage, .nextPage,
                    .nextPage, .toggleMenu, .nextPage,
                    .nextPage, .nextPage, .nextPage
                ]
            )
        case .rightHand:
            return PureReadTapZoneConfig(
                leftSplit: 0.26,
                rightSplit: 0.64,
                topSplit: 0.28,
                bottomSplit: 0.72,
                actions: [
                    .prevPage, .prevPage, .nextPage,
                    .prevPage, .toggleMenu, .nextPage,
                    .nextPage, .nextPage, .nextPage
                ]
            )
        case .leftHand:
            return PureReadTapZoneConfig(
                leftSplit: 0.36,
                rightSplit: 0.74,
                topSplit: 0.28,
                bottomSplit: 0.72,
                actions: [
                    .nextPage, .prevPage, .prevPage,
                    .nextPage, .toggleMenu, .prevPage,
                    .nextPage, .nextPage, .nextPage
                ]
            )
        }
    }
}

/// 九宫格分界线比例与各格动作配置（持久化于 UserDefaults）。
struct PureReadTapZoneConfig: Codable, Equatable, Sendable {
    static let storageKey = "pureread.tapZoneConfigJSON"

    var leftSplit: Double = 0.30
    var rightSplit: Double = 0.70
    var topSplit: Double = 0.30
    var bottomSplit: Double = 0.70
    /// 3x3 展平数组（行优先：0..8）
    var actions: [PureReadTapAction] = [
        .prevPage, .prevPage, .nextPage,
        .prevPage, .toggleMenu, .nextPage,
        .prevPage, .nextPage, .nextPage
    ]

    static func load(from defaults: UserDefaults = .standard) -> PureReadTapZoneConfig {
        guard let raw = defaults.string(forKey: storageKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PureReadTapZoneConfig.self, from: data),
              decoded.actions.count == 9 else {
            return PureReadTapZoneConfig()
        }
        return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self),
           let raw = String(data: data, encoding: .utf8) {
            defaults.set(raw, forKey: Self.storageKey)
        }
    }

    func action(at normalizedPoint: CGPoint) -> PureReadTapAction {
        let col: Int
        if normalizedPoint.x < leftSplit {
            col = 0
        } else if normalizedPoint.x > rightSplit {
            col = 2
        } else {
            col = 1
        }
        let row: Int
        if normalizedPoint.y < topSplit {
            row = 0
        } else if normalizedPoint.y > bottomSplit {
            row = 2
        } else {
            row = 1
        }
        let idx = row * 3 + col
        return actions.indices.contains(idx) ? actions[idx] : .toggleMenu
    }
}

/// 正文上的透明九宫格与可拖动分界线配置覆盖层。
struct PureReadTapZoneOverlayView: View {
    @Binding var config: PureReadTapZoneConfig
    let onDone: () -> Void

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let x1 = CGFloat(config.leftSplit) * w
            let x2 = CGFloat(config.rightSplit) * w
            let y1 = CGFloat(config.topSplit) * h
            let y2 = CGFloat(config.bottomSplit) * h

            let xs: [CGFloat] = [0, x1, x2, w]
            let ys: [CGFloat] = [0, y1, y2, h]

            ZStack {
                Color.black.opacity(0.32).ignoresSafeArea()

                ForEach(0..<9, id: \.self) { idx in
                    let r = idx / 3
                    let c = idx % 3
                    let cellW = max(10, xs[c + 1] - xs[c])
                    let cellH = max(10, ys[r + 1] - ys[r])
                    Button {
                        let all = PureReadTapAction.allCases
                        let current = config.actions[idx]
                        if let pos = all.firstIndex(of: current) {
                            config.actions[idx] = all[(pos + 1) % all.count]
                        }
                    } label: {
                        ZStack {
                            Rectangle()
                                .fill(colorForAction(config.actions[idx]).opacity(0.24))
                                .overlay(Rectangle().stroke(Color.white.opacity(0.65), lineWidth: 1))
                            Text(config.actions[idx].rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.55), in: Capsule())
                        }
                    }
                    .frame(width: cellW, height: cellH)
                    .position(x: xs[c] + cellW / 2, y: ys[r] + cellH / 2)
                }

                // 左侧竖向全线可拖动分界线（固定外层坐标系采样绝对坐标，杜绝二次累加漂移）
                dividerRail(vertical: true, span: h)
                    .position(x: x1, y: h / 2)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("tapZoneOverlaySpace")).onChanged { val in
                            config.leftSplit = min(max(0.15, Double(val.location.x / max(1, w))), config.rightSplit - 0.15)
                        }
                    )

                // 右侧竖向全线可拖动分界线
                dividerRail(vertical: true, span: h)
                    .position(x: x2, y: h / 2)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("tapZoneOverlaySpace")).onChanged { val in
                            config.rightSplit = max(min(0.85, Double(val.location.x / max(1, w))), config.leftSplit + 0.15)
                        }
                    )

                // 上侧横向全线可拖动分界线
                dividerRail(vertical: false, span: w)
                    .position(x: w / 2, y: y1)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("tapZoneOverlaySpace")).onChanged { val in
                            config.topSplit = min(max(0.15, Double(val.location.y / max(1, h))), config.bottomSplit - 0.15)
                        }
                    )

                // 下侧横向全线可拖动分界线
                dividerRail(vertical: false, span: w)
                    .position(x: w / 2, y: y2)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("tapZoneOverlaySpace")).onChanged { val in
                            config.bottomSplit = max(min(0.85, Double(val.location.y / max(1, h))), config.topSplit + 0.15)
                        }
                    )

                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        Text("点击格子切换 · 拖动分界线调节比例")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.76), in: Capsule())
                        Spacer()
                        Button("重置") {
                            PRHaptics.selection()
                            config = PureReadTapZoneConfig()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        Button("完成") { onDone() }
                            .readingProminentButtonStyle()
                            .controlSize(.small)
                    }
                    .padding(.horizontal)
                    .padding(.top, 12)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(PureReadTapZonePreset.allCases) { preset in
                                let active = preset.config == config
                                Button {
                                    PRHaptics.selection()
                                    withAnimation(PRMotion.snappy) {
                                        config = preset.config
                                    }
                                } label: {
                                    Text(preset.rawValue)
                                        .font(.caption.weight(active ? .semibold : .medium))
                                        .foregroundStyle(active ? .black : .white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(
                                            active ? Color.white : Color.black.opacity(0.62),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }

                    Spacer()
                }
            }
            .coordinateSpace(name: "tapZoneOverlaySpace")
        }
    }

    private func dividerRail(vertical: Bool, span: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(width: vertical ? 28 : span, height: vertical ? span : 28)
            Capsule()
                .fill(Color.white)
                .frame(width: vertical ? 8 : 48, height: vertical ? 48 : 8)
                .shadow(radius: 3)
        }
        .contentShape(Rectangle())
    }

    private func colorForAction(_ action: PureReadTapAction) -> Color {
        switch action {
        case .prevPage, .prevChapter: return Color(white: 0.28)
        case .nextPage, .nextChapter: return Color(white: 0.16)
        case .toggleMenu: return Color(white: 0.42)
        case .none: return Color(white: 0.56)
        case .openTOC, .openSearch, .toggleBookmark, .toggleSpeech, .editContent, .toggleReplaceRules:
            return Color.indigo.opacity(0.65)
        }
    }
}
