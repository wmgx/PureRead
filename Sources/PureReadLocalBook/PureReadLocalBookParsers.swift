import Foundation
import PureReadFoundation
import PureReadModels
import SwiftSoup
#if canImport(PDFKit)
import PDFKit
#endif

/// EPUB 章节内联弹窗脚注模型。
public struct PureReadEPUBFootnote: Codable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let text: String

    public init(id: String, label: String, text: String) {
        self.id = id
        self.label = label
        self.text = text
    }
}

/// EPUB 章节富媒体附加信息（脚注、插图文件名与目录缩进层级）。
public struct PureReadEPUBChapterExtras: Codable, Hashable, Sendable {
    public let footnotes: [PureReadEPUBFootnote]
    public let imagePaths: [String]
    public let indentLevel: Int

    public init(
        footnotes: [PureReadEPUBFootnote] = [],
        imagePaths: [String] = [],
        indentLevel: Int = 0
    ) {
        self.footnotes = footnotes
        self.imagePaths = imagePaths
        self.indentLevel = indentLevel
    }
}

/// 多格式本地书解析结果。
public struct PureReadParsedLocalBook: Sendable {
    public let book: PureReadBook
    public let chapters: [PureReadChapter]
    public let chapterBodies: [String]
    /// 原始文件或媒体资产（如 PDF 副本路径、漫画页图片数据等）。
    public let comicPages: [(name: String, data: Data)]
    public let sourceFileData: Data?
    public let sourceFileExtension: String
    public let chapterExtras: [Int: PureReadEPUBChapterExtras]
    public let extractedImages: [String: Data]

    public init(
        book: PureReadBook,
        chapters: [PureReadChapter],
        chapterBodies: [String],
        comicPages: [(name: String, data: Data)] = [],
        sourceFileData: Data? = nil,
        sourceFileExtension: String = "txt",
        chapterExtras: [Int: PureReadEPUBChapterExtras] = [:],
        extractedImages: [String: Data] = [:]
    ) {
        self.book = book
        self.chapters = chapters
        self.chapterBodies = chapterBodies
        self.comicPages = comicPages
        self.sourceFileData = sourceFileData
        self.sourceFileExtension = sourceFileExtension
        self.chapterExtras = chapterExtras
        self.extractedImages = extractedImages
    }
}

public enum PureReadLocalBookError: Error, LocalizedError, Sendable {
    case unsupportedFormat(String)
    case emptyContent
    case invalidStructure(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext): return "暂不支持的文件格式：.\(ext)"
        case .emptyContent: return "文件内容为空，无法解析"
        case .invalidStructure(let detail): return "文档结构解析失败：\(detail)"
        }
    }
}

/// 独立自研的多格式本地书解析引擎：
/// 支持 `TXT / MD / EPUB / DOCX / CBZ(漫画) / MOBI(AZW3) / PDF`。
public enum PureReadMultiFormatParser {
    public static let supportedExtensions: Set<String> = [
        "txt", "md", "markdown", "html", "htm", "epub", "docx", "cbz", "zip", "mobi", "azw3", "prc", "pdf"
    ]

    public static func parse(fileURL: URL) throws -> PureReadParsedLocalBook {
        let ext = fileURL.pathExtension.lowercased()
        let title = fileURL.deletingPathExtension().lastPathComponent
        let rawData = try Data(contentsOf: fileURL)
        return try parse(data: rawData, fileName: title, fileExtension: ext)
    }

    public static func parse(data: Data, fileName: String, fileExtension: String) throws -> PureReadParsedLocalBook {
        let ext = fileExtension.lowercased()
        switch ext {
        case "txt":
            return try parsePlainText(data: data, fallbackTitle: fileName, ext: ext)
        case "md", "markdown":
            return try parseMarkdown(data: data, fallbackTitle: fileName, ext: ext)
        case "html", "htm":
            return try parseHTML(data: data, fallbackTitle: fileName, ext: ext)
        case "epub":
            return try parseEPUB(data: data, fallbackTitle: fileName)
        case "docx":
            return try parseDOCX(data: data, fallbackTitle: fileName)
        case "cbz":
            return try parseComicArchive(data: data, fallbackTitle: fileName, ext: ext)
        case "zip":
            let bundle = try parseArchiveBundle(data: data, fallbackTitle: fileName)
            guard let first = bundle.first else {
                throw PureReadLocalBookError.invalidStructure("压缩包中未发现可阅读的书籍或漫画文件")
            }
            return first
        case "mobi", "azw3", "prc":
            return try parseMOBI(data: data, fallbackTitle: fileName, ext: ext)
        case "pdf":
            return try parsePDF(data: data, fallbackTitle: fileName)
        default:
            throw PureReadLocalBookError.unsupportedFormat(ext)
        }
    }

