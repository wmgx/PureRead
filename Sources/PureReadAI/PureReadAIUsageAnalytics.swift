import Foundation
import PureReadStorage

/// AI 用量统计周期。
public enum PureReadAIAnalyticsPeriod: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case week = "周"
    case month = "月"
    case year = "年"
    case all = "全部"

    public var id: String { rawValue }
}

/// 时间序列 Token 分桶统计条目。
public struct PureReadAITokenBucket: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let promptTokens: Int
    public let completionTokens: Int
    public let cachedTokens: Int
    public let requests: Int
    public let isHighlight: Bool

    public var totalTokens: Int { promptTokens + completionTokens }

    public init(
        id: String,
        label: String,
        promptTokens: Int,
        completionTokens: Int,
        cachedTokens: Int,
        requests: Int,
        isHighlight: Bool
    ) {
        self.id = id
        self.label = label
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.cachedTokens = max(0, cachedTokens)
        self.requests = max(0, requests)
        self.isHighlight = isHighlight
    }
}

/// 按书籍维度的 AI 用量排行条目。
public struct PureReadAIBookUsageEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let bookUrl: String
    public let bookTitle: String
    public let requests: Int
    public let promptTokens: Int
    public let completionTokens: Int
    public let cachedTokens: Int

    public var totalTokens: Int { promptTokens + completionTokens }

    public init(
        id: String,
        bookUrl: String,
        bookTitle: String,
        requests: Int,
        promptTokens: Int,
        completionTokens: Int,
        cachedTokens: Int
    ) {
        self.id = id
        self.bookUrl = bookUrl
        self.bookTitle = bookTitle
        self.requests = max(0, requests)
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.cachedTokens = max(0, cachedTokens)
    }
}

/// 按功能（taskKind）维度的 AI 用量与耗时统计条目。
public struct PureReadAIFeatureUsageEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let taskKind: String
    public let requests: Int
    public let succeededRequests: Int
    public let promptTokens: Int
    public let completionTokens: Int
    public let averageLatencyMs: Int

    public var totalTokens: Int { promptTokens + completionTokens }
    public var successRate: Double {
        requests > 0 ? Double(succeededRequests) / Double(requests) : 0
    }

    public init(
        id: String,
        taskKind: String,
        requests: Int,
        succeededRequests: Int,
        promptTokens: Int,
        completionTokens: Int,
        averageLatencyMs: Int
    ) {
        self.id = id
        self.taskKind = taskKind
        self.requests = max(0, requests)
        self.succeededRequests = max(0, min(requests, succeededRequests))
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.averageLatencyMs = max(0, averageLatencyMs)
    }
}

/// 按模型维度的 AI 用量与性能统计条目。
public struct PureReadAIModelUsageEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let model: String
    public let requests: Int
    public let promptTokens: Int
    public let completionTokens: Int
    public let cachedTokens: Int
    public let averageLatencyMs: Int

    public var totalTokens: Int { promptTokens + completionTokens }

    public init(
        id: String,
        model: String,
        requests: Int,
        promptTokens: Int,
        completionTokens: Int,
        cachedTokens: Int,
        averageLatencyMs: Int
    ) {
        self.id = id
        self.model = model
        self.requests = max(0, requests)
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.cachedTokens = max(0, cachedTokens)
        self.averageLatencyMs = max(0, averageLatencyMs)
    }
}

/// AI 用量多维分析聚合快照（由 SQLite 索引聚合直接生成）。
///
/// 费用估算说明：
/// - `estimatedCacheSavingsYuan` 按 `Double(min(totalCachedTokens, totalPromptTokens)) * inputPricePerM / 1_000_000.0 * cacheDiscountRate` 计算，
///   默认 `cacheDiscountRate = 0.5`（对应 OpenAI 等主流服务商 50% Prompt Cache 折扣，调用底层 `PureReadAIUsageLedgerStore.loadAnalytics` 时可自定义）。
/// - `estimatedCostYuan` 为扣除 Prompt Cache 节省后的净估算费用（当未配置输入/输出单价时返回 `nil`）。
public struct PureReadAIAnalyticsSnapshot: Codable, Hashable, Sendable {
    public let period: PureReadAIAnalyticsPeriod
    public let totalRequests: Int
    public let succeededRequests: Int
    public let totalPromptTokens: Int
    public let totalCompletionTokens: Int
    public let totalCachedTokens: Int
    public let averageLatencyMs: Int
    public let todayTokens: Int
    public let monthTokens: Int
    public let estimatedCostYuan: Double?
    public let estimatedCacheSavingsYuan: Double?
    public let buckets: [PureReadAITokenBucket]
    public let topBooks: [PureReadAIBookUsageEntry]
    public let byFeature: [PureReadAIFeatureUsageEntry]
    public let byModel: [PureReadAIModelUsageEntry]

    public var totalTokens: Int { totalPromptTokens + totalCompletionTokens }
    public var successRate: Double {
        totalRequests > 0 ? Double(succeededRequests) / Double(totalRequests) : 0
    }
    public var cacheHitRate: Double {
        totalPromptTokens > 0 ? min(1.0, Double(totalCachedTokens) / Double(totalPromptTokens)) : 0
    }

