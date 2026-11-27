import Foundation
#if canImport(Security)
import Security
#endif

/// 纯阅统一敏感凭据存储（iOS / macOS 优先写入系统 Keychain，非签名无头测试环境自动回退到进程内内存存储，绝不向 SQLite 明文落盘）。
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

        #if canImport(Security)
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
        #endif
    }

    public func loadSecret(namespace: String, account: String) -> String? {
        let key = compositeKey(namespace: namespace, account: account)
        if let cached = fallbackLock.withLock({ $0[key] }) {
            return cached
        }
        guard !useMemoryOnly else { return nil }

        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let decoded = String(data: data, encoding: .utf8),
              !decoded.isEmpty else {
            return nil
        }
        fallbackLock.withLock { $0[key] = decoded }
        return decoded
        #else
        return nil
        #endif
    }

    public func deleteSecret(namespace: String, account: String) {
        let key = compositeKey(namespace: namespace, account: account)
        _ = fallbackLock.withLock { $0.removeValue(forKey: key) }
        guard !useMemoryOnly else { return }

        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        #endif
    }

    private func compositeKey(namespace: String, account: String) -> String {
        "\(namespace)::\(account)"
    }
}
