import PureReadFoundation
import PureReadLocalBook
import PureReadStorage
import XCTest
@testable import PureReadAI

/// 问书评测：用真实的书和模型提问，检查回答引用的章节是否命中。未设置环境变量时跳过，不进入日常测试。
///
///     PUREREAD_EVAL_BOOK=书.txt PUREREAD_EVAL_QUESTIONS=题目.json \
///     PUREREAD_EVAL_BASE_URL=… PUREREAD_EVAL_MODEL=… PUREREAD_EVAL_KEY=… \
///     swift test --filter PureReadAskEvalTests
///
/// 书可以是 App 支持的任意格式，或 JSON：[["章名","正文"], …]。
///
/// 设置 PUREREAD_EVAL_REPORT=文件 可把逐题结果写入文件。
///
/// 题目格式（章号从 1 起，chapters 命中任意一章即算对）：
///     [{"question":"他为什么和师父闹翻？","readThrough":420,"chapters":[37,38]}]
///
/// 设置 PUREREAD_EVAL_NOTES=目录 后会为已读章节生成笔记，每章一次请求；笔记存入该目录，之后复用。
/// PUREREAD_EVAL_NOTES_THROUGH=章数 可只生成笔记而不提问（题目写空数组）。
final class PureReadAskEvalTests: XCTestCase {
    private struct Question: Decodable, Sendable {
        let question: String
        let readThrough: Int
        let chapters: [Int]
    }

    func testAskCitesExpectedChapters() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let bookPath = env["PUREREAD_EVAL_BOOK"], let questionPath = env["PUREREAD_EVAL_QUESTIONS"],
              let baseURL = env["PUREREAD_EVAL_BASE_URL"], let model = env["PUREREAD_EVAL_MODEL"],
              let key = env["PUREREAD_EVAL_KEY"] else { throw XCTSkip("未配置问书评测") }

        let bookURL = URL(fileURLWithPath: bookPath)
        let titles: [String], bodies: [String]
        if bookURL.pathExtension == "json" {
            let pairs = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: bookURL))
            (titles, bodies) = (pairs.map { $0[0] }, pairs.map { $0[1] })
        } else {
            let parsed = try PureReadMultiFormatParser.parse(fileURL: bookURL)
            (titles, bodies) = (parsed.chapters.map(\.title), parsed.chapterBodies)
        }
        let questions = try JSONDecoder().decode([Question].self, from: Data(contentsOf: URL(fileURLWithPath: questionPath)))
        for item in questions {
            guard bodies.indices.contains(item.readThrough - 1) else {
                return XCTFail("readThrough 超出范围（全书 \(bodies.count) 章）：\(item.question)")
            }
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stack = try PureReadStorageStack(url: directory.appendingPathComponent("eval.sqlite"))
        let urls = bodies.indices.map { "chapter-\($0)" }
        for index in bodies.indices {
            try await stack.fts.indexChapterContent(bookUrl: "eval", chapterUrl: urls[index], chapterIndex: index,
                                                    title: titles[index], content: bodies[index])
        }
        var source = PureReadChapterSource(bookTitle: bookURL.deletingPathExtension().lastPathComponent, chapterTitles: titles) {
            bodies.indices.contains($0) ? bodies[$0] : nil
        }
        source.indexedChapters = { query, through, ranked in
            let found = (try? await stack.fts.searchChapterURLs(
                bookUrl: "eval", query: query, limit: ranked ? 80 : through + 1,
                maxChapterIndex: through, orderByRelevance: ranked
            )) ?? []
            return found.compactMap { urls.firstIndex(of: $0) }
        }

        let suite = "pureread.eval.\(UUID().uuidString)"
        let service = PureReadAIService(
            kvStore: stack.kv, keychainStore: PureReadKeychainStore(service: suite, useMemoryOnly: true),
            userDefaultsSuiteName: suite
        )
        try await service.saveAPIKey(key)
        try await service.saveConfig(PureReadAIProviderConfig(baseURL: baseURL, model: model))
        let notes = env["PUREREAD_EVAL_NOTES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let engine = PureReadCompanionEngine(
            service: service, store: PureReadInsightStore(rootURL: notes ?? directory.appendingPathComponent("notes"))
        )
        let last = questions.map(\.readThrough).max() ?? 0
        if notes != nil {
            let through = min(bodies.count, env["PUREREAD_EVAL_NOTES_THROUGH"].flatMap(Int.init) ?? last)
            let book = source
            await withTaskGroup(of: Void.self) { group in
                for index in 0..<through {
                    if index >= 10 { await group.next() }
                    group.addTask { _ = await engine.preprocess(bookKey: "eval", source: book, chapters: [index]) }
                }
            }
        }

        // 同时问 4 题，缩短等待又不易触发限流。
        let book = source
        let results = await withTaskGroup(of: (Int, Bool, String).self) { group in
            var collected: [(Int, Bool, String)] = []
            for (position, item) in questions.enumerated() {
                if position >= 4, let done = await group.next() { collected.append(done) }
                group.addTask {
                    let text = bodies[item.readThrough - 1]
                    let (hit, report) = await withTaskGroup(of: (Bool, String).self) { race in
                        race.addTask { await Self.ask(item, engine: engine, source: book, text: text) }
                        race.addTask {
                            try? await Task.sleep(nanoseconds: 90_000_000_000)
                            return (false, "[评测] 超时 \(item.question)")
                        }
                        defer { race.cancelAll() }
                        return await race.next() ?? (false, "")
                    }
                    return (position, hit, report)
                }
            }
            for await done in group { collected.append(done) }
            return collected.sorted { $0.0 < $1.0 }
        }
        let report = results.map(\.2).joined(separator: "\n")
            + "\n[评测] 命中 \(results.filter(\.1).count)/\(questions.count)\n"
        if let path = env["PUREREAD_EVAL_REPORT"] {
            try report.write(toFile: path, atomically: true, encoding: .utf8)
        } else {
            print(report)
        }
    }

    private static func ask(
        _ item: Question, engine: PureReadCompanionEngine, source: PureReadChapterSource, text: String
    ) async -> (Bool, String) {
        let started = Date()
        var raw = ""
        do {
            let stream = try await engine.streamAsk(
                bookKey: "eval", question: item.question, selection: nil, source: source,
                anchor: .init(chapterIndex: item.readThrough - 1, charOffset: text.count),
                currentChapterText: text, history: [], allowSpeculation: false, usesTools: true,
                onAttachments: { _ in } // 与 App 一致，否则查书会提前结束。
            )
            for try await chunk in stream { raw += chunk }
        } catch {
            return (false, "[评测] 请求失败 \(item.question)：\(error.localizedDescription)")
        }
        let answer = PureReadCitedAnswer.parse(raw)
        let cited = Set(answer.citations.compactMap(\.chapterIndex).map { $0 + 1 })
        let hit = !cited.isDisjoint(with: item.chapters)
        let seconds = Int(Date().timeIntervalSince(started))
        return (hit, "[评测] \(hit ? "命中" : "未中") \(seconds)s 引用\(cited.sorted()) 期望\(item.chapters) \(item.question)\n\(answer.body)\n")
    }
}
