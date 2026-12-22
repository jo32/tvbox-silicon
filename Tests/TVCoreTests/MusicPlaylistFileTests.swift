import Foundation
import Testing
@testable import TVCore

// Import Playlist files (#8533): CSV quoting and encodings, tables as tab-separated lines, Excel workbooks.

@Suite struct MusicPlaylistFileTests {
    // MARK: - CSV

    @Test func csvSimpleRows() throws {
        let songs = try MusicPlaylistFile.songs(from: Data("晴天,周杰伦\n後來,劉若英\n".utf8), kind: "csv")
        #expect(songs.map(\.title) == ["晴天", "後來"])
        #expect(songs[0].artists == ["周杰伦"])
        #expect(songs.map(\.id) == [0, 1])
    }

    @Test func csvQuotedFields() throws {
        // Commas inside quotes stay in the cell; a doubled quote is one quote.
        let csv = "\"A, B\",\"Artist \"\"Q\"\"\"\nplain,artist\n"
        let songs = try MusicPlaylistFile.songs(from: Data(csv.utf8), kind: "csv")
        #expect(songs.count == 2)
        #expect(songs[0].title == "A, B")
        #expect(songs[0].artists == ["Artist \"Q\""])
    }

    @Test func csvLineBreakInsideQuotes() throws {
        let songs = try MusicPlaylistFile.songs(from: Data("\"one\ntwo\",artist\n".utf8), kind: "csv")
        #expect(songs.count == 1)
        #expect(songs[0].title == "one two")
    }

    @Test func csvCRLFAndHeader() throws {
        let csv = "歌曲,歌手,专辑,时长\r\n晴天,周杰伦,叶惠美,4:29\r\n"
        let songs = try MusicPlaylistFile.songs(from: Data(csv.utf8), kind: "csv")
        #expect(songs.count == 1)
        #expect(songs[0].title == "晴天")
        #expect(songs[0].artists == ["周杰伦"])
        #expect(songs[0].album == "叶惠美")
        #expect(songs[0].duration == 269)
    }

    @Test func csvGB18030() throws {
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let data = try #require("晴天,周杰伦\n".data(using: gb))
        let songs = try MusicPlaylistFile.songs(from: data, kind: "csv")
        #expect(songs.first?.title == "晴天")
        #expect(songs.first?.artists == ["周杰伦"])
    }

    @Test func csvWithAByteOrderMark() throws {
        let songs = try MusicPlaylistFile.songs(from: Data("\u{FEFF}歌曲,歌手\r\n晴天,周杰伦\r\n".utf8), kind: "csv")
        #expect(songs.map(\.title) == ["晴天"])
    }

    @Test func columnsPastASheetsLastAreNoColumns() {
        #expect(XLSX.column("BC12") == 54)
        #expect(XLSX.column("XFD1") == 16_383)
        #expect(XLSX.column("XFE1") == nil)
        #expect(XLSX.column(String(repeating: "Z", count: 40) + "1") == nil)
    }

    // MARK: - TSV and TXT

    @Test func tsvColumns() throws {
        let songs = try MusicPlaylistFile.songs(from: Data("晴天\t周杰伦\t叶惠美\n".utf8), kind: "tsv")
        #expect(songs.first?.title == "晴天")
        #expect(songs.first?.album == "叶惠美")
    }

    @Test func txtList() throws {
        let songs = try MusicPlaylistFile.songs(from: Data("1. 晴天 - 周杰伦\n2. Yellow - Coldplay\n".utf8), kind: "txt")
        #expect(songs.map(\.title) == ["晴天", "Yellow"])
        #expect(songs[0].artists == ["周杰伦"])
    }

    // MARK: - Failures

    @Test func emptyFileHasNoSongs() {
        #expect(throws: MusicPlaylistFile.Failure.noSongs) { try MusicPlaylistFile.songs(from: Data("  \n\n".utf8), kind: "csv") }
    }

    @Test func brokenWorkbookIsUnreadable() {
        #expect(throws: MusicPlaylistFile.Failure.unreadable) { try MusicPlaylistFile.songs(from: Data("not a zip at all".utf8), kind: "xlsx") }
    }

    // MARK: - Excel workbooks

    @Test func xlsxRealDeflatedWorkbook() throws {
        // songs.xlsx is zipped with real DEFLATE compression, as Excel writes it: a header row, three songs.
        let url = try #require(Bundle.module.url(forResource: "songs", withExtension: "xlsx", subdirectory: "Fixtures/playlist-import"))
        let songs = try MusicPlaylistFile.songs(from: Data(contentsOf: url), kind: "xlsx")
        #expect(songs.map(\.title) == ["晴天", "後來", "Yellow"])
        #expect(songs[0].artists == ["周杰伦"])
        #expect(songs[1].artists == ["劉若英"])
        #expect(songs[2].artists == ["Coldplay"])
    }

    @Test func xlsxSharedStrings() throws {
        let workbook = Self.workbookXML(sheet: """
            <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>
            <row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" t="s"><v>3</v></c></row>
            """)
        let shared = """
            <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
            <si><t>晴天</t></si><si><t>周杰伦</t></si>\
            <si><r><t>Anti</t></r><r><t>-Hero</t></r></si><si><t>Taylor Swift</t></si></sst>
            """
        let data = Self.xlsx(sheet: workbook, sharedStrings: shared)
        let songs = try MusicPlaylistFile.songs(from: data, kind: "xlsx")
        #expect(songs.map(\.title) == ["晴天", "Anti-Hero"])
        #expect(songs[0].artists == ["周杰伦"])
        #expect(songs[1].artists == ["Taylor Swift"])
    }

