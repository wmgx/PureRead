import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// Per-Host 并发控制 + 最小间隔限流 + 自适应退避与熔断器（实现 `PureReadHostRateLimiter`）：
/// - 防止多书源并发搜索/批量下载把同一小说站点打成 403/429/503；
/// - 连续收到 429/503/超时达到阈值时自动打开熔断窗口，避免雪崩重试浪费电量与带宽；
/// - 并发许可释放保证异常安全，不阻塞 Swift 协作线程池。
public actor PureReadHostFlowController: PureReadHostRateLimiter {
    public struct Configuration: Sendable {
        public var maxConcurrentPerHost: Int
        public var minIntervalSeconds: TimeInterval
        public var circuitFailureThreshold: Int
        public var circuitOpenSeconds: TimeInterval

        public init(
            maxConcurrentPerHost: Int = 4,
            minIntervalSeconds: TimeInterval = 0,
            circuitFailureThreshold: Int = 5,
            circuitOpenSeconds: TimeInterval = 30
        ) {
            self.maxConcurrentPerHost = max(1, maxConcurrentPerHost)
            self.minIntervalSeconds = max(0, minIntervalSeconds)
            self.circuitFailureThreshold = max(1, circuitFailureThreshold)
            self.circuitOpenSeconds = max(1, circuitOpenSeconds)
        }
    }

    public struct HostSnapshot: Equatable, Sendable {
        public var host: String
        public var inFlight: Int
        public var consecutiveFailures: Int
        public var circuitOpenUntil: Date?
        public var ewmaLatencySeconds: Double
    }

    private struct PendingWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private struct HostState {
        var inFlight: Int = 0
        var waiters: [PendingWaiter] = []
        var nextAllowedAt: Date = .distantPast
        var consecutiveFailures: Int = 0
        var circuitOpenUntil: Date?
        var ewmaLatencySeconds: Double = 0
    }

    private let configuration: Configuration
    private let nowProvider: @Sendable () -> Date
    private var hosts: [String: HostState] = [:]

    public init(
        configuration: Configuration = .init(),
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.nowProvider = nowProvider
    }

    public func acquirePermit(for rawHost: String) async throws {
        try Task.checkCancellation()
        let host = rawHost.lowercased()
        guard !host.isEmpty else { return }

        let now = nowProvider()
        if let openUntil = hosts[host]?.circuitOpenUntil {
            if now < openUntil {
                throw PureReadNetworkError.circuitOpen(
                    host: host,
                    retryAfterSeconds: openUntil.timeIntervalSince(now)
                )
            } else {
                // 熔断窗口结束，进入半开探测状态
                hosts[host]?.circuitOpenUntil = nil
                hosts[host]?.consecutiveFailures = max(0, configuration.circuitFailureThreshold - 1)
            }
        }

        // 等待并发槽位（支持即时取消，避免超时或停止搜书后继续卡死 TaskGroup 长达数十秒）
        if (hosts[host]?.inFlight ?? 0) >= configuration.maxConcurrentPerHost {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    hosts[host, default: HostState()].waiters.append(
                        PendingWaiter(id: waiterID, continuation: continuation)
                    )
                }
            } onCancel: {
                Task { await self.cancelWaiter(id: waiterID, forHost: host) }
            }
        } else {
            hosts[host, default: HostState()].inFlight += 1
        }

        // 遵守最小间隔限流（如有）
        if configuration.minIntervalSeconds > 0 {
            let current = nowProvider()
            let scheduled = hosts[host]?.nextAllowedAt ?? .distantPast
            let waitSeconds = scheduled.timeIntervalSince(current)
            let baseline = max(current, scheduled)
            hosts[host]?.nextAllowedAt = baseline.addingTimeInterval(configuration.minIntervalSeconds)
            if waitSeconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(waitSeconds * 1_000_000_000))
                } catch {
                    releasePermit(for: host)
                    throw error
                }
            }
        }
    }

    private func cancelWaiter(id: UUID, forHost host: String) {
        guard var state = hosts[host],
              let idx = state.waiters.firstIndex(where: { $0.id == id }) else { return }
        let removed = state.waiters.remove(at: idx)
        hosts[host] = state
        removed.continuation.resume(throwing: CancellationError())
    }

    public func releasePermit(for rawHost: String) {
        let host = rawHost.lowercased()
        guard var state = hosts[host] else { return }
        if !state.waiters.isEmpty {
            let next = state.waiters.removeFirst()
            hosts[host] = state
            next.continuation.resume()
        } else {
            state.inFlight = max(0, state.inFlight - 1)
            hosts[host] = state
        }
    }

    public func recordOutcome(
        for rawHost: String,
        statusCode: Int?,
        latencySeconds: TimeInterval,
        failed: Bool
    ) async {
        let host = rawHost.lowercased()
        guard !host.isEmpty else { return }
        var state = hosts[host, default: HostState()]
        let clampedLatency = max(0.01, min(latencySeconds, 60))
        state.ewmaLatencySeconds = state.ewmaLatencySeconds <= 0
            ? clampedLatency
            : (0.3 * clampedLatency + 0.7 * state.ewmaLatencySeconds)

        let isTransientFailure = failed || statusCode == 429 || statusCode == 503 || statusCode == 502 || statusCode == 504
        if isTransientFailure {
            state.consecutiveFailures += 1
            if state.consecutiveFailures >= configuration.circuitFailureThreshold {
                let multiplier = min(4.0, pow(2.0, Double(state.consecutiveFailures - configuration.circuitFailureThreshold)))
                state.circuitOpenUntil = nowProvider().addingTimeInterval(configuration.circuitOpenSeconds * multiplier)
            }
        } else {
            state.consecutiveFailures = 0
            state.circuitOpenUntil = nil
        }
        hosts[host] = state
    }

    public func snapshot(for rawHost: String) -> HostSnapshot {
        let host = rawHost.lowercased()
        let state = hosts[host] ?? HostState()
        return HostSnapshot(
            host: host,
            inFlight: state.inFlight,
            consecutiveFailures: state.consecutiveFailures,
            circuitOpenUntil: state.circuitOpenUntil,
            ewmaLatencySeconds: state.ewmaLatencySeconds
        )
    }

    public func reset(host rawHost: String? = nil) {
        if let rawHost {
            hosts.removeValue(forKey: rawHost.lowercased())
        } else {
            hosts.removeAll()
        }
    }
}
