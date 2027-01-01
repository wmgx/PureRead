import Foundation
import PureReadFoundation
import PureReadModels
import PureReadStorage

/// 远端语音服务的可用音色条目。
public struct PureReadTTSVoiceOption: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let locale: String
    public let gender: String?

    public init(id: String, displayName: String, locale: String = "zh-CN", gender: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.locale = locale
        self.gender = gender
    }
}

public enum PureReadTTSError: Error, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case httpStatus(Int, String)
    case nonAudioResponse(String)
    case emptyAudio

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let msg): return "语音服务地址无效：\(msg)"
        case .httpStatus(let code, let reason): return "语音服务返回 HTTP \(code)：\(reason)"
        case .nonAudioResponse(let reason): return "语音服务未返回有效音频：\(reason)"
        case .emptyAudio: return "语音服务返回了空音频数据"
        }
    }
}

/// 独立自研在线 HTTP TTS 服务引擎：
/// - 仅填域名时自动补全 `https://`；
/// - 修改地址时只替换接口地址字面量，保留原规则与音色配置；
/// - 自动识别并拒绝 HTTP 200 返回的错误 JSON / HTML，提取简短错误原因；
/// - 支持自建兼容服务（如 `https://tts.wmgx.top`）音色列表查询与音频合成。
public actor PureReadHttpTTSService {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// 规范化服务地址：仅填域名时默认补全 HTTPS；自动兼容 `@js:` 或 `url,{json}` 脚本模板。
    public nonisolated static func normalizeEndpoint(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let unescaped = trimmed.replacingOccurrences(of: "\\/", with: "/")
        if unescaped.lowercased().hasPrefix("@js:") || unescaped.contains(",{") || unescaped.contains("\n") {
            if let regex = try? NSRegularExpression(pattern: #"https?://[^\s"',}\]]+"#),
               let match = regex.firstMatch(in: unescaped, range: NSRange(unescaped.startIndex..., in: unescaped)),
               let range = Range(match.range, in: unescaped) {
                var extracted = String(unescaped[range])
                while extracted.hasSuffix("/") || extracted.hasSuffix(",") {
                    extracted.removeLast()
                }
                return extracted
            }
        }

        let lower = unescaped.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return unescaped.hasSuffix("/") ? String(unescaped.dropLast()) : unescaped
        }
        let cleaned = unescaped.hasSuffix("/") ? String(unescaped.dropLast()) : unescaped
        return "https://\(cleaned)"
    }

    /// 替换现有模板中的接口地址字面量，保留原请求模板、头与音色参数。
    public nonisolated static func replacingEndpointLiteral(in template: String, oldEndpoint: String, newEndpoint: String) -> String {
        let normOld = normalizeEndpoint(oldEndpoint)
        let normNew = normalizeEndpoint(newEndpoint)
        guard !normOld.isEmpty, !normNew.isEmpty else { return template }
        if template.contains(normOld) {
            return template.replacingOccurrences(of: normOld, with: normNew)
        }
        if template.contains(oldEndpoint) && !oldEndpoint.isEmpty {
            return template.replacingOccurrences(of: oldEndpoint, with: normNew)
        }
        return template
    }

    /// 校验响应字节是否为有效音频（显式拒绝 HTTP 200 的 JSON / HTML / 纯文本错误体）。
    public nonisolated static func validateAudioPayload(data: Data, contentType: String?) throws {
        guard !data.isEmpty else { throw PureReadTTSError.emptyAudio }

        let lowerCT = (contentType ?? "").lowercased()
        let prefixText = String(decoding: data.prefix(512), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if lowerCT.contains("application/json") || lowerCT.contains("text/html") || lowerCT.contains("text/plain")
            || prefixText.hasPrefix("{") || prefixText.hasPrefix("[")
            || prefixText.lowercased().hasPrefix("<!doctype") || prefixText.lowercased().hasPrefix("<html") {
            let reason = extractBriefErrorReason(from: data, fallback: "返回了非音频响应")
            throw PureReadTTSError.nonAudioResponse(reason)
        }

        // 检查常见音频魔数（ID3 / MP3 sync / RIFF WAV / OggS / fLaC / M4A ftyp / WebM）
        if data.count >= 4 {
            let b = [UInt8](data.prefix(12))
            let isID3 = b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33
            let isMP3Sync = b[0] == 0xFF && (b[1] & 0xE0) == 0xE0
            let isRIFF = b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
            let isOgg = b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53
            let isFLAC = b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43
            let isMP4 = b.count >= 8 && b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70
            let isAudioHeader = lowerCT.hasPrefix("audio/") || lowerCT.contains("octet-stream")
            if !(isID3 || isMP3Sync || isRIFF || isOgg || isFLAC || isMP4 || isAudioHeader) {
                throw PureReadTTSError.nonAudioResponse("无法识别的音频格式")
            }
        }
    }

    /// 从错误 JSON / HTML 中提取简短可读原因，不展示整段原始 JSON。
    public nonisolated static func extractBriefErrorReason(from data: Data, fallback: String) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let keys = ["message", "msg", "error", "detail", "reason", "err_msg"]
            for key in keys {
                if let str = obj[key] as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return truncateReason(str)
                }
                if let nested = obj[key] as? [String: Any] {
                    for subKey in keys {
                        if let str = nested[subKey] as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return truncateReason(str)
                        }
                    }
                }
            }
        }
        let raw = String(decoding: data.prefix(200), as: UTF8.self)
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && !raw.hasPrefix("{") {
            return truncateReason(raw)
        }
        return fallback
    }

    private nonisolated static func truncateReason(_ text: String) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 72 { return cleaned }
        return String(cleaned.prefix(69)) + "…"
    }

    /// 获取远端自建服务音色列表（支持中文显示名提取）。
    public func fetchVoices(endpoint: String, apiKey: String?) async throws -> [PureReadTTSVoiceOption] {
        let normalized = Self.normalizeEndpoint(endpoint)
        guard !normalized.isEmpty else { throw PureReadTTSError.invalidEndpoint("地址为空") }

        let base: String
        if let url = URL(string: normalized),
           let scheme = url.scheme,
           let host = url.host,
           (normalized.hasSuffix("/v1/audio/speech") || normalized.hasSuffix("/audio/speech") || normalized.hasSuffix("/speech") || normalized.hasSuffix("/tts") || normalized.hasSuffix("/synthesize")) {
            let portSuffix = url.port.map { ":\($0)" } ?? ""
            base = "\(scheme)://\(host)\(portSuffix)"
        } else {
            base = normalized
        }

        let candidatePaths = ["/v1/voices", "/api/voices", "/voices", "/api/tts/voices"]
        var lastError: Error = PureReadTTSError.invalidEndpoint("无法获取音色列表")

        for path in candidatePaths {
            guard let url = URL(string: base + path) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 12
            if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                req.setValue(key, forHTTPHeaderField: "X-API-Key")
            }
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 401 || http.statusCode == 403 {
                    let reason = Self.extractBriefErrorReason(from: data, fallback: "密钥校验失败，请检查访问密钥")
                    throw PureReadTTSError.httpStatus(http.statusCode, reason)
                }
                guard (200...299).contains(http.statusCode) else {
                    lastError = PureReadTTSError.httpStatus(http.statusCode, Self.extractBriefErrorReason(from: data, fallback: "请求失败"))
                    continue
                }
                let parsed = Self.parseVoicesJSON(data)
                if !parsed.isEmpty { return parsed }
            } catch let err as PureReadTTSError {
                if case .httpStatus(let code, _) = err, code == 401 || code == 403 {
                    throw err
                }
                lastError = err
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// 严格用于 GET 查询参数值的字符集（RFC 3986 unreserved），确保 `&`、`=`、`+`、`#`、`%`、`?`、`/` 与非 ASCII 字符全部百分号编码。
    private static let strictQueryValueAllowed: CharacterSet = {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return allowed
    }()

    /// 对 GET 模板中的查询参数值（如 `{{speakText}}`、`{{voice}}`）执行严格百分号编码。
    public nonisolated static func encodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: strictQueryValueAllowed) ?? value
    }

    /// 根据 GET 模板解析并构造合法请求 URL（对文本与音色均执行严格查询值编码）。
    public nonisolated static func resolveGETURL(
        template: String,
        text: String,
        speechRate: Double = 1.0,
        voice: String
    ) -> URL? {
        let base = normalizeEndpoint(template)
        guard !base.isEmpty, base.contains("{{speakText}}") || base.contains("{{text}}") else {
            return nil
        }
        let encodedText = encodeQueryValue(text)
        let encodedVoice = encodeQueryValue(voice)
        let resolvedURLStr = base
            .replacingOccurrences(of: "{{speakText}}", with: encodedText)
            .replacingOccurrences(of: "{{text}}", with: encodedText)
            .replacingOccurrences(of: "{{speakSpeed}}", with: String(Int((speechRate * 10).rounded())))
            .replacingOccurrences(of: "{{voice}}", with: encodedVoice)
        return URL(string: resolvedURLStr)
    }

    /// 合成音频数据并完成有效性验证。
    public func synthesize(
        config: PureReadTTSEngineConfig,
        text: String,
        speechRate: Double = 1.0,
        voiceOverride: String? = nil,
        apiKey: String? = nil
    ) async throws -> Data {
        let base = Self.normalizeEndpoint(config.urlTemplate)
        guard !base.isEmpty else { throw PureReadTTSError.invalidEndpoint("请配置有效的语音服务地址") }

        let activeVoice = voiceOverride ?? config.voiceID ?? "zh-CN-XiaoxiaoNeural"
        let request: URLRequest
        if base.contains("{{speakText}}") || base.contains("{{text}}") {
            guard let url = Self.resolveGETURL(
                template: base,
                text: text,
                speechRate: speechRate,
                voice: activeVoice
            ) else {
                throw PureReadTTSError.invalidEndpoint("请求模板无法生成合法 URL")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            applyHeaders(&req, config: config, apiKey: apiKey)
            request = req
        } else {
            let synthURLString = (base.hasSuffix("/speech") || base.hasSuffix("/tts") || base.hasSuffix("/synthesize"))
                ? base
                : base + "/v1/audio/speech"
            guard let url = URL(string: synthURLString) else {
                throw PureReadTTSError.invalidEndpoint("无法构造合成接口地址")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            applyHeaders(&req, config: config, apiKey: apiKey)
            let body: [String: Any] = [
                "model": "tts-1",
                "input": text,
                "text": text,
                "voice": activeVoice,
                "speed": speechRate,
                "response_format": "mp3"
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            request = req
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PureReadTTSError.nonAudioResponse("无 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let reason = Self.extractBriefErrorReason(from: data, fallback: "服务拒绝请求")
            throw PureReadTTSError.httpStatus(http.statusCode, reason)
        }
        try Self.validateAudioPayload(data: data, contentType: http.value(forHTTPHeaderField: "Content-Type"))
        return data
    }

    private func applyHeaders(_ req: inout URLRequest, config: PureReadTTSEngineConfig, apiKey: String?) {
        req.timeoutInterval = 20
        if let rawHeaders = config.headerJSON,
           let data = rawHeaders.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            for (k, v) in dict { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue(key, forHTTPHeaderField: "X-API-Key")
        }
    }

    public nonisolated static func parseVoicesJSON(_ data: Data) -> [PureReadTTSVoiceOption] {
        guard let raw = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let items: [[String: Any]]
        if let arr = raw as? [[String: Any]] {
            items = arr
        } else if let dict = raw as? [String: Any] {
            items = (dict["voices"] as? [[String: Any]])
                ?? (dict["data"] as? [[String: Any]])
                ?? (dict["items"] as? [[String: Any]])
                ?? []
        } else {
            return []
        }
        return items.compactMap { item in
            guard let id = (item["id"] as? String)
                    ?? (item["ShortName"] as? String)
                    ?? (item["voice_id"] as? String)
                    ?? (item["name"] as? String),
                  !id.isEmpty else { return nil }
            let display = (item["localName"] as? String)
                ?? (item["LocalName"] as? String)
                ?? (item["displayName"] as? String)
                ?? (item["zhName"] as? String)
                ?? (item["label"] as? String)
                ?? (item["name"] as? String)
                ?? id
            let locale = (item["locale"] as? String) ?? (item["Locale"] as? String) ?? "zh-CN"
            let gender = (item["gender"] as? String) ?? (item["Gender"] as? String)
            return PureReadTTSVoiceOption(id: id, displayName: display, locale: locale, gender: gender)
        }
    }
}

/// 持久化 TTS 引擎配置与密钥管理（密钥仅存于本地应用配置中，取消编辑绝不覆盖已保存密钥）。
public actor PureReadTTSConfigStore {
    private let kvStore: PureReadKeyValueEngine
    private let namespace = "tts_configs"
    private let keysNamespace = "tts_secrets"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(kvStore: PureReadKeyValueEngine) {
        self.kvStore = kvStore
    }

    /// 严格加载 TTS 引擎列表：仅当存储中确实无该键时返回空数组，读取或解码失败（含任务取消）均抛出错误，
    /// 避免调用方把临时失败误判为空配置从而覆盖内存或磁盘状态。
    public func loadEnginesThrowing() async throws -> [PureReadTTSEngineConfig] {
        guard let data = try await kvStore.readValue(forKey: "engines", namespace: namespace) else {
            return []
        }
        return try decoder.decode([PureReadTTSEngineConfig].self, from: data)
    }

    public func loadEngines() async -> [PureReadTTSEngineConfig] {
        (try? await loadEnginesThrowing()) ?? []
    }

    public func saveEngine(_ engine: PureReadTTSEngineConfig, setAsDefault: Bool = false) async throws {
        var list = try await loadEnginesThrowing()
        if setAsDefault {
            for idx in list.indices { list[idx].isDefault = false }
        }
        var target = engine
        if setAsDefault { target.isDefault = true }
        if let idx = list.firstIndex(where: { $0.id == target.id }) {
            list[idx] = target
        } else {
            list.append(target)
        }
        let data = try encoder.encode(list)
        try await kvStore.writeValue(data, forKey: "engines", namespace: namespace)
    }

    public func deleteEngine(id: Int64) async throws {
        var list = try await loadEnginesThrowing()
        list.removeAll { $0.id == id }
        let data = try encoder.encode(list)
        try await kvStore.writeValue(data, forKey: "engines", namespace: namespace)
        PureReadKeychainStore.shared.deleteSecret(namespace: keysNamespace, account: String(id))
    }

    public func saveAPIKey(_ apiKey: String, forEngineId id: Int64) async throws {
        PureReadKeychainStore.shared.saveSecret(apiKey, namespace: keysNamespace, account: String(id))
    }

    public func loadAPIKey(forEngineId id: Int64) async -> String? {
        PureReadKeychainStore.shared.loadSecret(namespace: keysNamespace, account: String(id))
    }
}