    @Test func xlsxInlineStringsAndSparseCells() throws {
        // Cells may sit anywhere (B then D), carry no reference at all, and hold their own inline text.
        let workbook = Self.workbookXML(sheet: """
            <row r="1"><c r="B1" t="inlineStr"><is><t>晴天</t></is></c><c r="D1" t="inlineStr"><is><t>周杰伦</t></is></c></row>
            <row r="2"><c t="inlineStr"><is><t>Yellow</t></is></c><c t="inlineStr"><is><t>Coldplay</t></is></c></row>
            """)
        let songs = try MusicPlaylistFile.songs(from: Self.xlsx(sheet: workbook), kind: "xlsx")
        #expect(songs.map(\.title) == ["晴天", "Yellow"])
        #expect(songs[0].artists == ["周杰伦"])
        #expect(songs[1].artists == ["Coldplay"])
    }

    @Test func xlsxEntitiesAndEmptyRows() throws {
        let workbook = Self.workbookXML(sheet: """
            <row r="1"><c r="A1" t="inlineStr"><is><t>A&amp;B</t></is></c><c r="B1" t="inlineStr"><is><t>C&amp;D</t></is></c></row>
            <row r="2"/>
            <row r="3"><c r="A3"/></row>
            <row r="4"><c r="A4" t="inlineStr"><is><t>後來</t></is></c><c r="B4" t="inlineStr"><is><t>劉若英</t></is></c></row>
            """)
        let songs = try MusicPlaylistFile.songs(from: Self.xlsx(sheet: workbook), kind: "xlsx")
        #expect(songs.map(\.title) == ["A&B", "後來"])
        // The entity is decoded before the list reading sees it: "&amp;" becomes "&", which separates artists.
        #expect(songs[0].artists == ["C", "D"])
    }

    @Test func xlsxDurationsAndNumbers() throws {
        let workbook = Self.workbookXML(sheet: """
            <row r="1"><c r="A1" t="inlineStr"><is><t>歌曲</t></is></c><c r="B1" t="inlineStr"><is><t>歌手</t></is></c><c r="C1" t="inlineStr"><is><t>时长</t></is></c></row>
            <row r="2"><c r="A2" t="inlineStr"><is><t>晴天</t></is></c><c r="B2" t="inlineStr"><is><t>周杰伦</t></is></c><c r="C2" t="inlineStr"><is><t>4:29</t></is></c></row>
            """)
        let songs = try MusicPlaylistFile.songs(from: Self.xlsx(sheet: workbook), kind: "xlsx")
        #expect(songs.count == 1)
        #expect(songs[0].duration == 269)
    }

    @Test func xlsxWithoutSharedStringsIsUnreadable() {
        // A workbook archive whose sheet can't be found reads as unreadable rather than as no songs.
        #expect(throws: MusicPlaylistFile.Failure.unreadable) {
            try MusicPlaylistFile.songs(from: Self.zip(entries: [("unrelated.txt", Data("x".utf8))]), kind: "xlsx")
        }
    }

    // MARK: - Building a workbook in place

    /// sheetN.xml's sheetData content wrapped in the workbook structure around it.
    private static func workbookXML(sheet: String) -> String {
        """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\(sheet)</sheetData></worksheet>
        """
    }

    /// A smallest valid workbook: one sheet, shared strings when given, stored (not deflated) in its ZIP.
    private static func xlsx(sheet: String, sharedStrings: String? = nil) -> Data {
        var entries: [(String, Data)] = [
            ("xl/workbook.xml", Data("""
                <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
                xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\
                <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
                """.utf8)),
            ("xl/_rels/workbook.xml.rels", Data("""
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
                <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" \
                Target="worksheets/sheet1.xml"/></Relationships>
                """.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet.utf8)),
        ]
        if let sharedStrings { entries.append(("xl/sharedStrings.xml", Data(sharedStrings.utf8))) }
        return zip(entries: entries)
    }

    /// A ZIP archive with every entry stored uncompressed: local headers, the central directory, its end record.
    static func zip(entries: [(String, Data)]) -> Data {
        var output = Data()
        var central = Data()
        func le16(_ value: Int) -> Data { withUnsafeBytes(of: UInt16(value).littleEndian) { Data($0) } }
        func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        for (name, data) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32(data)
            let offset = output.count
            output.append(le32(0x0403_4B50)); output.append(le16(20)); output.append(le16(0)); output.append(le16(0))
            output.append(le16(0)); output.append(le16(0)); output.append(le32(crc))
            output.append(le32(UInt32(data.count))); output.append(le32(UInt32(data.count)))
            output.append(le16(nameData.count)); output.append(le16(0))
            output.append(nameData); output.append(data)
            central.append(le32(0x0201_4B50)); central.append(le16(20)); central.append(le16(20)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le16(0)); central.append(le32(crc))
            central.append(le32(UInt32(data.count))); central.append(le32(UInt32(data.count)))
            central.append(le16(nameData.count)); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(0)); central.append(le32(UInt32(offset)))
            central.append(nameData)
        }
        let offset = output.count
        output.append(central)
        output.append(le32(0x0605_4B50)); output.append(le16(0)); output.append(le16(0))
        output.append(le16(entries.count)); output.append(le16(entries.count))
        output.append(le32(UInt32(central.count))); output.append(le32(UInt32(offset))); output.append(le16(0))
        return output
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 != 0 ? 0xEDB8_8320 : 0) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
