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

/// 简繁转换模式。
enum PureReadChineseConvertMode: String, CaseIterable, Identifiable, Sendable {
    case original = "原文"
    case simplified = "转简体"
    case traditional = "转繁体"

    var id: String { rawValue }

    func convert(_ text: String) -> String {
        switch self {
        case .original: return text
        case .simplified:
            let mutable = NSMutableString(string: text)
            CFStringTransform(mutable, nil, "Traditional-Simplified" as CFString, false)
            return mutable as String
        case .traditional:
            let mutable = NSMutableString(string: text)
            CFStringTransform(mutable, nil, "Simplified-Traditional" as CFString, false)
            return mutable as String
        }
    }
}

/// 单个分页片段。
struct PureReadPageSlice: Identifiable, Hashable, Sendable {
    let index: Int
    let range: NSRange
    let text: String
    var id: Int { index }
}

/// 基于 CoreText 的高速精确分页引擎。
enum PureReadPaginator {
    static func paginate(
        title: String,
        body: String,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        paragraphSpacing: CGFloat,
        contentSize: CGSize,
        fontName: String = "",
        letterSpacing: CGFloat = 0,
        justified: Bool = true
    ) -> [PureReadPageSlice] {
        let trimmed = body.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty, contentSize.width > 40, contentSize.height > 40 else {
            return [PureReadPageSlice(index: 0, range: NSRange(location: 0, length: 0), text: trimmed)]
        }

        let fullText = title.isEmpty ? trimmed : "\(title)\n\n\(trimmed)"
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = paragraphSpacing
        paragraphStyle.alignment = justified ? .justified : .left
        paragraphStyle.lineBreakMode = .byWordWrapping

        let fontKind = PureReadReaderFont.resolve(fontName)
        let font = fontKind.uiFont(size: fontSize, bold: false)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraphStyle
        ]
        if abs(letterSpacing) > 0.05 {
            attrs[.kern] = letterSpacing
        }
        let attr = NSMutableAttributedString(string: fullText, attributes: attrs)
        if !title.isEmpty {
            let titleRange = NSRange(location: 0, length: (title as NSString).length)
            attr.addAttribute(.font, value: fontKind.uiFont(size: fontSize + 4, bold: true), range: titleRange)
        }

        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let nsText = fullText as NSString
        let totalLength = nsText.length
        var offset = 0
        var pages: [PureReadPageSlice] = []
        let rect = CGRect(origin: .zero, size: contentSize)
        let path = CGPath(rect: rect, transform: nil)

        while offset < totalLength {
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            let length = max(1, visible.length)
            let clampedLength = min(length, totalLength - offset)
            let range = NSRange(location: offset, length: clampedLength)
            let sliceText = nsText.substring(with: range).trimmingCharacters(in: .newlines)
            pages.append(PureReadPageSlice(index: pages.count, range: range, text: sliceText))
            offset += clampedLength
        }

        return pages.isEmpty ? [PureReadPageSlice(index: 0, range: NSRange(location: 0, length: 0), text: fullText)] : pages
    }

    @MainActor
    static func renderPageSnapshot(
        text: String,
        chapterTitle: String? = nil,
        size: CGSize,
        fontSize: CGFloat,
        fontName: String = "",
        lineSpacing: CGFloat,
        paragraphSpacing: CGFloat = 12,
        letterSpacing: CGFloat = 0,
        justified: Bool = true,
        backgroundColor: UIColor,
        textColor: UIColor,
        insets: UIEdgeInsets
    ) -> UIImageView {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: max(1, size.width), height: max(1, size.height)))
        let img = renderer.image { ctx in
            backgroundColor.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            style.paragraphSpacing = paragraphSpacing
            style.alignment = justified ? .justified : .left
            style.lineBreakMode = .byWordWrapping
            let fontKind = PureReadReaderFont.resolve(fontName)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: fontKind.uiFont(size: fontSize, bold: false),
                .foregroundColor: textColor,
                .paragraphStyle: style
            ]
            if abs(letterSpacing) > 0.05 {
                attrs[.kern] = letterSpacing
            }
            let attributed = NSMutableAttributedString(string: text, attributes: attrs)
            if let title = chapterTitle, !title.isEmpty, text.hasPrefix(title) {
                let titleRange = NSRange(location: 0, length: (title as NSString).length)
                let titleStyle = NSMutableParagraphStyle()
                titleStyle.lineSpacing = max(4, lineSpacing * 0.5)
                titleStyle.paragraphSpacing = paragraphSpacing + 10
                titleStyle.alignment = .left
                attributed.addAttributes([
                    .font: fontKind.uiFont(size: fontSize + 5, bold: true),
                    .paragraphStyle: titleStyle
                ], range: titleRange)
            }
            let drawRect = CGRect(
                x: insets.left,
                y: insets.top,
                width: max(1, size.width - insets.left - insets.right),
                height: max(1, size.height - insets.top - insets.bottom)
            )
            attributed.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        let iv = UIImageView(image: img)
        iv.frame = CGRect(origin: .zero, size: size)
        return iv
    }
}