    public init(
        period: PureReadAIAnalyticsPeriod,
        totalRequests: Int,
        succeededRequests: Int,
        totalPromptTokens: Int,
        totalCompletionTokens: Int,
        totalCachedTokens: Int,
        averageLatencyMs: Int,
        todayTokens: Int,
        monthTokens: Int,
        estimatedCostYuan: Double?,
        estimatedCacheSavingsYuan: Double?,
        buckets: [PureReadAITokenBucket],
        topBooks: [PureReadAIBookUsageEntry],
        byFeature: [PureReadAIFeatureUsageEntry],
        byModel: [PureReadAIModelUsageEntry]
    ) {
        self.period = period
        self.totalRequests = max(0, totalRequests)
        self.succeededRequests = max(0, min(totalRequests, succeededRequests))
        self.totalPromptTokens = max(0, totalPromptTokens)
        self.totalCompletionTokens = max(0, totalCompletionTokens)
        self.totalCachedTokens = max(0, totalCachedTokens)
        self.averageLatencyMs = max(0, averageLatencyMs)
        self.todayTokens = max(0, todayTokens)
        self.monthTokens = max(0, monthTokens)
        self.estimatedCostYuan = estimatedCostYuan.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.estimatedCacheSavingsYuan = estimatedCacheSavingsYuan.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.buckets = buckets
        self.topBooks = topBooks
        self.byFeature = byFeature
        self.byModel = byModel
    }

    public static func empty(period: PureReadAIAnalyticsPeriod) -> PureReadAIAnalyticsSnapshot {
        PureReadAIAnalyticsSnapshot(
            period: period,
            totalRequests: 0,
            succeededRequests: 0,
            totalPromptTokens: 0,
            totalCompletionTokens: 0,
            totalCachedTokens: 0,
            averageLatencyMs: 0,
            todayTokens: 0,
            monthTokens: 0,
            estimatedCostYuan: nil,
            estimatedCacheSavingsYuan: nil,
            buckets: [],
            topBooks: [],
            byFeature: [],
            byModel: []
        )
    }

    /// 统一费用与 Prompt Cache 节省估算（严格校验单价有限且非负，避免 `NaN` / `Inf`）。
    public static func estimateCostYuan(
        promptTokens: Int,
        completionTokens: Int,
        cachedTokens: Int = 0,
        inputPricePerM: Double,
        outputPricePerM: Double,
        cacheDiscountRate: Double = PureReadAIUsageLedgerStore.defaultCacheDiscountRate
    ) -> (costYuan: Double?, cacheSavingsYuan: Double?) {
        PureReadAIUsageLedgerStore.estimateCostYuan(
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            cachedTokens: cachedTokens,
            inputPricePerM: inputPricePerM,
            outputPricePerM: outputPricePerM,
            cacheDiscountRate: cacheDiscountRate
        )
    }

    /// 导出结构化 CSV 用量报告（包含总览、时间趋势、模型分布、功能分布与书籍排行）。
    public func buildCSVReport() -> String {
        var lines: [String] = []
        lines.append("section,key,label,requests,succeeded,prompt_tokens,completion_tokens,cached_tokens,total_tokens,avg_latency_ms,extra")

        let costStr = estimatedCostYuan.map { String(format: "%.4f", $0) } ?? ""
        let saveStr = estimatedCacheSavingsYuan.map { String(format: "%.4f", $0) } ?? ""
        lines.append([
            "summary",
            csvEscape(period.rawValue),
            csvEscape("周期汇总"),
            "\(totalRequests)",
            "\(succeededRequests)",
            "\(totalPromptTokens)",
            "\(totalCompletionTokens)",
            "\(totalCachedTokens)",
            "\(totalTokens)",
            "\(averageLatencyMs)",
            csvEscape("today=\(todayTokens);month=\(monthTokens);cost_cny=\(costStr);cache_savings_cny=\(saveStr)")
        ].joined(separator: ","))

        for bucket in buckets {
            lines.append([
                "bucket",
                csvEscape(bucket.id),
                csvEscape(bucket.label),
                "\(bucket.requests)",
                "",
                "\(bucket.promptTokens)",
                "\(bucket.completionTokens)",
                "\(bucket.cachedTokens)",
                "\(bucket.totalTokens)",
                "",
                bucket.isHighlight ? "highlight" : ""
            ].joined(separator: ","))
        }

        for item in byModel {
            lines.append([
                "model",
                csvEscape(item.id),
                csvEscape(item.model),
                "\(item.requests)",
                "",
                "\(item.promptTokens)",
                "\(item.completionTokens)",
                "\(item.cachedTokens)",
                "\(item.totalTokens)",
                "\(item.averageLatencyMs)",
                ""
            ].joined(separator: ","))
        }

        for item in byFeature {
            lines.append([
                "feature",
                csvEscape(item.id),
                csvEscape(item.taskKind),
                "\(item.requests)",
                "\(item.succeededRequests)",
                "\(item.promptTokens)",
                "\(item.completionTokens)",
                "",
                "\(item.totalTokens)",
                "\(item.averageLatencyMs)",
                String(format: "success_rate=%.4f", item.successRate)
            ].joined(separator: ","))
        }

        for item in topBooks {
            lines.append([
                "book",
                csvEscape(item.bookUrl),
                csvEscape(item.bookTitle),
                "\(item.requests)",
                "",
                "\(item.promptTokens)",
                "\(item.completionTokens)",
                "\(item.cachedTokens)",
                "\(item.totalTokens)",
                "",
                ""
            ].joined(separator: ","))
        }

        return lines.joined(separator: "\n")
    }

