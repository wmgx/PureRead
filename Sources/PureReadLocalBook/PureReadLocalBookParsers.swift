import Foundation
import PureReadFoundation
import PureReadModels
import SwiftSoup
#if canImport(PDFKit)
import PDFKit
#endif

/// 多格式本地书解析结果。
public struct PureReadParsedLocalBook: Sendable {
    public let book: PureReadBook
    public let chapters: [PureReadChapter]
    public let chapterBodies: [String]
    /// 原始文件或媒体资产（如 PDF 副本路径、漫画页图片数据等）。
    public let comicPages: [(name: String, data: Data)]
    public let sourceFileData: Data?
    public let sourceFileExtension: String

    public init(
        book: PureReadBook,
        chapters: [PureReadChapter],
        chapterBodies: [String],
        comicPages: [(name: String, data: Data)] = [],
        sourceFileData: Data? = nil,
        sourceFileExtension: String = "txt"
    ) {
        self.book = book
        self.chapters = chapters
        self.chapterBodies = chapterBodies
        self.comicPages = comicPages
        self.sourceFileData = sourceFileData
        self.sourceFileExtension = sourceFileExtension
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

/// 独立自研、0%-GPL 的多格式本地书解析引擎：
/// 支持 `TXT / MD / EPUB / DOCX / CBZ(漫画) / MOBI(AZW3) / PDF`。
public enum PureReadMultiFormatParser {
    public static let supportedExtensions: Set<String> = [
        "txt", "md", "markdown", "epub", "docx", "cbz", "zip", "mobi", "azw3", "prc", "pdf"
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
        case "txt", "md", "markdown":
            return try parsePlainText(data: data, fallbackTitle: fileName, ext: ext)
        case "epub":
            return try parseEPUB(data: data, fallbackTitle: fileName)
        case "docx":
            return try parseDOCX(data: data, fallbackTitle: fileName)
        case "cbz", "zip":
            return try parseComicArchive(data: data, fallbackTitle: fileName, ext: ext)
        case "mobi", "azw3", "prc":
            return try parseMOBI(data: data, fallbackTitle: fileName, ext: ext)
        case "pdf":
            return try parsePDF(data: data, fallbackTitle: fileName)
        default:
            throw PureReadLocalBookError.unsupportedFormat(ext)
        }
    }

    // MARK: - 1. TXT / Markdown 智能分章

    private static let headingRegex = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:第[零〇一二三四五六七八九十百千万0-9]+[章节卷回部篇节集][^\n]{0,40}|Chapter\s+\d+[^\n]{0,40}|#{1,3}\s+[^\n]{1,60})\s*$"#,
        options: [.caseInsensitive]
    )

    public static func splitTextChapters(from text: String, fallbackTitle: String) -> [(title: String, body: String)] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard let regex = headingRegex else { return [(fallbackTitle, normalized)] }
        let nsRange = NSRange(normalized.startIndex..., in: normalized)
        let matches = regex.matches(in: normalized, range: nsRange)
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

    // MARK: - 2. EPUB (ZIP + container.xml + OPF + Spine + XHTML)

