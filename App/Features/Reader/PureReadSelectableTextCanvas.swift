import PureReadFoundation
import SwiftUI
import UIKit

/// 原生跟手文字选择画布（单引擎整章 TextKit 1 + 精确行框遮罩）：
/// - 整章富文本一次排版完成，翻页仅无动画平移 `contentOffset.y` 与遮罩窗口，彻底消除段中末行两端对齐跳变与首帧重排抖动；
/// - 通过 `selectedText` 与 `selectedRect` 实时回传选区内容及可视区坐标矩形，供外层阅读器锁定翻页并锚定浮窗菜单。
struct PureReadSelectableTextCanvas: UIViewRepresentable {
    let fullText: String
    var chapterTitle: String? = nil
    let pageOriginY: CGFloat
    let pageVisibleHeight: CGFloat
    let viewportWidth: CGFloat
    let spec: PureReadTypographySpec
    let textColor: UIColor
    var highlights: [ReadingHighlight] = []
    var activeSpokenText: String? = nil
    var showParagraphPlayButtons: Bool = false
    var isDark: Bool = false
    @Binding var selectedText: String?
    @Binding var selectedRect: CGRect?
    let clearSelectionToken: UUID
    var onTap: ((CGPoint) -> Void)? = nil
    var onSpeakParagraph: ((String) -> Void)? = nil
    var onScrollWheelTurn: ((Int) -> Void)? = nil

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        @Binding var selectedText: String?
        @Binding var selectedRect: CGRect?
        var onTap: ((CGPoint) -> Void)?
        var onSpeakParagraph: ((String) -> Void)?
        var onScrollWheelTurn: ((Int) -> Void)?
        weak var textView: SilentMenuTextView?
        var lastRenderSignature: String = ""
        var lastParagraphButtonsSignature: String = ""
        var lastClearToken: UUID = UUID()
        var lastSelectionActiveAt: Date = .distantPast
        var lastScrollWheelTurnAt: Date = .distantPast

        init(
            selectedText: Binding<String?>,
            selectedRect: Binding<CGRect?>,
            onTap: ((CGPoint) -> Void)?,
            onSpeakParagraph: ((String) -> Void)?,
            onScrollWheelTurn: ((Int) -> Void)?
        ) {
            self._selectedText = selectedText
            self._selectedRect = selectedRect
            self.onTap = onTap
            self.onSpeakParagraph = onSpeakParagraph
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
                let rawRect = !union.isNull ? union : textView.firstRect(for: textRange)
                // 转换到当前可视页坐标（扣除整章 contentOffset.y）
                let nextRect = rawRect.offsetBy(dx: 0, dy: -textView.contentOffset.y)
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
            let raw = gesture.location(in: tv)
            // 若点击落在段首朗读小按钮热区内，不触发正文翻页/呼出菜单
            for btn in tv.paragraphPlayButtons where !btn.isHidden {
                if btn.frame.insetBy(dx: -6, dy: -6).contains(raw) {
                    return
                }
            }
            onTap?(CGPoint(x: raw.x, y: raw.y - tv.contentOffset.y))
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
            onScrollWheelTurn?(dominant < 0 ? 1 : -1)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    /// 禁用系统默认弹出复制/查找气泡，并在 layoutSubviews 中彻底屏蔽 UIKit 隐式排版动画与页窗口遮罩同步。
    final class SilentMenuTextView: UITextView {
        private let pageMaskLayer = CALayer()
        var targetOriginY: CGFloat = 0
        var targetVisibleHeight: CGFloat = 0
        var paragraphPlayButtons: [UIButton] = []

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            false
        }

        func configurePageMask() {
            pageMaskLayer.backgroundColor = UIColor.black.cgColor
            layer.mask = pageMaskLayer
        }

        func applyPageWindow(originY: CGFloat, visibleHeight: CGFloat) {
            targetOriginY = originY
            targetVisibleHeight = visibleHeight
            UIView.performWithoutAnimation {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let minBottomInset = max(bounds.height + 200, 1200)
                if abs(textContainerInset.bottom - minBottomInset) > 1 {
                    textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: minBottomInset, right: 0)
                }
                if abs(contentOffset.y - originY) > 0.25 || contentOffset.x != 0 {
                    setContentOffset(CGPoint(x: 0, y: originY), animated: false)
                }
                let clipH = visibleHeight > 1 ? min(max(bounds.height, visibleHeight), visibleHeight) : bounds.height
                pageMaskLayer.frame = CGRect(
                    x: 0,
                    y: originY,
                    width: max(bounds.width, 1),
                    height: max(clipH, 1)
                )
                CATransaction.commit()
            }
        }

