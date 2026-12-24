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

@Test func ttmlWordsKeepSpacesEntitiesAndAbsoluteMediaTimes() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("""
    <p begin="01:02.500" end="01:05.000"><span begin="01:02.500" end="01:03.500">You</span> <span begin="01:03.500" end="01:05.000">&amp; me</span></p>
    """), platform: .qq))
    let line = try #require(lyrics.lines.first)
    let words = try #require(line.words)
    #expect(line.text == "You & me")
    #expect(words.map(\.text).joined() == line.text)
    #expect(words.map(\.time) == [62.5, 63.5])
    #expect(words.map(\.endTime) == [63.5, 65])
    #expect(line.endTime == 65)
    // As with LRC, the last line stays current once it is sung.
    #expect(lyrics.index(at: 65) == 0)
    #expect(words[0].progress(at: 62) == 0)
    #expect(words[0].progress(at: 63) == 0.5)
    #expect(words[0].progress(at: 70) == 1)
    // Seeking backwards must recompute the sweep rather than retaining an animation's state.
    #expect(words[0].progress(at: 62.75) == 0.25)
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

@Test func ttmlParsesPrefixedElementsDurationsAndNestedWordSpans() throws {
    let lyrics = try #require(MusicLyrics.parse("""
    <t:tt xmlns:t="http://www.w3.org/ns/ttml"><t:body><t:div begin="1h">
    <t:p begin="01:00:02.250" dur="1750ms"><t:span begin="3602.25s" dur="0.5s"><t:span>A</t:span></t:span> <t:span begin="3602.75s" end="3604s">song</t:span></t:p>
    </t:div></t:body></t:tt>
    """, platform: .qq))
    #expect(lyrics.lines[0].time == 3602.25)
    #expect(lyrics.lines[0].endTime == 3604)
    #expect(lyrics.lines[0].words?.map(\.time) == [3602.25, 3602.75])
    #expect(lyrics.lines[0].words?.map(\.endTime) == [3602.75, 3604])
}

@Test func ttmlLineTimingAndUntimedTextHaveReadableFallbacks() throws {
    let lines = try #require(MusicLyrics.parse(ttml("<p begin=\"2s\" end=\"4s\">Only a line<br/>and a break</p>"), platform: .qq))
    #expect(lines.synced && lines.lines[0].words == nil)
    #expect(lines.lines[0].text == "Only a line\nand a break")
    let plain = try #require(MusicLyrics.parse(ttml("<p>First line</p><p>Next line</p>"), platform: .qq))
    #expect(!plain.synced)
    #expect(plain.plainText == "First line\nNext line")
}

@Test func ttmlRejectsMalformedXMLAndDoesNotRenderMarkupAsLyrics() {
    for bad in ["<tt><body><p>Broken</body></tt>", "<html><body>Not TTML</body></html>",
                "<!DOCTYPE tt [<!ENTITY x 'expanded'>]><tt><body><p>&x;</p></body></tt>",
                ttml("<p begin=\"NaNs\" end=\"4s\">Bad time</p>"),
                ttml("<p begin=\"4s\" end=\"2s\">Reversed time</p>")] {
        #expect(MusicLyrics.parse(bad, platform: .qq) == nil)
    }
}

@Test func ttmlInvalidWordTimingFallsBackWithoutLosingText() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("""
    <p begin="2s" end="4s"><span begin="3s" end="2s">Still</span> <span>readable</span></p>
    """), platform: .qq))
    #expect(lyrics.lines[0].text == "Still readable")
    #expect(lyrics.lines[0].words == nil)
}

@Test func ttmlSortsLinesAndKeepsTheLastLineThroughInstrumentalGaps() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("""
    <p begin="8s" end="9s">Later</p><p begin="2s" end="4s">Earlier</p>
    """), platform: .qq))
    #expect(lyrics.lines.map(\.text) == ["Earlier", "Later"])
    #expect(lyrics.index(at: 2) == 0)
    #expect(lyrics.index(at: 1.99) == nil)
    #expect(lyrics.index(at: 4) == 0)
    #expect(lyrics.index(at: 7.99) == 0)
    #expect(lyrics.index(at: 8) == 1)
    #expect(lyrics.index(at: .nan) == nil)
    #expect(lyrics.index(at: .infinity) == nil)
}

@Test func ttmlRejectsOversizedDocumentsAndDeepNesting() {
    let huge = ttml("<p>" + String(repeating: "a", count: 1_048_576) + "</p>")
    #expect(MusicLyrics.parse(huge, platform: .qq) == nil)
    let deep = ttml("<p>" + String(repeating: "<span>", count: 80) + "words" + String(repeating: "</span>", count: 80) + "</p>")
    #expect(MusicLyrics.parse(deep, platform: .qq) == nil)
}

@Test func ttmlUntimedSungTextDoesNotReceiveInventedWordTimes() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("""
    <p begin="2s" end="4s">Untimed <span begin="3s" end="4s">ending</span></p>
    """), platform: .qq))
    #expect(lyrics.lines[0].text == "Untimed ending")
    #expect(lyrics.lines[0].words == nil)
}

@Test func ttmlPreservesChineseSyllablesAndTheirScriptConversion() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("""
    <p begin="2s" end="4s"><span begin="2s" end="3s">头</span><span begin="3s" end="4s">发</span></p>
    """), platform: .qq))
    let converted = lyrics.written(in: .traditional)
    #expect(converted.lines[0].text == "頭髮")
    #expect(converted.lines[0].words?.map(\.text) == ["頭", "髮"])
    #expect(converted.lines[0].words?.map(\.time) == [2, 3])
}

@Test func ttmlAndLegacyLyricsSurviveSavedDownloadRoundTrips() throws {
    let old = Data(#"{"lines":[{"time":1,"text":"Old lyrics"}],"synced":true,"platform":"qq"}"#.utf8)
    let legacy = try JSONDecoder().decode(MusicLyrics.self, from: old)
    #expect(legacy.lines[0].words == nil && legacy.lines[0].endTime == nil)
    #expect(legacy.lines[0].romanization == nil && legacy.lines[0].isBackground == nil && legacy.lines[0].agent == nil)
    #expect(legacy.index(at: 200) == 0)
    let timed = try #require(MusicLyrics.parse(ttml("<p begin=\"1s\" end=\"2s\"><span begin=\"1s\" end=\"2s\">New</span></p>"), platform: .qq))
    #expect(try JSONDecoder().decode(MusicLyrics.self, from: JSONEncoder().encode(timed)) == timed)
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

/// One bad row among good ones: the plain sheet, which has every line, wins over a word sheet with a line missing.
@Test func yrcWithAMalformedRowGivesWayToTheWholeLRC() throws {
    let json: JSONValue = ["lrc": ["lyric": "[00:02.00]First\n[00:04.00]Second"],
                           "yrc": ["lyric": "[2000,1000](2000,1000,0)First\n[4000,1000](4000,3000,0)Second"]]
    #expect(try #require(NeteaseMusicCatalog.parseLyrics(json)).lines.map(\.text) == ["First", "Second"])
    let alone: JSONValue = ["yrc": ["lyric": "[2000,1000](2000,1000,0)First\n[4000,1000](4000,3000,0)Second"]]
    #expect(try #require(NeteaseMusicCatalog.parseLyrics(alone)).lines.map(\.text) == ["First"])
}

private struct WordLyricsTransport: MusicTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        #expect(url.path == "/api/song/lyric/v1")
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(URLQueryItem(name: "cp", value: "false")))
        for name in ["lv", "tv", "rv", "kv", "yv", "ytv", "yrv"] {
            #expect(query.contains(URLQueryItem(name: name, value: "0")))
        }
        #expect(query.contains(URLQueryItem(name: "id", value: "test-song")))
        return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:02.00]Hello"},"yrc":{"lyric":"[2000,1000](2000,1000,0)Hello"}}"#.utf8))
    }
}

@Test func neteaseRequestsWordTimingForThePlayingSong() async throws {
    let lyrics = try #require(try await NeteaseMusicCatalog(transport: WordLyricsTransport()).lyrics(songID: "test-song"))
    #expect(lyrics.lines[0].words?.first?.text == "Hello")
}

@Test func importedTTMLIsKeptPerSongAndClearedByCatalogChoices() throws {
    let suite = "TTMLPreferencesTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
    let preferences = MusicLyricsPreferences(defaults: defaults, imports: MusicImportedLyricsStore(folder: folder))
    let lyrics = try #require(MusicLyrics.parse(ttml("<p begin=\"1s\" end=\"2s\">Imported</p>"), platform: .ext))
    #expect(preferences.setImportedLyrics(lyrics, for: "qq:1"))
    // In a file of its own, not in user defaults.
    #expect(defaults.persistentDomain(forName: suite)?.keys.allSatisfy { $0 == MusicLyricsPreferences.choicesKey } ?? true)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    let reloaded = MusicLyricsPreferences(defaults: defaults, imports: MusicImportedLyricsStore(folder: folder))
    #expect(reloaded.importedLyrics(for: "qq:1") == lyrics)
    #expect(reloaded.importedLyrics(for: "qq:2") == nil)
    reloaded.setChoice(MusicLyricsCandidate(platform: .qq, songID: "1", title: "Song", artists: []), for: "qq:1")
    #expect(reloaded.importedLyrics(for: "qq:1") == nil)
    reloaded.setImportedLyrics(lyrics, for: "qq:1")
    #expect(reloaded.choice(for: "qq:1") == nil)
    reloaded.setImportedLyrics(nil, for: "qq:1")
    #expect(reloaded.importedLyrics(for: "qq:1") == nil)
    #expect(!reloaded.hasImportedLyrics(for: "qq:1"))
}

@Test func importedLyricsFilesHaveASizeLimitAndTheOldestGoFirst() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ImportedLyrics." + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let line = MusicLyricLine(time: 1, text: String(repeating: "a", count: 3_000))
    let lyrics = MusicLyrics(lines: [line], synced: true, platform: .ext)
    let size = try JSONEncoder().encode(lyrics).count
    // Room for two imports: saving a third removes the oldest, never the one just saved.
    let store = MusicImportedLyricsStore(folder: folder, folderLimit: size * 2 + size / 2)
    #expect(store.save(lyrics, for: "a"))
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: store.file(for: "a").path)
    #expect(store.save(lyrics, for: "b"))
    #expect(store.save(lyrics, for: "c"))
    #expect(!store.contains("a") && store.contains("b") && store.contains("c"))
    #expect(store.lyrics(for: "c") == lyrics)
    // One song's lyrics past the file limit are refused, and what was kept stays.
    let huge = MusicLyrics(lines: [MusicLyricLine(time: 1, text: String(repeating: "a", count: MusicImportedLyricsStore.fileLimit))],
                           synced: true, platform: .ext)
    #expect(!store.save(huge, for: "b"))
    #expect(store.lyrics(for: "b") == lyrics)
}

@Test func yrcSkipsUntimedCreditsAndKeepsTheSungWords() throws {
    // As NetEase sends credits for some songs: `[0,0](0,0,0)` rows, or timed ones padded with a space.
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"code":200,"lrc":{"lyric":"[00:28.48]我带"},"yrc":{"lyric":"[0,0](0,0,0) 作词 : 某人\n[0,0](0,0,0) 作曲 : 某人\n[1000,900](1000,900,0) 编曲 : 某人\n[28480,1000](28480,500,0)我(28980,500,0)带"}}"#.utf8))
    let lyrics = try #require(NeteaseMusicCatalog.parseLyrics(json))
    #expect(lyrics.lines.map(\.text) == ["编曲 : 某人", "我带"])
    #expect(lyrics.lines[1].words?.map(\.time) == [28.48, 28.98])
}

@Test func ttmlKeepsSpacesBeforeXMLLineBreaksButNotIndentationBetweenSyllables() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("<p begin=\"1s\" end=\"4s\">\n  <span begin=\"1s\" end=\"2s\">A</span> \n  <span begin=\"2s\" end=\"3s\">rain</span>\n  <span begin=\"3s\" end=\"4s\">bow</span>\n</p>"), platform: .qq))
    #expect(lyrics.lines[0].text == "A rainbow")
    #expect(lyrics.lines[0].words?.map(\.text).joined() == "A rainbow")
}

@Test func ttmlAnOverlappingShortLineDoesNotHideTheLongerVoice() throws {
    let lyrics = try #require(MusicLyrics.parse(ttml("<p begin=\"1s\" end=\"8s\">Long voice</p><p begin=\"2s\" end=\"3s\">Short voice</p>"), platform: .qq))
    #expect(lyrics.index(at: 2.5) == 1)
    #expect(lyrics.index(at: 4) == 0)
    #expect(lyrics.index(at: 8) == 0)
}

@Test func yrcZeroDurationPunctuationKeepsTheSungWordTiming() throws {
    let lyrics = try #require(MusicLyrics.parseYRC("[2000,3000](2000,0,0)（(2000,1000,0)你(3000,0,0)？(3000,2000,0)好(5000,0,0)）", platform: .netease))
    #expect(lyrics.lines[0].text == "（你？好）")
    #expect(lyrics.lines[0].words?.map(\.text) == ["（你", "？好）"])
    #expect(lyrics.lines[0].words?.map(\.endTime) == [3, 5])
}

@Test func yrcOneMalformedRowDoesNotDropTheWholeSheet() throws {
    // A word running past its line, words out of order, and a row with no word timing: each row is
    // skipped and the good lines around them keep their word timing.
    let lyrics = try #require(MusicLyrics.parseYRC("""
    [1000,1000](1000,500,0)First(1500,500,0) line
    [3000,1000](3000,2000,0)Outside
    [5000,2000](6000,500,0)Reversed(5000,500,0) words
    [8000,1000]No word timing
    [10000,1000](10000,1000,0)Last line
    """, platform: .netease))
    #expect(lyrics.lines.map(\.text) == ["First line", "Last line"])
    #expect(lyrics.lines[0].words?.map(\.time) == [1, 1.5])
    #expect(lyrics.lines[1].time == 10)
    // Nothing but malformed rows is still no lyrics, not an empty sheet.
    #expect(MusicLyrics.parseYRC("[3000,1000](3000,2000,0)Outside", platform: .netease) == nil)
}

// Format examples: https://github.com/amll-dev/amll-ttml-db/wiki/格式规范
@Test func ttmlAMLLNumericTimesDoNotClampAnIndependentBackgroundVoice() throws {
    let lyrics = try #require(MusicLyrics.parseTTML(ttml("""
    <p begin="5" end="7.722" ttm:agent="lead"><span begin="5" end="6.5">Main</span><span ttm:role="x-bg"><span begin="4" end="5">(Back </span><span begin="5" end="7.761">voice)</span></span></p>
    """), platform: .qq))
    #expect(lyrics.synced && lyrics.lines.map(\.text) == ["(Back voice)", "Main"])
    #expect(lyrics.lines[0].time == 4 && lyrics.lines[0].endTime == 7.761)
    #expect(lyrics.lines[0].words?.map(\.time) == [4, 5])
    #expect(lyrics.lines[0].words?.map(\.endTime) == [5, 7.761])
    #expect(lyrics.lines[0].isBackground == true && lyrics.lines[0].agent == "lead")
    #expect(lyrics.lines[1].time == 5 && lyrics.lines[1].endTime == 7.722)
    #expect(lyrics.lines[1].words?.map(\.text) == ["Main"])
}

@Test func ttmlInfersMissingLineTimesFromSyllablesAndInheritsSpaceAndAgent() throws {
    let lyrics = try #require(MusicLyrics.parseTTML("""
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xml:space="preserve"><body ttm:agent="singer"><div><p><span begin="1.25" end="2">A  </span><span begin="2" end="2.5">song</span></p></div></body></tt>
    """, platform: .qq))
    #expect(lyrics.synced && lyrics.lines[0].time == 1.25 && lyrics.lines[0].endTime == 2.5)
    #expect(lyrics.lines[0].text == "A  song" && lyrics.lines[0].agent == "singer")
    #expect(lyrics.lines[0].words?.map(\.text) == ["A  ", "song"])
}

@Test func ttmlLinksAppleHeadTranslationsAndTransliterationsToTheirOwnVoices() throws {
    let lyrics = try #require(MusicLyrics.parseTTML("""
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
      <head><metadata><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <translations><translation type="subtitle" xml:lang="en"><text for="L1">Rain<span ttm:role="x-bg">(Echo)</span></text><text for="unused">Not a sung line</text></translation></translations>
        <transliterations><transliteration xml:lang="ja-Latn"><text for="L1"><span begin="1" end="2">ame</span><span ttm:role="x-bg">(a)</span></text></transliteration></transliterations>
      </iTunesMetadata></metadata></head>
      <body><div><p begin="1" end="4" itunes:key="L1" ttm:agent="v1"><span begin="1" end="2">雨</span><span ttm:role="x-bg"><span begin="3" end="4">(あ)</span></span><span ttm:role="x-translation">Rain</span><span ttm:role="x-roman">ame</span></p></div></body>
    </tt>
    """, platform: .netease))
    #expect(lyrics.lines.map(\.text) == ["雨", "(あ)"])
    #expect(lyrics.lines[0].translation == "Rain" && lyrics.lines[0].romanization == "ame")
    #expect(lyrics.lines[1].translation == "(Echo)" && lyrics.lines[1].romanization == "(a)")
    #expect(lyrics.lines[0].words?.map(\.text) == ["雨"])
    #expect(lyrics.lines[1].words?.map(\.time) == [3])
}

@Test func ttmlRubyReadingsTimeTheBaseTextWithoutDuplicatingIt() throws {
    let lyrics = try #require(MusicLyrics.parseTTML("""
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:tts="http://www.w3.org/ns/ttml#styling"><body><div><p begin="27.690" end="27.950"><span tts:ruby="container"><span tts:ruby="base">所</span><span tts:ruby="textContainer"><span tts:ruby="text" begin="27.690" end="27.820">しょ</span></span></span><span tts:ruby="container"><span tts:ruby="base">詮</span><span tts:ruby="textContainer"><span tts:ruby="text" begin="27.820" end="27.880">せ</span><span tts:ruby="text" begin="27.880" end="27.950">ん</span></span></span></p></div></body></tt>
    """, platform: .qq))
    #expect(lyrics.lines[0].text == "所詮")
    #expect(lyrics.lines[0].words?.map(\.text) == ["所", "詮"])
    #expect(lyrics.lines[0].words?.map(\.time) == [27.690, 27.820])
    #expect(lyrics.lines[0].words?.map(\.endTime) == [27.820, 27.950])
}

@Test func ttmlRubyReadingsKeepTheirOwnTimingInsideAnExplicitBackgroundSpan() throws {
    let lyrics = try #require(MusicLyrics.parseTTML("""
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:tts="http://www.w3.org/ns/ttml#styling"><body><div><p begin="1" end="5"><span begin="1" end="5">Lead</span><span ttm:role="x-bg" begin="1" end="5"><span tts:ruby="container"><span tts:ruby="base">所</span><span tts:ruby="text" begin="2" dur="0.2">しょ</span></span><span tts:ruby="container"><span tts:ruby="base">詮</span><span tts:ruby="text" begin="3" end="3.2">せん</span></span><span tts:ruby="container" begin="3.3" end="3.7"><span tts:ruby="base">何</span><span tts:ruby="text" begin="3.4" end="3.5">なん</span></span><span tts:ruby="container" dur="0.4"><span tts:ruby="base">時</span><span tts:ruby="text" begin="4" end="4.2">じ</span></span></span></p></div></body></tt>
    """, platform: .qq))
    let background = try #require(lyrics.lines.first { $0.isBackground == true })
    #expect(background.text == "所詮何時")
    #expect(background.time == 1 && background.endTime == 5)
    #expect(background.words?.map(\.text) == ["所", "詮", "何", "時"])
    #expect(background.words?.map(\.time) == [2, 3, 3.3, 4])
    #expect(background.words?.map(\.endTime) == [2.2, 3.2, 3.7, 4.4])
}

@Test func ttmlInvalidParentTimingCannotBeRescuedByAChildBackgroundVoice() {
    for time in ["NaN", "Infinity", "-2", "00:60", "1:02:60", "1e309"] {
        let text = ttml("<p begin=\"\(time)\" end=\"10\"><span ttm:role=\"x-bg\"><span begin=\"2\" end=\"3\">Voice</span></span></p>")
        #expect(MusicLyrics.parseTTML(text, platform: .qq) == nil)
    }
}

@Test(arguments: ["begin=\"NaN\"", "begin=\"1e309\"", "begin=\"4\" end=\"2\"", "dur=\"0\""])
func ttmlInvalidWrapperCannotSupplyASeparateBackgroundVoice(timing: String) throws {
    let lyrics = try #require(MusicLyrics.parseTTML(ttml("""
    <p begin="1" end="5"><span begin="1" end="5">Lead</span><span \(timing)><span ttm:role="x-bg">Echo</span></span></p>
    """), platform: .qq))
    #expect(lyrics.lines.count == 1 && lyrics.lines[0].text == "Lead")
    #expect(lyrics.lines[0].words?.count == 1)
}

@Test(arguments: ["end=\"3\"", "dur=\"1\""])
func ttmlBackgroundInheritsTheClosestValidWrapperInterval(timing: String) throws {
    let lyrics = try #require(MusicLyrics.parseTTML(ttml("""
    <p begin="1" end="5"><span begin="1" end="5">Lead</span><span begin="2" \(timing) ttm:agent="v2"><span><span ttm:role="x-bg">Echo</span></span></span></p>
    """), platform: .qq))
    let background = try #require(lyrics.lines.first { $0.isBackground == true })
    #expect(background.text == "Echo" && background.time == 2 && background.endTime == 3)
    #expect(background.agent == "v2" && background.words == nil)
    #expect(lyrics.activeIndices(at: 2.5).count == 2)
    #expect(lyrics.activeIndices(at: 3.5).count == 1)
}

@Test func auxiliaryRomanizationAlignsWithWordsAndPreservesTTMLValuesWithoutAnnotatingBackgrounds() throws {
    let lyrics = try #require(MusicLyrics.parseTTML(ttml("""
    <p begin="2" end="3"><span begin="2" end="3">你</span><span ttm:role="x-roman">ni</span><span ttm:role="x-bg"><span begin="2" end="3">(啊)</span></span></p>
    <p begin="4" end="5"><span begin="4" end="5">好</span><span ttm:role="x-bg"><span begin="4" end="5">(呀)</span></span></p>
    <p begin="8" end="9"><span begin="8" end="9">远</span></p>
    """), platform: .netease))
    let updated = lyrics.addingRomanization("[00:02.10]replacement\n[00:04.20]hao\n[00:09.00]yuan")
        .addingTranslation("[00:02.00]You\n[00:04.00]Good")
    let main = updated.lines.filter { $0.isBackground != true }
    let background = updated.lines.filter { $0.isBackground == true }
    #expect(main.map(\.romanization) == ["ni", "hao", nil])
    #expect(main.map(\.translation) == ["You", "Good", nil])
    #expect(background.allSatisfy { $0.romanization == nil && $0.translation == nil })
    #expect(updated.lines.map(\.words) == lyrics.lines.map(\.words))
    #expect(updated.lines.map(\.time) == lyrics.lines.map(\.time))
}

@Test func ttmlHighlightsAllActiveVoicesWhileKeepingTheLeadScrollAnchor() throws {
    let lyrics = try #require(MusicLyrics.parseTTML(ttml("""
    <p begin="1" end="8" ttm:agent="v1">Long voice</p>
    <p begin="2" end="6" ttm:agent="v2">Duet<span ttm:role="x-bg" ttm:agent="v3"><span begin="3" end="4">Echo</span></span></p>
    """), platform: .qq))
    #expect(lyrics.lines.map(\.agent) == ["v1", "v2", "v3"])
    #expect(lyrics.activeIndices(at: 0.5).isEmpty)
    #expect(lyrics.activeIndices(at: 1.5) == [0])
    #expect(lyrics.activeIndices(at: 2.5) == [0, 1])
    #expect(lyrics.activeIndices(at: 3.5) == [0, 1, 2])
    #expect(lyrics.index(at: 3.5) == 1)
    #expect(lyrics.activeIndices(at: 4) == [0, 1])
    #expect(lyrics.activeIndices(at: 6) == [0])
    #expect(lyrics.index(at: 6) == 0)
    #expect(lyrics.activeIndices(at: 8).isEmpty)
    #expect(lyrics.index(at: 8) == 0)
    #expect(lyrics.activeIndices(at: .nan).isEmpty)
    #expect(lyrics.activeIndices(at: .infinity).isEmpty)
    #expect(try JSONDecoder().decode(MusicLyrics.self, from: JSONEncoder().encode(lyrics)) == lyrics)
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

@Test func ttmlSpacePreservationInheritsAndCanBeResetWithinTheDocument() throws {
    let lyrics = try #require(MusicLyrics.parseTTML("""
    <tt xmlns="http://www.w3.org/ns/ttml" xml:space="preserve"><body><div><p begin="1" end="2"><span begin="1" end="2">  A  </span></p><p begin="3" end="4" xml:space="default"><span begin="3" end="4">  B  </span></p><p begin="5" end="6" xml:space="default"><span begin="5" end="6" xml:space="preserve">  C  </span></p></div></body></tt>
    """, platform: .qq))
    #expect(lyrics.lines.map(\.text) == ["  A  ", "B", "  C  "])
    #expect(lyrics.lines.map { $0.words?.map(\.text).joined() } == ["  A  ", "B", "  C  "])
}

@Test func ttmlInvalidNestedDurationsDoNotInheritInventedWordTiming() throws {
    for duration in ["NaN", "Infinity", "-1", "0"] {
        let lyrics = try #require(MusicLyrics.parseTTML(ttml("""
        <p begin="1" end="4"><span begin="1" end="4"><span dur="\(duration)">Readable</span></span></p>
        """), platform: .qq))
        #expect(lyrics.lines[0].text == "Readable")
        #expect(lyrics.lines[0].words == nil)
    }
    #expect(MusicLyrics.parseTTML(ttml("<p begin=\"1e308\" dur=\"1e308\">Overflow</p>"), platform: .qq) == nil)
}

@Test func ttmlIncompleteTimingRemainsUnsyncedWithoutInventingAnInterval() throws {
    let lyrics = try #require(MusicLyrics.parseTTML(ttml("""
    <p>Untimed</p><p begin="2" end="3">Timed</p>
    """), platform: .qq))
    #expect(!lyrics.synced && lyrics.lines.map(\.text) == ["Untimed", "Timed"])
    #expect(lyrics.lines[0].time == 0 && lyrics.lines[0].endTime == nil && lyrics.lines[0].words == nil)
    #expect(lyrics.activeIndices(at: 2.5).isEmpty)
}

@Test func timedLyricAutoDetectionKeepsTheRealYRCAndQRCTimelines() throws {
    let yrc = try #require(MusicLyrics.parse("\u{FEFF}[2000,2000](2000,1000,0)Hello (3000,1000,0)world", platform: .netease))
    let qrc = try #require(MusicLyrics.parse("[2000,2000]Hello (2000,1000)world(3000,1000)", platform: .qq))
    #expect(yrc.lines[0].text == "Hello world" && qrc.lines[0].text == "Hello world")
    #expect(yrc.lines[0].words?.map(\.time) == [2, 3])
    #expect(qrc.lines[0].words?.map(\.time) == [2, 3])
    #expect(yrc.lines[0].endTime == 4 && qrc.lines[0].endTime == 4)
    for bad in ["[2000,1000](2000,2000,0)Outside", "[2000,1000]Outside(2000,2000)",
                "[2000,2000](3000,500,0)Reversed(2000,500,0)Words"] {
        #expect(MusicLyrics.parse(bad, platform: .qq) == nil)
    }
}

@Test func jsonCreditRecordsNeverSurfaceAsLyrics() {
    // Some catalogs answer with JSON credit records for a song with no lyric sheet (#8804).
    let credits = #"{"t":-1,"c":[{"tx":"作詞: "},{"tx":"Tim Henson"},{"tx":"/"},{"tx":"Nick Sampson"}]}"#
    #expect(MusicLyrics.parse(credits, platform: .qq) == nil)
    #expect(MusicLyrics.parse("\(credits)\n\(credits)", platform: .netease) == nil)
    #expect(MusicLyrics.parse("[\(credits),\(credits)]", platform: .qq) == nil)
    // Ordinary unsynced lyrics still show.
    let plain = try? MusicLyrics.parse("Unsynced words", platform: .qq)
    #expect(plain?.plainText == "Unsynced words" && plain?.synced == false)
}
