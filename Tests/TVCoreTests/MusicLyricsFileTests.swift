import Foundation
import Testing
@testable import TVCore

/// Import Lyrics File… (#7157): TTML and timed LRC, and nothing without times.
@Test func aPickedLyricsFileIsReadWithItsTimes() throws {
    let lrc = try #require(MusicLyrics.parseFile("\u{FEFF}[ti:Song]\n[00:01.00]First line\n[00:05.50]Second line"))
    #expect(lrc.synced)
    #expect(lrc.lines.map(\.text) == ["First line", "Second line"])
    #expect(lrc.lines.map(\.time) == [1, 5.5])
    #expect(MusicLyrics.parseFile("First line\nSecond line") == nil)
    #expect(MusicLyrics.parseFile("1\n00:00:01,000 --> 00:00:04,000\nA subtitle") == nil)
    #expect(MusicLyrics.parseFile("<html><body>Not lyrics</body></html>") == nil)
}

@Test func aLyricsFileIsReadInTheEncodingsPeopleHave() throws {
    let text = "[00:01.00]\u{6674}\u{5929}"
    let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    #expect(MusicLyrics.text(of: Data(text.utf8)) == text)
    let chinese = try #require(text.data(using: gb)), wide = try #require(text.data(using: .utf16))
    #expect(MusicLyrics.text(of: chinese) == text)
    #expect(MusicLyrics.text(of: wide) == text)
}
