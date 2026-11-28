import PureReadFoundation
import SwiftUI
import UIKit

/// 原生跟手文字选择画布（单引擎整章 TextKit 1 + 原生可滚 UITextView 精确窗口裁切）：
/// - 整章富文本一次排版完成；`UITextView` 保持 `isScrollEnabled = true`（分页态禁用手指拖动，保留原生分片绘制与精准长按选区），彻底避免 `isScrollEnabled = false` 下翻页黑屏/空白与长按错选标题；
/// - 通过外层 `PageHostView` 的原生 `frame.height` + `clipsToBounds` 裁切单页可视行框，零 `CALayer.mask` 离屏渲染瑕疵；
/// - 同时支持自动阅读平滑连续滚动（`CADisplayLink` 60/120fps 驱动），零排版跳变。
struct PureReadSelectableTextCanvas: UIViewRepresentable {
    let fullText: String
    var chapterTitle: String? = nil
    let pageRange: NSRange
    let isLastPage: Bool
    let pageOriginY: CGFloat
    let pageVisibleHeight: CGFloat
    let viewportWidth: CGFloat
    let spec: PureReadTypographySpec
    let textColor: UIColor
    var highlights: [ReadingHighlight] = []
    var activeSpokenText: String? = nil
    var showParagraphPlayButtons: Bool = false
    var isDark: Bool = false
    var isScrollMode: Bool = false
    var isAutoReading: Bool = false
    var autoReadPaused: Bool = false
    var autoReadSpeed: CGFloat = 38
    @Binding var selectedText: String?
    @Binding var selectedRect: CGRect?
    let clearSelectionToken: UUID
    var scrollToTopToken: UUID = UUID()
    var onTap: ((CGPoint) -> Void)? = nil
    var onSpeakParagraph: ((String) -> Void)? = nil
    var onToggleCurrentSpeech: (() -> Void)? = nil
    var onScrollWheelTurn: ((Int) -> Void)? = nil
    var onAutoReadOffsetChanged: ((CGFloat) -> Void)? = nil
    var onAutoReadReachedEnd: (() -> Void)? = nil

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        @Binding var selectedText: String?
        @Binding var selectedRect: CGRect?
        var onTap: ((CGPoint) -> Void)?
        var onSpeakParagraph: ((String) -> Void)?
        var onToggleCurrentSpeech: (() -> Void)?
        var onScrollWheelTurn: ((Int) -> Void)?
        var onAutoReadOffsetChanged: ((CGFloat) -> Void)?
        var onAutoReadReachedEnd: (() -> Void)?
        weak var hostView: PageHostView?
        weak var textView: SilentMenuTextView?
        var lastRenderSignature: String = ""
        var lastParagraphButtonsSignature: String = ""
        var lastClearToken: UUID = UUID()
        var lastScrollToTopToken: UUID = UUID()
        var lastSelectionActiveAt: Date = .distantPast
        var lastScrollWheelTurnAt: Date = .distantPast
        var wasFreeScroll: Bool = false
        var autoReadSpeed: CGFloat = 38
        var autoReadPaused: Bool = false
        var reachedChapterEndFired: Bool = false
        private nonisolated(unsafe) var displayLink: CADisplayLink?
        private var lastTickTimestamp: CFTimeInterval = 0
        private var endHoldElapsed: CFTimeInterval = 0
        private var lastReportedOffsetY: CGFloat = -1

        init(
            selectedText: Binding<String?>,
            selectedRect: Binding<CGRect?>,
            onTap: ((CGPoint) -> Void)?,
            onSpeakParagraph: ((String) -> Void)?,
            onToggleCurrentSpeech: (() -> Void)?,
            onScrollWheelTurn: ((Int) -> Void)?,
            onAutoReadOffsetChanged: ((CGFloat) -> Void)?,
            onAutoReadReachedEnd: (() -> Void)?
        ) {
            self._selectedText = selectedText
            self._selectedRect = selectedRect
            self.onTap = onTap
            self.onSpeakParagraph = onSpeakParagraph
            self.onToggleCurrentSpeech = onToggleCurrentSpeech
            self.onScrollWheelTurn = onScrollWheelTurn
            self.onAutoReadOffsetChanged = onAutoReadOffsetChanged
            self.onAutoReadReachedEnd = onAutoReadReachedEnd
        }

