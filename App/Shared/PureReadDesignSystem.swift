import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 设计令牌总览
//
// 纯阅设计体系遵循三条原则：
// 1. 克制：同一类意图只用一种动效、一种圆角、一种反馈强度，消除“每处都略有不同”的视觉噪声。
// 2. 跟手：所有手势驱动的形变都 1:1 跟随手指；越界用橡皮筋阻尼；松手时继承手指速度落定。
// 3. 物理：状态切换使用临界阻尼弹簧（无回弹、可随时打断与反向），仅在“确认/收藏”这类
//    情绪化瞬间使用极轻微的回弹。

/// 统一动效令牌。所有 `withAnimation` / `.animation` 应只从这里取值。
enum PRMotion {
    /// 即时反馈：按压回弹、分段/筛选切换、图标替换。约 220ms 落定，无可感知回弹。
    static let snappy = Animation.spring(response: 0.26, dampingFraction: 0.88)
    /// 标准：菜单栏、浮层、卡片出现与消失。临界阻尼，可被打断且反向自然。
    static let standardDuration: TimeInterval = 0.34
    static let standardDamping = 0.92
    static let standard = Animation.spring(response: standardDuration, dampingFraction: standardDamping)
    /// 舒缓：抽屉、整页面板等大面积表面的移动。
    static let gentle = Animation.spring(response: 0.42, dampingFraction: 0.94)
    /// 情绪化确认：书签、收藏、完成等瞬间的极轻微回弹。
    static let expressive = Animation.spring(response: 0.32, dampingFraction: 0.66)
    /// 纯透明度过渡（减弱动态效果时的统一兜底）。
    static let fadeDuration: TimeInterval = 0.16
    static let fade = Animation.easeOut(duration: fadeDuration)
    /// 极短淡入淡出：数字、状态文案等高频小变化。
    static let quickFade = Animation.easeOut(duration: 0.12)

    /// 根据“减弱动态效果”选择位移动画或淡入淡出。
    static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? fade : animation
    }

    static func chromeTransition(
        _ edge: Edge,
        safeAreaInset: CGFloat = 0,
        reduceMotion: Bool
    ) -> AnyTransition {
        if reduceMotion { return .opacity }
        let extra = max(0, safeAreaInset)
        let move: AnyTransition = .move(edge: edge)
        let shifted: AnyTransition
        if extra > 0 {
            switch edge {
            case .top: shifted = move.combined(with: .offset(y: -extra))
            case .bottom: shifted = move.combined(with: .offset(y: extra))
            case .leading: shifted = move.combined(with: .offset(x: -extra))
            case .trailing: shifted = move.combined(with: .offset(x: extra))
            }
        } else {
            shifted = move
        }
        return (edge == .top || edge == .bottom) ? shifted.combined(with: .opacity) : shifted
    }

    static let continuousRotation = Animation.linear(duration: 1).repeatForever(autoreverses: false)

    /// iOS 风格橡皮筋阻尼：越界越拉越紧，永不超过 `dimension`。
    static func rubberBand(_ offset: CGFloat, dimension: CGFloat) -> CGFloat {
        guard dimension > 0, offset != 0 else { return 0 }
        let magnitude = abs(offset)
        let damped = 0.55 * magnitude / (1 + 0.55 * magnitude / dimension)
        return offset < 0 ? -damped : damped
    }

    /// 把手指速度映射到越界后的页面速度，即橡皮筋曲线对位移的导数。
    static func rubberBandVelocity(_ velocity: CGFloat, at offset: CGFloat, dimension: CGFloat) -> CGFloat {
        let stretch = 1 + 0.55 * abs(offset) / max(1, dimension)
        return velocity * 0.55 / (stretch * stretch)
    }
}

