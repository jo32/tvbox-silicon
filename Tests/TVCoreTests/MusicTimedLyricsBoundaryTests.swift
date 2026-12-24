import Testing
@testable import TVCore

// Synthetic marker text only; this exercises the parser, not a real lyric sheet or playback.
@Test(arguments: [
    "[1000,3000](2500,0,0)!(2000,500,0)A",
    "[1000,3000](1000,500,0)A(2500,0,0)!(2000,500,0)B",
    "[1000,3000](1000,500,0)A(2500,0,0)!(2000,0,0)?",
])
func yrcRejectsBackwardStartsAcrossZeroDurationMarkers(row: String) throws {
    #expect(MusicLyrics.parseYRC(row, platform: .netease) == nil)
    #expect(MusicLyrics.parseYRC(row, platform: .netease, whole: true) == nil)
    #expect(MusicLyrics.parse(row, platform: .netease) == nil)

    // A malformed row remains isolated: the tolerant parser keeps valid rows, while the whole-sheet
    // mode asks its caller to use a complete fallback instead of silently dropping a row.
    let sheet = """
        [0,500](0,500,0)A
        \(row)
        [5000,500](5000,500,0)B
        """
    let partial = try #require(MusicLyrics.parseYRC(sheet, platform: .netease))
    #expect(partial.lines.map(\.text) == ["A", "B"])
    #expect(partial.lines.map(\.time) == [0, 5])
    #expect(MusicLyrics.parseYRC(sheet, platform: .netease, whole: true) == nil)
}

@Test func yrcAllowsEqualStartsAndTerminalZeroDurationMarkers() throws {
    let row = "[7000,1000](7000,0,0)!(7000,500,0)A(7500,0,0)·(7500,500,0)B(8000,0,0)?"
    let lyrics = try #require(MusicLyrics.parseYRC(row, platform: .netease, whole: true))
    #expect(lyrics.lines.count == 1)
    #expect(lyrics.lines.first?.text == "!A·B?")
    #expect(lyrics.lines.first?.endTime == 8)
    #expect(lyrics.lines.first?.words?.map(\.text) == ["!A", "·B?"])
    #expect(lyrics.lines.first?.words?.map(\.time) == [7, 7.5])
    #expect(lyrics.lines.first?.words?.map(\.endTime) == [7.5, 8])
}
