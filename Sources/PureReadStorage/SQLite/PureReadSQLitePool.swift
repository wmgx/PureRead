import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 数据库声明式迁移单元。
public struct PureReadSQLiteMigration: Sendable {
    public let version: Int32
    public let name: String
    public let apply: @Sendable (PureReadSQLiteConnection) throws -> Void

    public init(
        version: Int32,
        name: String,
        apply: @escaping @Sendable (PureReadSQLiteConnection) throws -> Void
    ) {
        self.version = version
        self.name = name
        self.apply = apply
    }
}

/// 独立可复用的 N-Reader WAL 只读并发连接池：
/// - 持有多条 `SQLITE_OPEN_READONLY` + `PRAGMA query_only = ON` 连接；
/// - 异步借还通过 `CheckedContinuation` 挂起等待，不占用 Swift 协作线程池；
/// - 所有读查询在并发队列上并行执行，不与写连接串行互斥，彻底释放 SQLite WAL 读并发能力。
public final class PureReadSQLiteReaderPool: @unchecked Sendable {
    private struct PoolState {
        var idle: [PureReadSQLiteConnection]
        var all: [PureReadSQLiteConnection]
        var waiters: [CheckedContinuation<PureReadSQLiteConnection, Error>] = []
        var paused = false
        var drainWaiters: [CheckedContinuation<Void, Never>] = []
        var closed = false
    }

    public let url: URL
    public let readerCount: Int
    private let state: LockedBox<PoolState>
    private let executionQueue: DispatchQueue

    public init(
        url: URL,
        readerCount: Int = PureReadSQLiteReaderPool.recommendedReaderCount,
        statementCacheCapacity: Int = 128
    ) throws {
        let count = max(1, min(readerCount, 8))
        self.url = url
        self.readerCount = count
        self.executionQueue = DispatchQueue(
            label: "top.wmgx.pureread.sqlite.readers",
            qos: .userInitiated,
            attributes: .concurrent
        )

        var connections: [PureReadSQLiteConnection] = []
        connections.reserveCapacity(count)
        for _ in 0..<count {
            let conn = try PureReadSQLiteConnection(
                url: url,
                accessMode: .readOnly,
                statementCacheCapacity: statementCacheCapacity,
                cacheSizeKB: 4_000
            )
            connections.append(conn)
        }
        self.state = LockedBox(PoolState(idle: connections, all: connections))
    }

