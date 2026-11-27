import Foundation

/// 存储引擎健康快照（为 Phase 2.1 WAL 读写分离连接池预留可观测性契约）。
public struct PureReadStorageHealth: Equatable, Sendable {
    public var schemaVersion: Int32
    public var walEnabled: Bool
    public var readerPoolSize: Int
    public var databaseBytes: Int64
    public var walBytes: Int64

    public init(
        schemaVersion: Int32,
        walEnabled: Bool,
        readerPoolSize: Int,
        databaseBytes: Int64 = 0,
        walBytes: Int64 = 0
    ) {
        self.schemaVersion = schemaVersion
        self.walEnabled = walEnabled
        self.readerPoolSize = readerPoolSize
        self.databaseBytes = databaseBytes
        self.walBytes = walBytes
    }
}

/// 全书 FTS 检索命中项（零外部依赖）。
public struct PureReadFTSHit: Equatable, Sendable {
    public var bookUrl: String
    public var chapterUrl: String
    public var chapterIndex: Int
    public var chapterTitle: String
    public var snippet: String

    public init(
        bookUrl: String,
        chapterUrl: String,
        chapterIndex: Int = 0,
        chapterTitle: String = "",
        snippet: String = ""
    ) {
        self.bookUrl = bookUrl
        self.chapterUrl = chapterUrl
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.snippet = snippet
    }
}

/// 全文索引存储契约：Phase 2.1 `PureReadStorage` 将直接实现此协议并支持并发读。
public protocol PureReadFTSIndexStore: Sendable {
    func indexChapterContent(
        bookUrl: String,
        chapterUrl: String,
        chapterIndex: Int,
        title: String,
        content: String
    ) async throws
    func flushPendingIndexes() async throws
    func searchChapterURLs(
        bookUrl: String,
        query: String,
        limit: Int,
        maxChapterIndex: Int?,
        orderByRelevance: Bool
    ) async throws -> [String]
    func removeIndexes(forBookUrl bookUrl: String) async throws
}

/// 通用键值缓存存储契约（供运行时变量、书源健康度、Cookie 持久化等使用）。
public protocol PureReadKeyValueStore: Sendable {
    func readValue(forKey key: String, namespace: String) async throws -> Data?
    func writeValue(_ value: Data?, forKey key: String, namespace: String, expiresAt: Date?) async throws
    func removeNamespace(_ namespace: String) async throws
}

/// 存储引擎基础生命周期契约。
public protocol PureReadStorageEngine: Sendable {
    var databaseURL: URL { get }
    var currentSchemaVersion: Int32 { get }
    func healthSnapshot() async throws -> PureReadStorageHealth
    func compact() async throws
}

/// 存储服务注册表：支持按需注入与替换默认存储、FTS 索引和键值引擎实现。
public final class PureReadStorageRegistry: @unchecked Sendable {
    public static let shared = PureReadStorageRegistry()

    private struct State {
        var engine: (any PureReadStorageEngine)?
        var ftsStore: (any PureReadFTSIndexStore)?
        var keyValueStore: (any PureReadKeyValueStore)?
    }

    private let state = LockedBox(State())

    public init() {}

    public func register(
        engine: (any PureReadStorageEngine)? = nil,
        ftsStore: (any PureReadFTSIndexStore)? = nil,
        keyValueStore: (any PureReadKeyValueStore)? = nil
    ) {
        state.withLock { box in
            if let engine { box.engine = engine }
            if let ftsStore { box.ftsStore = ftsStore }
            if let keyValueStore { box.keyValueStore = keyValueStore }
        }
    }

    public var engine: (any PureReadStorageEngine)? {
        state.withLock(\.engine)
    }

    public var ftsStore: (any PureReadFTSIndexStore)? {
        state.withLock(\.ftsStore)
    }

    public var keyValueStore: (any PureReadKeyValueStore)? {
        state.withLock(\.keyValueStore)
    }
}
