import PureReadFoundation
import SwiftUI
import UIKit

/// 原生跟手文字选择画布：
/// - 仅在文本/排版签名真正变化且无活跃选区时更新 `attributedText`，彻底解决拖动选区手柄时因 SwiftUI 重绘导致选择态丢失的问题；
/// - 通过 `selectedText` 与 `selectedRect` 实时回传选区内容及真实坐标矩形，供外层阅读器自动锁定翻页手势并在选区正上方/下方弹出跟手菜单。
struct PureReadSelectableTextCanvas: UIViewRepresentable {
    let text: String
    var chapterTitle: String? = nil
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let textColor: UIColor
    var fontName: String = ""
    var letterSpacing: CGFloat = 0
    var justified: Bool = true
    var highlights: [ReadingHighlight] = []
    var isDark: Bool = false
    @Binding var selectedText: String?
    @Binding var selectedRect: CGRect?
    let clearSelectionToken: UUID
    var onTap: ((CGPoint) -> Void)? = nil
    var onScrollWheelTurn: ((Int) -> Void)? = nil

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        @Binding var selectedText: String?
        @Binding var selectedRect: CGRect?
        var onTap: ((CGPoint) -> Void)?
        var onScrollWheelTurn: ((Int) -> Void)?
        weak var textView: UITextView?
        var lastRenderSignature: String = ""
        var lastClearToken: UUID = UUID()
        var lastSelectionActiveAt: Date = .distantPast
        var lastScrollWheelTurnAt: Date = .distantPast

        init(
            selectedText: Binding<String?>,
            selectedRect: Binding<CGRect?>,
            onTap: ((CGPoint) -> Void)?,
            onScrollWheelTurn: ((Int) -> Void)?
        ) {
            self._selectedText = selectedText
            self._selectedRect = selectedRect
            self.onTap = onTap
            self.onScrollWheelTurn = onScrollWheelTurn
        }

