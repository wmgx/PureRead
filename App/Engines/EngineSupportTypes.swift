import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 纯阅语义化界面色彩系统（极简墨黑纸白风格，支持浅色 / 深色 / OLED 纯黑自适应）。
enum ReadingTheme {
    static let oledPureBlackKey = "pureread.oledPureBlack"

    static var usesOLEDPureBlackChrome: Bool {
        UserDefaults.standard.bool(forKey: oledPureBlackKey)
    }

    #if canImport(UIKit)
    static let accent = adaptive(0x171717, dark: 0xDADAE0, oledDark: 0xE8E8EE)
    static let accentFill = adaptive(0x171717, dark: 0x414148, oledDark: 0x38383E)
    static let emphasisSurface = adaptive(0x171717, dark: 0x29292E, oledDark: 0x1A1A1E)
    static let selectionBorder = adaptive(0x171717, dark: 0x777780, oledDark: 0x8E8E98)
    static let accentSoft = adaptive(0xEEEEEF, dark: 0x29292C, oledDark: 0x1A1A1E)
    static let toggleTint = Color(uiColor: .systemGreen)
    static let coral = Color(red: 0.76, green: 0.48, blue: 0.27)
    static let paper = adaptiveColor(
        light: UIColor(red: 0.965, green: 0.945, blue: 0.895, alpha: 1),
        dark: UIColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1),
        oledDark: UIColor.black
    )
    static let canvas = adaptive(0xFFFFFF, dark: 0x111113, oledDark: 0x000000)
    static let profileCanvas = adaptive(0xF9F9FB, dark: 0x111113, oledDark: 0x000000)
    static let flatCard = adaptive(0xF4F4F6, dark: 0x1C1C1F, oledDark: 0x141416)
    static let groupedCanvas = adaptive(0xF2F2F4, dark: 0x1C1C1F, oledDark: 0x111111)
    static let surface = adaptive(0xFFFFFF, dark: 0x232326, oledDark: 0x121214)
    static let elevatedSurface = adaptive(0xFFFFFF, dark: 0x26262A, oledDark: 0x161618)
    static let separator = adaptive(0xE6E6E8, dark: 0x363639, oledDark: 0x2C2C30)
    static let ink = Color.primary
    static let secondaryInk = Color.secondary
    static let tertiaryInk = Color(uiColor: .tertiaryLabel)
    static let companionPaper = adaptive(0xFAF7F0, dark: 0x171719, oledDark: 0x000000)
    static let companionBlue = adaptive(0x3B5B8C, dark: 0xA8BFE7)
    static let companionBlueFill = adaptive(0x3B5B8C, dark: 0x4A6FA5)
    static let companionBlueSoft = adaptive(0xDFE7F2, dark: 0x26344A)
    static let companionChip = adaptive(0xF0EADD, dark: 0x29282B)
    static let companionBorder = adaptive(0xECE4D4, dark: 0x373439)
    static let companionMuted = adaptive(0x786E5F, dark: 0xAEA69A)
    static let companionWarning = adaptive(0xF4EAD6, dark: 0x392F20)
    /// 低饱和纸墨语义状态色（深色/OLED/羊皮纸均柔和不刺眼）
    static let statusHealthy = adaptive(0x2D7A4F, dark: 0x67B884, oledDark: 0x72C48F)
    static let statusWarning = adaptive(0xB3681D, dark: 0xDCA05A, oledDark: 0xE5AA64)
    static let statusDanger = adaptive(0xB53D3D, dark: 0xDF7171, oledDark: 0xE87C7C)
    static let statusMutedInfo = adaptive(0x5A5594, dark: 0x9C96D6, oledDark: 0xA8A2E2)
    #else
    static let accent = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let accentFill = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let emphasisSurface = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let selectionBorder = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let accentSoft = Color.gray.opacity(0.14)
    static let toggleTint = Color.green
    static let coral = Color(red: 0.76, green: 0.48, blue: 0.27)
    static let paper = Color(red: 0.965, green: 0.945, blue: 0.895)
    static let canvas = Color.white
    static let profileCanvas = Color(white: 0.97)
    static let flatCard = Color(white: 0.96)
    static let groupedCanvas = Color.gray.opacity(0.08)
    static let surface = Color.white
    static let elevatedSurface = Color.white
    static let separator = Color.gray.opacity(0.25)
    static let ink = Color.primary
    static let secondaryInk = Color.secondary
    static let tertiaryInk = Color.secondary.opacity(0.7)
    static let statusHealthy = Color(red: 0.18, green: 0.48, blue: 0.31)
    static let statusWarning = Color(red: 0.70, green: 0.41, blue: 0.11)
    static let statusDanger = Color(red: 0.71, green: 0.24, blue: 0.24)
    static let statusMutedInfo = Color(red: 0.35, green: 0.33, blue: 0.58)
    #endif
    static let onAccent = Color.white

    #if canImport(UIKit)
    private static func adaptive(_ light: UInt32, dark: UInt32, oledDark: UInt32? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            let hex: UInt32
            if traits.userInterfaceStyle == .dark {
                hex = (oledDark != nil && usesOLEDPureBlackChrome) ? oledDark! : dark
            } else {
                hex = light
            }
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        })
    }

    private static func adaptiveColor(light: UIColor, dark: UIColor, oledDark: UIColor? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return (oledDark != nil && usesOLEDPureBlackChrome) ? oledDark! : dark
            }
            return light
        })
    }
    #endif
}

/// 适合书封、工具栏和整行导航的即时按压反馈。
struct PureReadPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var scale: CGFloat = 1
    var preparesHaptics = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(configuration.isPressed || reduceMotion ? nil : PRMotion.snappy,
                       value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed && preparesHaptics { PRHaptics.prepare() }
            }
    }
}

extension View {
    func readingChromeSurface(separator edge: Alignment) -> some View {
        background(.regularMaterial)
            .overlay(alignment: edge) {
                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(height: 0.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// 统一顶部页头。
struct PureReadPageHeader<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: PRSpacing.md) {
            Text(title)
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            HStack(spacing: PRSpacing.xs) {
                actions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PRSpacing.page)
        .padding(.top, PRSpacing.md)
        .padding(.bottom, PRSpacing.lg)
    }
}

/// 圆形单色顶部工具按钮（44×44pt 标准触控热区）。
struct PureReadToolbarIcon: View {
    let systemName: String
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 19

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: min(iconSize, 24), weight: .regular))
            .foregroundStyle(ReadingTheme.accent)
            .frame(width: 44, height: 44)
            .background(ReadingTheme.groupedCanvas, in: Circle())
            .accessibilityHidden(true)
    }
}