/// 驱动已迁入的 `MetalPageCurlRenderer` 的 SwiftUI 3D 翻页载体视图（支持正反向卷页、归一化手指锚点与像素级排版对齐）。
struct PureReadMetalCurlCanvasView: UIViewRepresentable {
    let frontText: String
    let backText: String
    var frontChapterTitle: String? = nil
    var backChapterTitle: String? = nil
    let fraction: CGFloat
    let anchorY: CGFloat?
    let forward: Bool
    let fontSize: CGFloat
    var fontName: String = ""
    let lineSpacing: CGFloat
    var paragraphSpacing: CGFloat = 12
    var letterSpacing: CGFloat = 0
    var justified: Bool = true
    let backgroundColor: UIColor
    let textColor: UIColor
    let horizontalPadding: CGFloat
    var verticalPadding: CGFloat = 10

    final class Coordinator {
        var rig: ReaderPageCurlRigProtocol?
        var lastKey: String = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = backgroundColor
        host.clipsToBounds = true
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let size = uiView.bounds.size
        guard size.width > 10, size.height > 10 else { return }
        let movingText = forward ? frontText : backText
        let underText = forward ? backText : frontText
        let movingTitle = forward ? frontChapterTitle : backChapterTitle
        let underTitle = forward ? backChapterTitle : frontChapterTitle
        let effectiveFraction = forward ? fraction : max(0, min(1, 1 - fraction))

        let key = "\(movingText.hashValue)-\(underText.hashValue)-\(Int(size.width))x\(Int(size.height))-\(forward)-\(Int(fontSize))-\(fontName)-\(Int(verticalPadding))"
        if context.coordinator.lastKey != key || context.coordinator.rig == nil {
            context.coordinator.rig?.teardown()
            let insets = UIEdgeInsets(top: verticalPadding, left: horizontalPadding, bottom: verticalPadding, right: horizontalPadding)
            let moving = PureReadPaginator.renderPageSnapshot(
                text: movingText,
                chapterTitle: movingTitle,
                size: size,
                fontSize: fontSize,
                fontName: fontName,
                lineSpacing: lineSpacing,
                paragraphSpacing: paragraphSpacing,
                letterSpacing: letterSpacing,
                justified: justified,
                backgroundColor: backgroundColor,
                textColor: textColor,
                insets: insets
            )
            let underneath = PureReadPaginator.renderPageSnapshot(
                text: underText,
                chapterTitle: underTitle,
                size: size,
                fontSize: fontSize,
                fontName: fontName,
                lineSpacing: lineSpacing,
                paragraphSpacing: paragraphSpacing,
                letterSpacing: letterSpacing,
                justified: justified,
                backgroundColor: backgroundColor,
                textColor: textColor,
                insets: insets
            )
            context.coordinator.rig = MetalPageCurlRig(
                in: uiView,
                frontPage: moving,
                underPage: underneath,
                paperColor: backgroundColor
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

                // 左侧竖向全线可拖动分界线（28pt 隐形拖轨 + minimumDistance: 0 防误触格子）
                dividerRail(vertical: true, span: h)
                    .position(x: x1, y: h / 2)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { val in
                            let newX = x1 + val.translation.width
                            config.leftSplit = min(max(0.15, Double(newX / w)), config.rightSplit - 0.15)
                        }
                    )

                // 右侧竖向全线可拖动分界线
                dividerRail(vertical: true, span: h)
                    .position(x: x2, y: h / 2)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { val in
                            let newX = x2 + val.translation.width
                            config.rightSplit = max(min(0.85, Double(newX / w)), config.leftSplit + 0.15)
                        }
                    )

                // 上侧横向全线可拖动分界线
                dividerRail(vertical: false, span: w)
                    .position(x: w / 2, y: y1)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { val in
                            let newY = y1 + val.translation.height
                            config.topSplit = min(max(0.15, Double(newY / h)), config.bottomSplit - 0.15)
                        }
                    )

                // 下侧横向全线可拖动分界线
                dividerRail(vertical: false, span: w)
                    .position(x: w / 2, y: y2)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { val in
                            let newY = y2 + val.translation.height
                            config.bottomSplit = max(min(0.85, Double(newY / h)), config.topSplit + 0.15)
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