        @MainActor
        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            guard range.length > 0,
                  let nsText = textView.text as NSString?,
                  range.location + range.length <= nsText.length else {
                if selectedText != nil {
                    lastSelectionActiveAt = Date()
                    selectedText = nil
                    selectedRect = nil
                }
                return
            }
            lastSelectionActiveAt = Date()
            let picked = nsText.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = picked.isEmpty ? nil : picked
            if selectedText != normalized {
                selectedText = normalized
            }
            if let textRange = textView.selectedTextRange {
                let rects = textView.selectionRects(for: textRange)
                    .map(\.rect)
                    .filter { !$0.isEmpty && $0.width > 0.5 && $0.height > 0.5 }
                let union = rects.reduce(CGRect.null) { $0.union($1) }
                let nextRect = !union.isNull ? union : textView.firstRect(for: textRange)
                if let prev = selectedRect {
                    let moved = abs(prev.minX - nextRect.minX) > 2
                        || abs(prev.minY - nextRect.minY) > 2
                        || abs(prev.width - nextRect.width) > 2
                        || abs(prev.height - nextRect.height) > 2
                    if moved { selectedRect = nextRect }
                } else {
                    selectedRect = nextRect
                }
            }
        }

        @MainActor
        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let tv = textView else { return }
            guard tv.selectedRange.length == 0,
                  selectedText == nil,
                  Date().timeIntervalSince(lastSelectionActiveAt) > 0.25 else {
                return
            }
            onTap?(gesture.location(in: tv))
        }

        @MainActor
        @objc func handlePointerScroll(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .changed || gesture.state == .ended else { return }
            let now = Date()
            guard now.timeIntervalSince(lastScrollWheelTurnAt) > 0.28 else { return }
            let translation = gesture.translation(in: gesture.view)
            let dominant = abs(translation.x) > abs(translation.y) ? translation.x : translation.y
            guard abs(dominant) > 22 else { return }
            lastScrollWheelTurnAt = now
            gesture.setTranslation(.zero, in: gesture.view)
            // 向下/向左滚动翻下一页，向上/向右滚动翻上一页
            onScrollWheelTurn?(dominant < 0 ? 1 : -1)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    /// 禁用系统默认弹出复制/查找气泡，避免与纯阅跟手选区菜单重叠冲突。
    final class SilentMenuTextView: UITextView {
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            selectedText: $selectedText,
            selectedRect: $selectedRect,
            onTap: onTap,
            onScrollWheelTurn: onScrollWheelTurn
        )
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = SilentMenuTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = []
        tv.delegate = context.coordinator
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)

        // 鼠标滚轮 & 触控板双指滚动翻页（不影响触摸手势）
        let scrollPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePointerScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.allowedTouchTypes = []
        scrollPan.delegate = context.coordinator
        tv.addGestureRecognizer(scrollPan)

        context.coordinator.textView = tv
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onScrollWheelTurn = onScrollWheelTurn
        context.coordinator.textView = uiView

        if context.coordinator.lastClearToken != clearSelectionToken {
            context.coordinator.lastClearToken = clearSelectionToken
            if uiView.selectedRange.length > 0 {
                context.coordinator.lastSelectionActiveAt = Date()
                uiView.selectedRange = NSRange(location: 0, length: 0)
            }
            if selectedText != nil {
                DispatchQueue.main.async {
                    self.selectedText = nil
                    self.selectedRect = nil
                }
            }
        }

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        textColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let hlSig = highlights.map { "\($0.id):\($0.color.rawValue):\($0.style.rawValue):\($0.quote.count)" }.joined(separator: ",")
        let signature = "\(text.hashValue)|\(text.count)|\(chapterTitle ?? "")|\(fontName)|\(Int(fontSize * 10))|\(Int(lineSpacing * 10))|\(Int(paragraphSpacing * 10))|\(Int(letterSpacing * 10))|\(justified)|\(isDark)|\(Int(r * 255))-\(Int(g * 255))-\(Int(b * 255))|\(hlSig.hashValue)"

        guard context.coordinator.lastRenderSignature != signature else { return }
        context.coordinator.lastRenderSignature = signature

        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        style.alignment = justified ? .justified : .left
        style.lineBreakMode = .byWordWrapping

        let fontKind = PureReadReaderFont.resolve(fontName)
        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: fontKind.uiFont(size: fontSize, bold: false),
            .foregroundColor: textColor,
            .paragraphStyle: style
        ]
        if abs(letterSpacing) > 0.05 {
            baseAttrs[.kern] = letterSpacing
        }

        let attributed = NSMutableAttributedString(string: text, attributes: baseAttrs)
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

        // 内联渲染本章所有保存的彩色高亮 / 下划线 / 波浪线
        if !highlights.isEmpty {
            let nsText = text as NSString
            for hl in highlights {
                let needle = hl.quote.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !needle.isEmpty else { continue }
                var searchRange = NSRange(location: 0, length: nsText.length)
                let rgb = hl.color.rgb(isDark: isDark)
                let tint = UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1.0)
                while searchRange.location < nsText.length {
                    let found = nsText.range(of: needle, options: [], range: searchRange)
                    guard found.location != NSNotFound, found.length > 0 else { break }
                    switch hl.style {
                    case .marker:
                        attributed.addAttribute(
                            .backgroundColor,
                            value: tint.withAlphaComponent(isDark ? 0.34 : 0.36),
                            range: found
                        )
                    case .underline:
                        attributed.addAttributes([
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                            .underlineColor: tint
                        ], range: found)
                    case .wavy:
                        attributed.addAttributes([
                            .underlineStyle: (NSUnderlineStyle.patternDot.rawValue | NSUnderlineStyle.thick.rawValue),
                            .underlineColor: tint
                        ], range: found)
                    }
                    let nextLoc = found.location + found.length
                    searchRange = NSRange(location: nextLoc, length: max(0, nsText.length - nextLoc))
                }
            }
        }
        uiView.attributedText = attributed
    }
}

