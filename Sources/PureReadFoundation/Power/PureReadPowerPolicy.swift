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

/// 日夜间定时切换纯函数工具：支持跨午夜（如 22:00 → 07:00）与同日时段（如 01:00 → 06:00）。
public enum PureReadThemeSchedule {
    public static let defaultDarkStartMinutes = 22 * 60
    public static let defaultLightStartMinutes = 7 * 60

    public static func clampedMinutes(_ value: Int) -> Int {
        ((value % 1440) + 1440) % 1440
    }

    public static func isDark(
        at date: Date = Date(),
        darkStartMinutes: Int,
        lightStartMinutes: Int,
        calendar: Calendar = .current
    ) -> Bool {
        let dark = clampedMinutes(darkStartMinutes)
        let light = clampedMinutes(lightStartMinutes)
        guard dark != light else { return false }
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if dark > light {
            return nowMinutes >= dark || nowMinutes < light
        } else {
            return nowMinutes >= dark && nowMinutes < light
        }
    }

    /// 计算距离下一次日/夜间边界切换的秒数（至少 1 秒），用于低功耗精确休眠唤醒。
    public static func secondsUntilNextTransition(
        from date: Date = Date(),
        darkStartMinutes: Int,
        lightStartMinutes: Int,
        calendar: Calendar = .current
    ) -> TimeInterval {
        let dark = clampedMinutes(darkStartMinutes)
        let light = clampedMinutes(lightStartMinutes)
        guard dark != light else { return 3600 }
        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        let nowSec = ((comps.hour ?? 0) * 3600) + ((comps.minute ?? 0) * 60) + (comps.second ?? 0)
        let candidates = [dark * 60, light * 60].map { target -> Int in
            let diff = target - nowSec
            return diff > 0 ? diff : (diff + 86_400)
        }
        return TimeInterval(max(1, candidates.min() ?? 60))
    }

    public static func formatMinutes(_ minutes: Int) -> String {
        let m = clampedMinutes(minutes)
        return String(format: "%02d:%02d", m / 60, m % 60)
    }
}

#if canImport(UIKit) && os(iOS)
/// 阅读器多档熄屏时长配置（`0` 为跟随系统，`-1` 为常亮，正数为指定分钟数后自动熄屏）。
public enum PureReadScreenLockDuration: Int, CaseIterable, Identifiable, Sendable {
    case system = 0
    case minutes3 = 3
    case minutes5 = 5
    case minutes10 = 10
    case minutes15 = 15
    case minutes30 = 30
    case never = -1

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .minutes3: return "3 分钟"
        case .minutes5: return "5 分钟"
        case .minutes10: return "10 分钟"
        case .minutes15: return "15 分钟"
        case .minutes30: return "30 分钟"
        case .never: return "常亮"
        }
    }

    public var holdsIdleLease: Bool { self != .system }

    /// 有限防熄屏时长（秒）；`.system` 与 `.never` 均返回 `nil`。
    public var timeoutSeconds: TimeInterval? {
        rawValue > 0 ? TimeInterval(rawValue * 60) : nil
    }
}

/// 全局防熄屏（`isIdleTimerDisabled`）租约协调器：避免阅读器与听书等模块互相覆盖或泄漏到后台/书架，
/// 并支持按交互刷新有限防熄屏倒计时（到期自动释放让系统熄屏）。
@MainActor
public final class PureReadIdleTimerCoordinator {
    public static let shared = PureReadIdleTimerCoordinator()

    private var activeLeases: Set<String> = []
    private var leaseDurations: [String: TimeInterval] = [:]
    private var leaseTimers: [String: Task<Void, Never>] = [:]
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
                self?.cancelAllTimers()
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
                self?.restartActiveTimers()
                self?.apply()
            }
        })
    }

    public func setLease(_ key: String, active: Bool, timeoutSeconds: TimeInterval? = nil) {
        leaseTimers[key]?.cancel()
        leaseTimers[key] = nil
        if active {
            activeLeases.insert(key)
            if let timeout = timeoutSeconds, timeout > 0 {
                leaseDurations[key] = timeout
                if isAppActive {
                    scheduleTimer(for: key, seconds: timeout)
                }
            } else {
                leaseDurations.removeValue(forKey: key)
            }
        } else {
            activeLeases.remove(key)
            leaseDurations.removeValue(forKey: key)
        }
        apply()
    }

    /// 收到阅读器翻页或点击交互时刷新有限防熄屏倒计时（若此前已超时释放且仍在阅读会话内则重新续约）。
    public func refreshLeaseTimeout(_ key: String) {
        guard let duration = leaseDurations[key], duration > 0 else { return }
        activeLeases.insert(key)
        leaseTimers[key]?.cancel()
        if isAppActive {
            scheduleTimer(for: key, seconds: duration)
        }
        apply()
    }

    public func clearAll() {
        cancelAllTimers()
        leaseDurations.removeAll()
        activeLeases.removeAll()
        apply()
    }

    private func scheduleTimer(for key: String, seconds: TimeInterval) {
        let nanos = UInt64(max(1, seconds) * 1_000_000_000)
        leaseTimers[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.leaseTimers[key] = nil
            self.activeLeases.remove(key)
            self.apply()
        }
    }

    private func cancelAllTimers() {
        for task in leaseTimers.values {
            task.cancel()
        }
        leaseTimers.removeAll()
    }

    private func restartActiveTimers() {
        for (key, duration) in leaseDurations where duration > 0 {
            if activeLeases.contains(key) {
                leaseTimers[key]?.cancel()
                scheduleTimer(for: key, seconds: duration)
            }
        }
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
