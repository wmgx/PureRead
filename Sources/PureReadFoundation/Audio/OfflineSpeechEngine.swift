import Foundation

/// 端侧离线语音模型包描述（支持按需下载、SHA-256 校验与磁盘占用统计）。
public struct OfflineVoicePackDescriptor: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let languageCode: String
    public let voiceIDs: [String]
    public let sizeBytes: Int64
    public let sha256: String
    public let downloadURL: String

    public init(
        id: String,
        displayName: String,
        languageCode: String,
        voiceIDs: [String],
        sizeBytes: Int64,
        sha256: String,
        downloadURL: String
    ) {
        self.id = id
        self.displayName = displayName
        self.languageCode = languageCode
        self.voiceIDs = voiceIDs
        self.sizeBytes = max(0, sizeBytes)
        self.sha256 = sha256
        self.downloadURL = downloadURL
    }
}

/// 离线语音引擎或字幕时间轴解析出的单条词级/句级对齐标记。
public struct OfflineSpeechTimingMark: Codable, Hashable, Sendable {
    public let text: String
    public let startSeconds: Double
    public let durationSeconds: Double

    public var endSeconds: Double {
        startSeconds + max(durationSeconds, 0)
    }

    public init(text: String, startSeconds: Double, durationSeconds: Double) {
        self.text = text
        self.startSeconds = max(0, startSeconds)
        self.durationSeconds = max(0, durationSeconds)
    }
}

/// 端侧离线语音引擎的统一合成输出。
public struct OfflineSpeechSynthesisOutput: Sendable {
    public let audioData: Data
    public let sampleRate: Double
    public let timingMarks: [OfflineSpeechTimingMark]

    public init(audioData: Data, sampleRate: Double = 24_000, timingMarks: [OfflineSpeechTimingMark] = []) {
        self.audioData = audioData
        self.sampleRate = sampleRate
        self.timingMarks = timingMarks
    }
}

/// 可插拔的端侧离线 TTS 引擎协议（零外部二进制依赖，后续可无缝接入 CoreML / ONNX 等本地神经语音实现）。
public protocol OfflineTTSEngine: Sendable {
    var engineID: String { get }
    var displayName: String { get }
    var installedPacks: [OfflineVoicePackDescriptor] { get }

    func availableVoices() async -> [String]
    func synthesize(text: String, voiceID: String, rate: Float) async throws -> OfflineSpeechSynthesisOutput
}

/// 线程安全的离线 TTS 引擎注册表。
public final class OfflineTTSEngineRegistry: @unchecked Sendable {
    public static let shared = OfflineTTSEngineRegistry()

    private let engines = LockedBox<[String: any OfflineTTSEngine]>([:])

    public init() {}

    public func register(_ engine: any OfflineTTSEngine) {
        engines.withLock { $0[engine.engineID] = engine }
    }

    public func unregister(engineID: String) {
        _ = engines.withLock { $0.removeValue(forKey: engineID) }
    }

    public func engine(forID engineID: String) -> (any OfflineTTSEngine)? {
        engines.withLock { $0[engineID] }
    }

    public var allEngines: [any OfflineTTSEngine] {
        engines.withLock { Array($0.values).sorted { $0.displayName < $1.displayName } }
    }
}

/// WebVTT / SRT 字幕时间轴解析器，用于解析支持词级/句级字幕输出的 TTS 服务响应。
public enum OfflineSpeechSubtitleParser {
    public static func parse(from rawText: String) -> [OfflineSpeechTimingMark] {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var marks: [OfflineSpeechTimingMark] = []
        var index = 0

        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if let (start, end) = parseTimestampArrowLine(line) {
                var cueLines: [String] = []
                index += 1
                while index < lines.count {
                    let cue = lines[index].trimmingCharacters(in: .whitespaces)
                    if cue.isEmpty { break }
                    if parseTimestampArrowLine(cue) != nil { break }
                    cueLines.append(stripHTMLTags(cue))
                    index += 1
                }
                let combined = cueLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !combined.isEmpty {
                    marks.append(OfflineSpeechTimingMark(
                        text: combined,
                        startSeconds: start,
                        durationSeconds: max(end - start, 0.05)
                    ))
                }
            } else {
                index += 1
            }
        }
        return marks.sorted { $0.startSeconds < $1.startSeconds }
    }

    private static func parseTimestampArrowLine(_ line: String) -> (Double, Double)? {
        guard let arrowRange = line.range(of: "-->") else { return nil }
        let lhsToken = line[..<arrowRange.lowerBound].trimmingCharacters(in: .whitespaces)
        let rhsPart = line[arrowRange.upperBound...].trimmingCharacters(in: .whitespaces)
        let rhsToken = rhsPart.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard let start = parseTimecode(lhsToken), let end = parseTimecode(rhsToken) else {
            return nil
        }
        return (start, max(end, start))
    }

    private static func parseTimecode(_ token: String) -> Double? {
        let cleaned = token.replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3_600 + m * 60 + s
        } else {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60 + s
        }
    }

    private static func stripHTMLTags(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }
}
