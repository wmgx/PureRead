import PureReadFoundation
import SwiftUI
import UIKit

@MainActor
enum Toast {
    enum Kind { case success, information, warning }

    private static var window: ToastWindow?
    private static var dismissal: Task<Void, Never>?

    static func show(_ message: String, kind: Kind = .success, minimumBarHeight: CGFloat = 0) {
        show(message, kind: kind, icon: nil, seconds: 2.2, minimumBarHeight: minimumBarHeight)
    }

    static func show(_ message: String, kind: Kind, icon: String?, seconds: Double, minimumBarHeight: CGFloat = 0, centered: Bool = false) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let preferredScenes = scenes.filter { $0.activationState == .foregroundActive }
        let candidateWindows = (preferredScenes.isEmpty ? scenes : preferredScenes).flatMap(\.windows)
        guard !message.isEmpty,
              let main = candidateWindows.first(where: \.isKeyWindow) ?? candidateWindows.first(where: { !$0.isHidden }),
              let scene = main.windowScene, let root = main.rootViewController else { return }
        dismissal?.cancel()
        window?.isHidden = true

        let overlay = ToastWindow(windowScene: scene)
        overlay.windowLevel = .alert - 1
        overlay.backgroundColor = .clear
        overlay.overrideUserInterfaceStyle = main.traitCollection.userInterfaceStyle
        let container = UIViewController()
        container.view.backgroundColor = .clear
        overlay.rootViewController = container
        let content = UIHostingController(rootView: ToastLabel(message: message, kind: kind, customIcon: icon))
        content.view.backgroundColor = .clear
        container.addChild(content)
        container.view.addSubview(content.view)
        content.didMove(toParent: container)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        overlay.isHidden = false
        container.view.layoutIfNeeded()
        var presented = root
        while let next = presented.presentedViewController, !next.isBeingDismissed { presented = next }
        let barTop = visibleBottomBar(in: presented.view, window: main)
        let barClearance = barTop.map { max(0, main.bounds.maxY - main.safeAreaInsets.bottom - $0) + 12 }
        let verticalPosition = centered
            ? content.view.centerYAnchor.constraint(equalTo: container.view.centerYAnchor)
            : content.view.bottomAnchor.constraint(equalTo: container.view.safeAreaLayoutGuide.bottomAnchor,
                                                   constant: -max(barClearance ?? 24, minimumBarHeight + 12))
        NSLayoutConstraint.activate([
            content.view.centerXAnchor.constraint(equalTo: container.view.centerXAnchor),
            verticalPosition,
            content.view.widthAnchor.constraint(lessThanOrEqualTo: container.view.widthAnchor, constant: -32),
            content.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
        content.view.setContentHuggingPriority(.required, for: .horizontal)
        let reducedMotion = UIAccessibility.isReduceMotionEnabled
        content.view.alpha = 0
        if !reducedMotion {
            content.view.transform = .init(translationX: 0, y: 12).scaledBy(x: 0.97, y: 0.97)
        }
        window = overlay
        animate(reduceMotion: reducedMotion) {
            content.view.alpha = 1
            content.view.transform = .identity
        }
        UIAccessibility.post(notification: .announcement, argument: message)

        dismissal = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, window === overlay else { return }
            await withCheckedContinuation { continuation in
                animate(reduceMotion: reducedMotion) {
                    content.view.alpha = 0
                    if !reducedMotion {
                        content.view.transform = .init(translationX: 0, y: 8).scaledBy(x: 0.98, y: 0.98)
                    }
                } completion: {
                    continuation.resume()
                }
            }
            guard window === overlay else { return }
            overlay.isHidden = true
            window = nil
        }
    }

    private static func animate(
        reduceMotion: Bool,
        changes: @escaping () -> Void,
        completion: (() -> Void)? = nil
    ) {
        if reduceMotion {
            UIView.animate(withDuration: PRMotion.fadeDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState],
                           animations: changes) { _ in completion?() }
        } else {
            UIView.animate(withDuration: PRMotion.standardDuration, delay: 0,
                           usingSpringWithDamping: PRMotion.standardDamping, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState], animations: changes) { _ in completion?() }
        }
    }

    static func reportFailure(_ message: String, category: String, subject: String, reason: String) {
        PureReadDiagnostics.shared.record(.warning, category: category, message: "\(subject)：\(reason)")
        show(message, kind: .warning)
    }

    private static func visibleBottomBar(in view: UIView, window: UIWindow) -> CGFloat? {
        guard !view.isHidden, view.alpha > 0, view.window === window else { return nil }
        if view is UITabBar || view is UIToolbar || view is BottomBarMarker {
            let frame = view.convert(view.bounds, to: window)
            if frame.height > 0, frame.minY < window.bounds.maxY - window.safeAreaInsets.bottom,
               frame.maxY > window.bounds.maxY - 95 {
                return frame.minY
            }
        }
        return view.subviews.compactMap { visibleBottomBar(in: $0, window: window) }.min()
    }

    struct BottomBar: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView {
            let marker = BottomBarMarker()
            marker.isUserInteractionEnabled = false
            return marker
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }
}

private final class BottomBarMarker: UIView {}

private final class ToastWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

struct ToastLabel: View {
    let message: String
    let kind: Toast.Kind
    var customIcon: String? = nil
    var showsIcon = true

    private var icon: String {
        switch kind {
        case .success: "checkmark.circle.fill"
        case .information: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch kind {
        case .success: ReadingTheme.statusHealthy
        case .information: ReadingTheme.secondaryInk
        case .warning: ReadingTheme.statusWarning
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsIcon {
                Image(systemName: customIcon ?? icon)
                    .font(.system(size: 16))
                    .foregroundStyle(tint)
            }
            let label = Text(message)
                .font(.subheadline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if showsIcon { label } else { label.monospacedDigit() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 40)
        .foregroundStyle(ReadingTheme.ink)
        .background(ReadingTheme.elevatedSurface, in: Capsule())
        .overlay {
            Capsule().strokeBorder(ReadingTheme.separator, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.20), radius: 12, y: 4)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
        .accessibilityIdentifier("globalToast")
    }
}
