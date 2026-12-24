import Darwin
import Foundation
#if canImport(OSLog)
import OSLog
#endif

/// PureRead 独立日志级别。
public enum PureReadLogLevel: String, Codable, CaseIterable, Sendable {
    case info
    case warning
    case error

    public var displayBadge: String {
        switch self {
        case .info: return "INFO"
        case .warning: return "WARN"
        case .error: return "ERROR"
        }
    }
}

/// PureRead 结构化诊断事件。
public struct PureReadLogEvent: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var level: PureReadLogLevel
    public var category: String
    public var message: String

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        level: PureReadLogLevel,
        category: String,
        message: String
    ) {
        self.id = id
        self.date = date
        self.level = level
        self.category = category
        self.message = message
    }
}

/// 日志输出槽协议：由宿主层注入具体落盘实现。
public protocol PureReadDiagnosticSink: Sendable {
    func record(
        _ level: PureReadLogLevel,
        category: String,
        message: String,
        preserveFullMessage: Bool,
        alwaysRecord: Bool
    )
    func recentEvents() -> [PureReadLogEvent]
    func clear()
    var logFileURL: URL? { get }
}

public extension PureReadDiagnosticSink {
    func record(
        _ level: PureReadLogLevel = .info,
        category: String,
        message: String
    ) {
        record(level, category: category, message: message, preserveFullMessage: false, alwaysRecord: false)
    }

    func clear() {}
    var logFileURL: URL? { nil }
}

/// 内存诊断槽（默认回退实现，也用于单元测试与无宿主环境的纯包运行）。
public final class PureReadInMemoryDiagnosticSink: PureReadDiagnosticSink, @unchecked Sendable {
    private let maximumEntries: Int
    private let storage = LockedBox<[PureReadLogEvent]>([])

    public init(maximumEntries: Int = 500) {
        self.maximumEntries = max(1, maximumEntries)
    }

    public func record(
        _ level: PureReadLogLevel,
        category: String,
        message: String,
        preserveFullMessage: Bool,
        alwaysRecord: Bool
    ) {
        let trimmed = preserveFullMessage ? String(message.prefix(16_384)) : String(message.prefix(2048))
        let event = PureReadLogEvent(
            level: level,
            category: String(category.prefix(80)),
            message: trimmed
        )
        storage.withLock { events in
            events.append(event)
            if events.count > maximumEntries {
                events.removeFirst(events.count - maximumEntries)
            }
        }
    }

    public func recentEvents() -> [PureReadLogEvent] {
        storage.withLock { Array($0.reversed()) }
    }

    public func clear() {
        storage.withLock { $0.removeAll() }
    }
}

/// 持久化 NDJSON 诊断日志槽：每条日志实时以 POSIX 追加写入磁盘（进程即便下一毫秒发生闪退，操作系统页缓存中的面包屑仍会落盘），
/// 启动时自动回读历史记录并容忍崩溃造成的半行截断，超过阈值自动滚动压缩避免体积无限增长。
public final class PureReadPersistentDiagnosticSink: PureReadDiagnosticSink, @unchecked Sendable {
    private struct State {
        var events: [PureReadLogEvent] = []
        var linesOnDisk: Int = 0
        var pendingWriteBuffer = Data()
        var pendingLineCount: Int = 0
        var openFD: Int32 = -1
        var flushScheduled: Bool = false
    }

    public let directoryURL: URL
    public let fileURL: URL
    private let maximumEntries: Int
    private let mirrorToOSLog: Bool
    private let state = LockedBox<State>(State())
    private let flushQueue = DispatchQueue(label: "top.wmgx.pureread.diagnostics-flush", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public var logFileURL: URL? { fileURL }

    public static func defaultDirectoryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("PureRead/Diagnostics", isDirectory: true)
    }

    public init(
        directoryURL: URL? = nil,
        maximumEntries: Int = 1000,
        mirrorToOSLog: Bool = true
    ) {
        let dir = directoryURL ?? Self.defaultDirectoryURL()
        self.directoryURL = dir
        self.fileURL = dir.appendingPathComponent("events.ndjson", isDirectory: false)
        self.maximumEntries = max(10, maximumEntries)
        self.mirrorToOSLog = mirrorToOSLog

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        self.decoder = dec

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        loadExistingEvents()
    }

    deinit {
        state.withLock { st in
            flushPendingLocked(&st)
            closeFDLocked(&st)
        }
    }