    /// 通用 ZIP 智能解包：自动识别内含的 EPUB/PDF/DOCX/MOBI/TXT/MD 电子书（支持多本或分章 TXT 打包）与漫画图片包。
    public static func parseArchiveBundle(
        data: Data,
        fallbackTitle: String,
        depth: Int = 0
    ) throws -> [PureReadParsedLocalBook] {
        guard depth <= 2 else {
            throw PureReadLocalBookError.invalidStructure("ZIP 嵌套层级过深")
        }
        let archive = try PureReadZipArchive(data: data)
        let validEntries = archive.entries.filter { entry in
            guard !entry.isDirectory,
                  !entry.path.contains("__MACOSX"),
                  !(entry.path as NSString).lastPathComponent.hasPrefix(".") else {
                return false
            }
            return true
        }

        // 1. 优先提取压缩包内标准电子书格式（EPUB / PDF / DOCX / MOBI / AZW3 / CBZ）
        let richBookExts: Set<String> = ["epub", "pdf", "docx", "mobi", "azw3", "prc", "cbz"]
        let richEntries = validEntries
            .filter { richBookExts.contains(($0.path as NSString).pathExtension.lowercased()) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        var results: [PureReadParsedLocalBook] = []
        for entry in richEntries {
            let innerData = try archive.extract(entry)
            let innerName = ((entry.path as NSString).lastPathComponent as NSString).deletingPathExtension
            let innerExt = (entry.path as NSString).pathExtension.lowercased()
            if let parsed = try? parse(data: innerData, fileName: innerName.isEmpty ? fallbackTitle : innerName, fileExtension: innerExt) {
                results.append(parsed)
            }
        }

        // 2. 提取压缩包内 TXT / Markdown 文本文件
        let textExts: Set<String> = ["txt", "md", "markdown"]
        let textEntries = validEntries
            .filter { textExts.contains(($0.path as NSString).pathExtension.lowercased()) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        if textEntries.count == 1, let only = textEntries.first {
            let txtData = try archive.extract(only)
            let baseName = ((only.path as NSString).lastPathComponent as NSString).deletingPathExtension
            let title = baseName.isEmpty ? fallbackTitle : baseName
            let ext = (only.path as NSString).pathExtension.lowercased()
            results.append(try parsePlainText(data: txtData, fallbackTitle: title, ext: ext))
        } else if textEntries.count > 1 {
            // 若多个 TXT 中大多较短且内部无分章标题，按自然顺序合并为同一本书的多章节；否则分别作为独立书籍导入
            var extractedTexts: [(title: String, ext: String, data: Data, text: String, chapterCount: Int)] = []
            for entry in textEntries {
                let txtData = try archive.extract(entry)
                let decoded = PureReadTextDecoder.decode(data: txtData)
                let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let baseName = ((entry.path as NSString).lastPathComponent as NSString).deletingPathExtension
                let ext = (entry.path as NSString).pathExtension.lowercased()
                let splitCount = splitTextChapters(from: trimmed, fallbackTitle: baseName).count
                extractedTexts.append((baseName, ext, txtData, trimmed, splitCount))
            }
            let looksLikeSplitChapters = extractedTexts.count >= 2 && extractedTexts.allSatisfy { $0.chapterCount <= 2 && $0.text.count < 80_000 }
            if looksLikeSplitChapters {
                let bookUrl = "pureread-local://txt/\(UUID().uuidString)"
                let chapters = extractedTexts.enumerated().map { idx, item in
                    PureReadChapter(
                        bookUrl: bookUrl,
                        url: "\(bookUrl)#\(idx)",
                        title: item.title.isEmpty ? "第 \(idx + 1) 章" : item.title,
                        index: idx,
                        wordCount: "\(item.text.count) 字",
                        isDownloaded: true
                    )
                }
                let totalWords = extractedTexts.reduce(0) { $0 + $1.text.count }
                let book = PureReadBook(
                    bookUrl: bookUrl,
                    tocUrl: bookUrl,
                    origin: "local",
                    originName: "本地 ZIP 文本",
                    kind: .localTXT,
                    name: fallbackTitle,
                    author: "本地书籍",
                    intro: String((extractedTexts.first?.text ?? "").prefix(160)),
                    wordCount: "\(totalWords) 字",
                    latestChapterTitle: chapters.last?.title,
                    totalChapters: chapters.count
                )
                results.append(PureReadParsedLocalBook(
                    book: book,
                    chapters: chapters,
                    chapterBodies: extractedTexts.map(\.text),
                    sourceFileExtension: "txt"
                ))
            } else {
                for item in extractedTexts {
                    if let parsed = try? parsePlainText(data: item.data, fallbackTitle: item.title.isEmpty ? fallbackTitle : item.title, ext: item.ext) {
                        results.append(parsed)
                    }
                }
            }
        }

        if !results.isEmpty {
            return results
        }

        // 3. 若压缩包内包含漫画图片，按漫画图包解析
        let hasImages = validEntries.contains { comicImageExts.contains(($0.path as NSString).pathExtension.lowercased()) }
        if hasImages {
            return [try parseComicArchive(data: data, fallbackTitle: fallbackTitle, ext: "zip")]
        }

        // 4. 兼容嵌套一层 ZIP
        if depth < 2 {
            let nestedZips = validEntries.filter { ($0.path as NSString).pathExtension.lowercased() == "zip" }
            for nested in nestedZips {
                let nestedData = try archive.extract(nested)
                let nestedName = ((nested.path as NSString).lastPathComponent as NSString).deletingPathExtension
                if let sub = try? parseArchiveBundle(data: nestedData, fallbackTitle: nestedName.isEmpty ? fallbackTitle : nestedName, depth: depth + 1) {
                    results.append(contentsOf: sub)
                }
            }
            if !results.isEmpty { return results }
        }

        throw PureReadLocalBookError.invalidStructure("压缩包中未发现可阅读的书籍（TXT/EPUB/PDF/DOCX/MOBI）或漫画图片")
    }

    // MARK: - 1. TXT / Markdown 智能分章

    private static let headingRegex = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:第[零〇○一二三四五六七八九十百千万0-9]+[章节卷回部篇节集][^\n]{0,40}|Chapter\s+\d+[^\n]{0,40}|#{1,3}\s+[^\n]{1,60})\s*$"#,
        options: [.caseInsensitive]
    )

    public static func splitTextChapters(from text: String, fallbackTitle: String) -> [(title: String, body: String)] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard let regex = headingRegex else { return [(fallbackTitle, normalized)] }
        let nsRange = NSRange(normalized.startIndex..., in: normalized)
        let rawMatches = regex.matches(in: normalized, range: nsRange)
        let fencedRanges = PureReadCodeHighlighter.findFencedCodeBlocks(in: normalized).map(\.fullRange)
        let matches = fencedRanges.isEmpty ? rawMatches : rawMatches.filter { match in
            !fencedRanges.contains { NSLocationInRange(match.range.location, $0) }
        }
        guard !matches.isEmpty else { return [(fallbackTitle, normalized)] }

        var sections: [(String, String)] = []
        if let firstRange = Range(matches[0].range, in: normalized), firstRange.lowerBound > normalized.startIndex {
            let preface = String(normalized[..<firstRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !preface.isEmpty { sections.append(("序章", preface)) }
        }
        for i in matches.indices {
            guard let headingRange = Range(matches[i].range, in: normalized) else { continue }
            let heading = String(normalized[headingRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let bodyStart = headingRange.upperBound
            let bodyEnd: String.Index = (i + 1 < matches.count)
                ? (Range(matches[i + 1].range, in: normalized)?.lowerBound ?? normalized.endIndex)
                : normalized.endIndex
            let body = String(normalized[bodyStart..<bodyEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            sections.append((heading, body.isEmpty ? heading : body))
        }
        return sections.isEmpty ? [(fallbackTitle, normalized)] : sections
    }

    private static func parsePlainText(data: Data, fallbackTitle: String, ext: String) throws -> PureReadParsedLocalBook {
        let fullText = PureReadTextDecoder.decode(data: data)
        guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PureReadLocalBookError.emptyContent
        }
        let bookUrl = "pureread-local://txt/\(UUID().uuidString)"
        let split = splitTextChapters(from: fullText, fallbackTitle: fallbackTitle)
        let chapters = split.enumerated().map { idx, item in
            PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(idx)",
                title: item.title,
                index: idx,
                wordCount: "\(item.body.count) 字",
                isDownloaded: true
            )
        }
        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地 TXT",
            kind: .localTXT,
            name: fallbackTitle,
            author: "本地书籍",
            intro: String(fullText.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines),
            wordCount: "\(fullText.count) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: split.map(\.body),
            sourceFileExtension: ext
        )
    }

    // MARK: - 1.5 Markdown (`.md` / `.markdown` 标题分章、引文、代码块、列表、表格与插图标记)

    private static func parseMarkdown(data: Data, fallbackTitle: String, ext: String) throws -> PureReadParsedLocalBook {
        let rawText = PureReadTextDecoder.decode(data: data)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PureReadLocalBookError.emptyContent
        }

        let lines = rawText.components(separatedBy: "\n")
        var h1Count = 0
        var h2Count = 0
        var inCodeFence = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            guard !inCodeFence else { continue }
            if trimmed.hasPrefix("# ") && !trimmed.hasPrefix("## ") {
                h1Count += 1
            } else if trimmed.hasPrefix("## ") && !trimmed.hasPrefix("### ") {
                h2Count += 1
            }
        }

        let splitLevel: Int = (h1Count >= 2) ? 1 : ((h2Count >= 2) ? 2 : (h1Count == 1 ? 1 : 0))
        var rawSections: [(title: String, lines: [String])] = []
        if splitLevel > 0 {
            let headingPrefix = String(repeating: "#", count: splitLevel) + " "
            let deeperPrefix = String(repeating: "#", count: splitLevel + 1)
            var currentTitle = fallbackTitle
            var currentLines: [String] = []
            inCodeFence = false

            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("```") {
                    inCodeFence.toggle()
                    currentLines.append(line)
                    continue
                }
                if !inCodeFence && trimmed.hasPrefix(headingPrefix) && !trimmed.hasPrefix(deeperPrefix) {
                    let nextTitle = cleanMarkdownInline(String(trimmed.dropFirst(headingPrefix.count)))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let bodyJoined = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !bodyJoined.isEmpty {
                        rawSections.append((currentTitle, currentLines))
                    }
                    currentTitle = nextTitle.isEmpty ? fallbackTitle : nextTitle
                    currentLines = []
                } else if !inCodeFence && splitLevel == 2 && trimmed.hasPrefix("# ") && !trimmed.hasPrefix("## ") && rawSections.isEmpty && currentLines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    // 跳过顶层文档总标题行，避免首章重复
                    continue
                } else {
                    currentLines.append(line)
                }
            }
            let tailJoined = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !tailJoined.isEmpty {
                rawSections.append((currentTitle, currentLines))
            }
        }

        let renderedSections: [(title: String, body: String)]
        if !rawSections.isEmpty {
            renderedSections = rawSections.compactMap { sec in
                let formatted = formatMarkdownBody(lines: sec.lines)
                return formatted.isEmpty ? nil : (sec.title, formatted)
            }
        } else {
            let formattedWhole = formatMarkdownBody(lines: lines)
            renderedSections = splitTextChapters(from: formattedWhole.isEmpty ? rawText : formattedWhole, fallbackTitle: fallbackTitle)
        }

        guard !renderedSections.isEmpty else {
            throw PureReadLocalBookError.emptyContent
        }

