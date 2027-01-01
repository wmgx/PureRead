import PureReadFoundation
import PureReadStorage
import XCTest
@testable import PureReadAI

/// 精听评测：按 App 的请求方式逐章标注，记录耗时、用量和解析结果。未设置环境变量时跳过。
///
///     PUREREAD_EVAL_BOOK=书.json（[["章名","正文"], …]）PUREREAD_EVAL_SPEECH=结果.json \
///     PUREREAD_EVAL_BASE_URL=… PUREREAD_EVAL_MODEL=… PUREREAD_EVAL_KEY=… \
///     swift test --filter PureReadSpeechEvalTests
///
/// 可选：PUREREAD_EVAL_MODE=full|concise|fast，
/// PUREREAD_EVAL_LIMIT=章数，PUREREAD_EVAL_PARALLEL=并发数（默认 4）。
final class PureReadSpeechEvalTests: XCTestCase {
    private struct Row: Encodable, Sendable {
        var chapter: Int
        var seconds = 0.0
        var error: String?
        var promptTokens = 0
        var completionTokens = 0
        var summary = ""
        var paragraphs: [String] = []
        var cuts: [Int: Int] = [:]
        var briefs: [Int: String] = [:]
        var spans: [Int: Int] = [:]
        var raw = ""
    }

    func testSpeechBaseline() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let output = env["PUREREAD_EVAL_SPEECH"], let bookPath = env["PUREREAD_EVAL_BOOK"],
              let baseURL = env["PUREREAD_EVAL_BASE_URL"], let model = env["PUREREAD_EVAL_MODEL"],
              let key = env["PUREREAD_EVAL_KEY"] else { throw XCTSkip("未配置精听评测") }
        let mode = env["PUREREAD_EVAL_MODE"].flatMap(PureReadSpeechMode.init) ?? .concise
        let effort = PureReadCompanionEngine.speechEffort(forModel: model)
        let book = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: URL(fileURLWithPath: bookPath)))
        let count = min(book.count, env["PUREREAD_EVAL_LIMIT"].flatMap(Int.init) ?? book.count)
        let parallel = env["PUREREAD_EVAL_PARALLEL"].flatMap(Int.init) ?? 4

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stack = try PureReadStorageStack(url: directory.appendingPathComponent("eval.sqlite"))
        let suite = "pureread.eval.\(UUID().uuidString)"
        let service = PureReadAIService(
            kvStore: stack.kv, keychainStore: PureReadKeychainStore(service: suite, useMemoryOnly: true),
            userDefaultsSuiteName: suite
        )
        try await service.saveAPIKey(key)
        try await service.saveConfig(PureReadAIProviderConfig(baseURL: baseURL, model: model))

        let rows = await withTaskGroup(of: Row.self) { group in
            var rows: [Row] = []
            for index in 0..<count {
                if index >= parallel, let row = await group.next() { rows.append(row) }
                group.addTask {
                    await Self.annotate(index, title: book[index][0], text: book[index][1], service: service,
                                        mode: mode, effort: effort)
                }
            }
            for await row in group { rows.append(row) }
            return rows.sorted { $0.chapter < $1.chapter }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(rows).write(to: URL(fileURLWithPath: output))
    }

    private static func annotate(
        _ index: Int, title: String, text: String, service: PureReadAIService,
        mode: PureReadSpeechMode, effort: String
    ) async -> Row {
        var row = Row(chapter: index + 1)
        let prompt = PureReadChapterPreprocessor.speechPrompt(
            chapterTitle: title, chapterText: text, pronunciations: [], mode: mode
        )
        let started = Date()
        do {
            // 参数与 PureReadCompanionEngine.executePrepareSpeech 一致；taskKind 带章号以便取回用量。
            row.raw = try await service.streamRawMessages(
                system: prompt.system, user: prompt.user, taskKind: "听书优化#\(index)",
                feature: .dialogue, isBackground: true, temperature: 0,
                reasoningEffortOverride: effort, useNotesModel: true
            )
        } catch {
            row.error = error.localizedDescription
        }
        row.seconds = Date().timeIntervalSince(started)
        if let usage = await service.loadUsageRecords().first(where: { $0.taskKind == "听书优化#\(index)" }) {
            row.promptTokens = usage.promptTokens
            row.completionTokens = usage.completionTokens
        }
        let insight = PureReadChapterPreprocessor.parse(
            response: row.raw, chapterIndex: index, chapterTitle: title, sourceText: text,
            speechOnly: true, mode: mode
        )
        row.summary = PureReadChapterPreprocessor.speechParseSummary(
            response: row.raw, sourceText: text, parsed: insight, mode: mode
        )
        row.paragraphs = PureReadSpeechPlanner.paragraphs(in: text)
        row.cuts = (insight?.speechCuts ?? [:]).mapValues(\.rawValue)
        row.briefs = insight?.speechBriefs ?? [:]
        row.spans = insight?.speechBriefSpans ?? [:]
        return row
    }
}
