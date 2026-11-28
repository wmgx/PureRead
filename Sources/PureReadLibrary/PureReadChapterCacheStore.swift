import CryptoKit
import Foundation
import PureReadFoundation
import PureReadModels
import PureReadStorage

/// 章节离线状态（独立于阅读状态）。
public enum PureReadChapterOfflineState: String, Sendable, Hashable {
    case downloaded
    case available
}

/// 章节阅读状态（独立于离线状态）。
public enum PureReadChapterReadState: String, Sendable, Hashable {
    case reading
    case read
    case unread
}

/// 章节正文双层存储：
/// - **永久离线下载**：保存在 `Application Support/PureRead/Downloads/<bookHash>/<index>.txt`，
///   容量淘汰和重启后仍可离线读取；
/// - **临时阅读缓存**：保存在 `Caches/PureRead/ChapterCache/<bookHash>/<index>.txt`，
///   受容量上限约束并支持 LRU 淘汰；
/// - 已有临时缓存正文在执行离线下载时直接转为永久存储，不重复请求网络。
public actor PureReadChapterCacheStore {
    public let downloadsRoot: URL
    public let tempCacheRoot: URL
    public let maxTempCacheBytes: Int64
    private let kvStore: PureReadKeyValueEngine?
    private let fileManager: FileManager

    public init(
        downloadsRoot: URL,
        tempCacheRoot: URL,
        maxTempCacheBytes: Int64 = 64 * 1024 * 1024,
        kvStore: PureReadKeyValueEngine? = nil,
        fileManager: FileManager = .default
    ) {
        self.downloadsRoot = downloadsRoot
        self.tempCacheRoot = tempCacheRoot
        self.maxTempCacheBytes = max(1 * 1024 * 1024, maxTempCacheBytes)
        self.kvStore = kvStore
        self.fileManager = fileManager
        try? fileManager.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: tempCacheRoot, withIntermediateDirectories: true)
    }

    private var effectiveMaxTempCacheBytes: Int64 {
        let configuredMB = UserDefaults.standard.integer(forKey: "pureread.cacheLimitMB")
        if configuredMB > 0 {
            return Int64(configuredMB) * 1024 * 1024
        }
        return maxTempCacheBytes
    }

    public func enforceTempCacheLimit() {
        evictTempCacheIfNeeded()
    }

    public static func defaultStore(kvStore: PureReadKeyValueEngine? = nil) -> PureReadChapterCacheStore {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return PureReadChapterCacheStore(
            downloadsRoot: appSupport.appendingPathComponent("PureRead/Downloads", isDirectory: true),
            tempCacheRoot: caches.appendingPathComponent("PureRead/ChapterCache", isDirectory: true),
            kvStore: kvStore
        )
    }

    // MARK: - 读取（优先永久下载，其次临时缓存）

    public func readChapter(bookUrl: String, chapterIndex: Int) -> String? {
        let permanent = permanentFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex)
        if let text = try? String(contentsOf: permanent, encoding: .utf8), !text.isEmpty {
            return text
        }
        let temp = tempFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex)
        if let text = try? String(contentsOf: temp, encoding: .utf8), !text.isEmpty {
            touch(url: temp)
            return text
        }
        return nil
    }

    // MARK: - 写入临时阅读缓存（受容量淘汰）

    public func saveTemporaryCache(bookUrl: String, chapterIndex: Int, content: String) throws {
        guard !content.isEmpty else { return }
        let url = tempFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex)
        try ensureParentDirectory(for: url)
        try content.write(to: url, atomically: true, encoding: .utf8)
        evictTempCacheIfNeeded()
    }

    // MARK: - 写入永久离线下载（Application Support）

    public func savePermanentDownload(bookUrl: String, chapterIndex: Int, content: String) throws {
        guard !content.isEmpty else { return }
        let url = permanentFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex)
        try ensureParentDirectory(for: url)
        try content.write(to: url, atomically: true, encoding: .utf8)
        // 已转为永久下载后可清理重复的临时副本
        let temp = tempFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex)
        if fileManager.fileExists(atPath: temp.path) {
            try? fileManager.removeItem(at: temp)
        }
    }

    /// 如果临时阅读缓存中已有该章正文，直接转为永久离线下载并返回 `true`，避免重复网络请求。
    @discardableResult
    public func promoteTemporaryToPermanentIfAvailable(bookUrl: String, chapterIndex: Int) throws -> Bool {
        let permanent = permanentFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex)
        if fileManager.fileExists(atPath: permanent.path) {
            return true
        }
        let temp = tempFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex)
        guard fileManager.fileExists(atPath: temp.path),
              let content = try? String(contentsOf: temp, encoding: .utf8),
              !content.isEmpty else {
            return false
        }
        try savePermanentDownload(bookUrl: bookUrl, chapterIndex: chapterIndex, content: content)
        return true
    }

    // MARK: - 离线状态查询与管理

    public func isDownloaded(bookUrl: String, chapterIndex: Int) -> Bool {
        fileManager.fileExists(atPath: permanentFileURL(bookUrl: bookUrl, chapterIndex: chapterIndex).path)
    }

    public func downloadedIndices(bookUrl: String) -> Set<Int> {
        let dir = downloadsRoot.appendingPathComponent(bookHash(bookUrl), isDirectory: true)
        guard let items = try? fileManager.contentsOfDirectory(atPath: dir.path) else {
            return []
        }
        var result: Set<Int> = []
        for item in items where item.hasSuffix(".txt") {
            let stem = String(item.dropLast(4))
            if let idx = Int(stem) {
                result.insert(idx)
            }
        }
        return result
    }

    public func clearTemporaryCache() {
        try? fileManager.removeItem(at: tempCacheRoot)
        try? fileManager.createDirectory(at: tempCacheRoot, withIntermediateDirectories: true)
    }

    public func removeDownloads(bookUrl: String) {
        let dir = downloadsRoot.appendingPathComponent(bookHash(bookUrl), isDirectory: true)
        try? fileManager.removeItem(at: dir)
    }

    public func storageSizes() -> (permanentBytes: Int64, tempCacheBytes: Int64) {
        (directorySize(downloadsRoot), directorySize(tempCacheRoot))
    }

    // MARK: - 阅读状态（独立于离线状态，仅累计实际阅读的章节，不把跳过章节视为已读）

    public func markChapterRead(bookUrl: String, chapterIndex: Int) async {
        guard let kvStore else { return }
        var indices = await readIndices(bookUrl: bookUrl)
        guard indices.insert(chapterIndex).inserted else { return }
        if let data = try? JSONEncoder().encode(Array(indices).sorted()) {
            try? await kvStore.writeValue(data, forKey: bookHash(bookUrl), namespace: "read_chapters")
        }
    }

    public func readIndices(bookUrl: String) async -> Set<Int> {
        guard let kvStore,
              let data = try? await kvStore.readValue(forKey: bookHash(bookUrl), namespace: "read_chapters"),
              let array = try? JSONDecoder().decode([Int].self, from: data) else {
            return []
        }
        return Set(array)
    }

    // MARK: - Private Helpers

    private func bookHash(_ bookUrl: String) -> String {
        let digest = SHA256.hash(data: Data(bookUrl.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func permanentFileURL(bookUrl: String, chapterIndex: Int) -> URL {
        downloadsRoot
            .appendingPathComponent(bookHash(bookUrl), isDirectory: true)
            .appendingPathComponent("\(chapterIndex).txt")
    }

    private func tempFileURL(bookUrl: String, chapterIndex: Int) -> URL {
        tempCacheRoot
            .appendingPathComponent(bookHash(bookUrl), isDirectory: true)
            .appendingPathComponent("\(chapterIndex).txt")
    }

    private func ensureParentDirectory(for url: URL) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    private func touch(url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func evictTempCacheIfNeeded() {
        var entries: [(url: URL, size: Int64, mtime: Date)] = []
        var totalSize: Int64 = 0
        guard let enumerator = fileManager.enumerator(
            at: tempCacheRoot,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let mtime = values.contentModificationDate ?? .distantPast
            entries.append((url, size, mtime))
            totalSize += size
        }
        let limitBytes = effectiveMaxTempCacheBytes
        guard totalSize > limitBytes else { return }
        let sorted = entries.sorted { $0.mtime < $1.mtime }
        let targetBytes = Int64(Double(limitBytes) * 0.75)
        for item in sorted where totalSize > targetBytes {
            try? fileManager.removeItem(at: item.url)
            totalSize -= item.size
        }
    }

    private func directorySize(_ root: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}
