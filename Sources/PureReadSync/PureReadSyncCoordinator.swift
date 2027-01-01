import Foundation
import PureReadFoundation
import PureReadModels
import PureReadNetwork
import PureReadStorage

/// 跨设备轻量阅读进度同步条目（供 iCloud KV 与 WebDAV 增量进度共用）。
public struct PureReadProgressSyncRecord: Codable, Hashable, Sendable {
    public let bookUrl: String
    public let bookName: String
    public let author: String?
    public let chapterIndex: Int
    public let chapterPosition: Int
    public let chapterTitle: String?
    public let updatedAt: Date

    public init(
        bookUrl: String,
        bookName: String,
        author: String? = nil,
        chapterIndex: Int,
        chapterPosition: Int,
        chapterTitle: String?,
        updatedAt: Date = Date()
    ) {
        self.bookUrl = bookUrl
        self.bookName = bookName
        self.author = author
        self.chapterIndex = chapterIndex
        self.chapterPosition = chapterPosition
        self.chapterTitle = chapterTitle
        self.updatedAt = updatedAt
    }

    /// 兼容在线书籍（按精确 `bookUrl`）与多端各自导入的本地书籍（随机 UUID 不同，按规范化书名+作者匹配）。
    public func matchesBook(_ book: PureReadBook) -> Bool {
        if book.bookUrl == bookUrl { return true }
        let recIsLocal = bookUrl.hasPrefix("pureread-local://")
        guard book.isLocal || recIsLocal else { return false }
        let lhsName = bookName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rhsName = book.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lhsName.isEmpty, lhsName == rhsName else { return false }
        let lhsAuthor = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rhsAuthor = book.author.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lhsAuthor.isEmpty && !rhsAuthor.isEmpty {
            return lhsAuthor == rhsAuthor
        }
        return true
    }

    public var canonicalIdentityKey: String {
        if bookUrl.hasPrefix("pureread-local://") {
            let normName = bookName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normAuthor = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normName.isEmpty {
                return "local::\(normName)::\(normAuthor)"
            }
        }
        return bookUrl
    }
}

