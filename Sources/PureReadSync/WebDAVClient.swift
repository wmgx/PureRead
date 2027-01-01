import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WebDAVAccount: Codable, Hashable, Sendable {
    public var url: String
    public var username: String
    public var password: String
    public var subDirectory: String

    public init(
        url: String,
        username: String,
        password: String,
        subDirectory: String = "pureread"
    ) {
        self.url = url
        self.username = username
        self.password = password
        self.subDirectory = subDirectory
    }

    public var normalizedSubDirectory: String {
        subDirectory
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

public struct WebDAVEntry: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var href: String
    public var size: Int64
    public var modifiedAt: Date?
    public var isDirectory: Bool

    public init(
        id: String,
        name: String,
        href: String,
        size: Int64 = 0,
        modifiedAt: Date? = nil,
        isDirectory: Bool = false
    ) {
        self.id = id
        self.name = name
        self.href = href
        self.size = size
        self.modifiedAt = modifiedAt
        self.isDirectory = isDirectory
    }
}

public enum WebDAVError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case unauthorized
    case forbidden
    case notFound
    case preconditionFailed
    case httpStatus(Int, String?)
    case invalidResponse
    case storage

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "WebDAV 服务器地址无效"
        case .unauthorized:
            return "WebDAV 账号或应用密码错误（401）"
        case .forbidden:
            return "WebDAV 服务器拒绝访问（403），请检查目录权限或访问频率限制"
        case .notFound:
            return "远端路径不存在（404）"
        case .preconditionFailed:
            return "远端数据已被其他设备更新（412）"
        case .httpStatus(let code, let reason):
            if let reason, !reason.isEmpty {
                return "WebDAV 服务器返回 HTTP \(code)：\(reason)"
            }
            return "WebDAV 服务器返回 HTTP \(code)"
        case .invalidResponse:
            return "WebDAV 服务器返回格式异常"
        case .storage:
            return "本机保存凭据或临时文件失败"
        }
    }
}

