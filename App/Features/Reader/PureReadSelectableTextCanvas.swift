import PureReadFoundation
import PureReadModels
import PureReadTTS
import SwiftUI
import UIKit

/// 原生跟手文字选择画布（单引擎整章 TextKit 1 + 原生可滚 UITextView 精确窗口裁切）：
/// - 整章富文本一次排版完成；`UITextView` 保持 `isScrollEnabled = true`（分页态禁用手指拖动，保留原生分片绘制与精准长按选区），彻底避免 `isScrollEnabled = false` 下翻页黑屏/空白与长按错选标题；
/// - 通过外层 `PageHostView` 的原生 `frame.height` + `clipsToBounds` 裁切单页可视行框，零 `CALayer.mask` 离屏渲染瑕疵；
/// - 同时支持自动阅读平滑连续滚动（`CADisplayLink` 60/120fps 驱动），零排版跳变。
struct PureReadSelectableTextCanvas: UIViewRepresentable {
    let fullText: String
    let chapterTextKey: Int
    let listeningParagraphs: [Int: PureReadListeningParagraph]
    let previewLayout: PureReadPreviewLayout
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
    var activeSpokenAnchor: PureReadSpokenAnchor? = nil
    var followSpokenInScroll: Bool = false
    var showParagraphPlayButtons: Bool = false
    var isDark: Bool = false
    var isScrollMode: Bool = false
    var isAutoReading: Bool = false
    var autoReadPaused: Bool = false
    var autoReadSpeed: CGFloat = 38
    var focusedParagraphIndex: Int? = nil
    var focusDimmingEnabled: Bool = false
    var canPullPrevious: Bool = false
    var canPullNext: Bool = false
    @Binding var selectedText: String?
    @Binding var selectedRect: CGRect?
    var onSelectionRange: ((NSRange) -> Void)?
    let clearSelectionToken: UUID
    var scrollToTopToken: UUID = UUID()
    var scrollToOriginToken: UUID = UUID()
    var focusScrollToken: UUID = UUID()
    var spokenScrollToken: UUID = UUID()
    var onTap: ((CGPoint) -> Void)? = nil
    var onTapFootnote: ((String) -> Void)? = nil
    var onTapImage: ((String, String) -> Void)? = nil
    var onTapParagraph: ((Int, CGPoint) -> Bool)? = nil
    var onTapListeningParagraph: ((Int) -> Void)? = nil
    var onPlayMarked: ((PureReadListeningParagraph) -> Void)? = nil
    var onSpeakParagraph: ((String) -> Void)? = nil
    var onToggleCurrentSpeech: (() -> Void)? = nil
    var onScrollWheelTurn: ((Int) -> Void)? = nil
    var onAutoReadOffsetChanged: ((CGFloat) -> Void)? = nil
    var onAutoReadReachedEnd: (() -> Void)? = nil
    var onPullNextChapter: (() -> Void)? = nil
    var onPullPreviousChapter: (() -> Void)? = nil
    var onBoundaryPullHintChanged: ((String?) -> Void)? = nil
    var onScrollBottomStateChanged: ((Bool) -> Void)? = nil
    var onUserManualScroll: ((_ spokenSentenceVisible: Bool) -> Void)? = nil
    var entityMarks: [PureReadInlineEntityMark] = []
    var onTapEntityMention: ((String, Int) -> Void)? = nil
    var paraCommentBadges: [PureReadParagraphCommentBadge] = []
    var onTapParagraphComment: ((PureReadParagraphCommentBadge, String) -> Void)? = nil
    var isInteractivePagingEnabled: Bool = false
    var onPaginatedPanChanged: ((CGFloat, CGPoint) -> Void)? = nil
    var onPaginatedPanEnded: ((CGFloat, CGFloat) -> Void)? = nil
    var isPullDownBookmarkEnabled: Bool = false
    var onPullDownBookmarkChanged: ((CGFloat) -> Void)? = nil
    var onPullDownBookmarkEnded: ((CGFloat) -> Void)? = nil
    var isDoubleTapParagraphEnabled: Bool = false
    var onDoubleTapParagraph: ((String) -> Void)? = nil

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        @Binding var selectedText: String?
        @Binding var selectedRect: CGRect?
        var onSelectionRange: ((NSRange) -> Void)?
        var onTap: ((CGPoint) -> Void)?
        var onTapFootnote: ((String) -> Void)?
        var onTapImage: ((String, String) -> Void)?
        var onTapParagraph: ((Int, CGPoint) -> Bool)?
        var onTapListeningParagraph: ((Int) -> Void)?
        var onSpeakParagraph: ((String) -> Void)?
        var onToggleCurrentSpeech: (() -> Void)?
        var onScrollWheelTurn: ((Int) -> Void)?
        var onAutoReadOffsetChanged: ((CGFloat) -> Void)?
        var onAutoReadReachedEnd: (() -> Void)?
        var onPullNextChapter: (() -> Void)?
        var onPullPreviousChapter: (() -> Void)?
        var onBoundaryPullHintChanged: ((String?) -> Void)?
        var onScrollBottomStateChanged: ((Bool) -> Void)?
        var onUserManualScroll: ((Bool) -> Void)?
        var onTapEntityMention: ((String, Int) -> Void)?
        var onPaginatedPanChanged: ((CGFloat, CGPoint) -> Void)?
        var onPaginatedPanEnded: ((CGFloat, CGFloat) -> Void)?
        var onPullDownBookmarkChanged: ((CGFloat) -> Void)?
        var onPullDownBookmarkEnded: ((CGFloat) -> Void)?
        var onDoubleTapParagraph: ((String) -> Void)?
        weak var hostView: PageHostView?
        weak var textView: SilentMenuTextView?
        weak var entityLayoutManager: PureReadEntityUnderlineLayoutManager?
        weak var singleTapGesture: UITapGestureRecognizer?
        weak var doubleTapGesture: UITapGestureRecognizer?
        weak var pointerScrollGesture: UIPanGestureRecognizer?
        weak var pagePanGesture: UIPanGestureRecognizer?
        weak var pullBookmarkGesture: UIPanGestureRecognizer?
        var lastRenderSignature: String = ""
        var lastChapterTextKey: Int?
        var lastFullTextUTF8Count: Int = -1
        var lastAppliedStorageLength: Int = -1
        var lastParagraphButtonsSignature: String = ""
        var lastParagraphCommentSignature: String = ""
        var lastClearToken: UUID = UUID()
        var lastScrollToTopToken: UUID = UUID()
        var lastScrollToOriginToken: UUID = UUID()
        var lastFocusScrollToken: UUID = UUID()
        var lastSpokenScrollToken: UUID = UUID()
        var lastSpokenAnchor: PureReadSpokenAnchor? = nil
        var lastSelectionActiveAt: Date = .distantPast
        var lastScrollWheelTurnAt: Date = .distantPast
        var lastPanEndedAt: Date = .distantPast
        var lastPublishedSelectedText: String? = nil
        var lastPublishedSelectedRect: CGRect? = nil
        var wasFreeScroll: Bool = false
        var isScrollMode: Bool = false
        var isAutoReading: Bool = false
        var isInteractivePagingEnabled: Bool = false
        var isPullDownBookmarkEnabled: Bool = false
        var isDoubleTapParagraphEnabled: Bool = false
        var focusDimmingEnabled: Bool = false
        var canPullPrevious: Bool = false
        var canPullNext: Bool = false
        var autoReadSpeed: CGFloat = 38
        var autoReadPaused: Bool = false
        var reachedChapterEndFired: Bool = false
        private var hadSelectionAtTouchDown: Bool = false
        private var hadSelectionAtPanTouchDown: Bool = false
        private var panStartTouchLocationInHost: CGPoint? = nil
        private var hadSelectionAtPullTouchDown: Bool = false
        private var pullStartTouchLocationInWindow: CGPoint? = nil
        private var panStartTouchLocationInWindow: CGPoint? = nil
        @MainActor
        private final class WeakDisplayLinkProxy: NSObject {
            weak var target: Coordinator?
            init(_ target: Coordinator) { self.target = target }
            @objc func onTick(_ link: CADisplayLink) {
                target?.handleAutoScrollTick(link)
            }
        }

        private final class DisplayLinkObserverBag: @unchecked Sendable {
            private let lock = NSLock()
            private var tokens: [NSObjectProtocol] = []

            var isEmpty: Bool {
                lock.lock()
                defer { lock.unlock() }
                return tokens.isEmpty
            }

            func replace(with next: [NSObjectProtocol]) {
                lock.lock()
                let old = tokens
                tokens = next
                lock.unlock()
                for obs in old {
                    NotificationCenter.default.removeObserver(obs)
                }
            }

            func clear() {
                replace(with: [])
            }
        }

        private nonisolated(unsafe) var displayLink: CADisplayLink?
        private let displayLinkObserverBag = DisplayLinkObserverBag()
        private var isAppActiveForAutoRead: Bool = UIApplication.shared.applicationState == .active
        private var lastTickTimestamp: CFTimeInterval = 0
        private var endHoldElapsed: CFTimeInterval = 0
        private var lastReportedOffsetY: CGFloat = -1
        private var lastBoundaryTriggerAt: Date = .distantPast
        private var activeBoundaryHint: String? = nil
        private var pendingBoundaryDirection: Int = 0
        private var didTriggerHapticForBoundary: Bool = false
        private var lastReportedAtBottom: Bool? = nil
        private var appliedSpokenSnapshot: [(range: NSRange, priorColor: UIColor?)] = []
        var lastSpokenText: String? = nil
        var lastSpokenIsDark: Bool = false

        init(
            selectedText: Binding<String?>,
            selectedRect: Binding<CGRect?>,
            onTap: ((CGPoint) -> Void)?,
            onTapFootnote: ((String) -> Void)?,
            onTapImage: ((String, String) -> Void)?,
            onTapParagraph: ((Int, CGPoint) -> Bool)?,
            onSpeakParagraph: ((String) -> Void)?,
            onToggleCurrentSpeech: (() -> Void)?,
            onScrollWheelTurn: ((Int) -> Void)?,
            onAutoReadOffsetChanged: ((CGFloat) -> Void)?,
            onAutoReadReachedEnd: (() -> Void)?,
            onPullNextChapter: (() -> Void)?,
            onPullPreviousChapter: (() -> Void)?,
            onBoundaryPullHintChanged: ((String?) -> Void)?,
            onScrollBottomStateChanged: ((Bool) -> Void)?,
            onUserManualScroll: ((Bool) -> Void)? = nil,
            onTapEntityMention: ((String, Int) -> Void)? = nil,
            onPaginatedPanChanged: ((CGFloat, CGPoint) -> Void)? = nil,
            onPaginatedPanEnded: ((CGFloat, CGFloat) -> Void)? = nil
        ) {
            self._selectedText = selectedText
            self._selectedRect = selectedRect
            self.onTap = onTap
            self.onTapFootnote = onTapFootnote
            self.onTapImage = onTapImage
            self.onTapParagraph = onTapParagraph
            self.onSpeakParagraph = onSpeakParagraph
            self.onToggleCurrentSpeech = onToggleCurrentSpeech
            self.onScrollWheelTurn = onScrollWheelTurn
            self.onAutoReadOffsetChanged = onAutoReadOffsetChanged
            self.onAutoReadReachedEnd = onAutoReadReachedEnd
            self.onPullNextChapter = onPullNextChapter
            self.onPullPreviousChapter = onPullPreviousChapter
            self.onBoundaryPullHintChanged = onBoundaryPullHintChanged
            self.onScrollBottomStateChanged = onScrollBottomStateChanged
            self.onUserManualScroll = onUserManualScroll
            self.onTapEntityMention = onTapEntityMention
            self.onPaginatedPanChanged = onPaginatedPanChanged
            self.onPaginatedPanEnded = onPaginatedPanEnded
        }

        deinit {
            displayLink?.invalidate()
            displayLink = nil
            displayLinkObserverBag.clear()
        }

