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
}
