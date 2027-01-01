import CryptoKit
import Foundation

public enum PureReadUsageEvent: String, Codable, Sendable {
    case notesRequest
    case panel, quickRecent, quickBackground, quickQuestion, recapBrief, recapStandard, recapDetailed
    case question, followUp, history, citation, askFromCard, askFromSelection, askFromPanel
    case reunionCard, characterCard, characterDuration, askWho, answer, rating, reask
    case listeningStart, listeningStop, optimization, noiseSkipped, sleepShown, sleepBack, sleepIgnored
}

public struct PureReadUsageEntry: Codable, Sendable {
    public let event: PureReadUsageEvent
    public let timestamp: Date
    public let bookHash: String?
    public let chapter: Int?
    public let milliseconds: Int?
    public let result: Bool?
    public let count: Int?
    public let answerID: UUID?
    public var feature: PureReadUsageFeature? = nil
    public var model: String? = nil
}

public protocol PureReadUsageSink: Sendable {
    func append(_ entry: PureReadUsageEntry) throws
}

public final class PureReadLocalUsage: PureReadUsageSink, @unchecked Sendable {
    public static let shared = PureReadLocalUsage(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PureRead/LocalUsage", isDirectory: true))

    private let directory: URL
    private let lock = NSLock()
    private let files = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directory: URL) {
        self.directory = directory
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    public static func track(_ event: PureReadUsageEvent, book: String? = nil, chapter: Int? = nil,
                             milliseconds: Int? = nil, result: Bool? = nil, count: Int? = nil,
                             answerID: UUID? = nil, feature: PureReadUsageFeature? = nil, model: String? = nil) {
        let sink: any PureReadUsageSink = shared
        let hash = book.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        try? sink.append(.init(event: event, timestamp: Date(), bookHash: hash, chapter: chapter,
                               milliseconds: milliseconds, result: result, count: count, answerID: answerID, feature: feature, model: model))
    }

    public static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func append(_ entry: PureReadUsageEntry) throws {
        try lock.withLock {
            _ = try retainedFiles()
            if !files.fileExists(atPath: directory.path) {
                try files.createDirectory(at: directory, withIntermediateDirectories: true)
                var excluded = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try excluded.setResourceValues(values)
            }
            let file = directory.appendingPathComponent(Self.day(entry.timestamp) + ".jsonl")
            var line = try encoder.encode(entry)
            line.append(10)
            if !files.fileExists(atPath: file.path) {
                try line.write(to: file, options: .atomic)
            } else {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            }
        }
    }

    public func entries() throws -> [PureReadUsageEntry] {
        try lock.withLock {
            try retainedFiles().sorted { $0.lastPathComponent < $1.lastPathComponent }.flatMap { file in
                try Data(contentsOf: file).split(separator: 10).compactMap {
                    try? decoder.decode(PureReadUsageEntry.self, from: Data($0))
                }
            }
        }
    }

    public func clear() throws {
        try lock.withLock {
            if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
        }
    }

    public func prune() throws {
        try lock.withLock { _ = try retainedFiles() }
    }

    private func retainedFiles() throws -> [URL] {
        guard files.fileExists(atPath: directory.path) else { return [] }
        let cutoff = Self.day(Calendar.current.date(byAdding: .day, value: -89, to: Date()) ?? Date())
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { file in
            guard file.pathExtension == "jsonl" else { return false }
            if file.lastPathComponent < cutoff + ".jsonl" {
                try files.removeItem(at: file)
                return false
            }
            return true
        }
    }
}

public enum PureReadUsageFeature: String, CaseIterable, Codable, Sendable {
    case ask = "问书"
    case recap = "续读回顾"
    case character = "人物卡"
    case identify = "这是谁？"
    case selection = "选段解释"
    case listening = "听书"
    case optimization = "AI 朗读优化"
    case recovery = "睡着补救"
    case preprocess = "章节预处理"