/// 设置和发现页面的分组。
struct PureReadSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: PRSpacing.sm) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                content()
            }
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous)
                    .strokeBorder(ReadingTheme.separator, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// 设置和发现共用的图标列。分隔线与文字共用起点。
struct PureReadSettingsRow: View {
    let title: String
    let icon: String
    var subtitle: String? = nil
    var value: String? = nil
    var showsChevron: Bool = true
    var showsSeparator: Bool = true
    var toggle: Binding<Bool>? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    private let iconWidth: CGFloat = 24

    var body: some View {
        HStack(spacing: PRSpacing.sm) {
            Image(systemName: icon)
                .font(.body)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .frame(width: iconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(ReadingTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(toggle != nil)
                if typeSize.isAccessibilitySize, let value, !value.isEmpty {
                    Text(value)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize, let value, !value.isEmpty {
                Text(value)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let toggle {
                Toggle(title, isOn: toggle)
                    .labelsHidden()
            } else if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.tertiaryInk)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PRSpacing.md)
        .padding(.vertical, PRSpacing.sm)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(height: 0.5)
                    .padding(.leading, PRSpacing.md + iconWidth + PRSpacing.sm)
                    .padding(.trailing, PRSpacing.md)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PureReadRootEdgeBackKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    var pureReadRootEdgeBack: (@MainActor () -> Void)? {
        get { self[PureReadRootEdgeBackKey.self] }
        set { self[PureReadRootEdgeBackKey.self] = newValue }
    }
}

/// 兼容 iOS 15+ 的导航栈容器，并内置边缘右滑返回保护（即使根页隐藏导航栏也保持系统侧滑返回生效）。
struct ReadingNavigationStack<Content: View>: View {
    @Environment(\.pureReadRootEdgeBack) private var envRootEdgeBack
    private let onRootEdgeBack: (@MainActor () -> Void)?
    private let content: () -> Content

    init(
        onRootEdgeBack: (@MainActor () -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.onRootEdgeBack = onRootEdgeBack
        self.content = content
    }

    private var resolvedRootEdgeBack: (@MainActor () -> Void)? {
        onRootEdgeBack ?? envRootEdgeBack
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack {
                content()
                    .background(PureReadInteractivePopEnabler(onRootEdgeBack: resolvedRootEdgeBack))
            }
        } else {
            NavigationView {
                content()
                    .background(PureReadInteractivePopEnabler(onRootEdgeBack: resolvedRootEdgeBack))
            }
            .navigationViewStyle(.stack)
        }
    }
}

#if canImport(UIKit)
/// 全局侧边阻尼返回偏好键（默认开启，支持仅左侧 / 左右双侧）。
enum PureReadEdgeBackSettings {
    static let enabledKey = "pureread.edgeBackEnabled"
    static let bothSidesKey = "pureread.edgeBackBothSides"
    /// 左右侧边返回共享热区宽度（与阅读器边距、目录抽屉前缘、下拉书签避让区保持一致，避免死区与误触）。
    static let edgeZoneWidth: CGFloat = 24
    /// 当阅读器内有菜单/抽屉/设置/选区浮层展开时临时抑制导航栈全局边缘返回，避免拖动滑块误退回书架。
    @MainActor static var suppressGlobalEdgeBack: Bool = false

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var allowBothSides: Bool {
        UserDefaults.standard.object(forKey: bothSidesKey) as? Bool ?? true
    }
}

enum PureReadEdgeBackSide: Equatable, Sendable {
    case left
    case right
}

/// 侧边返回统一几何与方向门控（使用 `shouldReceive` 捕获的真实落指坐标，规避 UIKit 在 `shouldBegin` 瞬间 `translation` 为 0 或低速 `velocity` 接近 0 导致的误拒）。
enum PureReadEdgeBackGate {
    static func detectEdgeSide(
        startX: CGFloat,
        containerWidth: CGFloat,
        edgeZoneWidth: CGFloat = PureReadEdgeBackSettings.edgeZoneWidth,
        allowLeftEdge: Bool,
        allowRightEdge: Bool
    ) -> PureReadEdgeBackSide? {
        guard containerWidth > 0, edgeZoneWidth > 0 else { return nil }
        if allowLeftEdge && startX <= edgeZoneWidth {
            return .left
        }
        if allowRightEdge && startX >= containerWidth - edgeZoneWidth {
            return .right
        }
        return nil
    }

    static func shouldBeginEdgeSwipe(
        side: PureReadEdgeBackSide,
        start: CGPoint,
        current: CGPoint,
        velocity: CGPoint,
        horizontalDominanceRatio: CGFloat = 1.1
    ) -> Bool {
        let rawDX = current.x - start.x
        let rawDY = current.y - start.y
        let horizontalDominant: Bool
        let horizontalDirection: CGFloat

        if abs(rawDX) + abs(rawDY) >= 4 {
            horizontalDominant = abs(rawDX) > abs(rawDY) * horizontalDominanceRatio
            horizontalDirection = rawDX
        } else if abs(velocity.x) + abs(velocity.y) >= 15 {
            horizontalDominant = abs(velocity.x) > abs(velocity.y) * horizontalDominanceRatio
            horizontalDirection = velocity.x
        } else {
            return false
        }
        guard horizontalDominant else { return false }

        switch side {
        case .left:
            return horizontalDirection > 0
        case .right:
            return horizontalDirection < 0
        }
    }

    static func pullDistance(
        side: PureReadEdgeBackSide,
        startX: CGFloat?,
        currentX: CGFloat,
        translationX: CGFloat
    ) -> CGFloat {
        let deltaX = startX.map { currentX - $0 } ?? translationX
        switch side {
        case .left:
            return max(0, deltaX)
        case .right:
            return max(0, -deltaX)
        }
    }

    static func shouldCommitBack(
        side: PureReadEdgeBackSide,
        pullDistance: CGFloat,
        velocityX: CGFloat,
        distanceThreshold: CGFloat,
        flickVelocityThreshold: CGFloat,
        flickMinPull: CGFloat
    ) -> Bool {
        if pullDistance >= distanceThreshold {
            return true
        }
        let inwardVelocity = side == .right ? -velocityX : velocityX
        return inwardVelocity > flickVelocityThreshold && pullDistance > flickMinPull
    }

    @MainActor
    static func isTouchingSlider(_ touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UISlider { return true }
            view = current.superview
        }
        return false
    }
}

/// 仿安卓全局侧边阻尼返回弧形水滴视图（非线性橡皮筋阻尼 + 过阈值高亮与触觉轻震）。
@MainActor
final class PureReadEdgeBackBubbleView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let arrowView = UIImageView()
    private var isRightEdge: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(shapeLayer)

        arrowView.contentMode = .scaleAspectFit
        arrowView.tintColor = .white
        addSubview(arrowView)
        alpha = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(
        anchorY: CGFloat,
        rawPull: CGFloat,
        armed: Bool,
        isRightEdge: Bool,
        containerSize: CGSize
    ) {
        self.isRightEdge = isRightEdge
        let clampedY = min(max(96, anchorY), max(96, containerSize.height - 96))
        // 非线性橡皮筋阻尼：初始顺滑拉出，越往内阻力越大
        let maxDepth: CGFloat = 40
        let dampedDepth = maxDepth * (1 - exp(-max(0, rawPull) / 56))
        let bubbleHeight: CGFloat = 152 + dampedDepth * 0.65

        let xOrigin: CGFloat = isRightEdge ? (containerSize.width - dampedDepth - 4) : 0
        frame = CGRect(x: xOrigin, y: clampedY - bubbleHeight / 2, width: dampedDepth + 4, height: bubbleHeight)
        alpha = min(1, max(0, rawPull / 18))

        let w = bounds.width
        let h = bounds.height
        let midY = h / 2
        let path = UIBezierPath()
        if !isRightEdge {
            let depth = dampedDepth
            path.move(to: CGPoint(x: 0, y: 0))
            path.addCurve(
                to: CGPoint(x: depth, y: midY),
                controlPoint1: CGPoint(x: 0, y: h * 0.28),
                controlPoint2: CGPoint(x: depth, y: h * 0.34)
            )
            path.addCurve(
                to: CGPoint(x: 0, y: h),
                controlPoint1: CGPoint(x: depth, y: h * 0.66),
                controlPoint2: CGPoint(x: 0, y: h * 0.72)
            )
            path.close()
        } else {
            let rightX = w
            let tipX = w - dampedDepth
            path.move(to: CGPoint(x: rightX, y: 0))
            path.addCurve(
                to: CGPoint(x: tipX, y: midY),
                controlPoint1: CGPoint(x: rightX, y: h * 0.28),
                controlPoint2: CGPoint(x: tipX, y: h * 0.34)
            )
            path.addCurve(
                to: CGPoint(x: rightX, y: h),
                controlPoint1: CGPoint(x: tipX, y: h * 0.66),
                controlPoint2: CGPoint(x: rightX, y: h * 0.72)
            )
            path.close()
        }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let fill: UIColor = armed
            ? (isDark ? UIColor(white: 0.90, alpha: 0.94) : UIColor(white: 0.12, alpha: 0.90))
            : (isDark ? UIColor(white: 0.26, alpha: 0.84) : UIColor(white: 0.14, alpha: 0.64))
        shapeLayer.path = path.cgPath
        shapeLayer.fillColor = fill.cgColor

        let cfg = UIImage.SymbolConfiguration(pointSize: armed ? 14 : 12.5, weight: .bold)
        arrowView.image = UIImage(systemName: "chevron.left", withConfiguration: cfg)
        arrowView.tintColor = armed && isDark ? UIColor(white: 0.08, alpha: 1) : .white
        let arrowSize: CGFloat = 18
        let arrowCenterX = isRightEdge ? (w - dampedDepth * 0.56) : (dampedDepth * 0.56)
        arrowView.frame = CGRect(
            x: arrowCenterX - arrowSize / 2,
            y: midY - arrowSize / 2,
            width: arrowSize,
            height: arrowSize
        )
        arrowView.alpha = min(1, max(0, (dampedDepth - 8) / 14))
        let scale: CGFloat = armed ? 1.08 : 0.92
        arrowView.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    func hideAnimated() {
        UIView.animate(withDuration: PRMotion.standardDuration, delay: 0,
                       usingSpringWithDamping: PRMotion.standardDamping, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState]) {
            self.alpha = 0
            self.arrowView.alpha = 0
        }
    }
}

private struct PureReadInteractivePopEnabler: UIViewControllerRepresentable {
    var onRootEdgeBack: (@MainActor () -> Void)? = nil

    final class HostViewController: UIViewController {
        var onAttach: ((UINavigationController) -> Void)?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            tryAttach(scheduleAsyncFollowUp: false)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            tryAttach(scheduleAsyncFollowUp: false)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            tryAttach(scheduleAsyncFollowUp: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            tryAttach(scheduleAsyncFollowUp: true)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            tryAttach(scheduleAsyncFollowUp: true)
        }

        private func tryAttach(scheduleAsyncFollowUp: Bool) {
            if let nav = findNavigationController() {
                onAttach?(nav)
                if scheduleAsyncFollowUp {
                    DispatchQueue.main.async { [weak self, weak nav] in
                        guard let self, let nav else { return }
                        self.onAttach?(nav)
                    }
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let nav = self.findNavigationController() else { return }
                    self.onAttach?(nav)
                }
            }
        }

        func findNavigationController() -> UINavigationController? {
            if let nav = navigationController { return nav }
            var current = parent
            while let p = current {
                if let nav = p as? UINavigationController { return nav }
                if let nav = p.navigationController { return nav }
                current = p.parent
            }
            return nil
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navController: UINavigationController?
        weak var edgePanGesture: UIPanGestureRecognizer?
        weak var bubbleView: PureReadEdgeBackBubbleView?
        var onRootEdgeBack: (@MainActor () -> Void)?
        private var touchStartLocation: CGPoint?
        private var pendingEdgeSide: PureReadEdgeBackSide?
        private var activeEdgeSide: PureReadEdgeBackSide = .left
        private var wasArmed = false
        private let triggerThreshold: CGFloat = 58

        @MainActor
        func attach(to nav: UINavigationController) {
            guard let hostView = nav.view else { return }
            navController = nav
            ensureInteractivePopAttached(on: nav)

            if bubbleView == nil || bubbleView?.superview !== hostView {
                bubbleView?.removeFromSuperview()
                let bubble = PureReadEdgeBackBubbleView()
                hostView.addSubview(bubble)
                bubbleView = bubble
            }
            if edgePanGesture == nil || edgePanGesture?.view !== hostView {
                if let old = edgePanGesture { old.view?.removeGestureRecognizer(old) }
                let pan = UIPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
                pan.maximumNumberOfTouches = 1
                pan.cancelsTouchesInView = true
                pan.delaysTouchesBegan = false
                pan.delaysTouchesEnded = false
                pan.delegate = self
                hostView.addGestureRecognizer(pan)
                edgePanGesture = pan
            }
        }

        @MainActor
        func detach() {
            resetPendingTouch()
            if let pan = edgePanGesture {
                pan.view?.removeGestureRecognizer(pan)
                edgePanGesture = nil
            }
            bubbleView?.removeFromSuperview()
            bubbleView = nil
        }

        @MainActor
        private func ensureInteractivePopAttached(on nav: UINavigationController) {
            guard let pop = nav.interactivePopGestureRecognizer else { return }
            if !pop.isEnabled {
                pop.isEnabled = true
            }
            if pop.delegate !== self {
                pop.delegate = self
            }
        }

        @MainActor
        private func resetPendingTouch() {
            touchStartLocation = nil
            pendingEdgeSide = nil
        }

        @MainActor
        private func isSuppressed(for nav: UINavigationController) -> Bool {
            if nav.presentedViewController != nil { return true }
            if nav.presentingViewController == nil && PureReadEdgeBackSettings.suppressGlobalEdgeBack {
                return true
            }
            return false
        }

        @MainActor
        private func canGoBack(in nav: UINavigationController) -> Bool {
            nav.viewControllers.count > 1 || nav.presentingViewController != nil || onRootEdgeBack != nil
        }

        @MainActor
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let nav = navController, let hostView = nav.view else { return false }
            ensureInteractivePopAttached(on: nav)
            let suppressed = isSuppressed(for: nav)

            if gestureRecognizer === nav.interactivePopGestureRecognizer {
                guard nav.viewControllers.count > 1,
                      nav.transitionCoordinator == nil,
                      !suppressed,
                      !PureReadEdgeBackGate.isTouchingSlider(touch) else {
                    return false
                }
                let loc = touch.location(in: hostView)
                let leadingTolerance: CGFloat = 44
                let nearLeadingEdge = hostView.effectiveUserInterfaceLayoutDirection == .rightToLeft
                    ? loc.x >= hostView.bounds.width - leadingTolerance
                    : loc.x <= leadingTolerance
                return nearLeadingEdge
            }

            if gestureRecognizer === edgePanGesture {
                resetPendingTouch()
                guard PureReadEdgeBackSettings.isEnabled,
                      !suppressed,
                      canGoBack(in: nav),
                      nav.transitionCoordinator == nil,
                      !PureReadEdgeBackGate.isTouchingSlider(touch) else {
                    return false
                }
                let loc = touch.location(in: hostView)
                guard let side = PureReadEdgeBackGate.detectEdgeSide(
                    startX: loc.x,
                    containerWidth: hostView.bounds.width,
                    allowLeftEdge: true,
                    allowRightEdge: PureReadEdgeBackSettings.allowBothSides
                ) else {
                    return false
                }
                touchStartLocation = loc
                pendingEdgeSide = side
                return true
            }

            return true
        }

        @MainActor
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navController, let hostView = nav.view, canGoBack(in: nav) else { return false }
            let dampedEnabled = PureReadEdgeBackSettings.isEnabled
            let suppressed = isSuppressed(for: nav)
            if gestureRecognizer === nav.interactivePopGestureRecognizer {
                return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil && !suppressed
            }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === edgePanGesture {
                guard dampedEnabled && !suppressed && nav.transitionCoordinator == nil else {
                    resetPendingTouch()
                    return false
                }
                let liveLoc = pan.location(in: hostView)
                let translation = pan.translation(in: hostView)
                let start = touchStartLocation ?? CGPoint(x: liveLoc.x - translation.x, y: liveLoc.y - translation.y)
                let side = pendingEdgeSide ?? PureReadEdgeBackGate.detectEdgeSide(
                    startX: start.x,
                    containerWidth: hostView.bounds.width,
                    allowLeftEdge: true,
                    allowRightEdge: PureReadEdgeBackSettings.allowBothSides
                )
                guard let side else {
                    resetPendingTouch()
                    return false
                }
                let vel = pan.velocity(in: hostView)
                guard PureReadEdgeBackGate.shouldBeginEdgeSwipe(
                    side: side,
                    start: start,
                    current: liveLoc,
                    velocity: vel
                ) else {
                    resetPendingTouch()
                    return false
                }
                activeEdgeSide = side
                return true
            }
            return true
        }

        @MainActor
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let nav = navController,
                  gestureRecognizer === edgePanGesture,
                  otherGestureRecognizer === nav.interactivePopGestureRecognizer else {
                return false
            }
            // 二级及以上页面左边缘优先交由系统 interactivePopGestureRecognizer，仅在其未触发时由阻尼手势无缝兜底。
            return nav.viewControllers.count > 1 && pendingEdgeSide == .left
        }

        @MainActor
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let nav = navController,
                  !isSuppressed(for: nav),
                  canGoBack(in: nav) else {
                return false
            }
            if gestureRecognizer === nav.interactivePopGestureRecognizer {
                return nav.viewControllers.count > 1
                    && nav.transitionCoordinator == nil
                    && otherGestureRecognizer !== gestureRecognizer
                    && otherGestureRecognizer !== edgePanGesture
                    && otherGestureRecognizer is UIPanGestureRecognizer
            }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  pan === edgePanGesture,
                  PureReadEdgeBackSettings.isEnabled,
                  pendingEdgeSide != nil,
                  pan.numberOfTouches > 0,
                  otherGestureRecognizer is UIPanGestureRecognizer,
                  otherGestureRecognizer !== pan,
                  otherGestureRecognizer !== nav.interactivePopGestureRecognizer else {
                return false
            }
            return true
        }

        @MainActor @objc func handleEdgePan(_ gesture: UIPanGestureRecognizer) {
            guard let nav = navController, let hostView = nav.view, canGoBack(in: nav) else {
                bubbleView?.hideAnimated()
                resetPendingTouch()
                return
            }
            let side = activeEdgeSide
            let isRight = side == .right
            let location = gesture.location(in: hostView)
            let translation = gesture.translation(in: hostView)
            let rawPull = PureReadEdgeBackGate.pullDistance(
                side: side,
                startX: touchStartLocation?.x,
                currentX: location.x,
                translationX: translation.x
            )
            let armed = rawPull >= triggerThreshold

            switch gesture.state {
            case .began:
                wasArmed = false
                PRHaptics.prepare()
                if let bubble = bubbleView {
                    hostView.bringSubviewToFront(bubble)
                    bubble.update(anchorY: location.y, rawPull: rawPull, armed: armed, isRightEdge: isRight, containerSize: hostView.bounds.size)
                }
            case .changed:
                if armed != wasArmed {
                    wasArmed = armed
                    if armed { PRHaptics.tap(intensity: 0.65) }
                }
                if let bubble = bubbleView {
                    hostView.bringSubviewToFront(bubble)
                    bubble.update(anchorY: location.y, rawPull: rawPull, armed: armed, isRightEdge: isRight, containerSize: hostView.bounds.size)
                }
            case .ended:
                let velocity = gesture.velocity(in: hostView).x
                let shouldBack = PureReadEdgeBackGate.shouldCommitBack(
                    side: side,
                    pullDistance: rawPull,
                    velocityX: velocity,
                    distanceThreshold: triggerThreshold,
                    flickVelocityThreshold: 480,
                    flickMinPull: 24
                )
                bubbleView?.hideAnimated()
                wasArmed = false
                resetPendingTouch()
                if shouldBack {
                    if nav.viewControllers.count > 1 {
                        nav.popViewController(animated: true)
                    } else if nav.presentingViewController != nil {
                        nav.dismiss(animated: true)
                    } else {
                        onRootEdgeBack?()
                    }
                }
            case .cancelled, .failed:
                bubbleView?.hideAnimated()
                wasArmed = false
                resetPendingTouch()
            default:
                break
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.onRootEdgeBack = onRootEdgeBack
        return coordinator
    }

    func makeUIViewController(context: Context) -> HostViewController {
        context.coordinator.onRootEdgeBack = onRootEdgeBack
        let vc = HostViewController()
        vc.onAttach = { [coord = context.coordinator] nav in
            coord.attach(to: nav)
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: HostViewController, context: Context) {
        context.coordinator.onRootEdgeBack = onRootEdgeBack
        uiViewController.onAttach = { [coord = context.coordinator] nav in
            coord.attach(to: nav)
        }
        if let nav = uiViewController.findNavigationController() {
            context.coordinator.attach(to: nav)
        }
    }

    static func dismantleUIViewController(_ uiViewController: HostViewController, coordinator: Coordinator) {
        coordinator.detach()
    }
}

/// 用于模态/阅读器等独立全屏页面的侧边阻尼返回宿主（透传点击不遮挡边缘按钮，平滑回调触发退出动画，绝不吞噬正文翻页）。
struct PureReadDampedEdgeBackOverlay: UIViewRepresentable {
    var enabled: Bool = true
    var allowRightEdge: Bool = true
    var onProgress: ((CGFloat) -> Void)? = nil
    var onTriggerBack: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled: Bool = true
        var allowRightEdge: Bool = true
        var onProgress: ((CGFloat) -> Void)?
        var onTriggerBack: () -> Void
        weak var overlayView: OverlayHostView?
        weak var bubbleView: PureReadEdgeBackBubbleView?
        weak var gestureHostView: UIView?
        weak var owningViewController: UIViewController?
        weak var edgePanGesture: UIPanGestureRecognizer?
        private var touchStartLocation: CGPoint?
        private var pendingEdgeSide: PureReadEdgeBackSide?
        private var activeEdgeSide: PureReadEdgeBackSide = .left
        private var wasArmed = false
        private let triggerThreshold: CGFloat = 62

        init(onTriggerBack: @escaping () -> Void) {
            self.onTriggerBack = onTriggerBack
        }

        @MainActor
        func attach(to hostView: UIView?, owningVC: UIViewController?) {
            owningViewController = owningVC
            guard let hostView else {
                detach()
                return
            }
            if gestureHostView === hostView, let pan = edgePanGesture, pan.view === hostView {
                pan.isEnabled = enabled && PureReadEdgeBackSettings.isEnabled
                return
            }
            detach()
            gestureHostView = hostView
            owningViewController = owningVC
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = true
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.isEnabled = enabled && PureReadEdgeBackSettings.isEnabled
            pan.delegate = self
            hostView.addGestureRecognizer(pan)
            edgePanGesture = pan
        }

        @MainActor
        func detach() {
            resetPendingTouch()
            if let pan = edgePanGesture {
                pan.view?.removeGestureRecognizer(pan)
                edgePanGesture = nil
            }
            gestureHostView = nil
            owningViewController = nil
            bubbleView?.hideAnimated()
        }

        @MainActor
        private func resetPendingTouch() {
            touchStartLocation = nil
            pendingEdgeSide = nil
        }

        @MainActor
        private var hasPresentedModal: Bool {
            owningViewController?.presentedViewController != nil
                || owningViewController?.navigationController?.presentedViewController != nil
        }

        @MainActor
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === edgePanGesture else { return true }
            resetPendingTouch()
            guard enabled && PureReadEdgeBackSettings.isEnabled,
                  !hasPresentedModal,
                  let host = gestureHostView,
                  !PureReadEdgeBackGate.isTouchingSlider(touch) else {
                return false
            }
            let loc = touch.location(in: host)
            guard let side = PureReadEdgeBackGate.detectEdgeSide(
                startX: loc.x,
                containerWidth: host.bounds.width,
                allowLeftEdge: true,
                allowRightEdge: allowRightEdge && PureReadEdgeBackSettings.allowBothSides
            ) else {
                return false
            }
            touchStartLocation = loc
            pendingEdgeSide = side
            return true
        }

        @MainActor
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enabled && PureReadEdgeBackSettings.isEnabled,
                  !hasPresentedModal,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  pan === edgePanGesture,
                  let host = pan.view else {
                resetPendingTouch()
                return false
            }
            let liveLoc = pan.location(in: host)
            let translation = pan.translation(in: host)
            let start = touchStartLocation ?? CGPoint(x: liveLoc.x - translation.x, y: liveLoc.y - translation.y)
            let side = pendingEdgeSide ?? PureReadEdgeBackGate.detectEdgeSide(
                startX: start.x,
                containerWidth: host.bounds.width,
                allowLeftEdge: true,
                allowRightEdge: allowRightEdge && PureReadEdgeBackSettings.allowBothSides
            )
            guard let side else {
                resetPendingTouch()
                return false
            }
            let vel = pan.velocity(in: host)
            guard PureReadEdgeBackGate.shouldBeginEdgeSwipe(
                side: side,
                start: start,
                current: liveLoc,
                velocity: vel
            ) else {
                resetPendingTouch()
                return false
            }
            activeEdgeSide = side
            return true
        }

        @MainActor
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard enabled && PureReadEdgeBackSettings.isEnabled,
                  !hasPresentedModal,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  pan === edgePanGesture,
                  pendingEdgeSide != nil,
                  pan.numberOfTouches > 0,
                  otherGestureRecognizer is UIPanGestureRecognizer,
                  otherGestureRecognizer !== pan else {
                return false
            }
            return true
        }

        @MainActor @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let host = gesture.view else {
                bubbleView?.hideAnimated()
                resetPendingTouch()
                return
            }
            let side = activeEdgeSide
            let isRight = side == .right
            let loc = gesture.location(in: host)
            let translation = gesture.translation(in: host)
            let rawPull = PureReadEdgeBackGate.pullDistance(
                side: side,
                startX: touchStartLocation?.x,
                currentX: loc.x,
                translationX: translation.x
            )
            let armed = rawPull >= triggerThreshold
            let bubbleContainer = overlayView ?? host
            let bubbleLoc = overlayView.map { $0.convert(loc, from: host) } ?? loc

            switch gesture.state {
            case .began:
                wasArmed = false
                PRHaptics.prepare()
                if let bubble = bubbleView {
                    bubbleContainer.bringSubviewToFront(bubble)
                    bubble.update(anchorY: bubbleLoc.y, rawPull: rawPull, armed: armed, isRightEdge: isRight, containerSize: bubbleContainer.bounds.size)
                }
            case .changed:
                if armed != wasArmed {
                    wasArmed = armed
                    PRHaptics.tap(intensity: armed ? 0.85 : 0.45)
                }
                if let bubble = bubbleView {
                    bubbleContainer.bringSubviewToFront(bubble)
                    bubble.update(anchorY: bubbleLoc.y, rawPull: rawPull, armed: armed, isRightEdge: isRight, containerSize: bubbleContainer.bounds.size)
                }
                onProgress?(max(0, min(1, rawPull / 140)))
            case .ended:
                let velocity = gesture.velocity(in: host).x
                let shouldBack = PureReadEdgeBackGate.shouldCommitBack(
                    side: side,
                    pullDistance: rawPull,
                    velocityX: velocity,
                    distanceThreshold: triggerThreshold,
                    flickVelocityThreshold: 520,
                    flickMinPull: 26
                )
                bubbleView?.hideAnimated()
                wasArmed = false
                resetPendingTouch()
                onProgress?(0)
                if shouldBack {
                    onTriggerBack()
                }
            case .cancelled, .failed:
                bubbleView?.hideAnimated()
                wasArmed = false
                resetPendingTouch()
                onProgress?(0)
            default:
                break
            }
        }
    }

    final class OverlayHostView: UIView {
        var onHostResolved: ((UIView?, UIViewController?) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                let resolved = resolveHost()
                onHostResolved?(resolved.0, resolved.1)
            } else {
                onHostResolved?(nil, nil)
            }
        }

        func resolveHost() -> (UIView?, UIViewController?) {
            var responder: UIResponder? = next
            while let current = responder {
                if let vc = current as? UIViewController, let host = vc.view {
                    return (host, vc)
                }
                responder = current.next
            }
            return (superview, nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTriggerBack: onTriggerBack) }

    func makeUIView(context: Context) -> OverlayHostView {
        let view = OverlayHostView()
        let bubble = PureReadEdgeBackBubbleView()
        view.addSubview(bubble)
        context.coordinator.overlayView = view
        context.coordinator.bubbleView = bubble
        context.coordinator.enabled = enabled
        context.coordinator.allowRightEdge = allowRightEdge
        context.coordinator.onProgress = onProgress
        context.coordinator.onTriggerBack = onTriggerBack
        view.onHostResolved = { [coord = context.coordinator] host, vc in
            coord.attach(to: host, owningVC: vc)
        }
        return view
    }

    func updateUIView(_ uiView: OverlayHostView, context: Context) {
        context.coordinator.overlayView = uiView
        context.coordinator.enabled = enabled
        context.coordinator.allowRightEdge = allowRightEdge
        context.coordinator.onProgress = onProgress
        context.coordinator.onTriggerBack = onTriggerBack
        uiView.onHostResolved = { [coord = context.coordinator] host, vc in
            coord.attach(to: host, owningVC: vc)
        }
        if uiView.window != nil {
            let resolved = uiView.resolveHost()
            context.coordinator.attach(to: resolved.0, owningVC: resolved.1)
        }
        context.coordinator.edgePanGesture?.isEnabled = enabled && PureReadEdgeBackSettings.isEnabled
    }

    static func dismantleUIView(_ uiView: OverlayHostView, coordinator: Coordinator) {
        uiView.onHostResolved = nil
        coordinator.detach()
    }
}

