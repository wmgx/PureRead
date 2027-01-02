import Foundation

public enum PureReadAnswerAttachment: Codable, Hashable, Sendable {
    case relationGraph(RelationGraph)
    case timeline(Timeline)
    case settingsTable(SettingsTable)

    public struct RelationGraph: Codable, Hashable, Sendable {
        public let center: String
        public var nodes: [Node]
        public var edges: [Edge]
        public let asOfChapter: Int

        public struct Node: Codable, Hashable, Sendable {
            public let name: String
            public let chapterIndex: Int?
        }

        public struct Edge: Codable, Hashable, Sendable {
            public enum Kind: String, Codable, Sendable { case ally, family, hostile, other }
            public let from: String
            public let to: String
            public let label: String
            public let kind: Kind
            public let chapterIndex: Int?
        }
    }

    public struct Timeline: Codable, Hashable, Sendable {
        public let title: String?
        public var events: [Event]
        public let asOfChapter: Int

        public struct Event: Codable, Hashable, Sendable {
            public let chapterIndex: Int
            public let text: String
        }
    }

    public struct SettingsTable: Codable, Hashable, Sendable {
        public enum Category: String, CaseIterable, Codable, Hashable, Sendable {
            case realm = "境界"
            case faction = "势力"
            case office = "官职"
            case geography = "地理"
            case other = "其他"

            public init(loose raw: String) {
                switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
                case "境界", "修炼", "修炼境界", "等级", "功法", "实力", "realm": self = .realm
                case "势力", "组织", "门派", "宗门", "帮派", "家族", "阵营", "faction": self = .faction
                case "官职", "制度", "职官", "爵位", "品阶", "军衔", "office": self = .office
                case "地理", "地点", "地域", "疆域", "城池", "世界观", "geography": self = .geography
                default: self = .other
                }
            }
        }

        public struct Entry: Codable, Hashable, Sendable {
            public let category: Category
            public let name: String
            public let description: String
            public let chapterIndex: Int

            public init(category: Category, name: String, description: String, chapterIndex: Int) {
                self.category = category
                self.name = name
                self.description = description
                self.chapterIndex = chapterIndex
            }
        }

        public let title: String?
        public var entries: [Entry]
        public let asOfChapter: Int

        public init(title: String? = nil, entries: [Entry], asOfChapter: Int) {
            self.title = title
            self.entries = entries
            self.asOfChapter = asOfChapter
        }
    }
}

/// 只向模型暴露当前阅读锚点以内的正文和完整章笔记。所有偏移都按 Swift Character 计数。
public struct PureReadCompanionTools: Sendable {
    public typealias Attachments = @MainActor @Sendable ([PureReadAnswerAttachment]) -> Void
    public typealias Progress = @MainActor @Sendable (String?) -> Void

    let source: PureReadChapterSource
    let anchor: PureReadReadingAnchor
    let currentChapterText: String?
    private let readNotes: [PureReadChapterInsight]

    init(source: PureReadChapterSource, anchor: PureReadReadingAnchor,
         currentChapterText: String?, insights: [PureReadChapterInsight]) {
        self.source = source
        self.anchor = anchor
        self.currentChapterText = currentChapterText
        readNotes = insights.filter {
            source.isRead($0.chapterIndex, at: anchor) && $0.chapterIndex < anchor.chapterIndex
        }.sorted { $0.chapterIndex < $1.chapterIndex }
    }