    public func record(
        _ level: PureReadLogLevel,
        category: String,
        message: String,
        preserveFullMessage: Bool,
        alwaysRecord: Bool
    ) {
        let trimmed = preserveFullMessage ? String(message.prefix(16_384)) : String(message.prefix(2048))
        let safeCategory = String(category.prefix(80))
        let event = PureReadLogEvent(
            level: level,
            category: safeCategory,
            message: trimmed
        )

        #if canImport(OSLog)
        if mirrorToOSLog {
            let logger = Logger(subsystem: "top.wmgx.purereader", category: safeCategory)
            switch level {
            case .info:
                logger.info("\(trimmed, privacy: .public)")
            case .warning:
                logger.warning("\(trimmed, privacy: .public)")
            case .error:
                logger.error("\(trimmed, privacy: .public)")
            }
        }
        #endif

        var shouldScheduleDeferredFlush = false
        state.withLock { st in
            st.events.append(event)
            if st.events.count > maximumEntries {
                st.events.removeFirst(st.events.count - maximumEntries)
            }
            if let encodedLine = encodeLine(event) {
                st.pendingWriteBuffer.append(encodedLine)
                st.pendingLineCount += 1
            }
            let urgent = (level != .info) || alwaysRecord || st.pendingLineCount >= 16 || st.pendingWriteBuffer.count >= 8192
            if urgent {
                flushPendingLocked(&st)
            } else if !st.flushScheduled {
                st.flushScheduled = true
                shouldScheduleDeferredFlush = true
            }
            if st.linesOnDisk >= maximumEntries * 2 {
                flushPendingLocked(&st)
                rewriteLocked(&st, events: st.events)
                st.linesOnDisk = st.events.count
            }
        }

        if shouldScheduleDeferredFlush {
            flushQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.flushBufferedWrites()
            }
        }
    }

    public func flushBufferedWrites() {
        state.withLock { st in
            st.flushScheduled = false
            flushPendingLocked(&st)
            if st.linesOnDisk >= maximumEntries * 2 {
                rewriteLocked(&st, events: st.events)
                st.linesOnDisk = st.events.count
            }
        }
    }

    public func recentEvents() -> [PureReadLogEvent] {
        state.withLock { st in
            flushPendingLocked(&st)
            return Array(st.events.reversed())
        }
    }

    public func clear() {
        state.withLock { st in
            st.events.removeAll()
            st.linesOnDisk = 0
            st.pendingWriteBuffer.removeAll(keepingCapacity: false)
            st.pendingLineCount = 0
            closeFDLocked(&st)
            try? Data().write(to: fileURL, options: .atomic)
        }
    }

    private func loadExistingEvents() {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return }
        var loaded: [PureReadLogEvent] = []
        var totalLines = 0
        var hadCorruptLine = false

        for slice in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            totalLines += 1
            if let ev = try? decoder.decode(PureReadLogEvent.self, from: Data(slice)) {
                loaded.append(ev)
            } else {
                hadCorruptLine = true
            }
        }

        if loaded.count > maximumEntries {
            loaded = Array(loaded.suffix(maximumEntries))
        }

        state.withLock { st in
            st.events = loaded
            st.linesOnDisk = totalLines
            if hadCorruptLine || totalLines > maximumEntries * 2 {
                rewriteLocked(&st, events: loaded)
                st.linesOnDisk = loaded.count
            }
        }
    }

    private func encodeLine(_ event: PureReadLogEvent) -> Data? {
        guard var data = try? encoder.encode(event) else { return nil }
        data.append(0x0A)
        return data
    }

    private func closeFDLocked(_ st: inout State) {
        if st.openFD >= 0 {
            Darwin.close(st.openFD)
            st.openFD = -1
        }
    }

    private func ensureOpenFDLocked(_ st: inout State) -> Int32 {
        if st.openFD >= 0 {
            return st.openFD
        }
        let path = fileURL.path
        var fd = path.withCString { cPath in
            Darwin.open(cPath, O_WRONLY | O_CREAT | O_APPEND, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        }
        if fd < 0 {
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            fd = path.withCString { cPath in
                Darwin.open(cPath, O_WRONLY | O_CREAT | O_APPEND, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
            }
        }
        st.openFD = fd
        return fd
    }

    private func flushPendingLocked(_ st: inout State) {
        guard !st.pendingWriteBuffer.isEmpty else { return }
        let fd = ensureOpenFDLocked(&st)
        if fd >= 0 {
            writeAll(fd: fd, data: st.pendingWriteBuffer)
            st.linesOnDisk += st.pendingLineCount
        }
        st.pendingWriteBuffer.removeAll(keepingCapacity: true)
        st.pendingLineCount = 0
    }

    private func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                if n <= 0 { break }
                written += n
            }
        }
    }

    private func rewriteLocked(_ st: inout State, events: [PureReadLogEvent]) {
        closeFDLocked(&st)
        var buffer = Data()
        buffer.reserveCapacity(events.count * 180)
        for ev in events {
            if let line = encodeLine(ev) {
                buffer.append(line)
            }
        }
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? buffer.write(to: fileURL, options: .atomic)
    }
}

