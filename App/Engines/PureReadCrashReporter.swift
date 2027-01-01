import Darwin
import Foundation
#if canImport(MetricKit)
import MetricKit
#endif
import PureReadFoundation
import UIKit

// MARK: - Async-Signal-Safe Global Crash Buffers

private let kPureReadBreadcrumbCapacity = 512
private let kPureReadAltStackSize = max(Int(MINSIGSTKSZ), 65_536)

private nonisolated(unsafe) var gCrashLogPathCString: UnsafeMutablePointer<CChar>? = nil
private nonisolated(unsafe) var gBreadcrumbBuf0: UnsafeMutablePointer<UInt8>? = nil
private nonisolated(unsafe) var gBreadcrumbBuf1: UnsafeMutablePointer<UInt8>? = nil
private nonisolated(unsafe) var gBreadcrumbLen0: Int = 0
private nonisolated(unsafe) var gBreadcrumbLen1: Int = 0
private nonisolated(unsafe) var gBreadcrumbActiveSlot: Int32 = 0
private nonisolated(unsafe) var gAltStackMemory: UnsafeMutableRawPointer? = nil
private nonisolated(unsafe) var gHandlingFatalSignal: Int32 = 0
private nonisolated(unsafe) var gPreviousUncaughtExceptionHandler: (@convention(c) (NSException) -> Void)? = nil

private func writeCStringAsyncSafe(_ fd: Int32, _ text: StaticString) {
    text.withUTF8Buffer { buf in
        guard let base = buf.baseAddress else { return }
        _ = Darwin.write(fd, base, buf.count)
    }
}

private func writeInt64DecimalAsyncSafe(_ fd: Int32, _ value: Int64) {
    var digits: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    withUnsafeMutableBytes(of: &digits) { raw in
        guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        var idx = raw.count
        var v = value
        let negative = v < 0
        if v == 0 {
            idx -= 1
            ptr[idx] = 48
        } else {
            var mag: UInt64 = negative ? UInt64(bitPattern: 0 &- v) : UInt64(v)
            while mag > 0 && idx > 0 {
                idx -= 1
                ptr[idx] = UInt8(48 + (mag % 10))
                mag /= 10
            }
            if negative && idx > 0 {
                idx -= 1
                ptr[idx] = 45
            }
        }
        _ = Darwin.write(fd, ptr.advanced(by: idx), raw.count - idx)
    }
}

private func writeHexUInt64AsyncSafe(_ fd: Int32, _ value: UInt64) {
    writeCStringAsyncSafe(fd, "0x")
    var chars: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    withUnsafeMutableBytes(of: &chars) { raw in
        guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        var v = value
        for i in stride(from: 15, through: 0, by: -1) {
            let nibble = UInt8(v & 0xF)
            ptr[i] = nibble < 10 ? (48 + nibble) : (87 + nibble)
            v >>= 4
        }
        _ = Darwin.write(fd, ptr, 16)
    }
}

private func signalNameStatic(_ sig: Int32) -> StaticString {
    switch sig {
    case SIGABRT: return "SIGABRT"
    case SIGSEGV: return "SIGSEGV"
    case SIGBUS: return "SIGBUS"
    case SIGILL: return "SIGILL"
    case SIGTRAP: return "SIGTRAP"
    case SIGFPE: return "SIGFPE"
    default: return "SIGNAL"
    }
}

