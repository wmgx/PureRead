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

/// 单本书籍（或孤立目录）在本地存储中的空间占用明细。
public struct PureReadBookStorageUsage: Identifiable, Hashable, Sendable {
    public var id: String { directoryHash }
    public let bookUrl: String?
    public let directoryHash: String
    public let permanentBytes: Int64
    public let tempBytes: Int64
    public let downloadedChapterCount: Int

    public var totalBytes: Int64 { permanentBytes + tempBytes }
    public var isOrphan: Bool { bookUrl == nil }

    public init(
        bookUrl: String?,
        directoryHash: String,
        permanentBytes: Int64,
        tempBytes: Int64,
        downloadedChapterCount: Int
    ) {
        self.bookUrl = bookUrl
        self.directoryHash = directoryHash
        self.permanentBytes = permanentBytes
        self.tempBytes = tempBytes
        self.downloadedChapterCount = downloadedChapterCount
    }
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
    private let useUserDefaultsLimit: Bool
    private let kvStore: PureReadKeyValueEngine?
    private let fileManager: FileManager
    private let recentlyTouched = NSCache<NSURL, NSNumber>()
    private var tempWriteCounter: Int = 0
    private var estimatedTempCacheBytes: Int64 = 0
    private var hasEstimatedTempCacheBytes: Bool = false