    private static func parseEPUB(data: Data, fallbackTitle: String) throws -> PureReadParsedLocalBook {
        let archive = try PureReadZipArchive(data: data)
        let containerData = try archive.data(forPath: "META-INF/container.xml")
        let containerHTML = String(decoding: containerData, as: UTF8.self)
        let containerDoc = try SwiftSoup.parse(containerHTML, "", Parser.xmlParser())
        guard let opfPath = try containerDoc.select("rootfile").first()?.attr("full-path"), !opfPath.isEmpty else {
            throw PureReadLocalBookError.invalidStructure("EPUB 缺少 OPF 入口")
        }

        let opfData = try archive.data(forPath: opfPath)
        let opfXML = String(decoding: opfData, as: UTF8.self)
        let opfDoc = try SwiftSoup.parse(opfXML, "", Parser.xmlParser())
        let opfBaseDir = (opfPath as NSString).deletingLastPathComponent

        let title = (try? opfDoc.select("title, dc|title").first()?.text())
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        let author = (try? opfDoc.select("creator, dc|creator").first()?.text())
            .flatMap { $0.isEmpty ? nil : $0 } ?? "EPUB 作者"
        let intro = try? opfDoc.select("description, dc|description").first()?.text()

        var manifest: [String: String] = [:]
        for item in try opfDoc.select("manifest > item") {
            let id = try item.attr("id")
            let href = try item.attr("href")
            if !id.isEmpty && !href.isEmpty {
                manifest[id] = href
            }
        }

        let spineIds = try opfDoc.select("spine > itemref").compactMap { el -> String? in
            let idref = try el.attr("idref")
            return idref.isEmpty ? nil : idref
        }

        let bookUrl = "pureread-local://epub/\(UUID().uuidString)"
        var chapters: [PureReadChapter] = []
        var bodies: [String] = []

        for idref in spineIds {
            guard let relHref = manifest[idref] else { continue }
            let cleanHref = relHref.components(separatedBy: "#").first ?? relHref
            let decodedHref = cleanHref.removingPercentEncoding ?? cleanHref
            let entryPath = opfBaseDir.isEmpty ? decodedHref : "\(opfBaseDir)/\(decodedHref)"
            guard let htmlData = try? archive.data(forPath: entryPath) else { continue }
            let html = PureReadTextDecoder.decode(data: htmlData)
            let parsed = try SwiftSoup.parse(html)
            let chapterTitle = (try? parsed.select("h1, h2, h3, title").first()?.text())
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                ?? "第 \(chapters.count + 1) 节"

            // 按块级元素提取干净段落
            let blockElements = try parsed.select("p, h1, h2, h3, h4, li, blockquote, div")
            var paragraphs: [String] = []
            for el in blockElements {
                if el.tagName() == "div", (try? el.select("p, div").size()) ?? 0 > 1 { continue }
                let text = (try? el.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty { paragraphs.append(text) }
            }
            let body: String
            if !paragraphs.isEmpty {
                body = paragraphs.joined(separator: "\n\n")
            } else {
                body = (try? parsed.body()?.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            guard !body.isEmpty else { continue }

            let idx = chapters.count
            chapters.append(PureReadChapter(
                bookUrl: bookUrl,
                url: "\(bookUrl)#\(idx)",
                title: chapterTitle,
                index: idx,
                wordCount: "\(body.count) 字",
                isDownloaded: true
            ))
            bodies.append(body)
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
            sourceFileExtension: "epub"
        )
    }

    // MARK: - 3. DOCX (ZIP + word/document.xml)

    private static func parseDOCX(data: Data, fallbackTitle: String) throws -> PureReadParsedLocalBook {
        let archive = try PureReadZipArchive(data: data)
        let docData = try archive.data(forPath: "word/document.xml")
        let xml = String(decoding: docData, as: UTF8.self)
        let doc = try SwiftSoup.parse(xml, "", Parser.xmlParser())

        var paragraphs: [String] = []
        for p in try doc.select("w|p, p") {
            let runs = try p.select("w|t, t").compactMap { try? $0.text() }
            let line = runs.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { paragraphs.append(line) }
        }
        let fullText = paragraphs.joined(separator: "\n\n")
        guard !fullText.isEmpty else { throw PureReadLocalBookError.emptyContent }

        let bookUrl = "pureread-local://docx/\(UUID().uuidString)"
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
            originName: "本地 DOCX",
            kind: .localDOCX,
            name: fallbackTitle,
            author: "Word 文档",
            intro: String(fullText.prefix(160)),
            wordCount: "\(fullText.count) 字",
            latestChapterTitle: chapters.last?.title,
            totalChapters: chapters.count
        )
        return PureReadParsedLocalBook(
            book: book,
            chapters: chapters,
            chapterBodies: split.map(\.body),
            sourceFileExtension: "docx"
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
            } else if compression == 2 {
                rawHTMLData.append(decompressPalmDOC(slice))
            } else {
                rawHTMLData.append(slice)
            }
        }

        let decodedHTML = PureReadTextDecoder.decode(data: rawHTMLData)
        let plainText: String
        if let doc = try? SwiftSoup.parse(decodedHTML), let text = try? doc.body()?.text(), !text.isEmpty {
            plainText = text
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
