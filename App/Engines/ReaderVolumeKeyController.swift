@preconcurrency import AVFoundation
import MediaPlayer
import PureReadFoundation
import SwiftUI
import UIKit

/// Hardware volume-button page turning controller for the reader (iOS 15+).
///
/// Observes `AVAudioSession.outputVolume` via KVO while active, suppresses the system volume HUD
/// using an offscreen `MPVolumeView`, and resets the slider softly back to a mid-range baseline
/// (`0.15...0.85`) so both Volume Up and Volume Down reliably emit deltas without feedback loops.
@MainActor
final class ReaderVolumeKeyController: ObservableObject {
    static let enabledStorageKey = "readerVolumeKeyTurn"
    static let invertStorageKey = "readerVolumeKeyInvert"

    private static let minBaselineVolume: Float = 0.15
    private static let maxBaselineVolume: Float = 0.85
    private static let resetCooldown: CFTimeInterval = 0.18
    private static let resetReleaseDelay: TimeInterval = 0.15
    private static let volumeEpsilon: Float = 0.0005

    var isEnabled = false
    var isSuspended = false
    var invertDirection = false
    var onTurnPage: ((Int) -> Void)?

    private(set) var isActive = false

    private let kvoBridge = VolumeKVOBridge()
    private let volumeViewHost = HiddenVolumeViewHost()
    private let notificationBag = NotificationTokenBag()

    private weak var preferredWindow: UIWindow?
    private var sceneIsActive = UIApplication.shared.applicationState == .active
    private var baselineVolume: Float = 0.5
    private var savedOriginalVolume: Float?
    private var didActivateAudioSession = false
    private var isResetting = false
    private var ignoreChangesUntil: CFTimeInterval = 0
    private var lifecycleGeneration = 0
    private var resetGeneration = 0

    init(onTurnPage: ((Int) -> Void)? = nil) {
        self.onTurnPage = onTurnPage
        installLifecycleObservers()
    }

    deinit {
        kvoBridge.stop()
        notificationBag.clear()
    }

    func update(
        enabled: Bool,
        suspended: Bool,
        invertDirection: Bool,
        sceneIsActive: Bool? = nil,
        window: UIWindow? = nil
    ) {
        isEnabled = enabled
        isSuspended = suspended
        self.invertDirection = invertDirection
        if let sceneIsActive {
            self.sceneIsActive = sceneIsActive
        }
        if let window { preferredWindow = window }
        let restoreOnDeactivate = !isSuspended || !isEnabled || !self.sceneIsActive
        reconcileActivation(restoreVolumeOnDeactivate: restoreOnDeactivate)
    }

    func activate() {
        guard !isActive else { return }
        lifecycleGeneration &+= 1

        let session = AVAudioSession.sharedInstance()
        // 若朗读引擎或氛围白噪音已将音频会话配置为 .playback，绝不降级为 .ambient，
        // 否则在实体静音键开启时会瞬间导致朗读无声，同时破坏锁屏后台播放。
        if session.category == .playback {
            didActivateAudioSession = false
        } else {
            do {
                try session.setCategory(.ambient, options: [.mixWithOthers])
                try session.setActive(true)
                PureReadAudioSessionCoordinator.shared.acquire(owner: "volumeKey")
                didActivateAudioSession = true
            } catch {
                didActivateAudioSession = false
            }
        }

        volumeViewHost.attachIfNeeded(in: preferredWindow)

        let current = session.outputVolume
        let clamped = min(max(current, Self.minBaselineVolume), Self.maxBaselineVolume)
        baselineVolume = clamped
        if abs(clamped - current) > 0.005 {
            if savedOriginalVolume == nil {
                savedOriginalVolume = current
            }
            resetSliderToBaseline(clamped, allowDeferredRetry: true)
        }

        kvoBridge.start(on: session) { [weak self] newVolume, oldVolume in
            Task { @MainActor [weak self] in
                self?.handleVolumeChange(newVolume: newVolume, oldVolume: oldVolume)
            }
        }
        isActive = true
    }