        deinit {
            displayLink?.invalidate()
            displayLink = nil
        }

        @MainActor
        func updateAutoReadDriver(active: Bool, paused: Bool, speed: CGFloat) {
            self.autoReadPaused = paused
            self.autoReadSpeed = max(10, speed)
            if active && !paused {
                if displayLink == nil {
                    lastTickTimestamp = 0
                    let link = CADisplayLink(target: self, selector: #selector(handleAutoScrollTick(_:)))
                    link.add(to: .main, forMode: .common)
                    displayLink = link
                }
            } else {
                stopDisplayLink()
            }
        }

        @MainActor
        func stopDisplayLink() {
            displayLink?.invalidate()
            displayLink = nil
            lastTickTimestamp = 0
            endHoldElapsed = 0
        }

        @MainActor
        @objc private func handleAutoScrollTick(_ link: CADisplayLink) {
            guard let tv = textView, tv.allowFreeScroll, !autoReadPaused else {
                lastTickTimestamp = 0
                return
            }
            if tv.isDragging || tv.isTracking || tv.isDecelerating || tv.selectedRange.length > 0 {
                lastTickTimestamp = link.timestamp
                endHoldElapsed = 0
                return
            }
            let now = link.timestamp
            if lastTickTimestamp == 0 {
                lastTickTimestamp = now
                return
            }
            let dt = min(0.05, max(0, now - lastTickTimestamp))
            lastTickTimestamp = now

            let maxY = max(0, tv.contentSize.height - tv.bounds.height)
            if maxY <= 2 || tv.contentOffset.y >= maxY - 0.5 {
                endHoldElapsed += dt
                if !reachedChapterEndFired && endHoldElapsed >= 0.65 {
                    reachedChapterEndFired = true
                    onAutoReadReachedEnd?()
                }
                return
            }
            endHoldElapsed = 0
            let nextY = min(maxY, tv.contentOffset.y + autoReadSpeed * CGFloat(dt))
            tv.setProgrammaticContentOffset(CGPoint(x: 0, y: nextY))
            if abs(nextY - lastReportedOffsetY) >= 8 {
                lastReportedOffsetY = nextY
                onAutoReadOffsetChanged?(nextY)
            }
        }

        @MainActor
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let tv = scrollView as? SilentMenuTextView else { return }
            if tv.allowFreeScroll {
                let y = max(0, tv.contentOffset.y)
                if abs(y - lastReportedOffsetY) >= 12 {
                    lastReportedOffsetY = y
                    onAutoReadOffsetChanged?(y)
                }
            } else if !tv.isApplyingProgrammaticOffset {
                // 分页态严格锁死当前页偏移，防止 UIKit 选中文本或重排时自行滚回章首
                if abs(tv.contentOffset.y - tv.targetOriginY) > 0.25 || tv.contentOffset.x != 0 {
                    tv.setProgrammaticContentOffset(CGPoint(x: 0, y: tv.targetOriginY))
                }
            }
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
            guard textView?.allowFreeScroll != true else { return }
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

    /// 禁用系统默认弹出复制/查找气泡，并在分页态屏蔽 UIKit 自动滚动跳回章首。
    final class SilentMenuTextView: UITextView {
        var targetOriginY: CGFloat = 0
        var targetVisibleHeight: CGFloat = 0
        var allowFreeScroll: Bool = false
        var isApplyingProgrammaticOffset: Bool = false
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

        override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
            if allowFreeScroll {
                super.scrollRectToVisible(rect, animated: animated)
            }
        }

        func setProgrammaticContentOffset(_ offset: CGPoint) {
            isApplyingProgrammaticOffset = true
            setContentOffset(offset, animated: false)
            isApplyingProgrammaticOffset = false
        }

        /// 扩大触控热区至 ≥36×36pt 的小圆钮，避免 18pt 视觉图标点不中
        final class HitExpandedButton: UIButton {
            override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
                let dx = min(0, (bounds.width - 36) * 0.5)
                let dy = min(0, (bounds.height - 36) * 0.5)
                return bounds.insetBy(dx: dx, dy: dy).contains(point)
            }
        }

