import Foundation
import Testing
@testable import TVCore

// MARK: - Lyrics in the app's Chinese script (#3838)

@Test func lyricsFollowTheAppsChineseScript() {
    #expect(MusicLyrics.script(forAppLanguage: "zh-Hant") == .traditional)
    #expect(MusicLyrics.script(forAppLanguage: "zh-Hans") == .simplified)
    for language in ["en", "ja", "ko"] { #expect(MusicLyrics.script(forAppLanguage: language) == .original) }

    let simplified = MusicLyrics(lines: [MusicLyricLine(time: 1.5, text: "后来我总算学会了如何去爱"), MusicLyricLine(time: 4, text: ""),
                                         MusicLyricLine(time: 6.25, text: "头发很长 干杯")], synced: true, platform: .qq)
    let traditional = simplified.written(in: .traditional)
    #expect(traditional.lines.map(\.text) == ["後來我總算學會了如何去愛", "", "頭髮很長 乾杯"])
    // Only the words change: timing, sync and the catalog stay.
    #expect(traditional.lines.map(\.time) == [1.5, 4, 6.25] && traditional.synced && traditional.platform == .qq)
    #expect(traditional.written(in: .simplified).lines.map(\.text) == simplified.lines.map(\.text))
    #expect(simplified.written(in: .original) == simplified)
}

@Test func lyricsInOtherLanguagesKeepTheirCharacters() {
    // A Japanese song keeps its kanji; its Chinese translation follows the app.
    let japanese = MusicLyrics(lines: [MusicLyricLine(time: 0, text: "桜の花が舞い散る", translation: "樱花飞舞飘散"),
                                       MusicLyricLine(time: 3, text: "君の声を聞かせて", translation: "让我听听你的声音")], synced: true, platform: .netease)
    let shown = japanese.written(in: .traditional)
    #expect(shown.lines.map(\.text) == japanese.lines.map(\.text))
    #expect(shown.lines.map(\.translation) == ["櫻花飛舞飄散", "讓我聽聽你的聲音"])
    // Korean and English words are left as they are.
    let korean = MusicLyrics(lines: [MusicLyricLine(time: 0, text: "사랑해 永遠")], synced: false, platform: .qq)
    #expect(korean.written(in: .traditional) == korean)
    let english = MusicLyrics(lines: [MusicLyricLine(time: 0, text: "Hello, it's me", translation: "你好，是我")], synced: true, platform: .qq)
    #expect(english.written(in: .traditional).lines == [MusicLyricLine(time: 0, text: "Hello, it's me", translation: "你好，是我")])
    // A Chinese song that quotes a Japanese line is still Chinese.
    #expect(MusicLyrics.isChinese(["我们一起走过的那些日子", "那些年我们一起追的女孩", "青春是一场大雨", "即使感冒了还盼望回头再淋一次", "さよなら"]))
    #expect(!MusicLyrics.isChinese(["ありがとう 世界"]) && !MusicLyrics.isChinese(["Hello"]) && !MusicLyrics.isChinese([]))
}

/// The listener's choice of script (#3987) holds whatever the app is read in; Automatic keeps #3838's default.
@Test func aChosenLyricsScriptOverridesTheAppsLanguage() {
    for language in ["zh-Hant", "zh-Hans", "en", "ja"] {
        #expect(MusicLyrics.script(preference: .original, appLanguage: language) == MusicLyrics.script(forAppLanguage: language))
        #expect(MusicLyrics.script(preference: .traditional, appLanguage: language) == .traditional)
        #expect(MusicLyrics.script(preference: .simplified, appLanguage: language) == .simplified)
    }
    // The choice is offered only where it changes something: Chinese words, or a Chinese translation.
    #expect(MusicLyrics(lines: [MusicLyricLine(time: 0, text: "头发很长 干杯")], synced: true, platform: .qq).hasChinese)
    #expect(MusicLyrics(lines: [MusicLyricLine(time: 0, text: "Hello", translation: "你好")], synced: true, platform: .qq).hasChinese)
    #expect(!MusicLyrics(lines: [MusicLyricLine(time: 0, text: "ありがとう 世界")], synced: true, platform: .qq).hasChinese)
    #expect(!MusicLyrics(lines: [MusicLyricLine(time: 0, text: "Hello")], synced: false, platform: .qq).hasChinese)
}

// MARK: - Go to Album (#3862)

@Test func catalogSongsCarryTheirAlbumsID() throws {
    let qq = try JSONDecoder().decode(JSONValue.self, from: Data("""
    {"mid":"004Z8Ihr0JIu5s","title":"七里香","singer":[{"name":"周杰伦"}],"album":{"mid":"003DFRzD192KKD","name":"七里香"},"interval":299}
    """.utf8))
    #expect(QQMusicCatalog.track(qq)?.albumIDs == [.qq: "003DFRzD192KKD"])
    let netease = try JSONDecoder().decode(JSONValue.self, from: Data("""
    {"id":186001,"name":"七里香","ar":[{"name":"周杰伦"}],"al":{"id":18903,"name":"七里香","picUrl":"http://p1.music.126.net/a.jpg"},"dt":299000}
    """.utf8))
    #expect(NeteaseMusicCatalog.track(netease)?.albumIDs == [.netease: "18903"])
    let loose = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"id":1,"name":"Demo","ar":[{"name":"A"}],"al":{"id":0,"name":""}}"#.utf8))
    #expect(NeteaseMusicCatalog.track(loose)?.albumIDs == nil)

    // One recording in both catalogs keeps both albums.
    let merged = MusicMatching.merge([[QQMusicCatalog.track(qq)!], [NeteaseMusicCatalog.track(netease)!]])
    #expect(merged.count == 1 && merged[0].albumIDs == [.qq: "003DFRzD192KKD", .netease: "18903"])
    let album = try #require(MusicAlbumLookup.known(merged[0]))
    #expect(album.kind == .album && album.platform == .qq && album.collectionID == "003DFRzD192KKD" && album.title == "七里香")
}

