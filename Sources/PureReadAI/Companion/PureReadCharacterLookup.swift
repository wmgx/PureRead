import Foundation

// MARK: - 人物身份合并

/// 跨章节合并同一人物：各章预处理可能用不同主名（如「周明瑞」「克莱恩」），
/// 仅在一章的其他专名与另一章的主名相同时合并，避免共用绰号串起不同人物。
public struct PureReadCharacterIndex: Sendable {
    public struct Identity: Sendable, Hashable {
        /// 展示用主名（出场章节最多的那个主名）。
        public var name: String
        /// 各章使用过的主名。
        public var canonicalNames: Set<String>
        /// 全部称呼（主名 + 别名）。
        public var allNames: Set<String>
        /// 出场章节（升序）。
        public var chapters: [Int]

        /// 返回最近三章内的重逢和重逢前的最后一次出场。
        public func reunion(at chapter: Int, appearsHere: Bool = false) -> (previous: Int, gap: Int)? {
            // 当前章尚无笔记时，由正文中的实际命中确认重逢。
            if appearsHere, let last = chapters.last, chapter - last >= 30 { return (last, chapter - last) }
            for index in chapters.indices.dropFirst().reversed() {
                let returnChapter = chapters[index]
                if returnChapter > chapter { continue }
                if chapter - returnChapter >= 3 { break }
                let previous = chapters[index - 1]
                let gap = returnChapter - previous
                if gap >= 30 { return (previous, gap) }
            }
            return nil
        }

        public var asCharacter: PureReadChapterCharacter {
            PureReadChapterCharacter(name: name, names: allNames.subtracting([name]).sorted())
        }

        public func appears(in insight: PureReadChapterInsight) -> Bool {
            insight.characters.contains { canonicalNames.contains($0.name) }
        }
    }

    public let identities: [Identity]
    private let descriptors: Set<String>

