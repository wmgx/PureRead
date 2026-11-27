import CryptoKit
import Foundation
import PureReadFoundation
import PureReadStorage

/// 划线、笔记与书摘的持久化仓储（基于 WAL KeyValue 存储，供阅读器与知识库共用）。
public actor PureReadHighlightStore {
    private let kvStore: PureReadKeyValueEngine
    private let namespace = "reading_highlights"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(kvStore: PureReadKeyValueEngine) {
        self.kvStore = kvStore
    }

    public func allHighlights() async throws -> [ReadingHighlight] {
        let keys = try await kvStore.listKeys(namespace: namespace)
        var result: [ReadingHighlight] = []
        for key in keys {
            if let data = try await kvStore.readValue(forKey: key, namespace: namespace),
               let items = try? decoder.decode([ReadingHighlight].self, from: data) {
                result.append(contentsOf: items)
            }
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func highlights(forBookUrl bookUrl: String) async throws -> [ReadingHighlight] {
        guard let data = try await kvStore.readValue(forKey: key(for: bookUrl), namespace: namespace) else {
            return []
        }
        let items = (try? decoder.decode([ReadingHighlight].self, from: data)) ?? []
        return items.sorted { lhs, rhs in
            if lhs.chapterIndex != rhs.chapterIndex {
                return lhs.chapterIndex < rhs.chapterIndex
            }
            return lhs.startOffset < rhs.startOffset
        }
    }

    public func upsert(_ highlight: ReadingHighlight) async throws {
        var existing = try await highlights(forBookUrl: highlight.bookUrl)
        if let idx = existing.firstIndex(where: { $0.id == highlight.id }) {
            existing[idx] = highlight
        } else {
            existing.append(highlight)
        }
        try await persist(existing, forBookUrl: highlight.bookUrl)
    }

    public func delete(id: String, bookUrl: String) async throws {
        var existing = try await highlights(forBookUrl: bookUrl)
        existing.removeAll { $0.id == id }
        try await persist(existing, forBookUrl: bookUrl)
    }

    public func search(query: String) async throws -> [ReadingHighlight] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = try await allHighlights()
        guard !q.isEmpty else { return all }
        return all.filter { item in
            item.quote.lowercased().contains(q)
                || item.note.lowercased().contains(q)
                || item.bookName.lowercased().contains(q)
                || item.chapterTitle.lowercased().contains(q)
                || item.tags.contains(where: { $0.lowercased().contains(q) })
        }
    }

    public func exportMarkdown(for highlights: [ReadingHighlight]) -> String {
        guard !highlights.isEmpty else { return "" }
        let grouped = Dictionary(grouping: highlights, by: \.bookName)
        var lines: [String] = ["# 纯阅阅读笔记导出", ""]
        for title in grouped.keys.sorted() {
            lines.append("## \(title)")
            lines.append("")
            for item in (grouped[title] ?? []).sorted(by: { $0.chapterIndex < $1.chapterIndex }) {
                lines.append("### \(item.chapterTitle)")
                lines.append("> \(item.quote)")
                if !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("")
                    lines.append("笔记：\(item.note)")
                }
                if !item.tags.isEmpty {
                    lines.append("")
                    lines.append("标签：" + item.tags.map { "#\($0)" }.joined(separator: " "))
                }
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func persist(_ items: [ReadingHighlight], forBookUrl bookUrl: String) async throws {
        if items.isEmpty {
            try await kvStore.writeValue(nil, forKey: key(for: bookUrl), namespace: namespace)
            return
        }
        let data = try encoder.encode(items)
        try await kvStore.writeValue(data, forKey: key(for: bookUrl), namespace: namespace)
    }

    private func key(for bookUrl: String) -> String {
        let digest = SHA256.hash(data: Data(bookUrl.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
