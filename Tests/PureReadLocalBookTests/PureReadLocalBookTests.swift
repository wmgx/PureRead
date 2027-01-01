import Foundation
import XCTest
@testable import PureReadLocalBook

final class PureReadLocalBookTests: XCTestCase {
    func testZipRoundTripAndEPUBParsing() throws {
        // 构造一个最小合法 EPUB（container.xml + content.opf + ch1.xhtml）
        let containerXML = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opfXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>山海经测试卷</dc:title>
            <dc:creator>无名氏</dc:creator>
          </metadata>
          <manifest>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
          </spine>
        </package>
        """
        let ch1XHTML = """
        <html><head><title>南山经</title></head>
        <body><h1>南山经</h1><p>南山经之首曰鹊山。</p><p>其首曰招摇之山，临于西海之上。</p></body></html>
        """

        let epubData = try PureReadZipArchive.createArchive(files: [
            ("META-INF/container.xml", Data(containerXML.utf8)),
            ("OEBPS/content.opf", Data(opfXML.utf8)),
            ("OEBPS/ch1.xhtml", Data(ch1XHTML.utf8))
        ])

        let parsed = try PureReadMultiFormatParser.parse(data: epubData, fileName: "fallback", fileExtension: "epub")
        XCTAssertEqual(parsed.book.kind, .localEPUB)
        XCTAssertEqual(parsed.book.name, "山海经测试卷")
        XCTAssertEqual(parsed.book.author, "无名氏")
        XCTAssertEqual(parsed.chapters.count, 1)
        XCTAssertEqual(parsed.chapters[0].title, "南山经")
        XCTAssertTrue(parsed.chapterBodies[0].contains("招摇之山"))
    }

    func testDOCXAndCBZParsing() throws {
        let docXML = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:r><w:t>第一章 启程</w:t></w:r></w:p>
            <w:p><w:r><w:t>晨光微露，山路蜿蜒。</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """
        let docxData = try PureReadZipArchive.createArchive(files: [
            ("word/document.xml", Data(docXML.utf8))
        ])
        let parsedDocx = try PureReadMultiFormatParser.parse(data: docxData, fileName: "游记", fileExtension: "docx")
        XCTAssertEqual(parsedDocx.book.kind, .localDOCX)
        XCTAssertEqual(parsedDocx.chapters.count, 1)
        XCTAssertTrue(parsedDocx.chapterBodies[0].contains("晨光微露"))

        let cbzData = try PureReadZipArchive.createArchive(files: [
            ("page_10.jpg", Data([0xFF, 0xD8, 0xFF, 0xD9])),
            ("page_2.jpg", Data([0xFF, 0xD8, 0xFF, 0xD9]))
        ], compress: false)
        let parsedComic = try PureReadMultiFormatParser.parse(data: cbzData, fileName: "测试漫画", fileExtension: "cbz")
        XCTAssertEqual(parsedComic.book.kind, .localComic)
        XCTAssertEqual(parsedComic.comicPages.count, 2)
        XCTAssertEqual(parsedComic.chapters.count, 2)
    }

    func testZipArchiveRejectsZipBombAndPathTraversal() throws {
        let bigZero = Data(repeating: 0, count: 64 * 1024)
        let zipData = try PureReadZipArchive.createArchive(files: [("bomb.txt", bigZero)], compress: true)
        let archive = try PureReadZipArchive(data: zipData)
        XCTAssertThrowsError(try archive.extract(archive.entries[0], maxBytes: 1024)) { err in
            guard case PureReadZipError.decompressionLimitExceeded = err else {
                XCTFail("Expected decompressionLimitExceeded, got \(err)")
                return
            }
        }

        let evilZip = try PureReadZipArchive.createArchive(files: [("../evil.txt", Data("x".utf8))], compress: false)
        let evilArchive = try PureReadZipArchive(data: evilZip)
        XCTAssertThrowsError(try evilArchive.extract(evilArchive.entries[0])) { err in
            guard case PureReadZipError.unsafeEntryPath = err else {
                XCTFail("Expected unsafeEntryPath, got \(err)")
                return
            }
        }
    }

