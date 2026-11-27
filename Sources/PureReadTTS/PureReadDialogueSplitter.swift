import Foundation

/// 对话与旁白切分片段（供多角色变调听书与 AI 角色配音使用）。
public struct PureReadDialogueSegment: Identifiable, Hashable, Sendable {
    public let id: Int
    public let text: String
    public let isDialogue: Bool
    public let inferredSpeaker: String?

    public init(id: Int, text: String, isDialogue: Bool, inferredSpeaker: String? = nil) {
        self.id = id
        self.text = text
        self.isDialogue = isDialogue
        self.inferredSpeaker = inferredSpeaker
    }
}

/// 轻量级零依赖中文小说旁白/对白切分器：识别 `“…”`、`「…」`、`『…』` 与常见说话人归属。
public enum PureReadDialogueSplitter {
    private static let quoteRegex = try? NSRegularExpression(
        pattern: #"([“「『][^”」』]{1,360}[”」』])"#
    )
    private static let speakerPrefixRegex = try? NSRegularExpression(
        pattern: #"([\u4E00-\u9FFF]{1,4}?)(?:冷冷|微微|轻轻|沉声|笑着|怒|低声|大声|叹|缓声|淡然|点头)?(?:笑道|喝道|答道|低语|道|说|问|喊)[：:，,]?\s*$"#
    )

    public static func split(text: String) -> [PureReadDialogueSegment] {
        let paragraphs = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var segments: [PureReadDialogueSegment] = []
        var nextId = 0

        for para in paragraphs {
            guard let regex = quoteRegex else {
                segments.append(PureReadDialogueSegment(id: nextId, text: para, isDialogue: false))
                nextId += 1
                continue
            }
            let ns = para as NSString
            let matches = regex.matches(in: para, range: NSRange(location: 0, length: ns.length))
            if matches.isEmpty {
                segments.append(PureReadDialogueSegment(id: nextId, text: para, isDialogue: false))
                nextId += 1
                continue
            }

            var cursor = 0
            var lastSpeaker: String?
            for match in matches {
                if match.range.location > cursor {
                    let narration = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !narration.isEmpty {
                        lastSpeaker = inferSpeaker(from: narration) ?? lastSpeaker
                        segments.append(PureReadDialogueSegment(id: nextId, text: narration, isDialogue: false))
                        nextId += 1
                    }
                }
                let rawQuote = ns.substring(with: match.range)
                let cleanedQuote = rawQuote
                    .trimmingCharacters(in: CharacterSet(charactersIn: "“”「」『』"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanedQuote.isEmpty {
                    segments.append(PureReadDialogueSegment(
                        id: nextId,
                        text: cleanedQuote,
                        isDialogue: true,
                        inferredSpeaker: lastSpeaker
                    ))
                    nextId += 1
                }
                cursor = match.range.location + match.range.length
            }
            if cursor < ns.length {
                let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    segments.append(PureReadDialogueSegment(id: nextId, text: tail, isDialogue: false))
                    nextId += 1
                }
            }
        }
        return segments
    }

    private static func inferSpeaker(from narration: String) -> String? {
        guard let regex = speakerPrefixRegex else { return nil }
        let ns = narration as NSString
        guard let m = regex.firstMatch(in: narration, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}