/// 严格异步信号安全的崩溃处理函数：运行在独立 64 KB `sigaltstack` 上，
/// 即便主线程发生 1 MB 栈溢出（`SIGSEGV`/`SIGBUS`），也能安全把信号、故障地址、最后面包屑与原生调用栈同步落盘。
private func pureReadFatalSignalHandler(
    _ sig: Int32,
    _ info: UnsafeMutablePointer<siginfo_t>?,
    _ context: UnsafeMutableRawPointer?
) {
    if gHandlingFatalSignal != 0 {
        Darwin.signal(sig, SIG_DFL)
        Darwin.raise(sig)
        return
    }
    gHandlingFatalSignal = 1

    if let path = gCrashLogPathCString {
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        if fd >= 0 {
            writeCStringAsyncSafe(fd, "=== PureRead Signal Crash ===\nSignal: ")
            writeCStringAsyncSafe(fd, signalNameStatic(sig))
            writeCStringAsyncSafe(fd, " (")
            writeInt64DecimalAsyncSafe(fd, Int64(sig))
            writeCStringAsyncSafe(fd, ")\n")

            if let info {
                writeCStringAsyncSafe(fd, "FaultAddr: ")
                let addr = UInt64(UInt(bitPattern: info.pointee.si_addr))
                writeHexUInt64AsyncSafe(fd, addr)
                writeCStringAsyncSafe(fd, "  Code: ")
                writeInt64DecimalAsyncSafe(fd, Int64(info.pointee.si_code))
                writeCStringAsyncSafe(fd, "\n")
            }

            writeCStringAsyncSafe(fd, "Epoch: ")
            writeInt64DecimalAsyncSafe(fd, Int64(Darwin.time(nil)))
            writeCStringAsyncSafe(fd, "\nLastBreadcrumb: ")

            let slot = gBreadcrumbActiveSlot
            let buf = (slot == 0) ? gBreadcrumbBuf0 : gBreadcrumbBuf1
            let len = (slot == 0) ? gBreadcrumbLen0 : gBreadcrumbLen1
            if let buf, len > 0 {
                _ = Darwin.write(fd, buf, min(len, kPureReadBreadcrumbCapacity))
            } else {
                writeCStringAsyncSafe(fd, "(none)")
            }

            writeCStringAsyncSafe(fd, "\nBacktrace:\n")
            var frames: (
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
            ) = (
                nil, nil, nil, nil, nil, nil, nil, nil,
                nil, nil, nil, nil, nil, nil, nil, nil,
                nil, nil, nil, nil, nil, nil, nil, nil,
                nil, nil, nil, nil, nil, nil, nil, nil,
                nil, nil, nil, nil, nil, nil, nil, nil,
                nil, nil, nil, nil, nil, nil, nil, nil
            )
            withUnsafeMutablePointer(to: &frames) { tuplePtr in
                tuplePtr.withMemoryRebound(to: UnsafeMutableRawPointer?.self, capacity: 48) { ptr in
                    let count = Darwin.backtrace(ptr, 48)
                    if count > 0 {
                        Darwin.backtrace_symbols_fd(ptr, count, fd)
                    }
                }
            }
            Darwin.fsync(fd)
            Darwin.close(fd)
        }
    }

    Darwin.signal(sig, SIG_DFL)
    Darwin.raise(sig)
}