    static func schema(web: Bool) -> Data {
        let search = web ? """
          {"type":"function","function":{"name":"search_web","description":"查证书外现实知识，限一次。只传通用关键词，禁止搜索剧情、书名、选段。","parameters":{"type":"object","properties":{"query":{"type":"string","maxLength":48}},"required":["query"]}}},
        """ : ""
        return Data("""
        [\(search)
          {"type":"function","function":{"name":"search_text","description":"在本地已读正文内逐字搜索，返回章名、零基章节索引、匹配位置和句子。queries 每项是一个可能连续出现在原文中的短语（2～8 字为宜），一次给出 2～4 种不同说法，不要把多个词拼成一项。","parameters":{"type":"object","properties":{"queries":{"type":"array","minItems":1,"maxItems":4,"items":{"type":"string"}},"max":{"type":"integer","minimum":1,"maximum":8,"default":5}},"required":["queries"]}}},
          {"type":"function","function":{"name":"search_notes","description":"在全部已读章节的笔记中按关键词定位相关章节，适合查较早的剧情或不知道原文措辞的事。keywords 放人名、事件及近义词，如师父、决裂、逐出师门。结果按相关度排序，只作查书线索，须再查原文。","parameters":{"type":"object","properties":{"keywords":{"type":"array","minItems":1,"maxItems":8,"items":{"type":"string"}}},"required":["keywords"]}}},
          {"type":"function","function":{"name":"read_passage","description":"按 query 定位指定章节的原文，或用 offset 读取附近原文。章节索引从 0 起，offset 按字数计算。","parameters":{"type":"object","properties":{"chapter_index":{"type":"integer"},"query":{"type":"string"},"offset":{"type":"integer"},"radius":{"type":"integer","minimum":1,"maximum":600,"default":300}},"required":["chapter_index"]}}},
          {"type":"function","function":{"name":"chapter_notes","description":"查已读章节摘要、事件与设定，最多返回最近 12 章。from、to 是包含两端的零基章节索引。笔记只作查书线索。","parameters":{"type":"object","properties":{"from":{"type":"integer"},"to":{"type":"integer"}},"required":["from","to"]}}},
          {"type":"function","function":{"name":"character_trail","description":"查人物出场、动作记录，缺记录时查原文。记录只作查书线索。","parameters":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}}},
          {"type":"function","function":{"name":"render_relation_graph","description":"画已读人物关系图，asOfChapter 为零基章节索引。中心人物也放入 nodes，最多 8 人。","parameters":{"type":"object","properties":{"center":{"type":"string"},"nodes":{"type":"array","maxItems":8,"items":{"type":"object","properties":{"name":{"type":"string"},"chapterIndex":{"type":"integer"}},"required":["name"]}},"edges":{"type":"array","items":{"type":"object","properties":{"from":{"type":"string"},"to":{"type":"string"},"label":{"type":"string"},"kind":{"type":"string","enum":["ally","family","hostile","other"]},"chapterIndex":{"type":"integer"}},"required":["from","to","label","kind"]}},"asOfChapter":{"type":"integer"}},"required":["center","nodes","edges","asOfChapter"]}}},
          {"type":"function","function":{"name":"render_timeline","description":"画已读事件时间线，chapterIndex 为零基章节索引，最多 8 件事。","parameters":{"type":"object","properties":{"title":{"type":"string"},"events":{"type":"array","maxItems":8,"items":{"type":"object","properties":{"chapterIndex":{"type":"integer"},"text":{"type":"string"}},"required":["chapterIndex","text"]}}},"required":["events"]}}},
          {"type":"function","function":{"name":"render_settings_table","description":"按 境界/势力/官职/地理/其他 分组整理已读设定表，chapterIndex 为零基出处章节索引，只包含已读内容，最多 30 条。","parameters":{"type":"object","properties":{"title":{"type":"string"},"entries":{"type":"array","maxItems":30,"items":{"type":"object","properties":{"category":{"type":"string","enum":["境界","势力","官职","地理","其他"]},"name":{"type":"string"},"description":{"type":"string"},"chapterIndex":{"type":"integer"}},"required":["category","name","description","chapterIndex"]}}},"required":["entries"]}}}
        ]
        """.utf8)
    }

