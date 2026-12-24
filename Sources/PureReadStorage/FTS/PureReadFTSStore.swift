import CryptoKit
import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// PureRead 读写分离 FTS5 全文检索存储实现：
/// - 写路径：内存防抖队列攒批 → 单 Writer 事务提交，避免频繁小事务抖动；
/// - 读路径：无待刷批次时直奔 WAL Reader 并发连接池，支持防剧透章节上限与 BM25 相关性排序。
public final class PureReadFTSStore: PureReadFTSIndexStore, @unchecked Sendable {
    public struct PendingEntry: Sendable {
        public var bookUrl: String
        public var chapterUrl: String
        public var chapterIndex: Int
        public var title: String
        public var content: String

        public init(
            bookUrl: String,
            chapterUrl: String,
            chapterIndex: Int,
            title: String,
            content: String
        ) {
            self.bookUrl = bookUrl
            self.chapterUrl = chapterUrl
            self.chapterIndex = chapterIndex
            self.title = title
            self.content = content
        }
    }

    public static let schemaMigration = PureReadSQLiteMigration(
        version: 1,
        name: "create_pr_chapter_fts"
    ) { conn in
        try conn.execute("""
            CREATE VIRTUAL TABLE IF NOT EXISTS pr_chapter_fts USING fts5(
                book_key,
                title,
                tokens,
                content='',
                tokenize='unicode61'
            );
            CREATE TABLE IF NOT EXISTS pr_chapter_fts_meta(
                book_url TEXT NOT NULL,
                chapter_url TEXT NOT NULL,
                chapter_index INTEGER NOT NULL,
                fts_rowid INTEGER NOT NULL,
                title_tokens TEXT NOT NULL,
                body_tokens TEXT NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (book_url, chapter_url)
            );
            CREATE INDEX IF NOT EXISTS idx_pr_fts_meta_book_chapter
                ON pr_chapter_fts_meta(book_url, chapter_index);
            CREATE INDEX IF NOT EXISTS idx_pr_fts_meta_rowid
                ON pr_chapter_fts_meta(fts_rowid);
            """)
    }

    private struct QueueState {
        var entries: [String: PendingEntry] = [:]
        var scheduledFlush: (id: UUID, task: Task<Void, Never>)?
        var isFlushing = false
    }

    private let pool: PureReadSQLitePool
    private let batchThreshold: Int
    private let flushDelayNanoseconds: UInt64
    private let queueState = LockedBox(QueueState())
    private var fingerprintsReady = false // 只在数据库写队列访问

    public init(
        pool: PureReadSQLitePool,
        batchThreshold: Int = 25,
        flushDelayNanoseconds: UInt64 = 400_000_000
    ) {
        self.pool = pool
        self.batchThreshold = max(1, batchThreshold)
        self.flushDelayNanoseconds = flushDelayNanoseconds
    }