        /// 在朗读模式下，将段首播控小圆钮精准放置在首行缩进的第二个字符位置（紧贴首字；未开启首行缩进时避免压住首字而自动隐藏）。
        func refreshParagraphPlayButtons(
            enabled: Bool,
            chapterTitle: String?,
            activeSpokenText: String?,
            fontSize: CGFloat,
            textColor: UIColor,
            isDark: Bool,
            onSpeak: ((String) -> Void)?,
            onToggleCurrent: (() -> Void)?
        ) {
            for btn in paragraphPlayButtons {
                btn.removeFromSuperview()
            }
            paragraphPlayButtons.removeAll()
            guard enabled, !allowFreeScroll, let full = text, !full.isEmpty, targetVisibleHeight > 10 else { return }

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
            let btnSize: CGFloat = min(20, max(16, round(fontSize * 0.92)))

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

                // 仅在存在首行缩进槽位时放置段首圆钮（第 2 个全角空格处），避免无缩进时遮压正文首字
                let btnX: CGFloat
                if paraRange.length >= 2,
                   nsFull.character(at: paraRange.location) == 0x3000,
                   nsFull.character(at: paraRange.location + 1) == 0x3000 {
                    let secondGlyph = layoutManager.glyphIndexForCharacter(at: paraRange.location + 1)
                    if secondGlyph < layoutManager.numberOfGlyphs {
                        let slotRect = layoutManager.boundingRect(
                            forGlyphRange: NSRange(location: secondGlyph, length: 1),
                            in: textContainer
                        )
                        if slotRect.width > 4 {
                            btnX = round(slotRect.midX - btnSize / 2)
                        } else {
                            btnX = round(fontSize + (fontSize - btnSize) * 0.5)
                        }
                    } else {
                        btnX = round(fontSize + (fontSize - btnSize) * 0.5)
                    }
                } else if paraRange.length >= 1, nsFull.character(at: paraRange.location) == 0x3000 {
                    btnX = round(max(0, (fontSize - btnSize) * 0.5))
                } else {
                    continue
                }

                let isSpeakingThis = !spokenProbe.isEmpty && rawPara.contains(spokenProbe)
                let btn = HitExpandedButton(type: .system)
                btn.frame = CGRect(x: max(0, btnX), y: round(lineRect.midY - btnSize / 2), width: btnSize, height: btnSize)
                let sym = isSpeakingThis ? "waveform" : "play.fill"
                let symCfg = UIImage.SymbolConfiguration(pointSize: isSpeakingThis ? 9.5 : 8, weight: .bold)
                btn.setImage(UIImage(systemName: sym, withConfiguration: symCfg), for: .normal)
                btn.tintColor = isSpeakingThis
                    ? (isDark ? UIColor(red: 0.98, green: 0.80, blue: 0.36, alpha: 1) : UIColor(red: 0.76, green: 0.48, blue: 0.14, alpha: 1))
                    : textColor.withAlphaComponent(0.55)
                btn.backgroundColor = isSpeakingThis
                    ? (isDark ? UIColor(red: 0.96, green: 0.78, blue: 0.34, alpha: 0.22) : UIColor(red: 0.95, green: 0.76, blue: 0.30, alpha: 0.24))
                    : textColor.withAlphaComponent(isDark ? 0.14 : 0.08)
                btn.layer.cornerRadius = btnSize / 2
                btn.accessibilityLabel = isSpeakingThis ? "暂停或继续此段" : "从本段开始朗读"
                btn.addAction(UIAction { _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if isSpeakingThis {
                        onToggleCurrent?()
                    } else {
                        onSpeak?(rawPara)
                    }
                }, for: .touchUpInside)
                addSubview(btn)
                paragraphPlayButtons.append(btn)
            }
        }
    }

    /// 轻量容器视图：用原生 `tv.frame.height` + `clipsToBounds` 精准裁切单页可视窗口，彻底摒弃 `CALayer.mask`。
    final class PageHostView: UIView {
        let clipContainer = UIView()
        let textView: SilentMenuTextView
        var targetRange: NSRange = NSRange(location: 0, length: 0)
        var targetIsLastPage: Bool = false
        var targetOriginY: CGFloat = 0
        var targetVisibleHeight: CGFloat = 0
        var allowFreeScroll: Bool = false

        init(frame: CGRect, textView: SilentMenuTextView) {
            self.textView = textView
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
            clipsToBounds = true
            clipContainer.backgroundColor = .clear
            clipContainer.isOpaque = false
            clipContainer.clipsToBounds = true
            clipContainer.frame = bounds
            addSubview(clipContainer)
            clipContainer.addSubview(textView)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }

        private func resolveLiveWindow(
            fallbackOriginY: CGFloat,
            fallbackVisibleHeight: CGFloat,
            hostH: CGFloat
        ) -> (originY: CGFloat, visibleHeight: CGFloat) {
            guard !allowFreeScroll,
                  let full = textView.text,
                  !full.isEmpty,
                  targetRange.length > 0 else {
                return (fallbackOriginY, fallbackVisibleHeight)
            }
            let nsLen = (full as NSString).length
            let startLoc = min(max(0, targetRange.location), max(0, nsLen - 1))
            let lm = textView.layoutManager
            let glyphCount = lm.numberOfGlyphs
            guard glyphCount > 0 else { return (fallbackOriginY, fallbackVisibleHeight) }

            let startGlyph = min(glyphCount - 1, lm.glyphIndexForCharacter(at: startLoc))
            let liveOriginY: CGFloat = startLoc == 0
                ? 0
                : floor(lm.lineFragmentRect(forGlyphAt: startGlyph, effectiveRange: nil).minY)

            if targetIsLastPage {
                return (liveOriginY, hostH)
            }
            let endChar = min(nsLen, targetRange.location + targetRange.length)
            if endChar < nsLen {
                let nextGlyph = min(glyphCount - 1, lm.glyphIndexForCharacter(at: endChar))
                let nextLineTop = lm.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil).minY - liveOriginY
                let cutY = nextLineTop > 4 ? (floor(nextLineTop) - 2) : floor(nextLineTop)
                let liveClipH = max(1, min(hostH, cutY))
                return (liveOriginY, liveClipH)
            }
            return (liveOriginY, hostH)
        }

        func applyPageWindow(
            pageRange: NSRange,
            isLastPage: Bool,
            originY: CGFloat,
            visibleHeight: CGFloat,
            allowFreeScroll: Bool,
            resetFreeScrollToOrigin: Bool = false
        ) {
            self.targetRange = pageRange
            self.targetIsLastPage = isLastPage
            self.targetOriginY = originY
            self.targetVisibleHeight = visibleHeight
            self.allowFreeScroll = allowFreeScroll
            textView.allowFreeScroll = allowFreeScroll
            textView.panGestureRecognizer.isEnabled = allowFreeScroll

            // 忽略 SwiftUI 布局过渡期的瞬态 1x1 尺寸，避免误把 textContainer 压扁引发重排
            guard bounds.width > 40, bounds.height > 40 else { return }
            let hostW = bounds.width
            let hostH = bounds.height

            UIView.performWithoutAnimation {
                if textView.layoutManager.allowsNonContiguousLayout {
                    textView.layoutManager.allowsNonContiguousLayout = false
                }
                if textView.textContainer.widthTracksTextView {
                    textView.textContainer.widthTracksTextView = false
                }
                if abs(textView.textContainer.size.width - hostW) > 0.25 {
                    textView.textContainer.size = CGSize(width: hostW, height: .greatestFiniteMagnitude)
                }
                textView.layoutManager.ensureLayout(for: textView.textContainer)

                let resolved = resolveLiveWindow(
                    fallbackOriginY: originY,
                    fallbackVisibleHeight: visibleHeight,
                    hostH: hostH
                )
                let finalOriginY = allowFreeScroll ? originY : resolved.originY
                let finalVisibleH = allowFreeScroll ? hostH : resolved.visibleHeight
                textView.targetOriginY = finalOriginY
                textView.targetVisibleHeight = finalVisibleH

                let clipH: CGFloat = allowFreeScroll
                    ? hostH
                    : (finalVisibleH > 1 ? min(hostH, finalVisibleH) : hostH)
                let targetFrame = CGRect(x: 0, y: 0, width: hostW, height: max(1, clipH))
                if abs(clipContainer.frame.width - targetFrame.width) > 0.25
                    || abs(clipContainer.frame.height - targetFrame.height) > 0.25
                    || clipContainer.frame.origin != .zero {
                    clipContainer.frame = targetFrame
                }
                if abs(textView.frame.width - targetFrame.width) > 0.25
                    || abs(textView.frame.height - targetFrame.height) > 0.25
                    || textView.frame.origin != .zero {
                    textView.frame = targetFrame
                }

                let desiredBottomInset: CGFloat = allowFreeScroll ? 88 : max(hostH + 200, 1200)
                if abs(textView.textContainerInset.bottom - desiredBottomInset) > 1 {
                    textView.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: desiredBottomInset, right: 0)
                }
                let desiredScrollInset = UIEdgeInsets(top: 0, left: 0, bottom: allowFreeScroll ? 0 : desiredBottomInset, right: 0)
                if textView.contentInset != desiredScrollInset {
                    textView.contentInset = desiredScrollInset
                }
                let usedH = ceil(textView.layoutManager.usedRect(for: textView.textContainer).height)
                let minContentH = allowFreeScroll
                    ? (usedH + 88)
                    : max(usedH + desiredBottomInset, finalOriginY + hostH + 200)
                if abs(textView.contentSize.height - minContentH) > 1 || abs(textView.contentSize.width - hostW) > 1 {
                    textView.contentSize = CGSize(width: hostW, height: minContentH)
                }
                if allowFreeScroll {
                    if resetFreeScrollToOrigin {
                        let maxY = max(0, textView.contentSize.height - textView.bounds.height)
                        textView.setProgrammaticContentOffset(CGPoint(x: 0, y: min(maxY, max(0, finalOriginY))))
                    }
                } else {
                    if abs(textView.contentOffset.y - finalOriginY) > 0.25 || textView.contentOffset.x != 0 {
                        textView.setProgrammaticContentOffset(CGPoint(x: 0, y: finalOriginY))
                    }
                }
            }
        }

        override func layoutSubviews() {
            UIView.performWithoutAnimation {
                super.layoutSubviews()
                applyPageWindow(
                    pageRange: targetRange,
                    isLastPage: targetIsLastPage,
                    originY: targetOriginY,
                    visibleHeight: targetVisibleHeight,
                    allowFreeScroll: allowFreeScroll
                )
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            selectedText: $selectedText,
            selectedRect: $selectedRect,
            onTap: onTap,
            onSpeakParagraph: onSpeakParagraph,
            onToggleCurrentSpeech: onToggleCurrentSpeech,
            onScrollWheelTurn: onScrollWheelTurn,
            onAutoReadOffsetChanged: onAutoReadOffsetChanged,
            onAutoReadReachedEnd: onAutoReadReachedEnd
        )
    }

    func makeUIView(context: Context) -> PageHostView {
        let freeScroll = isScrollMode || isAutoReading
        // 显式构造 TextKit 1 (NSLayoutManager) 并走 designated init，全版本 iOS 15+ 严格一致
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        lm.usesFontLeading = true
        lm.hyphenationFactor = 0
        let tc = NSTextContainer(size: CGSize(width: max(1, viewportWidth), height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        tc.widthTracksTextView = false
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)

        let tv = SilentMenuTextView(
            frame: CGRect(x: 0, y: 0, width: max(1, viewportWidth), height: max(1, pageVisibleHeight)),
            textContainer: tc
        )
        tv.isEditable = false
        tv.isSelectable = true
        // 关键：保持 isScrollEnabled = true，UIKit 才会按视口分片绘制任意页码的正文并正确换算长按选区坐标；
        // 分页态通过禁用 panGestureRecognizer 与锁死 contentOffset 避免手势冲突。
        tv.isScrollEnabled = true
        tv.panGestureRecognizer.isEnabled = freeScroll
        tv.bounces = isScrollMode && !isAutoReading
        tv.alwaysBounceVertical = false
        tv.clipsToBounds = true
        tv.contentInsetAdjustmentBehavior = .never
        tv.showsVerticalScrollIndicator = false
        tv.showsHorizontalScrollIndicator = false
        tv.backgroundColor = .clear
        tv.isOpaque = false
        tv.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 1200, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainer.widthTracksTextView = false
        tv.layoutManager.usesFontLeading = true
        tv.layoutManager.hyphenationFactor = 0
        tv.layoutManager.allowsNonContiguousLayout = false
        tv.dataDetectorTypes = []
        tv.delegate = context.coordinator

        let host = PageHostView(
            frame: CGRect(x: 0, y: 0, width: max(1, viewportWidth), height: max(1, pageVisibleHeight)),
            textView: tv
        )
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        host.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        host.setContentHuggingPriority(.defaultLow, for: .horizontal)
        host.setContentHuggingPriority(.defaultLow, for: .vertical)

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

        context.coordinator.hostView = host
        context.coordinator.textView = tv
        context.coordinator.wasFreeScroll = freeScroll
        context.coordinator.lastScrollToTopToken = scrollToTopToken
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
            host.applyPageWindow(
                pageRange: pageRange,
                isLastPage: isLastPage,
                originY: pageOriginY,
                visibleHeight: pageVisibleHeight,
                allowFreeScroll: freeScroll,
                resetFreeScrollToOrigin: freeScroll
            )
            tv.refreshParagraphPlayButtons(
                enabled: showParagraphPlayButtons,
                chapterTitle: chapterTitle,
                activeSpokenText: activeSpokenText,
                fontSize: spec.fontSize,
                textColor: textColor,
                isDark: isDark,
                onSpeak: onSpeakParagraph,
                onToggleCurrent: onToggleCurrentSpeech
            )
        }
        context.coordinator.updateAutoReadDriver(active: isAutoReading, paused: autoReadPaused, speed: autoReadSpeed)
        return host
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PageHostView, context: Context) -> CGSize? {
        CGSize(
            width: max(1, proposal.width ?? viewportWidth),
            height: max(1, proposal.height ?? pageVisibleHeight)
        )
    }

    func updateUIView(_ uiView: PageHostView, context: Context) {
        let tv = uiView.textView
        let freeScroll = isScrollMode || isAutoReading
        context.coordinator.onTap = onTap
        context.coordinator.onSpeakParagraph = onSpeakParagraph
        context.coordinator.onToggleCurrentSpeech = onToggleCurrentSpeech
        context.coordinator.onScrollWheelTurn = onScrollWheelTurn
        context.coordinator.onAutoReadOffsetChanged = onAutoReadOffsetChanged
        context.coordinator.onAutoReadReachedEnd = onAutoReadReachedEnd
        context.coordinator.hostView = uiView
        context.coordinator.textView = tv
        tv.bounces = isScrollMode && !isAutoReading

        if context.coordinator.lastClearToken != clearSelectionToken {
            context.coordinator.lastClearToken = clearSelectionToken
            if tv.selectedRange.length > 0 {
                context.coordinator.lastSelectionActiveAt = Date()
                tv.selectedRange = NSRange(location: 0, length: 0)
            }
            if selectedText != nil {
                DispatchQueue.main.async {
                    self.selectedText = nil
                    self.selectedRect = nil
                }
            }
        }

        let signature = computeRenderSignature()
        let contentChanged = context.coordinator.lastRenderSignature != signature
        if contentChanged {
            context.coordinator.lastRenderSignature = signature
            context.coordinator.reachedChapterEndFired = false
            UIView.performWithoutAnimation {
                tv.attributedText = buildAttributedText()
                let targetWidth = viewportWidth > 40 ? viewportWidth : max(uiView.bounds.width, viewportWidth)
                if targetWidth > 10 {
                    tv.textContainer.size = CGSize(width: targetWidth, height: .greatestFiniteMagnitude)
                    tv.layoutManager.ensureLayout(for: tv.textContainer)
                }
            }
        }

        let enteredFreeScroll = freeScroll && !context.coordinator.wasFreeScroll
        context.coordinator.wasFreeScroll = freeScroll
        if enteredFreeScroll {
            context.coordinator.reachedChapterEndFired = false
        }

        let requestedScrollTop = context.coordinator.lastScrollToTopToken != scrollToTopToken
        if requestedScrollTop {
            context.coordinator.lastScrollToTopToken = scrollToTopToken
        }

        // 翻页直接按本页 pageRange 从 tv.layoutManager 实时对齐首行与末行裁切，零漂移、零黑屏
        uiView.applyPageWindow(
            pageRange: pageRange,
            isLastPage: isLastPage,
            originY: requestedScrollTop ? 0 : pageOriginY,
            visibleHeight: pageVisibleHeight,
            allowFreeScroll: freeScroll,
            resetFreeScrollToOrigin: requestedScrollTop || enteredFreeScroll || (freeScroll && contentChanged)
        )
        context.coordinator.updateAutoReadDriver(active: isAutoReading, paused: autoReadPaused, speed: autoReadSpeed)

        let btnSig = computeParagraphButtonSignature()
        if context.coordinator.lastParagraphButtonsSignature != btnSig {
            context.coordinator.lastParagraphButtonsSignature = btnSig
            tv.refreshParagraphPlayButtons(
                enabled: showParagraphPlayButtons,
                chapterTitle: chapterTitle,
                activeSpokenText: activeSpokenText,
                fontSize: spec.fontSize,
                textColor: textColor,
                isDark: isDark,
                onSpeak: onSpeakParagraph,
                onToggleCurrent: onToggleCurrentSpeech
            )
        }
    }

    static func dismantleUIView(_ uiView: PageHostView, coordinator: Coordinator) {
        coordinator.stopDisplayLink()
    }

    private func computeRenderSignature() -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        textColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let hlSig = highlights.map { "\($0.id):\($0.color.rawValue):\($0.style.rawValue):\($0.quote.count)" }.joined(separator: ",")
        return "\(fullText.hashValue)|\(fullText.count)|\(chapterTitle ?? "")|\(spec.signature)|\(isDark)|\(Int(r * 255))-\(Int(g * 255))-\(Int(b * 255))|\(hlSig.hashValue)|\(activeSpokenText?.hashValue ?? 0)"
    }

    private func computeParagraphButtonSignature() -> String {
        guard showParagraphPlayButtons, !isAutoReading, !isScrollMode else { return "off" }
        return "on|\(fullText.hashValue)|\(Int(viewportWidth))|\(Int(pageOriginY))|\(Int(pageVisibleHeight))|\(Int(spec.fontSize * 10))|\(isDark)|\(activeSpokenText?.hashValue ?? 0)"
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
