import CoreText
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

/// 阅读器可选字体族。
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

    func uiFont(size: CGFloat, bold: Bool = false) -> UIFont {
        if self == .system {
            return bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
        }
        if let custom = UIFont(name: rawValue, size: size) {
            if bold, let desc = custom.fontDescriptor.withSymbolicTraits(.traitBold) {
                return UIFont(descriptor: desc, size: size)
            }
            return custom
        }
        return bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
    }

    static func resolve(_ raw: String) -> PureReadReaderFont {
        PureReadReaderFont(rawValue: raw) ?? .system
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
struct PureReadTypographySpec: Equatable, Sendable {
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

    var signature: String {
        "\(fontName)|\(fontWeightMode)|\(Int(fontSize * 10))|\(Int(lineSpacing * 10))|\(Int(paragraphSpacing * 10))|\(Int(letterSpacing * 10))|\(justified)|\(cjkAutoSpacing)|\(underlineMode)|\(titleMode)|\(Int(titleFontDelta * 10))|\(Int(titleTopSpacing * 10))|\(Int(titleBottomSpacing * 10))"
    }

    func bodyUIFont() -> UIFont {
        let kind = PureReadReaderFont.resolve(fontName)
        if fontWeightMode > 0 {
            return kind.uiFont(size: fontSize, bold: true)
        }
        if fontWeightMode < 0 && kind == .system {
            return UIFont.systemFont(ofSize: fontSize, weight: .light)
        }
        return kind.uiFont(size: fontSize, bold: false)
    }

    func titleUIFont() -> UIFont {
        let kind = PureReadReaderFont.resolve(fontName)
        return kind.uiFont(size: max(12, fontSize + titleFontDelta), bold: true)
    }
}

extension NSAttributedString.Key {
    static let pureReadFootnoteLabel = NSAttributedString.Key("PureReadFootnoteLabel")
    static let pureReadImageFilename = NSAttributedString.Key("PureReadImageFilename")
    static let pureReadImageAlt = NSAttributedString.Key("PureReadImageAlt")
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
        guard !entityMarks.isEmpty,
              glyphsToShow.length > 0,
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
                let y = origin.y + rect.minY + lineH - 0.5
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

/// 整章排版结果（保留完整未截断的章节文本与逐页垂直窗口，防止段中分页破坏末行两端对齐）。
struct PureReadChapterLayout: Sendable {
    let fullText: String
    let chapterTitle: String?
    let pages: [PureReadPageSlice]
}

/// 基于 TextKit 1 (`NSLayoutManager`) 的单引擎精确分页与渲染器：
/// 分页表、主正文 `UITextView`、跟手拖页快照与 3D 卷页全部共用同一套 `NSLayoutManager` 整章排版，彻底杜绝行距/段距/两端对齐跳变。
enum PureReadPaginator {
    private static let imageTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:([^|\]]+)(?:\|([^\]]*))?\]\]"#)
    private static let footnoteMarkerRegex = try? NSRegularExpression(pattern: #"\[注\d+\]"#)
    private static let protectedTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:[^\]]+\]\]|\[注\d+\]"#)

    @MainActor
    private static let snapshotCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 28
        return c
    }()

    /// 在中英文与数字边界自动插入轻量间距（保护 EPUB `[[IMG:...]]` 与 `[注N]` 富媒体标记不被拆开）。
    static func applyCJKAutoSpacing(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if (text.contains("[[IMG:") || text.contains("[注")), let regex = protectedTokenRegex {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var result = ""
                result.reserveCapacity(text.count + text.count / 16)
                var cursor = 0
                for match in matches {
                    if match.range.location > cursor {
                        let segment = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                        result += applyCJKAutoSpacingPlain(segment)
                    }
                    result += ns.substring(with: match.range)
                    cursor = NSMaxRange(match.range)
                }
                if cursor < ns.length {
                    result += applyCJKAutoSpacingPlain(ns.substring(from: cursor))
                }
                return result
            }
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

    /// 唯一规范的富文本构造器（分页器、UITextView、跟手拖页与 3D 卷页全部共用）。
    static func buildAttributedString(
        text: String,
        chapterTitle: String? = nil,
        spec: PureReadTypographySpec,
        textColor: UIColor,
        highlights: [PureReadInlineHighlight] = [],
        activeSpokenText: String? = nil,
        isDark: Bool = false,
        focusedParagraphIndex: Int? = nil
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

        // 1. EPUB 插图标记 [[IMG:filename|alt]] -> 确定性文本样式插图胶囊（TextKit 1 排版零跳变）
        if text.contains("[[IMG:"), let imgRegex = imageTokenRegex {
            let rawNS = attributed.string as NSString
            let matches = imgRegex.matches(in: attributed.string, range: NSRange(location: 0, length: rawNS.length))
            let imgTint = isDark
                ? UIColor(red: 0.62, green: 0.78, blue: 0.98, alpha: 1.0)
                : UIColor(red: 0.15, green: 0.43, blue: 0.75, alpha: 1.0)
            let imgBg = textColor.withAlphaComponent(isDark ? 0.14 : 0.07)
            let imgFont = UIFont.systemFont(ofSize: max(12, spec.fontSize - 2), weight: .medium)
            let imgParaStyle = NSMutableParagraphStyle()
            imgParaStyle.lineSpacing = max(4, spec.lineSpacing * 0.6)
            imgParaStyle.paragraphSpacingBefore = 4
            imgParaStyle.paragraphSpacing = max(10, spec.paragraphSpacing)
            imgParaStyle.alignment = .center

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
                let caption = alt.isEmpty ? " 🖼 点击查看插图 " : " 🖼 点击查看插图：\(alt) "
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

        // 3. EPUB 引文块（"▎ " 前缀行：缩进 + 柔和墨色）
        let allParagraphs = paragraphRanges(in: finalString)
        if finalString.contains("▎") {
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

        // 5. 划线高亮
        if !highlights.isEmpty {
            for hl in highlights {
                let needle = hl.quote.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !needle.isEmpty else { continue }
                var searchRange = NSRange(location: 0, length: nsText.length)
                while searchRange.location < nsText.length {
                    let found = nsText.range(of: needle, options: [], range: searchRange)
                    guard found.location != NSNotFound, found.length > 0 else { break }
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
                    let nextLoc = found.location + found.length
                    searchRange = NSRange(location: nextLoc, length: max(0, nsText.length - nextLoc))
                }
            }
        }

        // 6. 朗读句背景高亮
        if let spokenRaw = activeSpokenText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !spokenRaw.isEmpty {
            let spokenBg = isDark
                ? UIColor(red: 0.92, green: 0.72, blue: 0.30, alpha: 0.26)
                : UIColor(red: 0.95, green: 0.78, blue: 0.32, alpha: 0.30)
            let directRange = nsText.range(of: spokenRaw, options: [])
            if directRange.location != NSNotFound, directRange.length > 0 {
                attributed.addAttribute(.backgroundColor, value: spokenBg, range: directRange)
            } else {
                // 兼容简繁或标点净化微差：回退按前 18 字片段精准定位所属句/段
                let probe = String(spokenRaw.prefix(min(18, spokenRaw.count)))
                if probe.count >= 4 {
                    let approx = nsText.range(of: probe, options: [])
                    if approx.location != NSNotFound {
                        let extendLen = min(nsText.length - approx.location, max(approx.length, spokenRaw.count))
                        let highlightRange = NSRange(location: approx.location, length: extendLen)
                        attributed.addAttribute(.backgroundColor, value: spokenBg, range: highlightRange)
                    }
                }
            }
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

        return attributed
    }

    /// 单引擎 TextKit 1 整章排版分页：与 `UITextView(usingTextLayoutManager: false)` 使用完全一致的 `NSLayoutManager` 行框测量。
    @MainActor
    static func layoutChapter(
        title: String,
        body: String,
        spec: PureReadTypographySpec,
        contentSize: CGSize
    ) -> PureReadChapterLayout {
        let processedBody = spec.cjkAutoSpacing ? applyCJKAutoSpacing(body) : body
        let trimmed = processedBody.trimmingCharacters(in: .newlines)
        let effectiveTitle = spec.titleMode == 2 ? "" : title
        let chapterTitle: String? = effectiveTitle.isEmpty ? nil : effectiveTitle
        let fullText = effectiveTitle.isEmpty ? trimmed : "\(effectiveTitle)\n\(trimmed)"

        let attr = buildAttributedString(
            text: fullText,
            chapterTitle: chapterTitle,
            spec: spec,
            textColor: .label
        )

        guard !fullText.isEmpty, contentSize.width > 40, contentSize.height > 40 else {
            let renderedText = attr.string
            let paraCount = paragraphRanges(in: renderedText).count
            return PureReadChapterLayout(
                fullText: fullText,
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
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = true
        layoutManager.hyphenationFactor = 0
        layoutManager.allowsNonContiguousLayout = false
        let container = NSTextContainer(size: CGSize(width: contentSize.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)

        // 使用与正文画布完全一致的 UITextView 挂载 TextKit 1，保证 iOS 显示倍率下的逐行取整与正文 100% 像素一致，彻底消除多页累计漂移
        let measuringTV = UITextView(frame: CGRect(origin: .zero, size: contentSize), textContainer: container)
        measuringTV.isScrollEnabled = true
        measuringTV.textContainerInset = .zero
        measuringTV.textContainer.lineFragmentPadding = 0
        measuringTV.layoutManager.usesFontLeading = true
        measuringTV.layoutManager.hyphenationFactor = 0
        measuringTV.layoutManager.allowsNonContiguousLayout = false
        measuringTV.attributedText = attr
        measuringTV.textContainer.size = CGSize(width: contentSize.width, height: .greatestFiniteMagnitude)
        measuringTV.layoutManager.ensureLayout(for: measuringTV.textContainer)

        let fullGlyphRange = measuringTV.layoutManager.glyphRange(for: measuringTV.textContainer)
        struct LineBox {
            let rect: CGRect
            let usedRect: CGRect
            let charRange: NSRange
        }
        var lines: [LineBox] = []
        lines.reserveCapacity(128)
        layoutManager.enumerateLineFragments(forGlyphRange: fullGlyphRange) { rect, usedRect, _, glyphRange, _ in
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            lines.append(LineBox(rect: rect, usedRect: usedRect, charRange: charRange))
        }

        guard !lines.isEmpty else {
            let renderedText = attr.string
            let paraCount = paragraphRanges(in: renderedText).count
            return PureReadChapterLayout(
                fullText: fullText,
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

        let nsText = attr.string as NSString
        let paraRanges = paragraphRanges(in: attr.string)
        let hasLeadingTitlePara = (spec.titleMode != 2 && !(chapterTitle ?? "").isEmpty && paraRanges.count > 1)
        var pages: [PureReadPageSlice] = []
        var lineIdx = 0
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
            if !paraRanges.isEmpty {
                var matchedIndices: [Int] = []
                let pageEnd = NSMaxRange(pageRange)
                for (pIdx, pRange) in paraRanges.enumerated() {
                    if NSMaxRange(pRange) > pageRange.location && pRange.location < pageEnd {
                        matchedIndices.append(pIdx)
                    } else if pRange.location >= pageEnd {
                        break
                    }
                }
                if let first = matchedIndices.first, let last = matchedIndices.last {
                    if pages.isEmpty && hasLeadingTitlePara && first == 0 && matchedIndices.count > 1 {
                        firstParaIdx = matchedIndices[1]
                    } else {
                        firstParaIdx = first
                    }
                    lastParaIdx = last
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
            fullText: fullText,
            chapterTitle: chapterTitle,
            pages: pages
        )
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
            return "\(hl.quote.hashValue):\(hl.quote.count):\(hl.styleRaw):\(rgbaCacheKey(resolvedTint))"
        }.joined(separator: ",")
    }

    static func entityMarksCacheKey(_ marks: [PureReadInlineEntityMark]) -> String {
        guard !marks.isEmpty else { return "" }
        return "\(marks.count):\(marks.hashValue)"
    }

    /// 使用与 `UITextView` 完全一致的 TextKit 1 `NSLayoutManager` 整章排版渲染指定页位图，确保拖页/卷页与落页零跳变。
    @MainActor
    static func renderPageImage(
        fullText: String,
        chapterTitle: String? = nil,
        page: PureReadPageSlice,
        size: CGSize,
        spec: PureReadTypographySpec,
        backgroundColor: UIColor,
        textColor: UIColor,
        insets: UIEdgeInsets,
        highlights: [PureReadInlineHighlight] = [],
        activeSpokenText: String? = nil,
        isDark: Bool = false,
        focusedParagraphIndex: Int? = nil,
        entityMarks: [PureReadInlineEntityMark] = []
    ) -> UIImage {
        let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolvedBg = backgroundColor.resolvedColor(with: trait)
        let resolvedFg = textColor.resolvedColor(with: trait)
        let bgSig = rgbaCacheKey(resolvedBg)
        let fgSig = rgbaCacheKey(resolvedFg)
        let hlSig = highlightsCacheKey(highlights, trait: trait)
        let spokenSig = activeSpokenText.map { "\($0.hashValue):\($0.count)" } ?? ""
        let focusSig = focusedParagraphIndex.map(String.init) ?? "none"
        let entitySig = entityMarksCacheKey(entityMarks)
        let cacheKey = "\(fullText.hashValue)|\(fullText.count)|\(chapterTitle?.hashValue ?? 0)|p\(page.index)|\(Int(page.originY * 10))|\(Int(page.visibleHeight * 10))|\(Int(size.width))x\(Int(size.height))|\(spec.signature)|\(Int(insets.top))-\(Int(insets.left))-\(Int(insets.bottom))-\(Int(insets.right))|bg:\(bgSig)|fg:\(fgSig)|\(isDark)|hl:\(hlSig)|sp:\(spokenSig)|f:\(focusSig)|em:\(entitySig)" as NSString
        if let cached = snapshotCache.object(forKey: cacheKey) {
            return cached
        }

        let safeSize = CGSize(width: max(1, size.width), height: max(1, size.height))
        let drawWidth = max(1, safeSize.width - insets.left - insets.right)
        let attributed = buildAttributedString(
            text: fullText,
            chapterTitle: chapterTitle,
            spec: spec,
            textColor: resolvedFg,
            highlights: highlights,
            activeSpokenText: activeSpokenText,
            isDark: isDark,
            focusedParagraphIndex: focusedParagraphIndex
        )
        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = PureReadEntityUnderlineLayoutManager()
        layoutManager.usesFontLeading = true
        layoutManager.hyphenationFactor = 0
        let container = NSTextContainer(size: CGSize(width: drawWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        if !entityMarks.isEmpty {
            layoutManager.updateEntityMarks(
                entityMarks,
                color: resolvedFg.withAlphaComponent(isDark ? 0.44 : 0.38)
            )
        }
        layoutManager.ensureLayout(for: container)

        let fullGlyphRange = layoutManager.glyphRange(for: container)
        let renderer = UIGraphicsImageRenderer(size: safeSize)
        let img = renderer.image { ctx in
            resolvedBg.setFill()
            ctx.fill(CGRect(origin: .zero, size: safeSize))
            let clipHeight = min(max(1, page.visibleHeight), max(1, safeSize.height - insets.top - insets.bottom))
            ctx.cgContext.saveGState()
            ctx.cgContext.clip(to: CGRect(x: insets.left, y: insets.top, width: drawWidth, height: clipHeight))
            let drawOrigin = CGPoint(x: insets.left, y: insets.top - page.originY)
            layoutManager.drawBackground(forGlyphRange: fullGlyphRange, at: drawOrigin)
            layoutManager.drawGlyphs(forGlyphRange: fullGlyphRange, at: drawOrigin)
            ctx.cgContext.restoreGState()
        }
        snapshotCache.setObject(img, forKey: cacheKey)
        return img
    }

    @MainActor
    static func renderPageSnapshot(
        fullText: String,
        chapterTitle: String? = nil,
        page: PureReadPageSlice,
        size: CGSize,
        spec: PureReadTypographySpec,
        backgroundColor: UIColor,
        textColor: UIColor,
        insets: UIEdgeInsets,
        highlights: [PureReadInlineHighlight] = [],
        activeSpokenText: String? = nil,
        isDark: Bool = false,
        focusedParagraphIndex: Int? = nil,
        entityMarks: [PureReadInlineEntityMark] = []
    ) -> UIImageView {
        let img = renderPageImage(
            fullText: fullText,
            chapterTitle: chapterTitle,
            page: page,
            size: size,
            spec: spec,
            backgroundColor: backgroundColor,
            textColor: textColor,
            insets: insets,
            highlights: highlights,
            activeSpokenText: activeSpokenText,
            isDark: isDark,
            focusedParagraphIndex: focusedParagraphIndex,
            entityMarks: entityMarks
        )
        let iv = UIImageView(image: img)
        iv.frame = CGRect(origin: .zero, size: size)
        return iv
    }
}

/// 轻量内联高亮描述（解耦 `PureReadPaginator` 与外部存储模型）。
struct PureReadInlineHighlight {
    let quote: String
    /// 0 荧光标记，1 单下划线，2 波浪/点线
    let styleRaw: Int
    let tint: UIColor
}

/// 驱动已迁入的 `MetalPageCurlRenderer` 的 SwiftUI 3D 翻页载体视图（复用整章 TextKit 1 像素级快照，零跳变）。
struct PureReadMetalCurlCanvasView: UIViewRepresentable {
    let fullText: String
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
    var isDark: Bool = false
    var focusedParagraphIndex: Int? = nil
    var entityMarks: [PureReadInlineEntityMark] = []

    final class Coordinator {
        var rig: ReaderPageCurlRigProtocol?
        var lastKey: String = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        host.backgroundColor = backgroundColor.resolvedColor(with: trait)
        host.clipsToBounds = true
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let size = uiView.bounds.size
        guard size.width > 10, size.height > 10 else { return }
        let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolvedBg = backgroundColor.resolvedColor(with: trait)
        let resolvedFg = textColor.resolvedColor(with: trait)
        uiView.backgroundColor = resolvedBg

        let movingPage = forward ? frontPage : backPage
        let underPage = forward ? backPage : frontPage
        let effectiveFraction = forward ? fraction : max(0, min(1, 1 - fraction))
        let frontFocus = focusedParagraphIndex
        let backFocus = focusedParagraphIndex != nil ? backPage.firstParagraphIndex : nil
        let movingFocus = forward ? frontFocus : backFocus
        let underFocus = forward ? backFocus : frontFocus

        let bgSig = PureReadPaginator.rgbaCacheKey(resolvedBg)
        let fgSig = PureReadPaginator.rgbaCacheKey(resolvedFg)
        let hlSig = PureReadPaginator.highlightsCacheKey(highlights, trait: trait)
        let spokenSig = activeSpokenText.map { "\($0.hashValue):\($0.count)" } ?? ""
        let entitySig = PureReadPaginator.entityMarksCacheKey(entityMarks)
        let key = "\(fullText.hashValue)-\(fullText.count)-p\(movingPage.index)-p\(underPage.index)-\(Int(size.width))x\(Int(size.height))-\(forward)-\(spec.signature)-\(Int(insets.top))-\(Int(insets.left))-\(Int(insets.bottom))-\(Int(insets.right))-bg:\(bgSig)-fg:\(fgSig)-\(isDark)-hl:\(hlSig)-sp:\(spokenSig)-mf:\(movingFocus.map(String.init) ?? "none")-uf:\(underFocus.map(String.init) ?? "none")-em:\(entitySig)"
        if context.coordinator.lastKey != key || context.coordinator.rig == nil {
            context.coordinator.rig?.teardown()
            let moving = PureReadPaginator.renderPageSnapshot(
                fullText: fullText,
                chapterTitle: chapterTitle,
                page: movingPage,
                size: size,
                spec: spec,
                backgroundColor: resolvedBg,
                textColor: resolvedFg,
                insets: insets,
                highlights: highlights,
                activeSpokenText: activeSpokenText,
                isDark: isDark,
                focusedParagraphIndex: movingFocus,
                entityMarks: entityMarks
            )
            let underneath = PureReadPaginator.renderPageSnapshot(
                fullText: fullText,
                chapterTitle: chapterTitle,
                page: underPage,
                size: size,
                spec: spec,
                backgroundColor: resolvedBg,
                textColor: resolvedFg,
                insets: insets,
                highlights: highlights,
                activeSpokenText: activeSpokenText,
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
        context.coordinator.rig?.layout(fraction: effectiveFraction, anchorY: anchorY)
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

                VStack {
                    HStack(spacing: 10) {
                        Text("点击格子切换 · 拖动任意分界线调节比例")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.76), in: Capsule())
                        Spacer()
                        Button("重置") {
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
                    .padding()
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
