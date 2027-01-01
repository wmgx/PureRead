import Foundation
import Network
#if canImport(Darwin)
import Darwin
#endif
#if SWIFT_PACKAGE
import PureReadFoundation
#endif

enum WiFiTransferFileKind: String, CaseIterable, Codable, Sendable, Equatable {
    case txt
    case epub
    case pdf
    case cbz
    case markdown
    case html
    case docx
    case mobi
    case json
    case font
    case backup
    case unsupported

    static func classify(filename: String) -> WiFiTransferFileKind {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "txt": return .txt
        case "epub": return .epub
        case "pdf": return .pdf
        case "cbz": return .cbz
        case "md", "markdown": return .markdown
        case "html", "htm": return .html
        case "docx": return .docx
        case "mobi", "azw3": return .mobi
        case "json": return .json
        case "ttf", "otf", "ttc": return .font
        case "zip": return .backup
        default: return .unsupported
        }
    }

    static func classify(url: URL) -> WiFiTransferFileKind {
        classify(filename: url.lastPathComponent)
    }

    var isBook: Bool {
        switch self {
        case .txt, .epub, .pdf, .cbz, .markdown, .html, .docx, .mobi:
            return true
        case .json, .font, .backup, .unsupported:
            return false
        }
    }

    var displayName: String {
        switch self {
        case .txt: "TXT 书籍"
        case .epub: "EPUB 书籍"
        case .pdf: "PDF 书籍"
        case .cbz: "CBZ 漫画"
        case .markdown: "Markdown 书籍"
        case .html: "HTML 书籍"
        case .docx: "DOCX 文档"
        case .mobi: "MOBI / AZW3 书籍"
        case .json: "书源 / 规则 / 朗读"
        case .font: "阅读字体"
        case .backup: "备份包"
        case .unsupported: "未支持格式"
        }
    }
}

struct WiFiTransferImportOutcome: Sendable, Equatable {
    let succeeded: Bool
    let status: String
    let message: String

    init(succeeded: Bool, status: String, message: String = "") {
        self.succeeded = succeeded
        self.status = status
        self.message = message
    }
}

struct WiFiTransferStatusItem: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let filename: String
    let kind: String
    let byteCount: Int64
    let succeeded: Bool
    let status: String
    let message: String
    let timestamp: Double
}

enum WiFiTransferServerState: Sendable, Equatable {
    case stopped
    case starting
    case running(host: String, port: UInt16)
    case failed(String)
}

enum WiFiTransferMultipartParser {
    struct Part: Sendable, Equatable {
        let fieldName: String?
        let filename: String?
        let contentType: String?
        let data: Data
    }

    struct ExtractedFile: Sendable, Equatable {
        let filename: String
        let fileURL: URL
        let byteCount: Int64
        let contentType: String?
    }

    private static let crlf = Data([0x0D, 0x0A])
    private static let lf = Data([0x0A])
    private static let doubleCRLF = Data([0x0D, 0x0A, 0x0D, 0x0A])
    private static let doubleLF = Data([0x0A, 0x0A])
    private static let doubleDash = Data([0x2D, 0x2D])