/// 查找当前窗口中正在进行的 `UINavigationController` 转场协调器。
@MainActor
func pureReadActiveNavigationTransitionCoordinator() -> UIViewControllerTransitionCoordinator? {
    func findActiveCoordinator(in vc: UIViewController?) -> UIViewControllerTransitionCoordinator? {
        guard let vc else { return nil }
        if let nav = vc as? UINavigationController, let tc = nav.transitionCoordinator {
            return tc
        }
        if let presented = vc.presentedViewController,
           let found = findActiveCoordinator(in: presented) {
            return found
        }
        for child in vc.children {
            if let found = findActiveCoordinator(in: child) {
                return found
            }
        }
        return nil
    }
    let windows = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
    let root = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
    return findActiveCoordinator(in: root)
}

/// 若导航推入/弹出转场正在进行，则等待转场完全收尾后再执行（避免底层书架在转场未结束前重绘闪现）。
@MainActor
func pureReadAfterNavigationTransition(_ action: @escaping @MainActor () -> Void) {
    guard let coordinator = pureReadActiveNavigationTransitionCoordinator() else {
        action()
        return
    }
    coordinator.animate(alongsideTransition: nil) { _ in
        Task { @MainActor in
            action()
        }
    }
}

/// 异步等待当前导航转场结束（带兜底超时），用于延迟非首屏必需的主线程预排版。
@MainActor
func pureReadWaitForNavigationTransition(timeoutSeconds: Double = 0.75) async {
    guard let coordinator = pureReadActiveNavigationTransitionCoordinator() else { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        var resumed = false
        let finish: @MainActor () -> Void = {
            guard !resumed else { return }
            resumed = true
            continuation.resume()
        }
        coordinator.animate(alongsideTransition: nil) { _ in
            Task { @MainActor in finish() }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, timeoutSeconds) * 1_000_000_000))
            finish()
        }
    }
}
#else
private struct PureReadInteractivePopEnabler: View {
    var onRootEdgeBack: (@MainActor () -> Void)? = nil
    var body: some View { EmptyView() }
}

