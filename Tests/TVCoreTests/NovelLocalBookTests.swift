import Compression
import CoreFoundation
import Foundation
import Testing
@testable import TVCore

/// Local-book import: format detection, encoding, chapter cuts and the happy path for each format. The rules must
/// hold without the UI so a bad file is caught before it ever reaches the shelf.
@Suite struct NovelLocalBookTests {

    // MARK: Detection

    @Test func detectsFormatByNameAndFallsBackToMagicBytes() {
        #expect(NovelLocalBook.detect(name: "book.txt", data: Data("x".utf8)) == .txt)
        #expect(NovelLocalBook.detect(name: "book.epub", data: Data("x".utf8)) == .epub)
        #expect(NovelLocalBook.detect(name: "book.pdf", data: Data("x".utf8)) == .pdf)
        #expect(NovelLocalBook.detect(name: "noext", data: Data([0x50, 0x4B, 0x03, 0x04])) == .epub)
        #expect(NovelLocalBook.detect(name: "noext", data: Data([0x25, 0x50, 0x44, 0x46])) == .pdf)
        #expect(NovelLocalBook.detect(name: "noext", data: Data("x".utf8)) == nil)
    }

    @Test func unsupportedAndEmptyFilesAreRejected() {
        #expect(throws: NovelLocalBook.Failure.unsupportedFormat("docx")) {
            try NovelLocalBook.parse(name: "paper.docx", data: Data("x".utf8))
        }
        #expect(throws: NovelLocalBook.Failure.emptyFile) {
            try NovelLocalBook.parse(name: "book.txt", data: Data())
        }
    }

    // MARK: TXT encoding

    private var gb18030: String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    }

    @Test func decodesUtf8BomUtf16AndGb18030() throws {
        let body = "正文一行"
        #expect(try NovelLocalBook.decodeTxt(Data(body.utf8)) == body)
        #expect(try NovelLocalBook.decodeTxt(Data([0xEF, 0xBB, 0xBF]) + Data(body.utf8)) == body)
        let little = try #require(body.data(using: .utf16LittleEndian))
        let big = try #require(body.data(using: .utf16BigEndian))
        #expect(try NovelLocalBook.decodeTxt(Data([0xFF, 0xFE]) + little) == body)
        #expect(try NovelLocalBook.decodeTxt(Data([0xFE, 0xFF]) + big) == body)
        let gb = try #require(body.data(using: gb18030))
        #expect(try NovelLocalBook.decodeTxt(gb) == body)
    }

    private var big5: String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
    }

    /// A Big5 book read as GB18030 is mojibake, not an error: the reading that looks like Chinese wins,
    /// for a TXT book and for an EPUB chapter alike, declared or not.
    @Test func decodesBig5AndDeclaredGbk() throws {
        let body = String(repeating: "這是一個關於江湖的故事，他說我們明天再見，謝謝你的幫助。", count: 4)
        let bytes = try #require(body.data(using: big5))
        #expect(try NovelLocalBook.decodeTxt(bytes) == body)
        #expect(NovelLocalBook.decodeEpubText(bytes) == body)
        let declared = Data("<?xml version=\"1.0\" encoding=\"big5\"?>".utf8) + bytes
        #expect(NovelLocalBook.decodeEpubText(declared).hasSuffix(body))
        let simplified = String(repeating: "这是一个关于江湖的故事，他说我们明天再见，谢谢你的帮助。", count: 4)
        let gbk = Data("<html><head><meta charset=\"gbk\"></head><body>".utf8)
            + (try #require(simplified.data(using: gb18030)))
        #expect(NovelLocalBook.decodeEpubText(gbk).hasSuffix(simplified))
        #expect(try NovelLocalBook.decodeTxt(try #require(simplified.data(using: gb18030))) == simplified)
        let mislabelled = "<?xml version=\"1.0\" encoding=\"iso-8859-1\"?>" + simplified
        #expect(NovelLocalBook.decodeEpubText(Data(mislabelled.utf8)) == mislabelled)
    }

    // MARK: TXT chapters

    @Test func txtSplitsOnChapterHeadingsAndKeepsParagraphs() throws {
        let text = """
        书名：测试之书
        作者：某作者
        第一章 开始
        这是第一段。

        这是第二段。
        第二章 继续
        后面的一章。
        """
        let parsed = try NovelLocalBook.parse(name: "file.txt", data: Data(text.utf8))
        #expect(parsed.format == .txt)
        #expect(parsed.author == "某作者")
        #expect(parsed.title == "测试之书")
        #expect(parsed.chapters.count == 2)
        #expect(parsed.chapters[0].title.hasPrefix("第一章"))
        #expect(parsed.chapters[0].paragraphs == ["这是第一段。", "这是第二段。"])
        #expect(parsed.chapters[1].paragraphs == ["后面的一章。"])
    }

    @Test func txtWithoutHeadingsBecomesOneChapter() throws {
        let parsed = try NovelLocalBook.parse(name: "plain.txt", data: Data("一段。\n二段。".utf8))
        #expect(parsed.chapters.count == 1)
        #expect(parsed.chapters[0].title == L10n.text("Beginning"))
        #expect(parsed.chapters[0].paragraphs == ["一段。", "二段。"])
    }

    @Test func txtWithNoReadableTextIsRejected() throws {
        #expect(throws: NovelLocalBook.Failure.noText) {
            try NovelLocalBook.parse(name: "blank.txt", data: Data("\n\n  \n".utf8))
        }
    }

    // MARK: EPUB

    /// A minimal stored (uncompressed) ZIP, enough to exercise the EPUB path without a compression dependency.
    private func epub(title: String = "书的标题", author: String = "作者", chapters: [(String, String)]) -> Data {
        var files: [(path: String, data: Data)] = []
        let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        files.append(("META-INF/container.xml", Data(container.utf8)))
        let opf = """
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(title)</dc:title><dc:creator>\(author)</dc:creator>
          </metadata>
          <manifest>
            <item id="c1" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="c1"/><itemref idref="c2"/></spine>
        </package>
        """
        files.append(("OEBPS/content.opf", Data(opf.utf8)))
        for (index, chapter) in chapters.enumerated() {
            let html = """
            <html><body><h1>\(chapter.0)</h1><p>\(chapter.1)</p><script>bad()</script></body></html>
            """
            files.append(("OEBPS/Text/\(index == 0 ? "one" : "two").xhtml", Data(html.utf8)))
        }
        return ZipStored.make(files)
    }

    @Test func epubReadsMetadataAndSpineOrder() throws {
        let data = epub(chapters: [("第一章", "<b>正文一</b> &nbsp; 继续"), ("第二章", "正文二")])
        let parsed = try NovelLocalBook.parse(name: "book.epub", data: data)
        #expect(parsed.format == .epub)
        #expect(parsed.title == "书的标题")
        #expect(parsed.author == "作者")
        #expect(parsed.chapters.count == 2)
        #expect(parsed.chapters[0].title == "第一章")
        #expect(parsed.chapters[0].paragraphs == ["正文一   继续"])
        #expect(!parsed.chapters[0].paragraphs.contains { $0.contains("bad()") })
        #expect(parsed.chapters[1].paragraphs == ["正文二"])
    }

    /// #10889: chapters that don't open with a heading were listed under their scrambled file names.
    @Test(arguments: [true, false]) func epubChaptersTakeTheTitlesOfItsContents(nav: Bool) throws {
        let long = String(repeating: "字", count: 80), first = ":*:**.xhtml", second = "::**:.xhtml"
        let toc = nav
            ? "<html xmlns:epub=\"http://www.idpf.org/2007/ops\"><body><nav epub:type=\"toc\"><ol><li><a href=\"Text/\(first)\"><span>第一章</span> 陨落</a></li></ol></nav></body></html>"
            : "<ncx><navMap><navPoint><navLabel><text>第一章 陨落</text></navLabel><content src=\"Text/%3A%2A%3A%2A%2A.xhtml#a\"/></navPoint></navMap></ncx>"
        let item = nav ? "href=\"toc.xhtml\" properties=\"nav\" media-type=\"application/xhtml+xml\"" : "href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\""
        let opf = "<package><metadata><title>书</title></metadata><manifest><item id=\"t\" \(item)/><item id=\"a\" href=\"Text/\(first)\"/><item id=\"b\" href=\"Text/\(second)\"/></manifest><spine><itemref idref=\"a\"/><itemref idref=\"b\"/></spine></package>"
        let page = "<html><body><p>\(long)</p></body></html>"
        let data = ZipStored.make([("OEBPS/content.opf", Data(opf.utf8)), ("OEBPS/toc.\(nav ? "xhtml" : "ncx")", Data(toc.utf8)),
                                   ("OEBPS/Text/\(first)", Data(page.utf8)), ("OEBPS/Text/\(second)", Data(page.utf8))])
        let book = try NovelLocalBook.parse(name: "book.epub", data: data)
        #expect(book.chapters.map(\.title) == ["第一章 陨落", L10n.text("Chapter %lld", 2)])
        #expect(book.chapters.map(\.paragraphs) == [[long], [long]])
    }

    @Test func damagedEpubIsRejected() {
        #expect(throws: NovelLocalBook.Failure.damaged) {
            try NovelLocalBook.parse(name: "book.epub", data: Data("PK\u{3}\u{4}not a zip".utf8))
        }
    }

    /// An EPUB whose one XHTML file is the whole book is cut as a TXT one is (#8735).
    @Test func epubOfOneLongFileIsCutIntoParts() throws {
        let line = String(repeating: "字", count: 1000)
        let body = Array(repeating: "<p>\(line)</p>", count: 95).joined()
        let book = try NovelLocalBook.parse(name: "whole.epub", data: epub(chapters: [("全书", body), ("尾声", "完")]))
        #expect(book.chapters.count == 4)
        #expect(book.chapters.flatMap(\.paragraphs).count == 96)
    }

    // MARK: HTML

    @Test func htmlStripsTagsAndEntities() {
        let lines = NovelLocalBook.plainText(fromHTML: "<p>A &amp; B&nbsp;C</p><div>下一行</div><style>x{}</style>")
        #expect(lines == ["A & B C", "下一行"])
    }
    // MARK: EPUB images (#6931)

    /// A one-pixel PNG header. Non-empty bytes are enough to exercise extraction; the reader decodes real images.
    private var tinyPNG: Data {
        Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52])
    }

    private func epubWithImage() -> Data {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opf = """
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <metadata><dc:title>图画书</dc:title><dc:creator>作者</dc:creator>
            <dc:language>zh</dc:language><dc:identifier>urn:uuid:1234</dc:identifier></metadata>
          <manifest>
            <item id="c1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="pic" href="Images/cover.png" media-type="image/png"/>
          </manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
        // The chapter lives in Text/, so "Images/cover.png" means OEBPS/Text/Images/cover.png, not the OPF folder.
        let chapter = """
        <html><body><h1>第一章</h1>
          <p>图片前的文字。</p>
          <p><img src="Images/cover.png" alt="封面"/></p>
          <p>图片后的文字。</p>
        </body></html>
        """
        return ZipStored.make([
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/Text/ch1.xhtml", Data(chapter.utf8)),
            ("OEBPS/Text/Images/cover.png", tinyPNG),
        ])
    }

    @Test func epubExtractsImageAndKeepsItsPlace() throws {
        let parsed = try NovelLocalBook.parse(name: "book.epub", data: epubWithImage())
        #expect(parsed.title == "图画书")
        #expect(parsed.language == "zh")
        #expect(parsed.identifier == "urn:uuid:1234")
        #expect(parsed.chapters.count == 1)
        let chapter = try #require(parsed.chapters.first)
        #expect(chapter.title == "第一章")
        #expect(chapter.paragraphs.count == 3)
        #expect(chapter.paragraphs[0] == "图片前的文字。")
        #expect(NovelContent.isImageMarker(chapter.paragraphs[1]))
        #expect(chapter.paragraphs[2] == "图片后的文字。")
        #expect(chapter.images.count == 1)
        let image = try #require(chapter.images.first)
        #expect(image.source == "OEBPS/Text/Images/cover.png")
        #expect(image.alt == "封面")
        #expect(parsed.imageData(image) == tinyPNG)
        #expect(image.file.hasSuffix(".png"))
    }

    @Test func imageReferencesAcceptBothQuoteStylesAndSvg() {
        let html = """
        <p><img alt="一" src="a.jpg"/></p>
        <svg><image xlink:href='b.png'/></svg>
        <p>not a picture</p>
        """
        let refs = NovelLocalBook.imageReferences(in: html)
        #expect(refs.count == 2)
        #expect(refs[0].src == "a.jpg")
        #expect(refs[0].alt == "一")
        #expect(refs[1].src == "b.png")
    }

    @Test func imageHrefResolvesRelativeToChapter() {
        #expect(NovelLocalBook.resolve("Images/a.jpg", relativeTo: "OEBPS/Text") == "OEBPS/Text/Images/a.jpg")
        #expect(NovelLocalBook.resolve("../Images/a.jpg", relativeTo: "OEBPS/Text") == "OEBPS/Images/a.jpg")
        #expect(NovelLocalBook.resolve("a.jpg", relativeTo: "") == "a.jpg")
    }

    @Test func markersKeepCharacterOffsetsAndSurviveJSON() throws {
        let content = NovelContent(title: "第一章", paragraphs: ["前", NovelContent.imageMarker, "后"],
                                   images: [NovelContentImage(file: "a.png", source: "a.png", alt: "图")])
        #expect((NovelContent.imageMarker as NSString).length == 1)
        let decoded = try JSONDecoder().decode(NovelContent.self, from: JSONEncoder().encode(content))
        #expect(decoded.images?.count == 1)
    }

    @Test func contentWithoutImagesStillDecodes() throws {
        let json = Data(#"{"title":"旧书","paragraphs":["正文"]}"#.utf8)
        let content = try JSONDecoder().decode(NovelContent.self, from: json)
        #expect(content.title == "旧书")
        #expect(content.paragraphs == ["正文"])
        #expect(content.images == nil)
    }
}

/// Writes an uncompressed ZIP: method 0, correct CRC and sizes. Enough for EPUB fixtures.
private enum ZipStored {
    static func make(_ files: [(path: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        for file in files {
            let name = Array(file.path.utf8)
            let crc = crc32(file.data)
            let offset = UInt32(out.count)
            out += le32(0x0403_4B50) + le16(20) + le16(0x800) + le16(0) + le16(0) + le16(0)
            out += le32(crc) + le32(UInt32(file.data.count)) + le32(UInt32(file.data.count))
            out += le16(UInt16(name.count)) + le16(0) + Data(name) + file.data
            directory += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0x800) + le16(0) + le16(0) + le16(0)
            directory += le32(crc) + le32(UInt32(file.data.count)) + le32(UInt32(file.data.count))
            directory += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + Data(name)
        }
        let start = UInt32(out.count)
        out += directory
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(UInt16(files.count)) + le16(UInt16(files.count))
        out += le32(UInt32(directory.count)) + le32(start) + le16(0)
        return out
    }

    private static func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    private static func le32(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) }) }
    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 != 0 ? 0xEDB8_8320 : 0) }
        }
        return ~crc
    }
}

@Test func aBookWithoutChapterLinesIsCutIntoParts() throws {
    let line = String(repeating: "a", count: 1_000)
    let text = Array(repeating: line, count: 95).joined(separator: "\n")
    let book = try NovelLocalBook.parse(name: "long.txt", data: Data(text.utf8))
    #expect(book.chapters.count == 3)
    #expect(book.chapters.flatMap(\.paragraphs).count == 95)
    #expect(Set(book.chapters.map(\.title)).count == 3)
    let short = try NovelLocalBook.parse(name: "short.txt", data: Data(line.utf8))
    #expect(short.chapters.count == 1)

    // One paragraph with no newlines at all is cut inside itself, nothing lost.
    let solid = String(repeating: "a", count: 95_000)
    let oneParagraph = try NovelLocalBook.parse(name: "solid.txt", data: Data(solid.utf8))
    #expect(oneParagraph.chapters.count == 3)
    #expect(oneParagraph.chapters.allSatisfy { $0.paragraphs.reduce(0) { $0 + $1.utf16.count } <= 40_000 })
    #expect(oneParagraph.chapters.flatMap(\.paragraphs).joined() == solid)

    // The cut prefers a sentence end: every piece but the last ends a sentence.
    let sentences = String(repeating: "这是一个句子。", count: 9_000)
    let pieces = NovelLocalBook.cut(sentences)
    #expect(pieces.count > 1)
    #expect(pieces.dropLast().allSatisfy { $0.hasSuffix("。") })
    #expect(pieces.joined() == sentences)
}