    public func indexChapterContent(
        bookUrl: String,
        chapterUrl: String,
        chapterIndex: Int,
        title: String,
        content: String
    ) async throws {
        let key = "\(bookUrl)\u{001F}\(chapterUrl)"
        let entry = PendingEntry(
            bookUrl: bookUrl,
            chapterUrl: chapterUrl,
            chapterIndex: chapterIndex,
            title: title,
            content: content
        )
        let shouldFlushImmediately: Bool = queueState.withLock { state in
            state.entries[key] = entry
            if state.entries.count >= batchThreshold {
                state.scheduledFlush?.task.cancel()
                state.scheduledFlush = nil
                return true
            }
            if state.scheduledFlush == nil {
                let id = UUID()
                let task = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: self?.flushDelayNanoseconds ?? 400_000_000)
                    guard !Task.isCancelled else { return }
                    try? await self?.flushPendingIndexes(scheduledFor: id)
                }
                state.scheduledFlush = (id, task)
            }
            return false
        }
        if shouldFlushImmediately {
            try await flushPendingIndexes()
        }
    }

    public func flushPendingIndexes() async throws {
        try await flushPendingIndexes(scheduledFor: nil)
    }

    private func flushPendingIndexes(scheduledFor id: UUID?) async throws {
        guard id != nil || queueState.withLock({ !$0.entries.isEmpty || $0.isFlushing }) else { return }
        try await pool.write { conn in
            let drained: [PendingEntry] = self.queueState.withLock { state in
                if let id {
                    guard state.scheduledFlush?.id == id else { return [] }
                } else {
                    state.scheduledFlush?.task.cancel()
                }
                state.scheduledFlush = nil
                guard !state.entries.isEmpty else { return [] }
                let values = Array(state.entries.values)
                state.entries.removeAll(keepingCapacity: true)
                state.isFlushing = true
                return values
            }
            guard !drained.isEmpty else { return }
            defer { self.queueState.withLock { $0.isFlushing = false } }

            try self.ensureFingerprintTable(on: conn)
            try conn.transaction { conn in
                for entry in drained {
                    try Self.updateIndex(for: entry, on: conn)
                }
            }
        }
    }

    private static func updateIndex(for entry: PendingEntry, on conn: PureReadSQLiteConnection) throws {
        let fingerprint = fingerprint(entry)
        let key: [PureReadSQLiteValue] = [.text(entry.bookUrl), .text(entry.chapterUrl)]
        let known = try conn.queryOne(
            """
            SELECT f.digest FROM pr_chapter_fts_fingerprints f
            JOIN pr_chapter_fts_meta m USING (book_url, chapter_url)
            WHERE f.book_url = ? AND f.chapter_url = ? AND f.indexed_at = m.updated_at
            """,
            bindings: key
        ) { $0.data(at: 0) }
        if known == fingerprint { return }

        let titleTokens = PureReadFTSTokenizer.tokenizeForIndex(entry.title)
        let bodyTokens = PureReadFTSTokenizer.tokenizeForIndex(entry.content)
        let indexedAt: Double
        let existing = try conn.queryOne(
            "SELECT fts_rowid, title_tokens, body_tokens, chapter_index, updated_at FROM pr_chapter_fts_meta WHERE book_url = ? AND chapter_url = ?",
            bindings: key
        ) { row in
            (rowID: row.int64(at: 0), title: row.string(at: 1), body: row.string(at: 2),
             chapterIndex: row.int(at: 3), updatedAt: row.double(at: 4))
        }
        if let existing, existing.title.utf8.elementsEqual(titleTokens.utf8),
           existing.body.utf8.elementsEqual(bodyTokens.utf8),
           existing.chapterIndex == entry.chapterIndex {
            indexedAt = existing.updatedAt
        } else {
            let bookKey = PureReadFTSTokenizer.bookScopeToken(for: entry.bookUrl)
            if let existing {
                try conn.run(
                    "INSERT INTO pr_chapter_fts(pr_chapter_fts, rowid, book_key, title, tokens) VALUES('delete', ?, ?, ?, ?)",
                    bindings: [.int64(existing.rowID), .text(bookKey), .text(existing.title), .text(existing.body)]
                )
            }

            try conn.run(
                "INSERT INTO pr_chapter_fts(book_key, title, tokens) VALUES(?, ?, ?)",
                bindings: [.text(bookKey), .text(titleTokens), .text(bodyTokens)]
            )
            let rowID = conn.lastInsertRowID
            indexedAt = Date().timeIntervalSince1970
            try conn.run(
                """
                INSERT INTO pr_chapter_fts_meta(
                    book_url, chapter_url, chapter_index, fts_rowid, title_tokens, body_tokens, updated_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(book_url, chapter_url) DO UPDATE SET
                    chapter_index = excluded.chapter_index,
                    fts_rowid = excluded.fts_rowid,
                    title_tokens = excluded.title_tokens,
                    body_tokens = excluded.body_tokens,
                    updated_at = excluded.updated_at
                """,
                bindings: key + [.int(entry.chapterIndex), .int64(rowID), .text(titleTokens), .text(bodyTokens), .double(indexedAt)]
            )
        }
        try conn.run(
            """
            INSERT INTO pr_chapter_fts_fingerprints(book_url, chapter_url, digest, indexed_at) VALUES(?, ?, ?, ?)
            ON CONFLICT(book_url, chapter_url) DO UPDATE SET digest = excluded.digest, indexed_at = excluded.indexed_at
            """,
            bindings: key + [.blob(fingerprint), .double(indexedAt)]
        )
    }

    private static func fingerprint(_ entry: PendingEntry) -> Data {
        var hash = SHA256()
        hash.update(data: Data("\(PureReadFTSTokenizer.currentTokenizerVersion):\(entry.chapterIndex):\(entry.title.utf8.count):".utf8))
        var title = entry.title
        var content = entry.content
        title.withUTF8 { hash.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        content.withUTF8 { hash.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        return Data(hash.finalize())
    }

    private func ensureFingerprintTable(on conn: PureReadSQLiteConnection) throws {
        guard !fingerprintsReady else { return }
        try conn.execute("""
            CREATE TABLE IF NOT EXISTS pr_chapter_fts_fingerprints(
                book_url TEXT NOT NULL,
                chapter_url TEXT NOT NULL,
                digest BLOB NOT NULL,
                indexed_at REAL NOT NULL,
                PRIMARY KEY (book_url, chapter_url)
            ) WITHOUT ROWID
            """)
        fingerprintsReady = true
    }

    public func searchChapterURLs(
        bookUrl: String,
        query: String,
        limit: Int = 500,
        maxChapterIndex: Int? = nil,
        orderByRelevance: Bool = false
    ) async throws -> [String] {
        try await flushPendingIndexes()
        guard let matchExpression = PureReadFTSTokenizer.buildMatchExpression(for: query) else {
            return []
        }

        let bookKey = PureReadFTSTokenizer.bookScopeToken(for: bookUrl)
        let scopedQuery = "book_key:\"\(bookKey)\" AND ({title tokens} : (\(matchExpression)))"
        let clampedLimit = max(1, limit)

        return try await pool.read { conn in
            let ceilingClause = maxChapterIndex != nil ? "AND m.chapter_index <= ?" : ""
            let orderClause = orderByRelevance
                ? "ORDER BY bm25(pr_chapter_fts) ASC, m.chapter_index DESC"
                : "ORDER BY m.chapter_index ASC"
            let sql = """
                SELECT m.chapter_url
                FROM pr_chapter_fts
                INNER JOIN pr_chapter_fts_meta m ON m.fts_rowid = pr_chapter_fts.rowid
                WHERE m.book_url = ? AND pr_chapter_fts MATCH ? \(ceilingClause)
                \(orderClause)
                LIMIT ?
                """
            var bindings: [PureReadSQLiteValue] = [.text(bookUrl), .text(scopedQuery)]
            if let maxChapterIndex {
                bindings.append(.int(maxChapterIndex))
            }
            bindings.append(.int(clampedLimit))
            return try conn.query(sql, bindings: bindings) { $0.string(at: 0) }
        }
    }

    public func removeIndexes(forBookUrl bookUrl: String) async throws {
        queueState.withLock { state in
            let prefix = "\(bookUrl)\u{001F}"
            state.entries = state.entries.filter { !$0.key.hasPrefix(prefix) }
            if state.entries.isEmpty {
                state.scheduledFlush?.task.cancel()
                state.scheduledFlush = nil
            }
        }
        let bookKey = PureReadFTSTokenizer.bookScopeToken(for: bookUrl)
        try await pool.write { conn in
            try self.ensureFingerprintTable(on: conn)
            try conn.transaction { conn in
                let existing = try conn.query(
                    "SELECT fts_rowid, title_tokens, body_tokens FROM pr_chapter_fts_meta WHERE book_url = ?",
                    bindings: [.text(bookUrl)]
                ) { row in
                    (row.int64(at: 0), row.string(at: 1), row.string(at: 2))
                }
                for item in existing {
                    try conn.run(
                        "INSERT INTO pr_chapter_fts(pr_chapter_fts, rowid, book_key, title, tokens) VALUES('delete', ?, ?, ?, ?)",
                        bindings: [.int64(item.0), .text(bookKey), .text(item.1), .text(item.2)]
                    )
                }
                try conn.run("DELETE FROM pr_chapter_fts_meta WHERE book_url = ?", bindings: [.text(bookUrl)])
                try conn.run("DELETE FROM pr_chapter_fts_fingerprints WHERE book_url = ?", bindings: [.text(bookUrl)])
            }
        }
    }
}