private func pureReadUncaughtExceptionHandler(_ exception: NSException) {
    let breadcrumb = PureReadCrashReporter.shared.currentBreadcrumb()
    let stack = exception.callStackSymbols.prefix(40).joined(separator: "\n")
    let report = """
    === PureRead Uncaught Objective-C Exception ===
    Name: \(exception.name.rawValue)
    Reason: \(exception.reason ?? "(none)")
    Timestamp: \(ISO8601DateFormatter().string(from: Date()))
    LastBreadcrumb: \(breadcrumb)
    CallStack:
    \(stack)
    """
    if let pathPtr = gCrashLogPathCString {
        let path = String(cString: pathPtr)
        try? Data(report.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
    PureReadDiagnostics.shared.record(
        .error,
        category: "crash",
        message: "未捕获异常 \(exception.name.rawValue)：\(exception.reason ?? "未知原因")（\(breadcrumb)）\n\(stack)",
        preserveFullMessage: true,
        alwaysRecord: true
    )
    gPreviousUncaughtExceptionHandler?(exception)
}

// MARK: - Session Marker & Crash Reporter

/// 全链路诊断与崩溃捕获中心：
/// 1. 启动即安装持久化 NDJSON 日志槽（跨崩溃/重启保留历史日志）；
/// 2. 捕获 POSIX 致命信号（使用 64 KB 独立 `sigaltstack`，可捕获栈溢出）与 ObjC 未捕获异常；
/// 3. 维护前后台会话标记，自动检出上次前台异常终止（OOM / Watchdog / 强杀）并关联最后面包屑；
/// 4. 订阅系统 `MetricKit` 诊断载荷（真机 Crash / Hang / CPU / Disk 异常）。
final class PureReadCrashReporter: NSObject, @unchecked Sendable {
    static let shared = PureReadCrashReporter()

    private struct SessionMarker: Codable {
        var sessionID: String
        var startedAt: Date
        var updatedAt: Date
        var appVersion: String
        var osVersion: String
        var deviceModel: String
        var cleanExit: Bool
        var lastBreadcrumb: String
    }

    struct LaunchHealthState: Codable, Equatable, Sendable {
        var consecutiveEarlyCrashCount: Int
        var lastLaunchAt: Date
        var lastLaunchStabilized: Bool
        var lastCrashSummary: String?
    }

    static let safeModeCrashThreshold: Int = 2
    static let launchStabilizeDelaySeconds: TimeInterval = 12
    static let consecutiveCrashWindowSeconds: TimeInterval = 10 * 60

    private let lock = NSLock()
    private let markerWriteQueue = DispatchQueue(label: "top.wmgx.pureread.crash-marker", qos: .utility)
    private var started = false
    private var directoryURL: URL = PureReadPersistentDiagnosticSink.defaultDirectoryURL()
    private var crashFileURL: URL { directoryURL.appendingPathComponent("last_crash.log") }
    private var markerFileURL: URL { directoryURL.appendingPathComponent("session_marker.json") }
    private var launchHealthFileURL: URL { directoryURL.appendingPathComponent("launch_health.json") }
    private var activeMarker: SessionMarker?
    private var activeLaunchHealth: LaunchHealthState?
    private var safeModeTriggered: Bool = false
    private var stabilizationWorkItem: DispatchWorkItem?
    private var breadcrumbString: String = "app.launch"
    private var notificationObservers: [NSObjectProtocol] = []

    var shouldEnterSafeMode: Bool {
        lock.lock()
        defer { lock.unlock() }
        return safeModeTriggered
    }

    var consecutiveEarlyCrashCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeLaunchHealth?.consecutiveEarlyCrashCount ?? 0
    }

    var lastCrashSummary: String? {
        lock.lock()
        defer { lock.unlock() }
        return activeLaunchHealth?.lastCrashSummary
    }

    static func evaluateLaunchHealth(
        previous: LaunchHealthState?,
        didDetectPreviousCrash: Bool,
        previousSummary: String?,
        now: Date = Date()
    ) -> (next: LaunchHealthState, shouldEnterSafeMode: Bool) {
        var count = 0
        if didDetectPreviousCrash {
            if let prev = previous {
                let withinWindow = now.timeIntervalSince(prev.lastLaunchAt) <= consecutiveCrashWindowSeconds
                if !prev.lastLaunchStabilized && withinWindow {
                    count = prev.consecutiveEarlyCrashCount + 1
                } else {
                    count = 0
                }
            } else {
                count = 1
            }
        }
        let enterSafe = count >= safeModeCrashThreshold
        let next = LaunchHealthState(
            consecutiveEarlyCrashCount: count,
            lastLaunchAt: now,
            lastLaunchStabilized: false,
            lastCrashSummary: didDetectPreviousCrash ? (previousSummary ?? previous?.lastCrashSummary) : nil
        )
        return (next, enterSafe)
    }

    private override init() {
        super.init()
    }

    func start() {
        lock.lock()
        if started {
            lock.unlock()
            return
        }
        started = true
        let dir = PureReadPersistentDiagnosticSink.defaultDirectoryURL()
        directoryURL = dir
        lock.unlock()

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. 最优先安装持久化落盘日志槽，确保启动首帧起的每一条事件都实时写盘
        let persistentSink = PureReadPersistentDiagnosticSink(
            directoryURL: dir,
            maximumEntries: 1000,
            mirrorToOSLog: true
        )
        PureReadDiagnostics.shared.install(persistentSink)

        // 2. 预分配异步信号安全缓冲区（路径与双缓冲面包屑）
        prepareSignalSafeBuffers()

        // 3. 吸收上次会话遗留的崩溃文件与前台异常终止标记，并判定是否连续闪退需进入安全模式
        let previousCrash = ingestPreviousSessionCrashIfNeeded()
        let prevHealth: LaunchHealthState? = (try? Data(contentsOf: launchHealthFileURL))
            .flatMap { try? JSONDecoder().decode(LaunchHealthState.self, from: $0) }
        let evaluated = Self.evaluateLaunchHealth(
            previous: prevHealth,
            didDetectPreviousCrash: previousCrash.detected,
            previousSummary: previousCrash.summary
        )
        lock.lock()
        activeLaunchHealth = evaluated.next
        safeModeTriggered = evaluated.shouldEnterSafeMode
        lock.unlock()
        persistLaunchHealth(evaluated.next, synchronous: true)
        if evaluated.shouldEnterSafeMode {
            PureReadDiagnostics.shared.record(
                .warning,
                category: "crash",
                message: "连续启动异常退出 \(evaluated.next.consecutiveEarlyCrashCount) 次，已自动进入安全模式自救页",
                alwaysRecord: true
            )
        } else {
            scheduleLaunchStabilization()
        }

        // 4. 写入本次会话初始标记并监听前后台生命周期
        let marker = SessionMarker(
            sessionID: UUID().uuidString,
            startedAt: Date(),
            updatedAt: Date(),
            appVersion: Self.appVersionString(),
            osVersion: Self.osVersionString(),
            deviceModel: Self.hardwareModelIdentifier(),
            cleanExit: false,
            lastBreadcrumb: "app.launch"
        )
        lock.lock()
        activeMarker = marker
        breadcrumbString = "app.launch"
        lock.unlock()
        writeBreadcrumbToSignalBuffer("app.launch")
        persistMarker(marker, synchronous: true)
        installLifecycleObservers()

        // 5. 注册独立信号栈 + POSIX 致命信号处理器 + ObjC 异常处理器 + MetricKit
        installSignalAndExceptionHandlers()
        installMetricKitSubscriber()

        PureReadDiagnostics.shared.record(
            .info,
            category: "lifecycle",
            message: "应用启动 · PureRead \(marker.appVersion) · iOS \(marker.osVersion) · \(marker.deviceModel)"
        )
    }

    /// 更新当前操作面包屑（同步写入无锁信号双缓冲 + 持久化会话标记）。
    func setBreadcrumb(_ breadcrumb: String, persistMarkerImmediately: Bool = true) {
        let clean = String(breadcrumb.replacingOccurrences(of: "\n", with: " ").prefix(240))
        writeBreadcrumbToSignalBuffer(clean)

        var updated: SessionMarker?
        lock.lock()
        breadcrumbString = clean
        if var marker = activeMarker {
            marker.lastBreadcrumb = clean
            marker.updatedAt = Date()
            activeMarker = marker
            updated = marker
        }
        lock.unlock()

        if persistMarkerImmediately, let updated {
            persistMarker(updated, synchronous: false)
        }
    }

    func currentBreadcrumb() -> String {
        lock.lock()
        defer { lock.unlock() }
        return breadcrumbString
    }

    /// 退出安全模式并重置连续闪退计数，开始新一轮稳定期计时。
    func exitSafeModeAndResetHealth() {
        let next = LaunchHealthState(
            consecutiveEarlyCrashCount: 0,
            lastLaunchAt: Date(),
            lastLaunchStabilized: false,
            lastCrashSummary: nil
        )
        lock.lock()
        safeModeTriggered = false
        activeLaunchHealth = next
        lock.unlock()
        persistLaunchHealth(next, synchronous: true)
        scheduleLaunchStabilization()
        PureReadDiagnostics.shared.record(
            .info,
            category: "lifecycle",
            message: "用户已退出安全模式，尝试正常启动主界面",
            alwaysRecord: true
        )
    }

    private func scheduleLaunchStabilization() {
        lock.lock()
        stabilizationWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.markLaunchStabilized()
        }
        stabilizationWorkItem = work
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.launchStabilizeDelaySeconds, execute: work)
    }

    private func markLaunchStabilized() {
        var snapshot: LaunchHealthState?
        lock.lock()
        if !safeModeTriggered, var health = activeLaunchHealth {
            health.lastLaunchStabilized = true
            health.consecutiveEarlyCrashCount = 0
            activeLaunchHealth = health
            snapshot = health
        }
        stabilizationWorkItem = nil
        lock.unlock()
        if let snapshot {
            persistLaunchHealth(snapshot, synchronous: false)
        }
    }

    private func persistLaunchHealth(_ state: LaunchHealthState, synchronous: Bool) {
        let url = launchHealthFileURL
        let work: @Sendable () -> Void = {
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: url, options: .atomic)
            }
        }
        if synchronous {
            markerWriteQueue.sync(execute: work)
        } else {
            markerWriteQueue.async(execute: work)
        }
    }

    /// 生成可直接通过系统分享面板导出的 `.log` 诊断文件（含设备/系统头与已脱敏事件）。
    func exportDiagnosticReportFile(events: [PureReadLogEvent]) -> URL? {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = df.string(from: Date())
        let header = """
        PureRead Diagnostic Log Export
        ExportedAt: \(ISO8601DateFormatter().string(from: Date()))
        AppVersion: \(Self.appVersionString())
        OS: iOS \(Self.osVersionString())
        Device: \(Self.hardwareModelIdentifier())
        Events: \(events.count)
        """
        let body = PureReadDiagnostics.formatEventsForExport(events, header: header)
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureRead-diagnostics-\(stamp).log")
        do {
            try Data(body.utf8).write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    // MARK: - Private Setup

    private func prepareSignalSafeBuffers() {
        let pathUTF8 = Array(crashFileURL.path.utf8)
        let pathPtr = UnsafeMutablePointer<CChar>.allocate(capacity: pathUTF8.count + 1)
        for (i, byte) in pathUTF8.enumerated() {
            pathPtr[i] = CChar(bitPattern: byte)
        }
        pathPtr[pathUTF8.count] = 0
        gCrashLogPathCString = pathPtr

        gBreadcrumbBuf0 = UnsafeMutablePointer<UInt8>.allocate(capacity: kPureReadBreadcrumbCapacity)
        gBreadcrumbBuf1 = UnsafeMutablePointer<UInt8>.allocate(capacity: kPureReadBreadcrumbCapacity)
        gBreadcrumbLen0 = 0
        gBreadcrumbLen1 = 0
        gBreadcrumbActiveSlot = 0
    }

    private func writeBreadcrumbToSignalBuffer(_ text: String) {
        let bytes = Array(text.utf8.prefix(kPureReadBreadcrumbCapacity))
        lock.lock()
        let nextSlot: Int32 = (gBreadcrumbActiveSlot == 0) ? 1 : 0
        let targetBuf = (nextSlot == 0) ? gBreadcrumbBuf0 : gBreadcrumbBuf1
        if let targetBuf {
            for (i, b) in bytes.enumerated() {
                targetBuf[i] = b
            }
            if nextSlot == 0 {
                gBreadcrumbLen0 = bytes.count
            } else {
                gBreadcrumbLen1 = bytes.count
            }
            gBreadcrumbActiveSlot = nextSlot
        }
        lock.unlock()
    }

    private func ingestPreviousSessionCrashIfNeeded() -> (detected: Bool, summary: String?) {
        var didIngestExplicitCrash = false
        var detectedSummary: String? = nil

        if FileManager.default.fileExists(atPath: crashFileURL.path) {
            if let data = try? Data(contentsOf: crashFileURL),
               let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                didIngestExplicitCrash = true
                let summaryLines = raw.components(separatedBy: .newlines).prefix(5).joined(separator: " · ")
                detectedSummary = String(summaryLines.prefix(220))
                PureReadDiagnostics.shared.record(
                    .error,
                    category: "crash",
                    message: "检测到上次运行的崩溃现场报告：\n\(raw)",
                    preserveFullMessage: true,
                    alwaysRecord: true
                )
            }
            try? FileManager.default.removeItem(at: crashFileURL)
        }

        if let markerData = try? Data(contentsOf: markerFileURL),
           let prev = try? JSONDecoder().decode(SessionMarker.self, from: markerData),
           !prev.cleanExit {
            if !didIngestExplicitCrash {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyy-MM-dd HH:mm:ss"
                let atText = df.string(from: prev.updatedAt)
                detectedSummary = "上次停留在「\(prev.lastBreadcrumb)」（\(atText)）"
                PureReadDiagnostics.shared.record(
                    .error,
                    category: "crash",
                    message: "上次运行在前台异常终止（可能发生真机闪退、栈溢出、看门狗超时或系统内存强杀），最后停留在「\(prev.lastBreadcrumb)」，时间 \(atText)，版本 \(prev.appVersion)（iOS \(prev.osVersion) · \(prev.deviceModel)）",
                    preserveFullMessage: true,
                    alwaysRecord: true
                )
            }
            return (true, detectedSummary)
        }
        return (didIngestExplicitCrash, detectedSummary)
    }

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        let bgObs = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.markCleanExit(true, breadcrumb: nil)
        }
        let termObs = center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.markCleanExit(true, breadcrumb: nil)
        }
        let fgObs = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.markCleanExit(false, breadcrumb: nil)
        }
        let memObs = center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            let crumb = self?.currentBreadcrumb() ?? "unknown"
            PureReadDiagnostics.shared.record(
                .warning,
                category: "memory",
                message: "系统发出低内存警告（当前停留在：\(crumb)）",
                alwaysRecord: true
            )
        }
        lock.lock()
        notificationObservers = [bgObs, termObs, fgObs, memObs]
        lock.unlock()
    }

    private func markCleanExit(_ clean: Bool, breadcrumb: String?) {
        var snapshot: SessionMarker?
        lock.lock()
        if var marker = activeMarker {
            marker.cleanExit = clean
            marker.updatedAt = Date()
            if let breadcrumb {
                marker.lastBreadcrumb = breadcrumb
            }
            activeMarker = marker
            snapshot = marker
        }
        lock.unlock()
        if let snapshot {
            persistMarker(snapshot, synchronous: true)
        }
    }

    private func persistMarker(_ marker: SessionMarker, synchronous: Bool = false) {
        let url = markerFileURL
        let writeWork: @Sendable () -> Void = {
            if let data = try? JSONEncoder().encode(marker) {
                try? data.write(to: url, options: .atomic)
            }
        }
        if synchronous {
            markerWriteQueue.sync(execute: writeWork)
        } else {
            markerWriteQueue.async(execute: writeWork)
        }
    }

    private func installSignalAndExceptionHandlers() {
        // 分配 64 KB 独立信号处理栈，确保主线程栈溢出时信号处理器依然可以正常执行
        let altMem = UnsafeMutableRawPointer.allocate(byteCount: kPureReadAltStackSize, alignment: 16)
        gAltStackMemory = altMem
        var stack = stack_t()
        stack.ss_sp = altMem
        stack.ss_size = kPureReadAltStackSize
        stack.ss_flags = 0
        _ = sigaltstack(&stack, nil)

        var action = sigaction()
        sigemptyset(&action.sa_mask)
        action.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER | SA_RESETHAND
        action.__sigaction_u.__sa_sigaction = pureReadFatalSignalHandler

        let signals: [Int32] = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE]
        for sig in signals {
            _ = sigaction(sig, &action, nil)
        }

        gPreviousUncaughtExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler(pureReadUncaughtExceptionHandler)
    }

    private func installMetricKitSubscriber() {
        #if canImport(MetricKit)
        MXMetricManager.shared.add(self)
        #endif
    }

    static func appVersionString() -> String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    static func osVersionString() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func hardwareModelIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { ptr in
                String(cString: ptr)
            }
        }
    }
}