    func testRealSystemZipContainingTXTAndNestedBooksImportsCleanly() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadZipTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let subDir = tmpDir.appendingPathComponent("合集", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let novelText = """
        第一章 青山初雪
        清晨薄雾散去，山间小径泛起微光。

        第二章 云川夜渡
        渡口灯火摇曳，一叶轻舟顺流而下。
        """
        let txtURL = subDir.appendingPathComponent("青山行记.txt")
        try Data(novelText.utf8).write(to: txtURL)

        let zipURL = tmpDir.appendingPathComponent("测试小说合集.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = tmpDir
        proc.arguments = ["-rq", zipURL.path, "合集"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let zipData = try Data(contentsOf: zipURL)
        let bundle = try PureReadMultiFormatParser.parseArchiveBundle(data: zipData, fallbackTitle: "测试小说合集")
        XCTAssertEqual(bundle.count, 1)
        XCTAssertEqual(bundle[0].book.name, "青山行记")
        XCTAssertEqual(bundle[0].chapters.count, 2)
        XCTAssertTrue(bundle[0].chapterBodies[1].contains("一叶轻舟"))
    }

    func testSplitChapterTXTArchiveMergesNaturallyIntoSingleBook() throws {
        let zipData = try PureReadZipArchive.createArchive(files: [
            ("02_第二回.txt", Data("第二回正文内容。".utf8)),
            ("01_第一回.txt", Data("第一回正文内容。".utf8)),
            ("03_第三回.txt", Data("第三回正文内容。".utf8))
        ])
        let bundle = try PureReadMultiFormatParser.parseArchiveBundle(data: zipData, fallbackTitle: "分章打包小说")
        XCTAssertEqual(bundle.count, 1)
        XCTAssertEqual(bundle[0].book.name, "分章打包小说")
        XCTAssertEqual(bundle[0].chapters.count, 3)
        XCTAssertEqual(bundle[0].chapters[0].title, "01_第一回")
        XCTAssertEqual(bundle[0].chapters[2].title, "03_第三回")
    }

    func testGBKChineseFilenameDecodingInZipArchive() throws {
        // 构造一个 flags=0（非 UTF-8 标志）且文件名使用 GB18030 编码的真实 Windows 风格 ZIP
        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        let nameData = try XCTUnwrap("中文小说.txt".data(using: gbEncoding))
        let body = Data("第一章 开篇\n这是 GBK 文件名压缩包里的正文。".utf8)

        var archive = Data()
        func append16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { archive.append(contentsOf: $0) } }
        func append32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { archive.append(contentsOf: $0) } }

        // Local File Header (stored, flags = 0)
        append32(0x04034B50); append16(20); append16(0); append16(0); append16(0); append16(0)
        append32(0); append32(UInt32(body.count)); append32(UInt32(body.count))
        append16(UInt16(nameData.count)); append16(0)
        archive.append(nameData)
        archive.append(body)

        let cdOffset = UInt32(archive.count)
        // Central Directory Header (flags = 0)
        append32(0x02014B50); append16(20); append16(20); append16(0); append16(0); append16(0); append16(0)
        append32(0); append32(UInt32(body.count)); append32(UInt32(body.count))
        append16(UInt16(nameData.count)); append16(0); append16(0); append16(0); append16(0); append32(0); append32(0)
        archive.append(nameData)
        let cdSize = UInt32(archive.count) - cdOffset

        // EOCD
        append32(0x06054B50); append16(0); append16(0); append16(1); append16(1)
        append32(cdSize); append32(cdOffset); append16(0)

        let parsed = try PureReadZipArchive(data: archive)
        XCTAssertEqual(parsed.entries.first?.path, "中文小说.txt")
        let books = try PureReadMultiFormatParser.parseArchiveBundle(data: archive, fallbackTitle: "fallback")
        XCTAssertEqual(books.first?.book.name, "中文小说")
    }

