import CoreGraphics
import CryptoKit
import Foundation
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

/// 统一顶部页头（大字标题 + 右侧圆形工具按钮）。
struct PureReadPageHeader<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 16) {
            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                actions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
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

/// 卡片式设置分组容器（18pt 圆角白卡，通透悬浮轻阴影，标题与卡片左缘齐平）。
struct PureReadSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                content()
            }
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.028), radius: 18, x: 0, y: 6)
        }
    }
}

/// 卡片式设置标准行（19pt 层次图标 + 54pt 舒展行高 + 左侧 62pt 缩进发丝分割线）。
struct PureReadSettingsRow: View {
    let title: String
    let icon: String
    var subtitle: String? = nil
    var value: String? = nil
    var showsChevron: Bool = true
    var showsSeparator: Bool = true

    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 54

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: icon)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(ReadingTheme.accent)
                .frame(width: 26, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(ReadingTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let value, !value.isEmpty {
                        Text(value)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    if showsChevron {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.55))
                            .accessibilityHidden(true)
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(minHeight: rowHeight)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(height: 0.5)
                    .padding(.leading, 62)
                    .padding(.trailing, 18)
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
    /// 当阅读器内有菜单/抽屉/设置/选区浮层展开时临时抑制导航栈全局边缘返回，避免拖动滑块误退回书架。
    @MainActor static var suppressGlobalEdgeBack: Bool = false

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var allowBothSides: Bool {
        UserDefaults.standard.object(forKey: bothSidesKey) as? Bool ?? true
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
        UIView.animate(withDuration: 0.20, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.2, options: [.beginFromCurrentState]) {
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
            tryAttach()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            tryAttach()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            tryAttach()
        }

        private func tryAttach() {
            if let nav = findNavigationController() {
                onAttach?(nav)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let nav = self.findNavigationController() else { return }
                    self.onAttach?(nav)
                }
            }
        }

        private func findNavigationController() -> UINavigationController? {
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
        private var activeIsRightEdge = false
        private var wasArmed = false
        private let haptic = UIImpactFeedbackGenerator(style: .light)
        private let triggerThreshold: CGFloat = 58
        private let edgeZoneWidth: CGFloat = 18

        @MainActor
        func attach(to nav: UINavigationController) {
            guard let hostView = nav.view else { return }
            navController = nav
            nav.interactivePopGestureRecognizer?.isEnabled = true
            nav.interactivePopGestureRecognizer?.delegate = self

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
                pan.delegate = self
                hostView.addGestureRecognizer(pan)
                edgePanGesture = pan
            }
        }

        private func isSuppressed(for nav: UINavigationController) -> Bool {
            if nav.presentedViewController != nil { return true }
            if nav.presentingViewController == nil && PureReadEdgeBackSettings.suppressGlobalEdgeBack {
                return true
            }
            return false
        }

        private func canGoBack(in nav: UINavigationController) -> Bool {
            nav.viewControllers.count > 1 || nav.presentingViewController != nil || onRootEdgeBack != nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navController, let hostView = nav.view, canGoBack(in: nav) else { return false }
            let dampedEnabled = PureReadEdgeBackSettings.isEnabled
            let suppressed = isSuppressed(for: nav)
            if gestureRecognizer === nav.interactivePopGestureRecognizer {
                return nav.viewControllers.count > 1 && !dampedEnabled && !suppressed
            }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === edgePanGesture {
                guard dampedEnabled && !suppressed else { return false }
                let loc = pan.location(in: hostView)
                let startX = loc.x - pan.translation(in: hostView).x
                let vel = pan.velocity(in: hostView)
                guard abs(vel.x) > abs(vel.y) * 1.15 else { return false }
                if startX <= edgeZoneWidth && vel.x > 0 {
                    activeIsRightEdge = false
                    return true
                }
                if PureReadEdgeBackSettings.allowBothSides
                    && startX >= hostView.bounds.width - edgeZoneWidth
                    && vel.x < 0 {
                    activeIsRightEdge = true
                    return true
                }
                return false
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let nav = navController,
                  !isSuppressed(for: nav),
                  canGoBack(in: nav),
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  pan === edgePanGesture,
                  let hostView = nav.view,
                  otherGestureRecognizer is UIPanGestureRecognizer,
                  otherGestureRecognizer !== pan else {
                return false
            }
            guard pan.numberOfTouches > 0 else { return false }
            let loc = pan.location(in: hostView)
            let startX = loc.x - pan.translation(in: hostView).x
            let onLeft = startX <= edgeZoneWidth
            let onRight = PureReadEdgeBackSettings.allowBothSides && startX >= hostView.bounds.width - edgeZoneWidth
            return onLeft || onRight
        }

        @MainActor @objc func handleEdgePan(_ gesture: UIPanGestureRecognizer) {
            guard let nav = navController, let hostView = nav.view, canGoBack(in: nav) else {
                bubbleView?.hideAnimated()
                return
            }
            let isRight = activeIsRightEdge
            let translation = gesture.translation(in: hostView)
            let rawPull = isRight ? -translation.x : translation.x
            let location = gesture.location(in: hostView)
            let armed = rawPull >= triggerThreshold

            switch gesture.state {
            case .began:
                wasArmed = false
                haptic.prepare()
                if let bubble = bubbleView {
                    hostView.bringSubviewToFront(bubble)
                    bubble.update(anchorY: location.y, rawPull: max(0, rawPull), armed: armed, isRightEdge: isRight, containerSize: hostView.bounds.size)
                }
            case .changed:
                if armed != wasArmed {
                    wasArmed = armed
                    haptic.impactOccurred(intensity: armed ? 0.85 : 0.45)
                }
                if let bubble = bubbleView {
                    hostView.bringSubviewToFront(bubble)
                    bubble.update(anchorY: location.y, rawPull: max(0, rawPull), armed: armed, isRightEdge: isRight, containerSize: hostView.bounds.size)
                }
            case .ended:
                let velocity = gesture.velocity(in: hostView).x
                let quickFlick = isRight ? (velocity < -480 && rawPull > 24) : (velocity > 480 && rawPull > 24)
                bubbleView?.hideAnimated()
                wasArmed = false
                if armed || quickFlick {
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
        if let nav = uiViewController.navigationController {
            context.coordinator.attach(to: nav)
        }
    }
}

/// 用于模态/阅读器等独立全屏页面的侧边阻尼返回宿主（平滑回调触发退出动画，绝不吞噬正文翻页）。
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
        weak var bubbleView: PureReadEdgeBackBubbleView?
        weak var edgePanGesture: UIPanGestureRecognizer?
        private var activeIsRightEdge = false
        private var wasArmed = false
        private let haptic = UIImpactFeedbackGenerator(style: .light)
        private let triggerThreshold: CGFloat = 62
        private let edgeZoneWidth: CGFloat = 18

        init(onTriggerBack: @escaping () -> Void) {
            self.onTriggerBack = onTriggerBack
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enabled && PureReadEdgeBackSettings.isEnabled,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let host = pan.view else {
                return false
            }
            let loc = pan.location(in: host)
            let startX = loc.x - pan.translation(in: host).x
            let vel = pan.velocity(in: host)
            guard abs(vel.x) > abs(vel.y) * 1.15 else { return false }
            if startX <= edgeZoneWidth && vel.x > 0 {
                activeIsRightEdge = false
                return true
            }
            if allowRightEdge && PureReadEdgeBackSettings.allowBothSides
                && startX >= host.bounds.width - edgeZoneWidth
                && vel.x < 0 {
                activeIsRightEdge = true
                return true
            }
            return false
        }

        @MainActor @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let host = gesture.view else { return }
            let isRight = activeIsRightEdge
            let translation = gesture.translation(in: host)
            let rawPull = isRight ? -translation.x : translation.x
            let loc = gesture.location(in: host)
            let armed = rawPull >= triggerThreshold

            switch gesture.state {
            case .began:
                wasArmed = false
                haptic.prepare()
                bubbleView?.update(anchorY: loc.y, rawPull: max(0, rawPull), armed: armed, isRightEdge: isRight, containerSize: host.bounds.size)
            case .changed:
                if armed != wasArmed {
                    wasArmed = armed
                    haptic.impactOccurred(intensity: armed ? 0.85 : 0.45)
                }
                bubbleView?.update(anchorY: loc.y, rawPull: max(0, rawPull), armed: armed, isRightEdge: isRight, containerSize: host.bounds.size)
                onProgress?(max(0, min(1, rawPull / 140)))
            case .ended:
                let velocity = gesture.velocity(in: host).x
                let quickFlick = isRight ? (velocity < -520 && rawPull > 26) : (velocity > 520 && rawPull > 26)
                bubbleView?.hideAnimated()
                wasArmed = false
                onProgress?(0)
                if armed || quickFlick {
                    onTriggerBack()
                }
            case .cancelled, .failed:
                bubbleView?.hideAnimated()
                wasArmed = false
                onProgress?(0)
            default:
                break
            }
        }
    }

    final class PassThroughEdgeView: UIView {
        var isOverlayEnabled: Bool = true
        var allowRightEdge: Bool = true
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard isOverlayEnabled && PureReadEdgeBackSettings.isEnabled else { return nil }
            let edgeWidth: CGFloat = 16
            if point.x <= edgeWidth { return self }
            if allowRightEdge && PureReadEdgeBackSettings.allowBothSides && point.x >= bounds.width - edgeWidth {
                return self
            }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTriggerBack: onTriggerBack) }

    func makeUIView(context: Context) -> PassThroughEdgeView {
        let view = PassThroughEdgeView()
        view.backgroundColor = .clear
        view.isOverlayEnabled = enabled
        view.allowRightEdge = allowRightEdge
        let bubble = PureReadEdgeBackBubbleView()
        view.addSubview(bubble)
        context.coordinator.bubbleView = bubble

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        context.coordinator.edgePanGesture = pan
        return view
    }

    func updateUIView(_ uiView: PassThroughEdgeView, context: Context) {
        uiView.isOverlayEnabled = enabled
        uiView.allowRightEdge = allowRightEdge
        context.coordinator.enabled = enabled
        context.coordinator.allowRightEdge = allowRightEdge
        context.coordinator.onProgress = onProgress
        context.coordinator.onTriggerBack = onTriggerBack
    }
}
#else
private struct PureReadInteractivePopEnabler: View {
    var onRootEdgeBack: (@MainActor () -> Void)? = nil
    var body: some View { EmptyView() }
}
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

    private let memory = NSCache<NSString, UIImage>()
    private let diskDirectory: URL
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    private init() {
        memory.countLimit = 240
        memory.totalCostLimit = 64 * 1024 * 1024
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

    /// 同步读取 L1 内存缓存（及本地 file:// 文件），首帧即直出零闪烁。
    func memoryImage(for url: URL) -> UIImage? {
        let key = url.absoluteString as NSString
        if let hit = memory.object(forKey: key) {
            return hit
        }
        if url.isFileURL, let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
            let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
            memory.setObject(img, forKey: key, cost: cost)
            return img
        }
        return nil
    }

    /// 异步加载：先命中 L2 磁盘，再走去重网络拉取并回写双层缓存。
    func loadImage(for url: URL) async -> UIImage? {
        if let mem = memoryImage(for: url) {
            return mem
        }
        if let existing = inFlight[url] {
            return await existing.value
        }
        let targetDiskURL = diskURL(for: url)
        let task = Task<UIImage?, Never> {
            // L2 磁盘读取（后台线程解码）
            let diskImg: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: targetDiskURL),
                      let img = UIImage(data: data) else {
                    return nil
                }
                return img
            }.value
            if let diskImg {
                return diskImg
            }
            guard !url.isFileURL else { return nil }
            var req = URLRequest(url: url)
            req.cachePolicy = .returnCacheDataElseLoad
            req.timeoutInterval = 15
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return nil
                }
                guard let img = UIImage(data: data) else { return nil }
                try? data.write(to: targetDiskURL, options: .atomic)
                return img
            } catch {
                return nil
            }
        }
        inFlight[url] = task
        let loaded = await task.value
        inFlight.removeValue(forKey: url)
        if let loaded {
            let cost = Int(loaded.size.width * loaded.size.height * loaded.scale * loaded.scale * 4)
            memory.setObject(loaded, forKey: url.absoluteString as NSString, cost: cost)
        }
        return loaded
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
    @State private var loadedImage: UIImage? = nil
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
        let hash = abs(title.unicodeScalars.reduce(0) { $0 * 31 + Int($1.value) })
        return Self.editorialGradients[hash % Self.editorialGradients.count]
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
        ZStack {
            #if canImport(UIKit)
            if let url = resolvedURL, let img = loadedImage ?? PureReadCoverImageCache.shared.memoryImage(for: url) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                editorialGradientCover
            }
            #else
            editorialGradientCover
            #endif
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            ZStack(alignment: .leading) {
                LinearGradient(
                    colors: [.black.opacity(0.14), .white.opacity(0.06), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 4)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0.32 : 0.08), lineWidth: 0.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .allowsHitTesting(false)
        }
        #if canImport(UIKit)
        .task(id: resolvedURL) {
            guard let url = resolvedURL else {
                loadedImage = nil
                return
            }
            if let mem = PureReadCoverImageCache.shared.memoryImage(for: url) {
                if loadedImage !== mem { loadedImage = mem }
                return
            }
            let fetched = await PureReadCoverImageCache.shared.loadImage(for: url)
            if !Task.isCancelled {
                loadedImage = fetched
            }
        }
        #endif
    }

    private var editorialGradientCover: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [gradientPair.top, gradientPair.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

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

/// 对话配音角色性别分类。
enum DialogueGender: String, Codable, CaseIterable, Hashable, Sendable {
    case male = "男"
    case female = "女"
    case unknown = "未知"
}

/// 对话配音角色年龄段分类。
enum DialogueAge: String, Codable, CaseIterable, Hashable, Sendable {
    case child, teen, young, adult, elder, unknown

    var label: String {
        switch self {
        case .child: return "儿童"
        case .teen: return "少年"
        case .young: return "青年"
        case .adult: return "成年"
        case .elder: return "老年"
        case .unknown: return "未知"
        }
    }
}

/// 音色候选项。
struct DialogueVoiceOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let gender: DialogueGender
    var defaultGender: DialogueGender?

    init(id: String, name: String, gender: DialogueGender, defaultGender: DialogueGender? = nil) {
        self.id = id
        self.name = name
        self.gender = gender
        self.defaultGender = defaultGender
    }
}

/// 对话角色配音名册数据结构。
enum DialogueAIStore {
    struct CharacterInfo: Codable, Hashable, Sendable {
        var name: String
        var sex: DialogueGender

        init(name: String, sex: DialogueGender = .unknown) {
            self.name = name
            self.sex = sex
        }
    }

    struct Role: Codable, Hashable, Sendable {
        var character: CharacterInfo
        var gender: DialogueGender?
        var age: DialogueAge
        var voices: [String: String]

        init(
            character: CharacterInfo,
            gender: DialogueGender? = nil,
            age: DialogueAge = .unknown,
            voices: [String: String] = [:]
        ) {
            self.character = character
            self.gender = gender
            self.age = age
            self.voices = voices
        }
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
