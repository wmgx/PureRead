import Foundation
import XCTest
@testable import PureReadLocalBook
@testable import PureReadModels

final class PureReadEPUBRichAndExportTests: XCTestCase {
    // MARK: - 1. EPUB Exporter Round-Trip with XML Special Characters + Uncompressed mimetype

    func testExportEPUBWithXMLSpecialCharsRoundTripsCleanlyAndFollowsOCFSpec() throws {
        let specialTitle = #"剑来 <script>&"' 测试"#
        let specialAuthor = #"烽火 & "戏诸侯" <author>'s"#
        let specialIntro = #"简介：1 < 2 & '3' > "0" <tag/>"#

        let book = PureReadBook(
            bookUrl: "https://example.com/book/export-special",
            name: specialTitle,
            author: specialAuthor,
            intro: specialIntro
        )
        let chapters: [PureReadBookExporter.ChapterPayload] = [
            .init(
                title: #"第一章 <script>alert('xss')&"quote"</script>"#,
                body: """
                第一段包含特殊字符：<script>&"'" 以及 a < b && c > d。

                ▎ 引文段落：书山有路勤为径 & 学海无涯苦作舟。
                """
            ),
            .init(
                title: "第二章 归途 & 终章",
                body: "尾声正文，干净无损。"
            )
        ]
        let fakeCoverJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])

        let epubData = try PureReadBookExporter.exportEPUB(
            book: book,
            chapters: chapters,
            coverImageData: fakeCoverJPEG
        )

        // 验证 OCF 规范：mimetype 必须为第 0 个条目且未压缩（method == 0），其他条目使用 deflate（method == 8）
        let archive = try PureReadZipArchive(data: epubData)
        XCTAssertGreaterThanOrEqual(archive.entries.count, 8)
        XCTAssertEqual(archive.entries[0].path, "mimetype")
        XCTAssertEqual(archive.entries[0].compressionMethod, 0, "EPUB mimetype 必须以未压缩方式存储为第 0 项")
        let mimeBytes = try archive.extract(archive.entries[0])
        XCTAssertEqual(String(decoding: mimeBytes, as: UTF8.self), "application/epub+zip")

        let opfEntry = try XCTUnwrap(archive.entry(named: "OEBPS/content.opf"))
        XCTAssertEqual(opfEntry.compressionMethod, 8)
        XCTAssertNotNil(archive.entry(named: "META-INF/container.xml"))
        XCTAssertNotNil(archive.entry(named: "OEBPS/nav.xhtml"))
        XCTAssertNotNil(archive.entry(named: "OEBPS/toc.ncx"))
        XCTAssertNotNil(archive.entry(named: "OEBPS/style.css"))
        XCTAssertNotNil(archive.entry(named: "OEBPS/cover.jpg"))
        XCTAssertNotNil(archive.entry(named: "OEBPS/ch_0001.xhtml"))
        XCTAssertNotNil(archive.entry(named: "OEBPS/ch_0002.xhtml"))

        // 往返解析校验
        let parsed = try PureReadMultiFormatParser.parseEPUB(data: epubData, fallbackTitle: "fallback")
        XCTAssertEqual(parsed.book.name, specialTitle)
        XCTAssertEqual(parsed.book.author, specialAuthor)
        XCTAssertEqual(parsed.book.intro, specialIntro)
        XCTAssertEqual(parsed.chapters.count, 2)
        XCTAssertEqual(parsed.chapters[0].title, chapters[0].title)
        XCTAssertEqual(parsed.chapters[1].title, chapters[1].title)
        XCTAssertTrue(parsed.chapterBodies[0].contains(#"<script>&"'"#))
        XCTAssertTrue(parsed.chapterBodies[0].contains("a < b && c > d"))
        XCTAssertTrue(parsed.chapterBodies[0].contains("▎ 引文段落：书山有路勤为径 & 学海无涯苦作舟。"))
        XCTAssertTrue(parsed.chapterBodies[1].contains("尾声正文，干净无损。"))

        // 顺带验证 TXT 导出格式
        let txtData = PureReadBookExporter.exportTXT(book: book, chapters: chapters)
        let txt = String(decoding: txtData, as: UTF8.self)
        XCTAssertTrue(txt.contains("《\(specialTitle)》"))
        XCTAssertTrue(txt.contains("作者：\(specialAuthor)"))
        XCTAssertTrue(txt.contains("第二章 归途 & 终章"))
        XCTAssertTrue(txt.contains("尾声正文，干净无损。"))
    }

    // MARK: - 2. Export with 0 Chapters Throws emptyContent

    func testExportEPUBWithZeroChaptersThrowsEmptyContent() {
        let book = PureReadBook(bookUrl: "book://empty", name: "空书", author: "作者")
        XCTAssertThrowsError(try PureReadBookExporter.exportEPUB(book: book, chapters: [])) { err in
            guard case PureReadLocalBookError.emptyContent = err else {
                XCTFail("Expected PureReadLocalBookError.emptyContent, got \(err)")
                return
            }
        }
    }

    // MARK: - 3. Rich EPUB Parsing: Relative Paths, Nested TOC, Cross-File & Inline Footnotes, Images & Blockquotes

    func testRichEPUBParsingHandlesRelativeImagesCrossFileFootnotesNestedTOCAndBlockquotes() throws {
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>山海注疏精选</dc:title>
            <dc:creator>郭璞</dc:creator>
            <dc:description>带嵌套目录、跨文件脚注、相对路径插图与引文排版。</dc:description>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="vol1" href="Text/vol1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch1" href="Text/ch%25201.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
            <item id="notes" href="Text/notes.xhtml" media-type="application/xhtml+xml"/>
            <item id="img-map" href="Images/map.png" media-type="image/png"/>
            <item id="img-seal" href="Images/seal.jpg" media-type="image/jpeg"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="vol1"/>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """

        let tocNCX = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <docTitle><text>山海注疏精选</text></docTitle>
          <navMap>
            <navPoint id="np-vol1" playOrder="1">
              <navLabel><text>第一卷 南山经</text></navLabel>
              <content src="Text/vol1.xhtml"/>
              <navPoint id="np-ch1" playOrder="2">
                <navLabel><text>第一章 招摇古图</text></navLabel>
                <content src="Text/ch%25201.xhtml#top"/>
              </navPoint>
              <navPoint id="np-ch2" playOrder="3">
                <navLabel><text>第二章 堂庭之山</text></navLabel>
                <content src="Text/ch2.xhtml"/>
              </navPoint>
            </navPoint>
          </navMap>
        </ncx>
        """

        let vol1XHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body><h1>第一卷 南山经</h1></body>
        </html>
        """

        let ch1XHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xmlns:xlink="http://www.w3.org/1999/xlink">
        <body>
          <h1>页面原标题应被目录覆盖</h1>
          <p>招摇之山，临于西海之上<a epub:type="noteref" href="notes.xhtml#fn1">1</a>，多桂，多金玉<a class="footnote" href="#fn_local">2</a>。</p>
          <blockquote>
            <p>有草焉，其状如韭而青华，其名曰祝余，食之不饥。</p>
            <p>▎ 已有前缀引文不应被重复添加前缀。</p>
          </blockquote>
          <p><img src="../Images/map.png" alt="招摇山地图"/></p>
          <div class="illustration">
            <svg xmlns="http://www.w3.org/2000/svg"><image xlink:href="../Images/seal.jpg" aria-label="古印章"/></svg>
          </div>
          <aside epub:type="footnote" id="fn_local">
            <p>页内注释：祝余草传说可充饥。<a role="doc-backlink" href="#top">↩</a></p>
          </aside>
        </body>
        </html>
        """

        let ch2XHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body><p>又东三百里，曰堂庭之山。</p></body>
        </html>
        """

        let notesXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body>
          <aside epub:type="footnote" id="fn1">
            <p>跨文件注释：西海即古籍所称西方大泽。<a href="ch%25201.xhtml">↩</a></p>
          </aside>
        </body>
        </html>
        """

        let mapPNGBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03, 0x04])
        let sealJPGBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22, 0x33, 0x44, 0xFF, 0xD9])

        let epubData = try PureReadZipArchive.createArchive(files: [
            ("mimetype", Data("application/epub+zip".utf8), false),
            ("META-INF/container.xml", Data(containerXML.utf8), true),
            ("OEBPS/content.opf", Data(opfXML.utf8), true),
            ("OEBPS/toc.ncx", Data(tocNCX.utf8), true),
            ("OEBPS/Text/vol1.xhtml", Data(vol1XHTML.utf8), true),
            ("OEBPS/Text/ch 1.xhtml", Data(ch1XHTML.utf8), true),
            ("OEBPS/Text/ch2.xhtml", Data(ch2XHTML.utf8), true),
            ("OEBPS/Text/notes.xhtml", Data(notesXHTML.utf8), true),
            ("OEBPS/Images/map.png", mapPNGBytes, true),
            ("OEBPS/Images/seal.jpg", sealJPGBytes, true)
        ])

        let parsed = try PureReadMultiFormatParser.parseEPUB(data: epubData, fallbackTitle: "fallback")
        XCTAssertEqual(parsed.book.name, "山海注疏精选")
        XCTAssertEqual(parsed.book.author, "郭璞")
        XCTAssertEqual(parsed.chapters.count, 3)

        // 嵌套 TOC 标题、卷容器与缩进层级
        XCTAssertEqual(parsed.chapters[0].title, "第一卷 南山经")
        XCTAssertTrue(parsed.chapters[0].isVolume)
        XCTAssertEqual(parsed.chapterExtras[0]?.indentLevel, 0)

        XCTAssertEqual(parsed.chapters[1].title, "第一章 招摇古图")
        XCTAssertFalse(parsed.chapters[1].isVolume)
        XCTAssertEqual(parsed.chapterExtras[1]?.indentLevel, 1)

        XCTAssertEqual(parsed.chapters[2].title, "第二章 堂庭之山")
        XCTAssertFalse(parsed.chapters[2].isVolume)
        XCTAssertEqual(parsed.chapterExtras[2]?.indentLevel, 1)

        // 脚注提取（跨文件 + 页内），替换为 [注1]/[注2]，且页内 <aside epub:type="footnote"> 不残留于正文末尾
        let ch1Extras = try XCTUnwrap(parsed.chapterExtras[1])
        XCTAssertEqual(ch1Extras.footnotes.count, 2)
        XCTAssertEqual(ch1Extras.footnotes[0], PureReadEPUBFootnote(
            id: "fn1",
            label: "注1",
            text: "跨文件注释：西海即古籍所称西方大泽。"
        ))
        XCTAssertEqual(ch1Extras.footnotes[1], PureReadEPUBFootnote(
            id: "fn_local",
            label: "注2",
            text: "页内注释：祝余草传说可充饥。"
        ))

        let ch1Body = parsed.chapterBodies[1]
        XCTAssertTrue(ch1Body.contains("[注1]"))
        XCTAssertTrue(ch1Body.contains("[注2]"))
        XCTAssertFalse(ch1Body.contains("祝余草传说可充饥"), "重复的 <aside epub:type=\"footnote\"> 应已从正文移除")

        // 图片懒加载提取：相对路径 ../Images/map.png 与 SVG <image>，无 Base64 内联
        XCTAssertEqual(ch1Extras.imagePaths.count, 2)
        let mapKey = ch1Extras.imagePaths[0]
        let sealKey = ch1Extras.imagePaths[1]
        XCTAssertEqual(parsed.extractedImages[mapKey], mapPNGBytes)
        XCTAssertEqual(parsed.extractedImages[sealKey], sealJPGBytes)
        XCTAssertTrue(ch1Body.contains("[[IMG:\(mapKey)|招摇山地图]]"))
        XCTAssertTrue(ch1Body.contains("[[IMG:\(sealKey)|古印章]]"))
        XCTAssertFalse(ch1Body.lowercased().contains("base64"))
        XCTAssertFalse(ch1Body.lowercased().contains("data:image"))

        // Blockquote 排版前缀校验（且不重复叠加）
        XCTAssertTrue(ch1Body.contains("▎ 有草焉，其状如韭而青华，其名曰祝余，食之不饥。"))
        XCTAssertTrue(ch1Body.contains("▎ 已有前缀引文不应被重复添加前缀。"))
        XCTAssertFalse(ch1Body.contains("▎ ▎"))
    }

    // MARK: - 4. Relative Path Resolution Safety Tests

    func testResolveRelativePathNormalizesDoubleEncodingFragmentsAndPreventsTraversal() {
        XCTAssertEqual(
            PureReadMultiFormatParser.resolveRelativePath("../Images/map.png", relativeTo: "OEBPS/Text"),
            "OEBPS/Images/map.png"
        )
        XCTAssertEqual(
            PureReadMultiFormatParser.resolveRelativePath("ch%25201.xhtml?v=2#fn1", relativeTo: "OEBPS/Text"),
            "OEBPS/Text/ch 1.xhtml"
        )
        XCTAssertEqual(
            PureReadMultiFormatParser.resolveRelativePath("../../../../etc/passwd", relativeTo: "OEBPS/Text"),
            "etc/passwd"
        )
        XCTAssertEqual(
            PureReadMultiFormatParser.resolveRelativePath("./sub/../notes.xhtml#n1", relativeTo: "OEBPS"),
            "OEBPS/notes.xhtml"
        )
        XCTAssertEqual(
            PureReadMultiFormatParser.resolveRelativePath("data:image/png;base64,AAAA", relativeTo: "OEBPS"),
            ""
        )
        XCTAssertEqual(
            PureReadMultiFormatParser.resolveRelativePath("https://example.com/a.png", relativeTo: "OEBPS"),
            ""
        )
    }

    // MARK: - 5. Mixed Div/Li Text, Multi-Image SVG, Missing Img Alt, Pandoc List Footnotes & Readable Volume Preface

    func testEPUBParserPreservesMixedDivTextMultiImageSVGAndPandocListFootnotes() throws {
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>边界解析测试集</dc:title>
            <dc:creator>红队测试</dc:creator>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="volpreface" href="Text/vol_preface.xhtml" media-type="application/xhtml+xml"/>
            <item id="mixed" href="Text/mixed.xhtml" media-type="application/xhtml+xml"/>
            <item id="svg1" href="Images/svg1.png" media-type="image/png"/>
            <item id="svg2" href="Images/svg2.jpg" media-type="image/jpeg"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="volpreface"/>
            <itemref idref="mixed"/>
          </spine>
        </package>
        """

        let tocNCX = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <docTitle><text>边界解析测试集</text></docTitle>
          <navMap>
            <navPoint id="np-vol" playOrder="1">
              <navLabel><text>第一卷 卷首导读</text></navLabel>
              <content src="Text/vol_preface.xhtml"/>
              <navPoint id="np-ch1" playOrder="2">
                <navLabel><text>第一章 混合排版与脚注</text></navLabel>
                <content src="Text/mixed.xhtml"/>
              </navPoint>
            </navPoint>
          </navMap>
        </ncx>
        """

        // 卷首页面包含超过 20 字导读正文与插图，严禁被标记为 isVolume = true 导致无法阅读
        let volPrefaceXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body>
          <h1>第一卷 卷首导读</h1>
          <p>这是一段超过二十字的卷首导读文字，用来验证包含正文或插图的卷页保持可读。</p>
          <p><img src="../Images/svg1.png" alt="卷首插图"/></p>
        </body>
        </html>
        """

        let mixedXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink">
        <body>
          <div class="mixed-box">
            容器直接导语文本
            <p>容器嵌套段落正文<a href="#fn1" class="footnote-ref" id="fnref1" role="doc-noteref"><sup>1</sup></a>与另一处注<a href="#fn2">2</a>。</p>
            容器直接结语文本
          </div>
          <ul>
            <li>
              列表直接引言文本
              <p>列表嵌套子段正文</p>
            </li>
          </ul>
          <div class="svg-gallery">
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 600">
              <image xlink:href="../Images/svg1.png" aria-label="双图其一"/>
              <image href="../Images/svg2.jpg" alt="双图其二"/>
            </svg>
          </div>
          <p>缺失图片验证：<img src="../Images/missing_asset.png" alt="佚名山水图"/></p>
          <section id="footnotes" class="footnotes footnotes-end-of-document" role="doc-endnotes">
            <hr/>
            <ol>
              <li id="fn1"><p>潘多克列表脚注正文。<a href="#fnref1" class="footnote-back" role="doc-backlink">↩︎</a></p></li>
            </ol>
          </section>
          <ol>
            <li id="fn2">卡利伯普通列表脚注正文。<a href="#top">↩</a></li>
          </ol>
        </body>
        </html>
        """

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xAA, 0xBB])
        let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0xCC, 0xDD, 0xFF, 0xD9])

        let epubData = try PureReadZipArchive.createArchive(files: [
            ("mimetype", Data("application/epub+zip".utf8), false),
            ("META-INF/container.xml", Data(containerXML.utf8), true),
            ("OEBPS/content.opf", Data(opfXML.utf8), true),
            ("OEBPS/toc.ncx", Data(tocNCX.utf8), true),
            ("OEBPS/Text/vol_preface.xhtml", Data(volPrefaceXHTML.utf8), true),
            ("OEBPS/Text/mixed.xhtml", Data(mixedXHTML.utf8), true),
            ("OEBPS/Images/svg1.png", pngBytes, true),
            ("OEBPS/Images/svg2.jpg", jpgBytes, true)
        ])

        let parsed = try PureReadMultiFormatParser.parseEPUB(data: epubData, fallbackTitle: "fallback")
        XCTAssertEqual(parsed.chapters.count, 2)

        // 1. 卷首导读/插图页不得标记为不可读卷标题
        XCTAssertFalse(parsed.chapters[0].isVolume, "含正文(>20字)或插图的卷页必须保持 isVolume = false")

        // 2. 混合 div / li 中的直接 TextNode 与嵌套块须按文档顺序完整保留
        let mixedBody = parsed.chapterBodies[1]
        let introRange = try XCTUnwrap(mixedBody.range(of: "容器直接导语文本"))
        let nestedRange = try XCTUnwrap(mixedBody.range(of: "容器嵌套段落正文"))
        let outroRange = try XCTUnwrap(mixedBody.range(of: "容器直接结语文本"))
        XCTAssertLessThan(introRange.lowerBound, nestedRange.lowerBound)
        XCTAssertLessThan(nestedRange.lowerBound, outroRange.lowerBound)

        let liIntroRange = try XCTUnwrap(mixedBody.range(of: "列表直接引言文本"))
        let liNestedRange = try XCTUnwrap(mixedBody.range(of: "列表嵌套子段正文"))
        XCTAssertLessThan(liIntroRange.lowerBound, liNestedRange.lowerBound)

        // 3. 单 <svg> 多 <image> 全部保留，且缺失 <img> 降级为 [插图缺失：alt]
        let mixedExtras = try XCTUnwrap(parsed.chapterExtras[1])
        XCTAssertEqual(mixedExtras.imagePaths.count, 2, "同一 <svg> 中的 2 张 <image> 不得丢失任何一张")
        let key1 = mixedExtras.imagePaths[0]
        let key2 = mixedExtras.imagePaths[1]
        XCTAssertEqual(parsed.extractedImages[key1], pngBytes)
        XCTAssertEqual(parsed.extractedImages[key2], jpgBytes)
        let img1Range = try XCTUnwrap(mixedBody.range(of: "[[IMG:\(key1)|双图其一]]"))
        let img2Range = try XCTUnwrap(mixedBody.range(of: "[[IMG:\(key2)|双图其二]]"))
        XCTAssertLessThan(img1Range.lowerBound, img2Range.lowerBound)
        XCTAssertTrue(mixedBody.contains("[插图缺失：佚名山水图]"))

        // 4. Pandoc / Calibre <li id="..."> 脚注被正确提取且不再重复残留在正文末尾
        XCTAssertEqual(mixedExtras.footnotes.count, 2)
        XCTAssertEqual(mixedExtras.footnotes[0], PureReadEPUBFootnote(id: "fn1", label: "注1", text: "潘多克列表脚注正文。"))
        XCTAssertEqual(mixedExtras.footnotes[1], PureReadEPUBFootnote(id: "fn2", label: "注2", text: "卡利伯普通列表脚注正文。"))
        XCTAssertTrue(mixedBody.contains("[注1]"))
        XCTAssertTrue(mixedBody.contains("[注2]"))
        XCTAssertFalse(mixedBody.contains("潘多克列表脚注正文"), "已消费的 Pandoc <li id> 脚注不得在正文末尾重复")
        XCTAssertFalse(mixedBody.contains("卡利伯普通列表脚注正文"), "已消费的普通 <li id> 脚注不得在正文末尾重复")
    }

    // MARK: - 6. Exporter Cover Extension Matching & Internal [[IMG:...]] Token Sanitization

    func testEPUBExporterHandlesPNGCoverExtensionAndSanitizesInternalImageTokens() throws {
        let book = PureReadBook(
            bookUrl: "https://example.com/book/export-clean",
            name: "山海图志",
            author: "测试作者",
            intro: "导出清理验证"
        )
        let chapters: [PureReadBookExporter.ChapterPayload] = [
            .init(
                title: "第一章 附图正文",
                body: """
                开篇正文段。

                [[IMG:img_001.png|招摇山古图]]

                无说明配图：[[IMG:img_002.jpg|]]

                ▎ [[IMG:img_003.webp|引文配图]]
                """
            )
        ]

        // 1. PNG 封面必须写入 OEBPS/cover.png 且 content.opf 中 href/media-type 一致
        let pngCover = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let pngEPUB = try PureReadBookExporter.exportEPUB(
            book: book,
            chapters: chapters,
            coverImageData: pngCover
        )
        let pngArchive = try PureReadZipArchive(data: pngEPUB)
        XCTAssertNotNil(pngArchive.entry(named: "OEBPS/cover.png"))
        XCTAssertNil(pngArchive.entry(named: "OEBPS/cover.jpg"))
        let pngOPF = String(decoding: try pngArchive.data(forPath: "OEBPS/content.opf"), as: UTF8.self)
        XCTAssertTrue(pngOPF.contains(#"href="cover.png""#))
        XCTAssertTrue(pngOPF.contains(#"media-type="image/png""#))

        // 2. WebP 封面必须写入 OEBPS/cover.webp 且 content.opf 中 href/media-type 一致
        let webpCover = Data([0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20])
        let webpEPUB = try PureReadBookExporter.exportEPUB(
            book: book,
            chapters: chapters,
            coverImageData: webpCover
        )
        let webpArchive = try PureReadZipArchive(data: webpEPUB)
        XCTAssertNotNil(webpArchive.entry(named: "OEBPS/cover.webp"))
        let webpOPF = String(decoding: try webpArchive.data(forPath: "OEBPS/content.opf"), as: UTF8.self)
        XCTAssertTrue(webpOPF.contains(#"href="cover.webp""#))
        XCTAssertTrue(webpOPF.contains(#"media-type="image/webp""#))

        // 3. 导出 EPUB 章节 XHTML 不得泄露 [[IMG:...]]，应转为可读 [插图：alt] / [插图]
        let chXHTML = String(decoding: try pngArchive.data(forPath: "OEBPS/ch_0001.xhtml"), as: UTF8.self)
        XCTAssertFalse(chXHTML.contains("[[IMG:"), "导出 EPUB 严禁泄露内部 [[IMG:...]] 占位符")
        XCTAssertTrue(chXHTML.contains("[插图：招摇山古图]"))
        XCTAssertTrue(chXHTML.contains("无说明配图：[插图]"))
        XCTAssertTrue(chXHTML.contains("<blockquote><p>[插图：引文配图]</p></blockquote>"))

        // 4. 导出 TXT 同样不得泄露 [[IMG:...]]
        let txtData = PureReadBookExporter.exportTXT(book: book, chapters: chapters)
        let txt = String(decoding: txtData, as: UTF8.self)
        XCTAssertFalse(txt.contains("[[IMG:"), "导出 TXT 严禁泄露内部 [[IMG:...]] 占位符")
        XCTAssertTrue(txt.contains("[插图：招摇山古图]"))
        XCTAssertTrue(txt.contains("无说明配图：[插图]"))
        XCTAssertTrue(txt.contains("▎ [插图：引文配图]"))
    }

    func testEPUBPreCodePreservesNewlinesAndMarkdownSplitterIgnoresCodeComments() throws {
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Swift 并发实践</dc:title>
            <dc:creator>技术作者</dc:creator>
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
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body>
          <h1>第一章 并发基础</h1>
          <p>下面是示例代码：</p>
          <pre><code class="language-swift">
            func sum(_ a: Int, _ b: Int) -> Int {
                return a + b
            }
          </code></pre>
          <p>代码结束说明。</p>
        </body>
        </html>
        """

        let epubData = try PureReadZipArchive.createArchive(files: [
            ("mimetype", Data("application/epub+zip".utf8), false),
            ("META-INF/container.xml", Data(containerXML.utf8), true),
            ("OEBPS/content.opf", Data(opfXML.utf8), true),
            ("OEBPS/ch1.xhtml", Data(ch1XHTML.utf8), true)
        ])

        let parsed = try PureReadMultiFormatParser.parseEPUB(data: epubData, fallbackTitle: "tech")
        XCTAssertEqual(parsed.chapterBodies.count, 1)
        let body = parsed.chapterBodies[0]
        XCTAssertTrue(body.contains("```swift\nfunc sum(_ a: Int, _ b: Int) -> Int {\n    return a + b\n}\n```"), "EPUB <pre><code> 应保留换行与相对缩进并输出围栏代码块，实际为：\n\(body)")
        XCTAssertTrue(body.contains("代码结束说明。"))

        // Markdown 分章器不得将围栏代码块内部的 Python/Shell `# 注释` 误判为新章节标题
        let md = """
        # 第一章 入门
        前置介绍。

        ```python
        # 这是一条 Python 注释，不是章节标题
        def hello():
            return "world"
        ```

        # 第二章 进阶
        这里是进阶章节的正文内容。
        """
        let split = PureReadMultiFormatParser.splitTextChapters(from: md, fallbackTitle: "guide")
        XCTAssertEqual(split.count, 2)
        XCTAssertEqual(split[0].title, "# 第一章 入门")
        XCTAssertTrue(split[0].body.contains("# 这是一条 Python 注释，不是章节标题"))
        XCTAssertEqual(split[1].title, "# 第二章 进阶")
    }
}
