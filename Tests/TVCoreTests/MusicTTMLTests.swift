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

private func ttml(_ content: String) -> String {
    "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"><body><div>\(content)</div></body></tt>"
}

@Test func ttmlKeepsTranslationsApartFromSungAndBackgroundWords() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("""
    <p begin="2s" end="5s" ttm:agent="v1"><span begin="2s" end="3s">你</span><span ttm:role="x-bg" ttm:agent="v2"><span begin="3s" end="4s">好</span><span ttm:role="x-translation">Good</span><span ttm:role="x-roman">hao</span></span><span ttm:role="x-translation">You</span><span ttm:role="x-roman">ni</span></p>
    """), platform: .netease))
    #expect(lyrics.lines.map(\.text) == ["你", "好"])
    #expect(lyrics.lines.map(\.time) == [2, 3])
    #expect(lyrics.lines[0].translation == "You" && lyrics.lines[0].romanization == "ni")
    #expect(lyrics.lines[0].words?.map(\.text) == ["你"])
    #expect(lyrics.lines[0].isBackground != true && lyrics.lines[0].agent == "v1")
    #expect(lyrics.lines[1].translation == "Good" && lyrics.lines[1].romanization == "hao")
    #expect(lyrics.lines[1].words?.map(\.text) == ["好"])
    #expect(lyrics.lines[1].isBackground == true && lyrics.lines[1].agent == "v2")
}

@Test func ttmlRejectsMalformedXMLAndDoesNotRenderMarkupAsLyrics() {
    for bad in ["<tt><body><p>Broken</body></tt>", "<html><body>Not TTML</body></html>",
                "<!DOCTYPE tt [<!ENTITY x 'expanded'>]><tt><body><p>&x;</p></body></tt>",
                ttml("<p begin=\"NaNs\" end=\"4s\">Bad time</p>"),
                ttml("<p begin=\"4s\" end=\"2s\">Reversed time</p>")] {
        #expect(MusicLyrics.parse(bad, platform: .qq) == nil)
    }
}

@Test func ttmlRejectsOversizedDocumentsAndDeepNesting() {
    let huge = ttml("<p>" + String(repeating: "a", count: 1_048_576) + "</p>")
    #expect(MusicLyrics.parse(huge, platform: .qq) == nil)
    let deep = ttml("<p>" + String(repeating: "<span>", count: 80) + "words" + String(repeating: "</span>", count: 80) + "</p>")
    #expect(MusicLyrics.parse(deep, platform: .qq) == nil)
}

@Test func yrcCatalogWordsUseMillisecondsAndKeepTranslations() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"code":200,"lrc":{"lyric":"[00:02.00]Hello world"},"yrc":{"lyric":"[2000,3000](2000,1000,0)Hello (3000,2000,0)world"},"tlyric":{"lyric":"[00:02.00]你好世界"}}"#.utf8))
    let lyrics = try #require(NeteaseMusicCatalog.parseLyrics(json))
    #expect(lyrics.lines[0].text == "Hello world")
    #expect(lyrics.lines[0].words?.map(\.time) == [2, 3])
    #expect(lyrics.lines[0].words?.map(\.endTime) == [3, 5])
    #expect(lyrics.lines[0].translation == "你好世界")
    #expect(lyrics.index(at: 5) == 0)
}

@Test func yrcMalformedTimingKeepsTheCatalogLRCFallback() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"code":200,"lrc":{"lyric":"[00:02.00]Still readable"},"yrc":{"lyric":"[2000,3000](2000,0,0)Still readable"}}"#.utf8))
    let lyrics = try #require(NeteaseMusicCatalog.parseLyrics(json))
    #expect(lyrics.lines[0].text == "Still readable")
    #expect(lyrics.lines[0].words == nil)
}

@Test func importedLRCReadsTheFirstStampInLocalFileEncodings() throws {
    let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    for encoding in [String.Encoding.utf16, gb] {
        let data = try #require("[00:00.00]晴天".data(using: encoding))
        let lyrics = try #require(MusicLyrics.parseImportedLRC(data))
        #expect(lyrics.index(at: 0) == 0)
        #expect(lyrics.plainText == "晴天")
    }
}

@Test func importedLRCKeepsAnOpeningSingerLabel() throws {
    let lyrics = try #require(MusicLyrics.parseImportedLRC(Data("[00:01]男：你好\n[00:02]下一句".utf8)))
    #expect(lyrics.lines.map(\.text) == ["男：你好", "下一句"])
}

@Test func importedLRCSkipsTheWholeLineWhenARepeatedStampIsInvalid() {
    let bad = "[00:01][00:75]"
    #expect(MusicLyrics.parseImportedLRC(Data(bad.utf8)) == nil)
    let lyrics = MusicLyrics.parseImportedLRC(Data("\(bad)Broken\n[00:03]Next".utf8))
    #expect(lyrics?.plainText == "Next")
}

@Test func activeLyricsRetainLegacyLRCIntervalsAndSimultaneousTimestamps() throws {
    let lyrics = try #require(MusicLyrics.parse("[00:01.00]First voice\n[00:01.00]Second voice\n[00:04.00]Next line", platform: .qq))
    #expect(lyrics.activeIndices(at: 0).isEmpty)
    #expect(lyrics.activeIndices(at: 1) == [0, 1])
    #expect(lyrics.activeIndices(at: 3.99) == [0, 1])
    #expect(lyrics.index(at: 3.99) == 1)
    #expect(lyrics.activeIndices(at: 4) == [2])
    #expect(lyrics.activeIndices(at: 100) == [2])
    let plain = try #require(MusicLyrics.parse("Unsynced words", platform: .qq))
    #expect(plain.activeIndices(at: 100).isEmpty)
}
