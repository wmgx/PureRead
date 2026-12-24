import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 自适应搜书任务描述。
public struct PureReadSearchTaskDescriptor: Sendable {
    public var sourceID: String
    public var host: String
    public var isComplexOrSlow: Bool
    public var qualityBonus: Int

    public init(
        sourceID: String,
        host: String,
        isComplexOrSlow: Bool = false,
        qualityBonus: Int = 0
    ) {
        self.sourceID = sourceID
        self.host = host.lowercased()
        self.isComplexOrSlow = isComplexOrSlow
        self.qualityBonus = qualityBonus
    }
}

/// 单源执行完成后的流式事件。
public struct PureReadScheduledOutcome<Payload: Sendable>: Sendable {
    public var sourceID: String
    public var payload: Payload
    public var resultCount: Int
    public var succeeded: Bool
    public var latencySeconds: Double

    public init(
        sourceID: String,
        payload: Payload,
        resultCount: Int,
        succeeded: Bool,
        latencySeconds: Double
    ) {
        self.sourceID = sourceID
        self.payload = payload
        self.resultCount = resultCount
        self.succeeded = succeeded
        self.latencySeconds = latencySeconds
    }
}

/// PureRead 自适应搜书并发调度器：
/// 1. 综合 EWMA 延迟、成功率、冷却期与偏好对书源排序；
/// 2. **按域名错峰交织（Host-Interleaved Wave）**，防止同域多源同时突发打满目标站；
/// 3. **慢源/复杂源隔离配额**，确保高耗时 JS/WAF 书源无法占满全部并发槽位饿死快源；
/// 4. 通过 `AsyncStream` 逐源流式吐出结果并自动回写遥测画像。
public struct PureReadAdaptiveSearchScheduler: Sendable {
    public struct Configuration: Sendable {
        public var maxConcurrency: Int
        public var maxSlowSourceConcurrency: Int
        public var interleaveByHost: Bool
        public var perTaskTimeoutSeconds: TimeInterval

        public init(
            maxConcurrency: Int = 8,
            maxSlowSourceConcurrency: Int = 2,
            interleaveByHost: Bool = true,
            perTaskTimeoutSeconds: TimeInterval = 0
        ) {
            self.maxConcurrency = max(1, maxConcurrency)
            self.maxSlowSourceConcurrency = max(1, min(maxSlowSourceConcurrency, max(1, maxConcurrency)))
            self.interleaveByHost = interleaveByHost
            self.perTaskTimeoutSeconds = max(0, perTaskTimeoutSeconds)
        }
    }

    private enum WatchdogRaceResult<Payload: Sendable>: Sendable {
        case completed(payload: Payload, resultCount: Int, succeeded: Bool)
        case timedOut
        case cancelled
    }

    public let configuration: Configuration
    public let telemetryStore: PureReadTelemetryStore?
    public let scoringPolicy: any PureReadSourceScoringPolicy

    public init(
        configuration: Configuration = .init(),
        telemetryStore: PureReadTelemetryStore? = nil,
        scoringPolicy: any PureReadSourceScoringPolicy = PureReadDefaultSourceScoringPolicy()
    ) {
        self.configuration = configuration
        self.telemetryStore = telemetryStore
        self.scoringPolicy = scoringPolicy
    }

    /// 对书源先做自适应打分排序，再按域名轮转错峰，兼顾“高优源先出”和“同域不撞车”。
    public func planExecutionOrder<Item: Sendable>(
        _ items: [Item],
        descriptor: @escaping @Sendable (Item) -> PureReadSearchTaskDescriptor,
        preferredSourceIDs: Set<String> = [],
        now: Date = Date()
    ) async -> [Item] {
        let ranked: [Item]
        if let telemetryStore {
            ranked = await telemetryStore.ranked(
                items,
                id: { descriptor($0).sourceID },
                preferred: preferredSourceIDs,
                qualityBonus: { descriptor($0).qualityBonus },
                policy: scoringPolicy,
                now: now
            )
        } else {
            ranked = items
        }

        guard configuration.interleaveByHost, ranked.count > 2 else {
            return ranked
        }
        return Self.interleaveByHost(ranked) { descriptor($0).host }
    }