public struct WebDAVClient: Sendable {
    private static let propfindBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <D:propfind xmlns:D="DAV:">
          <D:prop>
            <D:displayname/>
            <D:getcontentlength/>
            <D:getlastmodified/>
            <D:resourcetype/>
          </D:prop>
        </D:propfind>
        """.utf8)

    private let transport: any HTTPTransport
    private let timeout: TimeInterval

    public init(
        transport: any HTTPTransport = URLSessionHTTPTransport.strictTLS,
        timeout: TimeInterval = 30
    ) {
        self.transport = transport
        self.timeout = timeout
    }

    public func testConnection(account: WebDAVAccount) async throws {
        let url = try resolvedURL(account: account, relativePath: "", isDirectory: true)
        var request = makeRequest(url: url, method: "PROPFIND", account: account)
        request.setValue("0", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody

        let response = try await execute(request)
        if (200...299).contains(response.statusCode) {
            return
        }
        if response.statusCode == 404, !account.normalizedSubDirectory.isEmpty {
            let baseURL = try resolvedURL(account: account, relativePath: "", isDirectory: true, includeSubDirectory: false)
            var baseRequest = makeRequest(url: baseURL, method: "PROPFIND", account: account)
            baseRequest.setValue("0", forHTTPHeaderField: "Depth")
            baseRequest.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
            baseRequest.httpBody = Self.propfindBody
            let baseResponse = try await execute(baseRequest)
            if (200...299).contains(baseResponse.statusCode) {
                return
            }
            if baseResponse.statusCode == 405 {
                let optionsRequest = makeRequest(url: baseURL, method: "OPTIONS", account: account)
                let optionsResponse = try await execute(optionsRequest)
                if (200...299).contains(optionsResponse.statusCode) {
                    return
                }
                throw mapError(response: optionsResponse)
            }
            throw mapError(response: baseResponse)
        }
        if response.statusCode == 405 {
            let optionsRequest = makeRequest(url: url, method: "OPTIONS", account: account)
            let optionsResponse = try await execute(optionsRequest)
            if (200...299).contains(optionsResponse.statusCode) {
                return
            }
            throw mapError(response: optionsResponse)
        }
        throw mapError(response: response)
    }

    public func ensureDirectory(account: WebDAVAccount, relativePath: String) async throws {
        let subSegments = try sanitizedSegments(from: account.normalizedSubDirectory)
        let relSegments = try sanitizedSegments(from: relativePath)
        let segments = subSegments + relSegments
        guard !segments.isEmpty else { return }

        var cumulative: [String] = []
        for segment in segments {
            cumulative.append(segment)
            let currentPath = cumulative.joined(separator: "/")
            let url = try resolvedURL(
                account: account,
                relativePath: currentPath,
                isDirectory: true,
                includeSubDirectory: false
            )
            let request = makeRequest(url: url, method: "MKCOL", account: account)
            let response = try await execute(request)
            switch response.statusCode {
            case 200, 201, 204, 301, 302, 405, 409:
                continue
            default:
                throw mapError(response: response)
            }
        }
    }

    public func listFiles(account: WebDAVAccount, relativePath: String) async throws -> [WebDAVEntry] {
        let url = try resolvedURL(account: account, relativePath: relativePath, isDirectory: true)
        var request = makeRequest(url: url, method: "PROPFIND", account: account)
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody

        let response = try await execute(request)
        guard (200...299).contains(response.statusCode) else {
            throw mapError(response: response)
        }
        return try Self.parseMultistatus(data: response.data, requestedURL: url)
    }

    public func download(account: WebDAVAccount, relativePath: String) async throws -> Data {
        try await downloadWithETag(account: account, relativePath: relativePath).data
    }

    public func downloadWithETag(account: WebDAVAccount, relativePath: String) async throws -> (data: Data, etag: String?) {
        let url = try resolvedURL(account: account, relativePath: relativePath, isDirectory: false)
        let request = makeRequest(url: url, method: "GET", account: account)
        let response = try await execute(request)
        guard (200...299).contains(response.statusCode) else {
            throw mapError(response: response)
        }
        let etag = response.headers.first { $0.key.caseInsensitiveCompare("ETag") == .orderedSame }?.value
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (response.data, etag?.isEmpty == false ? etag : nil)
    }

    public func downloadToFile(
        account: WebDAVAccount,
        relativePath: String,
        destinationURL: URL
    ) async throws {
        let url = try resolvedURL(account: account, relativePath: relativePath, isDirectory: false)
        let request = makeRequest(url: url, method: "GET", account: account)
        if let urlSessionTransport = transport as? URLSessionHTTPTransport {
            do {
                let response = try await urlSessionTransport.downloadToFile(for: request, destinationURL: destinationURL)
                guard (200...299).contains(response.statusCode) else {
                    throw mapError(response: response)
                }
                return
            } catch HTTPClientError.statusResponse(let response) {
                throw mapError(response: response)
            } catch HTTPClientError.statusCode(let code) {
                throw mapError(response: HTTPResponse(data: Data(), statusCode: code, headers: [:], finalURL: url))
            }
        }
        let data = try await download(account: account, relativePath: relativePath)
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destinationURL, options: .atomic)
    }

    public func upload(
        account: WebDAVAccount,
        relativePath: String,
        data: Data,
        contentType: String = "application/octet-stream",
        ifMatch: String? = nil
    ) async throws {
        let url = try resolvedURL(account: account, relativePath: relativePath, isDirectory: false)
        var request = makeRequest(url: url, method: "PUT", account: account)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let ifMatch, !ifMatch.isEmpty {
            request.setValue(ifMatch, forHTTPHeaderField: "If-Match")
        }
        request.httpBody = data
        let response = try await execute(request)
        guard (200...299).contains(response.statusCode) else {
            throw mapError(response: response)
        }
    }

    public func uploadFile(
        account: WebDAVAccount,
        relativePath: String,
        fileURL: URL,
        contentType: String = "application/octet-stream"
    ) async throws {
        let url = try resolvedURL(account: account, relativePath: relativePath, isDirectory: false)
        var request = makeRequest(url: url, method: "PUT", account: account)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let urlSessionTransport = transport as? URLSessionHTTPTransport {
            do {
                let response = try await urlSessionTransport.uploadFile(for: request, fromFile: fileURL)
                guard (200...299).contains(response.statusCode) else {
                    throw mapError(response: response)
                }
                return
            } catch HTTPClientError.statusResponse(let response) {
                throw mapError(response: response)
            } catch HTTPClientError.statusCode(let code) {
                throw mapError(response: HTTPResponse(data: Data(), statusCode: code, headers: [:], finalURL: url))
            }
        }
        let data = try Data(contentsOf: fileURL)
        try await upload(account: account, relativePath: relativePath, data: data, contentType: contentType)
    }

    public func delete(account: WebDAVAccount, relativePath: String) async throws {
        let url = try resolvedURL(account: account, relativePath: relativePath, isDirectory: false)
        let request = makeRequest(url: url, method: "DELETE", account: account)
        let response = try await execute(request)
        switch response.statusCode {
        case 200...299, 404:
            return
        default:
            throw mapError(response: response)
        }
    }

    // MARK: - URL & Request Building

    public func resolvedURL(
        account: WebDAVAccount,
        relativePath: String,
        isDirectory: Bool
    ) throws -> URL {
        try resolvedURL(
            account: account,
            relativePath: relativePath,
            isDirectory: isDirectory,
            includeSubDirectory: true
        )
    }

    private func resolvedURL(
        account: WebDAVAccount,
        relativePath: String,
        isDirectory: Bool,
        includeSubDirectory: Bool
    ) throws -> URL {
        let rawBase = account.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBase.isEmpty,
              rawBase.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              var components = URLComponents(string: rawBase),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            throw WebDAVError.invalidURL
        }

        components.query = nil
        components.fragment = nil
        while components.path.hasSuffix("/") && components.path.count > 1 {
            components.path.removeLast()
        }
        guard var url = components.url else {
            throw WebDAVError.invalidURL
        }

        let subSegments = includeSubDirectory
            ? try sanitizedSegments(from: account.normalizedSubDirectory)
            : []
        let relSegments = try sanitizedSegments(from: relativePath)
        let segments = subSegments + relSegments
        if segments.isEmpty {
            if isDirectory && !url.absoluteString.hasSuffix("/") {
                guard let directoryURL = URL(string: url.absoluteString + "/") else {
                    throw WebDAVError.invalidURL
                }
                return directoryURL
            }
            return url
        }

        for (index, segment) in segments.enumerated() {
            let segmentIsDirectory = (index < segments.count - 1) || isDirectory
            url.appendPathComponent(segment, isDirectory: segmentIsDirectory)
        }
        return url
    }

    private func sanitizedSegments(from relativePath: String) throws -> [String] {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rawSegments = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for segment in rawSegments {
            if segment == "." || segment == ".." || segment.contains("\\") || segment.contains("\0") {
                throw WebDAVError.invalidURL
            }
        }
        return rawSegments
    }

    private func makeRequest(url: URL, method: String, account: WebDAVAccount) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = method
        if !account.username.isEmpty || !account.password.isEmpty {
            let credentials = "\(account.username):\(account.password)"
            let encoded = Data(credentials.utf8).base64EncodedString()
            request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func execute(_ request: URLRequest) async throws -> HTTPResponse {
        do {
            return try await transport.data(for: request)
        } catch HTTPClientError.statusResponse(let response) {
            return response
        } catch HTTPClientError.statusCode(let code) {
            let fallbackURL = request.url ?? URL(string: "https://invalid.local")!
            return HTTPResponse(data: Data(), statusCode: code, headers: [:], finalURL: fallbackURL)
        }
    }

    private func mapError(response: HTTPResponse) -> WebDAVError {
        switch response.statusCode {
        case 401:
            return .unauthorized
        case 403:
            return .forbidden
        case 404:
            return .notFound
        case 412:
            return .preconditionFailed
        default:
            return .httpStatus(response.statusCode, Self.shortReason(from: response))
        }
    }

    private static func shortReason(from response: HTTPResponse) -> String? {
        guard !response.data.isEmpty else { return nil }
        let raw = String(decoding: response.data.prefix(512), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("<") || raw.hasPrefix("{") || raw.hasPrefix("[") {
            return nil
        }
        let collapsed = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count > 80 ? String(collapsed.prefix(80)) + "…" : collapsed
    }

    // MARK: - Multistatus XML Parsing

    static func parseMultistatus(data: Data, requestedURL: URL) throws -> [WebDAVEntry] {
        guard !data.isEmpty else { return [] }
        let delegate = MultistatusXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.encounteredError else {
            throw WebDAVError.invalidResponse
        }

        let requestedPath = normalizedDecodedPath(from: requestedURL.path)
        var results: [WebDAVEntry] = []
        var seenIDs = Set<String>()

        for raw in delegate.responses {
            let trimmedHref = raw.href.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHref.isEmpty else { continue }

            let entryPath = normalizedDecodedPath(from: extractPath(fromHref: trimmedHref))
            if entryPath == requestedPath {
                continue
            }

            let decodedLastComponent = lastDecodedComponent(of: entryPath)
            let displayName = raw.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = decodedLastComponent.isEmpty ? displayName : decodedLastComponent
            guard !name.isEmpty else { continue }

            let isDirectory = raw.isCollection || trimmedHref.hasSuffix("/")
            let entryID = trimmedHref
            guard seenIDs.insert(entryID).inserted else { continue }

            results.append(WebDAVEntry(
                id: entryID,
                name: name,
                href: trimmedHref,
                size: isDirectory ? 0 : max(0, raw.contentLength ?? 0),
                modifiedAt: raw.lastModified,
                isDirectory: isDirectory
            ))
        }
        return results
    }

    private static func extractPath(fromHref href: String) -> String {
        if let schemeRange = href.range(of: "://") {
            let afterScheme = href[schemeRange.upperBound...]
            if let slashIndex = afterScheme.firstIndex(of: "/") {
                let pathAndRest = String(afterScheme[slashIndex...])
                return stripQueryAndFragment(pathAndRest)
            }
            return "/"
        }
        return stripQueryAndFragment(href)
    }

    private static func stripQueryAndFragment(_ value: String) -> String {
        let withoutFragment = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? value
        return withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? withoutFragment
    }

    private static func normalizedDecodedPath(from path: String) -> String {
        let decoded = path.removingPercentEncoding ?? path
        var cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.contains("//") {
            cleaned = cleaned.replacingOccurrences(of: "//", with: "/")
        }
        while cleaned.hasSuffix("/") && cleaned.count > 1 {
            cleaned.removeLast()
        }
        if !cleaned.hasPrefix("/") && !cleaned.isEmpty {
            cleaned = "/" + cleaned
        }
        return cleaned
    }

    private static func lastDecodedComponent(of normalizedPath: String) -> String {
        let trimmed = normalizedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return "" }
        return trimmed.split(separator: "/").last.map(String.init) ?? ""
    }
}

private final class MultistatusXMLParserDelegate: NSObject, XMLParserDelegate {
    struct RawResponse {
        var href = ""
        var displayName: String?
        var contentLength: Int64?
        var lastModified: Date?
        var isCollection = false
    }

    private struct PropstatBuffer {
        var status = ""
        var displayName: String?
        var contentLength: Int64?
        var lastModified: Date?
        var isCollection = false
    }

    var responses: [RawResponse] = []
    var encounteredError = false

    private var currentResponse: RawResponse?
    private var currentPropstat: PropstatBuffer?
    private var inResourceType = false
    private var elementStack: [String] = []
    private var textBuffer = ""
    private var elementCount = 0

    private static let maxDepth = 64
    private static let maxElements = 20_000
    private static let maxTextBufferChars = 262_144

    private static func localName(of elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...]).lowercased()
        }
        return elementName.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        foundInternalEntityDeclarationWithName name: String,
        value: String?
    ) {
        encounteredError = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?
    ) {
        encounteredError = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundUnparsedEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?,
        notationName: String?
    ) {
        encounteredError = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        elementCount += 1
        if elementStack.count >= Self.maxDepth || elementCount > Self.maxElements {
            encounteredError = true
            parser.abortParsing()
            return
        }
        let name = Self.localName(of: elementName)
        elementStack.append(name)
        textBuffer = ""

        switch name {
        case "response":
            currentResponse = RawResponse()
        case "propstat":
            currentPropstat = PropstatBuffer()
        case "resourcetype":
            inResourceType = true
        case "collection":
            if inResourceType {
                currentPropstat?.isCollection = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if textBuffer.count + string.count > Self.maxTextBufferChars {
            encounteredError = true
            parser.abortParsing()
            return
        }
        textBuffer.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = Self.localName(of: elementName)
        let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch name {
        case "href":
            if currentResponse != nil && currentPropstat == nil && !text.isEmpty {
                currentResponse?.href = text
            }
        case "status":
            if currentPropstat != nil {
                currentPropstat?.status = text
            }
        case "displayname":
            if currentPropstat != nil && !text.isEmpty {
                currentPropstat?.displayName = text
            }
        case "getcontentlength":
            if currentPropstat != nil, let size = Int64(text) {
                currentPropstat?.contentLength = size
            }
        case "getlastmodified":
            if currentPropstat != nil, let date = Self.parseHTTPDate(text) {
                currentPropstat?.lastModified = date
            }
        case "resourcetype":
            inResourceType = false
        case "propstat":
            if let propstat = currentPropstat, currentResponse != nil {
                let isSuccessStatus = propstat.status.isEmpty || propstat.status.contains(" 200")
                if isSuccessStatus {
                    if let displayName = propstat.displayName {
                        currentResponse?.displayName = displayName
                    }
                    if let length = propstat.contentLength {
                        currentResponse?.contentLength = length
                    }
                    if let modified = propstat.lastModified {
                        currentResponse?.lastModified = modified
                    }
                    if propstat.isCollection {
                        currentResponse?.isCollection = true
                    }
                }
            }
            currentPropstat = nil
        case "response":
            if let response = currentResponse {
                responses.append(response)
            }
            currentResponse = nil
            currentPropstat = nil
            inResourceType = false
        default:
            break
        }

        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        textBuffer = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        encounteredError = true
    }

    private static func parseHTTPDate(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }

        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm:ss zzz",
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }

        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFractional.date(from: value) {
            return date
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: value)
    }
}