    public init(
        downloadsRoot: URL,
        tempCacheRoot: URL,
        maxTempCacheBytes: Int64 = 64 * 1024 * 1024,
        kvStore: PureReadKeyValueEngine? = nil,
        fileManager: FileManager = .default,
        useUserDefaultsLimit: Bool = false
    ) {
        self.downloadsRoot = downloadsRoot
        self.tempCacheRoot = tempCacheRoot
        self.maxTempCacheBytes = max(1 * 1024 * 1024, maxTempCacheBytes)
        self.useUserDefaultsLimit = useUserDefaultsLimit
        self.kvStore = kvStore
        self.fileManager = fileManager
        recentlyTouched.countLimit = 512
        try? fileManager.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: tempCacheRoot, withIntermediateDirectories: true)
    }

    private var effectiveMaxTempCacheBytes: Int64 {
        if useUserDefaultsLimit {
            let configuredMB = UserDefaults.standard.integer(forKey: "pureread.cacheLimitMB")
            if configuredMB > 0 {
                return Int64(configuredMB) * 1024 * 1024
            }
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
            kvStore: kvStore,
            useUserDefaultsLimit: true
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
        let existingSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let newBytes = Int64(content.utf8.count)
        try ensureParentDirectory(for: url)
        try content.write(to: url, atomically: true, encoding: .utf8)

        if !hasEstimatedTempCacheBytes {
            estimatedTempCacheBytes = max(0, newBytes)
            hasEstimatedTempCacheBytes = true
        } else {
            estimatedTempCacheBytes = max(0, estimatedTempCacheBytes - existingSize + newBytes)
        }
        tempWriteCounter += 1

        if estimatedTempCacheBytes > effectiveMaxTempCacheBytes || tempWriteCounter >= 24 {
            tempWriteCounter = 0
            evictTempCacheIfNeeded()
        }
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
            let removedSize = Int64((try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if (try? fileManager.removeItem(at: temp)) != nil, hasEstimatedTempCacheBytes {
                estimatedTempCacheBytes = max(0, estimatedTempCacheBytes - removedSize)
            }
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
        estimatedTempCacheBytes = 0
        hasEstimatedTempCacheBytes = true
        tempWriteCounter = 0
    }

    /// 清理单本书籍的临时阅读缓存目录（不影响永久离线下载），返回释放字节数。
    @discardableResult
    public func removeTemporaryCache(bookUrl: String) -> Int64 {
        let dir = tempCacheRoot.appendingPathComponent(bookHash(bookUrl), isDirectory: true)
        guard fileManager.fileExists(atPath: dir.path) else { return 0 }
        let size = directorySize(dir)
        do {
            try fileManager.removeItem(at: dir)
            if hasEstimatedTempCacheBytes {
                estimatedTempCacheBytes = max(0, estimatedTempCacheBytes - size)
            }
            return size
        } catch {
            return 0
        }
    }

    public func removeDownloads(bookUrl: String) {
        let dir = downloadsRoot.appendingPathComponent(bookHash(bookUrl), isDirectory: true)
        try? fileManager.removeItem(at: dir)
    }

    public func storageSizes() -> (permanentBytes: Int64, tempCacheBytes: Int64) {
        let permBytes = directorySize(downloadsRoot)
        let tempBytes = directorySize(tempCacheRoot)
        estimatedTempCacheBytes = tempBytes
        hasEstimatedTempCacheBytes = true
        return (permBytes, tempBytes)
    }

    /// 扫描永久下载目录与临时缓存目录，按书籍目录哈希统计占用空间与已下载章节数，并标记未知孤立目录（按总字节降序）。
    public func bookStorageBreakdown(knownBookUrls: [String]) -> [PureReadBookStorageUsage] {
        var hashToBookUrl: [String: String] = [:]
        hashToBookUrl.reserveCapacity(knownBookUrls.count)
        for url in knownBookUrls {
            hashToBookUrl[bookHash(url)] = url
        }

        let permanentDirs = subdirectoryMap(in: downloadsRoot)
        let tempDirs = subdirectoryMap(in: tempCacheRoot)
        let allHashes = Set(permanentDirs.keys).union(tempDirs.keys)

        var results: [PureReadBookStorageUsage] = []
        results.reserveCapacity(allHashes.count)

        for hash in allHashes {
            let permMetrics = permanentDirs[hash].map(directoryMetrics) ?? (bytes: 0, txtCount: 0)
            let tmpBytes = tempDirs[hash].map { directoryMetrics($0).bytes } ?? 0

            results.append(PureReadBookStorageUsage(
                bookUrl: hashToBookUrl[hash],
                directoryHash: hash,
                permanentBytes: permMetrics.bytes,
                tempBytes: tmpBytes,
                downloadedChapterCount: permMetrics.txtCount
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes {
                return lhs.totalBytes > rhs.totalBytes
            }
            return lhs.directoryHash < rhs.directoryHash
        }
    }

    /// 仅清理 `downloadsRoot` 与 `tempCacheRoot` 中不属于任何已知书籍的孤立目录，返回删除目录数与释放字节数。
    @discardableResult
    public func removeOrphanDirectories(knownBookUrls: [String]) -> (removedCount: Int, freedBytes: Int64) {
        let knownHashes = Set(knownBookUrls.map(bookHash))
        var removedCount = 0
        var freedBytes: Int64 = 0

        for root in [downloadsRoot, tempCacheRoot] {
            let isTempRoot = (root == tempCacheRoot)
            for (hash, dirURL) in subdirectoryMap(in: root) {
                guard !knownHashes.contains(hash) else { continue }
                let size = directorySize(dirURL)
                do {
                    try fileManager.removeItem(at: dirURL)
                    removedCount += 1
                    freedBytes += size
                    if isTempRoot && hasEstimatedTempCacheBytes {
                        estimatedTempCacheBytes = max(0, estimatedTempCacheBytes - size)
                    }
                } catch {
                    continue
                }
            }
        }

        return (removedCount, freedBytes)
    }

    /// 预览可安全清理的已读永久下载章节（严格规则：仅清理 `idx < currentChapterIndex - 1` 且在 `readIndices` 中的章节）。
    public func previewReadDownloadsCleanup(
        bookUrl: String,
        readIndices: Set<Int>,
        currentChapterIndex: Int
    ) -> (removableCount: Int, estimatedBytes: Int64, keptUnreadCount: Int) {
        let dir = downloadsRoot.appendingPathComponent(bookHash(bookUrl), isDirectory: true)
        let files = downloadedChapterFiles(in: dir)
        var removableCount = 0
        var estimatedBytes: Int64 = 0
        var keptUnreadCount = 0

        for entry in files {
            let isRead = readIndices.contains(entry.index)
            if !isRead {
                keptUnreadCount += 1
            } else if entry.index < currentChapterIndex - 1 {
                removableCount += 1
                estimatedBytes += entry.size
            }
        }

        return (removableCount, estimatedBytes, keptUnreadCount)
    }

    /// 安全清理已读永久下载章节：仅删除满足 `idx < currentChapterIndex - 1` 且 `readIndices.contains(idx)` 的永久文件，
    /// 绝不删除 `currentChapterIndex - 1`、`currentChapterIndex` 或任意未读章节。
    @discardableResult
    public func removeReadDownloads(
        bookUrl: String,
        readIndices: Set<Int>,
        currentChapterIndex: Int
    ) -> (removedCount: Int, freedBytes: Int64) {
        let dir = downloadsRoot.appendingPathComponent(bookHash(bookUrl), isDirectory: true)
        let files = downloadedChapterFiles(in: dir)
        var removedCount = 0
        var freedBytes: Int64 = 0

        for entry in files {
            guard entry.index < currentChapterIndex - 1, readIndices.contains(entry.index) else {
                continue
            }
            do {
                try fileManager.removeItem(at: entry.url)
                removedCount += 1
                freedBytes += entry.size
            } catch {
                continue
            }
        }

        return (removedCount, freedBytes)
    }

    /// 按章节顺序读取永久下载或临时缓存中的章节正文（用于 EPUB/TXT 导出）。
    public func loadDownloadedChapters(
        bookUrl: String,
        chapters: [PureReadChapter]
    ) -> [(chapter: PureReadChapter, body: String)] {
        var loaded: [(chapter: PureReadChapter, body: String)] = []
        loaded.reserveCapacity(chapters.count)
        for chapter in chapters where !chapter.isVolume {
            if let body = readChapter(bookUrl: bookUrl, chapterIndex: chapter.index), !body.isEmpty {
                loaded.append((chapter: chapter, body: body))
            }
        }
        return loaded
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
        let key = url as NSURL
        let now = ProcessInfo.processInfo.systemUptime
        // shortcut: 同章按 60 秒合并 LRU 时间写入，需要秒级淘汰顺序时再缩短间隔。
        if let previous = recentlyTouched.object(forKey: key), now - previous.doubleValue < 60 { return }
        if (try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)) != nil {
            recentlyTouched.setObject(NSNumber(value: now), forKey: key)
        }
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
        if totalSize > limitBytes {
            let sorted = entries.sorted { $0.mtime < $1.mtime }
            let targetBytes = Int64(Double(limitBytes) * 0.75)
            for item in sorted where totalSize > targetBytes {
                try? fileManager.removeItem(at: item.url)
                totalSize -= item.size
            }
        }
        estimatedTempCacheBytes = max(0, totalSize)
        hasEstimatedTempCacheBytes = true
        tempWriteCounter = 0
    }

    private func directoryMetrics(_ root: URL) -> (bytes: Int64, txtCount: Int) {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }
        var totalBytes: Int64 = 0
        var txtCount = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            totalBytes += Int64(values.fileSize ?? 0)
            if url.pathExtension.lowercased() == "txt" {
                txtCount += 1
            }
        }
        return (totalBytes, txtCount)
    }

    private func directorySize(_ root: URL) -> Int64 {
        directoryMetrics(root).bytes
    }

    private func subdirectoryMap(in root: URL) -> [String: URL] {
        guard let items = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }
        var map: [String: URL] = [:]
        for url in items {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
                  values.isDirectory == true else {
                continue
            }
            map[url.lastPathComponent] = url
        }
        return map
    }

    private func downloadedChapterFiles(in directory: URL) -> [(index: Int, url: URL, size: Int64)] {
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var result: [(index: Int, url: URL, size: Int64)] = []
        for url in items where url.pathExtension.lowercased() == "txt" {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else {
                continue
            }
            let stem = url.deletingPathExtension().lastPathComponent
            guard let idx = Int(stem) else { continue }
            result.append((index: idx, url: url, size: Int64(values.fileSize ?? 0)))
        }
        return result.sorted { $0.index < $1.index }
    }
}
