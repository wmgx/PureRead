import Foundation

/// PureRead 独立日志级别，不依赖任何上游或第三方库。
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

/// 日志输出槽协议：由宿主层（旧仓适配器或新仓原生诊断器）注入具体落盘实现。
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
        sinkBox.value.record(
            level,
            category: category,
            message: message,
            preserveFullMessage: preserveFullMessage,
            alwaysRecord: alwaysRecord
        )
    }

    public func recentEvents() -> [PureReadLogEvent] {
        sinkBox.value.recentEvents()
    }
}
