import Testing
@testable import TVCore

// Synthetic bytes only: independently compressed/encrypted fixture labels, invalid UTF-8,
// a bad zlib checksum, and repeated bytes at the decompression boundary. No captured song data.
private enum SyntheticQRCBoundaryBytes {
    // zlib-compressed UTF-8 of "fixture: café 🧪", then QRC's padded block encoding.
    static let unicode = "DC02232091DEC004D63CE0B21A4C203952B9B468AC1842DC10842874B2BDAB40"
    // Valid zlib stream, but the decompressed bytes are FF FE FA, not UTF-8.
    static let invalidUTF8 = "31DFD85425B9480BD9C823847716943B"
    // zlib-compressed "fixture", with its Adler-32 checksum deliberately damaged.
    static let badChecksum = "C95A0AB6AB82D5DDB47C6A2984DBF2C1"
    // Exactly 1,048,576 ASCII 'x' bytes; compressing them gives repeated padded blocks.
    static let exactLimit = "0BE6F936754B7FC0FF910046947B96A136B1974196768C2C"
        + String(repeating: "A27B02AA779BF226", count: 126) + "D85B515F2455AEB2"
}

@Test func qrcDecoderPreservesSyntheticUnicodeAndRejectsInvalidUTF8OrChecksum() throws {
    let input = " \n\t" + SyntheticQRCBoundaryBytes.unicode.lowercased() + "\r\n "
    #expect(MusicQRCDecoder.decode(input) == "fixture: café 🧪")
    #expect(MusicQRCDecoder.decode(SyntheticQRCBoundaryBytes.invalidUTF8) == nil)
    // Inflating damaged data may produce some bytes, but a valid complete stream is required.
    #expect(MusicQRCDecoder.decode(SyntheticQRCBoundaryBytes.badChecksum) == nil)
}

@Test func qrcDecoderAcceptsExactlyTheDecompressedByteLimit() throws {
    // Existing tests reject a stream one byte above the cap. Exercise the inclusive boundary too.
    let decoded = try #require(MusicQRCDecoder.decode(SyntheticQRCBoundaryBytes.exactLimit))
    #expect(decoded.utf8.count == MusicQRCDecoder.textLimit)
    #expect(decoded.utf8.allSatisfy { $0 == 120 })
}

@Test func qrcKeepsEqualTimeOrderAndLineOnlyRecords() throws {
    let text = "\u{FEFF}[ti:fixture]\r\n[2000,500]A(2000,500)\r\n[1000,500]B\r\n[2000,500]C(2000,500)\r\n[0,0]SKIP"
    let parsed = try #require(MusicLyrics.parseQRC(text, platform: .qq))
    #expect(parsed.synced)
    #expect(parsed.lines.map(\.text) == ["B", "A", "C"])
    #expect(parsed.lines.map(\.time) == [1, 2, 2])
    // A line-only record keeps its interval without inventing individual word timing.
    #expect(parsed.lines.first?.endTime == 1.5)
    #expect(parsed.lines.first?.words == nil)
    #expect(parsed.lines[1].words?.map(\.time) == [2])
    #expect(parsed.lines[2].words?.map(\.endTime) == [2.5])
}

@Test func qrcXMLRequiresOnePayloadAtTheExpectedPath() {
    let leaf = "<Lyric_1 LyricContent='[2000,500]A(2000,500)'/>"
    let correct = "<QrcInfos><LyricInfo>\(leaf)</LyricInfo></QrcInfos>"
    #expect(MusicLyrics.parseQRC(correct, platform: .qq)?.lines.map(\.text) == ["A"])

    for invalid in [
        "<QrcInfos><LyricInfo>\(leaf)\(leaf)</LyricInfo></QrcInfos>",
        "<QrcInfos><Other><LyricInfo>\(leaf)</LyricInfo></Other></QrcInfos>",
        "<QrcInfos><LyricInfo><Lyric_1/></LyricInfo></QrcInfos>",
        "<Other><LyricInfo>\(leaf)</LyricInfo></Other>",
    ] {
        #expect(MusicLyrics.parseQRC(invalid, platform: .qq) == nil, Comment(rawValue: invalid))
    }
}