        @MainActor
        private func applyDisplayLinkFrameRate(_ link: CADisplayLink) {
            let targetFPS = PureReadPowerPolicy.recommendedAutoReadFPS
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: min(24, targetFPS),
                maximum: targetFPS,
                preferred: targetFPS
            )
        }

        @MainActor
        private func installDisplayLinkLifecycleObserversIfNeeded() {
            guard displayLinkObserverBag.isEmpty else { return }
            let center = NotificationCenter.default
            var nextTokens: [NSObjectProtocol] = []
            nextTokens.append(center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isAppActiveForAutoRead = false
                    self.displayLink?.isPaused = true
                    self.lastTickTimestamp = 0
                }
            })
            nextTokens.append(center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isAppActiveForAutoRead = false
                    self.displayLink?.isPaused = true
                    self.lastTickTimestamp = 0
                }
            })
            nextTokens.append(center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isAppActiveForAutoRead = true
                    if let link = self.displayLink, !self.autoReadPaused {
                        self.applyDisplayLinkFrameRate(link)
                        self.lastTickTimestamp = 0
                        link.isPaused = false
                    }
                }
            })
            let rateRefreshHandler: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let link = self.displayLink else { return }
                    self.applyDisplayLinkFrameRate(link)
                }
            }
            nextTokens.append(center.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main,
                using: rateRefreshHandler
            ))
            nextTokens.append(center.addObserver(
                forName: Notification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main,
                using: rateRefreshHandler
            ))
            displayLinkObserverBag.replace(with: nextTokens)
        }

        @MainActor
        func updateAutoReadDriver(active: Bool, paused: Bool, speed: CGFloat) {
            self.autoReadPaused = paused
            self.autoReadSpeed = max(10, speed)
            if active && !paused {
                installDisplayLinkLifecycleObserversIfNeeded()
                if displayLink == nil {
                    lastTickTimestamp = 0
                    let proxy = WeakDisplayLinkProxy(self)
                    let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.onTick(_:)))
                    applyDisplayLinkFrameRate(link)
                    link.isPaused = !isAppActiveForAutoRead
                    link.add(to: .main, forMode: .common)
                    displayLink = link
                } else if let link = displayLink {
                    applyDisplayLinkFrameRate(link)
                    link.isPaused = !isAppActiveForAutoRead
                }
            } else {
                stopDisplayLink()
            }
        }

        @MainActor
        func stopDisplayLink() {
            displayLink?.invalidate()
            displayLink = nil
            displayLinkObserverBag.clear()
            lastTickTimestamp = 0
            endHoldElapsed = 0
        }

        @MainActor
        func clearAppliedSpokenHighlight(in tv: SilentMenuTextView? = nil) {
            guard !appliedSpokenSnapshot.isEmpty else { return }
            let snapshot = appliedSpokenSnapshot
            appliedSpokenSnapshot.removeAll()
            guard let storage = tv?.textStorage, storage.length > 0 else { return }
            storage.beginEditing()
            for item in snapshot {
                let loc = max(0, min(item.range.location, storage.length))
                let end = max(loc, min(NSMaxRange(item.range), storage.length))
                guard end > loc else { continue }
                let safe = NSRange(location: loc, length: end - loc)
                if let prior = item.priorColor {
                    storage.addAttribute(.backgroundColor, value: prior, range: safe)
                } else {
                    storage.removeAttribute(.backgroundColor, range: safe)
                }
            }
            storage.endEditing()
        }

        /// 增量更新听书句级背景高亮：仅读写上一句与当前句的 `.backgroundColor` 属性，零整章 `NSAttributedString` 重建、零 `ensureLayout` 重排。
        @MainActor
        func applySpokenHighlightIncremental(
            in tv: SilentMenuTextView,
            anchor: PureReadSpokenAnchor?,
            fallbackText: String?,
            isDark: Bool
        ) {
            let storage = tv.textStorage
            guard storage.length > 0 else {
                appliedSpokenSnapshot.removeAll()
                return
            }
            // 先无损恢复上一次句级高亮覆盖区域的原始背景色（保留用户荧光划线）
            clearAppliedSpokenHighlight(in: tv)

            let nsText = storage.string as NSString
            guard let match = PureReadPaginator.findSpokenRange(
                in: nsText,
                anchor: anchor,
                fallbackText: fallbackText
            ) else {
                return
            }

            let sentenceBg = isDark
                ? UIColor(red: 0.92, green: 0.72, blue: 0.30, alpha: 0.28)
                : UIColor(red: 0.95, green: 0.78, blue: 0.32, alpha: 0.32)
            let segWash = isDark
                ? UIColor(red: 0.92, green: 0.72, blue: 0.30, alpha: 0.08)
                : UIColor(red: 0.95, green: 0.78, blue: 0.32, alpha: 0.09)

            var unionRange = match.sentenceRange
            if let segRange = match.segmentRange, segRange.length > match.sentenceRange.length + 2 {
                unionRange = NSUnionRange(segRange, match.sentenceRange)
            }
            let clampedLoc = max(0, min(unionRange.location, storage.length))
            let clampedEnd = max(clampedLoc, min(NSMaxRange(unionRange), storage.length))
            guard clampedEnd > clampedLoc else { return }
            let safeUnion = NSRange(location: clampedLoc, length: clampedEnd - clampedLoc)

            var recorded: [(range: NSRange, priorColor: UIColor?)] = []
            storage.enumerateAttribute(.backgroundColor, in: safeUnion, options: []) { value, subRange, _ in
                recorded.append((subRange, value as? UIColor))
            }
            appliedSpokenSnapshot = recorded

            storage.beginEditing()
            if let segRange = match.segmentRange, segRange.length > match.sentenceRange.length + 2 {
                let sLoc = max(0, min(segRange.location, storage.length))
                let sEnd = max(sLoc, min(NSMaxRange(segRange), storage.length))
                if sEnd > sLoc {
                    storage.addAttribute(.backgroundColor, value: segWash, range: NSRange(location: sLoc, length: sEnd - sLoc))
                }
            }
            let sentLoc = max(0, min(match.sentenceRange.location, storage.length))
            let sentEnd = max(sentLoc, min(NSMaxRange(match.sentenceRange), storage.length))
            if sentEnd > sentLoc {
                storage.addAttribute(.backgroundColor, value: sentenceBg, range: NSRange(location: sentLoc, length: sentEnd - sentLoc))
            }
            storage.endEditing()
        }

        @MainActor
        fileprivate func handleAutoScrollTick(_ link: CADisplayLink) {
            guard isAppActiveForAutoRead, let tv = textView, tv.allowFreeScroll, !autoReadPaused else {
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

            let maxY = tv.maxScrollOffsetY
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
            if abs(nextY - lastReportedOffsetY) >= 24 {
                lastReportedOffsetY = nextY
                onAutoReadOffsetChanged?(nextY)
            }
        }

        @MainActor
        private func updateBoundaryHint(_ hint: String?) {
            guard hint != activeBoundaryHint else { return }
            activeBoundaryHint = hint
            let cb = onBoundaryPullHintChanged
            DispatchQueue.main.async { cb?(hint) }
        }

        @MainActor
        func refreshBottomState(for tv: SilentMenuTextView) {
            guard isScrollMode && !isAutoReading else {
                if lastReportedAtBottom != false {
                    lastReportedAtBottom = false
                    let cb = onScrollBottomStateChanged
                    DispatchQueue.main.async { cb?(false) }
                }
                return
            }
            let maxY = tv.maxScrollOffsetY
            let isShort = tv.isShortScrollContent
            let atBottom = isShort || (tv.contentOffset.y >= max(0, maxY - 36))
            if lastReportedAtBottom != atBottom {
                lastReportedAtBottom = atBottom
                let cb = onScrollBottomStateChanged
                DispatchQueue.main.async { cb?(atBottom) }
            }
        }

        @MainActor
        func scrollToParagraph(_ paraIndex: Int, in tv: SilentMenuTextView) {
            guard isScrollMode && !isAutoReading,
                  let text = tv.text,
                  !text.isEmpty,
                  tv.bounds.height > 40 else {
                return
            }
            let ranges = PureReadPaginator.paragraphRanges(in: text)
            guard ranges.indices.contains(paraIndex) else { return }
            let charRange = ranges[paraIndex]
            let lm = tv.layoutManager
            lm.ensureLayout(for: tv.textContainer)
            let glyphRange = lm.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return }
            let rect = lm.boundingRect(forGlyphRange: glyphRange, in: tv.textContainer)
            let rawTargetY: CGFloat
            if rect.height > tv.bounds.height * 0.65 {
                rawTargetY = rect.minY + tv.textContainerInset.top - 32
            } else {
                rawTargetY = rect.midY + tv.textContainerInset.top - tv.bounds.height * 0.44
            }
            let clampedY = min(tv.maxScrollOffsetY, max(0, rawTargetY))
            guard abs(tv.contentOffset.y - clampedY) > 2 else { return }
            tv.setContentOffset(CGPoint(x: 0, y: clampedY), animated: true)
        }

        @MainActor
        private func spokenSentenceRect(_ anchor: PureReadSpokenAnchor, in tv: SilentMenuTextView) -> CGRect? {
            guard let text = tv.text, !text.isEmpty,
                  let match = PureReadPaginator.findSpokenRange(in: text as NSString, anchor: anchor) else { return nil }
            let lm = tv.layoutManager
            lm.ensureLayout(for: tv.textContainer)
            let glyphs = lm.glyphRange(forCharacterRange: match.sentenceRange, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return nil }
            return lm.boundingRect(forGlyphRange: glyphs, in: tv.textContainer)
                .offsetBy(dx: tv.textContainerInset.left, dy: tv.textContainerInset.top)
        }

        /// 滚动模式下平滑跟随当前朗读句子，仅在句子即将滑出舒适阅读区（或手动回位）时滚动，避免逐句抖动。
        @MainActor
        func scrollToSpokenAnchor(_ anchor: PureReadSpokenAnchor, forceCenter: Bool, in tv: SilentMenuTextView) {
            guard isScrollMode && !isAutoReading,
                  !tv.isDragging, !tv.isTracking, !tv.isDecelerating,
                  tv.selectedRange.length == 0,
                  tv.bounds.height > 40,
                  let rect = spokenSentenceRect(anchor, in: tv) else {
                return
            }
            let visibleTop = tv.contentOffset.y
            let visibleBottom = visibleTop + tv.bounds.height
            let needsScroll = forceCenter
                || rect.minY < visibleTop + 28
                || rect.maxY > visibleBottom - tv.bounds.height * 0.28
            guard needsScroll else { return }
            let rawTargetY = rect.minY - tv.bounds.height * 0.34
            let clampedY = min(tv.maxScrollOffsetY, max(0, rawTargetY))
            guard abs(tv.contentOffset.y - clampedY) > 4 else { return }
            tv.setContentOffset(CGPoint(x: 0, y: clampedY), animated: true)
        }

        @MainActor
        func resetBoundaryPullState() {
            pendingBoundaryDirection = 0
            didTriggerHapticForBoundary = false
            if activeBoundaryHint != nil {
                activeBoundaryHint = nil
                let cb = onBoundaryPullHintChanged
                DispatchQueue.main.async { cb?(nil) }
            }
        }

        @MainActor
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            guard isScrollMode && !isAutoReading else { return }
            onUserManualScroll?(false)
        }

        @MainActor
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            guard isScrollMode && !isAutoReading, let tv = scrollView as? SilentMenuTextView else { return }
            finishManualScroll(in: tv)
        }

        @MainActor
        private func finishManualScroll(in tv: SilentMenuTextView) {
            let y = max(0, tv.contentOffset.y)
            if abs(y - lastReportedOffsetY) >= 0.5 {
                lastReportedOffsetY = y
                let cb = onAutoReadOffsetChanged
                DispatchQueue.main.async { cb?(y) }
            }
            let rect = lastSpokenAnchor.flatMap { spokenSentenceRect($0, in: tv) }
            onUserManualScroll?(rect.map { tv.bounds.intersects($0) } ?? false)
        }

        @MainActor
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let tv = scrollView as? SilentMenuTextView else { return }
            if tv.allowFreeScroll {
                if !tv.isApplyingProgrammaticOffset {
                    let y = max(0, tv.contentOffset.y)
                    if abs(y - lastReportedOffsetY) >= 24 {
                        lastReportedOffsetY = y
                        let cb = onAutoReadOffsetChanged
                        DispatchQueue.main.async { cb?(y) }
                    }
                }

                if isScrollMode && !isAutoReading {
                    refreshBottomState(for: tv)
                    // 防乒乓核心：仅响应手指主动拖拽，绝不在惯性减速期间触发切章
                    guard tv.isDragging else {
                        if pendingBoundaryDirection != 0 || activeBoundaryHint != nil {
                            pendingBoundaryDirection = 0
                            didTriggerHapticForBoundary = false
                            updateBoundaryHint(nil)
                        }
                        return
                    }
                    guard Date().timeIntervalSince(lastBoundaryTriggerAt) >= 0.75 else {
                        pendingBoundaryDirection = 0
                        didTriggerHapticForBoundary = false
                        updateBoundaryHint(nil)
                        return
                    }

                    let maxY = tv.maxScrollOffsetY
                    let isShortChapter = tv.isShortScrollContent
                    let triggerThreshold: CGFloat = isShortChapter ? 72 : 58
                    let hintStart: CGFloat = isShortChapter ? 26 : 22
                    let bottomOverscroll = tv.contentOffset.y - maxY
                    let topOverscroll = -tv.contentOffset.y

                    if bottomOverscroll > hintStart && canPullNext {
                        if bottomOverscroll > triggerThreshold {
                            pendingBoundaryDirection = 1
                            if !didTriggerHapticForBoundary {
                                PRHaptics.press()
                                didTriggerHapticForBoundary = true
                            }
                            updateBoundaryHint("松手进入下一章")
                        } else {
                            pendingBoundaryDirection = 0
                            didTriggerHapticForBoundary = false
                            updateBoundaryHint("继续上拉进入下一章")
                        }
                    } else if topOverscroll > hintStart && canPullPrevious {
                        if topOverscroll > triggerThreshold {
                            pendingBoundaryDirection = -1
                            if !didTriggerHapticForBoundary {
                                PRHaptics.press()
                                didTriggerHapticForBoundary = true
                            }
                            updateBoundaryHint("松手返回上一章")
                        } else {
                            pendingBoundaryDirection = 0
                            didTriggerHapticForBoundary = false
                            updateBoundaryHint("继续下拉返回上一章")
                        }
                    } else {
                        pendingBoundaryDirection = 0
                        didTriggerHapticForBoundary = false
                        updateBoundaryHint(nil)
                    }
                }
            } else if !tv.isApplyingProgrammaticOffset {
                // 分页态严格锁死当前页偏移，防止 UIKit 选中文本或重排时自行滚回章首
                if abs(tv.contentOffset.y - tv.targetOriginY) > 0.25 || tv.contentOffset.x != 0 {
                    tv.setProgrammaticContentOffset(CGPoint(x: 0, y: tv.targetOriginY))
                }
            }
        }

        @MainActor
        func scrollViewWillEndDragging(
            _ scrollView: UIScrollView,
            withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            guard isScrollMode && !isAutoReading,
                  pendingBoundaryDirection != 0,
                  Date().timeIntervalSince(lastBoundaryTriggerAt) >= 0.75 else {
                return
            }
            // 触发跨章瞬间清零惯性速度，防止新章落地继续回弹
            targetContentOffset.pointee = scrollView.contentOffset
        }

        @MainActor
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            guard let tv = scrollView as? SilentMenuTextView else { return }
            let direction = pendingBoundaryDirection
            pendingBoundaryDirection = 0
            didTriggerHapticForBoundary = false
            updateBoundaryHint(nil)

            guard isScrollMode && !isAutoReading else { return }
            guard direction != 0,
                  Date().timeIntervalSince(lastBoundaryTriggerAt) >= 0.75 else {
                if !decelerate { finishManualScroll(in: tv) }
                return
            }
            let maxY = tv.maxScrollOffsetY
            let isShortChapter = tv.isShortScrollContent
            let triggerThreshold: CGFloat = isShortChapter ? 72 : 58

            if direction == 1, canPullNext, (tv.contentOffset.y - maxY) > triggerThreshold {
                lastBoundaryTriggerAt = Date()
                tv.setProgrammaticContentOffset(CGPoint(x: 0, y: max(0, min(maxY, tv.contentOffset.y))))
                onPullNextChapter?()
            } else if direction == -1, canPullPrevious, (-tv.contentOffset.y) > triggerThreshold {
                lastBoundaryTriggerAt = Date()
                tv.setProgrammaticContentOffset(.zero)
                onPullPreviousChapter?()
            }
        }

        @available(iOS 16.0, *)
        @MainActor
        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            UIMenu(children: [])
        }

        @MainActor
        func textViewDidChangeSelection(_ textView: UITextView) {
            if #unavailable(iOS 16.0) {
                UIMenuController.shared.hideMenu(from: textView)
            }

            let range = textView.selectedRange
            guard range.length > 0,
                  let nsText = textView.text as NSString?,
                  range.location >= 0,
                  range.location + range.length <= nsText.length else {
                if lastPublishedSelectedText != nil || lastPublishedSelectedRect != nil || selectedText != nil || selectedRect != nil {
                    lastSelectionActiveAt = Date()
                    lastPublishedSelectedText = nil
                    lastPublishedSelectedRect = nil
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            guard self.lastPublishedSelectedText == nil else { return }
                            if self.selectedText != nil { self.selectedText = nil }
                            if self.selectedRect != nil { self.selectedRect = nil }
                        }
                    }
                }
                return
            }

            lastSelectionActiveAt = Date()
            let picked = PureReadListeningParagraph.strippingMarkers(nsText.substring(with: range)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !picked.isEmpty else {
                // 长按落到首行全角缩进/纯空白时，不弹出空白菜单，也不强行打断正在拖动的选区
                if lastPublishedSelectedText != nil || lastPublishedSelectedRect != nil || selectedText != nil || selectedRect != nil {
                    lastPublishedSelectedText = nil
                    lastPublishedSelectedRect = nil
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            guard self.lastPublishedSelectedText == nil else { return }
                            if self.selectedText != nil { self.selectedText = nil }
                            if self.selectedRect != nil { self.selectedRect = nil }
                        }
                    }
                }
                return
            }

            onSelectionRange?(range)
            var nextRect: CGRect? = lastPublishedSelectedRect
            if let textRange = textView.selectedTextRange {
                let rects = textView.selectionRects(for: textRange)
                    .map(\.rect)
                    .filter { !$0.isEmpty && $0.width > 0.5 && $0.height > 0.5 }
                let union = rects.reduce(CGRect.null) { $0.union($1) }
                let rawRect = !union.isNull ? union : textView.firstRect(for: textRange)
                if !rawRect.isNull && !rawRect.isInfinite {
                    nextRect = rawRect.offsetBy(dx: 0, dy: -textView.contentOffset.y)
                }
            }

            let textChanged = lastPublishedSelectedText != picked
            let rectChanged: Bool
            switch (lastPublishedSelectedRect, nextRect) {
            case (nil, nil):
                rectChanged = false
            case (nil, .some), (.some, nil):
                rectChanged = true
            case let (.some(prev), .some(cur)):
                rectChanged = abs(prev.minX - cur.minX) > 2
                    || abs(prev.minY - cur.minY) > 2
                    || abs(prev.width - cur.width) > 2
                    || abs(prev.height - cur.height) > 2
            }

            guard textChanged || rectChanged else { return }
            lastPublishedSelectedText = picked
            lastPublishedSelectedRect = nextRect

            let publishText = picked
            let publishRect = nextRect
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard self.lastPublishedSelectedText == publishText else { return }
                    if self.selectedText != publishText {
                        self.selectedText = publishText
                    }
                    if let publishRect {
                        if let prev = self.selectedRect {
                            let moved = abs(prev.minX - publishRect.minX) > 2
                                || abs(prev.minY - publishRect.minY) > 2
                                || abs(prev.width - publishRect.width) > 2
                                || abs(prev.height - publishRect.height) > 2
                            if moved { self.selectedRect = publishRect }
                        } else {
                            self.selectedRect = publishRect
                        }
                    }
                }
            }
        }

        @MainActor
        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let tv = textView else { return }
            let wasSelecting = hadSelectionAtTouchDown || tv.selectedRange.length > 0 || selectedText != nil
            hadSelectionAtTouchDown = false
            if wasSelecting || Date().timeIntervalSince(lastSelectionActiveAt) < 0.35 {
                if wasSelecting {
                    lastSelectionActiveAt = Date()
                }
                if tv.selectedRange.location != 0 || tv.selectedRange.length != 0 {
                    tv.selectedRange = NSRange(location: 0, length: 0)
                }
                if tv.isFirstResponder {
                    tv.resignFirstResponder()
                }
                lastPublishedSelectedText = nil
                lastPublishedSelectedRect = nil
                if selectedText != nil || selectedRect != nil {
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            guard self.lastPublishedSelectedText == nil else { return }
                            if self.selectedText != nil { self.selectedText = nil }
                            if self.selectedRect != nil { self.selectedRect = nil }
                        }
                    }
                }
                return
            }
            guard Date().timeIntervalSince(lastPanEndedAt) > 0.22 else { return }

            let raw = gesture.location(in: tv)
            for btn in tv.paragraphPlayButtons where !btn.isHidden {
                let ptInBtn = tv.convert(raw, to: btn)
                if btn.point(inside: ptInBtn, with: nil) {
                    return
                }
            }
            for btn in tv.paragraphCommentButtons where !btn.isHidden {
                let ptInBtn = tv.convert(raw, to: btn)
                if btn.point(inside: ptInBtn, with: nil) {
                    return
                }
            }

            // 优先命中 EPUB 脚注 [注N]、内联插图胶囊与已识别实体虚线，避免误触发翻页
            let pointInContainer = CGPoint(
                x: raw.x - tv.textContainerInset.left,
                y: raw.y - tv.textContainerInset.top
            )
            let lm = tv.layoutManager
            let glyphCount = lm.numberOfGlyphs
            if glyphCount > 0, let attrText = tv.attributedText, attrText.length > 0 {
                var fraction: CGFloat = 0
                let glyphIdx = lm.glyphIndex(for: pointInContainer, in: tv.textContainer, fractionOfDistanceThroughGlyph: &fraction)
                if glyphIdx < glyphCount {
                    let hitGlyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: tv.textContainer)
                    let charIdx = lm.characterIndexForGlyph(at: glyphIdx)
                    if hitGlyphRect.insetBy(dx: -12, dy: -10).contains(pointInContainer), charIdx < attrText.length {
                        if let label = attrText.attribute(.pureReadFootnoteLabel, at: charIdx, effectiveRange: nil) as? String {
                            PRHaptics.tap()
                            onTapFootnote?(label)
                            return
                        }
                        if let filename = attrText.attribute(.pureReadImageFilename, at: charIdx, effectiveRange: nil) as? String {
                            let alt = (attrText.attribute(.pureReadImageAlt, at: charIdx, effectiveRange: nil) as? String) ?? ""
                            PRHaptics.tap()
                            onTapImage?(filename, alt)
                            return
                        }
                        // 对短小脚注标记放宽邻近 2 字范围命中（提升手指点中率）
                        let probeStart = max(0, charIdx - 2)
                        let probeEnd = min(attrText.length - 1, charIdx + 2)
                        for probeChar in probeStart...probeEnd where probeChar != charIdx {
                            if let label = attrText.attribute(.pureReadFootnoteLabel, at: probeChar, effectiveRange: nil) as? String {
                                let probeGlyph = lm.glyphIndexForCharacter(at: probeChar)
                                if probeGlyph < glyphCount {
                                    let probeRect = lm.boundingRect(forGlyphRange: NSRange(location: probeGlyph, length: 1), in: tv.textContainer)
                                    if probeRect.insetBy(dx: -12, dy: -10).contains(pointInContainer) {
                                        PRHaptics.tap()
                                        onTapFootnote?(label)
                                        return
                                    }
                                }
                            }
                        }
                    }

                    if let onTapListeningParagraph, charIdx < attrText.length {
                        let lineRect = lm.lineFragmentUsedRect(forGlyphAt: glyphIdx, effectiveRange: nil)
                        if (hitGlyphRect.insetBy(dx: -14, dy: -10).contains(pointInContainer)
                            || lineRect.insetBy(dx: -6, dy: -6).contains(pointInContainer)),
                           let index = attrText.attribute(.pureReadListeningParagraph, at: charIdx, effectiveRange: nil) as? Int {
                            PRHaptics.tap()
                            onTapListeningParagraph(index)
                            return
                        }
                        // 点击展开态原文左侧淡竖线区域（x <= 18pt）快捷收起整组
                        if pointInContainer.x <= 18,
                           lineRect.insetBy(dx: -18, dy: -6).contains(pointInContainer),
                           let railIdx = attrText.attribute(.pureReadListeningRailParagraph, at: charIdx, effectiveRange: nil) as? Int {
                            PRHaptics.tap()
                            onTapListeningParagraph(railIdx)
                            return
                        }
                        let probeStart = max(0, charIdx - 2)
                        let probeEnd = min(attrText.length - 1, charIdx + 2)
                        for probeChar in probeStart...probeEnd where probeChar != charIdx {
                            if let index = attrText.attribute(.pureReadListeningParagraph, at: probeChar, effectiveRange: nil) as? Int {
                                let probeGlyph = lm.glyphIndexForCharacter(at: probeChar)
                                if probeGlyph < glyphCount {
                                    let probeRect = lm.boundingRect(forGlyphRange: NSRange(location: probeGlyph, length: 1), in: tv.textContainer)
                                    if probeRect.insetBy(dx: -12, dy: -10).contains(pointInContainer) {
                                        PRHaptics.tap()
                                        onTapListeningParagraph(index)
                                        return
                                    }
                                }
                            }
                        }
                    }

                    // 精准命中带虚线的实体提及（紧贴字框 ±2pt，避免行尾空白误触）
                    if let onTapEntityMention,
                       let entityLM = entityLayoutManager ?? (lm as? PureReadEntityUnderlineLayoutManager),
                       charIdx < attrText.length,
                       hitGlyphRect.insetBy(dx: -2, dy: -2).contains(pointInContainer),
                       let entityID = entityLM.entityID(atCharacterIndex: charIdx) {
                        PRHaptics.tap()
                        onTapEntityMention(entityID, NSMaxRange((attrText.string as NSString).rangeOfComposedCharacterSequence(at: charIdx)))
                        return
                    }

                    // 逐段聚光灯模式：点击正文段落可先尝试聚焦该段
                    if focusDimmingEnabled, let onTapParagraph, let fullText = tv.text, !fullText.isEmpty {
                        let paraRanges = PureReadPaginator.paragraphRanges(in: fullText)
                        if let paraIdx = paraRanges.firstIndex(where: { NSLocationInRange(charIdx, $0) }) {
                            let localPt = CGPoint(x: raw.x, y: raw.y - tv.contentOffset.y)
                            if onTapParagraph(paraIdx, localPt) {
                                return
                            }
                        }
                    }
                }
            }

            onTap?(CGPoint(x: raw.x, y: raw.y - tv.contentOffset.y))
        }

        @MainActor
        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended,
                  isDoubleTapParagraphEnabled,
                  let tv = textView,
                  let onDoubleTapParagraph else { return }
            guard tv.selectedRange.length == 0, selectedText == nil else { return }
            guard let fullText = tv.text, !fullText.isEmpty else { return }
            let raw = gesture.location(in: tv)
            let pointInContainer = CGPoint(
                x: raw.x - tv.textContainerInset.left,
                y: raw.y - tv.textContainerInset.top
            )
            let lm = tv.layoutManager
            let glyphCount = lm.numberOfGlyphs
            guard glyphCount > 0 else { return }
            let glyphIdx = lm.glyphIndex(for: pointInContainer, in: tv.textContainer)
            guard glyphIdx < glyphCount else { return }
            let charIdx = lm.characterIndexForGlyph(at: glyphIdx)
            let nsText = fullText as NSString
            let paraRanges = PureReadPaginator.paragraphRanges(in: fullText)
            guard let range = paraRanges.first(where: { NSLocationInRange(charIdx, $0) }),
                  NSMaxRange(range) <= nsText.length else { return }
            let paragraph = PureReadListeningParagraph.strippingMarkers(nsText.substring(with: range)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !paragraph.isEmpty, !paragraph.hasPrefix("[[IMG:"), !paragraph.hasPrefix("🖼") else { return }
            PRHaptics.tap(intensity: 0.85)
            onDoubleTapParagraph(paragraph)
        }

        @MainActor
        @objc func handlePullDownBookmark(_ gesture: UIPanGestureRecognizer) {
            guard let host = hostView else { return }
            let refView: UIView = host.window ?? host
            let ty = max(0, gesture.translation(in: refView).y)
            switch gesture.state {
            case .began, .changed:
                onPullDownBookmarkChanged?(ty)
            case .ended:
                lastPanEndedAt = Date()
                pullStartTouchLocationInWindow = nil
                hadSelectionAtPullTouchDown = false
                onPullDownBookmarkEnded?(ty)
            case .cancelled, .failed:
                lastPanEndedAt = Date()
                pullStartTouchLocationInWindow = nil
                hadSelectionAtPullTouchDown = false
                onPullDownBookmarkEnded?(0)
            default:
                break
            }
        }

        @MainActor
        @objc func handlePaginatedPan(_ gesture: UIPanGestureRecognizer) {
            guard let host = hostView else { return }
            let refView: UIView = host.window ?? host
            let tx = gesture.translation(in: refView).x
            let vx = gesture.velocity(in: refView).x
            switch gesture.state {
            case .began, .changed:
                let startLoc = panStartTouchLocationInHost ?? gesture.location(in: host)
                onPaginatedPanChanged?(tx, startLoc)
            case .ended:
                lastPanEndedAt = Date()
                panStartTouchLocationInHost = nil
                panStartTouchLocationInWindow = nil
                hadSelectionAtPanTouchDown = false
                onPaginatedPanEnded?(tx, vx)
            case .cancelled, .failed:
                lastPanEndedAt = Date()
                panStartTouchLocationInHost = nil
                panStartTouchLocationInWindow = nil
                hadSelectionAtPanTouchDown = false
                onPaginatedPanEnded?(0, 0)
            default:
                break
            }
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

        @MainActor
        private func isTouchingSelectionHandle(_ locationInTextView: CGPoint, in tv: UITextView) -> Bool {
            guard tv.selectedRange.length > 0, let range = tv.selectedTextRange else { return false }
            let startHandle = tv.caretRect(for: range.start).insetBy(dx: -28, dy: -28)
            let endHandle = tv.caretRect(for: range.end).insetBy(dx: -28, dy: -28)
            return startHandle.contains(locationInTextView) || endHandle.contains(locationInTextView)
        }

        @MainActor
        private func isTextSelectionOrLongPressGesture(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture is UILongPressGestureRecognizer {
                return true
            }
            let name = NSStringFromClass(type(of: gesture))
            return name.contains("LongPress")
                || name.contains("TextSelection")
                || name.contains("Loupe")
                || name.contains("VariableDelay")
                || name.contains("DoubleTap")
                || name.contains("MultiTap")
                || name.contains("DragSelection")
        }

        @MainActor
        private func isAnyTextSelectionGestureActive(in tv: UITextView) -> Bool {
            let viewsToCheck: [UIView] = [tv, tv.textInputView]
            var seen = Set<ObjectIdentifier>()
            for view in viewsToCheck {
                guard seen.insert(ObjectIdentifier(view)).inserted else { continue }
                for gr in view.gestureRecognizers ?? [] {
                    guard gr !== singleTapGesture,
                          gr !== doubleTapGesture,
                          gr !== pointerScrollGesture,
                          gr !== pagePanGesture,
                          gr !== pullBookmarkGesture else { continue }
                    guard gr.state == .began || gr.state == .changed else { continue }
                    if isTextSelectionOrLongPressGesture(gr) {
                        return true
                    }
                }
            }
            return false
        }

        @MainActor
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var target = touch.view
            while let view = target {
                if view is UIControl { return false }
                target = view.superview
            }
            let hasSelection = (textView?.selectedRange.length ?? 0) > 0 || selectedText != nil
            if gestureRecognizer === singleTapGesture {
                PRHaptics.prepare()
                hadSelectionAtTouchDown = hasSelection
                return true
            }
            if gestureRecognizer === doubleTapGesture {
                return isDoubleTapParagraphEnabled && !hasSelection
            }
            if gestureRecognizer === pullBookmarkGesture {
                hadSelectionAtPullTouchDown = hasSelection
                if hasSelection || !isPullDownBookmarkEnabled {
                    pullStartTouchLocationInWindow = nil
                    return false
                }
                if let host = hostView {
                    pullStartTouchLocationInWindow = host.window.map { touch.location(in: $0) }
                } else {
                    pullStartTouchLocationInWindow = nil
                }
                return true
            }
            if gestureRecognizer === pagePanGesture {
                hadSelectionAtPanTouchDown = hasSelection
                if hasSelection {
                    panStartTouchLocationInHost = nil
                    panStartTouchLocationInWindow = nil
                    return false
                }
                if let host = hostView {
                    panStartTouchLocationInHost = touch.location(in: host)
                    panStartTouchLocationInWindow = host.window.map { touch.location(in: $0) }
                } else {
                    panStartTouchLocationInHost = nil
                    panStartTouchLocationInWindow = nil
                }
                return true
            }
            return true
        }

        @MainActor
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === pullBookmarkGesture {
                guard isPullDownBookmarkEnabled && !isScrollMode && !isAutoReading else { return false }
                guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                      let tv = textView,
                      let host = hostView else { return false }
                guard !hadSelectionAtPullTouchDown, tv.selectedRange.length == 0, selectedText == nil else {
                    return false
                }
                let locInTV = pan.location(in: tv)
                guard !isTouchingSelectionHandle(locInTV, in: tv) else { return false }
                guard !isAnyTextSelectionGestureActive(in: tv) else { return false }
                let refView: UIView = host.window ?? host
                if let startWin = pullStartTouchLocationInWindow {
                    // 避开左右侧边返回热区与顶部系统下拉通知/控制中心热区
                    let edgeZone = PureReadEdgeBackSettings.edgeZoneWidth
                    let containerWidth = host.window?.bounds.width ?? host.bounds.width
                    guard startWin.x > edgeZone && startWin.x < containerWidth - edgeZone && startWin.y > 44 else { return false }
                }
                let v = pan.velocity(in: refView)
                let t = pan.translation(in: refView)
                if abs(v.x) + abs(v.y) >= 15 {
                    return v.y > 0 && abs(v.y) > abs(v.x) * 1.4
                }
                return t.y > 4 && t.y > abs(t.x) * 1.4
            }
            guard gestureRecognizer === pagePanGesture else { return true }
            guard isInteractivePagingEnabled && !isScrollMode && !isAutoReading else { return false }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let tv = textView,
                  let host = hostView else {
                return false
            }
            guard !hadSelectionAtPanTouchDown, tv.selectedRange.length == 0, selectedText == nil else {
                return false
            }
            let locInTV = pan.location(in: tv)
            guard !isTouchingSelectionHandle(locInTV, in: tv) else { return false }
            guard !isAnyTextSelectionGestureActive(in: tv) else { return false }
            return PureReadPaginatedPanGate.shouldBegin(
                pan: pan,
                in: host,
                startInWindow: panStartTouchLocationInWindow
            )
        }

        @MainActor
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer === singleTapGesture {
                if otherGestureRecognizer === pagePanGesture || otherGestureRecognizer === pullBookmarkGesture {
                    return true
                }
                if isDoubleTapParagraphEnabled && otherGestureRecognizer === doubleTapGesture {
                    return true
                }
            }
            if gestureRecognizer === pullBookmarkGesture {
                return otherGestureRecognizer is UIScreenEdgePanGestureRecognizer || otherGestureRecognizer === pagePanGesture
            }
            return gestureRecognizer === pagePanGesture && otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
        }

        @MainActor
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer === pagePanGesture || otherGestureRecognizer === pagePanGesture
                || gestureRecognizer === pullBookmarkGesture || otherGestureRecognizer === pullBookmarkGesture
                || gestureRecognizer === doubleTapGesture || otherGestureRecognizer === doubleTapGesture {
                return false
            }
            if gestureRecognizer === singleTapGesture {
                if let otherTap = otherGestureRecognizer as? UITapGestureRecognizer {
                    return otherTap.numberOfTapsRequired == 1
                }
                if isTextSelectionOrLongPressGesture(otherGestureRecognizer) || otherGestureRecognizer is UIPanGestureRecognizer {
                    return false
                }
                return false
            }
            if gestureRecognizer === pointerScrollGesture {
                return true
            }
            return false
        }
    }

    /// 禁用系统默认弹出复制/查找气泡，并在分页态屏蔽 UIKit 自动滚动跳回章首。
    final class SilentMenuTextView: UITextView {
        var targetOriginY: CGFloat = 0
        var targetVisibleHeight: CGFloat = 0
        var allowFreeScroll: Bool = false
        var isApplyingProgrammaticOffset: Bool = false

        var maxScrollOffsetY: CGFloat {
            max(0, contentSize.height + contentInset.bottom - bounds.height)
        }

        var isShortScrollContent: Bool {
            contentSize.height + contentInset.bottom <= bounds.height + 24
        }
        var paragraphPlayButtons: [UIButton] = []
        var paragraphCommentButtons: [UIButton] = []

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }

        @available(iOS 16.0, *)
        override func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            UIMenu(children: [])
        }

        override func becomeFirstResponder() -> Bool {
            if #unavailable(iOS 16.0) {
                UIMenuController.shared.menuItems = []
            }
            return super.becomeFirstResponder()
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if selectedRange.length > 0 {
                return bounds.insetBy(dx: -16, dy: -20).contains(point)
            }
            return super.point(inside: point, with: event)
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
            var expandRight: CGFloat = 8

            override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
                let left = max(0, (36 - bounds.width) * 0.5)
                let dy = min(0, (bounds.height - 36) * 0.5)
                let rect = CGRect(
                    x: bounds.minX - left,
                    y: bounds.minY + dy,
                    width: bounds.width + left + expandRight,
                    height: bounds.height - dy * 2
                )
                return rect.contains(point)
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
            listeningParagraphs: [Int: PureReadListeningParagraph],
            onPlayMarked: ((PureReadListeningParagraph) -> Void)?,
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
            var paragraphIndex = 0
            while cursor < nsFull.length {
                let mark = listeningParagraphs[paragraphIndex]
                paragraphIndex += 1
                let paraRange = nsFull.paragraphRange(for: NSRange(location: cursor, length: 0))
                cursor = NSMaxRange(paraRange)
                if paraRange.location < titlePrefixLen { continue }
                if mark?.isCollapsedSkip == true { continue }

                let rawPara = PureReadListeningParagraph.strippingMarkers(nsFull.substring(with: paraRange)).trimmingCharacters(in: .whitespacesAndNewlines)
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
                if mark?.brief != nil {
                    btn.expandRight = 1
                }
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
                btn.accessibilityLabel = isSpeakingThis ? "暂停或继续此段"
                    : mark.map {
                        switch $0.kind {
                        case .brief: return $0.expanded ? "从本段开始朗读" : "朗读简述"
                        case .briefExpandedContinuation: return "从本段开始朗读"
                        case .skippedFolded, .skippedExpandedContinuation, .skippedTail:
                            return $0.segment != nil ? "补听这一段" : "从本段开始朗读"
                        }
                    } ?? "从本段开始朗读"
                btn.addAction(UIAction { _ in
                    PRHaptics.tap()
                    if isSpeakingThis {
                        onToggleCurrent?()
                    } else if let mark {
                        onPlayMarked?(mark)
                    } else {
                        onSpeak?(rawPara)
                    }
                }, for: .touchUpInside)
                addSubview(btn)
                paragraphPlayButtons.append(btn)
            }
        }

        /// 段尾微气泡按钮（带左下角细微气泡尾角 + 扩大至 ≥36pt 触控热区）。
        private final class CommentBubbleButton: UIButton {
            private let bubbleLayer = CAShapeLayer()
            var fillColor: UIColor = .clear
            var strokeColor: UIColor = .clear

            override init(frame: CGRect) {
                super.init(frame: frame)
                layer.insertSublayer(bubbleLayer, at: 0)
            }

            required init?(coder: NSCoder) {
                fatalError("init(coder:) has not been implemented")
            }

            override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
                let left = max(0, (36 - bounds.width) * 0.5)
                let dy = min(0, (bounds.height - 36) * 0.5)
                let rect = CGRect(
                    x: bounds.minX - left,
                    y: bounds.minY + dy,
                    width: bounds.width + left + 10,
                    height: bounds.height - dy * 2
                )
                return rect.contains(point)
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                bubbleLayer.frame = bounds
                let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
                guard rect.width > 6, rect.height > 6 else { return }
                let r: CGFloat = min(5.5, rect.height * 0.36)
                let tailCorner: CGFloat = 1.6
                let path = UIBezierPath()
                path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
                path.addArc(withCenter: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
                path.addArc(withCenter: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: 0, endAngle: .pi / 2, clockwise: true)
                path.addLine(to: CGPoint(x: rect.minX + tailCorner, y: rect.maxY))
                path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - tailCorner), controlPoint: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
                path.addArc(withCenter: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r, startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
                path.close()
                bubbleLayer.path = path.cgPath
                bubbleLayer.fillColor = fillColor.cgColor
                bubbleLayer.strokeColor = strokeColor.cgColor
                bubbleLayer.lineWidth = 0.85
            }
        }

        /// 在段尾精准叠加段评数字气泡（不修改正文排版、零重排跳动，同时支持分页与滚动模式）。
        func refreshParagraphCommentButtons(
            badges: [PureReadParagraphCommentBadge],
            chapterTitle: String?,
            fontSize: CGFloat,
            paragraphSpacing: CGFloat,
            textColor: UIColor,
            isDark: Bool,
            animateFadeIn: Bool,
            onTapBadge: ((PureReadParagraphCommentBadge, String) -> Void)?
        ) {
            for btn in paragraphCommentButtons {
                btn.removeFromSuperview()
            }
            paragraphCommentButtons.removeAll()
            guard !badges.isEmpty, let full = text, !full.isEmpty else { return }
            if !allowFreeScroll && targetVisibleHeight <= 10 { return }

            let nsFull = full as NSString
            let titlePrefixLen: Int
            if let t = chapterTitle, !t.isEmpty, full.hasPrefix(t) {
                titlePrefixLen = (t as NSString).length
            } else {
                titlePrefixLen = 0
            }

            struct BodyPara {
                let index: Int
                let range: NSRange
                let rawText: String
                let compactText: String
            }
            var bodyParas: [BodyPara] = []
            bodyParas.reserveCapacity(64)
            var cursor = 0
            var bodyIdx = 0
            while cursor < nsFull.length {
                let paraRange = nsFull.paragraphRange(for: NSRange(location: cursor, length: 0))
                cursor = NSMaxRange(paraRange)
                if paraRange.location < titlePrefixLen { continue }
                let trimmed = PureReadListeningParagraph.strippingMarkers(nsFull.substring(with: paraRange)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let compact = trimmed.filter { !$0.isWhitespace }
                bodyParas.append(BodyPara(index: bodyIdx, range: paraRange, rawText: trimmed, compactText: compact))
                bodyIdx += 1
            }
            guard !bodyParas.isEmpty else { return }

            // 将每个段评角标精确映射到正文自然段（优先序号+摘要双重校验，防标题/净化规则导致错位）
            var matchedByPara: [Int: PureReadParagraphCommentBadge] = [:]
            for badge in badges where badge.count > 0 {
                let previewCompact = (badge.quotePreview ?? "").filter { !$0.isWhitespace }
                let probe = String(previewCompact.prefix(min(8, previewCompact.count)))
                var resolvedIdx: Int? = nil
                if badge.paragraphIndex >= 0, badge.paragraphIndex < bodyParas.count {
                    let candidate = bodyParas[badge.paragraphIndex]
                    if probe.isEmpty || candidate.compactText.hasPrefix(probe) || candidate.compactText.contains(probe) {
                        resolvedIdx = badge.paragraphIndex
                    }
                }
                if resolvedIdx == nil, !probe.isEmpty {
                    let matches = bodyParas.filter { $0.compactText.hasPrefix(probe) || $0.compactText.contains(probe) }
                    if let nearest = matches.min(by: { abs($0.index - badge.paragraphIndex) < abs($1.index - badge.paragraphIndex) }) {
                        resolvedIdx = nearest.index
                    }
                }
                if resolvedIdx == nil, badge.paragraphIndex >= 0, badge.paragraphIndex < bodyParas.count {
                    resolvedIdx = badge.paragraphIndex
                }
                if let idx = resolvedIdx, matchedByPara[idx] == nil {
                    matchedByPara[idx] = badge
                }
            }
            guard !matchedByPara.isEmpty else { return }

            let minY = allowFreeScroll ? -CGFloat.greatestFiniteMagnitude : (targetOriginY - 2)
            let maxY = allowFreeScroll ? CGFloat.greatestFiniteMagnitude : (targetOriginY + targetVisibleHeight - 2)
            let containerWidth = max(40, textContainer.size.width > 10 ? textContainer.size.width : bounds.width - textContainerInset.left - textContainerInset.right)
            let insetLeft = textContainerInset.left
            let insetTop = textContainerInset.top
            let badgeFont = UIFont.monospacedDigitSystemFont(ofSize: max(10, min(12, round(fontSize * 0.58))), weight: .semibold)
            let badgeHeight = min(19, max(16, round(fontSize * 0.88)))
            let glyphCount = layoutManager.numberOfGlyphs
            guard glyphCount > 0 else { return }

            for para in bodyParas {
                guard let badge = matchedByPara[para.index] else { continue }
                // 定位本段最后一个可见字符的字形框
                var lastChar = NSMaxRange(para.range) - 1
                while lastChar > para.range.location {
                    let ch = nsFull.character(at: lastChar)
                    if ch == 0x0A || ch == 0x0D || ch == 0x20 || ch == 0x09 {
                        lastChar -= 1
                    } else {
                        break
                    }
                }
                guard lastChar >= para.range.location, lastChar < nsFull.length else { continue }
                let lastGlyph = layoutManager.glyphIndexForCharacter(at: lastChar)
                guard lastGlyph < glyphCount else { continue }

                let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: lastGlyph, length: 1), in: textContainer)
                let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                let centerY = insetTop + lineRect.midY
                guard centerY >= minY && centerY <= maxY else { continue }

                let labelText = badge.hasAuthorComment ? "作·\(badge.compactCountText)" : badge.compactCountText
                let textWidth = ceil((labelText as NSString).size(withAttributes: [.font: badgeFont]).width)
                let badgeWidth = max(22, textWidth + 11)

                let inlineX = insetLeft + glyphRect.maxX + 6
                let maxAllowedX = insetLeft + containerWidth - badgeWidth
                let frameX: CGFloat
                let frameY: CGFloat
                if inlineX <= maxAllowedX + 2 {
                    // 段尾行内落位：紧跟末字右侧并垂直居中
                    frameX = round(inlineX)
                    frameY = round(centerY - badgeHeight * 0.5)
                } else {
                    // 末行已满时：顺滑贴靠段末右下角段距留白处，绝不遮盖正文文字
                    frameX = round(max(insetLeft, maxAllowedX))
                    let gutterY = insetTop + lineRect.maxY + min(2, max(0, (paragraphSpacing - badgeHeight) * 0.25))
                    if !allowFreeScroll && (gutterY + badgeHeight) > (targetOriginY + targetVisibleHeight) {
                        frameY = round(insetTop + lineRect.maxY - badgeHeight * 0.85)
                    } else {
                        frameY = round(gutterY)
                    }
                }

                let btn = CommentBubbleButton(type: .system)
                btn.frame = CGRect(x: frameX, y: frameY, width: badgeWidth, height: badgeHeight)
                btn.setTitle(labelText, for: .normal)
                btn.titleLabel?.font = badgeFont

                if badge.hasAuthorComment {
                    let fg = isDark
                        ? UIColor(red: 0.99, green: 0.80, blue: 0.36, alpha: 0.95)
                        : UIColor(red: 0.72, green: 0.45, blue: 0.08, alpha: 0.95)
                    btn.setTitleColor(fg, for: .normal)
                    btn.fillColor = fg.withAlphaComponent(isDark ? 0.16 : 0.11)
                    btn.strokeColor = fg.withAlphaComponent(isDark ? 0.42 : 0.34)
                } else if badge.isHot {
                    let fg = isDark
                        ? UIColor(red: 1.00, green: 0.58, blue: 0.36, alpha: 0.95)
                        : UIColor(red: 0.88, green: 0.37, blue: 0.16, alpha: 0.92)
                    btn.setTitleColor(fg, for: .normal)
                    btn.fillColor = fg.withAlphaComponent(isDark ? 0.15 : 0.09)
                    btn.strokeColor = fg.withAlphaComponent(isDark ? 0.40 : 0.32)
                } else {
                    let fg = textColor.withAlphaComponent(isDark ? 0.66 : 0.54)
                    btn.setTitleColor(fg, for: .normal)
                    btn.fillColor = textColor.withAlphaComponent(isDark ? 0.08 : 0.04)
                    btn.strokeColor = textColor.withAlphaComponent(isDark ? 0.24 : 0.18)
                }

                btn.accessibilityLabel = "第 \(para.index + 1) 段，\(badge.count) 条段评"
                let capturedText = para.rawText
                btn.addAction(UIAction { _ in
                    PRHaptics.tap()
                    onTapBadge?(badge, capturedText)
                }, for: .touchUpInside)

                if animateFadeIn {
                    btn.alpha = 0
                }
                addSubview(btn)
                paragraphCommentButtons.append(btn)
            }

            if animateFadeIn && !paragraphCommentButtons.isEmpty {
                let added = paragraphCommentButtons
                UIView.animate(withDuration: 0.20, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
                    for btn in added {
                        btn.alpha = 1
                    }
                }
            }
        }
    }

    /// 轻量容器视图：用原生 `clipContainer.frame.height` + `clipsToBounds` 精准裁切单页可视窗口，彻底摒弃 `CALayer.mask`；
    /// 选中态通过外扩 `point(inside:with:)` 触控热区保证首行/末行水滴手柄始终可拖，且绝不泄露下一页像素。
    final class PageHostView: UIView {
        final class SelectionAwareClipContainer: UIView {
            weak var textView: SilentMenuTextView?

            override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
                if let tv = textView, tv.selectedRange.length > 0 {
                    return bounds.insetBy(dx: -16, dy: -20).contains(point)
                }
                return super.point(inside: point, with: event)
            }
        }

        let clipContainer = SelectionAwareClipContainer()
        let textView: SilentMenuTextView
        var targetRange: NSRange = NSRange(location: 0, length: 0)
        var targetIsLastPage: Bool = false
        var targetOriginY: CGFloat = 0
        var targetVisibleHeight: CGFloat = 0
        var allowFreeScroll: Bool = false
        private var lastLayoutBounds: CGSize = .zero

        init(frame: CGRect, textView: SilentMenuTextView) {
            self.textView = textView
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
            clipsToBounds = false
            clipContainer.textView = textView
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

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if textView.selectedRange.length > 0 {
                return bounds.insetBy(dx: -16, dy: -20).contains(point)
            }
            return super.point(inside: point, with: event)
        }

        private func resolveLiveWindow(
            fallbackOriginY: CGFloat,
            fallbackVisibleHeight: CGFloat,
            hostH: CGFloat
        ) -> (originY: CGFloat, visibleHeight: CGFloat) {
            let textLength = textView.textStorage.length
            guard !allowFreeScroll,
                  textLength > 0,
                  targetRange.length > 0 else {
                return (fallbackOriginY, fallbackVisibleHeight)
            }
            return PureReadPaginator.resolveLivePageWindow(
                layoutManager: textView.layoutManager,
                textLength: textLength,
                pageRange: targetRange,
                isLastPage: targetIsLastPage,
                fallbackOriginY: fallbackOriginY,
                fallbackVisibleHeight: fallbackVisibleHeight,
                viewportHeight: hostH
            )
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

                let desiredTextBottomInset: CGFloat = allowFreeScroll ? 24 : max(hostH + 200, 1200)
                if abs(textView.textContainerInset.bottom - desiredTextBottomInset) > 1 {
                    textView.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: desiredTextBottomInset, right: 0)
                }
                let desiredScrollInset = UIEdgeInsets(
                    top: 0,
                    left: 0,
                    bottom: allowFreeScroll ? 76 : desiredTextBottomInset,
                    right: 0
                )
                if textView.contentInset != desiredScrollInset {
                    textView.contentInset = desiredScrollInset
                }
                let usedH = ceil(textView.layoutManager.usedRect(for: textView.textContainer).height)
                let minContentH = allowFreeScroll
                    ? (usedH + desiredTextBottomInset)
                    : max(usedH + desiredTextBottomInset, finalOriginY + hostH + 200)
                if abs(textView.contentSize.height - minContentH) > 1 || abs(textView.contentSize.width - hostW) > 1 {
                    textView.contentSize = CGSize(width: hostW, height: minContentH)
                }
                if allowFreeScroll {
                    if resetFreeScrollToOrigin {
                        let maxY = textView.maxScrollOffsetY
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
                if textView.selectedRange.length > 0,
                   abs(bounds.width - lastLayoutBounds.width) <= 0.25,
                   abs(bounds.height - lastLayoutBounds.height) <= 0.25 {
                    return
                }
                lastLayoutBounds = bounds.size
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
            onTapFootnote: onTapFootnote,
            onTapImage: onTapImage,
            onTapParagraph: onTapParagraph,
            onSpeakParagraph: onSpeakParagraph,
            onToggleCurrentSpeech: onToggleCurrentSpeech,
            onScrollWheelTurn: onScrollWheelTurn,
            onAutoReadOffsetChanged: onAutoReadOffsetChanged,
            onAutoReadReachedEnd: onAutoReadReachedEnd,
            onPullNextChapter: onPullNextChapter,
            onPullPreviousChapter: onPullPreviousChapter,
            onBoundaryPullHintChanged: onBoundaryPullHintChanged,
            onScrollBottomStateChanged: onScrollBottomStateChanged,
            onUserManualScroll: onUserManualScroll,
            onTapEntityMention: onTapEntityMention,
            onPaginatedPanChanged: onPaginatedPanChanged,
            onPaginatedPanEnded: onPaginatedPanEnded
        )
    }

    func makeUIView(context: Context) -> PageHostView {
        context.coordinator.onTapListeningParagraph = onTapListeningParagraph
        let freeScroll = isScrollMode || isAutoReading
        // 显式构造 TextKit 1 (PureReadEntityUnderlineLayoutManager) 并走 designated init，全版本 iOS 15+ 严格一致
        let storage = NSTextStorage()
        let lm = PureReadEntityUnderlineLayoutManager()
        lm.usesFontLeading = true
        lm.hyphenationFactor = 0
        lm.allowsNonContiguousLayout = false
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
        tv.alwaysBounceVertical = isScrollMode && !isAutoReading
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
        tap.delaysTouchesBegan = false
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delaysTouchesBegan = false
        doubleTap.cancelsTouchesInView = true
        doubleTap.isEnabled = isDoubleTapParagraphEnabled
        doubleTap.delegate = context.coordinator
        tv.addGestureRecognizer(doubleTap)

        let scrollPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePointerScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.allowedTouchTypes = []
        scrollPan.delegate = context.coordinator
        tv.addGestureRecognizer(scrollPan)

        let pagePan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePaginatedPan(_:)))
        pagePan.maximumNumberOfTouches = 1
        pagePan.delaysTouchesBegan = false
        pagePan.delaysTouchesEnded = false
        pagePan.cancelsTouchesInView = true
        pagePan.isEnabled = isInteractivePagingEnabled && !freeScroll
        pagePan.delegate = context.coordinator
        host.addGestureRecognizer(pagePan)

        let pullPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePullDownBookmark(_:)))
        pullPan.maximumNumberOfTouches = 1
        pullPan.delaysTouchesBegan = false
        pullPan.delaysTouchesEnded = false
        pullPan.cancelsTouchesInView = true
        pullPan.isEnabled = isPullDownBookmarkEnabled && !freeScroll
        pullPan.delegate = context.coordinator
        host.addGestureRecognizer(pullPan)

        context.coordinator.hostView = host
        context.coordinator.textView = tv
        context.coordinator.entityLayoutManager = lm
        context.coordinator.singleTapGesture = tap
        context.coordinator.doubleTapGesture = doubleTap
        context.coordinator.pointerScrollGesture = scrollPan
        context.coordinator.pagePanGesture = pagePan
        context.coordinator.pullBookmarkGesture = pullPan
        context.coordinator.wasFreeScroll = freeScroll
        context.coordinator.isScrollMode = isScrollMode
        context.coordinator.isAutoReading = isAutoReading
        context.coordinator.isInteractivePagingEnabled = isInteractivePagingEnabled
        context.coordinator.isPullDownBookmarkEnabled = isPullDownBookmarkEnabled
        context.coordinator.isDoubleTapParagraphEnabled = isDoubleTapParagraphEnabled
        context.coordinator.onPullDownBookmarkChanged = onPullDownBookmarkChanged
        context.coordinator.onPullDownBookmarkEnded = onPullDownBookmarkEnded
        context.coordinator.onDoubleTapParagraph = onDoubleTapParagraph
        context.coordinator.focusDimmingEnabled = focusDimmingEnabled
        context.coordinator.canPullPrevious = canPullPrevious
        context.coordinator.canPullNext = canPullNext
        context.coordinator.lastScrollToTopToken = scrollToTopToken
        context.coordinator.lastScrollToOriginToken = scrollToOriginToken
        context.coordinator.lastFocusScrollToken = focusScrollToken
        context.coordinator.lastSpokenScrollToken = spokenScrollToken
        context.coordinator.lastSpokenAnchor = activeSpokenAnchor
        let sig = computeRenderSignature()
        context.coordinator.lastRenderSignature = sig
        context.coordinator.lastChapterTextKey = chapterTextKey
        context.coordinator.lastFullTextUTF8Count = fullText.utf8.count
        let btnSig = computeParagraphButtonSignature()
        context.coordinator.lastParagraphButtonsSignature = btnSig
        let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolvedFg = textColor.resolvedColor(with: trait)
        previewLayout.liveView = tv
        UIView.performWithoutAnimation {
            let attributed = buildAttributedText()
            tv.attributedText = attributed
            context.coordinator.lastAppliedStorageLength = attributed.length
            previewLayout.liveInput = attributed
            lm.updateEntityMarks(entityMarks, color: resolvedFg.withAlphaComponent(isDark ? 0.55 : 0.5))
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
                activeSpokenText: activeSpokenAnchor?.segmentText ?? activeSpokenText,
                fontSize: spec.fontSize,
                textColor: textColor,
                isDark: isDark,
                listeningParagraphs: listeningParagraphs,
                onPlayMarked: onPlayMarked,
                onSpeak: onSpeakParagraph,
                onToggleCurrent: onToggleCurrentSpeech
            )
        }
        context.coordinator.refreshBottomState(for: tv)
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
        context.coordinator.onTapListeningParagraph = onTapListeningParagraph
        let tv = uiView.textView
        previewLayout.liveView = tv
        let freeScroll = isScrollMode || isAutoReading
        context.coordinator.onSelectionRange = onSelectionRange
        context.coordinator.onTap = onTap
        context.coordinator.onTapFootnote = onTapFootnote
        context.coordinator.onTapImage = onTapImage
        context.coordinator.onTapParagraph = onTapParagraph
        context.coordinator.onSpeakParagraph = onSpeakParagraph
        context.coordinator.onToggleCurrentSpeech = onToggleCurrentSpeech
        context.coordinator.onScrollWheelTurn = onScrollWheelTurn
        context.coordinator.onAutoReadOffsetChanged = onAutoReadOffsetChanged
        context.coordinator.onAutoReadReachedEnd = onAutoReadReachedEnd
        context.coordinator.onPullNextChapter = onPullNextChapter
        context.coordinator.onPullPreviousChapter = onPullPreviousChapter
        context.coordinator.onBoundaryPullHintChanged = onBoundaryPullHintChanged
        context.coordinator.onScrollBottomStateChanged = onScrollBottomStateChanged
        context.coordinator.onUserManualScroll = onUserManualScroll
        context.coordinator.onTapEntityMention = onTapEntityMention
        context.coordinator.onPaginatedPanChanged = onPaginatedPanChanged
        context.coordinator.onPaginatedPanEnded = onPaginatedPanEnded
        context.coordinator.onPullDownBookmarkChanged = onPullDownBookmarkChanged
        context.coordinator.onPullDownBookmarkEnded = onPullDownBookmarkEnded
        context.coordinator.onDoubleTapParagraph = onDoubleTapParagraph
        context.coordinator.isScrollMode = isScrollMode
        context.coordinator.isAutoReading = isAutoReading
        context.coordinator.isInteractivePagingEnabled = isInteractivePagingEnabled
        context.coordinator.isPullDownBookmarkEnabled = isPullDownBookmarkEnabled
        context.coordinator.isDoubleTapParagraphEnabled = isDoubleTapParagraphEnabled
        context.coordinator.focusDimmingEnabled = focusDimmingEnabled
        context.coordinator.canPullPrevious = canPullPrevious
        context.coordinator.canPullNext = canPullNext
        context.coordinator.hostView = uiView
        context.coordinator.textView = tv
        context.coordinator.pagePanGesture?.isEnabled = isInteractivePagingEnabled && !freeScroll
        context.coordinator.pullBookmarkGesture?.isEnabled = isPullDownBookmarkEnabled && !freeScroll
        context.coordinator.doubleTapGesture?.isEnabled = isDoubleTapParagraphEnabled
        tv.bounces = isScrollMode && !isAutoReading
        tv.alwaysBounceVertical = isScrollMode && !isAutoReading

        if context.coordinator.lastClearToken != clearSelectionToken {
            context.coordinator.lastClearToken = clearSelectionToken
            if tv.selectedRange.length > 0 {
                context.coordinator.lastSelectionActiveAt = Date()
            }
            if tv.selectedRange.location != 0 || tv.selectedRange.length != 0 {
                tv.selectedRange = NSRange(location: 0, length: 0)
            }
            if tv.isFirstResponder {
                tv.resignFirstResponder()
            }
            context.coordinator.lastPublishedSelectedText = nil
            context.coordinator.lastPublishedSelectedRect = nil
            if selectedText != nil || selectedRect != nil {
                DispatchQueue.main.async {
                    self.selectedText = nil
                    self.selectedRect = nil
                }
            }
        }

        let hasActiveSelection = tv.selectedRange.length > 0
        let signature = computeRenderSignature()
        let fullTextLengthChanged = context.coordinator.lastFullTextUTF8Count != fullText.utf8.count
        let storageDesynced = context.coordinator.lastAppliedStorageLength >= 0
            && tv.textStorage.length != context.coordinator.lastAppliedStorageLength
        let chapterTextChanged = context.coordinator.lastChapterTextKey != chapterTextKey
            || fullTextLengthChanged
            || storageDesynced
        let contentChanged = chapterTextChanged || context.coordinator.lastRenderSignature != signature
        let enteredFreeScroll = freeScroll && !context.coordinator.wasFreeScroll
        context.coordinator.wasFreeScroll = freeScroll
        if enteredFreeScroll {
            context.coordinator.reachedChapterEndFired = false
            context.coordinator.resetBoundaryPullState()
        }

        let requestedScrollTop = context.coordinator.lastScrollToTopToken != scrollToTopToken
        if requestedScrollTop {
            context.coordinator.lastScrollToTopToken = scrollToTopToken
        }

        let requestedScrollOrigin = context.coordinator.lastScrollToOriginToken != scrollToOriginToken
        if requestedScrollOrigin {
            context.coordinator.lastScrollToOriginToken = scrollToOriginToken
        }

        let requestedFocusScroll = context.coordinator.lastFocusScrollToken != focusScrollToken
        if requestedFocusScroll {
            context.coordinator.lastFocusScrollToken = focusScrollToken
        }

        let requestedSpokenScroll = context.coordinator.lastSpokenScrollToken != spokenScrollToken
        if requestedSpokenScroll {
            context.coordinator.lastSpokenScrollToken = spokenScrollToken
        }
        let spokenAnchorChanged = context.coordinator.lastSpokenAnchor != activeSpokenAnchor
        let spokenTextChanged = context.coordinator.lastSpokenText != activeSpokenText
        let spokenDarkChanged = context.coordinator.lastSpokenIsDark != isDark
        if spokenAnchorChanged {
            context.coordinator.lastSpokenAnchor = activeSpokenAnchor
        }
        if spokenTextChanged {
            context.coordinator.lastSpokenText = activeSpokenText
        }
        if spokenDarkChanged {
            context.coordinator.lastSpokenIsDark = isDark
        }

        if contentChanged && (!hasActiveSelection || chapterTextChanged) {
            context.coordinator.lastRenderSignature = signature
            context.coordinator.lastChapterTextKey = chapterTextKey
            context.coordinator.lastFullTextUTF8Count = fullText.utf8.count
            context.coordinator.reachedChapterEndFired = false
            context.coordinator.clearAppliedSpokenHighlight()
            if chapterTextChanged {
                if tv.selectedRange.length > 0 {
                    tv.selectedRange = NSRange(location: 0, length: 0)
                }
                if tv.isFirstResponder {
                    tv.resignFirstResponder()
                }
                context.coordinator.lastPublishedSelectedText = nil
                context.coordinator.lastPublishedSelectedRect = nil
                context.coordinator.resetBoundaryPullState()
            }
            let preserveOffset = freeScroll && !chapterTextChanged && !enteredFreeScroll && !requestedScrollTop && !requestedScrollOrigin
            let savedOffset = tv.contentOffset
            UIView.performWithoutAnimation {
                let attributed = buildAttributedText()
                tv.attributedText = attributed
                context.coordinator.lastAppliedStorageLength = attributed.length
                previewLayout.liveInput = attributed
                let targetWidth = viewportWidth > 40 ? viewportWidth : max(uiView.bounds.width, viewportWidth)
                if targetWidth > 10 {
                    tv.textContainer.size = CGSize(width: targetWidth, height: .greatestFiniteMagnitude)
                    tv.layoutManager.ensureLayout(for: tv.textContainer)
                }
                if preserveOffset {
                    let clampedY = min(tv.maxScrollOffsetY, max(0, savedOffset.y))
                    tv.setProgrammaticContentOffset(CGPoint(x: 0, y: clampedY))
                }
            }
        }

        // 听书句级高亮改走局部 textStorage 增量着色（锁屏后台态直接跳过，零整章重排）
        if (contentChanged || spokenAnchorChanged || spokenTextChanged || spokenDarkChanged || requestedSpokenScroll),
           UIApplication.shared.applicationState != .background {
            if activeSpokenAnchor != nil || activeSpokenText != nil {
                previewLayout.liveInput = nil
            }
            context.coordinator.applySpokenHighlightIncremental(
                in: tv,
                anchor: activeSpokenAnchor,
                fallbackText: activeSpokenText,
                isDark: isDark
            )
        }

        if let entityLM = context.coordinator.entityLayoutManager ?? (tv.layoutManager as? PureReadEntityUnderlineLayoutManager) {
            let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
            let resolvedFg = textColor.resolvedColor(with: trait)
            entityLM.updateEntityMarks(entityMarks, color: resolvedFg.withAlphaComponent(isDark ? 0.55 : 0.5))
        }

        // 翻页直接按本页 pageRange 从 tv.layoutManager 实时对齐首行与末行裁切，零漂移、零黑屏；
        // 自由滚动/自动阅读模式已在原生 UIScrollView 连续滚动时，不再因 pageOriginY 变化反推 applyPageWindow，彻底断开重排反馈回路。
        let originChangedNeedingSync = !freeScroll && abs(uiView.targetOriginY - pageOriginY) > 0.5
        let needsWindowSync = contentChanged
            || chapterTextChanged
            || (!freeScroll && pageRange != uiView.targetRange)
            || (!freeScroll && isLastPage != uiView.targetIsLastPage)
            || freeScroll != uiView.allowFreeScroll
            || requestedScrollTop
            || requestedScrollOrigin
            || enteredFreeScroll
            || originChangedNeedingSync
            || (!freeScroll && abs(uiView.targetVisibleHeight - pageVisibleHeight) > 0.5)
            || uiView.bounds.width <= 40
        if needsWindowSync && (!hasActiveSelection || chapterTextChanged || pageRange != uiView.targetRange || requestedScrollTop || requestedScrollOrigin || enteredFreeScroll) {
            uiView.applyPageWindow(
                pageRange: pageRange,
                isLastPage: isLastPage,
                originY: requestedScrollTop ? 0 : pageOriginY,
                visibleHeight: pageVisibleHeight,
                allowFreeScroll: freeScroll,
                resetFreeScrollToOrigin: requestedScrollTop || requestedScrollOrigin || enteredFreeScroll || (freeScroll && chapterTextChanged)
            )
        }
        if requestedFocusScroll, let targetPara = focusedParagraphIndex {
            context.coordinator.scrollToParagraph(targetPara, in: tv)
        }
        if followSpokenInScroll,
           let anchor = activeSpokenAnchor,
           (spokenAnchorChanged || requestedSpokenScroll),
           UIApplication.shared.applicationState != .background {
            context.coordinator.scrollToSpokenAnchor(anchor, forceCenter: requestedSpokenScroll, in: tv)
        }
        context.coordinator.refreshBottomState(for: tv)
        context.coordinator.updateAutoReadDriver(active: isAutoReading, paused: autoReadPaused, speed: autoReadSpeed)

        let btnSig = computeParagraphButtonSignature()
        if context.coordinator.lastParagraphButtonsSignature != btnSig {
            context.coordinator.lastParagraphButtonsSignature = btnSig
            tv.refreshParagraphPlayButtons(
                enabled: showParagraphPlayButtons,
                chapterTitle: chapterTitle,
                activeSpokenText: activeSpokenAnchor?.segmentText ?? activeSpokenText,
                fontSize: spec.fontSize,
                textColor: textColor,
                isDark: isDark,
                listeningParagraphs: listeningParagraphs,
                onPlayMarked: onPlayMarked,
                onSpeak: onSpeakParagraph,
                onToggleCurrent: onToggleCurrentSpeech
            )
        }

        let commentSig = computeParagraphCommentSignature()
        if context.coordinator.lastParagraphCommentSignature != commentSig {
            let wasEmpty = context.coordinator.lastParagraphCommentSignature.hasPrefix("empty|")
                || context.coordinator.lastParagraphCommentSignature.isEmpty
            context.coordinator.lastParagraphCommentSignature = commentSig
            tv.refreshParagraphCommentButtons(
                badges: (isAutoReading || paraCommentBadges.isEmpty) ? [] : paraCommentBadges,
                chapterTitle: chapterTitle,
                fontSize: spec.fontSize,
                paragraphSpacing: spec.paragraphSpacing,
                textColor: textColor,
                isDark: isDark,
                animateFadeIn: wasEmpty && !paraCommentBadges.isEmpty,
                onTapBadge: onTapParagraphComment
            )
        }
    }

    static func dismantleUIView(_ uiView: PageHostView, coordinator: Coordinator) {
        coordinator.stopDisplayLink()
    }

    private func computeRenderSignature() -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        textColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let hlSig = highlights.map { "\($0.id):\($0.startOffset):\($0.length):\($0.color.rawValue):\($0.style.rawValue):\($0.quote.count)" }.joined(separator: ",")
        let focusSig = (focusDimmingEnabled ? focusedParagraphIndex : nil).map(String.init) ?? "none"
        // 注意：故意不再包含 activeSpokenAnchor/activeSpokenText，避免听书每切一句就全量重建整章富文本并触发全章 TextKit 重排。
        return "\(spec.signature)|\(isDark)|\(Int(r * 255))-\(Int(g * 255))-\(Int(b * 255))|\(hlSig.hashValue)|\(focusSig)|\(listeningParagraphs.hashValue)"
    }

    private func computeParagraphButtonSignature() -> String {
        guard showParagraphPlayButtons, !isAutoReading, !isScrollMode else { return "off" }
        let segHash = (activeSpokenAnchor?.segmentText ?? activeSpokenText)?.hashValue ?? 0
        return "on|\(chapterTextKey)|\(Int(viewportWidth))|\(Int(pageOriginY))|\(Int(pageVisibleHeight))|\(Int(spec.fontSize * 10))|\(isDark)|\(segHash)|\(listeningParagraphs.hashValue)"
    }

    private func computeParagraphCommentSignature() -> String {
        guard !isAutoReading, !paraCommentBadges.isEmpty else {
            return "empty|\(chapterTextKey)"
        }
        let badgeHash = paraCommentBadges.hashValue
        let windowPart = isScrollMode ? "scroll" : "\(Int(pageOriginY))|\(Int(pageVisibleHeight))"
        return "on|\(chapterTextKey)|\(Int(viewportWidth))|\(windowPart)|\(spec.signature)|\(isDark)|\(badgeHash)"
    }

    private func buildAttributedText() -> NSAttributedString {
        let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let inlineHighlights: [PureReadInlineHighlight] = highlights.map { hl in
            let rgb = hl.color.rgb(isDark: isDark)
            let tint = UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1.0)
            let styleRaw: Int = switch hl.style {
            case .marker: 0
            case .underline: 1
            case .wavy: 2
            }
            return PureReadInlineHighlight(
                quote: hl.quote,
                startOffset: hl.startOffset,
                length: hl.length,
                prefix: hl.prefix,
                suffix: hl.suffix,
                styleRaw: styleRaw,
                tint: tint
            )
        }
        // 朗读句级高亮改由 `applySpokenHighlightIncremental` 增量写入 textStorage，此处只构建基础章节富文本。
        return PureReadPaginator.buildAttributedString(
            text: fullText,
            chapterTitle: chapterTitle,
            spec: spec,
            textColor: textColor.resolvedColor(with: trait),
            highlights: inlineHighlights,
            activeSpokenText: nil,
            activeSpokenAnchor: nil,
            isDark: isDark,
            focusedParagraphIndex: focusDimmingEnabled ? focusedParagraphIndex : nil,
            listeningParagraphs: listeningParagraphs
        )
    }
}

