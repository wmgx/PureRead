import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// PureRead 自研带命名空间与 TTL 过期的键值存储引擎（基于 `PureReadSQLitePool` 读写分离）。
public final class PureReadKeyValueEngine: PureReadKeyValueStore, Sendable {
    public static let schemaMigration = PureReadSQLiteMigration(
        version: 2,
        name: "create_pr_kv_store"
    ) { conn in
        try conn.execute("""
            CREATE TABLE IF NOT EXISTS pr_kv_store(
                namespace TEXT NOT NULL,
                key TEXT NOT NULL,
                value BLOB NOT NULL,
                expires_at REAL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (namespace, key)
            );
            CREATE INDEX IF NOT EXISTS idx_pr_kv_store_expires
                ON pr_kv_store(expires_at)
                WHERE expires_at IS NOT NULL;
            """)
    }

    private let pool: PureReadSQLitePool

    public var sqlitePool: PureReadSQLitePool { pool }

    public init(pool: PureReadSQLitePool) {
        self.pool = pool
    }

    public func readValue(forKey key: String, namespace: String) async throws -> Data? {
        let now = Date().timeIntervalSince1970
        return try await pool.read { conn in
            try conn.queryOne(
                """
                SELECT value FROM pr_kv_store
                WHERE namespace = ? AND key = ? AND (expires_at IS NULL OR expires_at > ?)
                """,
                bindings: [.text(namespace), .text(key), .double(now)]
            ) { $0.data(at: 0) }
        }
    }

    public func writeValue(
        _ value: Data?,
        forKey key: String,
        namespace: String,
        expiresAt: Date? = nil
    ) async throws {
        guard let value else {
            try await pool.write { conn in
                try conn.run(
                    "DELETE FROM pr_kv_store WHERE namespace = ? AND key = ?",
                    bindings: [.text(namespace), .text(key)]
                )
            }
            return
        }
        let now = Date().timeIntervalSince1970
        let expiry = expiresAt?.timeIntervalSince1970
        try await pool.write { conn in
            try conn.run(
                """
                INSERT INTO pr_kv_store(namespace, key, value, expires_at, updated_at)
                VALUES(?, ?, ?, ?, ?)
                ON CONFLICT(namespace, key) DO UPDATE SET
                    value = excluded.value,
                    expires_at = excluded.expires_at,
                    updated_at = excluded.updated_at
                """,
                bindings: [
                    .text(namespace),
                    .text(key),
                    .blob(value),
                    .optionalDouble(expiry),
                    .double(now)
                ]
            )
        }
    }

    public func removeNamespace(_ namespace: String) async throws {
        try await pool.write { conn in
            try conn.run("DELETE FROM pr_kv_store WHERE namespace = ?", bindings: [.text(namespace)])
        }
    }

    public func listKeys(namespace: String) async throws -> [String] {
        let now = Date().timeIntervalSince1970
        return try await pool.read { conn in
            try conn.query(
                """
                SELECT key FROM pr_kv_store
                WHERE namespace = ? AND (expires_at IS NULL OR expires_at > ?)
                ORDER BY updated_at DESC
                """,
                bindings: [.text(namespace), .double(now)]
            ) { $0.string(at: 0) }
        }
    }

    @discardableResult
    public func purgeExpired(asOf date: Date = Date()) async throws -> Int {
        let cutoff = date.timeIntervalSince1970
        return try await pool.write { conn in
            try conn.run(
                "DELETE FROM pr_kv_store WHERE expires_at IS NOT NULL AND expires_at <= ?",
                bindings: [.double(cutoff)]
            )
        }
    }
}

/// PureRead 标准存储栈：聚合 1-Writer + N-Reader 连接池、FTS5 引擎与 KV 引擎。
public final class PureReadStorageStack: Sendable {
    public static let defaultMigrations: [PureReadSQLiteMigration] = [
        PureReadFTSStore.schemaMigration,
        PureReadKeyValueEngine.schemaMigration
    ]

    public let pool: PureReadSQLitePool
    public let fts: PureReadFTSStore
    public let kv: PureReadKeyValueEngine

    public init(
        url: URL = PureReadSQLitePool.defaultURL(),
        readerCount: Int = PureReadSQLiteReaderPool.recommendedReaderCount
    ) throws {
        let pool = try PureReadSQLitePool(
            url: url,
            readerCount: readerCount,
            migrations: Self.defaultMigrations
        )
        self.pool = pool
        self.fts = PureReadFTSStore(pool: pool)
        self.kv = PureReadKeyValueEngine(pool: pool)
    }

    public func registerAsDefault() {
        PureReadStorageRegistry.shared.register(engine: pool, ftsStore: fts, keyValueStore: kv)
    }
}
