import Foundation
import SQLite3

/// SQLite 事务模式。
public enum PureReadSQLiteTransactionMode: String, Sendable {
    case deferred = "DEFERRED"
    case immediate = "IMMEDIATE"
}

/// 预处理语句缓存统计指标。
public struct PureReadStatementCacheStats: Equatable, Sendable {
    public var hits: Int
    public var misses: Int
    public var cachedCount: Int

    public init(hits: Int = 0, misses: Int = 0, cachedCount: Int = 0) {
        self.hits = hits
        self.misses = misses
        self.cachedCount = cachedCount
    }
}

/// 单连接 SQLite RAII 封装：
/// - 内置有界 LRU `sqlite3_stmt` 预处理语句缓存，消除高频查询的重复 `sqlite3_prepare_v2` 开销；
/// - 严格在 `deinit` 时先 finalize 全部缓存语句再关闭句柄，杜绝句柄泄漏；
/// - 由 `PureReadSQLitePool` / `PureReadSQLiteReaderPool` 负责串行所有权调度，不跨线程共享。
public final class PureReadSQLiteConnection: @unchecked Sendable {
    public enum AccessMode: Sendable {
        case readWrite
        case readOnly
    }

    public let url: URL
    public let accessMode: AccessMode
    private let handle: OpaquePointer
    private let statementCacheCapacity: Int
    private var statementCache: [String: OpaquePointer] = [:]
    private var statementLRUOrder: [String] = []
    private var cacheHits = 0
    private var cacheMisses = 0
    private var transactionDepth = 0

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(
        url: URL,
        accessMode: AccessMode,
        statementCacheCapacity: Int = 128,
        busyTimeoutMilliseconds: Int32 = 5_000,
        cacheSizeKB: Int = 4_000
    ) throws {
        self.url = url
        self.accessMode = accessMode
        self.statementCacheCapacity = max(0, statementCacheCapacity)

        if accessMode == .readWrite {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }

        var db: OpaquePointer?
        let flags: Int32
        switch accessMode {
        case .readWrite:
            flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
        case .readOnly:
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        }

        let openCode = sqlite3_open_v2(url.path, &db, flags, nil)
        guard openCode == SQLITE_OK, let opened = db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库文件"
            if let db { sqlite3_close_v2(db) }
            throw PureReadSQLiteError.openFailed(code: openCode, message: message)
        }
        self.handle = opened
        sqlite3_busy_timeout(opened, max(100, busyTimeoutMilliseconds))