@Test func coverNavigationNeedsAnAlbumIDAndBuildsItsAlbumTarget() throws {
    var track = MusicTrack(platform: .qq, songID: "x", title: "Song", artists: ["Artist"], album: "Album")
    #expect(!MusicAlbumLookup.hasAlbumID(track))
    #expect(MusicAlbumLookup.known(track) == nil)

    track.albumIDs = [.qq: ""]
    #expect(!MusicAlbumLookup.hasAlbumID(track))
    track.albumIDs = [.qq: "album-1"]
    #expect(MusicAlbumLookup.hasAlbumID(track))

    let target = try #require(MusicAlbumLookup.known(track))
    #expect(target.kind == .album && target.platform == .qq && target.collectionID == "album-1")
}

private struct FakeAlbums: MusicCollectionSource {
    let platform: MusicPlatform
    let found: [MusicCollection]
    func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] { found }
    func tracks(of collection: MusicCollection) async throws -> [MusicTrack] { [] }
}

@Test func aSavedSongFindsItsAlbumBySearch() async {
    // Saved before album IDs were kept: only the album's name.
    var saved = MusicTrack(platform: .qq, songID: "x", title: "晴天", artists: ["周杰伦"], album: "叶惠美")
    #expect(MusicAlbumLookup.canLook(saved) && MusicAlbumLookup.known(saved) == nil)
    let someoneElse = MusicCollection(kind: .album, platform: .qq, collectionID: "1", title: "叶惠美", subtitle: "翻唱合集")
    let theirs = MusicCollection(kind: .album, platform: .qq, collectionID: "2", title: "叶惠美", subtitle: "周杰伦")
    let netease = MusicCollection(kind: .album, platform: .netease, collectionID: "3", title: "叶惠美", subtitle: "周杰伦")
    #expect(await MusicAlbumLookup.find(saved, in: [FakeAlbums(platform: .qq, found: [someoneElse, theirs])]) == theirs)
    // QQ lists only other artists' albums of that name: NetEase's is taken.
    #expect(await MusicAlbumLookup.find(saved, in: [FakeAlbums(platform: .qq, found: [someoneElse]), FakeAlbums(platform: .netease, found: [netease])]) == netease)
    #expect(await MusicAlbumLookup.find(saved, in: [FakeAlbums(platform: .qq, found: [someoneElse])]) == nil)
    saved.album = nil
    #expect(!MusicAlbumLookup.canLook(saved))
}
