import Foundation

/// PureRead 独立日志级别。
public enum PureReadLogLevel: String, Codable, CaseIterable, Sendable {
    case info
    case warning
    case error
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
}

public extension PureReadDiagnosticSink {
    func record(
        _ level: PureReadLogLevel = .info,
        category: String,
        message: String
    ) {
        record(level, category: category, message: message, preserveFullMessage: false, alwaysRecord: false)
    }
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
        let trimmed = preserveFullMessage ? message : String(message.prefix(2048))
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

/// 全局诊断路由入口，允许 PureRead 自研模块零耦合上报事件。
public final class PureReadDiagnostics: @unchecked Sendable {
    public static let shared = PureReadDiagnostics()

    private let sinkBox: LockedBox<any PureReadDiagnosticSink>

    public init(sink: any PureReadDiagnosticSink = PureReadInMemoryDiagnosticSink()) {
        self.sinkBox = LockedBox(sink)
    }

    public var sink: any PureReadDiagnosticSink {
        get { sinkBox.value }
        set { sinkBox.value = newValue }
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
        let enabled = UserDefaults.standard.object(forKey: "pureread.diagnosticsEnabled") as? Bool ?? true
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
        guard !raw.isEmpty else { return raw }
        var output = raw
        let rules: [(pattern: String, replacement: String)] = [
            (#"(?i)(Bearer|Basic)\s+[A-Za-z0-9\-._~+/=]{6,}"#, "$1 [REDACTED]"),
            (#"(?i)((?:api[_-]?key|password|passwd|pwd|secret|access[_-]?token|refresh[_-]?token|authorization|cookie)\s*[:=]\s*["']?)[^\s"',;}{&]{4,}"#, "$1[REDACTED]")
        ]
        for rule in rules {
            if let regex = try? NSRegularExpression(pattern: rule.pattern) {
                let range = NSRange(output.startIndex..., in: output)
                output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: rule.replacement)
            }
        }
        return output
    }

    public func recentEvents() -> [PureReadLogEvent] {
        sinkBox.value.recentEvents()
    }
}