/// 全局诊断路由入口，允许 PureRead 自研模块零耦合上报事件。
public final class PureReadDiagnostics: @unchecked Sendable {
    public static let shared = PureReadDiagnostics()

    private static let redactionRules: [(regex: NSRegularExpression, replacement: String)] = {
        let rawRules: [(String, String)] = [
            (#"(?i)(Bearer|Basic)\s+[A-Za-z0-9\-._~+/=]{6,}"#, "$1 [REDACTED]"),
            (#"(?i)((?:api[_-]?key|password|passwd|pwd|secret|access[_-]?token|refresh[_-]?token|authorization|cookie)\s*[:=]\s*["']?)[^\s"',;}{&]{4,}"#, "$1[REDACTED]")
        ]
        return rawRules.compactMap { pattern, replacement in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, replacement)
        }
    }()

    private let sinkBox: LockedBox<any PureReadDiagnosticSink>
    private let userDefaultsSuiteName: String?

    public init(
        sink: any PureReadDiagnosticSink = PureReadInMemoryDiagnosticSink(),
        userDefaultsSuiteName: String? = nil
    ) {
        self.sinkBox = LockedBox(sink)
        self.userDefaultsSuiteName = userDefaultsSuiteName
    }

    public var sink: any PureReadDiagnosticSink {
        get { sinkBox.value }
        set { sinkBox.value = newValue }
    }

    public var activeLogFileURL: URL? {
        sinkBox.value.logFileURL
    }

    public func install(_ sink: any PureReadDiagnosticSink) {
        sinkBox.value = sink
    }

    public func record(
        _ level: PureReadLogLevel = .info,
        category: String,
        message: String,
        preserveFullMessage: Bool = false,
        alwaysRecord: Bool = false
    ) {
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let enabled = defaults.object(forKey: "pureread.diagnosticsEnabled") as? Bool ?? true
        guard alwaysRecord || enabled else { return }
        let sanitized = Self.redactSensitive(message)
        sinkBox.value.record(
            level,
            category: category,
            message: sanitized,
            preserveFullMessage: preserveFullMessage,
            alwaysRecord: alwaysRecord
        )
    }

    /// 自动脱敏日志中的 Bearer / Basic 认证令牌、API Key、密码及 Cookie 字段。
    public static func redactSensitive(_ raw: String) -> String {
        // 高频无敏感字样日志快速旁路，跳过两趟正则扫描
        let mightContainSecret = raw.contains(":") || raw.contains("=")
            || raw.range(of: "bearer", options: .caseInsensitive) != nil
            || raw.range(of: "basic", options: .caseInsensitive) != nil
        guard mightContainSecret else { return raw }
        guard !raw.isEmpty else { return raw }
        var output = raw
        for rule in redactionRules {
            let range = NSRange(output.startIndex..., in: output)
            output = rule.regex.stringByReplacingMatches(in: output, range: range, withTemplate: rule.replacement)
        }
        return output
    }

    public func recentEvents() -> [PureReadLogEvent] {
        sinkBox.value.recentEvents()
    }

    public func clear() {
        sinkBox.value.clear()
    }

    public static func formatEventsForExport(
        _ events: [PureReadLogEvent],
        header: String? = nil
    ) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        var lines: [String] = []
        if let header, !header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(header)
            lines.append(String(repeating: "=", count: 60))
        }
        for ev in events {
            lines.append("[\(df.string(from: ev.date))] [\(ev.level.displayBadge)] [\(ev.category)] \(ev.message)")
        }
        return lines.joined(separator: "\n")
    }
}