    static func extractBoundary(from contentType: String) -> String? {
        let segments = contentType.split(separator: ";")
        guard let first = segments.first,
              first.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "multipart/form-data" else {
            return nil
        }
        for segment in segments.dropFirst() {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard key == "boundary" else { continue }
            var value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func parseContentDisposition(_ headerValue: String) -> (fieldName: String?, filename: String?) {
        var fieldName: String?
        var basicFilename: String?
        var extendedFilename: String?

        for parameter in splitHeaderParameters(headerValue).dropFirst() {
            guard let eq = parameter.firstIndex(of: "=") else { continue }
            let key = parameter[..<eq].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rawValue = String(parameter[parameter.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)

            switch key {
            case "name":
                fieldName = unquoteHeaderValue(rawValue)
            case "filename":
                basicFilename = unquoteHeaderValue(rawValue)
            case "filename*":
                extendedFilename = decodeRFC5987(unquoteHeaderValue(rawValue))
            default:
                break
            }
        }

        let resolvedFilename = (extendedFilename?.isEmpty == false ? extendedFilename : nil)
            ?? (basicFilename?.isEmpty == false ? basicFilename : nil)
        return (fieldName, resolvedFilename)
    }

    static func sanitizeFilename(_ raw: String) -> String {
        let unified = raw.replacingOccurrences(of: "\\", with: "/")
        let lastComponent = unified.split(separator: "/").last.map(String.init) ?? ""
        let cleanedScalars = lastComponent.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && scalar != "\u{0000}"
        }
        var cleaned = String(String.UnicodeScalarView(cleanedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        if cleaned.isEmpty {
            return "upload-\(Int(Date().timeIntervalSince1970)).bin"
        }
        if cleaned.count > 200 {
            let ext = (cleaned as NSString).pathExtension
            let stem = (cleaned as NSString).deletingPathExtension
            if !ext.isEmpty && ext.count < 16 {
                let prefixLimit = max(1, 200 - ext.count - 1)
                cleaned = String(stem.prefix(prefixLimit)) + "." + ext
            } else {
                cleaned = String(cleaned.prefix(200))
            }
        }
        return cleaned
    }

    static func parse(body: Data, boundary: String) -> [Part] {
        var parts: [Part] = []
        enumeratePartRanges(in: body, boundary: boundary) { headerRange, payloadRange in
            let headerText = String(decoding: body[headerRange], as: UTF8.self)
            let headers = parseHeaders(headerText)
            let disposition = headers["content-disposition"].map(parseContentDisposition)
            let contentType = headers["content-type"]
            let payload = Data(body[payloadRange])
            parts.append(Part(
                fieldName: disposition?.fieldName,
                filename: disposition?.filename,
                contentType: contentType,
                data: payload
            ))
        }
        return parts
    }

    static func extractFiles(
        fromBodyFileAt bodyURL: URL,
        boundary: String,
        into destinationDirectory: URL
    ) throws -> [ExtractedFile] {
        let mappedData = try Data(contentsOf: bodyURL, options: .mappedIfSafe)
        let manager = FileManager.default
        try manager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var extracted: [ExtractedFile] = []
        var writeError: Error?

        enumeratePartRanges(in: mappedData, boundary: boundary) { headerRange, payloadRange in
            guard writeError == nil else { return }
            let headerText = String(decoding: mappedData[headerRange], as: UTF8.self)
            let headers = parseHeaders(headerText)
            let disposition = headers["content-disposition"].map(parseContentDisposition)
            guard let rawFilename = disposition?.filename, !rawFilename.isEmpty else { return }
            let filename = sanitizeFilename(rawFilename)
            let targetURL = uniqueDestinationURL(filename: filename, in: destinationDirectory)

            do {
                try writeSlice(mappedData[payloadRange], to: targetURL)
                extracted.append(ExtractedFile(
                    filename: filename,
                    fileURL: targetURL,
                    byteCount: Int64(payloadRange.count),
                    contentType: headers["content-type"]
                ))
            } catch {
                writeError = error
            }
        }

        if let writeError {
            throw writeError
        }
        return extracted
    }

    private static func enumeratePartRanges(
        in body: Data,
        boundary: String,
        handler: (Range<Data.Index>, Range<Data.Index>) -> Void
    ) {
        guard !boundary.isEmpty, !body.isEmpty else { return }
        let delimiter = Data("--\(boundary)".utf8)
        guard var boundaryRange = body.range(of: delimiter, in: body.startIndex..<body.endIndex) else {
            return
        }

        while true {
            var cursor = boundaryRange.upperBound
            if cursor + 2 <= body.endIndex, body[cursor..<(cursor + 2)] == doubleDash {
                break
            }
            if cursor + 2 <= body.endIndex, body[cursor..<(cursor + 2)] == crlf {
                cursor += 2
            } else if cursor < body.endIndex, body[cursor] == 0x0A {
                cursor += 1
            }

            guard let nextBoundary = body.range(of: delimiter, in: cursor..<body.endIndex) else {
                break
            }

            var partEnd = nextBoundary.lowerBound
            if partEnd >= cursor + 2, body[(partEnd - 2)..<partEnd] == crlf {
                partEnd -= 2
            } else if partEnd >= cursor + 1, body[partEnd - 1] == 0x0A {
                partEnd -= 1
            }

            if cursor < partEnd {
                let crlfSep = body.range(of: doubleCRLF, in: cursor..<partEnd)
                let lfSep = body.range(of: doubleLF, in: cursor..<partEnd)
                let separator: Range<Data.Index>?
                switch (crlfSep, lfSep) {
                case let (a?, b?):
                    separator = a.lowerBound <= b.lowerBound ? a : b
                case let (a?, nil):
                    separator = a
                case let (nil, b?):
                    separator = b
                case (nil, nil):
                    separator = nil
                }

                if let separator {
                    let headerRange = cursor..<separator.lowerBound
                    let payloadRange = separator.upperBound..<partEnd
                    handler(headerRange, payloadRange)
                }
            }

            boundaryRange = nextBoundary
        }
    }

    private static func writeSlice(_ slice: Data.SubSequence, to destinationURL: URL) throws {
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        let chunkSize = 256 * 1024
        var offset = slice.startIndex
        while offset < slice.endIndex {
            let next = slice.index(offset, offsetBy: chunkSize, limitedBy: slice.endIndex) ?? slice.endIndex
            try handle.write(contentsOf: slice[offset..<next])
            offset = next
        }
    }

    private static func uniqueDestinationURL(filename: String, in directory: URL) -> URL {
        let manager = FileManager.default
        var candidate = directory.appendingPathComponent(filename)
        if !manager.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var suffix = 2
        while manager.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            suffix += 1
        }
        return candidate
    }

    private static func parseHeaders(_ headerBlock: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in headerBlock.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            result[key] = value
        }
        return result
    }

    private static func splitHeaderParameters(_ input: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false

        for ch in input {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
                continue
            }
            if ch == ";" && !inQuotes {
                segments.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            segments.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return segments
    }

    private static func unquoteHeaderValue(_ value: String) -> String {
        guard value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 else {
            return value
        }
        let inner = value.dropFirst().dropLast()
        var output = ""
        var escaped = false
        for ch in inner {
            if escaped {
                output.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                output.append(ch)
            }
        }
        return output
    }

    private static func decodeRFC5987(_ value: String) -> String {
        // Format: charset'language'percent-encoded-value (e.g. UTF-8''%E4%B9%A6.txt)
        let components = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        let encoded = components.count == 3 ? String(components[2]) : value
        return encoded.removingPercentEncoding ?? encoded
    }
}

enum WiFiTransferNetworkAddress {
    static func localWiFiIPv4Address() -> String? {
        #if canImport(Darwin)
        var addressList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addressList) == 0, let first = addressList else {
            return nil
        }
        defer { freeifaddrs(addressList) }

        var preferredEn0: String?
        var fallbackAddress: String?

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, isRunning, !isLoopback,
                  let sa = current.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                sa,
                socklen_t(sa.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let nulIndex = hostBuffer.firstIndex(of: 0) ?? hostBuffer.endIndex
            let ip = String(decoding: hostBuffer[..<nulIndex].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !ip.isEmpty, !ip.hasPrefix("169.254.") else { continue }

            let name = String(cString: current.pointee.ifa_name)
            if name == "en0" {
                preferredEn0 = ip
                break
            } else if fallbackAddress == nil,
                      name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("ap") {
                fallbackAddress = ip
            }
        }

        return preferredEn0 ?? fallbackAddress
        #else
        return nil
        #endif
    }
}

final class WiFiTransferServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 18765
    static let maxUploadBytes: Int64 = 128 * 1024 * 1024
    static let maxHeaderBytes: Int = 64 * 1024
    static let maxConcurrentConnections: Int = 16
    static let connectionIdleTimeoutSeconds: TimeInterval = 30

    let preferredPort: UInt16
    let stagingDirectory: URL
    private let tokenLock = NSLock()
    private var _accessToken: String?
    private var consecutiveAuthFailures: Int = 0
    private var authLockedUntil: Date?
    let allowLoopbackWithoutToken: Bool

    var accessToken: String? {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        return _accessToken
    }

    private let callbackLock = NSLock()
    private var _onStateChange: (@Sendable (WiFiTransferServerState) -> Void)?
    private var _onReceivedFile: (@Sendable (URL, WiFiTransferFileKind) async -> WiFiTransferImportOutcome)?
    private var _onTokenRotated: (@Sendable (String) -> Void)?

    var onStateChange: (@Sendable (WiFiTransferServerState) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onStateChange }
        set { callbackLock.lock(); defer { callbackLock.unlock() }; _onStateChange = newValue }
    }

    var onReceivedFile: (@Sendable (URL, WiFiTransferFileKind) async -> WiFiTransferImportOutcome)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onReceivedFile }
        set { callbackLock.lock(); defer { callbackLock.unlock() }; _onReceivedFile = newValue }
    }

    var onTokenRotated: (@Sendable (String) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onTokenRotated }
        set { callbackLock.lock(); defer { callbackLock.unlock() }; _onTokenRotated = newValue }
    }

    private let queue = DispatchQueue(label: "top.wmgx.purereader.wifi-transfer.server")
    private var listener: NWListener?
    private var listenerToken = 0
    private var activeConnections: [ObjectIdentifier: WiFiHTTPConnection] = [:]
    private var isRunning = false
    private var attemptedEphemeralFallback = false
    private var activeBoundPort: UInt16 = WiFiTransferServer.defaultPort
    private var statusItems: [WiFiTransferStatusItem] = []

    static func generatePairingToken() -> String {
        String(format: "%06d", Int.random(in: 100_000...999_999))
    }

    init(
        preferredPort: UInt16 = WiFiTransferServer.defaultPort,
        stagingDirectory: URL? = nil,
        accessToken: String? = nil,
        allowLoopbackWithoutToken: Bool = false
    ) {
        self.preferredPort = preferredPort
        self.activeBoundPort = preferredPort
        self.stagingDirectory = stagingDirectory
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("PureReadWiFiTransfer", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let trimmedToken = accessToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self._accessToken = trimmedToken?.isEmpty == false ? trimmedToken : nil
        self.allowLoopbackWithoutToken = allowLoopbackWithoutToken
    }

    deinit {
        let listenerToCancel = listener
        let connectionsToCancel = Array(activeConnections.values)
        let dirToRemove = stagingDirectory
        queue.async {
            listenerToCancel?.stateUpdateHandler = nil
            listenerToCancel?.newConnectionHandler = nil
            listenerToCancel?.cancel()
            for connection in connectionsToCancel {
                connection.cancel()
            }
            try? FileManager.default.removeItem(at: dirToRemove)
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.isRunning = true
            self.attemptedEphemeralFallback = false
            try? FileManager.default.createDirectory(at: self.stagingDirectory, withIntermediateDirectories: true)
            self.emitState(.starting)
            self.startListener(port: NWEndpoint.Port(rawValue: self.preferredPort))
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.listener?.stateUpdateHandler = nil
            self.listener?.newConnectionHandler = nil
            self.listener?.cancel()
            self.listener = nil
            for connection in self.activeConnections.values {
                connection.cancel()
            }
            self.activeConnections.removeAll()
            try? FileManager.default.removeItem(at: self.stagingDirectory)
            self.emitState(.stopped)
        }
    }

    func updateStatusItem(id: String, succeeded: Bool, status: String, message: String = "") {
        queue.async { [weak self] in
            guard let self,
                  let index = self.statusItems.firstIndex(where: { $0.id == id }) else { return }
            let existing = self.statusItems[index]
            self.statusItems[index] = WiFiTransferStatusItem(
                id: existing.id,
                filename: existing.filename,
                kind: existing.kind,
                byteCount: existing.byteCount,
                succeeded: succeeded,
                status: status,
                message: message,
                timestamp: existing.timestamp
            )
        }
    }

    func updateLatestStatus(filename: String, succeeded: Bool, status: String, message: String = "") {
        queue.async { [weak self] in
            guard let self,
                  let index = self.statusItems.firstIndex(where: { $0.filename == filename }) else { return }
            let existing = self.statusItems[index]
            self.statusItems[index] = WiFiTransferStatusItem(
                id: existing.id,
                filename: existing.filename,
                kind: existing.kind,
                byteCount: existing.byteCount,
                succeeded: succeeded,
                status: status,
                message: message,
                timestamp: existing.timestamp
            )
        }
    }

    private func startListener(port: NWEndpoint.Port?) {
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let newListener: NWListener
            if let port {
                newListener = try NWListener(using: parameters, on: port)
            } else {
                newListener = try NWListener(using: parameters)
            }
            listenerToken &+= 1
            let token = listenerToken
            listener = newListener

            newListener.stateUpdateHandler = { [weak self] state in
                self?.handleListenerState(state, token: token)
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.start(queue: queue)
        } catch {
            if !attemptedEphemeralFallback, port != nil {
                attemptedEphemeralFallback = true
                startListener(port: nil)
            } else {
                isRunning = false
                emitState(.failed("无法启动本地传输服务：\(error.localizedDescription)"))
            }
        }
    }

    private func handleListenerState(_ state: NWListener.State, token: Int) {
        guard listenerToken == token, let currentListener = listener, isRunning else { return }
        switch state {
        case .ready:
            let boundPort = currentListener.port?.rawValue ?? preferredPort
            activeBoundPort = boundPort
            let host = WiFiTransferNetworkAddress.localWiFiIPv4Address() ?? "127.0.0.1"
            emitState(.running(host: host, port: boundPort))
        case .failed(let error):
            currentListener.cancel()
            listener = nil
            if !attemptedEphemeralFallback {
                attemptedEphemeralFallback = true
                startListener(port: nil)
            } else {
                isRunning = false
                emitState(.failed("端口监听失败：\(error.localizedDescription)"))
            }
        case .cancelled:
            if isRunning {
                isRunning = false
                emitState(.stopped)
            }
        default:
            break
        }
    }

    private func accept(_ nwConnection: NWConnection) {
        guard isRunning, activeConnections.count < Self.maxConcurrentConnections else {
            nwConnection.cancel()
            return
        }
        let isLoopback = Self.isLoopbackEndpoint(nwConnection.endpoint)
        let connection = WiFiHTTPConnection(
            connection: nwConnection,
            queue: queue,
            stagingDirectory: stagingDirectory,
            maxHeaderBytes: Self.maxHeaderBytes,
            maxUploadBytes: Self.maxUploadBytes,
            idleTimeoutSeconds: Self.connectionIdleTimeoutSeconds,
            isLoopbackClient: isLoopback,
            onRequest: { [weak self] request, completion in
                self?.handleRequest(request, completion: completion)
            },
            onClose: { [weak self] closed in
                self?.activeConnections.removeValue(forKey: ObjectIdentifier(closed))
            }
        )
        activeConnections[ObjectIdentifier(connection)] = connection
        connection.start()
    }

    private static func isLoopbackEndpoint(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        let raw = "\(host)".lowercased()
        return raw == "127.0.0.1" || raw == "::1" || raw == "localhost" || raw.hasPrefix("::ffff:127.")
    }

    private static func isAllowedOrigin(origin: String?, hostHeader: String?, expectedListeningPort: UInt16? = nil) -> Bool {
        guard let rawHost = hostHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHost.isEmpty,
              let parsedHost = URL(string: "http://\(rawHost)"),
              let expectedHost = parsedHost.host?.lowercased(), !expectedHost.isEmpty else {
            return false
        }
        let hostEffectivePort = parsedHost.port ?? 80
        if let listeningPort = expectedListeningPort, hostEffectivePort != Int(listeningPort) {
            return false
        }
        // 拒绝外部域名 DNS Rebinding，仅允许局域网 IP / 本机地址
        let isLocalHost = expectedHost == "localhost"
            || expectedHost == "127.0.0.1"
            || expectedHost == "::1"
            || expectedHost.hasPrefix("192.168.")
            || expectedHost.hasPrefix("10.")
            || expectedHost.hasPrefix("172.")
            || expectedHost.hasSuffix(".local")
        guard isLocalHost else { return false }

        guard let origin = origin?.trimmingCharacters(in: .whitespacesAndNewlines), !origin.isEmpty else {
            return true
        }
        guard origin.lowercased() != "null",
              let originURL = URL(string: origin),
              let originScheme = originURL.scheme?.lowercased(),
              originScheme == "http" || originScheme == "https",
              let originHost = originURL.host?.lowercased() else {
            return false
        }
        let originEffectivePort = originURL.port ?? (originScheme == "https" ? 443 : 80)
        return originHost == expectedHost && originEffectivePort == hostEffectivePort
    }

    private static func queryParameter(_ name: String, in path: String) -> String? {
        guard let components = URLComponents(string: "http://localhost" + path) else { return nil }
        return components.queryItems?.first(where: { $0.name == name })?.value
    }

    private enum AuthCheckResult {
        case authorized
        case missingToken
        case invalidToken
        case lockedOut(remainingSeconds: Int)
    }

    private func evaluateAuthorization(_ request: WiFiHTTPRequest, countMissingAsFailure: Bool) -> AuthCheckResult {
        tokenLock.lock()
        guard let expectedToken = _accessToken else {
            tokenLock.unlock()
            return .authorized
        }
        let now = Date()
        if let lockedUntil = authLockedUntil, now < lockedUntil {
            let remaining = max(1, Int(ceil(lockedUntil.timeIntervalSince(now))))
            tokenLock.unlock()
            return .lockedOut(remainingSeconds: remaining)
        }
        tokenLock.unlock()

        if allowLoopbackWithoutToken && request.isLoopbackClient {
            return .authorized
        }
        let providedHeader = request.headers["x-pureread-token"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let providedQuery = Self.queryParameter("token", in: request.path)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let provided: String? = (providedHeader?.isEmpty == false)
            ? providedHeader
            : ((providedQuery?.isEmpty == false) ? providedQuery : nil)

        if provided == expectedToken {
            tokenLock.lock()
            consecutiveAuthFailures = 0
            authLockedUntil = nil
            tokenLock.unlock()
            return .authorized
        }

        // 仅当客户端显式提交了错误配对码，或在需要强制计数（如未鉴权 /upload）时才累计爆破失败次数；
        // 未填写配对码的 /status 轮询绝不触发锁定或配对码轮换。
        if provided == nil && !countMissingAsFailure {
            return .missingToken
        }

        // 防爆破：连续 5 次配对码错误后锁定 60 秒并自动轮换新配对码
        var rotated: String?
        tokenLock.lock()
        consecutiveAuthFailures += 1
        if consecutiveAuthFailures >= 5 {
            consecutiveAuthFailures = 0
            authLockedUntil = Date().addingTimeInterval(60)
            let newToken = Self.generatePairingToken()
            _accessToken = newToken
            rotated = newToken
        }
        tokenLock.unlock()
        if let rotated {
            onTokenRotated?(rotated)
        }
        return .invalidToken
    }

    private func handleRequest(
        _ request: WiFiHTTPRequest,
        completion: @escaping @Sendable (WiFiHTTPResponse) -> Void
    ) {
        let pathOnly = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path

        if request.method == "OPTIONS" {
            guard Self.isAllowedOrigin(origin: request.headers["origin"], hostHeader: request.headers["host"], expectedListeningPort: activeBoundPort) else {
                completion(WiFiHTTPResponse(statusCode: 403, reason: "Forbidden", contentType: "application/json; charset=utf-8", body: Self.jsonError("拒绝跨站请求")))
                return
            }
            completion(WiFiHTTPResponse(statusCode: 204, reason: "No Content", contentType: "text/plain", body: Data()))
            return
        }

        if request.method == "GET", pathOnly == "/" || pathOnly == "/index.html" {
            let requiresPIN = accessToken != nil
            let pageHTML = Self.uploadPageHTML.replacingOccurrences(
                of: "__PUREREAD_REQUIRES_TOKEN__",
                with: requiresPIN ? "true" : "false"
            )
            let html = Data(pageHTML.utf8)
            completion(WiFiHTTPResponse(statusCode: 200, reason: "OK", contentType: "text/html; charset=utf-8", body: html))
            return
        }

        if request.method == "GET", pathOnly == "/status" {
            guard Self.isAllowedOrigin(origin: request.headers["origin"], hostHeader: request.headers["host"], expectedListeningPort: activeBoundPort) else {
                completion(WiFiHTTPResponse(statusCode: 403, reason: "Forbidden", contentType: "application/json; charset=utf-8", body: Self.jsonError("拒绝跨站访问")))
                return
            }
            let authRequired = accessToken != nil
            switch evaluateAuthorization(request, countMissingAsFailure: false) {
            case .authorized:
                let snapshot = statusItems
                let payload = StatusPayload(ok: true, authRequired: authRequired, authorized: true, files: snapshot)
                let data = (try? JSONEncoder().encode(payload)) ?? Data("{\"ok\":true,\"authRequired\":false,\"authorized\":true,\"files\":[]}".utf8)
                completion(WiFiHTTPResponse(statusCode: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: data))
            case .missingToken:
                let payload = StatusPayload(ok: true, authRequired: true, authorized: false, files: [])
                let data = (try? JSONEncoder().encode(payload)) ?? Data("{\"ok\":true,\"authRequired\":true,\"authorized\":false,\"files\":[]}".utf8)
                completion(WiFiHTTPResponse(statusCode: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: data))
            case .invalidToken:
                completion(WiFiHTTPResponse(statusCode: 401, reason: "Unauthorized", contentType: "application/json; charset=utf-8", body: Self.jsonError("配对码无效，请核对手机端 6 位配对码")))
            case .lockedOut(let remaining):
                completion(WiFiHTTPResponse(statusCode: 429, reason: "Too Many Requests", contentType: "application/json; charset=utf-8", body: Self.jsonError("多次配对码错误，请 \(remaining) 秒后使用手机端新配对码重试")))
            }
            return
        }

        if request.method == "POST", pathOnly == "/upload" {
            guard Self.isAllowedOrigin(origin: request.headers["origin"], hostHeader: request.headers["host"], expectedListeningPort: activeBoundPort) else {
                if let bodyURL = request.bodyFileURL { try? FileManager.default.removeItem(at: bodyURL) }
                completion(WiFiHTTPResponse(statusCode: 403, reason: "Forbidden", contentType: "application/json; charset=utf-8", body: Self.jsonError("拒绝跨站上传请求")))
                return
            }
            switch evaluateAuthorization(request, countMissingAsFailure: true) {
            case .authorized:
                handleUpload(request: request, completion: completion)
            case .missingToken, .invalidToken:
                if let bodyURL = request.bodyFileURL { try? FileManager.default.removeItem(at: bodyURL) }
                completion(WiFiHTTPResponse(statusCode: 401, reason: "Unauthorized", contentType: "application/json; charset=utf-8", body: Self.jsonError("配对码无效，请核对手机端 6 位配对码")))
            case .lockedOut(let remaining):
                if let bodyURL = request.bodyFileURL { try? FileManager.default.removeItem(at: bodyURL) }
                completion(WiFiHTTPResponse(statusCode: 429, reason: "Too Many Requests", contentType: "application/json; charset=utf-8", body: Self.jsonError("多次配对码错误，请 \(remaining) 秒后使用手机端新配对码重试")))
            }
            return
        }

        let notFound = Data("{\"ok\":false,\"error\":\"Not Found\"}".utf8)
        completion(WiFiHTTPResponse(statusCode: 404, reason: "Not Found", contentType: "application/json; charset=utf-8", body: notFound))
    }

    private func handleUpload(
        request: WiFiHTTPRequest,
        completion: @escaping @Sendable (WiFiHTTPResponse) -> Void
    ) {
        guard let bodyFileURL = request.bodyFileURL else {
            let err = Data("{\"ok\":false,\"error\":\"上传内容为空\"}".utf8)
            completion(WiFiHTTPResponse(statusCode: 400, reason: "Bad Request", contentType: "application/json; charset=utf-8", body: err))
            return
        }

        let stagingRoot = stagingDirectory
        let contentType = request.headers["content-type"] ?? ""
        let xFilename = request.headers["x-filename"]
        let handler = onReceivedFile

        Task.detached(priority: .userInitiated) { [weak self] in
            let batchDir = stagingRoot.appendingPathComponent("batch-\(UUID().uuidString)", isDirectory: true)
            defer {
                try? FileManager.default.removeItem(at: bodyFileURL)
                try? FileManager.default.removeItem(at: batchDir)
            }

            let extractedFiles: [WiFiTransferMultipartParser.ExtractedFile]
            do {
                if let boundary = WiFiTransferMultipartParser.extractBoundary(from: contentType) {
                    extractedFiles = try WiFiTransferMultipartParser.extractFiles(
                        fromBodyFileAt: bodyFileURL,
                        boundary: boundary,
                        into: batchDir
                    )
                } else {
                    try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
                    let decodedName = xFilename?.removingPercentEncoding ?? xFilename ?? "upload.bin"
                    let filename = WiFiTransferMultipartParser.sanitizeFilename(decodedName)
                    let target = batchDir.appendingPathComponent(filename)
                    try FileManager.default.moveItem(at: bodyFileURL, to: target)
                    let attrs = try? FileManager.default.attributesOfItem(atPath: target.path)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    extractedFiles = [
                        WiFiTransferMultipartParser.ExtractedFile(
                            filename: filename,
                            fileURL: target,
                            byteCount: size,
                            contentType: contentType.isEmpty ? nil : contentType
                        )
                    ]
                }
            } catch {
                let errBody = Self.jsonError("文件解析失败：\(error.localizedDescription)")
                completion(WiFiHTTPResponse(statusCode: 400, reason: "Bad Request", contentType: "application/json; charset=utf-8", body: errBody))
                return
            }

            guard !extractedFiles.isEmpty else {
                let errBody = Self.jsonError("未在请求中检测到有效文件")
                completion(WiFiHTTPResponse(statusCode: 400, reason: "Bad Request", contentType: "application/json; charset=utf-8", body: errBody))
                return
            }

            var uploadedResults: [WiFiTransferStatusItem] = []
            for file in extractedFiles {
                let kind = WiFiTransferFileKind.classify(filename: file.filename)
                let outcome: WiFiTransferImportOutcome
                if let handler {
                    outcome = await handler(file.fileURL, kind)
                } else {
                    outcome = WiFiTransferImportOutcome(succeeded: true, status: "已接收", message: "")
                }
                let item = WiFiTransferStatusItem(
                    id: UUID().uuidString,
                    filename: file.filename,
                    kind: kind.rawValue,
                    byteCount: file.byteCount,
                    succeeded: outcome.succeeded,
                    status: outcome.status,
                    message: outcome.message,
                    timestamp: Date().timeIntervalSince1970
                )
                uploadedResults.append(item)
            }

            if let self {
                let itemsToAppend = uploadedResults
                self.queue.async {
                    self.statusItems.insert(contentsOf: itemsToAppend.reversed(), at: 0)
                    if self.statusItems.count > 100 {
                        self.statusItems = Array(self.statusItems.prefix(100))
                    }
                }
            }

            let responsePayload = UploadResponsePayload(
                ok: uploadedResults.allSatisfy(\.succeeded),
                files: uploadedResults
            )
            let data = (try? JSONEncoder().encode(responsePayload)) ?? Data("{\"ok\":true,\"files\":[]}".utf8)
            completion(WiFiHTTPResponse(statusCode: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: data))
        }
    }

    private func emitState(_ state: WiFiTransferServerState) {
        let callback = onStateChange
        callback?(state)
    }

    private static func jsonError(_ message: String) -> Data {
        struct ErrorPayload: Encodable {
            let ok = false
            let error: String
        }
        return (try? JSONEncoder().encode(ErrorPayload(error: message)))
            ?? Data("{\"ok\":false,\"error\":\"请求失败\"}".utf8)
    }

    private struct StatusPayload: Encodable {
        let ok: Bool
        let authRequired: Bool
        let authorized: Bool
        let files: [WiFiTransferStatusItem]
    }

    private struct UploadResponsePayload: Encodable {
        let ok: Bool
        let files: [WiFiTransferStatusItem]
    }

    static let uploadPageHTML: String = """
    <!DOCTYPE html>
    <html lang="zh-CN">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <title>纯阅 · Wi-Fi 传书</title>
    <style>
    :root{--bg:#fcfcfc;--card:#f3f3f4;--surface:#ffffff;--ink:#171717;--muted:#6e6e73;--border:#e6e6e8;--accent:#171717;--accent-fg:#ffffff;--ok:#15803d;--warn:#b45309;--err:#b91c1c;--coral:#c27a45}
    @media(prefers-color-scheme:dark){:root{--bg:#111113;--card:#1c1c1f;--surface:#232326;--ink:#f5f5f7;--muted:#9a9aa0;--border:#363639;--accent:#414148;--accent-fg:#ffffff;--ok:#4ade80;--warn:#fbbf24;--err:#f87171;--coral:#d48f5c}}
    *{box-sizing:border-box}
    body{margin:0;padding:24px 16px 48px;font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Helvetica Neue",sans-serif;background:var(--bg);color:var(--ink);line-height:1.5}
    .wrap{max-width:680px;margin:0 auto}
    header{margin-bottom:24px}
    h1{margin:0 0 6px;font-size:24px;font-weight:700;letter-spacing:-0.01em}
    .sub{margin:0;color:var(--muted);font-size:14px}
    .chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px}
    .chip{font-size:12px;padding:4px 10px;border-radius:999px;background:var(--card);border:1px solid var(--border);color:var(--muted)}
    .dropzone{background:var(--card);border:2px dashed var(--border);border-radius:20px;padding:38px 20px;text-align:center;cursor:pointer;transition:border-color .18s,background .18s}
    .dropzone.drag{border-color:var(--coral);background:var(--surface)}
    .drop-title{font-size:17px;font-weight:600;margin:0 0 6px}
    .drop-hint{font-size:13px;color:var(--muted);margin:0 0 18px}
    .btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;padding:10px 20px;border-radius:999px;border:none;background:var(--accent);color:var(--accent-fg);font-size:14px;font-weight:600;cursor:pointer}
    .btn:active{opacity:.85}
    input[type=file]{display:none}
    .section-title{font-size:14px;font-weight:600;color:var(--muted);margin:28px 0 10px}
    .list{display:flex;flex-direction:column;gap:10px}
    .item{background:var(--surface);border:1px solid var(--border);border-radius:14px;padding:14px 16px}
    .row{display:flex;align-items:center;justify-content:space-between;gap:12px}
    .name{font-size:14px;font-weight:600;word-break:break-all}
    .meta{font-size:12px;color:var(--muted);margin-top:4px}
    .badge{font-size:12px;font-weight:600;padding:3px 9px;border-radius:999px;white-space:nowrap}
    .badge.ok{color:var(--ok);background:color-mix(in srgb,var(--ok) 14%,transparent)}
    .badge.pending{color:var(--warn);background:color-mix(in srgb,var(--warn) 14%,transparent)}
    .badge.err{color:var(--err);background:color-mix(in srgb,var(--err) 14%,transparent)}
    .bar-bg{height:5px;border-radius:999px;background:var(--card);overflow:hidden;margin-top:10px}
    .bar-fill{height:100%;width:0%;background:var(--coral);transition:width .12s linear}
    .empty{text-align:center;color:var(--muted);font-size:13px;padding:24px;background:var(--card);border-radius:14px}
    </style>
    </head>
    <body>
    <div class="wrap">
      <header>
        <h1>纯阅 · Wi-Fi 传书</h1>
        <p class="sub">拖拽或选择文件即可直接传输到本机书架，支持多文件连续上传（单文件最大 128 MB）。</p>
        <div class="chips">
          <span class="chip">TXT / EPUB / PDF / CBZ / MOBI / AZW3 / DOCX / MD / HTML 电子书</span>
          <span class="chip">JSON 书源 / 净化规则 / 在线朗读</span>
          <span class="chip">ZIP 备份包 / 书籍压缩包</span>
        </div>
      </header>
      <div id="tokenBox" class="item" style="display:none;margin-bottom:16px">
        <div class="row">
          <div>
            <div class="name">安全配对码</div>
            <div class="meta">请输入手机「Wi-Fi 传书」页面显示的 6 位配对码（扫码打开会自动填入）</div>
          </div>
          <input id="tokenInput" type="text" inputmode="numeric" maxlength="6" placeholder="6 位配对码" style="width:128px;padding:8px 10px;border-radius:10px;border:1px solid var(--border);background:var(--card);color:var(--ink);font-size:16px;font-weight:700;letter-spacing:2px;text-align:center">
        </div>
      </div>
      <div id="dropzone" class="dropzone" role="button" tabindex="0">
        <p class="drop-title">将文件拖到这里</p>
        <p class="drop-hint">或点击下方按钮从电脑 / 手机中选择多个文件</p>
        <button id="pickBtn" class="btn" type="button">选择文件上传</button>
        <input id="fileInput" type="file" multiple accept=".txt,.epub,.pdf,.cbz,.md,.markdown,.html,.htm,.docx,.mobi,.azw3,.prc,.json,.zip">
      </div>
      <div class="section-title">传输记录</div>
      <div id="list" class="list"><div class="empty">暂无传输记录</div></div>
    </div>
    <script>
    const requiresToken=__PUREREAD_REQUIRES_TOKEN__;
    const urlParams=new URLSearchParams(window.location.search);
    const tokenBox=document.getElementById('tokenBox');
    const tokenInput=document.getElementById('tokenInput');
    let authToken=(urlParams.get('token')||'').trim();
    if(requiresToken){
      tokenBox.style.display=authToken?'none':'block';
      tokenInput.value=authToken;
      tokenInput.addEventListener('input',()=>{authToken=tokenInput.value.trim();if(authToken.length===6)refreshStatus();});
    }
    const dropzone=document.getElementById('dropzone');
    const fileInput=document.getElementById('fileInput');
    const pickBtn=document.getElementById('pickBtn');
    const listEl=document.getElementById('list');
    const activeItems=[];
    let serverItems=[];

    function fmtBytes(b){
      if(!b||b<1024)return (b||0)+' B';
      const u=['KB','MB','GB'];let i=-1;let v=b;
      do{v/=1024;i++;}while(v>=1024&&i<u.length-1);
      return v.toFixed(v>=10?1:2)+' '+u[i];
    }
    function esc(s){return String(s||'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
    function badgeClass(item){
      if(item.uploading)return 'pending';
      if(!item.succeeded)return 'err';
      if((item.status||'').indexOf('待确认')>=0)return 'pending';
      return 'ok';
    }
    function render(){
      const all=[...activeItems,...serverItems];
      if(!all.length){listEl.innerHTML='<div class="empty">暂无传输记录</div>';return;}
      listEl.innerHTML=all.map(item=>{
        const cls=badgeClass(item);
        const pct=item.progress!=null?item.progress:100;
        return '<div class="item"><div class="row"><div class="name">'+esc(item.filename)+'</div><span class="badge '+cls+'">'+esc(item.status)+'</span></div>'
          +'<div class="meta">'+fmtBytes(item.byteCount)+(item.message?' · '+esc(item.message):'')+'</div>'
          +(item.uploading?'<div class="bar-bg"><div class="bar-fill" style="width:'+pct+'%"></div></div>':'')
          +'</div>';
      }).join('');
    }
    async function refreshStatus(){
      if(requiresToken&&!authToken){tokenBox.style.display='block';return;}
      try{
        const headers=authToken?{'X-PureRead-Token':authToken}:{};
        const res=await fetch('/status',{cache:'no-store',headers});
        if(res.status===401||res.status===429){if(requiresToken)tokenBox.style.display='block';return;}
        if(!res.ok)return;
        const json=await res.json();
        if(json.authRequired&&!json.authorized){tokenBox.style.display='block';return;}
        if(requiresToken&&json.authorized){tokenBox.style.display='none';}
        if(Array.isArray(json.files)){serverItems=json.files;render();}
      }catch(e){}
    }
    function uploadOne(file){
      return new Promise(resolve=>{
        if(requiresToken&&!authToken){
          tokenBox.style.display='block';
          tokenInput.focus();
          activeItems.unshift({filename:file.name,byteCount:file.size,uploading:false,succeeded:false,status:'需验证',progress:0,message:'请先输入手机端 6 位配对码'});
          render();
          resolve();
          return;
        }
        const entry={filename:file.name,byteCount:file.size,uploading:true,succeeded:true,status:'上传中 0%',progress:0,message:''};
        activeItems.unshift(entry);
        render();
        const form=new FormData();
        form.append('file',file,file.name);
        const xhr=new XMLHttpRequest();
        xhr.open('POST','/upload',true);
        if(authToken){xhr.setRequestHeader('X-PureRead-Token',authToken);}
        xhr.upload.onprogress=e=>{
          if(e.lengthComputable){
            const pct=Math.min(99,Math.round(e.loaded/e.total*100));
            entry.progress=pct;
            entry.status='上传中 '+pct+'%';
            render();
          }
        };
        xhr.onload=()=>{
          entry.uploading=false;
          entry.progress=100;
          try{
            const json=JSON.parse(xhr.responseText);
            if(xhr.status>=200&&xhr.status<300&&Array.isArray(json.files)&&json.files.length){
              const idx=activeItems.indexOf(entry);
              if(idx>=0)activeItems.splice(idx,1);
              refreshStatus();
              resolve();
              return;
            }
            if(xhr.status===401&&requiresToken){tokenBox.style.display='block';tokenInput.focus();}
            entry.succeeded=false;
            entry.status='失败';
            entry.message=json.error||('HTTP '+xhr.status);
          }catch(err){
            entry.succeeded=false;
            entry.status='失败';
            entry.message='响应解析失败';
          }
          render();
          resolve();
        };
        xhr.onerror=()=>{
          entry.uploading=false;
          entry.succeeded=false;
          entry.status='连接中断';
          entry.message='请确认手机仍停留在 Wi-Fi 传书页面';
          render();
          resolve();
        };
        xhr.send(form);
      });
    }
    async function enqueueFiles(fileList){
      const files=Array.from(fileList||[]);
      for(const f of files){await uploadOne(f);}
    }
    pickBtn.addEventListener('click',e=>{e.stopPropagation();fileInput.click();});
    dropzone.addEventListener('click',()=>fileInput.click());
    fileInput.addEventListener('change',e=>{enqueueFiles(e.target.files);fileInput.value='';});
    ['dragenter','dragover'].forEach(ev=>dropzone.addEventListener(ev,e=>{e.preventDefault();dropzone.classList.add('drag');}));
    ['dragleave','drop'].forEach(ev=>dropzone.addEventListener(ev,e=>{e.preventDefault();dropzone.classList.remove('drag');}));
    dropzone.addEventListener('drop',e=>{enqueueFiles(e.dataTransfer.files);});
    refreshStatus();
    setInterval(()=>{if(!document.hidden){refreshStatus();}}, 8000);
    document.addEventListener('visibilitychange',()=>{if(!document.hidden){refreshStatus();}});
    </script>
    </body>
    </html>
    """
}

private struct WiFiHTTPRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let bodyFileURL: URL?
    let isLoopbackClient: Bool
}