/// 统一圆角：按“容器层级”而非随意取值。
enum PRRadius {
    /// 封面、小缩略图。
    static let cover: CGFloat = 5
    /// 输入框、小卡片、行内浮层。
    static let control: CGFloat = 12
    /// 内容卡片、分组。
    static let card: CGFloat = 18
    /// 底部面板、抽屉、大型浮层。
    static let panel: CGFloat = 24
}

/// 4pt 栅格间距。
enum PRSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 20
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// 页面左右安全边距。
    static let page: CGFloat = 20
}

// MARK: - 触感反馈

#if canImport(UIKit)
/// 统一触感反馈：复用预热好的生成器，并对同类反馈做节流，避免连续触发时“嗡嗡”发麻。
@MainActor
enum PRHaptics {
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static var lastFired = -Double.infinity

    private static func allow(_ interval: CFTimeInterval = 0.09) -> Bool {
        let now = CACurrentMediaTime()
        guard now - lastFired >= interval else { return false }
        lastFired = now
        return true
    }

    static func tap(intensity: CGFloat = 1) {
        guard allow() else { return }
        lightGenerator.impactOccurred(intensity: intensity)
        lightGenerator.prepare()
    }

    static func press() {
        guard allow(0.12) else { return }
        mediumGenerator.impactOccurred()
        mediumGenerator.prepare()
    }

    static func selection() {
        guard allow() else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    static func prepare() {
        lightGenerator.prepare()
        mediumGenerator.prepare()
        selectionGenerator.prepare()
    }
}

// MARK: - 帧同步动画器

/// 用屏幕刷新时间推进临界阻尼弹簧。初速度以动画值的单位每秒传入。
@MainActor
final class PRFrameAnimator {
    private var link: CADisplayLink?
    private var advance: ((CFTimeInterval, CFTimeInterval) -> Bool)?
    private var onComplete: (() -> Void)?

    var isRunning: Bool { link != nil }

    func run(
        from: CGFloat,
        to: CGFloat,
        velocity: CGFloat,
        duration: CFTimeInterval = PRMotion.standardDuration,
        onFrame: @escaping (CGFloat) -> Void,
        completion: @escaping () -> Void
    ) {
        stop()
        let safeDuration = max(0.05, duration)
        let frequency = 7 / safeDuration
        let displacement = from - to
        let slope = velocity + frequency * displacement
        var originTime: CFTimeInterval?
        advance = { targetTimestamp, frameDuration in
            let start: CFTimeInterval
            if let existing = originTime {
                start = existing
            } else {
                // 首帧固定从 1 个刷新周期起跑，避免前置快照渲染或手势提交耗时吞掉前几帧。
                start = targetTimestamp - frameDuration
                originTime = start
            }
            let elapsed = max(0, targetTimestamp - start)
            let remaining = (displacement + slope * elapsed) * exp(-frequency * elapsed)
            let reachedTarget = displacement != 0 && remaining * displacement <= 0
            let finished = elapsed >= safeDuration || reachedTarget
            onFrame(finished ? to : to + remaining)
            return finished
        }
        onComplete = completion

        let proxy = Proxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(Proxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
        advance = nil
        onComplete = nil
    }

    private func tick(_ link: CADisplayLink) {
        let rawFrame = link.targetTimestamp - link.timestamp
        let frameDuration = rawFrame > 0 ? min(1.0 / 30.0, max(1.0 / 240.0, rawFrame)) : (1.0 / 60.0)
        guard self.link === link, advance?(link.targetTimestamp, frameDuration) == true else { return }
        let completion = onComplete
        stop()
        completion?()
    }

    @MainActor
    private final class Proxy: NSObject {
        weak var owner: PRFrameAnimator?
        init(owner: PRFrameAnimator) { self.owner = owner }

        @objc func tick(_ link: CADisplayLink) {
            if let owner {
                owner.tick(link)
            } else {
                link.invalidate()
            }
        }
    }
}
#endif

// MARK: - 按压样式

/// 卡片/封面级按压：轻微缩小并加深，松手以弹簧回弹（按下即时、抬起柔和）。
struct PRCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(configuration.isPressed || reduceMotion ? PRMotion.quickFade : PRMotion.snappy,
                       value: configuration.isPressed)
    }
}

