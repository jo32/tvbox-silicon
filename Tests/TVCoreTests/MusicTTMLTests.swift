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
    <p begin="2s" end="5s"><span begin="2s" end="3s">你</span><span ttm:role="x-bg"><span begin="3s" end="4s">好</span></span><span ttm:role="x-translation">Hello</span><span ttm:role="x-roman">ni hao</span></p>
    """), platform: .netease))
    #expect(lyrics.lines[0].text == "你好")
    #expect(lyrics.lines[0].translation == "Hello")
    #expect(lyrics.lines[0].words?.map(\.text) == ["你", "好"])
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

private struct WordLyricsTransport: MusicTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        #expect(url.path == "/api/song/lyric")
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(URLQueryItem(name: "lv", value: "1")))
        #expect(query.contains(URLQueryItem(name: "tv", value: "1")))
        #expect(query.contains(URLQueryItem(name: "yv", value: "1")))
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