/// 选中文字后锚定在选区正上方/下方的完整跟手浮窗菜单：
/// - 顶行：一键划线胶囊 + 5 色高亮圆点 + 3 种样式图标（荧光 / 下划线 / 波浪线）；
/// - 底行：图标网格（复制 / 写想法 / 问一下 / 查词典 / 朗读 / 金句卡 / 搜本书 / 净化 / 取消）。
struct PureReadFloatingSelectionCallout: View {
    @Environment(\.colorScheme) private var colorScheme

    let selectedText: String
    let activeColor: HighlightColor
    let activeStyle: HighlightStyle
    let onQuickHighlight: (HighlightColor, HighlightStyle) -> Void
    let onCopy: () -> Void
    let onNote: () -> Void
    let onAIExplain: () -> Void
    let onAIDiscuss: () -> Void
    let onDictionary: () -> Void
    let onSpeak: () -> Void
    let onQuoteCard: () -> Void
    let onSearchInBook: () -> Void
    let onReplaceRule: () -> Void
    var onTypoFix: (() -> Void)? = nil
    let onCancel: () -> Void
    var showRecommendedAction = false
    var onAskWho: (() -> Void)? = nil
    var matchedEntityLabel: String? = nil
    var onOpenEntityCard: (() -> Void)? = nil

