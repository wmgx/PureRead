import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadStorage
import PureReadModels
#endif

/// PureRead 原生结构化 WAL 读写分离主库（1 Writer + N Concurrent Readers + LRU 预处理语句缓存）。
public final class PureReadLibraryStore: Sendable {
    public static let schemaMigrations: [PureReadSQLiteMigration] = [
        PureReadFTSStore.schemaMigration,
        PureReadKeyValueEngine.schemaMigration,
        PureReadSQLiteMigration(version: 3, name: "create_pr_library_tables") { conn in
            try conn.execute("""
                CREATE TABLE IF NOT EXISTS pr_books(
                    book_url TEXT PRIMARY KEY NOT NULL,
                    origin TEXT NOT NULL,
                    name TEXT NOT NULL,
                    author TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    group_mask INTEGER NOT NULL DEFAULT 0,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    is_pinned INTEGER NOT NULL DEFAULT 0,
                    is_private INTEGER NOT NULL DEFAULT 0,
                    current_chapter_index INTEGER NOT NULL DEFAULT 0,
                    current_chapter_position INTEGER NOT NULL DEFAULT 0,
                    current_chapter_title TEXT,
                    last_read_at REAL,
                    payload BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_pr_books_last_read
                    ON pr_books(is_private, is_pinned DESC, last_read_at DESC, sort_order ASC);

                CREATE TABLE IF NOT EXISTS pr_chapters(
                    book_url TEXT NOT NULL,
                    chapter_index INTEGER NOT NULL,
                    chapter_url TEXT NOT NULL,
                    title TEXT NOT NULL,
                    is_volume INTEGER NOT NULL DEFAULT 0,
                    is_read INTEGER NOT NULL DEFAULT 0,
                    is_downloaded INTEGER NOT NULL DEFAULT 0,
                    payload BLOB NOT NULL,
                    PRIMARY KEY (book_url, chapter_index)
                );
                CREATE INDEX IF NOT EXISTS idx_pr_chapters_book_url
                    ON pr_chapters(book_url, chapter_index);

                CREATE TABLE IF NOT EXISTS pr_book_sources(
                    source_url TEXT PRIMARY KEY NOT NULL,
                    source_name TEXT NOT NULL,
                    source_group TEXT,
                    enabled INTEGER NOT NULL DEFAULT 1,
                    custom_order INTEGER NOT NULL DEFAULT 0,
                    weight INTEGER NOT NULL DEFAULT 0,
                    payload BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_pr_sources_enabled_order
                    ON pr_book_sources(enabled DESC, custom_order ASC, source_name ASC);

                CREATE TABLE IF NOT EXISTS pr_bookmarks(
                    id TEXT PRIMARY KEY NOT NULL,
                    book_url TEXT NOT NULL,
                    chapter_index INTEGER NOT NULL,
                    created_at REAL NOT NULL,
                    payload BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_pr_bookmarks_book
                    ON pr_bookmarks(book_url, chapter_index ASC, created_at DESC);

                CREATE TABLE IF NOT EXISTS pr_replace_rules(
                    id INTEGER PRIMARY KEY NOT NULL,
                    is_enabled INTEGER NOT NULL DEFAULT 1,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    payload BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_pr_replace_rules_order
                    ON pr_replace_rules(sort_order ASC, id ASC);
                """)
        },
        PureReadSQLiteMigration(version: 4, name: "create_pr_source_subscriptions") { conn in
            try conn.execute("""
                CREATE TABLE IF NOT EXISTS pr_source_subscriptions(
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    url TEXT NOT NULL UNIQUE,
                    enabled INTEGER NOT NULL DEFAULT 1,
                    sync_interval TEXT NOT NULL DEFAULT 'daily',
                    wifi_only INTEGER NOT NULL DEFAULT 1,
                    auto_enable_new INTEGER NOT NULL DEFAULT 1,
                    removed_policy TEXT NOT NULL DEFAULT 'disable',
                    etag TEXT,
                    last_modified TEXT,
                    last_synced_at REAL,
                    last_error TEXT,
                    last_summary_json TEXT,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    payload BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_pr_sub_order
                    ON pr_source_subscriptions(sort_order ASC, created_at ASC);

                CREATE TABLE IF NOT EXISTS pr_source_subscription_items(
                    subscription_id TEXT NOT NULL,
                    source_url TEXT NOT NULL,
                    remote_rule_hash TEXT NOT NULL,
                    last_seen_at REAL NOT NULL,
                    PRIMARY KEY (subscription_id, source_url)
                );
                CREATE INDEX IF NOT EXISTS idx_pr_sub_items_source
                    ON pr_source_subscription_items(source_url);

                CREATE TABLE IF NOT EXISTS pr_source_local_states(
                    source_url TEXT PRIMARY KEY NOT NULL,
                    is_standalone_local INTEGER NOT NULL DEFAULT 1,
                    user_enabled INTEGER NOT NULL DEFAULT 1,
                    custom_group_override TEXT,
                    is_weight_locked INTEGER NOT NULL DEFAULT 0,
                    is_rule_locally_modified INTEGER NOT NULL DEFAULT 0,
                    last_synced_rule_hash TEXT,
                    pending_remote_payload BLOB,
                    pending_remote_subscription_id TEXT,
                    updated_at REAL NOT NULL
                );

                INSERT OR IGNORE INTO pr_source_local_states(
                    source_url,
                    is_standalone_local,
                    user_enabled,
                    custom_group_override,
                    is_weight_locked,
                    is_rule_locally_modified,
                    last_synced_rule_hash,
                    pending_remote_payload,
                    pending_remote_subscription_id,
                    updated_at
                )
                SELECT
                    source_url,
                    1,
                    enabled,
                    NULL,
                    0,
                    0,
                    NULL,
                    NULL,
                    NULL,
                    CAST(strftime('%s', 'now') AS REAL)
                FROM pr_book_sources;
                """)
        }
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
            migrations: Self.schemaMigrations
        )
        self.pool = pool
        self.fts = PureReadFTSStore(pool: pool)
        self.kv = PureReadKeyValueEngine(pool: pool)
    }

    public func registerAsDefault() {
        PureReadStorageRegistry.shared.register(engine: pool, ftsStore: fts, keyValueStore: kv)
    }

    public func loadBooks(includePrivate: Bool = false) async throws -> [PureReadBook] {
        let sql = includePrivate
            ? "SELECT payload FROM pr_books ORDER BY is_pinned DESC, sort_order ASC, last_read_at DESC"
            : "SELECT payload FROM pr_books WHERE is_private = 0 ORDER BY is_pinned DESC, sort_order ASC, last_read_at DESC"
        return try await pool.read { conn in
            let decoder = JSONDecoder()
            return try conn.query(sql) { try decoder.decode(PureReadBook.self, from: $0.data(at: 0)) }
        }
    }

    public func loadBook(bookUrl: String) async throws -> PureReadBook? {
        try await pool.read { conn in
            let decoder = JSONDecoder()
            return try conn.queryOne(
                "SELECT payload FROM pr_books WHERE book_url = ?",
                bindings: [.text(bookUrl)]
            ) { try decoder.decode(PureReadBook.self, from: $0.data(at: 0)) }
        }
    }

    public func upsertBook(_ book: PureReadBook) async throws {
        let data = try JSONEncoder().encode(book)
        try await pool.write { conn in
            try conn.run(
                """
                INSERT INTO pr_books(
                    book_url, origin, name, author, kind, group_mask, sort_order,
                    is_pinned, is_private, current_chapter_index, current_chapter_position,
                    current_chapter_title, last_read_at, payload
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(book_url) DO UPDATE SET
                    origin = excluded.origin,
                    name = excluded.name,
                    author = excluded.author,
                    kind = excluded.kind,
                    group_mask = excluded.group_mask,
                    sort_order = excluded.sort_order,
                    is_pinned = excluded.is_pinned,
                    is_private = excluded.is_private,
                    current_chapter_index = excluded.current_chapter_index,
                    current_chapter_position = excluded.current_chapter_position,
                    current_chapter_title = excluded.current_chapter_title,
                    last_read_at = excluded.last_read_at,
                    payload = excluded.payload
                """,
                bindings: [
                    .text(book.bookUrl),
                    .text(book.origin),
                    .text(book.name),
                    .text(book.author),
                    .text(book.kind.rawValue),
                    .int64(book.groupMask),
                    .int(book.sortOrder),
                    .bool(book.isPinned),
                    .bool(book.isPrivate),
                    .int(book.currentChapterIndex),
                    .int(book.currentChapterPosition),
                    .optionalText(book.currentChapterTitle),
                    .optionalDouble(book.lastReadAt?.timeIntervalSince1970),
                    .blob(data)
                ]
            )
        }
    }

    public func updateReadingProgress(
        bookUrl: String,
        chapterIndex: Int,
        chapterPosition: Int,
        chapterTitle: String?,
        readAt: Date = Date()
    ) async throws {
        try await pool.writeTransaction { conn in
            let decoder = JSONDecoder()
            guard var book = try conn.queryOne(
                "SELECT payload FROM pr_books WHERE book_url = ?",
                bindings: [.text(bookUrl)],
                map: { try decoder.decode(PureReadBook.self, from: $0.data(at: 0)) }
            ) else {
                return
            }
            book.currentChapterIndex = max(0, chapterIndex)
            book.currentChapterPosition = max(0, chapterPosition)
            if let chapterTitle { book.currentChapterTitle = chapterTitle }
            book.lastReadAt = readAt
            if book.status == .unread { book.status = .reading }
            book.unreadUpdateCount = 0
            let updatedData = try JSONEncoder().encode(book)
            try conn.run(
                """
                UPDATE pr_books
                SET current_chapter_index = ?,
                    current_chapter_position = ?,
                    current_chapter_title = ?,
                    last_read_at = ?,
                    payload = ?
                WHERE book_url = ?
                """,
                bindings: [
                    .int(book.currentChapterIndex),
                    .int(book.currentChapterPosition),
                    .optionalText(book.currentChapterTitle),
                    .double(readAt.timeIntervalSince1970),
                    .blob(updatedData),
                    .text(bookUrl)
                ]
            )
        }
    }

    public func deleteBook(bookUrl: String) async throws {
        try await pool.writeTransaction { conn in
            try conn.run("DELETE FROM pr_chapters WHERE book_url = ?", bindings: [.text(bookUrl)])
            try conn.run("DELETE FROM pr_bookmarks WHERE book_url = ?", bindings: [.text(bookUrl)])
            try conn.run("DELETE FROM pr_books WHERE book_url = ?", bindings: [.text(bookUrl)])
        }
        try await fts.removeIndexes(forBookUrl: bookUrl)
    }

    public func loadChapters(bookUrl: String) async throws -> [PureReadChapter] {
        try await pool.read { conn in
            let decoder = JSONDecoder()
            return try conn.query(
                "SELECT payload FROM pr_chapters WHERE book_url = ? ORDER BY chapter_index ASC",
                bindings: [.text(bookUrl)]
            ) { try decoder.decode(PureReadChapter.self, from: $0.data(at: 0)) }
        }
    }

    public func replaceChapters(_ chapters: [PureReadChapter], forBookUrl bookUrl: String) async throws {
        let encoder = JSONEncoder()
        let rows: [[PureReadSQLiteValue]] = try chapters.enumerated().map { idx, original in
            var chapter = original
            chapter.bookUrl = bookUrl
            chapter.index = idx
            let data = try encoder.encode(chapter)
            return [
                .text(bookUrl),
                .int(idx),
                .text(chapter.url),
                .text(chapter.title),
                .bool(chapter.isVolume),
                .bool(chapter.isRead),
                .bool(chapter.isDownloaded),
                .blob(data)
            ]
        }
        try await pool.writeTransaction { conn in
            try conn.run("DELETE FROM pr_chapters WHERE book_url = ?", bindings: [.text(bookUrl)])
            try conn.runBatch(
                """
                INSERT INTO pr_chapters(
                    book_url, chapter_index, chapter_url, title, is_volume, is_read, is_downloaded, payload
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                """,
                rows: rows
            )
        }
    }

    public func loadSources(enabledOnly: Bool = false) async throws -> [PureReadBookSource] {
        let sql = enabledOnly
            ? "SELECT payload FROM pr_book_sources WHERE enabled = 1 ORDER BY custom_order ASC, source_name ASC"
            : "SELECT payload FROM pr_book_sources ORDER BY custom_order ASC, source_name ASC"
        return try await pool.read { conn in
            let decoder = JSONDecoder()
            return try conn.query(sql) { try decoder.decode(PureReadBookSource.self, from: $0.data(at: 0)) }
        }
    }

    public func upsertSources(_ sources: [PureReadBookSource]) async throws {
        let encoder = JSONEncoder()
        let rows: [[PureReadSQLiteValue]] = try sources.map { source in
            let data = try encoder.encode(source)
            return [
                .text(source.bookSourceUrl),
                .text(source.bookSourceName),
                .optionalText(source.bookSourceGroup),
                .bool(source.enabled),
                .int(source.customOrder),
                .int(source.weight),
                .blob(data)
            ]
        }
        let now = Date().timeIntervalSince1970
        let localStateRows: [[PureReadSQLiteValue]] = sources.map { source in
            [
                .text(source.bookSourceUrl),
                .bool(true),
                .bool(source.enabled),
                .double(now)
            ]
        }
        try await pool.writeTransaction { conn in
            try conn.runBatch(
                """
                INSERT INTO pr_book_sources(
                    source_url, source_name, source_group, enabled, custom_order, weight, payload
                ) VALUES(?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(source_url) DO UPDATE SET
                    source_name = excluded.source_name,
                    source_group = excluded.source_group,
                    enabled = excluded.enabled,
                    custom_order = excluded.custom_order,
                    weight = excluded.weight,
                    payload = excluded.payload
                """,
                rows: rows
            )
            try conn.runBatch(
                """
                INSERT OR IGNORE INTO pr_source_local_states(
                    source_url, is_standalone_local, user_enabled, updated_at
                ) VALUES(?, ?, ?, ?)
                """,
                rows: localStateRows
            )
        }
    }

    public func loadBookmarks(bookUrl: String? = nil) async throws -> [PureReadBookmark] {
        try await pool.read { conn in
            let decoder = JSONDecoder()
            if let bookUrl {
                return try conn.query(
                    "SELECT payload FROM pr_bookmarks WHERE book_url = ? ORDER BY chapter_index ASC, created_at DESC",
                    bindings: [.text(bookUrl)]
                ) { try decoder.decode(PureReadBookmark.self, from: $0.data(at: 0)) }
            }
            return try conn.query("SELECT payload FROM pr_bookmarks ORDER BY created_at DESC") {
                try decoder.decode(PureReadBookmark.self, from: $0.data(at: 0))
            }
        }
    }

    public func upsertBookmark(_ bookmark: PureReadBookmark) async throws {
        let data = try JSONEncoder().encode(bookmark)
        try await pool.write { conn in
            try conn.run(
                """
                INSERT INTO pr_bookmarks(id, book_url, chapter_index, created_at, payload)
                VALUES(?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    chapter_index = excluded.chapter_index,
                    payload = excluded.payload
                """,
                bindings: [
                    .text(bookmark.id.uuidString),
                    .text(bookmark.bookUrl),
                    .int(bookmark.chapterIndex),
                    .double(bookmark.createdAt.timeIntervalSince1970),
                    .blob(data)
                ]
            )
        }
    }

    public func deleteBookmark(id: UUID) async throws {
        try await pool.write { conn in
            try conn.run("DELETE FROM pr_bookmarks WHERE id = ?", bindings: [.text(id.uuidString)])
        }
    }

    public func loadReplaceRules(enabledOnly: Bool = false) async throws -> [PureReadReplaceRule] {
        let sql = enabledOnly
            ? "SELECT payload FROM pr_replace_rules WHERE is_enabled = 1 ORDER BY sort_order ASC, id ASC"
            : "SELECT payload FROM pr_replace_rules ORDER BY sort_order ASC, id ASC"
        return try await pool.read { conn in
            let decoder = JSONDecoder()
            return try conn.query(sql) { try decoder.decode(PureReadReplaceRule.self, from: $0.data(at: 0)) }
        }
    }

    public func upsertReplaceRules(_ rules: [PureReadReplaceRule]) async throws {
        let encoder = JSONEncoder()
        let rows: [[PureReadSQLiteValue]] = try rules.map { rule in
            let data = try encoder.encode(rule)
            return [.int64(rule.id), .bool(rule.isEnabled), .int(rule.sortOrder), .blob(data)]
        }
        try await pool.writeTransaction { conn in
            try conn.runBatch(
                """
                INSERT INTO pr_replace_rules(id, is_enabled, sort_order, payload)
                VALUES(?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    is_enabled = excluded.is_enabled,
                    sort_order = excluded.sort_order,
                    payload = excluded.payload
                """,
                rows: rows
            )
        }
    }
}