    func webQuery(for call: PureReadAPIToolCall) -> String? {
        guard call.name == "search_web",
              let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.argumentsJSON.utf8)),
              let query = args.query?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...48).contains(query.count), !query.contains("\n"),
              source.bookTitle.isEmpty || !query.contains(source.bookTitle) else { return nil }
        return query
    }

    func attachment(for call: PureReadAPIToolCall) -> PureReadAnswerAttachment? {
        let data = Data(call.argumentsJSON.utf8)
        let decoder = JSONDecoder()
        switch call.name {
        case "render_relation_graph":
            guard var graph = try? decoder.decode(PureReadAnswerAttachment.RelationGraph.self, from: data),
                  isReadable(graph.asOfChapter), !graph.center.isEmpty else { return nil }
            let allowed = graph.nodes.filter {
                !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && ($0.chapterIndex.map { isReadable($0) && $0 <= graph.asOfChapter } ?? true)
            }
            guard let center = allowed.first(where: { $0.name == graph.center }) else { return nil }
            var names: Set<String> = [center.name]
            graph.nodes = [center] + allowed.filter { names.insert($0.name).inserted }.prefix(7)
            let displayed = Set(graph.nodes.map(\.name))
            let asOf = graph.asOfChapter
            graph.edges = Array(graph.edges.lazy.filter {
                displayed.contains($0.from) && displayed.contains($0.to) && $0.from != $0.to
                    && ($0.chapterIndex.map { isReadable($0) && $0 <= asOf } ?? true)
            }.prefix(16))
            return graph.edges.isEmpty ? nil : .relationGraph(graph)
        case "render_timeline":
            guard let args = try? decoder.decode(TimelineArguments.self, from: data) else { return nil }
            let events = args.events.filter {
                isReadable($0.chapterIndex) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let ordered = events.enumerated().sorted {
                ($0.element.chapterIndex, $0.offset) < ($1.element.chapterIndex, $1.offset)
            }.prefix(8).map(\.element)
            return ordered.isEmpty ? nil : .timeline(.init(title: args.title, events: ordered, asOfChapter: anchor.chapterIndex))
        case "render_settings_table":
            guard let args = try? decoder.decode(SettingsTableArguments.self, from: data) else { return nil }
            var seen: Set<String> = []
            var entries: [PureReadAnswerAttachment.SettingsTable.Entry] = []
            for raw in args.entries {
                guard isReadable(raw.chapterIndex) else { continue }
                let name = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let desc = raw.description.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !desc.isEmpty else { continue }
                let category = PureReadAnswerAttachment.SettingsTable.Category(loose: raw.category)
                guard seen.insert("\(category.rawValue)\n\(name)").inserted else { continue }
                entries.append(.init(category: category, name: name, description: desc, chapterIndex: raw.chapterIndex))
                if entries.count >= 30 { break }
            }
            return entries.isEmpty ? nil : .settingsTable(.init(title: args.title, entries: entries, asOfChapter: anchor.chapterIndex))
        default:
            return nil
        }
    }

    private struct TimelineArguments: Decodable {
        let title: String?
        let events: [PureReadAnswerAttachment.Timeline.Event]
    }

    private struct SettingsTableArguments: Decodable {
        struct RawEntry: Decodable {
            let category: String
            let name: String
            let description: String
            let chapterIndex: Int
        }
        let title: String?
        let entries: [RawEntry]
    }

    func answer(_ call: PureReadAPIToolCall) async -> String {
        if call.name == "render_relation_graph" || call.name == "render_timeline" || call.name == "render_settings_table" {
            guard let attachment = attachment(for: call) else { return "[]" }
            // 将校验后的数据交还模型，解读以实际绘出的内容为准。
            let data: Data?
            switch attachment {
            case .relationGraph(let graph): data = try? JSONEncoder().encode(graph)
            case .timeline(let timeline): data = try? JSONEncoder().encode(timeline)
            case .settingsTable(let table): data = try? JSONEncoder().encode(table)
            }
            return data.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        }
        guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.argumentsJSON.utf8)) else { return "[]" }
        let result: Any
        switch call.name {
        case "search_text":
            let queries = Self.cleaned(args.queries ?? [args.query ?? ""], limit: 4, maxLength: 80)
            guard !queries.isEmpty, (args.max ?? 5) > 0 else { return "[]" }
            result = await search(queries, limit: min(args.max ?? 5, 8))
        case "search_notes":
            result = searchNotes(Self.cleaned(args.keywords ?? [], limit: 8, maxLength: 20))
        case "read_passage":
            guard let index = args.chapter_index, isReadable(index), (args.radius ?? 300) > 0 else { return "[]" }
            let text = await readText(index)
            let offset: Int
            if let query = args.query, !query.isEmpty {
                guard let match = text.range(of: query, options: .literal) else { return "[]" }
                offset = text.distance(from: text.startIndex, to: match.lowerBound)
            } else {
                guard let position = args.offset, position >= 0 else { return "[]" }
                offset = position
            }
            result = passage(text, index: index, offset: offset, radius: min(args.radius ?? 300, 600))
        case "chapter_notes":
            guard let from = args.from, let to = args.to, from >= 0, from <= to,
                  to <= anchor.chapterIndex else { return "[]" }
            result = readNotes.filter { (from...to).contains($0.chapterIndex) }.suffix(12).map { note in
                ["chapter_index": note.chapterIndex, "chapter_title": note.chapterTitle,
                 "summary": note.summary, "events": note.events,
                 "terms": note.terms.prefix(8).map { "\($0.term)：\($0.explanation)" }] as [String: Any]
            }
        case "character_trail":
            guard let name = args.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return "[]" }
            let records = trail(name)
            result = records.isEmpty ? await search([name], limit: 5) : records
        default:
            return "[]"
        }
        guard let encoded = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "[]"
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    private struct Arguments: Decodable {
        var query: String?
        var queries: [String]?
        var keywords: [String]?
        var max: Int?
        var chapter_index: Int?
        var offset: Int?
        var radius: Int?
        var from: Int?
        var to: Int?
        var name: String?
    }

    private func isReadable(_ index: Int) -> Bool {
        source.isRead(index, at: anchor)
    }

    private func readText(_ index: Int) async -> String {
        await source.readText(index, at: anchor, current: currentChapterText)
    }

    private static func cleaned(_ terms: [String], limit: Int, maxLength: Int) -> [String] {
        var seen: Set<String> = []
        return Array(terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { (1...maxLength).contains($0.count) && seen.insert($0).inserted }.prefix(limit))
    }

    /// 各种说法轮流取结果，避免常见说法占满名额。同一句只保留一次。
    private func search(_ queries: [String], limit: Int) async -> [[String: Any]] {
        var groups: [[[String: Any]]] = []
        for query in queries { groups.append(await search(query, limit: limit)) }
        var seen: Set<String> = []
        var merged: [[String: Any]] = []
        for rank in 0..<limit {
            for group in groups where group.indices.contains(rank) {
                let hit = group[rank]
                guard seen.insert("\(hit["chapter_index"] ?? "")\n\(hit["sentence"] ?? "")").inserted else { continue }
                merged.append(hit)
                if merged.count == limit { return merged }
            }
        }
        return merged
    }

    /// 按关键词给已读笔记排序：命中的词越多、越少见，排得越靠前。人物名自动带上已知别名。
    private func searchNotes(_ keywords: [String]) -> [[String: Any]] {
        guard !keywords.isEmpty, !readNotes.isEmpty else { return [] }
        let people = PureReadCharacterIndex(insights: readNotes)
        let terms = keywords.map { keyword -> Set<String> in
            let matches = people.identities(matching: keyword)
            return matches.count == 1 ? matches[0].allNames.union([keyword]) : [keyword]
        }
        func contains(_ text: String, _ names: Set<String>) -> Bool { names.contains { text.contains($0) } }
        let texts = readNotes.map { note in
            ([note.chapterTitle, note.summary] + note.events + note.openThreads
                + note.characters.flatMap { [$0.name, $0.identity, $0.actions] }
                + note.terms.flatMap { [$0.term, $0.explanation] }).joined(separator: "\n")
        }
        let matched = texts.map { text in terms.map { contains(text, $0) } }
        let weights = terms.indices.map { term in
            log(1 + Double(readNotes.count) / Double(max(1, matched.lazy.filter { $0[term] }.count)))
        }
        let scored = matched.indices.map { index in
            (index: index, score: terms.indices.reduce(0) { $0 + (matched[index][$1] ? weights[$1] : 0) })
        }
        return scored.filter { $0.score > 0 }
            .sorted { ($0.score, $0.index) > ($1.score, $1.index) }
            .prefix(8).map { item in
                let note = readNotes[item.index]
                let hits = { (text: String) in terms.contains { contains(text, $0) } }
                return ["chapter_index": note.chapterIndex, "chapter_title": note.chapterTitle, "summary": note.summary,
                        "events": Array(note.events.filter(hits).prefix(4)),
                        "characters": Array(note.characters.filter { hits($0.name + "\n" + $0.actions) }
                            .prefix(4).map { "\($0.name)：\($0.actions)" })]
            }
    }

    private func search(_ query: String, limit: Int) async -> [[String: Any]] {
        let indices = await source.candidates(for: query, at: anchor, ranked: true)
        var hits: [[String: Any]] = []
        let boundaries: Set<Character> = ["。", "！", "？", "!", "?", "\n"]
        for index in indices {
            if Task.isCancelled { break }
            let text = await readText(index)
            var start = text.startIndex
            while let match = text.range(of: query, options: .literal, range: start..<text.endIndex) {
                var lower = match.lowerBound
                let first = text.index(lower, offsetBy: -120, limitedBy: text.startIndex) ?? text.startIndex
                while lower > first, !boundaries.contains(text[text.index(before: lower)]) {
                    lower = text.index(before: lower)
                }
                var upper = match.upperBound
                if !boundaries.contains(text[text.index(before: upper)]) {
                    let last = text.index(upper, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
                    while upper < last {
                        let character = text[upper]
                        upper = text.index(after: upper)
                        if boundaries.contains(character) { break }
                    }
                }
                hits.append([
                    "chapter_title": source.title(index), "chapter_index": index,
                    "offset": text.distance(from: text.startIndex, to: match.lowerBound),
                    "sentence": String(text[lower..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
                ])
                if hits.count == limit { return hits }
                start = upper
            }
        }
        return hits
    }

    private func passage(_ text: String, index: Int, offset: Int, radius: Int) -> [[String: Any]] {
        guard offset < text.count else { return [] }
        let start = max(0, offset - radius)
        let end = offset + min(radius, text.count - offset)
        let lower = text.index(text.startIndex, offsetBy: start)
        let upper = text.index(lower, offsetBy: end - start)
        return [["chapter_title": source.title(index), "chapter_index": index,
                 "start": start, "end": end, "text": String(text[lower..<upper])]]
    }

    private func trail(_ name: String) -> [[String: Any]] {
        PureReadCharacterIndex(insights: readNotes).identities(matching: name).map { identity in
            let chapters = readNotes.filter(identity.appears).suffix(12).map { note in
                ["chapter_index": note.chapterIndex, "chapter_title": note.chapterTitle,
                 "actions": note.characters.filter { identity.canonicalNames.contains($0.name) }.map(\.actions)]
            }
            return ["name": identity.name, "chapters": chapters]
        }
    }

    func requestedChapterEvidence(for question: String) async -> [PureReadAnchoredContext.Segment] {
        if question == PureReadQuickQuestion.bookReview {
            let earlier = (0..<max(0, anchor.chapterIndex)).filter(isReadable)
            guard let first = earlier.first else { return [] }
            let samples = [first, earlier[earlier.count / 2]]
            return await openingEvidence(in: samples.prefix(first == samples[1] ? 1 : 2), limit: 2_500)
        }
        let pattern = try? NSRegularExpression(pattern: #"第\s*([0-9]+)\s*章"#)
        let matches = pattern?.matches(in: question, range: NSRange(question.startIndex..., in: question)) ?? []
        let chapters = Set(matches.compactMap { match -> Int? in
            guard let range = Range(match.range(at: 1), in: question),
                  let number = Int(question[range]), number > 0 else { return nil }
            return number - 1
        })
        // 当前章已经在最近原文中，后续章不会进入预取。
        return await openingEvidence(in: chapters.filter { $0 < anchor.chapterIndex && isReadable($0) }.sorted().prefix(2), limit: 5_000)
    }

    private func openingEvidence(in indices: ArraySlice<Int>, limit: Int) async -> [PureReadAnchoredContext.Segment] {
        await withTaskGroup(of: PureReadAnchoredContext.Segment.self) { group in
            for index in indices {
                group.addTask {
                    let text = String(await readText(index).prefix(limit))
                    return .init(chapterIndex: index, chapterTitle: source.title(index), text: text)
                }
            }
            var segments: [PureReadAnchoredContext.Segment] = []
            for await segment in group where !segment.text.isEmpty { segments.append(segment) }
            return segments.sorted { $0.chapterIndex < $1.chapterIndex }
        }
    }

    func progressLabel(for calls: [PureReadAPIToolCall]) -> String {
        for call in calls where call.name == "read_passage" {
            if let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.argumentsJSON.utf8)),
               let index = args.chapter_index, isReadable(index) {
                return "正在翻第 \(index + 1) 章…"
            }
        }
        return "正在查书…"
    }

    func replies(to calls: [PureReadAPIToolCall]) async -> [PureReadAPIMessage] {
        await withTaskGroup(of: (Int, PureReadAPIMessage).self) { group in
            for (index, call) in calls.enumerated() {
                group.addTask {
                    let result = await answer(call)
                    return (index, .tool(toolCallID: call.id, name: call.name, content: result))
                }
            }
            var replies: [(Int, PureReadAPIMessage)] = []
            for await reply in group { replies.append(reply) }
            return replies.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// 正文继续流式输出，引用区与追问区等完整回复到齐再统一校验与拼装，避免截断追问或错插联网页脚。
    struct CitationBuffer: Sendable {
        var pending = ""
        private(set) var reachedTail = false

        mutating func bodyDelta(_ delta: String) -> String {
            guard !reachedTail else { return "" }
            pending += delta
            let citationRange = pending.range(of: PureReadCitedAnswer.sectionMarker)
            let followUpRange = pending.range(of: PureReadCitedAnswer.followUpMarker)
            let earliest: Range<String.Index>?
            switch (citationRange, followUpRange) {
            case let (c?, f?): earliest = c.lowerBound <= f.lowerBound ? c : f
            case let (c?, nil): earliest = c
            case let (nil, f?): earliest = f
            case (nil, nil): earliest = nil
            }
            if let marker = earliest {
                let body = String(pending[..<marker.lowerBound])
                reachedTail = true
                pending = ""
                return body
            }
            let body = PureReadCitedAnswer.trimPartialMarker(pending)
            pending.removeFirst(body.count)
            return body
        }

        mutating func flushPending() -> String {
            guard !reachedTail else { return "" }
            let rest = pending
            pending = ""
            return rest
        }

        mutating func resetIfReachedTail() {
            if reachedTail {
                reachedTail = false
                pending = ""
            }
        }
    }

    static func sanitizeCitationChapterTitle(_ title: String) -> String {
        title
            .replacingOccurrences(of: "｜", with: "·")
            .replacingOccurrences(of: "|", with: "·")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func verifiedCitationSection(
        in answer: String, messages: [PureReadAPIMessage], initialEvidence: [PureReadAnchoredContext.Segment]
    ) -> String? {
        let marker = PureReadCitedAnswer.sectionMarker
        guard let start = answer.range(of: marker) else { return nil }
        let followUpRange = answer.range(of: PureReadCitedAnswer.followUpMarker)
        let sectionEnd: String.Index = (followUpRange != nil && followUpRange!.lowerBound > start.upperBound)
            ? followUpRange!.lowerBound
            : answer.endIndex
        let evidence = initialEvidence + messages.flatMap { message -> [PureReadAnchoredContext.Segment] in
            guard case let .tool(_, name, content) = message,
                  ["search_text", "read_passage", "character_trail"].contains(name),
                  let rows = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [[String: Any]] else { return [] }
            return rows.compactMap {
                guard let index = $0["chapter_index"] as? Int, let title = $0["chapter_title"] as? String,
                      let text = ($0["sentence"] ?? $0["text"]) as? String else { return nil }
                return .init(chapterIndex: index, chapterTitle: title, text: text)
            }
        }
        var seen: Set<Int> = []
        var citations: [String] = []
        for line in answer[start.upperBound..<sectionEnd].components(separatedBy: .newlines) {
            guard citations.count < 5, let cite = PureReadCitedAnswer.parseCitationLine(line),
                  !seen.contains(cite.id), !cite.quote.isEmpty else { continue }
            func priority(_ segment: PureReadAnchoredContext.Segment) -> Int {
                if segment.chapterIndex == cite.chapterIndex { return 0 }
                if segment.chapterTitle == cite.chapter
                    || sanitizeCitationChapterTitle(segment.chapterTitle) == cite.chapter {
                    return 1
                }
                return 2
            }
            for item in evidence.sorted(by: { priority($0) < priority($1) }) {
                guard let match = PureReadCitedAnswer.quoteRange(cite.quote, in: item.text) else { continue }
                let original = item.text[match].components(separatedBy: .newlines).joined(separator: " ")
                let sanitizedTitle = sanitizeCitationChapterTitle(item.chapterTitle)
                citations.append("[^\(cite.id)] [C\(item.chapterIndex)] \(sanitizedTitle)｜\(original)")
                seen.insert(cite.id)
                break
            }
        }
        return (["", marker] + citations).joined(separator: "\n")
    }

    static func preservedFollowUpSection(in answer: String) -> String? {
        let marker = PureReadCitedAnswer.followUpMarker
        guard let start = answer.range(of: marker) else { return nil }
        let citationRange = answer.range(of: PureReadCitedAnswer.sectionMarker)
        let sectionEnd: String.Index = (citationRange != nil && citationRange!.lowerBound > start.upperBound)
            ? citationRange!.lowerBound
            : answer.endIndex
        var seen: Set<String> = []
        var items: [String] = []
        for line in answer[start.upperBound..<sectionEnd].components(separatedBy: .newlines) {
            guard !PureReadCitedAnswer.isWebFooterLine(line) else { continue }
            if let suggestion = PureReadCitedAnswer.parseFollowUpLine(line), seen.insert(suggestion).inserted {
                items.append(suggestion)
                if items.count >= 3 { break }
            }
        }
        guard !items.isEmpty else { return nil }
        return (["", marker] + items.map { "- \($0)" }).joined(separator: "\n")
    }
}