/// WebDAV 与 iCloud 同步协调器：
/// - 持久化 WebDAV 账号配置（密码仅存本机应用存储）；
/// - 一键上传/列举/拉取恢复完整 ZIP 备份；
/// - 基于 `NSUbiquitousKeyValueStore` 同步各书最新阅读进度（按最新 `updatedAt` 合并）。
public actor PureReadSyncCoordinator {
    private let kvStore: PureReadKeyValueEngine
    private let namespace = "cloud_sync"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(kvStore: PureReadKeyValueEngine) {
        self.kvStore = kvStore
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder.dateDecodingStrategy = .iso8601
    }

    // MARK: - WebDAV 配置管理

    public func loadWebDAVAccount() async -> WebDAVAccount {
        guard let data = try? await kvStore.readValue(forKey: "webdav_account", namespace: namespace),
              var account = try? decoder.decode(WebDAVAccount.self, from: data) else {
            return WebDAVAccount(url: "", username: "", password: "", subDirectory: "pureread")
        }
        if let keychainPass = PureReadKeychainStore.shared.loadSecret(namespace: "webdav", account: "primary") {
            account.password = keychainPass
        }
        return account
    }

    public func saveWebDAVAccount(_ account: WebDAVAccount) async throws {
        // 密码统一存入系统 Keychain，不向 SQLite 明文落盘
        PureReadKeychainStore.shared.saveSecret(account.password, namespace: "webdav", account: "primary")
        var sanitized = account
        sanitized.password = ""
        let data = try encoder.encode(sanitized)
        try await kvStore.writeValue(data, forKey: "webdav_account", namespace: namespace)
    }

    public func testWebDAVConnection(account: WebDAVAccount) async throws {
        let client = WebDAVClient()
        try await client.testConnection(account: account)
    }

    public func uploadWebDAVBackup(account: WebDAVAccount, payload: PureReadBackupPayload) async throws -> String {
        let zipData = try PureReadBackupArchiver.exportZIP(payload: payload)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let fileName = "PureRead-Backup-\(formatter.string(from: Date())).zip"
        let client = WebDAVClient()
        try await client.ensureDirectory(account: account, relativePath: "")
        try await client.upload(account: account, relativePath: fileName, data: zipData, contentType: "application/zip")
        return fileName
    }

    public func listWebDAVBackups(account: WebDAVAccount) async throws -> [WebDAVEntry] {
        let client = WebDAVClient()
        let entries = try await client.listFiles(account: account, relativePath: "")
        return entries
            .filter { !$0.isDirectory && $0.name.lowercased().hasSuffix(".zip") }
            .sorted { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
    }

    public func downloadWebDAVBackup(account: WebDAVAccount, fileName: String) async throws -> PureReadBackupPayload {
        let client = WebDAVClient()
        let data = try await client.download(account: account, relativePath: fileName)
        return try PureReadBackupArchiver.importZIP(data)
    }

    // MARK: - iCloud KV / WebDAV 轻量进度同步（按最新时间戳无冲突合并，本地书按规范化书名+作者跨设备对齐）

    public static let webdavProgressFileName = "pureread-progress-v1.json"

    public static func mergeProgressRecords(
        local: [PureReadProgressSyncRecord],
        remote: [PureReadProgressSyncRecord]
    ) -> [PureReadProgressSyncRecord] {
        var merged: [String: PureReadProgressSyncRecord] = [:]
        for item in local {
            let key = item.canonicalIdentityKey
            if let existing = merged[key] {
                if item.updatedAt > existing.updatedAt { merged[key] = item }
            } else {
                merged[key] = item
            }
        }
        for item in remote {
            let key = item.canonicalIdentityKey
            if let existing = merged[key] {
                if item.updatedAt > existing.updatedAt {
                    merged[key] = item
                }
            } else {
                merged[key] = item
            }
        }
        return Array(merged.values).sorted { $0.updatedAt > $1.updatedAt }
    }

    public static func makeProgressRecords(from books: [PureReadBook]) -> [PureReadProgressSyncRecord] {
        books.map { book in
            PureReadProgressSyncRecord(
                bookUrl: book.bookUrl,
                bookName: book.name,
                author: book.author.isEmpty ? nil : book.author,
                chapterIndex: book.currentChapterIndex,
                chapterPosition: book.currentChapterPosition,
                chapterTitle: book.currentChapterTitle,
                updatedAt: book.lastReadAt ?? book.addedAt
            )
        }
    }

    public func syncProgressWithICloud(localBooks: [PureReadBook]) -> (pushed: Int, merged: [PureReadProgressSyncRecord]) {
        let cloud = NSUbiquitousKeyValueStore.default
        cloud.synchronize()
        let key = "pureread.progress.v1"

        let localRecords = Self.makeProgressRecords(from: localBooks)
        let remoteRecords: [PureReadProgressSyncRecord]
        if let raw = cloud.data(forKey: key),
           let decoded = try? decoder.decode([PureReadProgressSyncRecord].self, from: raw) {
            remoteRecords = decoded
        } else {
            remoteRecords = []
        }

        // 控制在 NSUbiquitousKeyValueStore 1MB 配额内（保留最近阅读的最多 800 本记录）
        let merged = Array(Self.mergeProgressRecords(local: localRecords, remote: remoteRecords).prefix(800))
        if let data = try? encoder.encode(merged) {
            cloud.set(data, forKey: key)
            cloud.synchronize()
        }
        return (merged.count, merged)
    }

    /// 基于 WebDAV 的秒级增量阅读进度合并（无需依赖 Apple 开发者签名权限，支持侧载/自签多端互通）。
    public func syncProgressWithWebDAV(
        account: WebDAVAccount,
        localBooks: [PureReadBook]
    ) async throws -> (pushed: Int, merged: [PureReadProgressSyncRecord]) {
        let trimmedURL = account.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            throw PureReadNetworkError.invalidURL("未配置 WebDAV 地址")
        }
        let client = WebDAVClient()
        try await client.ensureDirectory(account: account, relativePath: "")

        let localRecords = Self.makeProgressRecords(from: localBooks)
        let remoteRecords: [PureReadProgressSyncRecord]
        if let remoteData = try? await client.download(account: account, relativePath: Self.webdavProgressFileName),
           let decoded = try? decoder.decode([PureReadProgressSyncRecord].self, from: remoteData) {
            remoteRecords = decoded
        } else {
            remoteRecords = []
        }

        let merged = Self.mergeProgressRecords(local: localRecords, remote: remoteRecords)
        let encoded = try encoder.encode(merged)
        try await client.upload(
            account: account,
            relativePath: Self.webdavProgressFileName,
            data: encoded,
            contentType: "application/json; charset=utf-8"
        )
        return (merged.count, merged)
    }
}