        do {
            try execute("PRAGMA foreign_keys = ON")
            try execute("PRAGMA temp_store = MEMORY")
            try execute("PRAGMA cache_size = -\(max(512, cacheSizeKB))")
            switch accessMode {
            case .readWrite:
                try execute("PRAGMA journal_mode = WAL")
                try execute("PRAGMA synchronous = NORMAL")
            case .readOnly:
                try execute("PRAGMA query_only = ON")
            }
        } catch {
            clearStatementCache()
            sqlite3_close_v2(opened)
            throw error
        }
    }

    deinit {
        clearStatementCache()
        sqlite3_close_v2(handle)
    }

    public var statementCacheStats: PureReadStatementCacheStats {
        PureReadStatementCacheStats(
            hits: cacheHits,
            misses: cacheMisses,
            cachedCount: statementCache.count
        )
    }

    public var changesCount: Int {
        Int(sqlite3_changes(handle))
    }

    public var lastInsertRowID: Int64 {
        sqlite3_last_insert_rowid(handle)
    }

    public func userVersion() throws -> Int32 {
        let version: Int64? = try queryOne("PRAGMA user_version") { $0.int64(at: 0) }
        return Int32(version ?? 0)
    }

    public func setUserVersion(_ version: Int32) throws {
        try execute("PRAGMA user_version = \(version)")
    }

    /// 执行无绑定的多语句 DDL / PRAGMA 脚本。
    public func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard code == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? currentErrorMessage()
            if let errorMessage { sqlite3_free(errorMessage) }
            throw PureReadSQLiteError.executeFailed(code: code, message: message)
        }
    }

    /// 执行 INSERT / UPDATE / DELETE（命中连接内 LRU 预处理语句缓存）。
    @discardableResult
    public func run(_ sql: String, bindings: [PureReadSQLiteValue] = []) throws -> Int {
        try withPreparedStatement(sql) { statement in
            try bind(bindings, to: statement)
            let code = sqlite3_step(statement)
            guard code == SQLITE_DONE || code == SQLITE_ROW else {
                throw PureReadSQLiteError.stepFailed(code: code, message: currentErrorMessage())
            }
            return Int(sqlite3_changes(handle))
        }
    }

    /// 执行批量同构 DML，只做一次语句查找并在循环中复用绑定。
    public func runBatch(_ sql: String, rows: [[PureReadSQLiteValue]]) throws {
        guard !rows.isEmpty else { return }
        try withPreparedStatement(sql) { statement in
            for values in rows {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                try bind(values, to: statement)
                let code = sqlite3_step(statement)
                guard code == SQLITE_DONE || code == SQLITE_ROW else {
                    throw PureReadSQLiteError.stepFailed(code: code, message: currentErrorMessage())
                }
            }
        }
    }

    /// 执行 SELECT 并流式映射每一行。
    public func query<T>(
        _ sql: String,
        bindings: [PureReadSQLiteValue] = [],
        map: (PureReadSQLiteRow) throws -> T
    ) throws -> [T] {
        try withPreparedStatement(sql) { statement in
            try bind(bindings, to: statement)
            var results: [T] = []
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE {
                    return results
                }
                guard code == SQLITE_ROW else {
                    throw PureReadSQLiteError.stepFailed(code: code, message: currentErrorMessage())
                }
                results.append(try map(PureReadSQLiteRow(statement: statement)))
            }
        }
    }

    /// 执行 SELECT 并返回首行结果。
    public func queryOne<T>(
        _ sql: String,
        bindings: [PureReadSQLiteValue] = [],
        map: (PureReadSQLiteRow) throws -> T
    ) throws -> T? {
        try withPreparedStatement(sql) { statement in
            try bind(bindings, to: statement)
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE {
                return nil
            }
            guard code == SQLITE_ROW else {
                throw PureReadSQLiteError.stepFailed(code: code, message: currentErrorMessage())
            }
            return try map(PureReadSQLiteRow(statement: statement))
        }
    }

    /// 事务包装：支持顶层 `BEGIN IMMEDIATE/DEFERRED` 与嵌套 `SAVEPOINT`。
    public func transaction<T>(
        mode: PureReadSQLiteTransactionMode = .immediate,
        _ body: (PureReadSQLiteConnection) throws -> T
    ) throws -> T {
        if transactionDepth == 0 {
            try execute("BEGIN \(mode.rawValue) TRANSACTION")
            transactionDepth = 1
            do {
                let result = try body(self)
                try execute("COMMIT TRANSACTION")
                transactionDepth = 0
                return result
            } catch {
                try? execute("ROLLBACK TRANSACTION")
                transactionDepth = 0
                throw error
            }
        } else {
            let savepoint = "pr_sp_\(transactionDepth)"
            try execute("SAVEPOINT \(savepoint)")
            transactionDepth += 1
            do {
                let result = try body(self)
                try execute("RELEASE SAVEPOINT \(savepoint)")
                transactionDepth -= 1
                return result
            } catch {
                try? execute("ROLLBACK TO SAVEPOINT \(savepoint)")
                try? execute("RELEASE SAVEPOINT \(savepoint)")
                transactionDepth -= 1
                throw error
            }
        }
    }

    public func clearStatementCache() {
        for statement in statementCache.values {
            sqlite3_finalize(statement)
        }
        statementCache.removeAll(keepingCapacity: false)
        statementLRUOrder.removeAll(keepingCapacity: false)
    }

    private func withPreparedStatement<T>(
        _ sql: String,
        body: (OpaquePointer) throws -> T
    ) throws -> T {
        let (statement, cached) = try borrowStatement(for: sql)
        defer {
            if cached {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            } else {
                sqlite3_finalize(statement)
            }
        }
        return try body(statement)
    }

    private func borrowStatement(for sql: String) throws -> (OpaquePointer, Bool) {
        if statementCacheCapacity > 0, let existing = statementCache[sql] {
            cacheHits += 1
            if let idx = statementLRUOrder.firstIndex(of: sql), idx != statementLRUOrder.count - 1 {
                statementLRUOrder.remove(at: idx)
                statementLRUOrder.append(sql)
            }
            sqlite3_reset(existing)
            sqlite3_clear_bindings(existing)
            return (existing, true)
        }

        cacheMisses += 1
        var prepared: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &prepared, nil)
        guard code == SQLITE_OK, let statement = prepared else {
            throw PureReadSQLiteError.prepareFailed(code: code, message: currentErrorMessage(), sql: sql)
        }

        guard statementCacheCapacity > 0 else {
            return (statement, false)
        }

        if statementCache.count >= statementCacheCapacity, let evictedSQL = statementLRUOrder.first {
            statementLRUOrder.removeFirst()
            if let evictedStmt = statementCache.removeValue(forKey: evictedSQL) {
                sqlite3_finalize(evictedStmt)
            }
        }
        statementCache[sql] = statement
        statementLRUOrder.append(sql)
        return (statement, true)
    }

    private func bind(_ values: [PureReadSQLiteValue], to statement: OpaquePointer) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .null:
                code = sqlite3_bind_null(statement, index)
            case .int64(let number):
                code = sqlite3_bind_int64(statement, index, number)
            case .double(let number):
                code = sqlite3_bind_double(statement, index, number)
            case .text(let string):
                code = sqlite3_bind_text(statement, index, string, -1, Self.sqliteTransient)
            case .blob(let data):
                if data.isEmpty {
                    code = sqlite3_bind_blob(statement, index, nil, 0, Self.sqliteTransient)
                } else {
                    code = data.withUnsafeBytes { rawBuffer in
                        sqlite3_bind_blob(
                            statement,
                            index,
                            rawBuffer.baseAddress,
                            Int32(data.count),
                            Self.sqliteTransient
                        )
                    }
                }
            }
            guard code == SQLITE_OK else {
                throw PureReadSQLiteError.bindFailed(code: code, message: currentErrorMessage())
            }
        }
    }

    private func currentErrorMessage() -> String {
        String(cString: sqlite3_errmsg(handle))
    }
}
