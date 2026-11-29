import Foundation

/// 单个书源的实时遥测画像（为 Phase 2.3 自适应搜书调度器准备数据结构）。
public struct PureReadSourceTelemetry: Codable, Equatable, Sendable {
    public var sourceID: String
    public var ewmaLatencySeconds: Double
    public var successCount: Int
    public var failureCount: Int
    public var consecutiveFailures: Int
    public var lastSuccessAt: Date?
    public var lastFailureAt: Date?
    public var lastResultCount: Int

    public init(
        sourceID: String,
        ewmaLatencySeconds: Double = 0,
        successCount: Int = 0,
        failureCount: Int = 0,
        consecutiveFailures: Int = 0,
        lastSuccessAt: Date? = nil,
        lastFailureAt: Date? = nil,
        lastResultCount: Int = 0
    ) {
        self.sourceID = sourceID
        self.ewmaLatencySeconds = ewmaLatencySeconds
        self.successCount = successCount
        self.failureCount = failureCount
        self.consecutiveFailures = consecutiveFailures
        self.lastSuccessAt = lastSuccessAt
        self.lastFailureAt = lastFailureAt
        self.lastResultCount = lastResultCount
    }

    public var totalRequests: Int {
        successCount + failureCount
    }

    public var successRate: Double {
        guard totalRequests > 0 else { return 0.5 }
        return Double(successCount) / Double(totalRequests)
    }

    /// 以指数加权移动平均更新单次请求遥测数据。
    public mutating func record(
        succeeded: Bool,
        latencySeconds: Double,
        resultCount: Int,
        now: Date = Date(),
        alpha: Double = 0.3
    ) {
        let clampedLatency = max(0.01, min(latencySeconds, 60))
        if ewmaLatencySeconds <= 0 {
            ewmaLatencySeconds = clampedLatency
        } else {
            ewmaLatencySeconds = alpha * clampedLatency + (1 - alpha) * ewmaLatencySeconds
        }
        if succeeded {
            successCount += 1
            consecutiveFailures = 0
            lastSuccessAt = now
            lastResultCount = resultCount
        } else {
            failureCount += 1
            consecutiveFailures += 1
            lastFailureAt = now
        }
    }
}

/// 书源自适应调度评分策略协议。
public protocol PureReadSourceScoringPolicy: Sendable {
    func priorityScore(
        for sourceID: String,
        telemetry: PureReadSourceTelemetry?,
        isPreferred: Bool,
        qualityBonus: Int,
        now: Date
    ) -> Double
}

/// 默认自适应调度评分器：综合用户偏好、近期成功率、EWMA 响应延迟与连续失败冷却惩罚。
public struct PureReadDefaultSourceScoringPolicy: PureReadSourceScoringPolicy, Sendable {
    public var failureCooldownSeconds: TimeInterval

    public init(failureCooldownSeconds: TimeInterval = 300) {
        self.failureCooldownSeconds = failureCooldownSeconds
    }

    public func priorityScore(
        for sourceID: String,
        telemetry: PureReadSourceTelemetry?,
        isPreferred: Bool,
        qualityBonus: Int = 0,
        now: Date = Date()
    ) -> Double {
        var score: Double = isPreferred ? 1_000.0 : 500.0
        score += Double(max(-100, min(100, qualityBonus))) * 1.5
        guard let telemetry else { return score }

        if let lastFailure = telemetry.lastFailureAt,
           telemetry.consecutiveFailures > 0,
           now.timeIntervalSince(lastFailure) < failureCooldownSeconds {
            let penalty = min(400.0, Double(telemetry.consecutiveFailures) * 90.0)
            score -= penalty
        }

        if telemetry.consecutiveFailures >= 5 {
            let zombiePenalty = min(450.0, Double(telemetry.consecutiveFailures - 4) * 75.0)
            score -= zombiePenalty
        }

        score += (telemetry.successRate - 0.5) * 200.0

        if telemetry.ewmaLatencySeconds > 0 {
            let latencyPenalty = min(150.0, telemetry.ewmaLatencySeconds * 18.0)
            score -= latencyPenalty
        }

        if let lastSuccess = telemetry.lastSuccessAt,
           now.timeIntervalSince(lastSuccess) < 7 * 86_400,
           telemetry.lastResultCount > 0 {
            score += 60.0
        }

        return score
    }
}

/// 书源遥测持久化/读取协议。
public protocol PureReadSearchTelemetryStore: Sendable {
    func telemetry(for sourceID: String) async -> PureReadSourceTelemetry?
    func allTelemetry() async -> [String: PureReadSourceTelemetry]
    func record(sourceID: String, succeeded: Bool, latencySeconds: Double, resultCount: Int, now: Date) async
}