@MainActor
func pureReadAfterNavigationTransition(_ action: @escaping @MainActor () -> Void) {
    action()
}

@MainActor
func pureReadWaitForNavigationTransition(timeoutSeconds: Double = 0.75) async {}
#endif

extension View {
    @ViewBuilder
    func readingHideNavBar(when condition: Bool = true) -> some View {
        if condition {
            if #available(iOS 16.0, *) {
                self.toolbar(.hidden, for: .navigationBar)
            } else {
                self.navigationBarHidden(true)
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func readingDismissKeyboardOnScroll() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }

    @ViewBuilder
    func readingSpatialTap(perform action: @escaping (CGPoint) -> Void) -> some View {
        if #available(iOS 16.0, *) {
            self.simultaneousGesture(
                SpatialTapGesture(count: 1, coordinateSpace: .local)
                    .onEnded { event in action(event.location) }
            )
        } else {
            self.simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onEnded { value in
                        if abs(value.translation.width) < 10 && abs(value.translation.height) < 10 {
                            action(value.location)
                        }
                    }
            )
        }
    }

    @ViewBuilder
    func readingScrollableHalfSheet(fraction: CGFloat = 0.6) -> some View {
        if #available(iOS 16.0, *) {
            self
                .presentationDetents([.fraction(fraction), .large])
                .presentationDragIndicator(.visible)
        } else {
            self
        }
    }

    @ViewBuilder
    func readingHideTabBar() -> some View {
        if #available(iOS 16.0, *) {
            self.toolbar(.hidden, for: .tabBar)
        } else {
            self
        }
    }

    /// 兼容 iOS 15+ 的声明式导航栈 Push（用于书籍进入阅读器时保留原生水平推入与阻尼返回动画）。
    @ViewBuilder
    func readingPushDestination<Item: Identifiable, Destination: View>(
        item: Binding<Item?>,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        let isActive = Binding<Bool>(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )
        if #available(iOS 16.0, *) {
            self.navigationDestination(isPresented: isActive) {
                if let value = item.wrappedValue {
                    destination(value)
                }
            }
        } else {
            self.background(
                NavigationLink(isActive: isActive) {
                    if let value = item.wrappedValue {
                        destination(value)
                    }
                } label: {
                    EmptyView()
                }
                .hidden()
            )
        }
    }

    func readingProminentButtonStyle() -> some View {
        self.buttonStyle(.borderedProminent)
            .tint(ReadingTheme.accentFill)
            .foregroundStyle(ReadingTheme.onAccent)
    }

    func readingSecondaryButtonStyle() -> some View {
        self.buttonStyle(.bordered)
            .tint(ReadingTheme.accentFill)
            .foregroundStyle(ReadingTheme.accent)
    }

    @ViewBuilder
    func readingChoiceButtonStyle(isSelected: Bool) -> some View {
        if isSelected {
            self.readingProminentButtonStyle()
        } else {
            self.readingSecondaryButtonStyle()
        }
    }
}