    public init(insights: [PureReadChapterInsight]) {
        descriptors = Set(insights.flatMap { $0.characters.flatMap(\.descriptors) })
        let canonical = Set(insights.flatMap { $0.characters.filter { $0.allNames.contains($0.name) }.map(\.name) })
        var parent: [String: String] = [:]
        func find(_ x: String) -> String {
            var root = x
            while let p = parent[root], p != root { root = p }
            parent[x] = root
            return root
        }
        func union(_ a: String, _ b: String) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }
        for name in canonical { parent[name] = name }
        for insight in insights {
            for c in insight.characters where canonical.contains(c.name) {
                for alias in c.allNames where alias != c.name && canonical.contains(alias) {
                    union(c.name, alias)
                }
            }
        }
        var groups: [String: (names: Set<String>, all: Set<String>, chapters: Set<Int>, counts: [String: Int])] = [:]
        for insight in insights {
            for c in insight.characters where canonical.contains(c.name) {
                let root = find(c.name)
                var g = groups[root] ?? ([], [], [], [:])
                g.names.insert(c.name)
                g.all.formUnion(c.allNames)
                g.all.insert(c.name)
                g.chapters.insert(insight.chapterIndex)
                g.counts[c.name, default: 0] += 1
                groups[root] = g
            }
        }
        identities = groups.values.map { g in
            let display = g.counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? ""
            return Identity(name: display, canonicalNames: g.names, allNames: g.all, chapters: g.chapters.sorted())
        }
        .sorted { $0.chapters.count == $1.chapters.count ? $0.name < $1.name : $0.chapters.count > $1.chapters.count }
    }

    public func identities(matching tapped: String) -> [Identity] {
        identities.filter { $0.allNames.contains(tapped) }
    }

    public func matchesDescriptor(_ selection: String) -> Bool {
        descriptors.contains(selection.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func identity(for character: PureReadChapterCharacter) -> Identity? {
        identities.first { $0.canonicalNames.contains(character.name) }
            ?? identities.first { $0.allNames.contains(character.name) }
    }

    /// 送给预处理的"已知人物"：主名（其他称呼），帮助模型跨章沿用同一主名。
    public func knownCharacterLines(limit: Int) -> [String] {
        identities.prefix(limit).map { id in
            let others = id.allNames.subtracting([id.name]).sorted().prefix(6)
            return others.isEmpty ? id.name : "\(id.name)（\(others.joined(separator: "、"))）"
        }
    }
}

// MARK: - 人物速查

public struct PureReadCharacterReminder: Sendable {
    public struct LastSeen: Sendable {
        public let chapterIndex: Int
        public let gap: Int
        public let actions: String
    }

    public struct Evidence: Sendable {
        public let chapterIndex: Int
        public let detail: String
    }

    public let identity: String?
    public let evidence: [Evidence]
    public let lastSeen: LastSeen?
    public let appearedInPreviousChapter: Bool
}

public enum PureReadCharacterLookup {
    /// 多个候选时按上下文消歧：点击句中出现该人物的其他称呼优先，其次是最近出场的。
    public static func resolve(
        tapped: String,
        contextSentence: String,
        anchorChapter: Int,
        index: PureReadCharacterIndex
    ) -> PureReadCharacterIndex.Identity? {
        let cands = index.identities(matching: tapped)
        guard cands.count > 1 else { return cands.first }
        func score(_ id: PureReadCharacterIndex.Identity) -> Int {
            let latest = id.chapters.filter { $0 <= anchorChapter }.max() ?? -10_000
            let contextBonus = id.allNames.contains { $0 != tapped && contextSentence.contains($0) } ? 1_000_000 : 0
            return latest + contextBonus
        }
        return cands.max { score($0) < score($1) }
    }

    /// 当前章未读完时，只采用已在原文出现的名字，整章行动笔记留到读完后；
    /// 同时绝不借当前章合并尚未揭晓的新别名或跨人物身份，仅沿用此前已读章节已确立的身份关联。
    public static func visibleInsights(
        _ insights: [PureReadChapterInsight],
        anchor: PureReadReadingAnchor,
        currentText: String
    ) -> [PureReadChapterInsight] {
        let read = PureReadAnchoredContext.readPrefix(currentText, offset: anchor.charOffset)
        let needsCurrentClip = insights.contains {
            $0.chapterIndex == anchor.chapterIndex && (currentText.isEmpty || anchor.charOffset < currentText.count)
        }
        let priorIndex: PureReadCharacterIndex? = needsCurrentClip
            ? PureReadCharacterIndex(insights: insights.filter { $0.chapterIndex < anchor.chapterIndex })
            : nil
        return insights.compactMap { insight in
            guard insight.chapterIndex <= anchor.chapterIndex else { return nil }
            guard insight.chapterIndex == anchor.chapterIndex,
                  currentText.isEmpty || anchor.charOffset < currentText.count else { return insight }
            var visible = insight
            visible.summary = ""
            visible.events = []
            visible.terms = []
            visible.openThreads = []
            var groupedPriorOrder: [String] = []
            var groupedPriorAliases: [String: [String]] = [:]
            var standaloneNames: [String] = []
            var standaloneSeen: Set<String> = []
            for character in insight.characters {
                let seen = character.allNames.filter { read.contains($0) }
                guard !seen.isEmpty else { continue }
                for name in seen {
                    let matches = priorIndex?.identities(matching: name) ?? []
                    if matches.count == 1, let identity = matches.first {
                        if groupedPriorAliases[identity.name] == nil {
                            groupedPriorOrder.append(identity.name)
                            groupedPriorAliases[identity.name] = []
                        }
                        if name != identity.name,
                           !(groupedPriorAliases[identity.name]?.contains(name) ?? false) {
                            groupedPriorAliases[identity.name]?.append(name)
                        }
                    } else if matches.isEmpty {
                        if standaloneSeen.insert(name).inserted {
                            standaloneNames.append(name)
                        }
                    }
                    // matches.count > 1 表示该称呼在先前章节中由多个独立人物共用；
                    // 不将其提升为当前章主名，避免在 PureReadCharacterIndex 中误合并无关人物。
                }
            }
            var clippedCharacters: [PureReadChapterCharacter] = groupedPriorOrder.map { priorName in
                PureReadChapterCharacter(name: priorName, names: groupedPriorAliases[priorName] ?? [])
            }
            clippedCharacters.append(contentsOf: standaloneNames.map { PureReadChapterCharacter(name: $0) })
            visible.characters = clippedCharacters
            return visible
        }
    }

    public static func reminder(
        for person: PureReadCharacterIndex.Identity,
        at chapter: Int,
        insights: [PureReadChapterInsight],
        appearsHere: Bool = false
    ) -> PureReadCharacterReminder {
        let notes = insights.filter { $0.chapterIndex <= chapter }
        let records = notes.reversed().flatMap { note in
            note.characters.filter { person.canonicalNames.contains($0.name) }
        }
        let identity = records.lazy.compactMap { entry -> String? in
            if let line = identitySentence(entry.identity) { return line }
            // 旧笔记把身份和行动写在一起，只取明确写作身份的开头。
            let firstClause = entry.actions.components(separatedBy: CharacterSet(charactersIn: "，,；;。！？!?\n")).first ?? ""
            let clause = String(firstClause.trimmingCharacters(in: .whitespaces).dropFirst(
                firstClause.hasPrefix(entry.name) ? entry.name.count : 0
            ))
            guard let prefix = ["是", "原是", "本是", "曾是", "身为"].first(where: { clause.hasPrefix($0) }) else {
                return nil
            }
            return identitySentence(String(clause.dropFirst(prefix.count)))
        }.first
        let lastSeen = person.reunion(at: chapter, appearsHere: appearsHere).map { reunion in
            let actions = notes.first { $0.chapterIndex == reunion.previous }?.characters
                .filter { person.canonicalNames.contains($0.name) }
                .map(\.actions).filter { !$0.isEmpty }.joined(separator: "\n") ?? ""
            var sentenceCount = 0
            let excerpt = actions.prefix { character in
                guard sentenceCount < 2 else { return false }
                if "。！？!?\n".contains(character) { sentenceCount += 1 }
                return true
            }.trimmingCharacters(in: .whitespacesAndNewlines)
            return PureReadCharacterReminder.LastSeen(chapterIndex: reunion.previous, gap: reunion.gap, actions: excerpt)
        }
        // 久别重逢保留最初线索与最近交集。只取当前章之前的已读笔记。
        var evidence: [PureReadCharacterReminder.Evidence] = []
        if lastSeen != nil || identity == nil {
            for note in notes where note.chapterIndex < chapter {
                let detail = note.characters.filter { person.canonicalNames.contains($0.name) }
                    .flatMap { [$0.identity, $0.actions] }.filter { !$0.isEmpty }.joined(separator: "。")
                if !detail.isEmpty {
                    evidence.append(.init(chapterIndex: note.chapterIndex, detail: String(detail.prefix(300))))
                }
            }
            if evidence.count > 6 { evidence = Array(evidence.prefix(2) + evidence.suffix(4)) }
        }
        return PureReadCharacterReminder(
            identity: identity, evidence: evidence, lastSeen: lastSeen,
            appearedInPreviousChapter: person.chapters.contains(chapter - 1)
        )
    }

    static func identitySentence(_ text: String) -> String? {
        let sentence = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, sentence.count <= 30,
              !sentence.dropLast().contains(where: { "。！？!?\n".contains($0) }) else { return nil }
        return sentence
    }
}
