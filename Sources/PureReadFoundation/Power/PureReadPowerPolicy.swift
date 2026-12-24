import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

/// 全局能效、温控与低电量策略：统一约束并发度、动画帧率、流式刷新频率与后台重任务门控。
public enum PureReadPowerPolicy {
    public static var thermalState: ProcessInfo.ThermalState {
        ProcessInfo.processInfo.thermalState
    }

    public static var isLowPowerModeEnabled: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    public static var isThermallyConstrained: Bool {
        let state = thermalState
        return state == .serious || state == .critical
    }

    public static var isCriticalThermal: Bool {
        thermalState == .critical
    }

    public static var shouldThrottleHeavyWork: Bool {
        isLowPowerModeEnabled || isThermallyConstrained
    }

    public static var shouldPauseBackgroundHeavyWork: Bool {
        isLowPowerModeEnabled || isThermallyConstrained
    }

    /// 按当前温控档位与低电量模式动态缩放并发槽位。
    public static func adjustedConcurrency(base: Int, minimum: Int = 1) -> Int {
        let clampedBase = max(minimum, base)
        if isCriticalThermal {
            return minimum
        }
        if isThermallyConstrained && isLowPowerModeEnabled {
            return minimum
        }
        if isThermallyConstrained || isLowPowerModeEnabled {
            return max(minimum, min(clampedBase, max(minimum, clampedBase / 2)))
        }
        if thermalState == .fair {
            return max(minimum, min(clampedBase, (clampedBase * 3) / 4))
        }
        return clampedBase
    }

    /// 自动阅读 `CADisplayLink` 目标帧率上限（默认封顶 60Hz，避免 ProMotion 120Hz 空耗）。
    public static var recommendedAutoReadFPS: Float {
        if isCriticalThermal || isLowPowerModeEnabled {
            return 30
        }
        if isThermallyConstrained {
            return 40
        }
        return 60
    }

    /// AI 流式输出 UI 合并刷新间隔（常规 ~15Hz，温控/低电量 ~8Hz）。
    public static var recommendedStreamingThrottleNanoseconds: UInt64 {
        shouldThrottleHeavyWork ? 120_000_000 : 66_000_000
    }
}

#if canImport(UIKit) && os(iOS)
/// 全局防熄屏（`isIdleTimerDisabled`）租约协调器：避免阅读器与听书等模块互相覆盖或泄漏到后台/书架。
@MainActor
public final class PureReadIdleTimerCoordinator {
    public static let shared = PureReadIdleTimerCoordinator()

    private var activeLeases: Set<String> = []
    private var isAppActive: Bool = UIApplication.shared.applicationState == .active
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isAppActive = false
                self?.apply()
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isAppActive = true
                self?.apply()
            }
        })
    }

    public func setLease(_ key: String, active: Bool) {
        if active {
            activeLeases.insert(key)
        } else {
            activeLeases.remove(key)
        }
        apply()
    }

    public func clearAll() {
        activeLeases.removeAll()
        apply()
    }

    private func apply() {
        let shouldDisable = isAppActive && !activeLeases.isEmpty
        if UIApplication.shared.isIdleTimerDisabled != shouldDisable {
            UIApplication.shared.isIdleTimerDisabled = shouldDisable
        }
    }
}

/// 电池状态监听租约协调器：仅在确实需要读取电量时开启 `isBatteryMonitoringEnabled`，用完立即关闭。
@MainActor
public final class PureReadBatteryMonitorCoordinator {
    public static let shared = PureReadBatteryMonitorCoordinator()

    private var activeLeases: Set<String> = []

    private init() {}

    public func setLease(_ key: String, active: Bool) {
        if active {
            activeLeases.insert(key)
        } else {
            activeLeases.remove(key)
        }
        let needed = !activeLeases.isEmpty
        if UIDevice.current.isBatteryMonitoringEnabled != needed {
            UIDevice.current.isBatteryMonitoringEnabled = needed
        }
    }

    /// 一次性读取电池状态与电量，若当前无常驻租约则读完立即关闭监听，避免常驻硬件轮询。
    public func sampleBatteryStateAndLevel() -> (state: UIDevice.BatteryState, level: Float) {
        let hadLease = !activeLeases.isEmpty
        if !hadLease && !UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        let state = UIDevice.current.batteryState
        let level = UIDevice.current.batteryLevel
        if !hadLease && UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = false
        }
        return (state, level)
    }
}

#if canImport(AVFoundation)
/// 全局 `AVAudioSession` 持有者引用计数协调器：确保最后一个音频持有者退出时释放音频会话与硬件 DSP。
@MainActor
public final class PureReadAudioSessionCoordinator {
    public static let shared = PureReadAudioSessionCoordinator()

    private var owners: Set<String> = []

    private init() {}

    public var hasActiveOwners: Bool { !owners.isEmpty }

    public func isOwned(by owner: String) -> Bool {
        owners.contains(owner)
    }

    public func acquire(owner: String) {
        owners.insert(owner)
    }

    public func release(owner: String, deactivateIfIdle: Bool = true) {
        let removed = owners.remove(owner) != nil
        guard deactivateIfIdle, removed, owners.isEmpty else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    public func deactivateIfIdle() {
        guard owners.isEmpty else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif
#endif