        let bookUrl = "pureread-local://md/\(UUID().uuidString)"
        let chapters = renderedSections.enumerated().map { idx, item in
            PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(idx)",
                title: item.title,
                index: idx,
                wordCount: "\(item.body.count) 字",
                isDownloaded: true
            )
        }
        let totalWords = renderedSections.reduce(0) { $0 + $1.body.count }
        let introSample = renderedSections.first?.body.prefix(160) ?? ""
        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地 Markdown",
            kind: .localTXT,
            name: fallbackTitle,
            author: "Markdown 文档",
            intro: String(introSample).trimmingCharacters(in: .whitespacesAndNewlines),
            wordCount: "\(totalWords) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: renderedSections.map(\.body),
            sourceFileExtension: ext
        )
    }

    private static let markdownImageRegex = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)"#)
    private static let markdownLinkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#)
    private static let markdownTableSepRegex = try? NSRegularExpression(pattern: #"^\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?$"#)

    private static func formatMarkdownBody(lines: [String]) -> String {
        var out: [String] = []
        var inCodeFence = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                out.append(trimmed)
                continue
            }
            if inCodeFence {
                out.append(rawLine)
                continue
            }
            if trimmed.isEmpty {
                out.append("")
                continue
            }
            // 分割线
            if (trimmed.count >= 3 && (trimmed.allSatisfy({ $0 == "-" || $0 == " " })
                || trimmed.allSatisfy({ $0 == "*" || $0 == " " })
                || trimmed.allSatisfy({ $0 == "_" || $0 == " " })))
                && trimmed.filter({ !$0.isWhitespace }).count >= 3 {
                out.append("────────────")
                continue
            }
            // 表格对齐分隔行跳过，数据行格式化为清晰列分隔
            if trimmed.contains("|"), let sepRegex = markdownTableSepRegex {
                let ns = trimmed as NSString
                if sepRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil {
                    continue
                }
                if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") {
                    let cells = trimmed
                        .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                        .split(separator: "|", omittingEmptySubsequences: false)
                        .map { cleanMarkdownInline(String($0)).trimmingCharacters(in: .whitespaces) }
                    out.append(cells.joined(separator: "  │  "))
                    continue
                }
            }
            // 子标题 (#..######)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                let rest = trimmed.dropFirst(hashes.count)
                if rest.first == " " {
                    let headingText = cleanMarkdownInline(String(rest.dropFirst())).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !headingText.isEmpty {
                        out.append("§ \(headingText)")
                    }
                    continue
                }
            }
            // 引用块
            if trimmed.hasPrefix(">") {
                let quoteBody = cleanMarkdownInline(String(trimmed.drop(while: { $0 == ">" || $0 == " " })))
                out.append(quoteBody.isEmpty ? "▎" : "▎ \(quoteBody)")
                continue
            }
            // 无序列表
            if (trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")) && trimmed.count > 2 {
                let itemText = cleanMarkdownInline(String(trimmed.dropFirst(2)))
                out.append("• \(itemText)")
                continue
            }
            out.append(cleanMarkdownInline(trimmed))
        }

        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanMarkdownInline(_ text: String) -> String {
        var s = text
        if s.contains("!["), let imgRegex = markdownImageRegex {
            let ns = s as NSString
            let matches = imgRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let alt = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ""
                let url = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
                if !url.isEmpty {
                    let token = "[[IMG:\(url)|\(alt)]]"
                    s = (s as NSString).replacingCharacters(in: m.range, with: token)
                }
            }
        }
        if s.contains("]("), let linkRegex = markdownLinkRegex {
            let ns = s as NSString
            let matches = linkRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let label = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ""
                let url = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
                let replacement: String
                if (url.lowercased().hasPrefix("http://") || url.lowercased().hasPrefix("https://")) && label != url {
                    replacement = "\(label)（\(url)）"
                } else {
                    replacement = label
                }
                s = (s as NSString).replacingCharacters(in: m.range, with: replacement)
            }
        }
        s = s.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"__([^_]+)__"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<![*`])\*([^*\n]+)\*(?![*`])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"~~([^~]+)~~"#, with: "$1", options: .regularExpression)
        return s
    }

    // MARK: - 2. EPUB (ZIP + container.xml + OPF + Spine + TOC + Rich XHTML)

    private struct EPUBManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: Set<String>
    }

    private struct EPUBTOCEntry {
        let title: String
        let indentLevel: Int
        let isVolumeContainer: Bool
    }

    private static let maxSingleEPUBImageBytes = 10 * 1024 * 1024
    private static let maxTotalEPUBImagesBytes = 80 * 1024 * 1024

    /// 规范化解析 EPUB 内部相对路径：支持双重百分号解码（如 `%2520`）、剥离 `#fragment` 与 `?query`，并安全消解 `.`/`..` 防止路径越界。
    public static func resolveRelativePath(_ href: String, relativeTo baseDir: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") || lower.hasPrefix("mailto:") || lower.hasPrefix("javascript:") {
            return ""
        }

        let withoutFragment = trimmed.components(separatedBy: "#").first ?? trimmed
        let withoutQuery = withoutFragment.components(separatedBy: "?").first ?? withoutFragment
        var decoded = withoutQuery
        for _ in 0..<2 {
            guard let next = decoded.removingPercentEncoding, next != decoded else { break }
            decoded = next
        }
        decoded = decoded.replacingOccurrences(of: "\\", with: "/")
        let normalizedBase = baseDir.replacingOccurrences(of: "\\", with: "/")

        let combined: String
        if decoded.hasPrefix("/") {
            combined = decoded
        } else if normalizedBase.isEmpty {
            combined = decoded
        } else {
            combined = "\(normalizedBase)/\(decoded)"
        }

        var stack: [String] = []
        for rawSeg in combined.split(separator: "/") {
            let seg = String(rawSeg)
            if seg.isEmpty || seg == "." {
                continue
            } else if seg == ".." {
                if !stack.isEmpty {
                    stack.removeLast()
                }
            } else {
                stack.append(seg)
            }
        }
        return stack.joined(separator: "/")
    }

    public static func parseEPUB(data: Data, fallbackTitle: String = "") throws -> PureReadParsedLocalBook {
        let archive = try PureReadZipArchive(data: data)
        let containerData = try archive.data(forPath: "META-INF/container.xml")
        let containerHTML = String(decoding: containerData, as: UTF8.self)
        let containerDoc = try SwiftSoup.parse(containerHTML, "", Parser.xmlParser())
        guard let rawOpfPath = try containerDoc.select("rootfile").first()?.attr("full-path"), !rawOpfPath.isEmpty else {
            throw PureReadLocalBookError.invalidStructure("EPUB 缺少 OPF 入口")
        }
        let opfPath = resolveRelativePath(rawOpfPath, relativeTo: "")
        let opfData = try archive.data(forPath: opfPath)
        let opfXML = String(decoding: opfData, as: UTF8.self)
        let opfDoc = try SwiftSoup.parse(opfXML, "", Parser.xmlParser())
        let opfBaseDir = (opfPath as NSString).deletingLastPathComponent

        let safeFallback = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "未命名 EPUB"
            : fallbackTitle
        let title = (try? opfDoc.select("title, dc|title").first()?.text())
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            ?? safeFallback
        let author = (try? opfDoc.select("creator, dc|creator").first()?.text())
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            ?? "EPUB 作者"
        let intro = (try? opfDoc.select("description, dc|description").first()?.text())
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var manifest: [String: EPUBManifestItem] = [:]
        var navItemId: String?
        var ncxItemId: String?
        for item in try opfDoc.select("manifest > item") {
            let id = try item.attr("id")
            let href = try item.attr("href")
            let mediaType = (try? item.attr("media-type")) ?? ""
            let propsRaw = (try? item.attr("properties")) ?? ""
            let props = Set(propsRaw.split(whereSeparator: { $0.isWhitespace }).map { String($0).lowercased() })
            if !id.isEmpty && !href.isEmpty {
                manifest[id] = EPUBManifestItem(id: id, href: href, mediaType: mediaType.lowercased(), properties: props)
                if props.contains("nav") {
                    navItemId = id
                }
                if mediaType.lowercased() == "application/x-dtbncx+xml" || href.lowercased().hasSuffix(".ncx") {
                    if ncxItemId == nil { ncxItemId = id }
                }
            }
        }

        if let spineTocId = try? opfDoc.select("spine").first()?.attr("toc"),
           !spineTocId.isEmpty,
           manifest[spineTocId] != nil {
            ncxItemId = spineTocId
        }

        // 解析目录（优先 EPUB 3 nav.xhtml，并用 toc.ncx 补全）
        var tocMap: [String: EPUBTOCEntry] = [:]
        if let navId = navItemId, let navItem = manifest[navId] {
            let navPath = resolveRelativePath(navItem.href, relativeTo: opfBaseDir)
            if let navData = try? archive.data(forPath: navPath) {
                let parsedNav = parseEPUB3NavTOC(data: navData, navPath: navPath)
                for (key, value) in parsedNav {
                    tocMap[key] = value
                }
            }
        }
        let ncxPath: String?
        if let ncxId = ncxItemId, let ncxItem = manifest[ncxId] {
            ncxPath = resolveRelativePath(ncxItem.href, relativeTo: opfBaseDir)
        } else {
            ncxPath = archive.entries(named: "toc.ncx").first?.path
        }
        if let ncxPath, let ncxData = try? archive.data(forPath: ncxPath) {
            let parsedNCX = parseEPUB2NCXTOC(data: ncxData, ncxPath: ncxPath)
            for (key, value) in parsedNCX where tocMap[key] == nil {
                tocMap[key] = value
            }
        }

        let spineItems = try opfDoc.select("spine > itemref").compactMap { el -> (idref: String, isLinear: Bool)? in
            let idref = try el.attr("idref")
            guard !idref.isEmpty else { return nil }
            let linearAttr = (try? el.attr("linear"))?.lowercased() ?? ""
            return (idref, linearAttr != "no")
        }

        let bookUrl = "pureread-local://epub/\(UUID().uuidString)"
        var chapters: [PureReadChapter] = []
        var bodies: [String] = []
        var chapterExtras: [Int: PureReadEPUBChapterExtras] = [:]
        var extractedImages: [String: Data] = [:]
        var imagePathToFilename: [String: String] = [:]
        var totalImageBytes = 0
        var imageCounter = 0
        var externalDocCache: [String: Document] = [:]

        for spineItem in spineItems {
            if !spineItem.isLinear, spineItem.idref == navItemId {
                continue
            }
            guard let item = manifest[spineItem.idref] else { continue }
            let entryPath = resolveRelativePath(item.href, relativeTo: opfBaseDir)
            guard !entryPath.isEmpty, let htmlData = try? archive.data(forPath: entryPath) else { continue }
            let chapterBaseDir = (entryPath as NSString).deletingLastPathComponent
            let html = PureReadTextDecoder.decode(data: htmlData)
            let parsed: Document?
            do {
                parsed = try SwiftSoup.parse(html)
            } catch {
                parsed = nil
            }

            let footnotes: [PureReadEPUBFootnote]
            let imagePaths: [String]
            let body: String
            let fallbackHeading: String?

            if let parsed {
                // 1. 解析并替换内联脚注（支持同文件与跨文件 notes.xhtml#fnX），并清理正文末尾重复的脚注块与 Pandoc/Calibre 列表项
                footnotes = extractEPUBFootnotes(
                    from: parsed,
                    chapterPath: entryPath,
                    chapterBaseDir: chapterBaseDir,
                    archive: archive,
                    externalDocCache: &externalDocCache
                )

                // 2. 提取嵌入图片（<img> 与 <svg><image>），以懒加载占位符写入正文，绝不内联 Base64
                imagePaths = extractEPUBImages(
                    from: parsed,
                    chapterBaseDir: chapterBaseDir,
                    archive: archive,
                    extractedImages: &extractedImages,
                    imagePathToFilename: &imagePathToFilename,
                    totalImageBytes: &totalImageBytes,
                    imageCounter: &imageCounter
                )

                // 3. 提取规范化段落与引文（blockquote 添加 "▎ " 前缀，保留混合容器的直接文本节点）
                body = extractEPUBBodyText(from: parsed)
                fallbackHeading = (try? parsed.select("h1, h2, h3, title").first()?.text())
                    .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else {
                // 单个损坏 XHTML 章节降级为朴素去标签纯文本（若为空则跳过），避免整本 EPUB 导入失败
                footnotes = []
                imagePaths = []
                body = naiveStripHTMLTags(html)
                fallbackHeading = nil
            }
            guard !body.isEmpty else { continue }

            let tocEntry = tocMap[entryPath.lowercased()]
            let chapterTitle = tocEntry?.title ?? fallbackHeading ?? "第 \(chapters.count + 1) 节"
            let indentLevel = tocEntry?.indentLevel ?? 0
            let isVolume = (tocEntry?.isVolumeContainer ?? false)
                && !body.contains("[[IMG:")
                && body.count <= 20

            let idx = chapters.count
            chapters.append(PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(idx)",
                title: chapterTitle,
                index: idx,
                isVolume: isVolume,
                wordCount: "\(body.count) 字",
                isDownloaded: true
            ))
            bodies.append(body)
            chapterExtras[idx] = PureReadEPUBChapterExtras(
                footnotes: footnotes,
                imagePaths: imagePaths,
                indentLevel: indentLevel
            )
        }

        guard !chapters.isEmpty else {
            throw PureReadLocalBookError.emptyContent
        }

        let totalChars = bodies.reduce(0) { $0 + $1.count }
        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地 EPUB",
            kind: .localEPUB,
            name: title,
            author: author,
            intro: intro,
            wordCount: "\(totalChars) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: bodies,
            sourceFileData: data,
            sourceFileExtension: "epub",
            chapterExtras: chapterExtras,
            extractedImages: extractedImages
        )
    }

    // MARK: - EPUB Rich Helpers

    private static func localTagName(_ element: Element) -> String {
        let name = element.tagName().lowercased()
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }

    private static func parseEPUB2NCXTOC(data: Data, ncxPath: String) -> [String: EPUBTOCEntry] {
        let xml = PureReadTextDecoder.decode(data: data)
        guard let doc = try? SwiftSoup.parse(xml, "", Parser.xmlParser()) else { return [:] }
        let baseDir = (ncxPath as NSString).deletingLastPathComponent
        var result: [String: EPUBTOCEntry] = [:]

        func walkNavPoints(_ points: [Element], depth: Int) -> Set<String> {
            var subtreePaths: Set<String> = []
            for point in points {
                let directChildren = point.children().array()
                let labelText = directChildren
                    .first(where: { localTagName($0) == "navlabel" })
                    .flatMap { navLabel -> String? in
                        let textNode = navLabel.children().array().first(where: { localTagName($0) == "text" }) ?? navLabel
                        let text = (try? textNode.text())?.trimmingCharacters(in: .whitespacesAndNewlines)
                        return (text?.isEmpty == false) ? text : nil
                    }
                let rawSrc = directChildren
                    .first(where: { localTagName($0) == "content" })
                    .flatMap { try? $0.attr("src") } ?? ""
                let resolved = resolveRelativePath(rawSrc, relativeTo: baseDir)
                let childNavPoints = directChildren.filter { localTagName($0) == "navpoint" }
                let childPaths = walkNavPoints(childNavPoints, depth: depth + 1)
                subtreePaths.formUnion(childPaths)

                if !resolved.isEmpty {
                    let key = resolved.lowercased()
                    subtreePaths.insert(key)
                    if let title = labelText, result[key] == nil {
                        let isVolume = childPaths.contains { $0 != key }
                        result[key] = EPUBTOCEntry(
                            title: title,
                            indentLevel: depth,
                            isVolumeContainer: isVolume
                        )
                    }
                }
            }
            return subtreePaths
        }

        let navMap = (try? doc.select("*").array())?.first(where: { localTagName($0) == "navmap" })
        let topPoints = navMap?.children().array().filter { localTagName($0) == "navpoint" } ?? []
        _ = walkNavPoints(topPoints, depth: 0)
        return result
    }

    private static func parseEPUB3NavTOC(data: Data, navPath: String) -> [String: EPUBTOCEntry] {
        let html = PureReadTextDecoder.decode(data: data)
        guard let doc = try? SwiftSoup.parse(html) else { return [:] }
        let baseDir = (navPath as NSString).deletingLastPathComponent
        var result: [String: EPUBTOCEntry] = [:]

        let navElements = (try? doc.select("nav").array()) ?? []
        let tocNav = navElements.first { nav in
            let epubType = ((try? nav.attr("epub:type")) ?? "").lowercased()
            let typeAttr = ((try? nav.attr("type")) ?? "").lowercased()
            let roleAttr = ((try? nav.attr("role")) ?? "").lowercased()
            return epubType.split(whereSeparator: { $0.isWhitespace }).contains("toc")
                || typeAttr.split(whereSeparator: { $0.isWhitespace }).contains("toc")
                || roleAttr == "doc-toc"
        } ?? navElements.first { (try? $0.select("ol").isEmpty()) == false }

        guard let tocNav else { return [:] }

        func walkList(_ list: Element, depth: Int) -> Set<String> {
            var subtreePaths: Set<String> = []
            for li in list.children().array() where localTagName(li) == "li" {
                let directChildren = li.children().array()
                let link = directChildren.first(where: { localTagName($0) == "a" })
                let span = directChildren.first(where: { localTagName($0) == "span" })
                let title = ((try? link?.text()) ?? (try? span?.text()) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let rawHref = (try? link?.attr("href")) ?? ""
                let resolved = resolveRelativePath(rawHref, relativeTo: baseDir)

                let nestedLists = directChildren.filter { localTagName($0) == "ol" || localTagName($0) == "ul" }
                var childPaths: Set<String> = []
                for nested in nestedLists {
                    childPaths.formUnion(walkList(nested, depth: depth + 1))
                }
                subtreePaths.formUnion(childPaths)

                if !resolved.isEmpty {
                    let key = resolved.lowercased()
                    subtreePaths.insert(key)
                    if !title.isEmpty, result[key] == nil {
                        let isVolume = childPaths.contains { $0 != key }
                        result[key] = EPUBTOCEntry(
                            title: title,
                            indentLevel: depth,
                            isVolumeContainer: isVolume
                        )
                    }
                }
            }
            return subtreePaths
        }

        for list in tocNav.children().array() where localTagName(list) == "ol" || localTagName(list) == "ul" {
            _ = walkList(list, depth: 0)
        }
        return result
    }

    private static func isFootnoteContainer(_ element: Element) -> Bool {
        let epubType = ((try? element.attr("epub:type")) ?? "").lowercased()
        let role = ((try? element.attr("role")) ?? "").lowercased()
        let tokens = Set(epubType.split(whereSeparator: { $0.isWhitespace }).map(String.init))
        if tokens.contains("footnote") || tokens.contains("endnote") || tokens.contains("rearnote") || tokens.contains("footnotes") || tokens.contains("endnotes") {
            return true
        }
        if role == "doc-footnote" || role == "doc-endnote" || role == "doc-endnotes" {
            return true
        }
        return false
    }

    private static func hasAncestor(_ element: Element, matching predicate: (Element) -> Bool) -> Bool {
        var current = element.parent()
        while let node = current {
            if predicate(node) { return true }
            current = node.parent()
        }
        return false
    }

    private static func findElementById(_ id: String, in document: Document) -> Element? {
        if let exact = try? document.getElementById(id) {
            return exact
        }
        guard let allWithId = try? document.select("[id]") else { return nil }
        return allWithId.array().first { (try? $0.attr("id")) == id }
    }

    private static func extractCleanFootnoteText(from target: Element) -> String {
        guard let cloned = target.copy() as? Element else {
            return ((try? target.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 移除仅用于返回正文的回链箭头符号
        if let links = try? cloned.select("a").array() {
            for link in links {
                let text = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let role = ((try? link.attr("role")) ?? "").lowercased()
                let cls = ((try? link.className()) ?? "").lowercased()
                if role == "doc-backlink" || cls.contains("backref") || cls.contains("backlink") || ["↩", "↑", "⏎", "↩︎", "⇧"].contains(text) {
                    try? link.remove()
                }
            }
        }
        let raw = ((try? cloned.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func isFootnoteSectionClass(_ element: Element) -> Bool {
        let clsTokens = Set(((try? element.className()) ?? "").lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init))
        return clsTokens.contains("footnotes") || clsTokens.contains("endnotes") || clsTokens.contains("footnote-list")
    }

    private static func extractEPUBFootnotes(
        from document: Document,
        chapterPath: String,
        chapterBaseDir: String,
        archive: PureReadZipArchive,
        externalDocCache: inout [String: Document]
    ) -> [PureReadEPUBFootnote] {
        var footnotes: [PureReadEPUBFootnote] = []
        var consumedLocalNoteElements: [Element] = []

        if let anchors = try? document.select("a").array() {
            for anchor in anchors {
                if hasAncestor(anchor, matching: { isFootnoteContainer($0) || isFootnoteSectionClass($0) }) {
                    continue
                }
                let epubType = ((try? anchor.attr("epub:type")) ?? "").lowercased()
                let role = ((try? anchor.attr("role")) ?? "").lowercased()
                let rawClass = ((try? anchor.className()) ?? "").lowercased()
                let classTokens = Set(rawClass.split(whereSeparator: { $0.isWhitespace }).map(String.init))
                let anchorText = ((try? anchor.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let href = ((try? anchor.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerHref = href.lowercased()

                // 跳过脚注返回正文的回链（如 Pandoc <a href="#fnref1" class="footnote-back">↩︎</a>）
                if role == "doc-backlink"
                    || rawClass.contains("backref")
                    || rawClass.contains("backlink")
                    || rawClass.contains("footnote-back")
                    || lowerHref.contains("#fnref")
                    || lowerHref.contains("#noteref")
                    || ["↩", "↑", "⏎", "↩︎", "⇧"].contains(anchorText) {
                    continue
                }

                let isNoteref = epubType.split(whereSeparator: { $0.isWhitespace }).contains("noteref")
                    || role == "doc-noteref"
                    || classTokens.contains("footnote")
                    || classTokens.contains("noteref")
                    || classTokens.contains("footnote-ref")
                    || classTokens.contains("footnoteref")
                    || lowerHref.contains("#fn")
                    || lowerHref.contains("#note")
                    || lowerHref.contains("#endnote")
                guard isNoteref, let hashIndex = href.firstIndex(of: "#") else { continue }

                let filePart = String(href[..<hashIndex])
                let rawFragment = String(href[href.index(after: hashIndex)...])
                let targetId = rawFragment.removingPercentEncoding ?? rawFragment
                guard !targetId.isEmpty else { continue }

                let targetElement: Element?
                var isLocalTarget = false
                if filePart.isEmpty {
                    targetElement = findElementById(targetId, in: document)
                    isLocalTarget = (targetElement != nil)
                } else {
                    let resolvedTargetPath = resolveRelativePath(filePart, relativeTo: chapterBaseDir)
                    guard !resolvedTargetPath.isEmpty else { continue }
                    if resolvedTargetPath.lowercased() == chapterPath.lowercased() {
                        targetElement = findElementById(targetId, in: document)
                        isLocalTarget = (targetElement != nil)
                    } else {
                        let cacheKey = resolvedTargetPath.lowercased()
                        let externalDoc: Document?
                        if let cached = externalDocCache[cacheKey] {
                            externalDoc = cached
                        } else if let extData = try? archive.data(forPath: resolvedTargetPath) {
                            let extHTML = PureReadTextDecoder.decode(data: extData)
                            let parsedExt = try? SwiftSoup.parse(extHTML)
                            if let parsedExt {
                                externalDocCache[cacheKey] = parsedExt
                            }
                            externalDoc = parsedExt
                        } else {
                            externalDoc = nil
                        }
                        targetElement = externalDoc.flatMap { findElementById(targetId, in: $0) }
                    }
                }

                guard let targetElement else { continue }
                let noteText = extractCleanFootnoteText(from: targetElement)
                guard !noteText.isEmpty else { continue }

                if isLocalTarget {
                    consumedLocalNoteElements.append(targetElement)
                }
                let seq = footnotes.count + 1
                let label = "注\(seq)"
                _ = try? anchor.text("[\(label)]")
                footnotes.append(PureReadEPUBFootnote(id: targetId, label: label, text: noteText))
            }
        }

        // 移除正文内重复的 <aside epub:type="footnote">、Pandoc/Calibre <li id="..."> 等脚注定义块，并清理空父级容器
        var potentialEmptyContainers: [Element] = []
        var seenContainerIds: Set<ObjectIdentifier> = []

        func recordCleanupAncestors(of element: Element) {
            var cur = element.parent()
            while let parent = cur {
                let pTag = localTagName(parent)
                if pTag == "body" || pTag == "html" { break }
                if ["ol", "ul", "section", "div", "aside"].contains(pTag) {
                    if seenContainerIds.insert(ObjectIdentifier(parent)).inserted {
                        potentialEmptyContainers.append(parent)
                    }
                }
                cur = parent.parent()
            }
        }

        if let asides = try? document.select("aside").array() {
            for aside in asides where isFootnoteContainer(aside) {
                recordCleanupAncestors(of: aside)
                try? aside.remove()
            }
        }
        for el in consumedLocalNoteElements {
            let tag = localTagName(el)
            let cls = ((try? el.className()) ?? "").lowercased()
            let shouldRemove = tag == "aside"
                || tag == "li"
                || isFootnoteContainer(el)
                || cls.contains("footnote")
                || cls.contains("endnote")
                || hasAncestor(el, matching: { isFootnoteContainer($0) || isFootnoteSectionClass($0) })
            if shouldRemove {
                recordCleanupAncestors(of: el)
                try? el.remove()
            }
        }
        for container in potentialEmptyContainers {
            let remaining = ((try? container.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let hasMedia = ((try? container.select("img, svg").isEmpty()) == false)
            if remaining.isEmpty && !hasMedia {
                try? container.remove()
            }
        }
        if let sections = try? document.select("section, div, ol, ul").array() {
            for section in sections where isFootnoteContainer(section) || isFootnoteSectionClass(section) {
                let remaining = ((try? section.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let hasMedia = ((try? section.select("img, svg").isEmpty()) == false)
                if remaining.isEmpty && !hasMedia {
                    try? section.remove()
                }
            }
        }

        return footnotes
    }

    private static func sanitizedImageExtension(for path: String, data: Data) -> String {
        let rawExt = (path as NSString).pathExtension.lowercased()
        let allowed: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "bmp"]
        if allowed.contains(rawExt) {
            return rawExt
        }
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xD8 {
            return "jpg"
        }
        if bytes.count >= 3, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 {
            return "gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        return "png"
    }

    private static func sanitizedImageAlt(_ raw: String) -> String {
        raw.replacingOccurrences(of: "|", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractEPUBImages(
        from document: Document,
        chapterBaseDir: String,
        archive: PureReadZipArchive,
        extractedImages: inout [String: Data],
        imagePathToFilename: inout [String: String],
        totalImageBytes: inout Int,
        imageCounter: inout Int
    ) -> [String] {
        var chapterImagePaths: [String] = []

        func registerImage(rawSrc: String) -> String? {
            let resolvedPath = resolveRelativePath(rawSrc, relativeTo: chapterBaseDir)
            guard !resolvedPath.isEmpty else { return nil }
            let key = resolvedPath.lowercased()
            if let existing = imagePathToFilename[key] {
                return existing
            }
            guard let entry = archive.entry(named: resolvedPath) else { return nil }
            if entry.uncompressedSize > UInt32(maxSingleEPUBImageBytes) {
                return nil
            }
            guard let imgData = try? archive.extract(entry, maxBytes: maxSingleEPUBImageBytes),
                  !imgData.isEmpty,
                  imgData.count <= maxSingleEPUBImageBytes,
                  totalImageBytes + imgData.count <= maxTotalEPUBImagesBytes else {
                return nil
            }
            imageCounter += 1
            let ext = sanitizedImageExtension(for: resolvedPath, data: imgData)
            let filename = String(format: "img_%03d.%@", imageCounter, ext)
            extractedImages[filename] = imgData
            imagePathToFilename[key] = filename
            totalImageBytes += imgData.count
            return filename
        }

        func htmlEscapeForInsertion(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }

        func insertTokenBefore(_ element: Element, token: String) {
            let safeToken = htmlEscapeForInsertion(token)
            let inlineBlockParents: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "figcaption"]
            if hasAncestor(element, matching: { inlineBlockParents.contains(localTagName($0)) }) {
                _ = try? element.before(" \(safeToken) ")
            } else {
                _ = try? element.before("<p>\(safeToken)</p>")
            }
        }

        func replaceMediaElement(_ element: Element, token: String) {
            insertTokenBefore(element, token: token)
            try? element.remove()
        }

        // 1. 处理标准 <img>（缺失资产但有 alt 时保留可读降级文本 [插图缺失：alt]）
        if let imgs = try? document.select("img").array() {
            for img in imgs {
                let rawSrc = ((try? img.attr("src")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let src = rawSrc.isEmpty ? (((try? img.attr("data-src")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) : rawSrc
                let rawAlt = ((try? img.attr("alt")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let alt = sanitizedImageAlt(rawAlt.isEmpty ? ((try? img.attr("title")) ?? "") : rawAlt)
                if let filename = registerImage(rawSrc: src) {
                    let token = "[[IMG:\(filename)|\(alt)]]"
                    chapterImagePaths.append(filename)
                    replaceMediaElement(img, token: token)
                } else if !alt.isEmpty {
                    replaceMediaElement(img, token: "[插图缺失：\(alt)]")
                }
            }
        }

        // 2. 处理 <svg><image xlink:href="..." / href="...">
        // 同一 <svg> 内可能包含多张 <image>，先将全部占位符按文档顺序插入 <svg> 之前，循环结束后再一次性移除 <svg>
        var svgsToRemove: [Element] = []
        var scheduledSvgIds: Set<ObjectIdentifier> = []

        if let svgImages = try? document.select("svg image").array() {
            for svgImg in svgImages {
                let xlinkHref = ((try? svgImg.attr("xlink:href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let href = ((try? svgImg.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let srcAttr = ((try? svgImg.attr("src")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let src = !xlinkHref.isEmpty ? xlinkHref : (!href.isEmpty ? href : srcAttr)
                let altAttr = ((try? svgImg.attr("alt")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let ariaLabel = ((try? svgImg.attr("aria-label")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let titleAttr = ((try? svgImg.attr("title")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawAlt = !altAttr.isEmpty ? altAttr : (!ariaLabel.isEmpty ? ariaLabel : titleAttr)
                let alt = sanitizedImageAlt(rawAlt)

                let token: String?
                if let filename = registerImage(rawSrc: src) {
                    chapterImagePaths.append(filename)
                    token = "[[IMG:\(filename)|\(alt)]]"
                } else if !alt.isEmpty {
                    token = "[插图缺失：\(alt)]"
                } else {
                    token = nil
                }
                guard let token else { continue }

                var svgAncestor: Element?
                var cur = svgImg.parent()
                while let node = cur {
                    if localTagName(node) == "svg" {
                        svgAncestor = node
                        break
                    }
                    cur = node.parent()
                }
                if let svg = svgAncestor {
                    insertTokenBefore(svg, token: token)
                    if scheduledSvgIds.insert(ObjectIdentifier(svg)).inserted {
                        svgsToRemove.append(svg)
                    }
                } else {
                    replaceMediaElement(svgImg, token: token)
                }
            }
        }

        for svg in svgsToRemove {
            try? svg.remove()
        }

        return chapterImagePaths
    }

    private static let imgTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:[^\]]+\]\]"#)

    private static func splitParagraphWithImageTokens(_ text: String, inBlockquote: Bool) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        func formatTextPiece(_ piece: String) -> String? {
            let t = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            if inBlockquote {
                return t.hasPrefix("▎") ? t : "▎ " + t
            }
            return t
        }

        guard trimmed.contains("[[IMG:"), let regex = imgTokenRegex else {
            return formatTextPiece(trimmed).map { [$0] } ?? []
        }

        let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
        let matches = regex.matches(in: trimmed, range: nsRange)
        guard !matches.isEmpty else {
            return formatTextPiece(trimmed).map { [$0] } ?? []
        }

        var pieces: [String] = []
        var cursor = trimmed.startIndex
        for match in matches {
            guard let range = Range(match.range, in: trimmed) else { continue }
            if cursor < range.lowerBound {
                if let before = formatTextPiece(String(trimmed[cursor..<range.lowerBound])) {
                    pieces.append(before)
                }
            }
            pieces.append(String(trimmed[range]))
            cursor = range.upperBound
        }
        if cursor < trimmed.endIndex {
            if let after = formatTextPiece(String(trimmed[cursor..<trimmed.endIndex])) {
                pieces.append(after)
            }
        }
        return pieces
    }

    private static func extractEPUBBodyText(from document: Document) -> String {
        let root: Element = document.body() ?? document
        let blockTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6", "p", "li", "blockquote", "figcaption", "div", "pre"]
        let ignoredTags: Set<String> = ["script", "style", "noscript", "head", "title"]

        func hasDescendantBlock(_ element: Element) -> Bool {
            for child in element.children().array() {
                let tag = localTagName(child)
                if ignoredTags.contains(tag) { continue }
                if blockTags.contains(tag) || hasDescendantBlock(child) {
                    return true
                }
            }
            return false
        }

        func extractCodeLanguage(from element: Element) -> String {
            var candidates: [String] = []
            if let cls = try? element.attr("class"), !cls.isEmpty {
                candidates.append(cls)
            }
            if let codeEl = try? element.select("code").first(),
               let cls = try? codeEl.attr("class"), !cls.isEmpty {
                candidates.append(cls)
            }
            for raw in candidates {
                for token in raw.split(whereSeparator: { $0.isWhitespace || $0 == ";" }) {
                    let lower = token.lowercased()
                    for prefix in ["language-", "lang-", "highlight-", "brush:"] {
                        if lower.hasPrefix(prefix) {
                            let val = String(lower.dropFirst(prefix.count))
                                .trimmingCharacters(in: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+#_.-")).inverted)
                            if !val.isEmpty { return val }
                        }
                    }
                }
            }
            return ""
        }

        func extractPreformattedText(from element: Element) -> String {
            var out = ""
            func collect(_ node: Node) {
                if let textNode = node as? TextNode {
                    out.append(textNode.getWholeText())
                } else if let el = node as? Element {
                    let t = localTagName(el)
                    if ignoredTags.contains(t) { return }
                    if t == "br" {
                        out.append("\n")
                        return
                    }
                    for child in el.getChildNodes() {
                        collect(child)
                    }
                    if (t == "div" || t == "p" || t == "li"), !out.hasSuffix("\n") {
                        out.append("\n")
                    }
                }
            }
            collect(element)
            let normalized = out
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\t", with: "  ")
            var lines = normalized.components(separatedBy: "\n")
            while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeFirst()
            }
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeLast()
            }
            // Trim shared common leading indentation so deeply indented HTML <pre> blocks stay readable on mobile.
            let minIndent = lines
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { $0.prefix(while: { $0 == " " }).count }
                .min() ?? 0
            if minIndent > 0 {
                lines = lines.map { line in
                    line.count >= minIndent ? String(line.dropFirst(minIndent)) : line
                }
            }
            return lines.joined(separator: "\n")
        }

        var paragraphs: [String] = []

        func walk(_ element: Element, inBlockquote: Bool) {
            let tag = localTagName(element)
            if ignoredTags.contains(tag) { return }
            if tag == "pre" {
                let codeBody = extractPreformattedText(from: element)
                guard !codeBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                let lang = extractCodeLanguage(from: element)
                paragraphs.append("```\(lang)\n\(codeBody)\n```")
                return
            }
            let nowInBlockquote = inBlockquote || (tag == "blockquote")

            let nestedBlock = hasDescendantBlock(element)
            if blockTags.contains(tag) && !nestedBlock {
                let text = ((try? element.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                paragraphs.append(contentsOf: splitParagraphWithImageTokens(text, inBlockquote: nowInBlockquote))
                return
            }

            // 容器节点（含混合直接文本 + 嵌套块的 div / li / blockquote / body / section 等）：按文档顺序保留直接文本节点与行内文本
            var inlineBuffer = ""
            func flushInlineBuffer() {
                let normalized = inlineBuffer
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                inlineBuffer = ""
                guard !normalized.isEmpty else { return }
                paragraphs.append(contentsOf: splitParagraphWithImageTokens(normalized, inBlockquote: nowInBlockquote))
            }

            for child in element.getChildNodes() {
                if let textNode = child as? TextNode {
                    let whole = textNode.getWholeText()
                    if !whole.isEmpty {
                        inlineBuffer.append(whole)
                    }
                } else if let childEl = child as? Element {
                    let childTag = localTagName(childEl)
                    if ignoredTags.contains(childTag) {
                        continue
                    }
                    if childTag == "br" {
                        flushInlineBuffer()
                        continue
                    }
                    if blockTags.contains(childTag) || hasDescendantBlock(childEl) {
                        flushInlineBuffer()
                        walk(childEl, inBlockquote: nowInBlockquote)
                    } else if let inlineText = try? childEl.text(), !inlineText.isEmpty {
                        inlineBuffer.append(inlineText)
                    }
                }
            }
            flushInlineBuffer()
        }

        walk(root, inBlockquote: false)

        if !paragraphs.isEmpty {
            return paragraphs.joined(separator: "\n\n")
        }
        let fallback = ((try? root.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return splitParagraphWithImageTokens(fallback, inBlockquote: false).joined(separator: "\n\n")
    }

    private static func naiveStripHTMLTags(_ html: String) -> String {
        let withoutScripts = html.replacingOccurrences(
            of: #"(?is)<(script|style|head)[^>]*>.*?</\1>"#,
            with: "\n",
            options: .regularExpression
        )
        let withoutTags = withoutScripts.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: "\n",
            options: .regularExpression
        )
        let lines = withoutTags
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n\n")
    }

    // MARK: - 3. DOCX (ZIP + word/document.xml)

    private static func parseDOCX(data: Data, fallbackTitle: String) throws -> PureReadParsedLocalBook {
        let archive = try PureReadZipArchive(data: data)
        let docData = try archive.data(forPath: "word/document.xml")
        let xml = String(decoding: docData, as: UTF8.self)
        let doc = try SwiftSoup.parse(xml, "", Parser.xmlParser())

        // 1. 解析 `word/_rels/document.xml.rels` 提取内嵌图片映射 (`rId` -> `word/media/...`)
        var relTargetByID: [String: String] = [:]
        if let relData = try? archive.data(forPath: "word/_rels/document.xml.rels"),
           let relDoc = try? SwiftSoup.parse(String(decoding: relData, as: UTF8.self), "", Parser.xmlParser()),
           let relEls = try? relDoc.select("Relationship") {
            for rel in relEls {
                let id = (try? rel.attr("Id")) ?? ""
                let target = (try? rel.attr("Target")) ?? ""
                if !id.isEmpty && !target.isEmpty {
                    relTargetByID[id] = target
                }
            }
        }

        var extractedImages: [String: Data] = [:]
        var totalImageBytes = 0
        func extractMediaIfNeeded(rId: String) -> String? {
            guard let rawTarget = relTargetByID[rId], !rawTarget.isEmpty else { return nil }
            let cleanTarget = rawTarget.hasPrefix("/")
                ? String(rawTarget.dropFirst())
                : (rawTarget.hasPrefix("word/") ? rawTarget : "word/\(rawTarget.replacingOccurrences(of: "../", with: ""))")
            let baseName = (cleanTarget as NSString).lastPathComponent
            let ext = (baseName as NSString).pathExtension.lowercased()
            guard ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic"].contains(ext) else { return nil }
            if extractedImages[baseName] != nil { return baseName }
            guard let imgData = try? archive.data(forPath: cleanTarget),
                  !imgData.isEmpty,
                  imgData.count <= maxSingleEPUBImageBytes,
                  totalImageBytes + imgData.count <= maxTotalEPUBImagesBytes else {
                return nil
            }
            extractedImages[baseName] = imgData
            totalImageBytes += imgData.count
            return baseName
        }

        // 2. 解析 `word/footnotes.xml`（若存在）转换为与 EPUB 统一的内联 `[注N]` 气泡脚注
        var docxFootnotesByID: [String: String] = [:]
        if let fnData = try? archive.data(forPath: "word/footnotes.xml"),
           let fnDoc = try? SwiftSoup.parse(String(decoding: fnData, as: UTF8.self), "", Parser.xmlParser()),
           let fnNodes = try? fnDoc.select("w|footnote, footnote") {
            for fn in fnNodes {
                let fnID = ((try? fn.attr("w:id"))?.isEmpty == false ? (try? fn.attr("w:id")) : (try? fn.attr("id"))) ?? ""
                let fnType = ((try? fn.attr("w:type")) ?? (try? fn.attr("type")) ?? "").lowercased()
                guard !fnID.isEmpty, fnID != "0", fnID != "-1", !fnType.contains("separator") else { continue }
                let text = ((try? fn.select("w|t, t").compactMap { try? $0.text() }.joined()) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    docxFootnotesByID[fnID] = text
                }
            }
        }

        struct DOCXBlock {
            let headingLevel: Int? // 1 or 2 triggers chapter split
            let text: String
            let footnotes: [PureReadEPUBFootnote]
        }

        var blocks: [DOCXBlock] = []
        var noteSeq = 0
        for p in try doc.select("w|p, p") {
            var headingLevel: Int? = nil
            if let styleEl = try? p.select("w|pStyle, pStyle").first() {
                let rawVal = ((try? styleEl.attr("w:val"))?.isEmpty == false ? (try? styleEl.attr("w:val")) : (try? styleEl.attr("val"))) ?? ""
                let lower = rawVal.lowercased()
                if lower == "heading1" || lower == "1" || lower == "标题1" || lower == "heading 1" {
                    headingLevel = 1
                } else if lower == "heading2" || lower == "2" || lower == "标题2" || lower == "heading 2" {
                    headingLevel = 2
                } else if lower.hasPrefix("heading") || lower.hasPrefix("标题") {
                    headingLevel = 3
                }
            }
            if headingLevel == nil, let outEl = try? p.select("w|outlineLvl, outlineLvl").first() {
                let lvlStr = ((try? outEl.attr("w:val"))?.isEmpty == false ? (try? outEl.attr("w:val")) : (try? outEl.attr("val"))) ?? ""
                if let lvl = Int(lvlStr) {
                    headingLevel = min(3, max(1, lvl + 1))
                }
            }

            var blockNotes: [PureReadEPUBFootnote] = []
            var parts: [String] = []
            for node in try p.select("w|t, t, w|footnoteReference, footnoteReference, a|blip, blip, v|imagedata, imagedata") {
                let tag = node.tagName().lowercased()
                if tag.hasSuffix("footnotereference") {
                    let refID = ((try? node.attr("w:id"))?.isEmpty == false ? (try? node.attr("w:id")) : (try? node.attr("id"))) ?? ""
                    if let fnContent = docxFootnotesByID[refID] {
                        noteSeq += 1
                        let label = "注\(noteSeq)"
                        parts.append("[\(label)]")
                        blockNotes.append(PureReadEPUBFootnote(id: "docx-fn-\(noteSeq)", label: label, text: fnContent))
                    }
                } else if tag.hasSuffix("blip") || tag.hasSuffix("imagedata") {
                    let rId = ((try? node.attr("r:embed"))?.isEmpty == false ? (try? node.attr("r:embed")) : nil)
                        ?? ((try? node.attr("r:id"))?.isEmpty == false ? (try? node.attr("r:id")) : nil)
                        ?? ((try? node.attr("embed")) ?? "")
                    if !rId.isEmpty, let mediaName = extractMediaIfNeeded(rId: rId) {
                        parts.append("\n[[IMG:\(mediaName)|]]\n")
                    }
                } else {
                    if let t = try? node.text(), !t.isEmpty {
                        parts.append(t)
                    }
                }
            }
            let joined = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                let formatted = (headingLevel == 3) ? "§ \(joined)" : joined
                blocks.append(DOCXBlock(headingLevel: headingLevel, text: formatted, footnotes: blockNotes))
            }
        }

        guard !blocks.isEmpty else { throw PureReadLocalBookError.emptyContent }

        let h1Blocks = blocks.filter { $0.headingLevel == 1 && !$0.text.hasPrefix("[[IMG:") }.count
        let h2Blocks = blocks.filter { $0.headingLevel == 2 && !$0.text.hasPrefix("[[IMG:") }.count
        let splitHeadingLevel: Int = h1Blocks >= 2 ? 1 : (h2Blocks >= 2 ? 2 : (h1Blocks == 1 ? 1 : 0))

        let bookUrl = "pureread-local://docx/\(UUID().uuidString)"
        var splitChapters: [(title: String, body: String)] = []
        var chapterExtras: [Int: PureReadEPUBChapterExtras] = [:]

        if splitHeadingLevel > 0 {
            var curTitle = fallbackTitle
            var curParas: [String] = []
            var curNotes: [PureReadEPUBFootnote] = []
            for blk in blocks {
                if let lvl = blk.headingLevel, lvl <= splitHeadingLevel, !blk.text.contains("[[IMG:") {
                    if !curParas.isEmpty {
                        let chIdx = splitChapters.count
                        splitChapters.append((curTitle, curParas.joined(separator: "\n\n")))
                        if !curNotes.isEmpty {
                            chapterExtras[chIdx] = PureReadEPUBChapterExtras(footnotes: curNotes)
                        }
                    }
                    curTitle = blk.text
                    curParas = []
                    curNotes = blk.footnotes
                } else {
                    curParas.append(blk.text)
                    curNotes.append(contentsOf: blk.footnotes)
                }
            }
            if !curParas.isEmpty {
                let chIdx = splitChapters.count
                splitChapters.append((curTitle, curParas.joined(separator: "\n\n")))
                if !curNotes.isEmpty {
                    chapterExtras[chIdx] = PureReadEPUBChapterExtras(footnotes: curNotes)
                }
            }
        }

        if splitChapters.isEmpty {
            let fullText = blocks.map(\.text).joined(separator: "\n\n")
            splitChapters = splitTextChapters(from: fullText, fallbackTitle: fallbackTitle)
            let allNotes = blocks.flatMap(\.footnotes)
            if !allNotes.isEmpty {
                for idx in splitChapters.indices {
                    let body = splitChapters[idx].body
                    let matched = allNotes.filter { body.contains("[\($0.label)]") }
                    if !matched.isEmpty {
                        chapterExtras[idx] = PureReadEPUBChapterExtras(footnotes: matched)
                    }
                }
            }
        }

        let totalWords = splitChapters.reduce(0) { $0 + $1.body.count }
        let chapters = splitChapters.enumerated().map { idx, item in
            PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(idx)",
                title: item.title,
                index: idx,
                wordCount: "\(item.body.count) 字",
                isDownloaded: true
            )
        }
        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地 DOCX",
            kind: .localDOCX,
            name: fallbackTitle,
            author: "Word 文档",
            intro: String((splitChapters.first?.body ?? "").prefix(160)),
            wordCount: "\(totalWords) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: splitChapters.map(\.body),
            sourceFileData: data,
            sourceFileExtension: "docx",
            chapterExtras: chapterExtras,
            extractedImages: extractedImages
        )
    }

    // MARK: - 4. CBZ / ZIP 漫画包

    private static let comicImageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "gif"]

    private static func parseComicArchive(data: Data, fallbackTitle: String, ext: String) throws -> PureReadParsedLocalBook {
        let archive = try PureReadZipArchive(data: data)
        let imageEntries = archive.entries
            .filter { entry in
                guard !entry.isDirectory, !entry.path.contains("__MACOSX") else { return false }
                let fileExt = (entry.path as NSString).pathExtension.lowercased()
                return comicImageExts.contains(fileExt)
            }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        guard !imageEntries.isEmpty else {
            throw PureReadLocalBookError.invalidStructure("压缩包中未发现有效漫画图片")
        }

        let bookUrl = "pureread-local://comic/\(UUID().uuidString)"
        var pages: [(name: String, data: Data)] = []
        var chapters: [PureReadChapter] = []

        for (idx, entry) in imageEntries.enumerated() {
            let imgData = try archive.extract(entry)
            let name = String(format: "%05d.%@", idx, (entry.path as NSString).pathExtension.lowercased())
            pages.append((name: name, data: imgData))
            chapters.append(PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#page-\(idx)",
                title: "第 \(idx + 1) 页",
                index: idx,
                isDownloaded: true
            ))
        }

        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地漫画",
            kind: .localComic,
            name: fallbackTitle,
            author: "漫画图包",
            wordCount: "\(pages.count) 页",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: pages.map { "[\($0.name)]" },
            comicPages: pages,
            sourceFileExtension: ext
        )
    }

    private static func parseHTML(data: Data, fallbackTitle: String, ext: String) throws -> PureReadParsedLocalBook {
        let rawHTML = PureReadTextDecoder.decode(data: data)
        var resolvedTitle = fallbackTitle
        let plainText: String
        if let doc = try? SwiftSoup.parse(rawHTML) {
            if let docTitle = try? doc.title().trimmingCharacters(in: .whitespacesAndNewlines),
               !docTitle.isEmpty {
                resolvedTitle = docTitle
            }
            let extracted = extractBlockPreservingHTMLText(from: doc)
            plainText = extracted.isEmpty ? naiveStripHTMLTags(rawHTML) : extracted
        } else {
            plainText = naiveStripHTMLTags(rawHTML)
        }
        guard !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PureReadLocalBookError.emptyContent
        }
        let bookUrl = "pureread-local://html/\(UUID().uuidString)"
        let split = splitTextChapters(from: plainText, fallbackTitle: resolvedTitle)
        let chapters = split.enumerated().map { idx, item in
            PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(idx)",
                title: item.title,
                index: idx,
                wordCount: "\(item.body.count) 字",
                isDownloaded: true
            )
        }
        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地 HTML",
            kind: .localTXT,
            name: resolvedTitle,
            author: "本地书籍",
            intro: String(plainText.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines),
            wordCount: "\(plainText.count) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: split.map(\.body),
            sourceFileExtension: ext
        )
    }

    /// 保留块级元素与显式换行标记（`<p>`, `<div>`, `<br>`, `<h1>`-`<h6>`, `<li>`, `<blockquote>`, `<mbp:pagebreak>`）的 HTML 纯文本提取器。
    private static func extractBlockPreservingHTMLText(from document: Document) -> String {
        let root: Element = document.body() ?? document
        let blockTags: Set<String> = [
            "h1", "h2", "h3", "h4", "h5", "h6",
            "p", "div", "li", "blockquote", "pre",
            "tr", "section", "article", "header", "footer", "figcaption", "dt", "dd"
        ]
        let breakTags: Set<String> = ["br", "hr", "pagebreak"]
        let ignoredTags: Set<String> = ["script", "style", "noscript", "head", "title"]

        var paragraphs: [String] = []
        var inlineBuffer = ""

        func flushInlineBuffer() {
            let normalized = inlineBuffer
                .replacingOccurrences(of: #"[ \t\r\n]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            inlineBuffer = ""
            if !normalized.isEmpty {
                paragraphs.append(normalized)
            }
        }

        func walk(_ node: Node) {
            if let textNode = node as? TextNode {
                let text = textNode.getWholeText()
                if !text.isEmpty {
                    inlineBuffer.append(text)
                }
                return
            }
            guard let el = node as? Element else { return }
            let tag = localTagName(el)
            if ignoredTags.contains(tag) { return }
            if breakTags.contains(tag) {
                flushInlineBuffer()
                return
            }
            if blockTags.contains(tag) {
                flushInlineBuffer()
                for child in el.getChildNodes() {
                    walk(child)
                }
                flushInlineBuffer()
                return
            }
            for child in el.getChildNodes() {
                walk(child)
            }
        }

        for child in root.getChildNodes() {
            walk(child)
        }
        flushInlineBuffer()
        return paragraphs.joined(separator: "\n\n")
    }

    // MARK: - 5. MOBI / AZW3 (PalmDB + PalmDOC LZ77)

    private static func parseMOBI(data: Data, fallbackTitle: String, ext: String) throws -> PureReadParsedLocalBook {
        guard data.count >= 86 else {
            throw PureReadLocalBookError.invalidStructure("MOBI 文件头长度不足")
        }
        let recordCount = Int(readBE16(data, at: 76))
        guard recordCount >= 2, 78 + recordCount * 8 <= data.count else {
            throw PureReadLocalBookError.invalidStructure("MOBI PalmDB 记录表损坏")
        }

        var offsets: [Int] = []
        offsets.reserveCapacity(recordCount)
        for i in 0..<recordCount {
            offsets.append(Int(readBE32(data, at: 78 + i * 8)))
        }

        let rec0Start = offsets[0]
        let rec0End = offsets[1]
        guard rec0Start < rec0End, rec0End <= data.count, rec0End - rec0Start >= 16 else {
            throw PureReadLocalBookError.invalidStructure("MOBI Record 0 无效")
        }

        let compression = readBE16(data, at: rec0Start)
        let encryptionType = readBE16(data, at: rec0Start + 12)
        guard encryptionType == 0 else {
            throw PureReadLocalBookError.invalidStructure("该 MOBI / AZW3 文件受 DRM 加密保护，无法直接导入")
        }
        guard compression == 1 || compression == 2 else {
            if compression == 17480 {
                throw PureReadLocalBookError.invalidStructure("暂不支持 HUFF/CDIC 压缩格式的 MOBI / AZW3 文件，请先转换为 EPUB 或 TXT")
            }
            throw PureReadLocalBookError.invalidStructure("不支持的 MOBI 压缩格式（代码 \(compression)）")
        }

        let textRecordCount = min(Int(readBE16(data, at: rec0Start + 8)), recordCount - 1)
        var title = fallbackTitle
        if rec0End - rec0Start >= 92 {
            let fullNameOffset = Int(readBE32(data, at: rec0Start + 84))
            let fullNameLength = Int(readBE32(data, at: rec0Start + 88))
            if fullNameLength > 0, rec0Start + fullNameOffset + fullNameLength <= rec0End {
                let rawTitle = data.subdata(in: (rec0Start + fullNameOffset)..<(rec0Start + fullNameOffset + fullNameLength))
                let decodedTitle = String(decoding: rawTitle, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !decodedTitle.isEmpty { title = decodedTitle }
            }
        }

        var rawHTMLData = Data()
        for i in 1...max(1, textRecordCount) {
            let start = offsets[i]
            let end = (i + 1 < offsets.count) ? offsets[i + 1] : data.count
            guard start < end, end <= data.count else { continue }
            let slice = data.subdata(in: start..<end)
            if compression == 1 {
                rawHTMLData.append(slice)
            } else {
                rawHTMLData.append(decompressPalmDOC(slice))
            }
        }

        let decodedHTML = PureReadTextDecoder.decode(data: rawHTMLData)
        let plainText: String
        let looksLikeHTML = decodedHTML.range(of: #"<[a-zA-Z!/][^>]*>"#, options: .regularExpression) != nil
        if looksLikeHTML, let doc = try? SwiftSoup.parse(decodedHTML) {
            let extracted = extractBlockPreservingHTMLText(from: doc)
            plainText = extracted.isEmpty ? naiveStripHTMLTags(decodedHTML) : extracted
        } else {
            plainText = decodedHTML
        }
        guard !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PureReadLocalBookError.emptyContent
        }

        let bookUrl = "pureread-local://mobi/\(UUID().uuidString)"
        let split = splitTextChapters(from: plainText, fallbackTitle: title)
        let chapters = split.enumerated().map { idx, item in
            PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(idx)",
                title: item.title,
                index: idx,
                wordCount: "\(item.body.count) 字",
                isDownloaded: true
            )
        }
        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地 MOBI",
            kind: .localMOBI,
            name: title,
            author: "电子书",
            intro: String(plainText.prefix(160)),
            wordCount: "\(plainText.count) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: split.map(\.body),
            sourceFileExtension: ext
        )
    }

    /// PalmDOC LZ77 解压缩算法。
    private static func decompressPalmDOC(_ input: Data) -> Data {
        var out = Data()
        out.reserveCapacity(input.count * 2)
        let bytes = [UInt8](input)
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            i += 1
            if c == 0x00 || (c >= 0x09 && c <= 0x7F) {
                out.append(c)
            } else if c >= 0x01 && c <= 0x08 {
                let count = Int(c)
                let end = min(bytes.count, i + count)
                out.append(contentsOf: bytes[i..<end])
                i = end
            } else if c >= 0x80 && c <= 0xBF {
                guard i < bytes.count else { break }
                let next = bytes[i]
                i += 1
                let pair = (UInt16(c) << 8) | UInt16(next)
                let distance = Int((pair >> 3) & 0x07FF)
                let length = Int(pair & 0x0007) + 3
                if distance > 0 && distance <= out.count {
                    for _ in 0..<length {
                        let idx = out.count - distance
                        out.append(out[idx])
                    }
                }
            } else {
                out.append(0x20)
                out.append(c ^ 0x80)
            }
        }
        return out
    }

    // MARK: - 6. PDF (Apple PDFKit)

    private static func parsePDF(data: Data, fallbackTitle: String) throws -> PureReadParsedLocalBook {
        #if canImport(PDFKit)
        guard let doc = PDFDocument(data: data), doc.pageCount > 0 else {
            throw PureReadLocalBookError.invalidStructure("无法读取 PDF 文档")
        }
        let attrs = doc.documentAttributes
        let title = (attrs?[PDFDocumentAttribute.titleAttribute] as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? fallbackTitle
        let author = (attrs?[PDFDocumentAttribute.authorAttribute] as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? "PDF 文档"

        let bookUrl = "pureread-local://pdf/\(UUID().uuidString)"
        var chapters: [PureReadChapter] = []
        var bodies: [String] = []
        for idx in 0..<doc.pageCount {
            let text = doc.page(at: idx)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            chapters.append(PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#page-\(idx)",
                title: "第 \(idx + 1) 页",
                index: idx,
                wordCount: text.isEmpty ? "扫描页（支持 OCR）" : "\(text.count) 字",
                isDownloaded: true
            ))
            bodies.append(text)
        }
        let book = PureReadBook(
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            origin: "local",
            originName: "本地 PDF",
            kind: .localPDF,
            name: title,
            author: author,
            wordCount: "\(doc.pageCount) 页",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: bodies,
            sourceFileData: data,
            sourceFileExtension: "pdf"
        )
        #else
        throw PureReadLocalBookError.unsupportedFormat("pdf")
        #endif
    }

    private static func readBE16(_ data: Data, at offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readBE32(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }
}