    func testMOBIPreservesBlockNewlinesAndRejectsEncryptedOrHUFF() throws {
        func buildMinimalMOBI(
            compression: UInt16,
            encryptionType: UInt16,
            title: String,
            bodyPayload: Data
        ) -> Data {
            var rec0 = Data(repeating: 0, count: 96)
            func writeBE16(_ buf: inout Data, at offset: Int, _ val: UInt16) {
                buf[offset] = UInt8((val >> 8) & 0xFF)
                buf[offset + 1] = UInt8(val & 0xFF)
            }
            func writeBE32(_ buf: inout Data, at offset: Int, _ val: UInt32) {
                buf[offset] = UInt8((val >> 24) & 0xFF)
                buf[offset + 1] = UInt8((val >> 16) & 0xFF)
                buf[offset + 2] = UInt8((val >> 8) & 0xFF)
                buf[offset + 3] = UInt8(val & 0xFF)
            }
            writeBE16(&rec0, at: 0, compression)
            writeBE32(&rec0, at: 4, UInt32(bodyPayload.count))
            writeBE16(&rec0, at: 8, 1)
            writeBE16(&rec0, at: 10, 4096)
            writeBE16(&rec0, at: 12, encryptionType)

            let titleBytes = Data(title.utf8)
            let fullNameOffset = UInt32(rec0.count)
            writeBE32(&rec0, at: 84, fullNameOffset)
            writeBE32(&rec0, at: 88, UInt32(titleBytes.count))
            rec0.append(titleBytes)

            var mobi = Data(repeating: 0, count: 78)
            // recordCount = 2 at offset 76
            mobi[76] = 0
            mobi[77] = 2
            let rec0Offset = UInt32(78 + 2 * 8)
            let rec1Offset = rec0Offset + UInt32(rec0.count)
            func appendBE32(_ val: UInt32) {
                var be = val.bigEndian
                withUnsafeBytes(of: &be) { mobi.append(contentsOf: $0) }
            }
            appendBE32(rec0Offset); mobi.append(Data(repeating: 0, count: 4))
            appendBE32(rec1Offset); mobi.append(Data(repeating: 0, count: 4))
            mobi.append(rec0)
            mobi.append(bodyPayload)
            return mobi
        }

        // 1. 合法未压缩 HTML MOBI：必须保留 <p>/<div>/<br>/<h1> 换行并正确切分章节
        let html = """
        <html><body>
          <h1>第一章 启程</h1>
          <p>晨光初照青石巷。</p>
          <div>微风掠过檐角。<br/>远山轮廓渐明。</div>
          <h2>第二章 夜行</h2>
          <blockquote>孤舟蓑笠翁。</blockquote>
          <li>火光在渡口摇曳。</li>
        </body></html>
        """
        let validMOBI = buildMinimalMOBI(
            compression: 1,
            encryptionType: 0,
            title: "江南行记",
            bodyPayload: Data(html.utf8)
        )
        let parsed = try PureReadMultiFormatParser.parse(data: validMOBI, fileName: "fallback", fileExtension: "mobi")
        XCTAssertEqual(parsed.book.kind, .localMOBI)
        XCTAssertEqual(parsed.book.name, "江南行记")
        XCTAssertEqual(parsed.chapters.count, 2)
        XCTAssertEqual(parsed.chapters[0].title, "第一章 启程")
        XCTAssertEqual(parsed.chapters[1].title, "第二章 夜行")
        XCTAssertTrue(parsed.chapterBodies[0].contains("晨光初照青石巷。\n\n微风掠过檐角。\n\n远山轮廓渐明。"))
        XCTAssertTrue(parsed.chapterBodies[1].contains("孤舟蓑笠翁。\n\n火光在渡口摇曳。"))

        // 2. HUFF/CDIC 压缩（17480）必须明确拒绝
        let huffMOBI = buildMinimalMOBI(
            compression: 17480,
            encryptionType: 0,
            title: "HUFF",
            bodyPayload: Data([0xDE, 0xAD, 0xBE, 0xEF])
        )
        XCTAssertThrowsError(try PureReadMultiFormatParser.parse(data: huffMOBI, fileName: "huff", fileExtension: "azw3")) { error in
            XCTAssertTrue(error.localizedDescription.contains("HUFF/CDIC"))
        }

        // 3. DRM 加密（encryptionType != 0）必须明确拒绝
        let drmMOBI = buildMinimalMOBI(
            compression: 1,
            encryptionType: 2,
            title: "DRM",
            bodyPayload: Data([0x01, 0x02, 0x03, 0x04])
        )
        XCTAssertThrowsError(try PureReadMultiFormatParser.parse(data: drmMOBI, fileName: "drm", fileExtension: "mobi")) { error in
            XCTAssertTrue(error.localizedDescription.contains("DRM"))
        }

        // 4. HTML 本地书同样保留换行与分章
        let parsedHTML = try PureReadMultiFormatParser.parse(data: Data(html.utf8), fileName: "网页小说", fileExtension: "html")
        XCTAssertEqual(parsedHTML.chapters.count, 2)
        XCTAssertEqual(parsedHTML.chapters[0].title, "第一章 启程")
        XCTAssertEqual(parsedHTML.chapters[1].title, "第二章 夜行")
    }

    func testMarkdownRichChapterSplittingImagesQuotesAndTables() throws {
        let md = """
        # 卷一 初入江湖

        > 江湖夜雨十年灯。

        这是**重点**与*斜体*描写，详见[藏书阁](https://example.com/lib)。

        ![山门插图](https://example.com/gate.png)

        - 佩剑一柄
        - 酒葫芦一只

        # 卷二 剑试天下

        ### 演武场对决

        | 招式 | 威力 |
        | --- | --- |
        | 破云剑 | 极高 |

        ```swift
        let sword = "破云"
        ```
        """

        let parsed = try PureReadMultiFormatParser.parse(
            data: Data(md.utf8),
            fileName: "江湖笔记",
            fileExtension: "md"
        )
        XCTAssertEqual(parsed.book.originName, "本地 Markdown")
        XCTAssertEqual(parsed.chapters.count, 2)
        XCTAssertEqual(parsed.chapters[0].title, "卷一 初入江湖")
        XCTAssertEqual(parsed.chapters[1].title, "卷二 剑试天下")

        let ch0 = parsed.chapterBodies[0]
        XCTAssertTrue(ch0.contains("▎ 江湖夜雨十年灯。"))
        XCTAssertTrue(ch0.contains("这是重点与斜体描写"))
        XCTAssertTrue(ch0.contains("[[IMG:https://example.com/gate.png|山门插图]]"))
        XCTAssertTrue(ch0.contains("• 佩剑一柄"))

        let ch1 = parsed.chapterBodies[1]
        XCTAssertTrue(ch1.contains("§ 演武场对决"))
        XCTAssertTrue(ch1.contains("招式  │  威力"))
        XCTAssertTrue(ch1.contains("破云剑  │  极高"))
        XCTAssertTrue(ch1.contains("```swift"))
    }
}
