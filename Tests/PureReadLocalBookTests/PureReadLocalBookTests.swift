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
}
