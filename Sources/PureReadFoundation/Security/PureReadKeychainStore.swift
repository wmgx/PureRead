import Foundation

/// 纯阅统一本机凭据存储（直接持久化在本机应用配置内，不依赖系统 Keychain 权限）。
public final class PureReadKeychainStore: @unchecked Sendable {
    public static let shared = PureReadKeychainStore(service: "top.wmgx.purereader.secrets")

    private let service: String
    private let fallbackLock = LockedBox<[String: String]>([:])
    private let useMemoryOnly: Bool

    public init(service: String = "top.wmgx.purereader.secrets", useMemoryOnly: Bool = false) {
        self.service = service
        let isXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.useMemoryOnly = useMemoryOnly || isXCTest
    }

    public func saveSecret(_ value: String, namespace: String, account: String) {
        let key = compositeKey(namespace: namespace, account: account)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteSecret(namespace: namespace, account: account)
            return
        }
        fallbackLock.withLock { $0[key] = trimmed }
        guard !useMemoryOnly else { return }
        UserDefaults.standard.set(trimmed, forKey: storageKey(for: key))
    }

    public func loadSecret(namespace: String, account: String) -> String? {
        let key = compositeKey(namespace: namespace, account: account)
        if let cached = fallbackLock.withLock({ $0[key] }) {
            return cached
        }
        guard !useMemoryOnly else { return nil }
        guard let stored = UserDefaults.standard.string(forKey: storageKey(for: key)),
              !stored.isEmpty else {
            return nil
        }
        fallbackLock.withLock { $0[key] = stored }
        return stored
    }

    public func deleteSecret(namespace: String, account: String) {
        let key = compositeKey(namespace: namespace, account: account)
        _ = fallbackLock.withLock { $0.removeValue(forKey: key) }
        guard !useMemoryOnly else { return }
        UserDefaults.standard.removeObject(forKey: storageKey(for: key))
    }

    private func compositeKey(namespace: String, account: String) -> String {
        "\(namespace)::\(account)"
    }

    private func storageKey(for compositeKey: String) -> String {
        "pureread.localSecret.\(service).\(compositeKey)"
    }
}
