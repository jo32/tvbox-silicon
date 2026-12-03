import Foundation
import Testing
@testable import TVCore

@Test func ttmlLyricsUseTheSungWordsAndTheirLineTimes() throws {
    let text = """
    <?xml version="1.0" encoding="UTF-8"?>
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
      <head><metadata><ttm:title>Not a lyric</ttm:title></metadata></head>
      <body dur="12s"><div>
        <p begin="00:02.000" end="00:05.000"><span begin="00:02.000" end="00:03.000">Hello</span> <span begin="00:03.000" end="00:05.000">world</span></p>
        <p begin="00:08.000" end="00:10.000"><span begin="00:08.000" end="00:09.000">你</span><span begin="00:09.000" end="00:10.000">好</span></p>
      </div></body>
    </tt>
    """
    let lyrics = try #require(MusicLyrics.parse(text, platform: .netease))
    #expect(lyrics.synced)
    #expect(lyrics.lines.map(\.text) == ["Hello world", "你好"])
    #expect(lyrics.lines.map(\.time) == [2, 8])
    #expect(lyrics.index(at: 1) == nil)
    #expect(lyrics.index(at: 3) == 0)
    #expect(lyrics.index(at: 8.5) == 1)
}