#if canImport(UIKit)
/// 两级封面图片缓存（L1 同步内存 NSCache + L2 持久化磁盘缓存 + 并发请求去重），彻底解决书架重绘/切页时封面闪跳。
@MainActor
final class PureReadCoverImageCache {
    static let shared = PureReadCoverImageCache()

    /// 书架/详情封面最大像素边（420px 覆盖 3x Retina 下 140pt 封面且比原图节省约 10 倍内存与 GPU 带宽）。
    private nonisolated static let coverMaxPixelSize: Int = 420
    private nonisolated static let maxDiskCacheFiles: Int = 320

    private let memory = NSCache<NSString, UIImage>()
    private let diskDirectory: URL
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private var diskWritesSincePrune: Int = 0

    private init() {
        memory.countLimit = 240
        memory.totalCostLimit = 48 * 1024 * 1024
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("PureReadCoverCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.diskDirectory = dir
    }

    private func diskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(hex).appendingPathExtension("img")
    }

    /// 仅同步读取 L1 内存缓存（严禁在 SwiftUI `body` 主线程做 `file://` 同步读盘与整图解码）。
    func memoryImage(for url: URL) -> UIImage? {
        memory.object(forKey: url.absoluteString as NSString)
    }

    /// 异步加载：后台线程 ImageIO 降采样解码（本地 file://、L2 磁盘、网络下载全部在后台完成），并维护磁盘缓存上限。
    func loadImage(for url: URL) async -> UIImage? {
        if let mem = memoryImage(for: url) {
            return mem
        }
        if let existing = inFlight[url] {
            return await existing.value
        }
        let targetDiskURL = diskURL(for: url)
        let maxPx = Self.coverMaxPixelSize
        let diskDir = diskDirectory
        let shouldPrune = diskWritesSincePrune >= 24
        if shouldPrune { diskWritesSincePrune = 0 }

        let task = Task<UIImage?, Never> {
            // 本地 file:// 封面直接后台 ImageIO 降采样解码
            if url.isFileURL {
                return await Task.detached(priority: .userInitiated) {
                    Self.downsampleImage(fromURL: url, maxPixelSize: maxPx)
                }.value
            }
            // L2 磁盘读取（后台线程 ImageIO 降采样）
            let diskImg: UIImage? = await Task.detached(priority: .userInitiated) {
                Self.downsampleImage(fromURL: targetDiskURL, maxPixelSize: maxPx)
            }.value
            if let diskImg {
                return diskImg
            }
            var req = URLRequest(url: url)
            req.cachePolicy = .returnCacheDataElseLoad
            req.timeoutInterval = 15
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return nil
                }
                return await Task.detached(priority: .userInitiated) {
                    guard let img = Self.downsampleImage(fromData: data, maxPixelSize: maxPx) else {
                        return nil
                    }
                    try? data.write(to: targetDiskURL, options: .atomic)
                    if shouldPrune {
                        Self.pruneDiskCacheIfNeeded(in: diskDir, maxFiles: Self.maxDiskCacheFiles)
                    }
                    return img
                }.value
            } catch {
                return nil
            }
        }
        inFlight[url] = task
        let loaded = await task.value
        inFlight.removeValue(forKey: url)
        if let loaded {
            if !url.isFileURL { diskWritesSincePrune += 1 }
            let cost = Int(loaded.size.width * loaded.size.height * loaded.scale * loaded.scale * 4)
            memory.setObject(loaded, forKey: url.absoluteString as NSString, cost: max(1, cost))
        }
        return loaded
    }

    private nonisolated static func downsampleImage(fromURL url: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }
        return makeThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private nonisolated static func downsampleImage(fromData data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOpts as CFDictionary) else {
            return nil
        }
        return makeThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private nonisolated static func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(128, maxPixelSize)
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }

    private nonisolated static func pruneDiskCacheIfNeeded(in directory: URL, maxFiles: Int) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), urls.count > maxFiles else { return }
        let sorted = urls.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        for stale in sorted.prefix(urls.count - maxFiles) {
            try? fm.removeItem(at: stale)
        }
    }
}
#endif