    public static var recommendedReaderCount: Int {
        min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 4)
    }

    /// 异步借用一条只读连接执行查询，执行完立即归还连接池。
    public func read<T: Sendable>(
        _ operation: @escaping @Sendable (PureReadSQLiteConnection) throws -> T
    ) async throws -> T {
        let connection = try await borrowConnection()
        return try await withCheckedThrowingContinuation { continuation in
            executionQueue.async {
                let result = Result { try operation(connection) }
                self.returnConnection(connection)
                continuation.resume(with: result)
            }
        }
    }

    /// 在执行 `VACUUM` 等需要独占锁的操作前暂停借出并等待所有在途读连接归还，同时清理只读语句缓存。
    public func withExclusiveDrain<T: Sendable>(
        _ operation: () async throws -> T
    ) async throws -> T {
        await pauseAndDrain()
        do {
            let result = try await operation()
            resumeAfterDrain()
            return result
        } catch {
            resumeAfterDrain()
            throw error
        }
    }

    /// 聚合全部读连接的预处理语句缓存命中统计。
    public func statementCacheStats() async -> PureReadStatementCacheStats {
        await withCheckedContinuation { continuation in
            executionQueue.async {
                let stats = self.state.withLock { box -> PureReadStatementCacheStats in
                    box.idle.reduce(into: PureReadStatementCacheStats()) { total, conn in
                        let s = conn.statementCacheStats
                        total.hits += s.hits
                        total.misses += s.misses
                        total.cachedCount += s.cachedCount
                    }
                }
                continuation.resume(returning: stats)
            }
        }
    }

    public func close() {
        let waitersToFail: [CheckedContinuation<PureReadSQLiteConnection, Error>] = state.withLock { box in
            box.closed = true
            let pending = box.waiters
            box.waiters.removeAll()
            box.idle.removeAll()
            box.all.removeAll()
            return pending
        }
        for waiter in waitersToFail {
            waiter.resume(throwing: PureReadSQLiteError.poolClosed)
        }
    }

    private func borrowConnection() async throws -> PureReadSQLiteConnection {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            enum Decision {
                case acquired(PureReadSQLiteConnection)
                case queued
                case closed
            }
            let decision: Decision = state.withLock { box in
                if box.closed {
                    return .closed
                }
                if !box.paused, let conn = box.idle.popLast() {
                    return .acquired(conn)
                }
                box.waiters.append(continuation)
                return .queued
            }
            switch decision {
            case .acquired(let conn):
                continuation.resume(returning: conn)
            case .closed:
                continuation.resume(throwing: PureReadSQLiteError.poolClosed)
            case .queued:
                break
            }
        }
    }

    private func returnConnection(_ connection: PureReadSQLiteConnection) {
        enum Action {
            case handoff(CheckedContinuation<PureReadSQLiteConnection, Error>)
            case notifyDrained([CheckedContinuation<Void, Never>])
            case none
        }
        let action: Action = state.withLock { box in
            if box.closed {
                return .none
            }
            if !box.paused, !box.waiters.isEmpty {
                let next = box.waiters.removeFirst()
                return .handoff(next)
            }
            box.idle.append(connection)
            if box.paused, box.idle.count == box.all.count, !box.drainWaiters.isEmpty {
                let waiters = box.drainWaiters
                box.drainWaiters.removeAll()
                return .notifyDrained(waiters)
            }
            return .none
        }
        switch action {
        case .handoff(let waiter):
            waiter.resume(returning: connection)
        case .notifyDrained(let waiters):
            for waiter in waiters {
                waiter.resume()
            }
        case .none:
            break
        }
    }

    private func pauseAndDrain() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let alreadyDrained: Bool = state.withLock { box in
                box.paused = true
                if box.idle.count == box.all.count {
                    return true
                }
                box.drainWaiters.append(continuation)
                return false
            }
            if alreadyDrained {
                continuation.resume()
            }
        }
        state.withLock { box in
            for conn in box.idle {
                conn.clearStatementCache()
            }
        }
    }

    private func resumeAfterDrain() {
        let handoffs: [(CheckedContinuation<PureReadSQLiteConnection, Error>, PureReadSQLiteConnection)] = state.withLock { box in
            box.paused = false
            var pairs: [(CheckedContinuation<PureReadSQLiteConnection, Error>, PureReadSQLiteConnection)] = []
            while !box.waiters.isEmpty, let conn = box.idle.popLast() {
                pairs.append((box.waiters.removeFirst(), conn))
            }
            return pairs
        }
        for (waiter, conn) in handoffs {
            waiter.resume(returning: conn)
        }
    }
}

/// PureRead 自研 1-Writer + N-Reader WAL SQLite 存储引擎：
/// - 写操作在单一串行写队列上执行，自动避免 `SQLITE_BUSY` 写竞争；
/// - 读操作在 N 条独立只读 WAL 连接上并发执行，绝不被后台批量写入阻塞；
/// - 实现 `PureReadStorageEngine`，可直接作为新仓主数据库引擎运行。
public final class PureReadSQLitePool: PureReadStorageEngine, @unchecked Sendable {
    private static let registry = LockedBox<[String: PureReadSQLitePool]>([:])

    public let databaseURL: URL
    public let currentSchemaVersion: Int32
    private let writer: PureReadSQLiteConnection
    private let writerQueue: DispatchQueue
    private let readers: PureReadSQLiteReaderPool