private struct WiFiHTTPResponse: Sendable {
    let statusCode: Int
    let reason: String
    let contentType: String
    let body: Data
}

private final class WiFiHTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let stagingDirectory: URL
    private let maxHeaderBytes: Int
    private let maxUploadBytes: Int64
    private let idleTimeoutSeconds: TimeInterval
    private let isLoopbackClient: Bool
    private let onRequest: @Sendable (WiFiHTTPRequest, @escaping @Sendable (WiFiHTTPResponse) -> Void) -> Void
    private let onClose: @Sendable (WiFiHTTPConnection) -> Void

    private var headerBuffer = Data()
    private var parsedMethod: String?
    private var parsedPath: String?
    private var parsedHeaders: [String: String] = [:]
    private var expectedContentLength: Int64 = 0
    private var receivedBodyBytes: Int64 = 0
    private var bodyFileURL: URL?
    private var bodyFileHandle: FileHandle?
    private var idleTimer: DispatchSourceTimer?
    private var isFinished = false

    private static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A])

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        stagingDirectory: URL,
        maxHeaderBytes: Int,
        maxUploadBytes: Int64,
        idleTimeoutSeconds: TimeInterval,
        isLoopbackClient: Bool,
        onRequest: @escaping @Sendable (WiFiHTTPRequest, @escaping @Sendable (WiFiHTTPResponse) -> Void) -> Void,
        onClose: @escaping @Sendable (WiFiHTTPConnection) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.stagingDirectory = stagingDirectory
        self.maxHeaderBytes = maxHeaderBytes
        self.maxUploadBytes = maxUploadBytes
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.isLoopbackClient = isLoopbackClient
        self.onRequest = onRequest
        self.onClose = onClose
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.cleanupAndClose()
            default:
                break
            }
        }
        connection.start(queue: queue)
        resetIdleTimer()
        receiveNextChunk()
    }

    func cancel() {
        isFinished = true
        cancelIdleTimer()
        closeBodyHandle(deletingFile: true)
        connection.cancel()
    }

    private func resetIdleTimer() {
        cancelIdleTimer()
        guard !isFinished, idleTimeoutSeconds > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + idleTimeoutSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isFinished else { return }
            self.cleanupAndClose()
        }
        idleTimer = timer
        timer.resume()
    }

    private func cancelIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func receiveNextChunk() {
        guard !isFinished else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !self.isFinished else { return }
            if let error {
                _ = error
                self.cleanupAndClose()
                return
            }
            if let data, !data.isEmpty {
                self.resetIdleTimer()
                self.processIncoming(data)
            }
            if self.isFinished { return }
            if isComplete {
                if self.parsedMethod != nil, self.receivedBodyBytes >= self.expectedContentLength {
                    self.dispatchCompletedRequest()
                } else {
                    self.cleanupAndClose()
                }
            } else {
                self.receiveNextChunk()
            }
        }
    }

    private func processIncoming(_ chunk: Data) {
        if parsedMethod == nil {
            headerBuffer.append(chunk)
            if let terminatorRange = headerBuffer.range(of: Self.headerTerminator) {
                let headerSlice = headerBuffer[headerBuffer.startIndex..<terminatorRange.lowerBound]
                let trailingBody = Data(headerBuffer[terminatorRange.upperBound..<headerBuffer.endIndex])
                headerBuffer.removeAll(keepingCapacity: false)

                guard parseHTTPHeaders(from: Data(headerSlice)) else {
                    sendResponse(WiFiHTTPResponse(
                        statusCode: 400,
                        reason: "Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":false,\"error\":\"请求头无效\"}".utf8)
                    ))
                    return
                }

                if expectedContentLength > maxUploadBytes {
                    sendResponse(WiFiHTTPResponse(
                        statusCode: 413,
                        reason: "Payload Too Large",
                        contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":false,\"error\":\"单次上传不能超过 128 MB\"}".utf8)
                    ))
                    return
                }

                if parsedHeaders["expect"]?.lowercased() == "100-continue" {
                    let cont = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
                    connection.send(content: cont, completion: .idempotent)
                }

                if expectedContentLength == 0 {
                    dispatchCompletedRequest()
                    return
                }

                guard openBodyStagingFile() else {
                    sendResponse(WiFiHTTPResponse(
                        statusCode: 500,
                        reason: "Internal Server Error",
                        contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":false,\"error\":\"无法创建暂存文件\"}".utf8)
                    ))
                    return
                }

                if !trailingBody.isEmpty {
                    appendBodyChunk(trailingBody)
                }
            } else if headerBuffer.count > maxHeaderBytes {
                sendResponse(WiFiHTTPResponse(
                    statusCode: 431,
                    reason: "Request Header Fields Too Large",
                    contentType: "application/json; charset=utf-8",
                    body: Data("{\"ok\":false,\"error\":\"请求头过大\"}".utf8)
                ))
            }
        } else {
            appendBodyChunk(chunk)
        }
    }

    private func parseHTTPHeaders(from data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return false }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return false }
        parsedMethod = String(parts[0]).uppercased()
        parsedPath = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        parsedHeaders = headers
        if let lengthStr = headers["content-length"], let length = Int64(lengthStr), length >= 0 {
            expectedContentLength = length
        } else {
            expectedContentLength = 0
        }
        return true
    }

    private func openBodyStagingFile() -> Bool {
        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            let url = stagingDirectory.appendingPathComponent("req-\(UUID().uuidString).body")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            bodyFileHandle = try FileHandle(forWritingTo: url)
            bodyFileURL = url
            return true
        } catch {
            return false
        }
    }

    private func appendBodyChunk(_ chunk: Data) {
        let remaining = expectedContentLength - receivedBodyBytes
        guard remaining > 0 else {
            dispatchCompletedRequest()
            return
        }
        let bytesToWrite: Data
        if Int64(chunk.count) > remaining {
            bytesToWrite = chunk.prefix(Int(remaining))
        } else {
            bytesToWrite = chunk
        }
        do {
            try bodyFileHandle?.write(contentsOf: bytesToWrite)
            receivedBodyBytes += Int64(bytesToWrite.count)
            if receivedBodyBytes >= expectedContentLength {
                dispatchCompletedRequest()
            }
        } catch {
            sendResponse(WiFiHTTPResponse(
                statusCode: 500,
                reason: "Internal Server Error",
                contentType: "application/json; charset=utf-8",
                body: Data("{\"ok\":false,\"error\":\"写入上传数据失败\"}".utf8)
            ))
        }
    }

    private func dispatchCompletedRequest() {
        guard !isFinished, let method = parsedMethod, let path = parsedPath else { return }
        isFinished = true
        cancelIdleTimer()
        closeBodyHandle(deletingFile: false)
        let request = WiFiHTTPRequest(
            method: method,
            path: path,
            headers: parsedHeaders,
            bodyFileURL: bodyFileURL,
            isLoopbackClient: isLoopbackClient
        )
        bodyFileURL = nil
        onRequest(request) { [weak self] response in
            guard let connectionSelf = self else { return }
            connectionSelf.queue.async {
                connectionSelf.sendResponse(response)
            }
        }
    }

    private func sendResponse(_ response: WiFiHTTPResponse) {
        isFinished = true
        cancelIdleTimer()
        closeBodyHandle(deletingFile: true)
        var head = "HTTP/1.1 \(response.statusCode) \(response.reason)\r\n"
        head += "Content-Type: \(response.contentType)\r\n"
        head += "Content-Length: \(response.body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n"
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(response.body)

        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.cleanupAndClose()
        })
    }

    private func closeBodyHandle(deletingFile: Bool) {
        try? bodyFileHandle?.close()
        bodyFileHandle = nil
        if deletingFile, let url = bodyFileURL {
            try? FileManager.default.removeItem(at: url)
            bodyFileURL = nil
        }
    }

    private func cleanupAndClose() {
        isFinished = true
        cancelIdleTimer()
        closeBodyHandle(deletingFile: true)
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose(self)
    }
}
