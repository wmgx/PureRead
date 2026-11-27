import Foundation

/// 可选「联网考据」检索服务（默认关闭，仅用户显式开启时触发）：
/// 查询公开中文维基百科 REST API 获取现实历史/地理/官制/术语背景，附带来源链接，避免剧透小说剧情。
public actor PureReadWebSearchService {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func searchEncyclopedia(query: String, limit: Int = 3) async -> [PureReadWebCitation] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://zh.wikipedia.org/w/api.php?action=query&list=search&srsearch=\(encoded)&utf8=1&format=json&srlimit=\(max(1, min(limit, 5)))") else {
            return []
        }

        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("PureRead/1.0 (iOS Reading Companion)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }
        return Self.parseWikipediaSearchResponse(data)
    }

    public nonisolated static func parseWikipediaSearchResponse(_ data: Data) -> [PureReadWebCitation] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any],
              let hits = query["search"] as? [[String: Any]] else {
            return []
        }
        return hits.compactMap { item in
            guard let title = item["title"] as? String, !title.isEmpty else { return nil }
            let rawSnippet = (item["snippet"] as? String) ?? ""
            let cleanedSnippet = rawSnippet
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            let url = "https://zh.wikipedia.org/wiki/\(slug)"
            return PureReadWebCitation(title: title, snippet: cleanedSnippet, url: url)
        }
    }
}