        /// 在朗读模式下，在当前可见页每一段的段首缩进位渲染精致的播控小圆钮（零正文重排，点击即从该段起播）。
        func refreshParagraphPlayButtons(
            enabled: Bool,
            chapterTitle: String?,
            activeSpokenText: String?,
            textColor: UIColor,
            isDark: Bool,
            onSpeak: ((String) -> Void)?
        ) {
            for btn in paragraphPlayButtons {
                btn.removeFromSuperview()
            }
            paragraphPlayButtons.removeAll()
            guard enabled, let full = text, !full.isEmpty, targetVisibleHeight > 10 else { return }

            let nsFull = full as NSString
            let titlePrefixLen: Int
            if let t = chapterTitle, !t.isEmpty, full.hasPrefix(t) {
                titlePrefixLen = (t as NSString).length
            } else {
                titlePrefixLen = 0
            }

            let minY = targetOriginY - 2
            let maxY = targetOriginY + targetVisibleHeight - 6
            let spokenNorm = activeSpokenText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let spokenProbe = String(spokenNorm.prefix(min(14, spokenNorm.count)))

            var cursor = 0
            while cursor < nsFull.length {
                let paraRange = nsFull.paragraphRange(for: NSRange(location: cursor, length: 0))
                cursor = NSMaxRange(paraRange)
                if paraRange.location < titlePrefixLen { continue }

                let rawPara = nsFull.substring(with: paraRange).trimmingCharacters(in: .whitespacesAndNewlines)
                guard rawPara.count >= 2 else { continue }

                let glyphIdx = layoutManager.glyphIndexForCharacter(at: paraRange.location)
                guard glyphIdx < layoutManager.numberOfGlyphs else { continue }
                let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIdx, effectiveRange: nil)
                guard lineRect.midY >= minY && lineRect.midY <= maxY else { continue }

                let isSpeakingThis = !spokenProbe.isEmpty && rawPara.contains(spokenProbe)
                let btnSize: CGFloat = 20
                let btn = UIButton(type: .system)
                btn.frame = CGRect(x: 0, y: round(lineRect.midY - btnSize / 2), width: btnSize, height: btnSize)
                let sym = isSpeakingThis ? "waveform" : "play.fill"
                let symCfg = UIImage.SymbolConfiguration(pointSize: isSpeakingThis ? 10 : 8.5, weight: .bold)
                btn.setImage(UIImage(systemName: sym, withConfiguration: symCfg), for: .normal)
                btn.tintColor = isSpeakingThis
                    ? (isDark ? UIColor(red: 0.98, green: 0.80, blue: 0.36, alpha: 1) : UIColor(red: 0.76, green: 0.48, blue: 0.14, alpha: 1))
                    : textColor.withAlphaComponent(0.55)
                btn.backgroundColor = isSpeakingThis
                    ? (isDark ? UIColor(red: 0.96, green: 0.78, blue: 0.34, alpha: 0.22) : UIColor(red: 0.95, green: 0.76, blue: 0.30, alpha: 0.24))
                    : textColor.withAlphaComponent(isDark ? 0.14 : 0.08)
                btn.layer.cornerRadius = btnSize / 2
                btn.accessibilityLabel = isSpeakingThis ? "正在朗读此段" : "从本段开始朗读"
                btn.addAction(UIAction { _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onSpeak?(rawPara)
                }, for: .touchUpInside)
                addSubview(btn)
                paragraphPlayButtons.append(btn)
            }
        }

        override func layoutSubviews() {
            UIView.performWithoutAnimation {
                super.layoutSubviews()
                applyPageWindow(originY: targetOriginY, visibleHeight: targetVisibleHeight)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            selectedText: $selectedText,
            selectedRect: $selectedRect,
            onTap: onTap,
            onSpeakParagraph: onSpeakParagraph,
            onScrollWheelTurn: onScrollWheelTurn
        )
    }

    func makeUIView(context: Context) -> SilentMenuTextView {
        // 显式构造 TextKit 1 (NSLayoutManager) 并走 designated init，彻底避免 usingTextLayoutManager 工厂方法跳过 Swift 子类存储属性初始化的闪退，且全版本 iOS 15+ 严格一致
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        lm.usesFontLeading = true
        lm.hyphenationFactor = 0
        let tc = NSTextContainer(size: CGSize(width: max(1, viewportWidth), height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)

        let tv = SilentMenuTextView(
            frame: CGRect(x: 0, y: 0, width: max(1, viewportWidth), height: max(1, pageVisibleHeight)),
            textContainer: tc
        )
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.contentInsetAdjustmentBehavior = .never
        tv.showsVerticalScrollIndicator = false
        tv.showsHorizontalScrollIndicator = false
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 1200, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.layoutManager.usesFontLeading = true
        tv.layoutManager.hyphenationFactor = 0
        tv.dataDetectorTypes = []
        tv.delegate = context.coordinator
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultLow, for: .vertical)
        tv.configurePageMask()

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)

        let scrollPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePointerScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.allowedTouchTypes = []
        scrollPan.delegate = context.coordinator
        tv.addGestureRecognizer(scrollPan)

        context.coordinator.textView = tv
        let sig = computeRenderSignature()
        context.coordinator.lastRenderSignature = sig
        let btnSig = computeParagraphButtonSignature()
        context.coordinator.lastParagraphButtonsSignature = btnSig
        UIView.performWithoutAnimation {
            tv.attributedText = buildAttributedText()
            if viewportWidth > 10 {
                tv.textContainer.size = CGSize(width: viewportWidth, height: .greatestFiniteMagnitude)
                tv.layoutManager.ensureLayout(for: tv.textContainer)
            }
            tv.applyPageWindow(originY: pageOriginY, visibleHeight: pageVisibleHeight)
            tv.refreshParagraphPlayButtons(
                enabled: showParagraphPlayButtons,
                chapterTitle: chapterTitle,
                activeSpokenText: activeSpokenText,
                textColor: textColor,
                isDark: isDark,
                onSpeak: onSpeakParagraph
            )
        }
        return tv
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SilentMenuTextView, context: Context) -> CGSize? {
        CGSize(
            width: max(1, proposal.width ?? viewportWidth),
            height: max(1, proposal.height ?? pageVisibleHeight)
        )
    }

    func updateUIView(_ uiView: SilentMenuTextView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onSpeakParagraph = onSpeakParagraph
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

        let signature = computeRenderSignature()
        if context.coordinator.lastRenderSignature != signature {
            context.coordinator.lastRenderSignature = signature
            UIView.performWithoutAnimation {
                uiView.attributedText = buildAttributedText()
                let targetWidth = max(uiView.bounds.width, viewportWidth)
                if targetWidth > 10 {
                    uiView.textContainer.size = CGSize(width: targetWidth, height: .greatestFiniteMagnitude)
                    uiView.layoutManager.ensureLayout(for: uiView.textContainer)
                }
            }
        }
        // 翻页仅无动画平移 contentOffset.y 与更新页窗口遮罩，零重排、零闪烁
        uiView.applyPageWindow(originY: pageOriginY, visibleHeight: pageVisibleHeight)

        let btnSig = computeParagraphButtonSignature()
        if context.coordinator.lastParagraphButtonsSignature != btnSig {
            context.coordinator.lastParagraphButtonsSignature = btnSig
            uiView.refreshParagraphPlayButtons(
                enabled: showParagraphPlayButtons,
                chapterTitle: chapterTitle,
                activeSpokenText: activeSpokenText,
                textColor: textColor,
                isDark: isDark,
                onSpeak: onSpeakParagraph
            )
        }
    }

    private func computeRenderSignature() -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        textColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let hlSig = highlights.map { "\($0.id):\($0.color.rawValue):\($0.style.rawValue):\($0.quote.count)" }.joined(separator: ",")
        return "\(fullText.hashValue)|\(fullText.count)|\(chapterTitle ?? "")|\(spec.signature)|\(isDark)|\(Int(r * 255))-\(Int(g * 255))-\(Int(b * 255))|\(hlSig.hashValue)|\(activeSpokenText?.hashValue ?? 0)"
    }

    private func computeParagraphButtonSignature() -> String {
        guard showParagraphPlayButtons else { return "off" }
        return "on|\(fullText.hashValue)|\(Int(pageOriginY))|\(Int(pageVisibleHeight))|\(isDark)|\(activeSpokenText?.hashValue ?? 0)"
    }

    private func buildAttributedText() -> NSAttributedString {
        let inlineHighlights: [PureReadInlineHighlight] = highlights.map { hl in
            let rgb = hl.color.rgb(isDark: isDark)
            let tint = UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1.0)
            let styleRaw: Int = switch hl.style {
            case .marker: 0
            case .underline: 1
            case .wavy: 2
            }
            return PureReadInlineHighlight(quote: hl.quote, styleRaw: styleRaw, tint: tint)
        }
        return PureReadPaginator.buildAttributedString(
            text: fullText,
            chapterTitle: chapterTitle,
            spec: spec,
            textColor: textColor,
            highlights: inlineHighlights,
            activeSpokenText: activeSpokenText,
            isDark: isDark
        )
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
        let dark = colorScheme == .dark
        VStack(spacing: 6) {
            // 顶行：精致紧凑划线条（等距分布：一键划线胶囊 + 5 色同色环点 + 竖分割 + 3 种轻量化样式图标）
            HStack(spacing: 0) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onQuickHighlight(activeColor, activeStyle)
                } label: {
                    let rgb = activeColor.rgb(isDark: dark)
                    Text("划线")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Color(red: rgb.red, green: rgb.green, blue: rgb.blue).opacity(dark ? 0.34 : 0.26),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                ForEach(HighlightColor.allCases, id: \.self) { color in
                    let rgb = color.rgb(isDark: dark)
                    let dotColor = Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
                    let isSelected = color == activeColor
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onQuickHighlight(color, activeStyle)
                    } label: {
                        ZStack {
                            if isSelected {
                                Circle()
                                    .strokeBorder(dotColor, lineWidth: 1.5)
                                    .frame(width: 21, height: 21)
                            }
                            Circle()
                                .fill(dotColor)
                                .frame(width: 15, height: 15)
                        }
                        .frame(width: 26, height: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.displayName)
                }

                Spacer(minLength: 2)

                Rectangle()
                    .fill(ReadingTheme.separator.opacity(0.65))
                    .frame(width: 0.5, height: 15)

                Spacer(minLength: 2)

                styleButton(.marker, icon: "highlighter", label: "荧光")
                styleButton(.underline, icon: "underline", label: "下划线")
                styleButton(.wavy, icon: "scribble.variable", label: "波浪线")
            }
            .frame(height: 32)

            Rectangle()
                .fill(ReadingTheme.separator.opacity(0.45))
                .frame(height: 0.5)

            // 底行：紧凑 5 列 × 2 行操作网格（44pt 精致单元行高）
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 5), spacing: 4) {
                gridAction("复制", icon: "doc.on.doc", action: onCopy)
                gridAction("写想法", icon: "square.and.pencil", action: onNote)
                gridAction("AI 释义", icon: "sparkles", action: onAIExplain)
                gridAction("查词典", icon: "character.book.closed", action: onDictionary)
                gridAction("翻译", icon: "character.bubble", action: onTranslate)
                gridAction("朗读", icon: "speaker.wave.2", action: onSpeak)
                gridAction("金句卡", icon: "quote.opening", action: onQuoteCard)
                gridAction("搜本书", icon: "magnifyingglass", action: onSearchInBook)
                gridAction("净化", icon: "line.3.horizontal.decrease.circle", action: onReplaceRule)
                gridAction("取消", icon: "xmark", muted: true, action: onCancel)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: 336)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(dark ? 0.55 : 0.38), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(dark ? 0.34 : 0.18), radius: 18, y: 6)
    }

    private func styleButton(_ style: HighlightStyle, icon: String, label: String) -> some View {
        let active = style == activeStyle
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onQuickHighlight(activeColor, style)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: active ? .bold : .regular))
                .foregroundStyle(active ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                .frame(width: 26, height: 28)
                .background(active ? ReadingTheme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func gridAction(_ title: String, icon: String, muted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .frame(height: 17)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(muted ? ReadingTheme.secondaryInk : ReadingTheme.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
