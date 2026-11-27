import Foundation
import PureReadFoundation
import PureReadModels
import PureReadStorage

/// 跨设备轻量阅读进度同步条目（供 iCloud KV 与 WebDAV 增量进度共用）。
public struct PureReadProgressSyncRecord: Codable, Hashable, Sendable {
    public let bookUrl: String
    public let bookName: String
    public let chapterIndex: Int
    public let chapterPosition: Int
    public let chapterTitle: String?
    public let updatedAt: Date

    public init(
        bookUrl: String,
        bookName: String,
        chapterIndex: Int,
        chapterPosition: Int,
        chapterTitle: String?,
        updatedAt: Date = Date()
    ) {
        self.bookUrl = bookUrl
        self.bookName = bookName
        self.chapterIndex = chapterIndex
        self.chapterPosition = chapterPosition
        self.chapterTitle = chapterTitle
        self.updatedAt = updatedAt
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

    // MARK: - iCloud KV 进度同步（按最新时间戳无冲突合并）

    public static func mergeProgressRecords(
        local: [PureReadProgressSyncRecord],
        remote: [PureReadProgressSyncRecord]
    ) -> [PureReadProgressSyncRecord] {
        var merged: [String: PureReadProgressSyncRecord] = [:]
        for item in local { merged[item.bookUrl] = item }
        for item in remote {
            if let existing = merged[item.bookUrl] {
                if item.updatedAt > existing.updatedAt {
                    merged[item.bookUrl] = item
                }
            } else {
                merged[item.bookUrl] = item
            }
        }
        return Array(merged.values).sorted { $0.updatedAt > $1.updatedAt }
    }

    public func syncProgressWithICloud(localBooks: [PureReadBook]) -> (pushed: Int, merged: [PureReadProgressSyncRecord]) {
        let cloud = NSUbiquitousKeyValueStore.default
        cloud.synchronize()
        let key = "pureread.progress.v1"

        let localRecords = localBooks.map { book in
            PureReadProgressSyncRecord(
                bookUrl: book.bookUrl,
                bookName: book.name,
                chapterIndex: book.currentChapterIndex,
                chapterPosition: book.currentChapterPosition,
                chapterTitle: book.currentChapterTitle,
                updatedAt: book.lastReadAt ?? book.addedAt
            )
        }
        let remoteRecords: [PureReadProgressSyncRecord]
        if let raw = cloud.data(forKey: key),
           let decoded = try? decoder.decode([PureReadProgressSyncRecord].self, from: raw) {
            remoteRecords = decoded
        } else {
            remoteRecords = []
        }

        let merged = Self.mergeProgressRecords(local: localRecords, remote: remoteRecords)
        if let data = try? encoder.encode(merged) {
            cloud.set(data, forKey: key)
            cloud.synchronize()
        }
        return (merged.count, merged)
    }
}