    func deactivate(restoreVolume: Bool = true) {
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        resetGeneration &+= 1
        kvoBridge.stop()
        isResetting = false
        ignoreChangesUntil = 0

        let wasActive = isActive
        isActive = false

        let originalToRestore: Float?
        if restoreVolume {
            originalToRestore = savedOriginalVolume
            savedOriginalVolume = nil
        } else {
            originalToRestore = nil
        }

        if let original = originalToRestore {
            volumeViewHost.attachIfNeeded(in: preferredWindow)
            if let slider = volumeViewHost.slider() {
                slider.setValue(original, animated: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    guard let self, self.lifecycleGeneration == generation, !self.isActive else { return }
                    self.volumeViewHost.detach()
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, self.lifecycleGeneration == generation, !self.isActive else { return }
                    if let slider = self.volumeViewHost.slider() {
                        slider.setValue(original, animated: false)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                            guard let self, self.lifecycleGeneration == generation, !self.isActive else { return }
                            self.volumeViewHost.detach()
                        }
                    } else {
                        self.volumeViewHost.detach()
                    }
                }
            }
        } else {
            volumeViewHost.detach()
        }

        if wasActive && didActivateAudioSession {
            didActivateAudioSession = false
            let session = AVAudioSession.sharedInstance()
            // Never tear down an audio session that TTS or another playback owner has taken over.
            let canDeactivate = session.category == .ambient
            PureReadAudioSessionCoordinator.shared.release(owner: "volumeKey", deactivateIfIdle: canDeactivate)
        }
    }

    private func reconcileActivation(restoreVolumeOnDeactivate: Bool) {
        let shouldBeActive = isEnabled && !isSuspended && sceneIsActive
        if shouldBeActive {
            if !isActive {
                activate()
            } else {
                volumeViewHost.attachIfNeeded(in: preferredWindow)
            }
        } else if isActive || (restoreVolumeOnDeactivate && savedOriginalVolume != nil) {
            deactivate(restoreVolume: restoreVolumeOnDeactivate)
        }
    }

    private func handleVolumeChange(newVolume: Float, oldVolume: Float?) {
        guard isActive, !isSuspended, sceneIsActive else { return }
        let now = CACurrentMediaTime()
        if isResetting || now < ignoreChangesUntil {
            if abs(newVolume - baselineVolume) < 0.008 {
                ignoreChangesUntil = min(ignoreChangesUntil, now + 0.05)
            }
            return
        }

        let delta = newVolume - baselineVolume
        guard abs(delta) > Self.volumeEpsilon else { return }

        let pressedUp = delta > 0
        // Default: Volume Up -> previous page (-1), Volume Down -> next page (+1).
        let direction = (pressedUp ? -1 : 1) * (invertDirection ? -1 : 1)

        if volumeViewHost.slider() != nil {
            resetSliderToBaseline(baselineVolume, allowDeferredRetry: false)
        } else {
            baselineVolume = min(max(newVolume, Self.minBaselineVolume), Self.maxBaselineVolume)
        }
        onTurnPage?(direction)
    }

    private func resetSliderToBaseline(_ target: Float, allowDeferredRetry: Bool) {
        resetGeneration &+= 1
        let generation = resetGeneration
        if let slider = volumeViewHost.slider() {
            applySliderReset(slider, value: target, generation: generation)
        } else if allowDeferredRetry {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self, self.isActive, self.resetGeneration == generation,
                      let slider = self.volumeViewHost.slider() else { return }
                self.applySliderReset(slider, value: target, generation: generation)
            }
        }
    }

    private func applySliderReset(_ slider: UISlider, value: Float, generation: Int) {
        isResetting = true
        ignoreChangesUntil = CACurrentMediaTime() + Self.resetCooldown
        slider.setValue(value, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resetReleaseDelay) { [weak self] in
            guard let self, self.resetGeneration == generation else { return }
            self.isResetting = false
        }
    }

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        let resignToken = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sceneIsActive = false
                self.reconcileActivation(restoreVolumeOnDeactivate: true)
            }
        }
        let activeToken = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sceneIsActive = true
                self.reconcileActivation(restoreVolumeOnDeactivate: false)
            }
        }
        notificationBag.store([resignToken, activeToken])
    }
}

/// SwiftUI modifier that wires hardware volume-button page turning into a reader view.
struct ReaderVolumeKeyModifier: ViewModifier {
    let isSuspended: Bool
    var enabledOverride: Bool? = nil
    let onTurnPage: (Int) -> Void

    @AppStorage(ReaderVolumeKeyController.enabledStorageKey) private var enabled = false
    @AppStorage(ReaderVolumeKeyController.invertStorageKey) private var invertDirection = false
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var controller = ReaderVolumeKeyController()

    private var effectiveEnabled: Bool {
        enabledOverride ?? enabled
    }

