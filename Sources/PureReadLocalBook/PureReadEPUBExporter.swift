import Foundation
import PureReadModels

/// 标准 EPUB 3 与纯文本 TXT 导出器：
/// - 严格遵循 EPUB 3 OCF 规范：`mimetype` 作为第 0 个未压缩条目写入，随后压缩写入容器、OPF、EPUB 3 Nav、EPUB 2 NCX、CSS、封面与各章节 XHTML；
/// - 全部书名、作者、简介、章节标题与正文均执行完整 XML 转义并剔除非法控制字符，确保任意特殊字符无损往返。
public enum PureReadBookExporter {
    public struct ChapterPayload: Sendable, Hashable {
        public let title: String
        public let body: String
        public let isVolume: Bool

        public init(title: String, body: String, isVolume: Bool = false) {
            self.title = title
            self.body = body
            self.isVolume = isVolume
        }
    }

    public static func exportEPUB(
        book: PureReadBook,
        chapters: [ChapterPayload],
        coverImageData: Data? = nil
    ) throws -> Data {
        guard !chapters.isEmpty else {
            throw PureReadLocalBookError.emptyContent
        }

        let bookUUID = "urn:uuid:\(UUID().uuidString.lowercased())"
        let trimmedName = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedName.isEmpty ? "未命名书籍" : trimmedName
        let trimmedAuthor = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = trimmedAuthor.isEmpty ? "佚名" : trimmedAuthor
        let trimmedIntro = book.intro?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCover = (coverImageData?.isEmpty == false)
        let modifiedTimestamp = iso8601Timestamp(Date())

        var files: [(path: String, data: Data, compress: Bool)] = []
        files.reserveCapacity(chapters.count + 8)

        // 1. OCF 规范要求 mimetype 作为首个条目且不压缩
        files.append((
            path: "mimetype",
            data: Data("application/epub+zip".utf8),
            compress: false
        ))

        // 2. META-INF/container.xml
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        files.append((
            path: "META-INF/container.xml",
            data: Data(containerXML.utf8),
            compress: true
        ))

        // 3. OEBPS/style.css
        let css = """
        body {
            font-family: -apple-system, "PingFang SC", "Noto Serif CJK SC", serif;
            line-height: 1.8;
            margin: 1em 1.2em;
        }
        h1.chapter-title, h1.volume-title {
            font-size: 1.35em;
            font-weight: 600;
            margin: 0.8em 0 1em 0;
        }
        p {
            text-indent: 2em;
            margin: 0.55em 0;
        }
        blockquote {
            margin: 0.8em 1em;
            padding: 0.4em 0.9em;
            border-left: 3px solid #999;
            color: #555;
        }
        blockquote p {
            text-indent: 0;
            margin: 0.35em 0;
        }
        """
        files.append((
            path: "OEBPS/style.css",
            data: Data(css.utf8),
            compress: true
        ))

        // 4. 可选封面（按实际检测到的媒体类型匹配扩展名：cover.png / cover.webp / cover.jpg）
        let coverMediaType = coverImageData.map(detectImageMediaType) ?? "image/jpeg"
        let coverHref = coverFilename(for: coverMediaType)
        if let coverImageData, !coverImageData.isEmpty {
            files.append((
                path: "OEBPS/\(coverHref)",
                data: coverImageData,
                compress: true
            ))
        }

        // 5. 各章节 XHTML（OEBPS/ch_0001.xhtml ...）
        var chapterRefs: [(id: String, href: String, title: String, isVolume: Bool)] = []
        chapterRefs.reserveCapacity(chapters.count)

        for (index, chapter) in chapters.enumerated() {
            let id = String(format: "ch_%04d", index + 1)
            let href = "\(id).xhtml"
            let rawTitle = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeTitle = rawTitle.isEmpty ? "第 \(index + 1) 章" : rawTitle
            chapterRefs.append((id: id, href: href, title: safeTitle, isVolume: chapter.isVolume))

            let xhtml = buildChapterXHTML(
                title: safeTitle,
                body: chapter.body,
                isVolume: chapter.isVolume
            )
            files.append((
                path: "OEBPS/\(href)",
                data: Data(xhtml.utf8),
                compress: true
            ))
        }

        // 6. OEBPS/nav.xhtml (EPUB 3 Navigation Document)
        let navXHTML = buildNavXHTML(bookTitle: title, chapters: chapterRefs)
        files.append((
            path: "OEBPS/nav.xhtml",
            data: Data(navXHTML.utf8),
            compress: true
        ))

        // 7. OEBPS/toc.ncx (EPUB 2 NCX 兼容目录)
        let tocNCX = buildTOCNCX(bookUUID: bookUUID, bookTitle: title, chapters: chapterRefs)
        files.append((
            path: "OEBPS/toc.ncx",
            data: Data(tocNCX.utf8),
            compress: true
        ))

        // 8. OEBPS/content.opf
        let contentOPF = buildContentOPF(
            bookUUID: bookUUID,
            title: title,
            author: author,
            intro: trimmedIntro,
            modifiedTimestamp: modifiedTimestamp,
            hasCover: hasCover,
            coverHref: coverHref,
            coverMediaType: coverMediaType,
            chapters: chapterRefs
        )
        files.append((
            path: "OEBPS/content.opf",
            data: Data(contentOPF.utf8),
            compress: true
        ))

        return try PureReadZipArchive.createArchive(files: files)
    }

