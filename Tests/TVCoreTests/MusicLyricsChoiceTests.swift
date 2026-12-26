import Foundation
import Testing
@testable import TVCore

// MARK: - Choosing other lyrics and timing them (#3995)

/// A catalog with fixed search results and lyrics by song ID.
private struct FakeLyricsCatalog: MusicCatalogSource, MusicLyricsSource {
    let platform: MusicPlatform
    var results: [MusicTrack] = []
    var lyrics: [String: MusicLyrics] = [:]
    var fails = false
    func search(_ query: String, page: Int) async throws -> [MusicTrack] {
        if fails { throw MusicProviderError.invalidResponse("down") }
        return results
    }
    func lyrics(songID: String) async throws -> MusicLyrics? { lyrics[songID] }
}

private func song(_ platform: MusicPlatform, _ id: String, _ title: String, _ artist: String, _ duration: Double? = nil) -> MusicTrack {
    MusicTrack(platform: platform, songID: id, title: title, artists: [artist], duration: duration)
}

@Test func lyricsSearchPutsTheClosestEntriesFirst() async {
    let playing = song(.qq, "0", "晴天", "周杰伦", 269)
    let qq = FakeLyricsCatalog(platform: .qq, results: [
        song(.qq, "q1", "晴天 (Live)", "周杰伦", 300),
        song(.qq, "q2", "晴天", "群星", 250),
        song(.qq, "q3", "晴天", "周杰伦", 270),
    ])
    let netease = FakeLyricsCatalog(platform: .netease, results: [
        song(.netease, "n1", "晴天", "周杰伦", 269),
        song(.netease, "n2", "雨天", "孙燕姿"),
    ])
    let found = await MusicLyricsSearch(catalogs: [qq, netease]).candidates("晴天 周杰伦", near: playing)
    // Same title, artist and length first (QQ's list place 2 against NetEase's place 0: the closer one leads by its
    // place), then the same title and artist, then title only, then the rest.
    #expect(found.map(\.id) == ["netease:n1", "qq:q3", "qq:q1", "qq:q2", "netease:n2"])
    #expect(found.first?.platform == .netease && found.first?.duration == 269)
}

@Test func lyricsSearchOrdersEqualMatchesByLengthCloseness() async {
    // #10054: entries that match the title and artist equally read in length order, nearest the song first,
    // not in the catalog's own order, where their lengths looked shuffled.
    let playing = song(.qq, "0", "晴天", "周杰伦", 269)
    let qq = FakeLyricsCatalog(platform: .qq, results: [
        song(.qq, "far", "晴天", "周杰伦", 274),
        song(.qq, "near", "晴天", "周杰伦", 270),
        song(.qq, "mid", "晴天", "周杰伦", 265),
    ])
    let found = await MusicLyricsSearch(catalogs: [qq]).candidates("晴天 周杰伦", near: playing)
    #expect(found.map(\.id) == ["qq:near", "qq:mid", "qq:far"])
}

@Test func lyricsSearchKeepsCatalogsTakingTurnsWithoutASong() {
    let a = [MusicLyricsCandidate(platform: .qq, songID: "1", title: "A", artists: []),
             MusicLyricsCandidate(platform: .qq, songID: "2", title: "B", artists: [])]
    let b = [MusicLyricsCandidate(platform: .netease, songID: "1", title: "C", artists: []),
             MusicLyricsCandidate(platform: .qq, songID: "1", title: "A again", artists: [])]
    let ranked = MusicLyricsSearch.ranked([a, b], near: nil)
    #expect(ranked.map(\.id) == ["qq:1", "netease:1", "qq:2"])
}

@Test func lyricsSearchSkipsACatalogThatFails() async {
    let qq = FakeLyricsCatalog(platform: .qq, fails: true)
    let netease = FakeLyricsCatalog(platform: .netease, results: [song(.netease, "n1", "晴天", "周杰伦")])
    let found = await MusicLyricsSearch(catalogs: [qq, netease]).candidates("晴天", near: nil)
    #expect(found.map(\.id) == ["netease:n1"])
    #expect(await MusicLyricsSearch(catalogs: [qq, netease]).candidates("  ", near: nil).isEmpty)
}

@Test func chosenLyricsLoadFromTheirCatalog() async {
    let lines = MusicLyrics(lines: [MusicLyricLine(time: 1, text: "故事的小黄花")], synced: true, platform: .netease)
    let netease = FakeLyricsCatalog(platform: .netease, lyrics: ["n1": lines])
    let search = MusicLyricsSearch(catalogs: [FakeLyricsCatalog(platform: .qq), netease])
    #expect(await search.lyrics(for: MusicLyricsCandidate(platform: .netease, songID: "n1", title: "晴天", artists: [])) == lines)
    #expect(await search.lyrics(for: MusicLyricsCandidate(platform: .netease, songID: "n2", title: "晴天", artists: [])) == nil)
    #expect(await search.lyrics(for: MusicLyricsCandidate(platform: .kuwo, songID: "n1", title: "晴天", artists: [])) == nil)
}

@Test func lyricsOffsetsAndChoicesAreKeptPerSong() throws {
    let suite = "MusicLyricsPreferencesTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = MusicLyricsPreferences(defaults: defaults)

    #expect(preferences.offset(for: "qq:1") == 0)
    #expect(preferences.setOffset(0.5 + 0.5 + 0.1 + 0.2, for: "qq:1") == 1.3)
    #expect(preferences.setOffset(-12, for: "qq:2") == -10)
    #expect(preferences.offset(for: "qq:1") == 1.3 && preferences.offset(for: "qq:2") == -10)
    // Back to 0 forgets the song.
    #expect(preferences.setOffset(0.04, for: "qq:1") == 0)
    #expect((defaults.dictionary(forKey: MusicLyricsPreferences.offsetsKey) as? [String: Double]) == ["qq:2": -10])

    let choice = MusicLyricsCandidate(platform: .netease, songID: "n1", title: "晴天", artists: ["周杰伦"], album: "叶惠美", duration: 269)
    #expect(preferences.choice(for: "qq:1") == nil)
    preferences.setChoice(choice, for: "qq:1")
    #expect(preferences.choice(for: "qq:1") == choice)
    #expect(preferences.choice(for: "qq:2") == nil)
    preferences.setChoice(nil, for: "qq:1")
    #expect(preferences.choice(for: "qq:1") == nil)
}

@Test func anOffsetMovesTheLineBeingSung() {
    let lyrics = MusicLyrics(lines: [MusicLyricLine(time: 10, text: "a"), MusicLyricLine(time: 20, text: "b")], synced: true, platform: .qq)
    // The session asks for the line at the position plus the offset: lyrics 1.5 s earlier show "b" from 18.5 s.
    #expect(lyrics.index(at: 18.5 + 0) == 0)
    #expect(lyrics.index(at: 18.5 + MusicLyricsPreferences.clamped(1.5)) == 1)
    #expect(lyrics.index(at: 21 + MusicLyricsPreferences.clamped(-1.5)) == 0)
}