    /// 生成便于分享或复制的中文纯文本用量摘要。
    public func buildTextSummary() -> String {
        var lines: [String] = []
        lines.append("【PureRead AI 用量报告 · \(period.rawValue)】")
        let successPct = String(format: "%.1f%%", successRate * 100.0)
        lines.append("请求次数：\(totalRequests) 次（成功 \(succeededRequests) 次，成功率 \(successPct)）")
        lines.append("Token 消耗：共 \(totalTokens)（输入 \(totalPromptTokens) / 输出 \(totalCompletionTokens) / 缓存命中 \(totalCachedTokens)）")
        lines.append("平均耗时：\(averageLatencyMs) ms｜今日：\(todayTokens)｜本月：\(monthTokens)")
        if let cost = estimatedCostYuan {
            if let savings = estimatedCacheSavingsYuan, savings > 0 {
                lines.append(String(format: "估算费用：约 ¥%.4f（Prompt Cache 节省约 ¥%.4f）", cost, savings))
            } else {
                lines.append(String(format: "估算费用：约 ¥%.4f", cost))
            }
        }
        if !byModel.isEmpty {
            lines.append("")
            lines.append("模型分布：")
            for item in byModel.prefix(5) {
                lines.append("- \(item.model)：\(item.totalTokens) token（\(item.requests) 次，均耗时 \(item.averageLatencyMs) ms）")
            }
        }
        if !byFeature.isEmpty {
            lines.append("")
            lines.append("功能分布：")
            for item in byFeature.prefix(5) {
                lines.append("- \(item.taskKind)：\(item.totalTokens) token（\(item.requests) 次）")
            }
        }
        if !topBooks.isEmpty {
            lines.append("")
            lines.append("热门伴读书籍：")
            for item in topBooks.prefix(5) {
                lines.append("- 《\(item.bookTitle)》：\(item.totalTokens) token（\(item.requests) 次）")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return value
    }
}

/// 基于 `PureReadSQLitePool` 的索引化 AI 用量账本存储与高速聚合引擎：
/// - 懒初始化 `pr_ai_usage_ledger` 表及 4 条覆盖索引；
/// - 首次访问时自动幂等迁移旧 KV 账本（`ai_companion / usage_ledger`）并在提交成功后清空旧 Blob，彻底解除 500 条截断上限；
/// - 所有统计维度均由 SQLite `SUM` / `COUNT` / `AVG` / `GROUP BY` 在只读连接池上并发计算，10,000+ 记录毫秒级出数。
public actor PureReadAIUsageLedgerStore {
    public static let defaultCacheDiscountRate: Double = 0.5

    private static let schemaSQL = """
        CREATE TABLE IF NOT EXISTS pr_ai_usage_ledger (
            id TEXT PRIMARY KEY,
            timestamp REAL NOT NULL,
            model TEXT NOT NULL,
            task_kind TEXT NOT NULL,
            prompt_tokens INTEGER NOT NULL,
            completion_tokens INTEGER NOT NULL,
            cached_tokens INTEGER NOT NULL DEFAULT 0,
            latency_ms INTEGER NOT NULL,
            succeeded INTEGER NOT NULL,
            book_url TEXT,
            book_title TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_pr_ai_usage_ledger_timestamp
            ON pr_ai_usage_ledger(timestamp DESC);
        CREATE INDEX IF NOT EXISTS idx_pr_ai_usage_ledger_book_url
            ON pr_ai_usage_ledger(book_url);
        CREATE INDEX IF NOT EXISTS idx_pr_ai_usage_ledger_model
            ON pr_ai_usage_ledger(model);
        CREATE INDEX IF NOT EXISTS idx_pr_ai_usage_ledger_task_kind
            ON pr_ai_usage_ledger(task_kind);
        """

    private static let insertSQL = """
        INSERT OR IGNORE INTO pr_ai_usage_ledger (
            id, timestamp, model, task_kind,
            prompt_tokens, completion_tokens, cached_tokens,
            latency_ms, succeeded, book_url, book_title
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

    private let pool: PureReadSQLitePool
    private let kvStore: PureReadKeyValueEngine
    private let legacyNamespace: String
    private let legacyKey: String
    private let decoder = JSONDecoder()
    private var isReady = false
    private var readyTask: Task<Void, Error>?
    internal private(set) var initializationCount = 0
    internal private(set) var migrationExecutionCount = 0

    /// 统一费用与 Prompt Cache 节省估算入口：
    /// 严格校验 `inputPricePerM` 与 `outputPricePerM` 为有限非负数，任一单价为 `NaN` / `±Inf` / 负数时均拒绝估算并返回 `(nil, nil)`。
    public static func estimateCostYuan(
        promptTokens: Int,
        completionTokens: Int,
        cachedTokens: Int = 0,
        inputPricePerM: Double,
        outputPricePerM: Double,
        cacheDiscountRate: Double = PureReadAIUsageLedgerStore.defaultCacheDiscountRate
    ) -> (costYuan: Double?, cacheSavingsYuan: Double?) {
        guard inputPricePerM.isFinite, inputPricePerM >= 0,
              outputPricePerM.isFinite, outputPricePerM >= 0 else {
            return (nil, nil)
        }
        guard inputPricePerM > 0 || outputPricePerM > 0 else {
            return (nil, nil)
        }

        let safePrompt = max(0, promptTokens)
        let safeCompletion = max(0, completionTokens)
        let effectiveCached = max(0, min(cachedTokens, safePrompt))
        let safeDiscount = cacheDiscountRate.isFinite
            ? max(0.0, min(1.0, cacheDiscountRate))
            : defaultCacheDiscountRate

        let cacheSavingsYuan: Double?
        if inputPricePerM > 0 {
            let savings = (Double(effectiveCached) / 1_000_000.0) * inputPricePerM * safeDiscount
            guard savings.isFinite else { return (nil, nil) }
            cacheSavingsYuan = max(0.0, savings)
        } else {
            cacheSavingsYuan = nil
        }

        let grossCost = (Double(safePrompt) / 1_000_000.0) * inputPricePerM
            + (Double(safeCompletion) / 1_000_000.0) * outputPricePerM
        let netCost = max(0.0, grossCost - (cacheSavingsYuan ?? 0.0))
        guard grossCost.isFinite, netCost.isFinite else {
            return (nil, nil)
        }
        return (costYuan: netCost, cacheSavingsYuan: cacheSavingsYuan)
    }

    public init(
        kvStore: PureReadKeyValueEngine,
        legacyNamespace: String = "ai_companion",
        legacyKey: String = "usage_ledger"
    ) {
        self.pool = kvStore.sqlitePool
        self.kvStore = kvStore
        self.legacyNamespace = legacyNamespace
        self.legacyKey = legacyKey
    }

    /// 懒创建表与索引，并执行一次幂等的旧 KV 账本迁移（单飞模式，避免并发冷启动重复迁移）。
    private func ensureReady() async throws {
        if isReady { return }
        if let existing = readyTask {
            try await existing.value
            return
        }
        let task = Task<Void, Error> {
            do {
                self.initializationCount += 1
                try await self.pool.write { conn in
                    try conn.execute(Self.schemaSQL)
                }
                try await self.migrateLegacyKVIfNeeded()
                self.isReady = true
                self.readyTask = nil
            } catch {
                self.readyTask = nil
                throw error
            }
        }
        readyTask = task
        try await task.value
    }

    private func migrateLegacyKVIfNeeded() async throws {
        guard let data = try await kvStore.readValue(forKey: legacyKey, namespace: legacyNamespace),
              !data.isEmpty else {
            return
        }
        guard let legacyRecords = try? decoder.decode([PureReadAIUsageRecord].self, from: data) else {
            return
        }
        migrationExecutionCount += 1
        if !legacyRecords.isEmpty {
            let rows = legacyRecords.map(Self.bindings(for:))
            try await pool.writeTransaction { conn in
                try conn.runBatch(Self.insertSQL, rows: rows)
            }
        }
        try await kvStore.writeValue(nil, forKey: legacyKey, namespace: legacyNamespace)
    }

    public func insert(_ record: PureReadAIUsageRecord) async throws {
        try await ensureReady()
        let values = Self.bindings(for: record)
        try await pool.write { conn in
            try conn.run(Self.insertSQL, bindings: values)
        }
    }

    public func insertBatch(_ records: [PureReadAIUsageRecord]) async throws {
        try await ensureReady()
        guard !records.isEmpty else { return }
        let rows = records.map(Self.bindings(for:))
        try await pool.writeTransaction { conn in
            try conn.runBatch(Self.insertSQL, rows: rows)
        }
    }

    public func loadRecords(limit: Int = 500) async throws -> [PureReadAIUsageRecord] {
        try await ensureReady()
        if limit == 0 { return [] }
        return try await pool.read { conn in
            let sql: String
            let bindings: [PureReadSQLiteValue]
            if limit > 0 {
                sql = """
                    SELECT id, timestamp, model, task_kind,
                           prompt_tokens, completion_tokens, cached_tokens,
                           latency_ms, succeeded, book_url, book_title
                    FROM pr_ai_usage_ledger
                    ORDER BY timestamp DESC
                    LIMIT ?
                    """
                bindings = [.int(limit)]
            } else {
                sql = """
                    SELECT id, timestamp, model, task_kind,
                           prompt_tokens, completion_tokens, cached_tokens,
                           latency_ms, succeeded, book_url, book_title
                    FROM pr_ai_usage_ledger
                    ORDER BY timestamp DESC
                    """
                bindings = []
            }
            return try conn.query(sql, bindings: bindings) { row in
                PureReadAIUsageRecord(
                    id: UUID(uuidString: row.string(at: 0)) ?? UUID(),
                    timestamp: Date(timeIntervalSince1970: row.double(at: 1)),
                    model: row.string(at: 2),
                    taskKind: row.string(at: 3),
                    promptTokens: row.int(at: 4),
                    completionTokens: row.int(at: 5),
                    latencyMs: row.int(at: 7),
                    succeeded: row.bool(at: 8),
                    cachedTokens: row.int(at: 6),
                    bookUrl: row.optionalString(at: 9),
                    bookTitle: row.optionalString(at: 10)
                )
            }
        }
    }

    public func clear() async throws {
        try await ensureReady()
        try await pool.write { conn in
            try conn.run("DELETE FROM pr_ai_usage_ledger")
        }
    }

    /// 供预算熔断护栏快速读取今日与本月 Token 总消耗（走时间戳索引，不受 500 条限制）。
    public func todayAndMonthTokens(
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> (today: Int, month: Int) {
        try await ensureReady()
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now.addingTimeInterval(86_400)
        let monthComponents = calendar.dateComponents([.year, .month], from: now)
        let startOfMonth = calendar.date(from: monthComponents) ?? startOfToday
        let startOfNextMonth = calendar.date(byAdding: .month, value: 1, to: startOfMonth) ?? startOfTomorrow

        let t0 = startOfToday.timeIntervalSince1970
        let t1 = startOfTomorrow.timeIntervalSince1970
        let m0 = startOfMonth.timeIntervalSince1970
        let m1 = startOfNextMonth.timeIntervalSince1970
        let minBound = min(t0, m0)
        let maxBound = max(t1, m1)

        return try await pool.read { conn in
            let row = try conn.queryOne(
                """
                SELECT
                    COALESCE(SUM(CASE WHEN timestamp >= ? AND timestamp < ? THEN prompt_tokens + completion_tokens ELSE 0 END), 0),
                    COALESCE(SUM(CASE WHEN timestamp >= ? AND timestamp < ? THEN prompt_tokens + completion_tokens ELSE 0 END), 0)
                FROM pr_ai_usage_ledger
                WHERE timestamp >= ? AND timestamp < ?
                """,
                bindings: [.double(t0), .double(t1), .double(m0), .double(m1), .double(minBound), .double(maxBound)]
            ) { r in
                (r.int(at: 0), r.int(at: 1))
            }
            return (today: row?.0 ?? 0, month: row?.1 ?? 0)
        }
    }

    /// 使用 SQL 索引聚合计算多维 AI 用量分析快照。
    /// - Parameters:
    ///   - period: 统计周期（`.week` 最近 7 天 / `.month` 最近 30 天 / `.year` 最近 12 个月 / `.all` 全部历史）。
    ///   - inputPricePerM: 每百万输入 Token 单价（元），`<= 0` 表示不估算。
    ///   - outputPricePerM: 每百万输出 Token 单价（元），`<= 0` 表示不估算。
    ///   - cacheDiscountRate: Prompt Cache 命中折扣节省比例（默认 `0.5`，即缓存输入按原价 5 折计费、节省 50%）。
    ///   - now: 统计参考时刻。
    ///   - calendar: 时间分桶所用的日历（默认 `.current`）。
    public func loadAnalytics(
        period: PureReadAIAnalyticsPeriod,
        inputPricePerM: Double = 0,
        outputPricePerM: Double = 0,
        cacheDiscountRate: Double = PureReadAIUsageLedgerStore.defaultCacheDiscountRate,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> PureReadAIAnalyticsSnapshot {
        try await ensureReady()

        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now.addingTimeInterval(86_400)
        let monthComponents = calendar.dateComponents([.year, .month], from: now)
        let startOfMonth = calendar.date(from: monthComponents) ?? startOfToday
        let startOfNextMonth = calendar.date(byAdding: .month, value: 1, to: startOfMonth) ?? startOfTomorrow

        let todayStartTs = startOfToday.timeIntervalSince1970
        let tomorrowStartTs = startOfTomorrow.timeIntervalSince1970
        let monthStartTs = startOfMonth.timeIntervalSince1970
        let nextMonthStartTs = startOfNextMonth.timeIntervalSince1970

        let plan = Self.buildBucketPlan(
            period: period,
            startOfToday: startOfToday,
            startOfTomorrow: startOfTomorrow,
            startOfMonth: startOfMonth,
            startOfNextMonth: startOfNextMonth,
            calendar: calendar
        )
        let currentMonthId = Self.monthKey(for: startOfMonth, calendar: calendar)

        return try await pool.read { conn in
            let whereClause: String
            let periodBindings: [PureReadSQLiteValue]
            if let range = plan.range {
                whereClause = "WHERE timestamp >= ? AND timestamp < ?"
                periodBindings = [.double(range.start), .double(range.end)]
            } else {
                whereClause = ""
                periodBindings = []
            }

            // 1. 周期核心总览
            let overview = try conn.queryOne(
                """
                SELECT
                    COUNT(*),
                    COALESCE(SUM(CASE WHEN succeeded != 0 THEN 1 ELSE 0 END), 0),
                    COALESCE(SUM(prompt_tokens), 0),
                    COALESCE(SUM(completion_tokens), 0),
                    COALESCE(SUM(cached_tokens), 0),
                    COALESCE(CAST(ROUND(AVG(latency_ms)) AS INTEGER), 0)
                FROM pr_ai_usage_ledger
                \(whereClause)
                """,
                bindings: periodBindings
            ) { row in
                (
                    totalRequests: row.int(at: 0),
                    succeededRequests: row.int(at: 1),
                    totalPromptTokens: row.int(at: 2),
                    totalCompletionTokens: row.int(at: 3),
                    totalCachedTokens: row.int(at: 4),
                    averageLatencyMs: row.int(at: 5)
                )
            } ?? (
                totalRequests: 0,
                succeededRequests: 0,
                totalPromptTokens: 0,
                totalCompletionTokens: 0,
                totalCachedTokens: 0,
                averageLatencyMs: 0
            )

            // 2. 今日 / 本月消耗（单次索引扫描）
            let minTM = min(todayStartTs, monthStartTs)
            let maxTM = max(tomorrowStartTs, nextMonthStartTs)
            let todayMonth = try conn.queryOne(
                """
                SELECT
                    COALESCE(SUM(CASE WHEN timestamp >= ? AND timestamp < ? THEN prompt_tokens + completion_tokens ELSE 0 END), 0),
                    COALESCE(SUM(CASE WHEN timestamp >= ? AND timestamp < ? THEN prompt_tokens + completion_tokens ELSE 0 END), 0)
                FROM pr_ai_usage_ledger
                WHERE timestamp >= ? AND timestamp < ?
                """,
                bindings: [
                    .double(todayStartTs), .double(tomorrowStartTs),
                    .double(monthStartTs), .double(nextMonthStartTs),
                    .double(minTM), .double(maxTM)
                ]
            ) { row in
                (today: row.int(at: 0), month: row.int(at: 1))
            } ?? (today: 0, month: 0)

            // 3. 时间序列分桶聚合
            let buckets: [PureReadAITokenBucket]
            if let range = plan.range, !plan.specs.isEmpty {
                var caseClauses: [String] = []
                var bucketBindings: [PureReadSQLiteValue] = []
                if plan.specs.count > 1 {
                    for idx in stride(from: plan.specs.count - 1, through: 1, by: -1) {
                        caseClauses.append("WHEN timestamp >= ? THEN \(idx)")
                        bucketBindings.append(.double(plan.specs[idx].startTs))
                    }
                }
                let bucketExpr = caseClauses.isEmpty
                    ? "0"
                    : "CASE \(caseClauses.joined(separator: " ")) ELSE 0 END"
                bucketBindings.append(.double(range.start))
                bucketBindings.append(.double(range.end))

                let rows = try conn.query(
                    """
                    SELECT
                        \(bucketExpr) AS bucket_idx,
                        COUNT(*) AS reqs,
                        COALESCE(SUM(prompt_tokens), 0) AS p_tok,
                        COALESCE(SUM(completion_tokens), 0) AS c_tok,
                        COALESCE(SUM(cached_tokens), 0) AS cache_tok
                    FROM pr_ai_usage_ledger
                    WHERE timestamp >= ? AND timestamp < ?
                    GROUP BY bucket_idx
                    """,
                    bindings: bucketBindings
                ) { row in
                    (
                        idx: row.int(at: 0),
                        reqs: row.int(at: 1),
                        prompt: row.int(at: 2),
                        completion: row.int(at: 3),
                        cached: row.int(at: 4)
                    )
                }

                var byIdx: [Int: (reqs: Int, prompt: Int, completion: Int, cached: Int)] = [:]
                for r in rows {
                    byIdx[r.idx] = (r.reqs, r.prompt, r.completion, r.cached)
                }

                buckets = plan.specs.enumerated().map { idx, spec in
                    let agg = byIdx[idx] ?? (reqs: 0, prompt: 0, completion: 0, cached: 0)
                    return PureReadAITokenBucket(
                        id: spec.id,
                        label: spec.label,
                        promptTokens: agg.prompt,
                        completionTokens: agg.completion,
                        cachedTokens: agg.cached,
                        requests: agg.reqs,
                        isHighlight: spec.isHighlight
                    )
                }
            } else {
                // `.all`: 过滤非法/非有限时间戳后，按 15 分钟槽预聚合并在 Swift 中按目标本地日历准确汇总自然月
                // （避免 `NULL` / `Inf` / `<= 0` 时间戳生成空桶键，且兼容跨 DST 时区的历史月份边界）
                let slotRows = try conn.query(
                    """
                    SELECT
                        CAST(timestamp / 900 AS INTEGER) AS quarter_hour,
                        COUNT(*) AS reqs,
                        COALESCE(SUM(prompt_tokens), 0) AS p_tok,
                        COALESCE(SUM(completion_tokens), 0) AS c_tok,
                        COALESCE(SUM(cached_tokens), 0) AS cache_tok
                    FROM pr_ai_usage_ledger
                    WHERE timestamp IS NOT NULL
                      AND timestamp > 0
                      AND timestamp < 253402300800
                      AND typeof(timestamp) IN ('real', 'integer')
                    GROUP BY quarter_hour
                    """
                ) { row in
                    (
                        quarterHour: row.int(at: 0),
                        reqs: row.int(at: 1),
                        prompt: row.int(at: 2),
                        completion: row.int(at: 3),
                        cached: row.int(at: 4)
                    )
                }

                var monthAgg: [String: (reqs: Int, prompt: Int, completion: Int, cached: Int)] = [:]
                for row in slotRows {
                    let ts = Double(row.quarterHour) * 900.0
                    guard ts.isFinite, ts >= 0 else { continue }
                    let key = Self.monthKey(for: Date(timeIntervalSince1970: ts), calendar: calendar)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { continue }
                    var cur = monthAgg[key] ?? (reqs: 0, prompt: 0, completion: 0, cached: 0)
                    cur.reqs += row.reqs
                    cur.prompt += row.prompt
                    cur.completion += row.completion
                    cur.cached += row.cached
                    monthAgg[key] = cur
                }

                let sortedKeys = monthAgg.keys.filter { !$0.isEmpty }.sorted()
                let hasCurrentMonth = !currentMonthId.isEmpty && monthAgg[currentMonthId] != nil
                let peakKey = sortedKeys.max { lhs, rhs in
                    let l = monthAgg[lhs]!
                    let r = monthAgg[rhs]!
                    return (l.prompt + l.completion) < (r.prompt + r.completion)
                }
                buckets = sortedKeys.compactMap { key in
                    guard let agg = monthAgg[key] else { return nil }
                    let isHighlighted = hasCurrentMonth ? (key == currentMonthId) : (key == peakKey)
                    return PureReadAITokenBucket(
                        id: key,
                        label: key,
                        promptTokens: agg.prompt,
                        completionTokens: agg.completion,
                        cachedTokens: agg.cached,
                        requests: agg.reqs,
                        isHighlight: isHighlighted
                    )
                }
            }

            // 4. 热门书籍排行（Top 20）
            let bookWhere: String
            if whereClause.isEmpty {
                bookWhere = "WHERE (NULLIF(TRIM(book_url), '') IS NOT NULL OR NULLIF(TRIM(book_title), '') IS NOT NULL)"
            } else {
                bookWhere = "\(whereClause) AND (NULLIF(TRIM(book_url), '') IS NOT NULL OR NULLIF(TRIM(book_title), '') IS NOT NULL)"
            }
            let topBooks = try conn.query(
                """
                SELECT
                    COALESCE(NULLIF(TRIM(book_url), ''), NULLIF(TRIM(book_title), '')) AS book_key,
                    COALESCE(MAX(NULLIF(TRIM(book_title), '')), MAX(NULLIF(TRIM(book_url), '')), '未知书籍') AS resolved_title,
                    COUNT(*) AS reqs,
                    COALESCE(SUM(prompt_tokens), 0) AS p_tok,
                    COALESCE(SUM(completion_tokens), 0) AS c_tok,
                    COALESCE(SUM(cached_tokens), 0) AS cache_tok
                FROM pr_ai_usage_ledger
                \(bookWhere)
                GROUP BY book_key
                ORDER BY (p_tok + c_tok) DESC, reqs DESC, book_key ASC
                LIMIT 20
                """,
                bindings: periodBindings
            ) { row in
                let key = row.string(at: 0)
                return PureReadAIBookUsageEntry(
                    id: key,
                    bookUrl: key,
                    bookTitle: row.string(at: 1),
                    requests: row.int(at: 2),
                    promptTokens: row.int(at: 3),
                    completionTokens: row.int(at: 4),
                    cachedTokens: row.int(at: 5)
                )
            }

            // 5. 按功能分布
            let byFeature = try conn.query(
                """
                SELECT
                    task_kind,
                    COUNT(*) AS reqs,
                    COALESCE(SUM(CASE WHEN succeeded != 0 THEN 1 ELSE 0 END), 0) AS ok_reqs,
                    COALESCE(SUM(prompt_tokens), 0) AS p_tok,
                    COALESCE(SUM(completion_tokens), 0) AS c_tok,
                    COALESCE(CAST(ROUND(AVG(latency_ms)) AS INTEGER), 0) AS avg_lat
                FROM pr_ai_usage_ledger
                \(whereClause)
                GROUP BY task_kind
                ORDER BY (p_tok + c_tok) DESC, reqs DESC, task_kind ASC
                """,
                bindings: periodBindings
            ) { row in
                let kind = row.string(at: 0)
                return PureReadAIFeatureUsageEntry(
                    id: kind,
                    taskKind: kind,
                    requests: row.int(at: 1),
                    succeededRequests: row.int(at: 2),
                    promptTokens: row.int(at: 3),
                    completionTokens: row.int(at: 4),
                    averageLatencyMs: row.int(at: 5)
                )
            }

            // 6. 按模型分布
            let byModel = try conn.query(
                """
                SELECT
                    model,
                    COUNT(*) AS reqs,
                    COALESCE(SUM(prompt_tokens), 0) AS p_tok,
                    COALESCE(SUM(completion_tokens), 0) AS c_tok,
                    COALESCE(SUM(cached_tokens), 0) AS cache_tok,
                    COALESCE(CAST(ROUND(AVG(latency_ms)) AS INTEGER), 0) AS avg_lat
                FROM pr_ai_usage_ledger
                \(whereClause)
                GROUP BY model
                ORDER BY (p_tok + c_tok) DESC, reqs DESC, model ASC
                """,
                bindings: periodBindings
            ) { row in
                let modelName = row.string(at: 0)
                return PureReadAIModelUsageEntry(
                    id: modelName,
                    model: modelName,
                    requests: row.int(at: 1),
                    promptTokens: row.int(at: 2),
                    completionTokens: row.int(at: 3),
                    cachedTokens: row.int(at: 4),
                    averageLatencyMs: row.int(at: 5)
                )
            }

            // 7. 费用与 Prompt Cache 节省估算（统一入口，严格拦截非有限与负单价）
            let costEstimate = Self.estimateCostYuan(
                promptTokens: overview.totalPromptTokens,
                completionTokens: overview.totalCompletionTokens,
                cachedTokens: overview.totalCachedTokens,
                inputPricePerM: inputPricePerM,
                outputPricePerM: outputPricePerM,
                cacheDiscountRate: cacheDiscountRate
            )
            let estimatedCostYuan = costEstimate.costYuan
            let cacheSavingsYuan = costEstimate.cacheSavingsYuan

            return PureReadAIAnalyticsSnapshot(
                period: period,
                totalRequests: overview.totalRequests,
                succeededRequests: overview.succeededRequests,
                totalPromptTokens: overview.totalPromptTokens,
                totalCompletionTokens: overview.totalCompletionTokens,
                totalCachedTokens: overview.totalCachedTokens,
                averageLatencyMs: overview.averageLatencyMs,
                todayTokens: todayMonth.today,
                monthTokens: todayMonth.month,
                estimatedCostYuan: estimatedCostYuan,
                estimatedCacheSavingsYuan: cacheSavingsYuan,
                buckets: buckets,
                topBooks: topBooks,
                byFeature: byFeature,
                byModel: byModel
            )
        }
    }

    // MARK: - 内部辅助

    private struct BucketSpec: Sendable {
        let id: String
        let label: String
        let startTs: Double
        let isHighlight: Bool
    }

    private struct BucketPlan: Sendable {
        let range: (start: Double, end: Double)?
        let specs: [BucketSpec]
    }

    private static func bindings(for record: PureReadAIUsageRecord) -> [PureReadSQLiteValue] {
        let rawTs = record.timestamp.timeIntervalSince1970
        let safeTs = rawTs.isFinite ? rawTs : 0
        return [
            .text(record.id.uuidString),
            .double(safeTs),
            .text(record.model),
            .text(record.taskKind),
            .int(record.promptTokens),
            .int(record.completionTokens),
            .int(record.cachedTokens),
            .int(record.latencyMs),
            .bool(record.succeeded),
            .optionalText(record.bookUrl),
            .optionalText(record.bookTitle)
        ]
    }

    private static func buildBucketPlan(
        period: PureReadAIAnalyticsPeriod,
        startOfToday: Date,
        startOfTomorrow: Date,
        startOfMonth: Date,
        startOfNextMonth: Date,
        calendar: Calendar
    ) -> BucketPlan {
        let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

        switch period {
        case .week:
            var specs: [BucketSpec] = []
            specs.reserveCapacity(7)
            for offset in (-6)...0 {
                let day = calendar.date(byAdding: .day, value: offset, to: startOfToday) ?? startOfToday
                let weekday = calendar.component(.weekday, from: day) // 1 = Sun ... 7 = Sat
                let label = weekdayNames[max(0, min(6, weekday - 1))]
                specs.append(BucketSpec(
                    id: dayKey(for: day, calendar: calendar),
                    label: label,
                    startTs: day.timeIntervalSince1970,
                    isHighlight: offset == 0
                ))
            }
            let start = specs.first?.startTs ?? startOfToday.timeIntervalSince1970
            return BucketPlan(range: (start, startOfTomorrow.timeIntervalSince1970), specs: specs)

        case .month:
            var specs: [BucketSpec] = []
            specs.reserveCapacity(30)
            for offset in (-29)...0 {
                let day = calendar.date(byAdding: .day, value: offset, to: startOfToday) ?? startOfToday
                let m = calendar.component(.month, from: day)
                let d = calendar.component(.day, from: day)
                specs.append(BucketSpec(
                    id: dayKey(for: day, calendar: calendar),
                    label: "\(m)/\(d)",
                    startTs: day.timeIntervalSince1970,
                    isHighlight: offset == 0
                ))
            }
            let start = specs.first?.startTs ?? startOfToday.timeIntervalSince1970
            return BucketPlan(range: (start, startOfTomorrow.timeIntervalSince1970), specs: specs)

        case .year:
            var specs: [BucketSpec] = []
            specs.reserveCapacity(12)
            for offset in (-11)...0 {
                let month = calendar.date(byAdding: .month, value: offset, to: startOfMonth) ?? startOfMonth
                let m = calendar.component(.month, from: month)
                specs.append(BucketSpec(
                    id: monthKey(for: month, calendar: calendar),
                    label: "\(m)月",
                    startTs: month.timeIntervalSince1970,
                    isHighlight: offset == 0
                ))
            }
            let start = specs.first?.startTs ?? startOfMonth.timeIntervalSince1970
            return BucketPlan(range: (start, startOfNextMonth.timeIntervalSince1970), specs: specs)

        case .all:
            return BucketPlan(range: nil, specs: [])
        }
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func monthKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        guard let year = c.year, let month = c.month, year > 0, (1...12).contains(month) else {
            return ""
        }
        return String(format: "%04d-%02d", year, month)
    }
}

extension PureReadAIService {
    /// 加载指定周期的多维 AI 用量分析快照（基于 SQLite 索引聚合）。
    public func loadAnalytics(
        period: PureReadAIAnalyticsPeriod,
        inputPricePerM: Double = 0,
        outputPricePerM: Double = 0,
        now: Date = Date()
    ) async -> PureReadAIAnalyticsSnapshot {
        (try? await usageLedger.loadAnalytics(
            period: period,
            inputPricePerM: inputPricePerM,
            outputPricePerM: outputPricePerM,
            now: now
        )) ?? .empty(period: period)
    }
}
