import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

/// 按书源作用域 (`scopeID`) 隔离的 RFC 6265 Cookie 存储：
/// - 不同书源各自持有独立 Cookie 命名空间，彻底消除 `HTTPCookieStorage.shared` 跨源串扰；
/// - 正确处理域名后缀匹配、路径前缀匹配、Secure 限制、Max-Age / Expires 过期与同键覆盖；
/// - 可选挂载 `PureReadKeyValueStore` 做持久化落盘。
public actor PureReadScopedCookieJar: PureReadCookieJar {
    public struct StoredCookie: Codable, Equatable, Sendable {
        public var name: String
        public var value: String
        public var domain: String
        public var hostOnly: Bool
        public var path: String
        public var expiresAt: Date?
        public var isSecure: Bool
        public var isHTTPOnly: Bool

        public init(
            name: String,
            value: String,
            domain: String,
            hostOnly: Bool,
            path: String,
            expiresAt: Date? = nil,
            isSecure: Bool = false,
            isHTTPOnly: Bool = false
        ) {
            self.name = name
            self.value = value
            self.domain = domain
            self.hostOnly = hostOnly
            self.path = path
            self.expiresAt = expiresAt
            self.isSecure = isSecure
            self.isHTTPOnly = isHTTPOnly
        }

        public var identityKey: String {
            "\(domain)|\(path)|\(name)"
        }

        public func isExpired(asOf now: Date) -> Bool {
            if let expiresAt, expiresAt <= now { return true }
            return false
        }

        public func matches(url: URL, now: Date) -> Bool {
            guard !isExpired(asOf: now), let host = url.host?.lowercased() else { return false }
            if isSecure, url.scheme?.lowercased() != "https" {
                return false
            }
            let domainMatch: Bool
            if hostOnly {
                domainMatch = host == domain
            } else {
                domainMatch = host == domain || host.hasSuffix(".\(domain)")
            }
            guard domainMatch else { return false }

            let requestPath = url.path.isEmpty ? "/" : url.path
            if requestPath == path { return true }
            if path == "/" { return true }
            if requestPath.hasPrefix(path) {
                if path.hasSuffix("/") { return true }
                let nextIndex = requestPath.index(requestPath.startIndex, offsetBy: path.count)
                return nextIndex < requestPath.endIndex && requestPath[nextIndex] == "/"
            }
            return false
        }
    }

    private static let globalScope = "__global__"
    private static let kvNamespace = "pureread.cookies.v1"

    private var buckets: [String: [String: StoredCookie]] = [:]
    private let backingStore: (any PureReadKeyValueStore)?
    private let nowProvider: @Sendable () -> Date

    public init(
        backingStore: (any PureReadKeyValueStore)? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.backingStore = backingStore
        self.nowProvider = nowProvider
    }

    public func cookieHeader(for url: URL, scopeID: String?) async -> String? {
        let scope = normalizedScope(scopeID)
        await hydrateScopeIfNeeded(scope)
        let now = nowProvider()

        guard var bucket = buckets[scope], !bucket.isEmpty else { return nil }
        var expiredKeys: [String] = []
        var matched: [StoredCookie] = []

        for (key, cookie) in bucket {
            if cookie.isExpired(asOf: now) {
                expiredKeys.append(key)
            } else if cookie.matches(url: url, now: now) {
                matched.append(cookie)
            }
        }

        if !expiredKeys.isEmpty {
            for key in expiredKeys { bucket.removeValue(forKey: key) }
            buckets[scope] = bucket
            await persistScope(scope)
        }

        guard !matched.isEmpty else { return nil }
        // 按更具体路径优先排序（RFC 6265 §5.4）
        matched.sort { lhs, rhs in
            if lhs.path.count != rhs.path.count { return lhs.path.count > rhs.path.count }
            return lhs.name < rhs.name
        }
        return matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    public func storeResponseHeaders(_ headers: [String: String], for url: URL, scopeID: String?) async {
        let rawSetCookies = headers.compactMap { key, value -> String? in
            key.caseInsensitiveCompare("Set-Cookie") == .orderedSame ? value : nil
        }
        guard !rawSetCookies.isEmpty else { return }

        let now = nowProvider()
        var parsed: [StoredCookie] = []
        for header in rawSetCookies {
            for item in Self.splitCombinedSetCookieHeader(header) {
                if let cookie = Self.parseSetCookie(item, for: url, now: now) {
                    parsed.append(cookie)
                }
            }
        }
        guard !parsed.isEmpty else { return }

        let scope = normalizedScope(scopeID)
        await hydrateScopeIfNeeded(scope)
        var bucket = buckets[scope] ?? [:]
        for cookie in parsed {
            if cookie.isExpired(asOf: now) {
                bucket.removeValue(forKey: cookie.identityKey)
            } else {
                bucket[cookie.identityKey] = cookie
            }
        }
        buckets[scope] = bucket
        await persistScope(scope)
    }

    public func setManualCookieHeader(_ cookieString: String, for url: URL, scopeID: String?) async {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return }
        let scope = normalizedScope(scopeID)
        await hydrateScopeIfNeeded(scope)
        var bucket = buckets[scope] ?? [:]
        for pair in cookieString.split(separator: ";") {
            let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let cookie = StoredCookie(
                name: name,
                value: value,
                domain: host,
                hostOnly: true,
                path: "/"
            )
            bucket[cookie.identityKey] = cookie
        }
        buckets[scope] = bucket
        await persistScope(scope)
    }

    public func clear(scopeID: String?) async {
        if let scopeID {
            let scope = normalizedScope(scopeID)
            buckets.removeValue(forKey: scope)
            try? await backingStore?.writeValue(nil, forKey: scope, namespace: Self.kvNamespace, expiresAt: nil)
        } else {
            buckets.removeAll()
            try? await backingStore?.removeNamespace(Self.kvNamespace)
        }
    }

    public func storedCookieCount(scopeID: String?) -> Int {
        buckets[normalizedScope(scopeID)]?.count ?? 0
    }

    private func normalizedScope(_ scopeID: String?) -> String {
        let trimmed = scopeID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? Self.globalScope : trimmed
    }

    private func hydrateScopeIfNeeded(_ scope: String) async {
        guard buckets[scope] == nil, let backingStore else { return }
        guard let data = try? await backingStore.readValue(forKey: scope, namespace: Self.kvNamespace),
              let decoded = try? JSONDecoder().decode([StoredCookie].self, from: data) else {
            buckets[scope] = [:]
            return
        }
        buckets[scope] = Dictionary(uniqueKeysWithValues: decoded.map { ($0.identityKey, $0) })
    }

    private func persistScope(_ scope: String) async {
        guard let backingStore else { return }
        let items = Array((buckets[scope] ?? [:]).values)
        if items.isEmpty {
            try? await backingStore.writeValue(nil, forKey: scope, namespace: Self.kvNamespace, expiresAt: nil)
        } else if let data = try? JSONEncoder().encode(items) {
            try? await backingStore.writeValue(data, forKey: scope, namespace: Self.kvNamespace, expiresAt: nil)
        }
    }

    /// 处理 URLSession `allHeaderFields` 将多条 `Set-Cookie` 用逗号合并的经典坑（避免误切 `Expires=Wed, 21 Oct ...` 中的逗号）。
    static func splitCombinedSetCookieHeader(_ header: String) -> [String] {
        var result: [String] = []
        var current = ""
        let chars = Array(header)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "," {
                // 检查逗号后到下一个 `=` 或 `;` 之前是否像新的 cookie 键（非日期片段）
                let rest = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces)
                let beforeSemi = rest.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                let looksLikeNextCookie = beforeSemi.contains("=")
                    && !beforeSemi.lowercased().hasPrefix("expires=")
                    && !(beforeSemi.first?.isNumber ?? false)
                if looksLikeNextCookie {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { result.append(trimmed) }
                    current = ""
                    i += 1
                    continue
                }
            }
            current.append(ch)
            i += 1
        }
        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty { result.append(trailing) }
        return result
    }

    static func parseSetCookie(_ raw: String, for url: URL, now: Date) -> StoredCookie? {
        guard let requestHost = url.host?.lowercased(), !requestHost.isEmpty else { return nil }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = segments.first, let eq = first.firstIndex(of: "=") else { return nil }
        let name = String(first[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(first[first.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        var domain = requestHost
        var hostOnly = true
        var path = defaultPath(for: url)
        var expiresAt: Date?
        var hasMaxAge = false
        var isSecure = false
        var isHTTPOnly = false

        for attr in segments.dropFirst() {
            let parts = attr.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let key = parts[0].lowercased()
            let val = parts.count > 1 ? parts[1] : ""
            switch key {
            case "domain":
                let cleaned = val.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                if !cleaned.isEmpty, requestHost == cleaned || requestHost.hasSuffix(".\(cleaned)") {
                    domain = cleaned
                    hostOnly = false
                }
            case "path":
                if val.hasPrefix("/") {
                    path = val
                }
            case "max-age":
                if let seconds = Double(val) {
                    hasMaxAge = true
                    expiresAt = seconds <= 0 ? Date.distantPast : now.addingTimeInterval(seconds)
                }
            case "expires":
                if !hasMaxAge, let parsedDate = parseHTTPDate(val) {
                    expiresAt = parsedDate
                }
            case "secure":
                isSecure = true
            case "httponly":
                isHTTPOnly = true
            default:
                break
            }
        }

        return StoredCookie(
            name: name,
            value: value,
            domain: domain,
            hostOnly: hostOnly,
            path: path,
            expiresAt: expiresAt,
            isSecure: isSecure,
            isHTTPOnly: isHTTPOnly
        )
    }

    private static func defaultPath(for url: URL) -> String {
        let p = url.path
        guard p.hasPrefix("/"), p.count > 1 else { return "/" }
        if let lastSlash = p.lastIndex(of: "/"), lastSlash != p.startIndex {
            return String(p[..<lastSlash])
        }
        return "/"
    }

    private static func parseHTTPDate(_ raw: String) -> Date? {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, dd-MMM-yyyy HH:mm:ss zzz",
            "EEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return date
            }
        }
        return nil
    }
}
