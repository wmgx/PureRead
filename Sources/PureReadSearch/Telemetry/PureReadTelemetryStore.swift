import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// PureRead 自研书源搜索遥测库（实现 `PureReadSearchTelemetryStore`）：
/// - 记录各书源 EWMA 延迟、成功率、连续失败数与结果量；
/// - 防抖异步持久化到 `PureReadKeyValueStore`（零 `UserDefaults` 膨胀），自动裁剪保留最近活跃的 1,024 条画像。
public actor PureReadTelemetryStore: PureReadSearchTelemetryStore {
    private static let kvNamespace = "pureread.search.telemetry.v1"
    private static let kvKey = "source_profiles"

    private var profiles: [String: PureReadSourceTelemetry] = [:]
    private var hydrated = false
    private var pendingFlushTask: Task<Void, Never>?
    private let backingStore: (any PureReadKeyValueStore)?
    private let maxEntries: Int
    private let flushDelayNanoseconds: UInt64

    public init(
        backingStore: (any PureReadKeyValueStore)? = nil,
        maxEntries: Int = 1_024,
        flushDelayNanoseconds: UInt64 = 800_000_000
    ) {
        self.backingStore = backingStore
        self.maxEntries = max(32, maxEntries)
        self.flushDelayNanoseconds = flushDelayNanoseconds
    }

    public func telemetry(for sourceID: String) async -> PureReadSourceTelemetry? {
        await hydrateIfNeeded()
        return profiles[sourceID]
    }

    public func allTelemetry() async -> [String: PureReadSourceTelemetry] {
        await hydrateIfNeeded()
        return profiles
    }

    public func record(
        sourceID: String,
        succeeded: Bool,
        latencySeconds: Double,
        resultCount: Int,
        now: Date = Date()
    ) async {
        await hydrateIfNeeded()
        var entry = profiles[sourceID] ?? PureReadSourceTelemetry(sourceID: sourceID)
        entry.record(succeeded: succeeded, latencySeconds: latencySeconds, resultCount: resultCount, now: now)
        profiles[sourceID] = entry
        scheduleFlushIfNeeded()
    }

    /// 结合 `PureReadSourceScoringPolicy` 对候选书源执行稳定降序打分排序。
    public func ranked<Item: Sendable>(
        _ items: [Item],
        id: @Sendable (Item) -> String,
        preferred: Set<String> = [],
        qualityBonus: @Sendable (Item) -> Int = { _ in 0 },
        policy: any PureReadSourceScoringPolicy = PureReadDefaultSourceScoringPolicy(),
        now: Date = Date()
    ) async -> [Item] {
        await hydrateIfNeeded()
        let scored = items.enumerated().map { index, item -> (index: Int, score: Double, item: Item) in
            let sid = id(item)
            let score = policy.priorityScore(
                for: sid,
                telemetry: profiles[sid],
                isPreferred: preferred.contains(sid),
                qualityBonus: qualityBonus(item),
                now: now
            )
            return (index, score, item)
        }
        return scored.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.0001 {
                return lhs.score > rhs.score
            }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    public func flush() async {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        guard let backingStore else { return }
        if profiles.count > maxEntries {
            let trimmed = profiles.values.sorted { lhs, rhs in
                let lhsDate = max(lhs.lastSuccessAt ?? .distantPast, lhs.lastFailureAt ?? .distantPast)
                let rhsDate = max(rhs.lastSuccessAt ?? .distantPast, rhs.lastFailureAt ?? .distantPast)
                return lhsDate > rhsDate
            }.prefix(maxEntries)
            profiles = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.sourceID, $0) })
        }
        if let data = try? JSONEncoder().encode(profiles) {
            try? await backingStore.writeValue(data, forKey: Self.kvKey, namespace: Self.kvNamespace, expiresAt: nil)
        }
    }

    private func hydrateIfNeeded() async {
        guard !hydrated else { return }
        hydrated = true
        guard let backingStore,
              let data = try? await backingStore.readValue(forKey: Self.kvKey, namespace: Self.kvNamespace),
              let decoded = try? JSONDecoder().decode([String: PureReadSourceTelemetry].self, from: data) else {
            return
        }
        profiles = decoded
    }

    private func scheduleFlushIfNeeded() {
        guard backingStore != nil, pendingFlushTask == nil else { return }
        let delay = flushDelayNanoseconds
        pendingFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }
}
