import Foundation

/// 纯阅统一本机凭据存储（直接持久化在本机应用配置内，不依赖系统 Keychain 权限）。
public final class PureReadKeychainStore: @unchecked Sendable {
    public static let shared = PureReadKeychainStore(service: "top.wmgx.purereader.secrets")

    private let service: String
    private let fallbackLock = LockedBox<[String: String]>([:])
    private let useMemoryOnly: Bool

    public var isMemoryOnly: Bool { useMemoryOnly }

    public init(service: String = "top.wmgx.purereader.secrets", useMemoryOnly: Bool = false) {
        self.service = service
        let isXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        self.useMemoryOnly = useMemoryOnly || isXCTest
    }

    @discardableResult
    public func saveSecret(_ value: String, namespace: String, account: String) -> Bool {
        let key = compositeKey(namespace: namespace, account: account)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = trimmed.isEmpty ? nil : trimmed
        return fallbackLock.withLock { cache in
            if !useMemoryOnly {
                let defaults = UserDefaults.standard
                let field = storageKey(for: key)
                if defaults.string(forKey: field) != expected {
                    if let expected {
                        defaults.set(expected, forKey: field)
                    } else {
                        defaults.removeObject(forKey: field)
                    }
                    guard defaults.string(forKey: field) == expected else { return false }
                }
            }
            cache[key] = expected
            return true
        }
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
        let defaultsKey = storageKey(for: key)
        guard UserDefaults.standard.object(forKey: defaultsKey) != nil else { return }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    private func compositeKey(namespace: String, account: String) -> String {
        "\(namespace)::\(account)"
    }

    private func storageKey(for compositeKey: String) -> String {
        "pureread.localSecret.\(service).\(compositeKey)"
    }
}