// MARK: - 视图辅助

/// 明细优先左右对齐。长名称或大字号放不下时，让数值独占下一行。
struct PRValueRow<Label: View, Value: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var label: Label
    @ViewBuilder var value: Value

    var body: some View {
        if #available(iOS 16, *) {
            ViewThatFits(in: .horizontal) {
                horizontal
                stacked
            }
        } else if typeSize.isAccessibilitySize {
            stacked
        } else {
            horizontal
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: PRSpacing.xxs) {
            label
            value.monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var horizontal: some View {
        HStack(spacing: 0) {
            label
            Spacer(minLength: PRSpacing.sm)
            value.monospacedDigit().multilineTextAlignment(.trailing)
        }
    }
}

/// 抽屉只平移固定宽度的面板，拖动过程中正文保持原宽。
struct PRSideDrawer<Content: View>: View {
    @Binding var isPresented: Bool
    let width: CGFloat
    var edge: HorizontalEdge = .leading
    let hasSwipeActions: Bool
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: PRMotion.standard))
    private var drag: CGFloat?
    @Namespace private var drawerSpace
    @Environment(\.layoutDirection) private var layoutDirection

    private var direction: CGFloat {
        (edge == .leading) == (layoutDirection == .leftToRight) ? 1 : -1
    }

    var body: some View {
        ZStack(alignment: edge == .leading ? .leading : .trailing) {
            if isPresented {
                let offset = max(-width, min(0, drag ?? 0))
                Color.black.opacity(0.26 * (1 + Double(offset / max(1, width))))
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .onTapGesture { isPresented = false }
                    .transition(.opacity)
                content()
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .offset(x: reduceMotion ? 0 : direction * offset)
                    .accessibilityAddTraits(.isModal)
                    .simultaneousGesture(dismissDrag)
                    .transition(PRMotion.chromeTransition(edge == .leading ? .leading : .trailing, reduceMotion: reduceMotion))
            }
        }
        .coordinateSpace(name: drawerSpace)
        .allowsHitTesting(isPresented)
        .accessibilityHidden(!isPresented)
        .accessibilityAction(.escape) { isPresented = false }
        .animation(PRMotion.adaptive(PRMotion.gentle, reduceMotion: reduceMotion), value: isPresented)
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .named(drawerSpace))
            .updating($drag) { value, offset, transaction in
                guard offset != nil || canDismiss(value) else { return }
                transaction.animation = nil
                offset = min(0, direction * value.translation.width)
            }
            .onEnded { value in
                let projected = direction * value.predictedEndTranslation.width
                if canDismiss(value), projected < 0,
                   direction * value.translation.width < -width * 0.30 || projected < -width * 0.52 {
                    isPresented = false
                }
            }
    }

    private func canDismiss(_ value: DragGesture.Value) -> Bool {
        // 有侧滑删除的列表仅从标题栏或前缘拖动，保留行操作。
        if hasSwipeActions, value.startLocation.y >= 56, edge == .trailing || value.startLocation.x >= 24 { return false }
        return direction * value.translation.width < -abs(value.translation.height) * 1.4
    }
}

extension View {
    @ViewBuilder
    func prFormBackground() -> some View {
        if #available(iOS 16, *) {
            scrollContentBackground(.hidden).background(ReadingTheme.canvas)
        } else {
            self
        }
    }

    /// 浮层保留轻描边和一层投影。
    func prFloatingSurface(cornerRadius: CGFloat = PRRadius.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(.regularMaterial, in: shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }

    /// 网格封面与纸色背景轻微分离。
    func prCoverDepth() -> some View {
        compositingGroup()
            .shadow(color: .black.opacity(0.10), radius: 4, y: 2)
    }
}