    var body: some View {
        let dark = colorScheme == .dark
        VStack(spacing: 6) {
            if showRecommendedAction {
                HStack(spacing: 6) {
                    if let matchedEntityLabel, let onOpenEntityCard {
                        characterAction(matchedEntityLabel, icon: "person.text.rectangle", action: onOpenEntityCard)
                            .accessibilityIdentifier("reader.selection.entityCard")
                    } else if let onAskWho {
                        characterAction("这是谁？", icon: "person.crop.circle.badge.questionmark", action: onAskWho)
                            .accessibilityIdentifier("reader.selection.askWho")
                    }
                    characterAction("解释这段", icon: "sparkles", action: onAIExplain)
                        .accessibilityIdentifier("reader.selection.explain")
                }
                Rectangle().fill(ReadingTheme.separator.opacity(0.45)).frame(height: 0.5)
            }

            // 顶行：精致紧凑划线条（等距分布：一键划线胶囊 + 5 色同色环点 + 竖分割 + 3 种轻量化样式图标）
            HStack(spacing: 0) {
                Button {
                    PRHaptics.tap()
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
                        PRHaptics.tap()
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
                gridAction("问一下", icon: "bubble.left", action: onAIDiscuss)
                    .accessibilityIdentifier("reader.selection.quickAsk")
                gridAction("查词典", icon: "character.book.closed", action: onDictionary)
                gridAction("朗读", icon: "speaker.wave.2", action: onSpeak)
                gridAction("金句卡", icon: "quote.opening", action: onQuoteCard)
                gridAction("搜本书", icon: "magnifyingglass", action: onSearchInBook)
                gridAction("净化", icon: "line.3.horizontal.decrease.circle", action: onReplaceRule)
                if let onTypoFix {
                    gridAction("纠错", icon: "character.textbox", action: onTypoFix)
                }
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
            PRHaptics.tap()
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

    private func characterAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(ReadingTheme.accentSoft, in: Capsule())
        }
        .buttonStyle(.plain)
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

/// 分页模式下正文画布与四周边距共用的水平翻页起步门控：
/// - 修复 UIKit 在 `gestureRecognizerShouldBegin` 瞬间 `translation` 常为 `(0,0)` 或极小值导致手势被误杀的问题；
/// - 仅在真正命中侧边返回热区且滑动方向指向屏内时让位，绝不误杀普通左右滑动翻页。
@MainActor
enum PureReadPaginatedPanGate {
    static func shouldBegin(
        pan: UIPanGestureRecognizer,
        in host: UIView,
        startInWindow: CGPoint?
    ) -> Bool {
        let refView: UIView = host.window ?? host
        let v = pan.velocity(in: refView)
        let t = pan.translation(in: refView)
        let liveLoc = pan.location(in: refView)

        let rawDX: CGFloat
        let rawDY: CGFloat
        if let startWin = startInWindow, host.window != nil {
            rawDX = liveLoc.x - startWin.x
            rawDY = liveLoc.y - startWin.y
        } else {
            rawDX = t.x
            rawDY = t.y
        }

        let horizontalDominant: Bool
        let horizontalDirection: CGFloat
        if abs(v.x) + abs(v.y) >= 15 {
            horizontalDominant = abs(v.x) > abs(v.y) * 1.05
            horizontalDirection = v.x
        } else if abs(rawDX) + abs(rawDY) >= 2 {
            horizontalDominant = abs(rawDX) > abs(rawDY) * 1.05
            horizontalDirection = rawDX
        } else {
            horizontalDominant = false
            horizontalDirection = 0
        }
        guard horizontalDominant else { return false }

        if let window = host.window {
            let startWinX = startInWindow?.x ?? liveLoc.x
            let edgeZone = PureReadEdgeBackSettings.edgeZoneWidth
            if startWinX <= edgeZone && horizontalDirection > 0 {
                return false
            }
            if PureReadEdgeBackSettings.isEnabled
                && PureReadEdgeBackSettings.allowBothSides
                && startWinX >= window.bounds.width - edgeZone
                && horizontalDirection < 0 {
                return false
            }
        }
        return true
    }
}

/// 铺设在正文四周边距底层的轻量原生水平拖页接收器：
/// 正文区域内的触控优先由 `PureReadSelectableTextCanvas` 承接（零干扰长按选区与手柄）；
/// 从左右/上下页边距起手的滑动落在此层，确保整屏任意空白边距均可顺畅滑动翻页。
struct PureReadMarginPanBackdrop: UIViewRepresentable {
    let isEnabled: Bool
    let onChanged: (CGFloat, CGPoint) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onChanged: (CGFloat, CGPoint) -> Void
        var onEnded: (CGFloat, CGFloat) -> Void
        weak var hostView: UIView?
        weak var panGesture: UIPanGestureRecognizer?
        private var startInHost: CGPoint?
        private var startInWindow: CGPoint?

        init(
            isEnabled: Bool,
            onChanged: @escaping (CGFloat, CGPoint) -> Void,
            onEnded: @escaping (CGFloat, CGFloat) -> Void
        ) {
            self.isEnabled = isEnabled
            self.onChanged = onChanged
            self.onEnded = onEnded
        }

        @MainActor
        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let host = hostView else { return }
            let refView: UIView = host.window ?? host
            let tx = gesture.translation(in: refView).x
            let vx = gesture.velocity(in: refView).x
            switch gesture.state {
            case .began, .changed:
                let startLoc = startInHost ?? gesture.location(in: host)
                onChanged(tx, startLoc)
            case .ended:
                startInHost = nil
                startInWindow = nil
                onEnded(tx, vx)
            case .cancelled, .failed:
                startInHost = nil
                startInWindow = nil
                onEnded(0, 0)
            default:
                break
            }
        }

        @MainActor
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, let host = hostView else { return false }
            startInHost = touch.location(in: host)
            startInWindow = host.window.map { touch.location(in: $0) }
            return true
        }

        @MainActor
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let host = hostView else {
                return false
            }
            return PureReadPaginatedPanGate.shouldBegin(
                pan: pan,
                in: host,
                startInWindow: startInWindow
            )
        }

        @MainActor
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
        }

        @MainActor
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onChanged: onChanged, onEnded: onEnded)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.cancelsTouchesInView = true
        pan.isEnabled = isEnabled
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        context.coordinator.hostView = view
        context.coordinator.panGesture = pan
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.hostView = uiView
        context.coordinator.panGesture?.isEnabled = isEnabled
    }
}
