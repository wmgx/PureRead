import Foundation
#if SWIFT_PACKAGE
import PureReadFoundation
import PureReadModels
#endif

/// 书源 `loginUi` 表单控件描述（兼容 Legado 标准 `text` / `password` / `button`）。
public struct PureReadSourceLoginField: Identifiable, Equatable, Hashable, Sendable {
    public enum FieldType: String, Codable, Hashable, Sendable {
        case text
        case password
        case button
    }

    public let id: String
    public let name: String
    public let type: FieldType
    public let action: String?

    public init(name: String, type: FieldType, action: String? = nil, index: Int = 0) {
        self.id = "\(index)|\(type.rawValue)|\(name)"
        self.name = name
        self.type = type
        self.action = action
    }
}

/// 单个书源的持久化登录态快照（表单字段 `loginInfo` + 动态登录请求头 `loginHeader`）。
public struct PureReadSourceAuthSnapshot: Codable, Equatable, Sendable {
    public var loginInfo: [String: String]
    public var loginHeader: String?
    public var updatedAt: Date

    public init(
        loginInfo: [String: String] = [:],
        loginHeader: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.loginInfo = loginInfo
        self.loginHeader = loginHeader
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool {
        let hasInfo = loginInfo.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasHeader = !(loginHeader?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return !hasInfo && !hasHeader
    }
}

/// 书源登录态与 `loginUi` 表单持久化存储（承载 `source.getLoginInfoMap()` / `putLoginInfo()` / `getLoginHeader()` / `putLoginHeader()`）。
public final class PureReadSourceAuthStore: @unchecked Sendable {
    public static let shared = PureReadSourceAuthStore()

    private static let kvNamespace = "pureread.source_auth.v1"
    private static let kvSnapshotsKey = "snapshots_v1"

    private struct State {
        var snapshots: [String: PureReadSourceAuthSnapshot] = [:]
        var backingStore: (any PureReadKeyValueStore)?
    }

    private let state = LockedBox(State())

    public init(backingStore: (any PureReadKeyValueStore)? = nil) {
        self.state.withLock { $0.backingStore = backingStore }
    }

    /// 绑定底层 KV 存储并异步预热已落盘的书源登录态。
    public func configure(backingStore: any PureReadKeyValueStore) {
        state.withLock { $0.backingStore = backingStore }
        Task.detached(priority: .utility) { [weak self] in
            await self?.hydrateAll()
        }
    }

    public func hydrateAll() async {
        guard let store = state.withLock({ $0.backingStore }) else { return }
        guard let data = try? await store.readValue(forKey: Self.kvSnapshotsKey, namespace: Self.kvNamespace),
              let loaded = try? JSONDecoder().decode([String: PureReadSourceAuthSnapshot].self, from: data) else {
            return
        }
        state.withLock { box in
            for (k, v) in loaded where box.snapshots[k] == nil {
                box.snapshots[k] = v
            }
        }
    }

    public func snapshot(for sourceURL: String) -> PureReadSourceAuthSnapshot {
        let key = normalizedKey(sourceURL)
        guard !key.isEmpty else { return PureReadSourceAuthSnapshot() }
        return state.withLock { $0.snapshots[key] ?? PureReadSourceAuthSnapshot() }
    }

    public func hasSavedAuth(for sourceURL: String) -> Bool {
        !snapshot(for: sourceURL).isEmpty
    }

    public func loginInfoMap(for sourceURL: String) -> [String: String] {
        snapshot(for: sourceURL).loginInfo
    }

    public func loginInfoJSON(for sourceURL: String) -> String {
        let map = loginInfoMap(for: sourceURL)
        guard !map.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: map, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    public func putLoginInfo(_ values: [String: String], for sourceURL: String) {
        let key = normalizedKey(sourceURL)
        guard !key.isEmpty else { return }
        state.withLock { box in
            var snap = box.snapshots[key] ?? PureReadSourceAuthSnapshot()
            snap.loginInfo = values
            snap.updatedAt = Date()
            box.snapshots[key] = snap
        }
        persistAllAsync()
    }

    public func putLoginInfoJSON(_ rawJSON: String, for sourceURL: String) {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            putLoginInfo([:], for: sourceURL)
            return
        }
        if let parsed = PureReadURLTemplateEngine.parseLenientJSONObject(trimmed) {
            let map = parsed.mapValues(\.stringValue)
            putLoginInfo(map, for: sourceURL)
        }
    }

    public func loginHeader(for sourceURL: String) -> String {
        snapshot(for: sourceURL).loginHeader ?? ""
    }

    public func loginHeaderMap(for sourceURL: String) -> [String: String] {
        let raw = loginHeader(for: sourceURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [:] }
        if let parsed = PureReadURLTemplateEngine.parseLenientJSONObject(raw) {
            var map: [String: String] = [:]
            for (k, v) in parsed {
                let s = v.stringValue
                if !s.isEmpty { map[k] = s }
            }
            return map
        }
        // 兼容直接存入 `k=v; k2=v2` Cookie 字符串
        if raw.contains("=") {
            return ["Cookie": raw]
        }
        return [:]
    }

    public func putLoginHeader(_ rawHeader: String, for sourceURL: String) {
        let key = normalizedKey(sourceURL)
        guard !key.isEmpty else { return }
        let trimmed = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        state.withLock { box in
            var snap = box.snapshots[key] ?? PureReadSourceAuthSnapshot()
            snap.loginHeader = trimmed.isEmpty ? nil : trimmed
            snap.updatedAt = Date()
            box.snapshots[key] = snap
        }
        persistAllAsync()
    }

    public func removeLoginHeader(for sourceURL: String) {
        putLoginHeader("", for: sourceURL)
    }

    public func clearAuth(for sourceURL: String) {
        let key = normalizedKey(sourceURL)
        guard !key.isEmpty else { return }
        state.withLock { box in
            _ = box.snapshots.removeValue(forKey: key)
        }
        persistAllAsync()
    }

    /// 导出全部已保存的书源登录凭证与鉴权请求头 JSON（仅在开启「包含敏感凭据」备份时打包）。
    public func exportSnapshotsData() -> Data? {
        let nonEmpty = state.withLock { $0.snapshots.filter { !$0.value.isEmpty } }
        guard !nonEmpty.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(nonEmpty)
    }

    /// 从备份恢复书源登录凭证与鉴权请求头（增量合并，优先保留新恢复的非空项）。
    public func importSnapshotsData(_ data: Data) {
        guard let decoded = try? JSONDecoder().decode([String: PureReadSourceAuthSnapshot].self, from: data),
              !decoded.isEmpty else { return }
        state.withLock { box in
            for (k, v) in decoded where !v.isEmpty {
                let norm = k.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !norm.isEmpty else { continue }
                box.snapshots[norm] = v
            }
        }
        persistAllAsync()
    }

    private func persistAllAsync() {
        let (store, snapshotCopy) = state.withLock { box -> ((any PureReadKeyValueStore)?, [String: PureReadSourceAuthSnapshot]) in
            (box.backingStore, box.snapshots.filter { !$0.value.isEmpty })
        }
        guard let store else { return }
        Task.detached(priority: .utility) { [weak self] in
            let latest = self?.state.withLock { $0.snapshots.filter { !$0.value.isEmpty } } ?? snapshotCopy
            if latest.isEmpty {
                try? await store.writeValue(nil, forKey: Self.kvSnapshotsKey, namespace: Self.kvNamespace, expiresAt: nil)
            } else if let data = try? JSONEncoder().encode(latest) {
                try? await store.writeValue(data, forKey: Self.kvSnapshotsKey, namespace: Self.kvNamespace, expiresAt: nil)
            }
        }
    }

    private func normalizedKey(_ sourceURL: String) -> String {
        sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - `loginUi` 解析与登录脚本执行

    /// 识别导出书源中形如 `"null"`、`"{}"`、`{"url":"null"}` 的空占位 `loginUrl`。
    public static func isPlaceholderNullLoginURL(_ rawLoginUrl: String?) -> Bool {
        guard let raw = rawLoginUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        let lower = raw.lowercased()
        if lower == "null" || lower == "undefined" || lower == "{}" || lower == "[]" {
            return true
        }
        if raw.hasPrefix("{"), raw.hasSuffix("}"),
           let dict = PureReadURLTemplateEngine.parseLenientJSONObject(raw) {
            if dict.isEmpty { return true }
            let urlVal = dict["url"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if dict.count == 1 && (urlVal.isEmpty || urlVal == "null" || urlVal == "undefined") {
                return true
            }
        }
        return false
    }

    /// 判断书源是否配置了真实有效的登录能力（`loginUi`、有效网页 `loginUrl` 或 JS `loginUrl`）。
    public static func hasEffectiveLoginConfig(for source: PureReadBookSource) -> Bool {
        let hasUI = !(source.extraFields["loginUi"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasUI || isJSLoginScript(source.loginUrl) || webLoginURL(for: source) != nil
    }

    /// 判断书源 `loginUrl` 是否为 JS 登录脚本库（如 `function login(){...}`）而非网页登录链接。
    public static func isJSLoginScript(_ rawLoginUrl: String?) -> Bool {
        guard let raw = rawLoginUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !isPlaceholderNullLoginURL(raw) else {
            return false
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return false
        }
        return lower.hasPrefix("@js:")
            || lower.hasPrefix("<js>")
            || lower.contains("function ")
            || lower.contains("=>")
            || lower.hasPrefix("//")
            || lower.hasPrefix("/*")
            || lower.contains("var ")
            || lower.contains("let ")
            || lower.contains("const ")
    }

    /// 判断书源是否声明了可打开的网页登录地址。
    public static func webLoginURL(for source: PureReadBookSource) -> URL? {
        guard let raw = source.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !isPlaceholderNullLoginURL(raw),
              !isJSLoginScript(raw) else {
            return nil
        }
        let cleanBase = source.bookSourceUrl.split(separator: "#", maxSplits: 1).first.map(String.init) ?? source.bookSourceUrl
        return URL(string: raw, relativeTo: URL(string: cleanBase))?.absoluteURL
    }

    /// 解析书源 `loginUi` 控件列表（兼容标准 JSON 数组、JS 单引号/无引号对象数组、`@js:` 动态生成，以及无 `loginUi` 但含 JS `login()` 脚本的自动表单提取）。
    public static func parseLoginUI(
        for source: PureReadBookSource,
        ruleEngine: PureReadRuleEngine? = nil
    ) async -> [PureReadSourceLoginField] {
        let rawValue = source.extraFields["loginUi"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rawValue.isEmpty {
            var rawJSON = rawValue
            let lower = rawValue.lowercased()
            if (lower.hasPrefix("@js:") || (lower.contains("<js>") && lower.contains("</js>"))),
               let ruleEngine {
                let ctx = PureReadJSContext(baseUrl: source.bookSourceUrl, source: source)
                if let evaluated = try? await ruleEngine.evaluateString(rule: rawValue, input: "", context: ctx),
                   !evaluated.isEmpty {
                    rawJSON = evaluated
                }
            }
            let parsed = parseLoginUIJSON(rawJSON)
            if !parsed.isEmpty {
                return parsed
            }
        }

        if isJSLoginScript(source.loginUrl) {
            return inferLoginFieldsFromJSScript(loginUrl: source.loginUrl ?? "", jsLib: source.jsLib)
        }
        return []
    }

    /// 从无 `loginUi` 的 JS 登录脚本中自动提取 `getLoginInfoMap().get("...")` 引用的字段并附带登录执行按钮。
    public static func inferLoginFieldsFromJSScript(
        loginUrl: String,
        jsLib: String? = nil
    ) -> [PureReadSourceLoginField] {
        let combined = [loginUrl, jsLib ?? ""].joined(separator: "\n")
        let patterns = [
            #"getLoginInfoMap\s*\(\s*\)\s*\.\s*get\s*\(\s*['"]([^'"]+)['"]\s*\)"#,
            #"getLoginInfoMap\s*\(\s*\)\s*\[\s*['"]([^'"]+)['"]\s*\]"#,
            #"\b(?:info|loginInfo|map|user)\s*\.\s*get\s*\(\s*['"]([^'"]+)['"]\s*\)"#,
            #"JSON\.parse\s*\(\s*source\.getLoginInfo\s*\(\s*\)\s*\)\s*\[\s*['"]([^'"]+)['"]\s*\]"#
        ]
        var hits: [(location: Int, key: String)] = []
        let range = NSRange(combined.startIndex..., in: combined)
        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat, options: []) else { continue }
            for match in regex.matches(in: combined, range: range) {
                guard match.numberOfRanges > 1,
                      let keyRange = Range(match.range(at: 1), in: combined) else { continue }
                let key = String(combined[keyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    hits.append((match.range.location, key))
                }
            }
        }
        hits.sort { $0.location < $1.location }
        var extractedKeys: [String] = []
        var seen = Set<String>()
        for hit in hits where seen.insert(hit.key).inserted {
            extractedKeys.append(hit.key)
        }
        if extractedKeys.isEmpty {
            extractedKeys = ["用户名", "密码"]
        }

        var fields: [PureReadSourceLoginField] = []
        for (idx, key) in extractedKeys.enumerated() {
            let lower = key.lowercased()
            let isSecret = key.contains("密码")
                || key.contains("口令")
                || key.contains("密钥")
                || lower.contains("pwd")
                || lower.contains("pass")
                || lower.contains("token")
                || lower.contains("secret")
            fields.append(PureReadSourceLoginField(
                name: key,
                type: isSecret ? .password : .text,
                action: nil,
                index: idx
            ))
        }
        fields.append(PureReadSourceLoginField(
            name: "执行登录脚本",
            type: .button,
            action: "if (typeof login === 'function') { login(); }",
            index: fields.count
        ))
        return fields
    }

    public static func parseLoginUIJSON(_ raw: String) -> [PureReadSourceLoginField] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return [] }

        let arrayVal: [PureJSONValue]
        if case .array(let items) = try? PureJSONValue.decode(string: trimmed) {
            arrayVal = items
        } else if let wrapped = PureReadURLTemplateEngine.parseLenientJSONObject("{\"items\":\(trimmed)}"),
                  case .array(let items) = wrapped["items"] {
            arrayVal = items
        } else {
            return []
        }

        var fields: [PureReadSourceLoginField] = []
        for (idx, item) in arrayVal.enumerated() {
            guard case .object(let dict) = item else { continue }
            if let name = dict["name"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                let rawType = (dict["type"]?.stringValue ?? "text").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let fieldType: PureReadSourceLoginField.FieldType
                switch rawType {
                case "password": fieldType = .password
                case "button": fieldType = .button
                default: fieldType = .text
                }
                let action = dict["action"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                fields.append(PureReadSourceLoginField(
                    name: name,
                    type: fieldType,
                    action: (action?.isEmpty == false) ? action : nil,
                    index: idx
                ))
            } else if dict.count == 1, let (k, v) = dict.first {
                // 兼容简写 `{"登录账号": "login()"}` 按钮定义
                let name = k.trimmingCharacters(in: .whitespacesAndNewlines)
                let action = v.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    fields.append(PureReadSourceLoginField(
                        name: name,
                        type: .button,
                        action: action.isEmpty ? nil : action,
                        index: idx
                    ))
                }
            }
        }
        return fields
    }

    /// 保存表单信息并在配置了 JS `loginUrl` / 按钮 `action` 时执行登录脚本。
    public static func executeLoginAction(
        action: String?,
        source: PureReadBookSource,
        formValues: [String: String],
        ruleEngine: PureReadRuleEngine,
        authStore: PureReadSourceAuthStore = .shared
    ) async throws -> String {
        authStore.putLoginInfo(formValues, for: source.bookSourceUrl)

        let trimmedAction = action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawLogin = source.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 若按钮 action 本身是 HTTP 链接，直接返回提示由上层打开网页
        if trimmedAction.lowercased().hasPrefix("http://") || trimmedAction.lowercased().hasPrefix("https://") {
            return trimmedAction
        }

        var scriptParts: [String] = []
        if isJSLoginScript(rawLogin) {
            var cleaned = rawLogin
            if cleaned.lowercased().hasPrefix("@js:") {
                cleaned = String(cleaned.dropFirst(4))
            } else if cleaned.lowercased().hasPrefix("<js>") && cleaned.lowercased().hasSuffix("</js>") {
                cleaned = String(cleaned.dropFirst(4).dropLast(5))
            }
            scriptParts.append(cleaned)
        }

        if !trimmedAction.isEmpty {
            scriptParts.append(trimmedAction)
        } else if !scriptParts.isEmpty {
            scriptParts.append("if (typeof login === 'function') { login(); }")
        }

        guard !scriptParts.isEmpty else {
            return "已保存登录信息"
        }

        let combinedScript = "@js:\n" + scriptParts.joined(separator: "\n")
        let ctx = PureReadJSContext(
            baseUrl: source.bookSourceUrl,
            source: source,
            variables: formValues
        )
        let output = try await ruleEngine.evaluateString(rule: combinedScript, input: "", context: ctx)
        return output.isEmpty ? "已执行登录操作" : output
    }
}