/// 选中文字后锚定在选区正上方/下方的完整跟手浮窗菜单：
/// - 顶行：一键划线胶囊 + 5 色高亮圆点 + 3 种样式图标（荧光 / 下划线 / 波浪线）；
/// - 底行：2×5 图标网格（复制 / 写想法 / AI 释义 / 查词典 / 翻译 / 朗读 / 金句卡 / 搜本书 / 净化 / 取消）。
struct PureReadFloatingSelectionCallout: View {
    @Environment(\.colorScheme) private var colorScheme

    let selectedText: String
    let activeColor: HighlightColor
    let activeStyle: HighlightStyle
    let onQuickHighlight: (HighlightColor, HighlightStyle) -> Void
    let onCopy: () -> Void
    let onNote: () -> Void
    let onAIExplain: () -> Void
    let onDictionary: () -> Void
    let onTranslate: () -> Void
    let onSpeak: () -> Void
    let onQuoteCard: () -> Void
    let onSearchInBook: () -> Void
    let onReplaceRule: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            // 顶行：一键划线 + 5 色圆点 + 3 种样式
            HStack(spacing: 8) {
                Button {
                    onQuickHighlight(activeColor, activeStyle)
                } label: {
                    let rgb = activeColor.rgb(isDark: colorScheme == .dark)
                    Text("划线")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(red: rgb.red, green: rgb.green, blue: rgb.blue).opacity(0.45), in: Capsule())
                }
                .buttonStyle(.plain)

                HStack(spacing: 7) {
                    ForEach(HighlightColor.allCases, id: \.self) { color in
                        let rgb = color.rgb(isDark: colorScheme == .dark)
                        let isSelected = color == activeColor
                        Button {
                            onQuickHighlight(color, activeStyle)
                        } label: {
                            Circle()
                                .fill(Color(red: rgb.red, green: rgb.green, blue: rgb.blue))
                                .frame(width: 20, height: 20)
                                .overlay {
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(ReadingTheme.ink, lineWidth: 1.8)
                                            .padding(-2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(color.displayName)
                    }
                }

                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(width: 0.5, height: 18)

                HStack(spacing: 6) {
                    styleButton(.marker, icon: "highlighter", label: "荧光")
                    styleButton(.underline, icon: "underline", label: "下划线")
                    styleButton(.wavy, icon: "scribble.variable", label: "波浪线")
                }
            }

            Rectangle()
                .fill(ReadingTheme.separator)
                .frame(height: 0.5)

            // 底行：5 列 × 2 行完整操作网格
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 8) {
                gridAction("复制", icon: "doc.on.doc", action: onCopy)
                gridAction("写想法", icon: "square.and.pencil", action: onNote)
                gridAction("AI 释义", icon: "sparkles", action: onAIExplain)
                gridAction("查词典", icon: "character.book.closed", action: onDictionary)
                gridAction("翻译", icon: "character.bubble", action: onTranslate)
                gridAction("朗读", icon: "speaker.wave.2", action: onSpeak)
                gridAction("金句卡", icon: "quote.opening", action: onQuoteCard)
                gridAction("搜本书", icon: "magnifyingglass", action: onSearchInBook)
                gridAction("净化", icon: "line.3.horizontal.decrease.circle", action: onReplaceRule)
                gridAction("取消", icon: "xmark", action: onCancel)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 344)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(0.20), radius: 16, y: 6)
    }

    private func styleButton(_ style: HighlightStyle, icon: String, label: String) -> some View {
        let active = style == activeStyle
        return Button {
            onQuickHighlight(activeColor, style)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.ink)
                .frame(width: 24, height: 24)
                .background(active ? ReadingTheme.accentFill : Color.clear, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func gridAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .frame(height: 18)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(ReadingTheme.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