    public static func defaultURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PureRead/pureread.sqlite3")
    }

    public static func shared(
        url: URL = defaultURL(),
        readerCount: Int = PureReadSQLiteReaderPool.recommendedReaderCount,
        migrations: [PureReadSQLiteMigration] = []
    ) throws -> PureReadSQLitePool {
        let key = url.standardizedFileURL.path
        return try registry.withLock { map in
            if let existing = map[key] { return existing }
            let created = try PureReadSQLitePool(
                url: url,
                readerCount: readerCount,
                migrations: migrations
            )
            map[key] = created
            return created
        }
    }

    public static func closeShared(url: URL = defaultURL()) {
        let key = url.standardizedFileURL.path
        let removed = registry.withLock { $0.removeValue(forKey: key) }
        removed?.close()
    }

    public init(
        url: URL,
        readerCount: Int = PureReadSQLiteReaderPool.recommendedReaderCount,
        statementCacheCapacity: Int = 128,
        migrations: [PureReadSQLiteMigration] = []
    ) throws {
        self.databaseURL = url
        self.writerQueue = DispatchQueue(label: "top.wmgx.pureread.sqlite.writer", qos: .userInitiated)
        let writerConnection = try PureReadSQLiteConnection(
            url: url,
            accessMode: .readWrite,
            statementCacheCapacity: statementCacheCapacity,
            cacheSizeKB: 8_000
        )

        let sortedMigrations = migrations.sorted { $0.version < $1.version }
        var version = try writerConnection.userVersion()
        for migration in sortedMigrations where migration.version > version {
            do {
                try writerConnection.transaction(mode: .immediate) { conn in
                    try migration.apply(conn)
                    try conn.setUserVersion(migration.version)
                }
                version = migration.version
            } catch {
                throw PureReadSQLiteError.migrationFailed(
                    version: migration.version,
                    message: error.localizedDescription
                )
            }
        }

        self.writer = writerConnection
        self.currentSchemaVersion = version
        self.readers = try PureReadSQLiteReaderPool(
            url: url,
            readerCount: readerCount,
            statementCacheCapacity: statementCacheCapacity
        )
    }

    public var readerPoolSize: Int {
        readers.readerCount
    }

    /// 并发只读查询（走 N-Reader 连接池，不被写操作阻塞）。
    public func read<T: Sendable>(
        _ operation: @escaping @Sendable (PureReadSQLiteConnection) throws -> T
    ) async throws -> T {
        try await readers.read(operation)
    }

    /// 串行写操作（走单 Writer 连接）。
    @discardableResult
    public func write<T: Sendable>(
        _ operation: @escaping @Sendable (PureReadSQLiteConnection) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            writerQueue.async {
                continuation.resume(with: Result { try operation(self.writer) })
            }
        }
    }

    /// 串行写事务（`BEGIN IMMEDIATE`）。
    public func writeTransaction<T: Sendable>(
        _ operation: @escaping @Sendable (PureReadSQLiteConnection) throws -> T
    ) async throws -> T {
        try await write { conn in
            try conn.transaction(mode: .immediate, operation)
        }
    }

    /// 安全压缩数据库：短暂排空在途读连接 → WAL Checkpoint → VACUUM → 恢复并发读。
    public func compact() async throws {
        try await readers.withExclusiveDrain {
            try await self.write { conn in
                conn.clearStatementCache()
                try conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
                try conn.execute("VACUUM")
            }
        }
    }

    public func healthSnapshot() async throws -> PureReadStorageHealth {
        let fm = FileManager.default
        let dbBytes = (try? fm.attributesOfItem(atPath: databaseURL.path)[.size] as? Int64) ?? 0
        let walBytes = (try? fm.attributesOfItem(atPath: databaseURL.path + "-wal")[.size] as? Int64) ?? 0
        let journalMode: String = try await read { conn in
            (try conn.queryOne("PRAGMA journal_mode") { $0.string(at: 0) }) ?? ""
        }
        return PureReadStorageHealth(
            schemaVersion: currentSchemaVersion,
            walEnabled: journalMode.lowercased() == "wal",
            readerPoolSize: readers.readerCount,
            databaseBytes: dbBytes,
            walBytes: walBytes
        )
    }

    public func statementCacheStats() async -> (writer: PureReadStatementCacheStats, readers: PureReadStatementCacheStats) {
        let writerStats: PureReadStatementCacheStats = await withCheckedContinuation { continuation in
            writerQueue.async {
                continuation.resume(returning: self.writer.statementCacheStats)
            }
        }
        let readerStats = await readers.statementCacheStats()
        return (writerStats, readerStats)
    }

    public func close() {
        readers.close()
    }
}