    public static func exportTXT(book: PureReadBook, chapters: [ChapterPayload]) -> Data {
        let trimmedName = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedName.isEmpty ? "未命名书籍" : trimmedName
        let trimmedAuthor = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = trimmedAuthor.isEmpty ? "佚名" : trimmedAuthor

        var lines: [String] = []
        lines.append("《\(title)》")
        lines.append("作者：\(author)")
        if let intro = book.intro?.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
            lines.append("简介：\(intro)")
        }
        lines.append(String(repeating: "=", count: 32))

        for (index, chapter) in chapters.enumerated() {
            let rawTitle = sanitizeInternalImageTokens(chapter.title).trimmingCharacters(in: .whitespacesAndNewlines)
            let safeTitle = rawTitle.isEmpty ? "第 \(index + 1) 章" : rawTitle
            let normalizedBody = sanitizeInternalImageTokens(chapter.body)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            lines.append("")
            if chapter.isVolume {
                lines.append("【\(safeTitle)】")
                if !normalizedBody.isEmpty {
                    lines.append(normalizedBody)
                }
            } else {
                lines.append(safeTitle)
                if !normalizedBody.isEmpty {
                    lines.append("")
                    lines.append(normalizedBody)
                }
            }
        }

        let text = lines.joined(separator: "\n") + "\n"
        return Data(text.utf8)
    }

    // MARK: - XML / XHTML Builders

    private static func buildChapterXHTML(title: String, body: String, isVolume: Bool) -> String {
        let escapedTitle = xmlEscape(sanitizeInternalImageTokens(title))
        let headingClass = isVolume ? "volume-title" : "chapter-title"
        let normalized = sanitizeInternalImageTokens(body)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var bodyNodes: [String] = []
        bodyNodes.append("  <h1 class=\"\(headingClass)\">\(escapedTitle)</h1>")

        let rawLines = normalized.components(separatedBy: "\n")
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("▎") {
                let quoteText = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                bodyNodes.append("  <blockquote><p>\(xmlEscape(quoteText))</p></blockquote>")
            } else {
                bodyNodes.append("  <p>\(xmlEscape(trimmed))</p>")
            }
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN" lang="zh-CN">
        <head>
          <meta charset="UTF-8"/>
          <title>\(escapedTitle)</title>
          <link rel="stylesheet" type="text/css" href="style.css"/>
        </head>
        <body>
        \(bodyNodes.joined(separator: "\n"))
        </body>
        </html>
        """
    }

    private static func buildNavXHTML(
        bookTitle: String,
        chapters: [(id: String, href: String, title: String, isVolume: Bool)]
    ) -> String {
        let escapedBookTitle = xmlEscape(bookTitle)
        var listItems: [String] = []
        var i = 0
        while i < chapters.count {
            let item = chapters[i]
            if item.isVolume {
                var subItems: [String] = []
                var j = i + 1
                while j < chapters.count && !chapters[j].isVolume {
                    let sub = chapters[j]
                    subItems.append("          <li><a href=\"\(sub.href)\">\(xmlEscape(sub.title))</a></li>")
                    j += 1
                }
                if subItems.isEmpty {
                    listItems.append("      <li><a href=\"\(item.href)\">\(xmlEscape(item.title))</a></li>")
                } else {
                    listItems.append("""
                          <li>
                            <a href="\(item.href)">\(xmlEscape(item.title))</a>
                            <ol>
                    \(subItems.joined(separator: "\n"))
                            </ol>
                          </li>
                    """)
                }
                i = j
            } else {
                listItems.append("      <li><a href=\"\(item.href)\">\(xmlEscape(item.title))</a></li>")
                i += 1
            }
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN">
        <head>
          <meta charset="UTF-8"/>
          <title>\(escapedBookTitle) - 目录</title>
          <link rel="stylesheet" type="text/css" href="style.css"/>
        </head>
        <body>
          <nav epub:type="toc" id="toc">
            <h1>目录</h1>
            <ol>
        \(listItems.joined(separator: "\n"))
            </ol>
          </nav>
        </body>
        </html>
        """
    }

    private static func buildTOCNCX(
        bookUUID: String,
        bookTitle: String,
        chapters: [(id: String, href: String, title: String, isVolume: Bool)]
    ) -> String {
        let escapedBookTitle = xmlEscape(bookTitle)
        let hasVolumes = chapters.contains(where: \.isVolume)
        var navPoints: [String] = []
        var playOrder = 0
        var i = 0
        while i < chapters.count {
            let item = chapters[i]
            playOrder += 1
            if item.isVolume {
                let volOrder = playOrder
                var childPoints: [String] = []
                var j = i + 1
                while j < chapters.count && !chapters[j].isVolume {
                    let sub = chapters[j]
                    playOrder += 1
                    childPoints.append("""
                          <navPoint id="nav-\(sub.id)" playOrder="\(playOrder)">
                            <navLabel><text>\(xmlEscape(sub.title))</text></navLabel>
                            <content src="\(sub.href)"/>
                          </navPoint>
                    """)
                    j += 1
                }
                if childPoints.isEmpty {
                    navPoints.append("""
                        <navPoint id="nav-\(item.id)" playOrder="\(volOrder)">
                          <navLabel><text>\(xmlEscape(item.title))</text></navLabel>
                          <content src="\(item.href)"/>
                        </navPoint>
                    """)
                } else {
                    navPoints.append("""
                        <navPoint id="nav-\(item.id)" playOrder="\(volOrder)">
                          <navLabel><text>\(xmlEscape(item.title))</text></navLabel>
                          <content src="\(item.href)"/>
                    \(childPoints.joined(separator: "\n"))
                        </navPoint>
                    """)
                }
                i = j
            } else {
                navPoints.append("""
                    <navPoint id="nav-\(item.id)" playOrder="\(playOrder)">
                      <navLabel><text>\(xmlEscape(item.title))</text></navLabel>
                      <content src="\(item.href)"/>
                    </navPoint>
                """)
                i += 1
            }
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head>
            <meta name="dtb:uid" content="\(xmlEscape(bookUUID))"/>
            <meta name="dtb:depth" content="\(hasVolumes ? 2 : 1)"/>
            <meta name="dtb:totalPageCount" content="0"/>
            <meta name="dtb:maxPageNumber" content="0"/>
          </head>
          <docTitle><text>\(escapedBookTitle)</text></docTitle>
          <navMap>
        \(navPoints.joined(separator: "\n"))
          </navMap>
        </ncx>
        """
    }

    private static func buildContentOPF(
        bookUUID: String,
        title: String,
        author: String,
        intro: String?,
        modifiedTimestamp: String,
        hasCover: Bool,
        coverHref: String,
        coverMediaType: String,
        chapters: [(id: String, href: String, title: String, isVolume: Bool)]
    ) -> String {
        var metaLines: [String] = [
            "    <dc:identifier id=\"BookId\">\(xmlEscape(bookUUID))</dc:identifier>",
            "    <dc:title>\(xmlEscape(title))</dc:title>",
            "    <dc:creator>\(xmlEscape(author))</dc:creator>",
            "    <dc:language>zh-CN</dc:language>",
            "    <meta property=\"dcterms:modified\">\(modifiedTimestamp)</meta>"
        ]
        if let intro, !intro.isEmpty {
            metaLines.append("    <dc:description>\(xmlEscape(intro))</dc:description>")
        }
        if hasCover {
            metaLines.append("    <meta name=\"cover\" content=\"cover-image\"/>")
        }

        var manifestLines: [String] = [
            "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
            "    <item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>",
            "    <item id=\"style\" href=\"style.css\" media-type=\"text/css\"/>"
        ]
        if hasCover {
            manifestLines.append("    <item id=\"cover-image\" href=\"\(coverHref)\" media-type=\"\(coverMediaType)\" properties=\"cover-image\"/>")
        }
        for ch in chapters {
            manifestLines.append("    <item id=\"\(ch.id)\" href=\"\(ch.href)\" media-type=\"application/xhtml+xml\"/>")
        }

        let spineLines = chapters.map { "    <itemref idref=\"\($0.id)\"/>" }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        \(metaLines.joined(separator: "\n"))
          </metadata>
          <manifest>
        \(manifestLines.joined(separator: "\n"))
          </manifest>
          <spine toc="ncx">
        \(spineLines.joined(separator: "\n"))
          </spine>
        </package>
        """
    }

    private static func xmlEscape(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.count + 16)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // 过滤 XML 1.0 非法控制字符，保留 Tab/LF/CR
            if (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D) || v == 0xFFFE || v == 0xFFFF {
                continue
            }
            switch scalar {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&apos;")
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static let internalImageTokenRegex = try? NSRegularExpression(pattern: #"\[\[IMG:([^\]]*)\]\]"#)

    private static func sanitizeInternalImageTokens(_ text: String) -> String {
        guard text.contains("[[IMG:"), let regex = internalImageTokenRegex else {
            return text
        }
        let nsRange = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else { return text }

        var result = String()
        result.reserveCapacity(text.count)
        var cursor = text.startIndex
        for match in matches {
            guard let fullRange = Range(match.range, in: text) else { continue }
            result.append(contentsOf: text[cursor..<fullRange.lowerBound])
            let payload: String
            if match.numberOfRanges > 1, let innerRange = Range(match.range(at: 1), in: text) {
                payload = String(text[innerRange])
            } else {
                payload = ""
            }
            let alt: String
            if let pipeIdx = payload.firstIndex(of: "|") {
                alt = String(payload[payload.index(after: pipeIdx)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                alt = ""
            }
            if alt.isEmpty {
                result.append("[插图]")
            } else {
                result.append("[插图：\(alt)]")
            }
            cursor = fullRange.upperBound
        }
        result.append(contentsOf: text[cursor..<text.endIndex])
        return result
    }

    private static func detectImageMediaType(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "image/png"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        return "image/jpeg"
    }

    private static func coverFilename(for mediaType: String) -> String {
        switch mediaType {
        case "image/png":
            return "cover.png"
        case "image/webp":
            return "cover.webp"
        default:
            return "cover.jpg"
        }
    }

    private static func iso8601Timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