    public struct Summary: Codable, Sendable {
        public let feature: PureReadUsageFeature
        public let count: Int
        public let averageMs: Double?
        public let p50Ms: Int?
        public let p90Ms: Int?
        public let p99Ms: Int?
        public let positiveRate: Double?
        public let reaskRate: Double?
        public let succeeded: Int?
        public let failed: Int?
        public let skipped: Int?
    }

    public static func summarize(_ events: [PureReadUsageEntry], ledger: [PureReadAIUsageRecord],
                                 now: Date = Date()) -> [Summary] {
        let rows = allCases.map { feature in
            var votes: [UUID: Bool] = [:]
            var reasked: Set<UUID> = []
            var eligible: Set<UUID> = []
            for event in events where (event.feature ?? .ask) == feature {
                guard let id = event.answerID else { continue }
                if event.event == .rating { votes[id] = event.result }
                if event.event == .reask { reasked.insert(id) }
                if event.event == .answer, now.timeIntervalSince(event.timestamp) >= 30 {
                    eligible.insert(id)
                }
            }
            let requests = ledger.filter { record in
                switch feature {
                case .ask: record.taskKind == "问书"
                case .recap: record.taskKind.hasPrefix("续读回顾·")
                case .selection: record.taskKind == "选段解释"
                case .identify: record.taskKind == "称谓消歧"
                case .preprocess: record.taskKind == "章节笔记" || record.taskKind == "章节预处理"
                default: false
                }
            }
            let uses: [PureReadUsageEvent] = switch feature {
            case .ask: [.quickRecent, .quickBackground, .quickQuestion, .question, .followUp]
            case .recap: [.recapBrief, .recapStandard, .recapDetailed]
            case .character: [.characterCard, .reunionCard]
            case .identify: [.askWho]
            case .selection: [.askFromSelection]
            case .listening: [.listeningStart]
            case .optimization: [.optimization]
            case .recovery: [.sleepShown]
            case .preprocess: []
            }
            let usageEvents = events.filter { uses.contains($0.event) && (feature != .optimization || $0.result == true) }
            let count = feature == .preprocess ? requests.count : usageEvents.count
            let durationEvents = feature == .character ? events.filter { $0.event == .characterDuration } : usageEvents
            let times = count == 0 ? [] : durationEvents.compactMap(\.milliseconds).sorted()
            func percentile(_ fraction: Double) -> Int? {
                guard !times.isEmpty else { return nil }
                return times[max(0, Int(ceil(Double(times.count) * fraction)) - 1)]
            }
            return Summary(
                feature: feature, count: count,
                averageMs: times.isEmpty ? nil : Double(times.reduce(0, +)) / Double(times.count),
                p50Ms: percentile(0.5), p90Ms: percentile(0.9), p99Ms: percentile(0.99),
                positiveRate: !votes.isEmpty
                    ? Double(votes.values.filter { $0 }.count) / Double(votes.count) : nil,
                reaskRate: !eligible.isEmpty
                    ? Double(eligible.filter { reasked.contains($0) }.count) / Double(eligible.count) : nil,
                succeeded: requests.isEmpty ? nil : requests.filter(\.succeeded).count,
                failed: requests.isEmpty ? nil : requests.filter { !$0.succeeded }.count,
                skipped: feature == .listening ? events.filter { $0.event == .noiseSkipped }.compactMap(\.count).reduce(0, +) : nil
            )
        }
        return rows.sorted { $0.count > $1.count }
    }

    public static func daily(_ events: [PureReadUsageEntry], ledger: [PureReadAIUsageRecord])
        -> [String: [Summary]] {
        let eventDays = Dictionary(grouping: events) { PureReadLocalUsage.day($0.timestamp) }
        let requestDays = Dictionary(grouping: ledger) { PureReadLocalUsage.day($0.timestamp) }
        return Dictionary(uniqueKeysWithValues: Set(eventDays.keys).union(requestDays.keys).map { day in
            (day, summarize(eventDays[day] ?? [], ledger: requestDays[day] ?? []))
        })
    }
}