#if canImport(MetricKit)
extension PureReadCrashReporter: MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            if let crashes = payload.crashDiagnostics {
                for crash in crashes {
                    let sig = crash.signal?.stringValue ?? "unknown"
                    let term = crash.terminationReason ?? "无说明"
                    let tree = String(decoding: crash.callStackTree.jsonRepresentation(), as: UTF8.self)
                    let snippet = String(tree.prefix(6000))
                    PureReadDiagnostics.shared.record(
                        .error,
                        category: "crash",
                        message: "MetricKit 系统崩溃报告 · 信号 \(sig) · 原因：\(term)\n\(snippet)",
                        preserveFullMessage: true,
                        alwaysRecord: true
                    )
                }
            }
            if let hangs = payload.hangDiagnostics {
                for hang in hangs {
                    let dur = hang.hangDuration.value
                    let tree = String(decoding: hang.callStackTree.jsonRepresentation(), as: UTF8.self)
                    PureReadDiagnostics.shared.record(
                        .warning,
                        category: "hang",
                        message: "MetricKit 主线程卡顿诊断 · 持续 \(String(format: "%.2f", dur))s\n\(String(tree.prefix(3000)))",
                        preserveFullMessage: true,
                        alwaysRecord: true
                    )
                }
            }
            if let cpuExcs = payload.cpuExceptionDiagnostics {
                for cpu in cpuExcs {
                    PureReadDiagnostics.shared.record(
                        .warning,
                        category: "performance",
                        message: "MetricKit CPU 异常诊断 · 总耗时 \(cpu.totalCPUTime.value)s",
                        alwaysRecord: true
                    )
                }
            }
            if let diskExcs = payload.diskWriteExceptionDiagnostics {
                for disk in diskExcs {
                    PureReadDiagnostics.shared.record(
                        .warning,
                        category: "storage",
                        message: "MetricKit 磁盘高写入诊断 · 写入量 \(disk.totalWritesCaused.value)",
                        alwaysRecord: true
                    )
                }
            }
        }
    }
}
#endif