    func body(content: Content) -> some View {
        content
            .background {
                ReaderVolumeKeyAnchor(
                    controller: controller,
                    enabled: effectiveEnabled,
                    isSuspended: isSuspended,
                    invertDirection: invertDirection,
                    sceneIsActive: scenePhase == .active,
                    onTurnPage: onTurnPage
                )
                .frame(width: 0, height: 0)
            }
            .onAppear { sync() }
            .onChange(of: enabled) { _ in sync() }
            .onChange(of: enabledOverride) { _ in sync() }
            .onChange(of: invertDirection) { _ in sync() }
            .onChange(of: isSuspended) { _ in sync() }
            .onChange(of: scenePhase) { _ in sync() }
            .onDisappear { controller.deactivate() }
    }

    private func sync() {
        controller.onTurnPage = onTurnPage
        controller.update(
            enabled: effectiveEnabled,
            suspended: isSuspended,
            invertDirection: invertDirection,
            sceneIsActive: scenePhase == .active
        )
    }
}

extension View {
    func readerVolumeKeyTurning(
        isSuspended: Bool,
        enabledOverride: Bool? = nil,
        onTurnPage: @escaping (Int) -> Void
    ) -> some View {
        modifier(ReaderVolumeKeyModifier(isSuspended: isSuspended, enabledOverride: enabledOverride, onTurnPage: onTurnPage))
    }
}

private struct ReaderVolumeKeyAnchor: UIViewRepresentable {
    let controller: ReaderVolumeKeyController
    let enabled: Bool
    let isSuspended: Bool
    let invertDirection: Bool
    let sceneIsActive: Bool
    let onTurnPage: (Int) -> Void

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.controller = controller
        view.onWindowChanged = { [weak controller] window in
            guard let controller else { return }
            controller.onTurnPage = onTurnPage
            controller.update(
                enabled: enabled,
                suspended: isSuspended,
                invertDirection: invertDirection,
                sceneIsActive: sceneIsActive,
                window: window
            )
        }
        controller.onTurnPage = onTurnPage
        controller.update(
            enabled: enabled,
            suspended: isSuspended,
            invertDirection: invertDirection,
            sceneIsActive: sceneIsActive,
            window: view.window
        )
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Void) {
        view.onWindowChanged = nil
        view.controller?.deactivate()
        view.controller = nil
    }

    final class AnchorView: UIView {
        weak var controller: ReaderVolumeKeyController?
        var onWindowChanged: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChanged?(window)
        }
    }
}

private final class VolumeKVOBridge: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?

    func start(on session: AVAudioSession, handler: @escaping @Sendable (Float, Float?) -> Void) {
        stop()
        let obs = session.observe(\.outputVolume, options: [.new, .old]) { _, change in
            guard let newVolume = change.newValue else { return }
            handler(newVolume, change.oldValue)
        }
        lock.lock()
        observation = obs
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let current = observation
        observation = nil
        lock.unlock()
        current?.invalidate()
    }

    deinit {
        stop()
    }
}

private final class HiddenVolumeViewHost: @unchecked Sendable {
    private var volumeView: MPVolumeView?

    @MainActor
    func attachIfNeeded(in preferredWindow: UIWindow?) {
        guard let targetWindow = preferredWindow ?? activeKeyWindow() else { return }
        if let existing = volumeView {
            if existing.superview !== targetWindow {
                existing.removeFromSuperview()
                targetWindow.addSubview(existing)
            }
            return
        }
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
        view.alpha = 0.01
        view.isHidden = false
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        targetWindow.addSubview(view)
        volumeView = view
    }

    @MainActor
    func slider() -> UISlider? {
        guard let volumeView else { return nil }
        return Self.findSlider(in: volumeView)
    }

    @MainActor
    func detach() {
        volumeView?.removeFromSuperview()
        volumeView = nil
    }

    deinit {
        if let view = volumeView {
            DispatchQueue.main.async {
                view.removeFromSuperview()
            }
        }
    }

    @MainActor
    private func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
    }

    @MainActor
    private static func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for subview in view.subviews {
            if let slider = findSlider(in: subview) { return slider }
        }
        return nil
    }
}

private final class NotificationTokenBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    func store(_ newTokens: [NSObjectProtocol]) {
        lock.lock()
        tokens.append(contentsOf: newTokens)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        let current = tokens
        tokens.removeAll()
        lock.unlock()
        let center = NotificationCenter.default
        for token in current {
            center.removeObserver(token)
        }
    }

    deinit {
        clear()
    }
}