/// 统一书籍封面组件：优先同步读取 L1 内存缓存（零闪烁）+ L2 磁盘持久化，缺失时呈现出版级纵渐变书脊封面。
struct PureReadBookCoverView: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let author: String
    let coverURL: String?
    var cornerRadius: CGFloat = 4
    var showsTitleOverlay: Bool = true

    #if canImport(UIKit)
    @State private var load: (url: URL, image: UIImage?)?
    #endif

    private static let editorialGradients: [(top: Color, bottom: Color)] = [
        (Color(red: 0.25, green: 0.43, blue: 0.43), Color(red: 0.14, green: 0.25, blue: 0.28)),
        (Color(red: 0.27, green: 0.34, blue: 0.44), Color(red: 0.15, green: 0.20, blue: 0.28)),
        (Color(red: 0.45, green: 0.33, blue: 0.26), Color(red: 0.28, green: 0.19, blue: 0.15)),
        (Color(red: 0.32, green: 0.38, blue: 0.31), Color(red: 0.18, green: 0.23, blue: 0.19)),
        (Color(red: 0.42, green: 0.27, blue: 0.30), Color(red: 0.25, green: 0.15, blue: 0.18)),
        (Color(red: 0.28, green: 0.29, blue: 0.32), Color(red: 0.16, green: 0.17, blue: 0.19))
    ]

    private var gradientPair: (top: Color, bottom: Color) {
        // 溢出安全的乘加（长标题用普通 * + 会溢出崩溃）。
        let hash = title.unicodeScalars.reduce(UInt64(0)) { $0 &* 31 &+ UInt64($1.value) }
        return Self.editorialGradients[Int(hash % UInt64(Self.editorialGradients.count))]
    }

    private var resolvedURL: URL? {
        guard let raw = coverURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" || scheme == "file" else {
            return nil
        }
        return url
    }

    var body: some View {
        LinearGradient(
            colors: [gradientPair.top, gradientPair.bottom],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay(alignment: .topLeading) {
            editorialTitleOverlay
        }
        .accessibilityHidden(true)
        .overlay {
            #if canImport(UIKit)
            if let url = resolvedURL, let image = image(for: url) {
                GeometryReader { geo in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                .allowsHitTesting(false)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            #endif
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            ZStack(alignment: .leading) {
                LinearGradient(
                    colors: [.black.opacity(0.14), .white.opacity(0.06), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 4)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08),
                        lineWidth: 0.5
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .allowsHitTesting(false)
        }
        #if canImport(UIKit)
        .task(id: resolvedURL) {
            guard let url = resolvedURL else {
                load = nil
                return
            }
            let cached = PureReadCoverImageCache.shared.memoryImage(for: url)
            load = (url, cached)
            if cached != nil { return }

            guard let fetched = await PureReadCoverImageCache.shared.loadImage(for: url),
                  !Task.isCancelled else { return }
            withAnimation(url.isFileURL ? nil : PRMotion.fade) {
                load = (url, fetched)
            }
        }
        #endif
    }

    #if canImport(UIKit)
    private func image(for url: URL) -> UIImage? {
        if let load, load.url == url { return load.image }
        return PureReadCoverImageCache.shared.memoryImage(for: url)
    }
    #endif

    @ViewBuilder
    private var editorialTitleOverlay: some View {
        if showsTitleOverlay {
            VStack(alignment: .leading, spacing: 4) {
                Text(title.isEmpty ? "无题" : title)
                    .font(.system(size: 12.5, weight: .semibold, design: .serif))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !author.isEmpty {
                    Text(author)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.66))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 10)
        } else {
            Text(String(title.prefix(1)).isEmpty ? "书" : String(title.prefix(1)))
                .font(.system(size: 16, weight: .semibold, design: .serif))
                .foregroundStyle(.white.opacity(0.92))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Metal 3D 翻页控制器通用协议。
@MainActor
protocol ReaderPageCurlRigProtocol: AnyObject {
    func layout(fraction rawFraction: CGFloat, anchorY: CGFloat?)
    func teardown()
}

@MainActor
extension ReaderPageCurlRigProtocol {
    func layout(fraction rawFraction: CGFloat) {
        layout(fraction: rawFraction, anchorY: nil)
    }
}

/// 朗读节奏与段间停顿配置。
enum SpeechPacingSettings {
    static let paragraphPauseKey = "pureread.speechParagraphPause"
    static let defaultParagraphPause: Double = 0.25

    struct Snapshot: Sendable {
        let paragraphPause: Double
    }

    static var current: Snapshot {
        Snapshot(paragraphPause: paragraphPauseSeconds())
    }

    static func paragraphPauseSeconds(from defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: paragraphPauseKey) != nil else {
            return defaultParagraphPause
        }
        return min(max(defaults.double(forKey: paragraphPauseKey), 0.0), 1.2)
    }
}
