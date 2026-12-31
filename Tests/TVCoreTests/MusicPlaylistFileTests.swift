import Foundation
import Testing
@testable import TVCore

// Import Playlist files (#8533): CSV quoting and encodings, tables as tab-separated lines, Excel workbooks.

@Suite struct MusicPlaylistFileTests {
    // MARK: - CSV

    @Test func csvQuotedFields() throws {
        // Commas inside quotes stay in the cell; a doubled quote is one quote.
        let csv = "\"A, B\",\"Artist \"\"Q\"\"\"\nplain,artist\n"
        let songs = try MusicPlaylistFile.songs(from: Data(csv.utf8), kind: "csv")
        #expect(songs.count == 2)
        #expect(songs[0].title == "A, B")
        #expect(songs[0].artists == ["Artist \"Q\""])
    }

    @Test func csvGB18030() throws {
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let data = try #require("晴天,周杰伦\n".data(using: gb))
        let songs = try MusicPlaylistFile.songs(from: data, kind: "csv")
        #expect(songs.first?.title == "晴天")
        #expect(songs.first?.artists == ["周杰伦"])
    }

    // MARK: - TSV and TXT

    // MARK: - Failures

    @Test func brokenWorkbookIsUnreadable() {
        #expect(throws: MusicPlaylistFile.Failure.unreadable) { try MusicPlaylistFile.songs(from: Data("not a zip at all".utf8), kind: "xlsx") }
    }

    @Test func oversizedFileIsRefusedBeforeDecoding() throws {
        let oversized = Data(count: MusicPlaylistFile.maximumBytes + 1)
        #expect(throws: MusicPlaylistFile.Failure.tooLarge) { try MusicPlaylistFile.songs(from: oversized, kind: "csv") }
        // A normal list still imports.
        #expect(try MusicPlaylistFile.songs(from: Data("晴天,周杰伦\n".utf8), kind: "csv").count == 1)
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

    // MARK: - Building a workbook in place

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