    /// 域名轮转交织：保持各域名内部相对优先级，不同域名交替调度。
    public static func interleaveByHost<Item>(
        _ items: [Item],
        hostOf: (Item) -> String
    ) -> [Item] {
        var hostOrder: [String] = []
        var queues: [String: [Item]] = [:]
        for (idx, item) in items.enumerated() {
            let rawHost = hostOf(item).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key = rawHost.isEmpty ? "__empty_\(idx)" : rawHost
            if queues[key] == nil {
                hostOrder.append(key)
            }
            queues[key, default: []].append(item)
        }

        var result: [Item] = []
        result.reserveCapacity(items.count)
        var cursorIndices: [String: Int] = [:]
        var remaining = items.count
        while remaining > 0 {
            for key in hostOrder {
                guard let bucket = queues[key] else { continue }
                let pos = cursorIndices[key] ?? 0
                if pos < bucket.count {
                    result.append(bucket[pos])
                    cursorIndices[key] = pos + 1
                    remaining -= 1
                }
            }
        }
        return result
    }

    /// 流式执行计划好的书源列表，自动限制总并发与慢源配额，并回写单源延迟与成败遥测。
    public func runStream<Item: Sendable, Payload: Sendable>(
        items: [Item],
        descriptor: @escaping @Sendable (Item) -> PureReadSearchTaskDescriptor,
        preferredSourceIDs: Set<String> = [],
        timeoutPayload: (@Sendable (Item) -> Payload)? = nil,
        execute: @escaping @Sendable (Item) async -> (payload: Payload, resultCount: Int, succeeded: Bool)
    ) -> AsyncStream<PureReadScheduledOutcome<Payload>> {
        let config = self.configuration
        let telemetryStore = self.telemetryStore

        return AsyncStream { continuation in
            let runner = Task {
                let ordered = await self.planExecutionOrder(
                    items,
                    descriptor: descriptor,
                    preferredSourceIDs: preferredSourceIDs
                )
                guard !Task.isCancelled, !ordered.isEmpty else {
                    continuation.finish()
                    return
                }

                var fastQueue: [(Item, PureReadSearchTaskDescriptor)] = []
                var slowQueue: [(Item, PureReadSearchTaskDescriptor)] = []
                for item in ordered {
                    let desc = descriptor(item)
                    if desc.isComplexOrSlow {
                        slowQueue.append((item, desc))
                    } else {
                        fastQueue.append((item, desc))
                    }
                }

                var fastCursor = 0
                var slowCursor = 0
                var activeTotal = 0
                var activeSlow = 0

                func nextEligible() -> (Item, PureReadSearchTaskDescriptor)? {
                    let effectiveMaxConcurrency = PureReadPowerPolicy.adjustedConcurrency(
                        base: config.maxConcurrency,
                        minimum: min(2, config.maxConcurrency)
                    )
                    guard activeTotal < effectiveMaxConcurrency else { return nil }
                    let hasFast = fastCursor < fastQueue.count
                    let hasSlow = slowCursor < slowQueue.count
                    let activeFast = activeTotal - activeSlow
                    let effectiveSlowCap = min(config.maxSlowSourceConcurrency, max(1, effectiveMaxConcurrency / 2))
                    let fastFloor = max(1, effectiveMaxConcurrency - effectiveSlowCap)
                    let slowCap = hasFast
                        ? min(effectiveSlowCap, effectiveMaxConcurrency - fastFloor)
                        : effectiveSlowCap

                    // 快源保底槽位优先就绪，同时为慢源保留并发配额从第 0 波即并行启动；
                    // 慢源耗尽或未占满配额时，快源自动吃满剩余全部并发槽位。
                    if hasFast && activeFast < fastFloor {
                        let pair = fastQueue[fastCursor]
                        fastCursor += 1
                        return pair
                    }
                    if hasSlow && activeSlow < slowCap {
                        let pair = slowQueue[slowCursor]
                        slowCursor += 1
                        return pair
                    }
                    if hasFast {
                        let pair = fastQueue[fastCursor]
                        fastCursor += 1
                        return pair
                    }
                    return nil
                }

                await withTaskGroup(of: (PureReadScheduledOutcome<Payload>?, Bool).self) { group in
                    func fillSlots() {
                        while !Task.isCancelled, let (item, desc) = nextEligible() {
                            activeTotal += 1
                            if desc.isComplexOrSlow { activeSlow += 1 }
                            group.addTask {
                                if Task.isCancelled {
                                    return (nil, desc.isComplexOrSlow)
                                }
                                let started = Date()
                                let output: (payload: Payload, resultCount: Int, succeeded: Bool)
                                if config.perTaskTimeoutSeconds > 0, let timeoutPayload {
                                    let timeoutSeconds = config.perTaskTimeoutSeconds
                                    let raceResult = await withTaskGroup(of: WatchdogRaceResult<Payload>.self) { raceGroup in
                                        raceGroup.addTask {
                                            let res = await execute(item)
                                            if Task.isCancelled {
                                                return .cancelled
                                            }
                                            return .completed(
                                                payload: res.payload,
                                                resultCount: res.resultCount,
                                                succeeded: res.succeeded
                                            )
                                        }
                                        raceGroup.addTask {
                                            let ns = UInt64(max(1.0, min(timeoutSeconds, 86_400.0) * 1_000_000_000.0))
                                            do {
                                                try await Task.sleep(nanoseconds: ns)
                                                return .timedOut
                                            } catch {
                                                return .cancelled
                                            }
                                        }
                                        guard let first = await raceGroup.next() else {
                                            return WatchdogRaceResult<Payload>.cancelled
                                        }
                                        raceGroup.cancelAll()
                                        return first
                                    }
                                    switch raceResult {
                                    case .completed(let payload, let resultCount, let succeeded):
                                        output = (payload: payload, resultCount: resultCount, succeeded: succeeded)
                                    case .timedOut:
                                        output = (payload: timeoutPayload(item), resultCount: 0, succeeded: false)
                                    case .cancelled:
                                        return (nil, desc.isComplexOrSlow)
                                    }
                                } else {
                                    let res = await execute(item)
                                    if Task.isCancelled {
                                        return (nil, desc.isComplexOrSlow)
                                    }
                                    output = res
                                }
                                if Task.isCancelled {
                                    return (nil, desc.isComplexOrSlow)
                                }
                                let latency = Date().timeIntervalSince(started)
                                let outcome = PureReadScheduledOutcome(
                                    sourceID: desc.sourceID,
                                    payload: output.payload,
                                    resultCount: output.resultCount,
                                    succeeded: output.succeeded,
                                    latencySeconds: latency
                                )
                                return (outcome, desc.isComplexOrSlow)
                            }
                        }
                    }

                    fillSlots()
                    while let (maybeOutcome, wasSlow) = await group.next() {
                        activeTotal = max(0, activeTotal - 1)
                        if wasSlow { activeSlow = max(0, activeSlow - 1) }

                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        guard let outcome = maybeOutcome else {
                            fillSlots()
                            continue
                        }
                        if let telemetryStore {
                            await telemetryStore.record(
                                sourceID: outcome.sourceID,
                                succeeded: outcome.succeeded,
                                latencySeconds: outcome.latencySeconds,
                                resultCount: outcome.resultCount
                            )
                        }
                        continuation.yield(outcome)
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        fillSlots()
                    }
                }

                continuation.finish()
            }

            continuation.onTermination = { _ in
                runner.cancel()
            }
        }
    }
}
