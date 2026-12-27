import Foundation
import Testing
@testable import TVCore

private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
private func song(_ title: String, _ id: String, duration: Double = 200) -> MusicTrack {
    MusicTrack(platform: .qq, songID: id, title: title, artists: ["A"], duration: duration)
}

// MARK: - Lyrics

@Test func lrcParsesStampsOffsetsAndTranslations() throws {
    let lrc = [
        "[ti:晴天]", "[ar:周杰伦]", "[offset:500]", "[00:00.00]晴天 - 周杰伦", "[00:03.37]词：周杰伦", "[00:15.00] 编曲 : 钟兴民", "[00:20.00]吉他：蔡科俊 Again",
        "[00:28.00]晴天的前奏",
        "[00:29.50][01:40.120]故事的小黄花", "[00:33.8]从出生那年就飘着", "[00:40:00]", "[00:41.00]", "[00:45.00]It's here",
    ].joined(separator: "\n")
    let lyrics = try #require(MusicLyrics.parse(lrc, translation: "[00:29.60]The little yellow flowers\n[00:33.80]//", platform: .qq))
    #expect(lyrics.synced)
    // The title and credits at the start are dropped; the first sung line leads.
    #expect(lyrics.lines.map(\.text) == ["晴天的前奏", "故事的小黄花", "从出生那年就飘着", "", "It's here", "故事的小黄花"])
    // [offset:500] shows lyrics half a second earlier.
    #expect(abs(lyrics.lines[1].time - 29.0) < 0.001 && abs(lyrics.lines[5].time - 99.62) < 0.001)
    #expect(abs(lyrics.lines[2].time - 33.3) < 0.001)
    #expect(lyrics.lines[1].translation == "The little yellow flowers")
    // "//" marks an untranslated line.
    #expect(lyrics.lines[2].translation == nil)
    // A translation file carrying the same [offset:] as the original still matches: its stamps are in the
    // original's stamp space, so the offset must not be applied to them a second time.
    let sameOffset = try #require(MusicLyrics.parse(lrc, translation: "[offset:500]\n[00:29.50]The little yellow flowers", platform: .qq))
    #expect(sameOffset.lines[1].translation == "The little yellow flowers")
    // A line stamped before the offset clamps to 0; its translation still matches by the raw stamp.
    let early = try #require(MusicLyrics.parse("[offset:500]\n[00:00.00]第一句\n[00:10.00]第二句",
                                                translation: "[offset:500]\n[00:00.00]First line", platform: .qq))
    #expect(early.lines.first?.translation == "First line")
    // An offset no lyric sheet means leaves the stamps where they are.
    let absurd = try #require(MusicLyrics.parse("[offset:1e400]\n[00:10.00]第一句", platform: .qq))
    #expect(absurd.lines.first?.time == 10)
    #expect(lyrics.index(at: 10) == nil && lyrics.index(at: 28) == 0 && lyrics.index(at: 29.1) == 1 && lyrics.index(at: 39.6) == 3 && lyrics.index(at: 500) == 5)
    #expect(MusicLyrics.isCredit("作词 : Taylor Swift/Liz Rose") && !MusicLyrics.isCredit("故事的小黄花") && !MusicLyrics.isCredit("Love Story"))

    let plain = try #require(MusicLyrics.parse("第一句\n\n第二句", platform: .netease))
    #expect(!plain.synced && plain.lines.map(\.text) == ["第一句", "第二句"] && plain.index(at: 5) == nil)
    #expect(MusicLyrics.parse("[ti:x]\n[00:01.00]", platform: .qq) == nil)
}

// #5785: a catalog's instrumental placeholder is no lyrics, not a sung line.
@Test func instrumentalPlaceholdersAreNoLyrics() throws {
    #expect(MusicLyrics.parse("[00:00.00]纯音乐，请欣赏", platform: .netease) == nil)
    #expect(MusicLyrics.parse("[00:00.00]此歌曲为没有填词的纯音乐，请您欣赏", platform: .qq) == nil)
    #expect(MusicLyrics.parse("[00:00.00]純音樂，請欣賞", platform: .netease) == nil)
    #expect(MusicLyrics.parse("纯音乐，请欣赏", platform: .netease) == nil)
    // Credits around the placeholder don't make it lyrics.
    #expect(MusicLyrics.parse("[00:00.00]曲名 - 作者\n[00:01.00]作曲：作者\n[00:02.00]纯音乐，请欣赏", platform: .qq) == nil)
    #expect(MusicLyrics.parseQRC("[0,1000]此歌曲为没有填词的纯音乐，请您欣赏(0,1000)", platform: .qq) == nil)
    #expect(MusicLyrics.parseYRC("[0,1000](0,1000,0)纯音乐，请欣赏", platform: .netease) == nil)
    // The placeholder beside a sung line is a lyric sheet, kept as it is.
    let sung = try #require(MusicLyrics.parse("[00:00.00]纯音乐，请欣赏\n[00:05.00]第一句", platform: .netease))
    #expect(sung.lines.map(\.text) == ["纯音乐，请欣赏", "第一句"])
}

@Test func lyricsExposePlainTextForNowPlaying() throws {
    let synced = try #require(MusicLyrics.parse(
        "[00:01.00]第一句\n[00:02.00]第二句",
        translation: "[00:01.00]First line",
        platform: .qq
    ))
    #expect(synced.plainText == "第一句\n第二句")

    let unsynced = try #require(MusicLyrics.parse("只有文字\n第二行", platform: .netease))
    #expect(unsynced.plainText == "只有文字\n第二行")
}

// #3838: lyrics read in the script the interface language shows, as the novel reader (#1007) and
// subtitles (#2725) convert them.
@Test func lyricsConvertToTheInterfaceLanguageScript() throws {
    let simplified = try #require(MusicLyrics.parse(
        "[00:01.00]故事的小黄花\n[00:02.00]头发的芬芳",
        translation: "[00:01.00]發", platform: .qq))
    let traditional = simplified.written(in: MusicLyrics.script(forAppLanguage: "zh-Hant"))
    #expect(traditional.lines.map(\.text) == ["故事的小黃花", "頭髮的芬芳"])
    #expect(traditional.lines.first?.translation == "發")
    // Timing and syncedness survive; only the characters change.
    #expect(traditional.synced == simplified.synced && traditional.lines.map(\.time) == simplified.lines.map(\.time))

    let fromTraditional = try #require(MusicLyrics.parse("[00:01.00]頭髮", platform: .netease))
    #expect(fromTraditional.written(in: MusicLyrics.script(forAppLanguage: "zh-Hans")).lines.map(\.text) == ["头发"])

    // English and Japanese show the lines as the catalog served them.
    #expect(simplified.written(in: MusicLyrics.script(forAppLanguage: "en")) == simplified)
    #expect(simplified.written(in: MusicLyrics.script(forAppLanguage: "ja")) == simplified)
    // Lines without a character the transform touches pass through untouched.
    let latin = try #require(MusicLyrics.parse("[00:01.00]Love Story", platform: .qq))
    #expect(latin.written(in: MusicLyrics.script(forAppLanguage: "zh-Hant")) == latin)
    #expect(MusicLyrics.script(forAppLanguage: "zh-Hant") == .traditional && MusicLyrics.script(forAppLanguage: "ko") == .original)
}

// Word-timed lines whose words merge where they join ("\r" + "\n" is one character) were cut past their end and
// crashed (report e0a422953db2). They keep their converted text and lose only the word timing.
@Test func lyricsWithWordsThatMergeWhenJoinedStillConvert() {
    let words = ["头发", "\r", "\n的芬芳"].enumerated().map {
        MusicLyricWord(time: Double($0.offset), endTime: Double($0.offset + 1), text: $0.element)
    }
    let line = MusicLyricLine(time: 0, text: words.map(\.text).joined(), endTime: 3, words: words)
    let lyrics = MusicLyrics(lines: [line], synced: true, platform: .qq)
    let traditional = lyrics.written(in: MusicLyrics.script(forAppLanguage: "zh-Hant"))
    #expect(traditional.lines.map(\.text) == ["頭髮\r\n的芬芳"])
    #expect(traditional.lines.first?.words == nil)
}

@Test func catalogLyricsAnswersParse() throws {
    let qq = try #require(QQMusicCatalog.parseLyrics(try json(#"{"retcode":0,"code":0,"lyric":"[00:01.00]Don&apos;t stop","trans":""}"#)))
    #expect(qq.lines.first?.text == "Don't stop" && qq.platform == .qq)
    #expect(QQMusicCatalog.parseLyrics(try json(#"{"retcode":-1901,"code":-1901}"#)) == nil)
    let netease = try #require(NeteaseMusicCatalog.parseLyrics(try json(
        #"{"code":200,"lrc":{"lyric":"[00:16.24]We were both young"},"tlyric":{"lyric":"[00:16.240]我们都还很年轻"}}"#)))
    #expect(netease.lines.first?.translation == "我们都还很年轻")
    #expect(NeteaseMusicCatalog.parseLyrics(try json(#"{"code":200,"nolyric":true}"#)) == nil)
}

private struct FakeLyrics: MusicLyricsSource {
    let platform: MusicPlatform
    let answer: MusicLyrics?
    func lyrics(songID: String) async throws -> MusicLyrics? { answer }
}

@Test func lyricsComeFromThePlayingCatalogFirst() async throws {
    var track = song("江南", "q")
    track.ids[.netease] = "108914"
    let qq = MusicLyrics.parse("[00:01.00]qq", platform: .qq), netease = MusicLyrics.parse("[00:01.00]netease", platform: .netease)
    let loader = MusicLyricsLoader(sources: [FakeLyrics(platform: .qq, answer: qq), FakeLyrics(platform: .netease, answer: netease)])
    #expect(await loader.lyrics(for: track, playing: .netease)?.platform == .netease)
    #expect(await loader.lyrics(for: track, playing: .qq)?.platform == .qq)
    // Synced lyrics from the other catalog beat unsynced ones from the playing catalog.
    let unsynced = MusicLyrics.parse("only words", platform: .qq)
    let mixed = MusicLyricsLoader(sources: [FakeLyrics(platform: .qq, answer: unsynced), FakeLyrics(platform: .netease, answer: netease)])
    #expect(await mixed.lyrics(for: track, playing: .qq)?.platform == .netease)
    #expect(await loader.lyrics(for: song("x", "z"), playing: .netease)?.platform == .qq)
}

// MARK: - Albums and playlists

@Test func collectionAnswersParse() throws {
    let qqAlbums = QQMusicCatalog.parseCollections(try json(#"{"code":0,"req":{"code":0,"data":{"body":{"item_album":[{"albummid":"000MkMni19ClKG","name":"<em>叶惠美</em>","singer":"周杰伦","singer_list":[{"name":"周杰伦"}],"song_num":11,"publish_date":"2003-07-31"}]}}}}"#), kind: .album)
    #expect(qqAlbums.first == MusicCollection(kind: .album, platform: .qq, collectionID: "000MkMni19ClKG", title: "叶惠美", subtitle: "周杰伦",
                                              artwork: URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000000MkMni19ClKG.jpg"), trackCount: 11, year: "2003"))
    let qqLists = QQMusicCatalog.parseCollections(try json(#"{"req":{"code":0,"data":{"body":{"item_songlist":[{"dissid":"7039749142","dissname":"百听不厌的<em>周杰伦</em>","nickname":"今晚月色很美","songnum":99,"logo":"http://qpic.y.qq.com/a/300"}]}}}}"#), kind: .playlist)
    #expect(qqLists.first?.title == "百听不厌的周杰伦" && qqLists.first?.trackCount == 99 && qqLists.first?.subtitle == "今晚月色很美")
    let (albumSongs, total) = QQMusicCatalog.parseAlbum(try json(#"{"req":{"code":0,"data":{"totalNum":11,"songList":[{"songInfo":{"mid":"0039MnYb0qxYhV","title":"晴天","singer":[{"name":"周杰伦"}],"album":{"mid":"000MkMni19ClKG","name":"叶惠美"},"interval":269}}]}}}"#))
    #expect(albumSongs.map(\.id) == ["qq:0039MnYb0qxYhV"] && total == 11 && albumSongs[0].duration == 269)

    let neteaseAlbums = NeteaseMusicCatalog.parseCollections(try json(#"{"code":200,"result":{"albums":[{"id":10804,"name":"第二天堂","size":15,"picUrl":"https://p2.music.126.net/a.jpg","artist":{"name":"林俊杰"}}]}}"#), kind: .album)
    #expect(neteaseAlbums.first?.collectionID == "10804" && neteaseAlbums.first?.subtitle == "林俊杰" && neteaseAlbums.first?.trackCount == 15)
    let neteaseLists = NeteaseMusicCatalog.parseCollections(try json(#"{"code":200,"result":{"playlists":[{"id":7694176632,"name":"听·林俊杰","trackCount":40,"coverImgUrl":"http://p1.music.126.net/x.jpg?imageView=1&watermark","creator":{"nickname":"云音乐"}}]}}"#), kind: .playlist)
    #expect(neteaseLists.first?.artwork?.absoluteString == "http://p1.music.126.net/x.jpg?param=300y300")
    let track = try #require(NeteaseMusicCatalog.track(try json(#"{"id":108899,"name":"第二天堂","ar":[{"name":"林俊杰"}],"al":{"name":"第二天堂","picUrl":"https://p.jpg"},"dt":266031}"#)))
    #expect(track.duration == 266.031 && track.artists == ["林俊杰"] && track.album == "第二天堂")

    let ranked = MusicCollections.rank([neteaseLists[0], neteaseAlbums[0], qqAlbums[0]], query: "叶惠美 周杰伦")
    #expect(ranked.first?.title == "叶惠美")
}

// MARK: - Queue, history and resuming

@Test func queueMovesThroughTracksAndStopsAfterRepeatedFailures() {
    let tracks = (1...4).map { song("S\($0)", "\($0)") }
    var queue = MusicQueue(tracks: tracks, start: 1, source: "Album")
    #expect(queue.current?.title == "S2" && queue.hasPrevious && queue.hasNext)
    #expect(queue.advance()?.title == "S3")
    #expect(queue.advance()?.title == "S4" && !queue.hasNext)
    #expect(queue.advance() == nil && queue.current?.title == "S4")
    #expect(queue.back()?.title == "S3")
    #expect(queue.jump(to: 0)?.title == "S1" && queue.jump(to: 9) == nil)
    #expect(queue.skipsAfterFailure(consecutive: 1) && queue.skipsAfterFailure(consecutive: 2))
    #expect(!queue.skipsAfterFailure(consecutive: 3))
    // #1206: LX Music sources that had nothing for one song move on; with no channel at all the queue stops at once.
    #expect(queue.skipsAfterFailure(.noChannels, consecutive: 1, channelsAsked: true))
    #expect(!queue.skipsAfterFailure(.noChannels, consecutive: 1, channelsAsked: false))
    #expect(!queue.skipsAfterFailure(.noChannels, consecutive: 3, channelsAsked: true))
    #expect(queue.skipsAfterFailure(.noResource, consecutive: 1, channelsAsked: false))
    _ = queue.jump(to: 3)
    #expect(!queue.skipsAfterFailure(consecutive: 0))
    #expect(!queue.skipsAfterFailure(.noResource, consecutive: 0, channelsAsked: true))
    let shuffled = MusicQueue.shuffled(tracks, first: tracks[2])
    #expect(shuffled.current == tracks[2] && Set(shuffled.tracks) == Set(tracks))
    #expect(MusicQueue(tracks: tracks, start: 99).current == tracks[3])
}

/// #1896: adding the playlist that plays, or the one just added, to Up Next again adds nothing; other lists, the same
/// list after other songs, and a single song again still go in.
@Test func upNextSkipsTheListThatAlreadyEndsTheQueue() {
    let list = (1...3).map { song("S\($0)", "\($0)") }
    let other = (4...5).map { song("S\($0)", "\($0)") }
    #expect(MusicQueue.ends(list, with: list))
    #expect(MusicQueue.ends(other + list, with: list))
    #expect(!MusicQueue.ends(list + other, with: list))
    #expect(!MusicQueue.ends(list, with: other))
    #expect(!MusicQueue.ends(list, with: [list[2]]))
    #expect(!MusicQueue.ends([list[2]], with: list))
}

@MainActor @Test func historyAndResumePointSurviveRelaunch() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "music-library-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let library = MusicLibrary(file: file)
    let a = song("A", "a"), b = song("B", "b")
    library.recordPlay(a, at: Date(timeIntervalSince1970: 1))
    library.recordPlay(b, at: Date(timeIntervalSince1970: 2))
    library.recordPlay(a, at: Date(timeIntervalSince1970: 3))
    #expect(library.history.map(\.track?.title) == ["A", "B"])
    // An album played from its page is one entry, however many of its songs played.
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "x", title: "叶惠美")
    library.recordPlay(album); library.recordPlay(album)
    #expect(library.history.map(\.id) == [album.id, a.id, b.id] && library.history[0].track == nil)
    #expect(MusicQueue(tracks: [a], collection: album).source == "叶惠美")
    let point = MusicResumePoint(queue: MusicQueue(tracks: [a, b], start: 1, source: "Album"), position: 42.5, savedAt: Date(timeIntervalSince1970: 4))
    library.saveResumePoint(point)
    library.flush()
    let reopened = MusicLibrary(file: file)
    #expect(reopened.history.map(\.id) == [album.id, a.id, b.id] && reopened.history[0].collection == album)
    #expect(reopened.resumePoint == point && reopened.resumePoint?.queue.current == b)
    for index in 0..<(MusicLibrary.historyLimit + 5) { reopened.recordPlay(song("S\(index)", "s\(index)")) }
    #expect(reopened.history.count == MusicLibrary.historyLimit)
    reopened.clearHistory()
    // Clear empties the whole Recently Played area, including the Continue Playing card (#718).
    #expect(reopened.history.isEmpty && reopened.resumePoint == nil)
    reopened.flush()
    #expect(MusicLibrary(file: file).resumePoint == nil)
}

@MainActor @Test func shuffleStateSurvivesRelaunch() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "music-library-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let library = MusicLibrary(file: file)
    let a = song("A", "a"), b = song("B", "b"), c = song("C", "c")
    // Playing shuffled: the queue is [b, c, a] while the original order was [a, b, c] (#1728).
    let point = MusicResumePoint(queue: MusicQueue(tracks: [b, c, a], start: 0, source: "Album"), position: 12.5, savedAt: Date(timeIntervalSince1970: 4), shuffled: true, unshuffled: [a, b, c])
    library.saveResumePoint(point)
    library.flush()
    let reopened = MusicLibrary(file: file)
    #expect(reopened.resumePoint == point)
    #expect(reopened.resumePoint?.shuffled == true && reopened.resumePoint?.unshuffled == [a, b, c])
    #expect(reopened.resumePoint?.queue.current == b)
}

@Test func resumePointWithoutShuffleDecodesAsNotShuffled() throws {
    // Points saved before #1728 have no `shuffled`/`unshuffled` keys; they must still load.
    let a = song("A", "a"), b = song("B", "b")
    let point = MusicResumePoint(queue: MusicQueue(tracks: [b, a], start: 0, source: "Album"), position: 10, savedAt: Date(timeIntervalSince1970: 4), shuffled: true, unshuffled: [a, b])
    let data = try JSONEncoder().encode(point)
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json.removeValue(forKey: "shuffled"); json.removeValue(forKey: "unshuffled")
    let decoded = try JSONDecoder().decode(MusicResumePoint.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(decoded.shuffled == false && decoded.unshuffled == nil)
    #expect(decoded.queue == point.queue && decoded.position == point.position)
}

private struct FakeCollections: MusicCatalogSource, MusicCollectionSource {
    let platform: MusicPlatform
    let found: [MusicCollection]
    func search(_ query: String, page: Int) async throws -> [MusicTrack] { [] }
    func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        found.filter { $0.kind == kind }
    }
    func tracks(of collection: MusicCollection) async throws -> [MusicTrack] { [] }
}

@MainActor @Test func searchFindsAlbumsAndPlaylists() async throws {
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "1", title: "叶惠美", subtitle: "周杰伦")
    let list = MusicCollection(kind: .playlist, platform: .netease, collectionID: "2", title: "叶惠美专辑重温")
    let model = MusicSearchModel(catalogs: [FakeCollections(platform: .qq, found: [album]), FakeCollections(platform: .netease, found: [list])],
                                 health: MusicHealth(file: nil))
    model.search("叶惠美", kind: .albums, immediately: true)
    try await settle(model)
    #expect(model.kind == .albums && model.collections == [album] && model.results.isEmpty && model.directHit == nil)
    model.search("叶惠美", kind: .playlists, immediately: true)
    try await settle(model)
    #expect(model.collections == [list] && !model.empty)
    #expect(model.source(for: .qq) != nil)
}

@MainActor @Test func topResultsFindSongsAlbumsAndPlaylistsTogether() async throws {
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "1", title: "叶惠美", subtitle: "周杰伦")
    let list = MusicCollection(kind: .playlist, platform: .netease, collectionID: "2", title: "叶惠美专辑重温")
    let model = MusicSearchModel(catalogs: [FakeCollections(platform: .qq, found: [album, list])], health: MusicHealth(file: nil))
    model.search("叶惠美", kind: .top, immediately: true)
    try await settle(model)
    // Each kind's answer keeps the other's: both are on the page at once.
    #expect(Set(model.collections) == [album, list])
    model.search("叶惠美", kind: .albums, immediately: true)
    try await settle(model)
    #expect(model.collections == [album])
    #expect(!MusicSearchKind.filters.contains(.top))
}

private struct FakeSongs: MusicCatalogSource {
    let platform: MusicPlatform
    let found: [MusicTrack]
    func search(_ query: String, page: Int) async throws -> [MusicTrack] { found }
}

@MainActor @Test func artistSearchKeepsTheArtistsSongs() async throws {
    func track(_ id: String, _ title: String, _ artists: [String]) -> MusicTrack {
        var track = song(title, id); track.artists = artists; return track
    }
    // A song named after the artist, by someone else, is no song of theirs; a duet is.
    let qing = track("1", "晴天", ["周杰伦"]), duet = track("2", "千里之外", ["周杰伦", "费玉清"])
    let tribute = track("3", "周杰伦", ["其他人"]), cover = track("4", "晴天（翻唱）", ["周杰伦的粉丝"])
    let model = MusicSearchModel(catalogs: [FakeSongs(platform: .qq, found: [tribute, qing, cover, duet])], health: MusicHealth(file: nil))
    model.search("周杰伦", kind: .artists, immediately: true)
    try await settle(model)
    #expect(model.kind == .artists && model.results == [qing, duet] && model.directHit == nil)
    #expect(MusicSearchKind.filters == [.songs, .artists, .albums, .playlists])
    // Part of a name, when no artist is the whole of it.
    #expect(MusicMatching.byArtist([tribute, qing, cover], query: "杰伦") == [qing, cover])
    #expect(MusicMatching.byArtist([qing], query: " ").isEmpty)
}

@Test func pinyinNamesAChineseArtist() {
    func track(_ id: String, _ title: String, _ artists: [String]) -> MusicTrack {
        var track = song(title, id); track.artists = artists; return track
    }
    let poem = track("1", "父亲写的散文诗", ["许飞"]), dj = track("2", "Bad and Boujee (XUFEIH remix)", ["XUFEIH"])
    let eason = track("3", "富士山下", ["陈奕迅"])
    // The whole name in pinyin, with or without a space, wins over a Latin name that only starts with it.
    #expect(MusicMatching.byArtist([dj, poem, eason], query: "xufei") == [poem])
    #expect(MusicMatching.byArtist([dj, poem, eason], query: "Xu Fei") == [poem])
    #expect(MusicMatching.byArtist([dj, poem, eason], query: "chenyixun") == [eason])
    // Han characters still compare as characters, and Latin names as letters.
    #expect(MusicMatching.byArtist([dj, poem], query: "许飞") == [poem])
    #expect(MusicMatching.byArtist([dj, poem], query: "xufeih") == [dj])
    #expect(MusicMatching.rank([dj, poem], query: "xufei") == [poem, dj])
    #expect(MusicMatching.score(poem, query: "xufei") == MusicMatching.score(poem, query: "许飞"))
    #expect(MusicMatching.pinyin("Taylor Swift") == nil)

    func album(_ title: String, _ owner: String) -> MusicCollection {
        MusicCollection(kind: .album, platform: .qq, collectionID: title, title: title, subtitle: owner)
    }
    let feature = album("Wind String (ft. Xufei Gao & Yetong Gu)", "Wasabi Spectrum"), own = album("少年去游荡", "许飞")
    let named = album("许飞", "许飞"), other = album("许飞的歌", "某人")
    #expect(MusicCollections.rank([feature, own], query: "xufei") == [own, feature])
    // The artist's own albums before another's album with the name in its title; one titled the query stays first.
    #expect(MusicCollections.rank([other, own, named], query: "许飞") == [named, own, other])
}

/// One page of songs per call, by page number.
private struct PagedSongs: MusicCatalogSource {
    let platform: MusicPlatform
    let pages: [[MusicTrack]]
    func search(_ query: String, page: Int) async throws -> [MusicTrack] { page <= pages.count ? pages[page - 1] : [] }
}

@MainActor @Test func searchFilterNarrowsByPlatform() async throws {
    var both = song("晴天", "1"); both.ids = [.qq: "1", .kuwo: "k1"]
    var only = song("浮夸", "2"); only.ids = [.qq: "2"]
    let model = MusicSearchModel(catalogs: [PagedSongs(platform: .qq, pages: [[both, only]])], health: MusicHealth(file: nil))
    model.search("歌", kind: .songs, immediately: true)
    try await settle(model)
    #expect(model.results.count == 2 && model.platforms == [.qq, .kuwo])
    // A song several platforms list stays for each of them; the choices stay while one is on.
    model.setFilter(MusicSearchFilter(platform: .kuwo))
    try await settle(model)
    #expect(model.results.map(\.title) == ["晴天"] && model.platforms == [.qq, .kuwo])
    model.setFilter(MusicSearchFilter(platform: .netease))
    #expect(model.results.isEmpty && model.filteredOut)
    model.setFilter(MusicSearchFilter())
    #expect(model.results.count == 2)

    let list = MusicCollection(kind: .playlist, platform: .netease, collectionID: "3", title: "歌单")
    #expect(MusicSearchFilter(platform: .netease).admits(list) && !MusicSearchFilter(platform: .qq).admits(list))
    // A filter saved before the platform was kept still reads.
    #expect(try JSONDecoder().decode(MusicSearchFilter.self, from: Data(#"{"decade":2000}"#.utf8)) == MusicSearchFilter(decade: .d2000))
}

@MainActor @Test func searchFiltersNarrowByYearGenreAndLanguage() async throws {
    func track(_ id: String, _ title: String, _ year: Int?, _ genre: MusicGenre?, _ language: MusicLanguage?) -> MusicTrack {
        var track = song(title, id); track.year = year; track.genre = genre; track.language = language; return track
    }
    let qing = track("1", "晴天", 2003, .pop, .mandarin), fukua = track("2", "浮夸", 2005, .pop, .cantonese)
    let unlabelled = track("3", "无名", nil, nil, nil), shape = track("4", "Shape of You", 2017, .pop, .english)
    let model = MusicSearchModel(catalogs: [PagedSongs(platform: .qq, pages: [[qing, fukua, unlabelled], [shape]])], health: MusicHealth(file: nil))
    model.search("歌", kind: .songs, immediately: true)
    try await settle(model)
    #expect(model.results == [qing, fukua, unlabelled])
    // The first filter searches again with a second page; a song with no year is hidden.
    model.setFilter(MusicSearchFilter(decade: .d2000))
    try await settle(model)
    #expect(model.results == [qing, fukua] && model.filter.decade == .d2000)
    // Changing it only refilters what was found.
    model.setFilter(MusicSearchFilter(decade: .d2010))
    #expect(model.results == [shape] && !model.busy)
    model.setFilter(MusicSearchFilter(language: .cantonese))
    #expect(model.results == [fukua])
    model.setFilter(MusicSearchFilter(genre: .rock))
    #expect(model.results.isEmpty && model.filteredOut && !model.empty)
    model.setFilter(MusicSearchFilter())
    #expect(model.results == [qing, fukua, unlabelled, shape] && !model.filteredOut)
    // The filter stays for the next query.
    model.setFilter(MusicSearchFilter(genre: .pop, language: .english))
    model.search("歌曲", immediately: true)
    try await settle(model)
    #expect(model.results == [shape])

    // Albums by their year; playlists have none to filter by.
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "1", title: "叶惠美", year: "2003")
    let undated = MusicCollection(kind: .album, platform: .qq, collectionID: "2", title: "无名")
    let list = MusicCollection(kind: .playlist, platform: .qq, collectionID: "3", title: "歌单")
    let noughties = MusicSearchFilter(decade: .d2000, genre: .rock)
    #expect(noughties.admits(album) && !noughties.admits(undated) && noughties.admits(list))
    #expect(!MusicSearchFilter(decade: .d2010).admits(album))
    #expect(MusicSearchFilter.facets(for: .albums) == [.decade, .platform] && MusicSearchFilter.facets(for: .playlists) == [.platform])
    #expect(MusicSearchFilter.facets(for: .artists) == [.decade, .genre, .language, .platform])
    #expect(MusicDecade.earlier.contains(1974) && MusicDecade.d1980.contains(1989) && !MusicDecade.d1980.contains(1990))

    // Another catalog's copy of a song takes QQ's labels when the two merge.
    var copy = song("晴天", "9"); copy.ids = [.netease: "9"]; copy.id = "netease:9"
    let merged = MusicMatching.merge([[copy], [qing]])
    #expect(merged.count == 1 && merged[0].year == 2003 && merged[0].genre == .pop && merged[0].language == .mandarin)
}

@Test func queueTakesSongsNextAndLast() {
    let a = song("A", "a"), b = song("B", "b"), c = song("C", "c"), d = song("D", "d")
    var queue = MusicQueue(tracks: [a, b], start: 0)
    queue.insertNext([c])
    #expect(queue.tracks == [a, c, b] && queue.current == a)
    queue.append([d])
    #expect(queue.tracks == [a, c, b, d] && queue.index == 0)
}

/// #1309: a song every channel turned down only for their request budgets waits for them instead of being skipped.
/// #1281: with the whole queue repeating, the last song's failure moves on to the first.
@Test func budgetWaitsAndRepeatAllAfterFailures() {
    let now = Date()
    #expect(MusicQueue.budgetWait(after: .rateLimited(until: now.addingTimeInterval(10)), retries: 0, now: now) == 11)
    #expect(MusicQueue.budgetWait(after: .rateLimited(until: nil), retries: 1, now: now) == 31)
    #expect(MusicQueue.budgetWait(after: .rateLimited(until: now.addingTimeInterval(-5)), retries: 0, now: now) == 2)
    // Too long to hold the queue for, asked twice already, or not a budget at all: the usual skip.
    #expect(MusicQueue.budgetWait(after: .rateLimited(until: now.addingTimeInterval(600)), retries: 0, now: now) == nil)
    #expect(MusicQueue.budgetWait(after: .rateLimited(until: now.addingTimeInterval(10)), retries: 2, now: now) == nil)
    #expect(MusicQueue.budgetWait(after: .timeout, retries: 0, now: now) == nil)
    #expect(MusicQueue.budgetWait(after: .noChannels, retries: 0, now: now) == nil)

    let tracks = (1...3).map { song("S\($0)", "\($0)") }
    let last = MusicQueue(tracks: tracks, start: 2)
    #expect(!last.skipsAfterFailure(.noResource, consecutive: 1, channelsAsked: true))
    #expect(last.skipsAfterFailure(.noResource, consecutive: 1, channelsAsked: true, wraps: true))
    #expect(!last.skipsAfterFailure(.noResource, consecutive: 3, channelsAsked: true, wraps: true))
    #expect(!MusicQueue(tracks: [tracks[0]]).skipsAfterFailure(consecutive: 0, wraps: true))
    #expect(MusicRepeatMode.off.next == .all && MusicRepeatMode.all.next == .one && MusicRepeatMode.one.next == .off)
}

// MARK: - Searching Liked Songs (#1854)

@Test func likedSongsMatchEveryWordInTheTitleArtistsOrAlbum() {
    let song = MusicTrack(platform: .qq, songID: "1", title: "晴天", artists: ["周杰伦", "Guest"], album: "叶惠美")
    #expect(song.matches("晴天"))
    #expect(song.matches("周杰伦 晴天"))
    #expect(song.matches("guest"))
    #expect(song.matches("叶惠美"))
    #expect(song.matches("  "))
    #expect(!song.matches("晴天 稻香"))
    let latin = MusicTrack(platform: .netease, songID: "2", title: "Bohemian Rhapsody", artists: ["Queen"])
    #expect(latin.matches("QUEEN rhap"))
    #expect(latin.matches("Ｑｕｅｅｎ"))
}

@Test func aStallAtTheVeryEndCountsAsTheEnd() {
    #expect(MusicQueue.isAtEnd(position: 189.9, duration: 190.4))
    #expect(MusicQueue.isAtEnd(position: 191, duration: 190.4))
    #expect(!MusicQueue.isAtEnd(position: 120, duration: 190.4))
    #expect(!MusicQueue.isAtEnd(position: 0, duration: nil))
    #expect(!MusicQueue.isAtEnd(position: 1, duration: 1.5))
    #expect(!MusicQueue.isAtEnd(position: .nan, duration: 190))
}

/// A FLAC stream's clock running on past the song's length after a seek (#2346): only well past it is the song over.
@Test func aClockFarPastTheLengthCountsAsTheEnd() {
    #expect(MusicQueue.isPastEnd(position: 264.7, duration: 261.6))
    #expect(MusicQueue.isPastEnd(position: 294.9, duration: 261.6))
    #expect(!MusicQueue.isPastEnd(position: 262.5, duration: 261.6))
    #expect(!MusicQueue.isPastEnd(position: 120, duration: 261.6))
    #expect(!MusicQueue.isPastEnd(position: 10, duration: nil))
    #expect(!MusicQueue.isPastEnd(position: .nan, duration: 190))
}

/// A cover found for a song while it plays (#3865) replaces every queued copy of it, and nothing else moves.
@Test func widenReplacesTheQueuedCopiesOfASong() {
    let a = MusicTrack(platform: .qq, songID: "a", title: "A", artists: ["X"])
    let b = MusicTrack(platform: .qq, songID: "b", title: "B", artists: ["X"])
    var queue = MusicQueue(tracks: [a, b, a], start: 1)
    var wider = a
    wider.artwork = URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000x.jpg")
    wider.ids[.netease] = "1"
    let changed = queue.widen(wider)
    #expect(changed)
    #expect(queue.tracks == [wider, b, wider])
    #expect(queue.index == 1)
    let again = queue.widen(wider)
    #expect(!again)
}

/// "Previous" restarts a song that has played a few seconds, but turns a book back a chapter wherever in it the listener
/// is (#3848); the first item of a queue starts again either way.
@Test func previousTurnsBackAChapterButRestartsASong() {
    func chapter(_ id: String) -> MusicTrack {
        MusicTrack(source: PlaybackHistoryContext(origin: URL(string: "https://s.example")!, sourceKey: "k", sourceName: "Books", videoID: "v",
                                                  videoName: "Book", episodeID: id, episodeName: "Chapter " + id, episodeFlag: "f"), address: "v:" + id)
    }
    let book = MusicQueue(tracks: [chapter("1"), chapter("2")], start: 1)
    #expect(!book.restartsOnPrevious(at: 504))
    #expect(!book.restartsOnPrevious(at: 1))
    #expect(MusicQueue(tracks: [chapter("1"), chapter("2")], start: 0).restartsOnPrevious(at: 504))

    let songs = MusicQueue(tracks: [MusicTrack(platform: .qq, songID: "a", title: "A", artists: ["X"]),
                                    MusicTrack(platform: .qq, songID: "b", title: "B", artists: ["X"])], start: 1)
    #expect(songs.restartsOnPrevious(at: MusicQueue.restartThreshold + 1))
    #expect(!songs.restartsOnPrevious(at: 1))
    // #4895: Previous Always Goes to Previous Song; the first song still starts again.
    #expect(!songs.restartsOnPrevious(at: 90, alwaysPrevious: true))
    #expect(MusicQueue(tracks: songs.tracks, start: 0).restartsOnPrevious(at: 90, alwaysPrevious: true))
    #expect(!MusicQueue(tracks: songs.tracks, start: 0).restartsOnPrevious(at: 90, repeat: .all, alwaysPrevious: true))
}

@MainActor @Test func recentRowPlaysOnThroughTheRecentSongs() {
    // #10380: a Recently Played row used to play its song alone and stop.
    let library = MusicLibrary(file: nil)
    let a = song("A", "a"), b = song("B", "b"), c = song("C", "c")
    library.recordPlay(a, at: Date(timeIntervalSince1970: 1))
    library.recordPlay(b, at: Date(timeIntervalSince1970: 2))
    library.recordPlay(MusicCollection(kind: .album, platform: .qq, collectionID: "x", title: "Album"), at: Date(timeIntervalSince1970: 3))
    library.recordPlay(c, at: Date(timeIntervalSince1970: 4))
    let queue = library.recentQueue(from: b)
    #expect(queue.tracks.map(\.title) == ["C", "B", "A"] && queue.current == b)
    #expect(queue.nextIndex(repeat: .off) == 2)
    // A song no longer in the list still plays on its own.
    #expect(library.recentQueue(from: song("Z", "z")).tracks.count == 1)
}

@MainActor @Test func musicAndListeningKeepSeparateResumePoints() throws {
    // #10353 / #10352: playing a song used to overwrite where an audiobook stopped, and the other way round.
    let file = FileManager.default.temporaryDirectory.appending(path: "music-library-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let library = MusicLibrary(file: file)
    let context = PlaybackHistoryContext(origin: NovelListening.origin, sourceKey: "book", sourceName: "", videoID: "b",
                                         videoName: "Book", poster: nil, episodeID: "1", episodeName: "Chapter 1", episodeFlag: "")
    let chapter = MusicTrack(source: context, address: "{}")
    let book = MusicResumePoint(queue: MusicQueue(tracks: [chapter]), position: 30, savedAt: Date(timeIntervalSince1970: 1))
    let music = MusicResumePoint(queue: MusicQueue(tracks: [song("A", "a")]), position: 5, savedAt: Date(timeIntervalSince1970: 2))
    library.saveResumePoint(book)
    library.saveResumePoint(music)
    #expect(library.listeningResumePoint == book && library.musicResumePoint == music)
    #expect(library.resumePoint == music)
    library.flush()
    let reopened = MusicLibrary(file: file)
    #expect(reopened.listeningResumePoint == book && reopened.musicResumePoint == music)
    // Clearing Recently Played clears both cards, as it cleared the one (#718); a book's place stays with the book.
    reopened.clearHistory()
    #expect(reopened.musicResumePoint == nil && reopened.listeningResumePoint == nil)
}

/// Recently Played syncs by entry, newest first and capped (#10359); adopting never touches Continue Playing.
@MainActor @Test func musicHistorySyncValuesRoundTrip() {
    let library = MusicLibrary(file: nil)
    let older = MusicTrack(platform: .qq, songID: "1", title: "Older", artists: ["A"])
    let newer = MusicTrack(platform: .qq, songID: "2", title: "Newer", artists: ["B"])
    library.recordPlay(older, at: Date(timeIntervalSince1970: 100))
    library.recordPlay(newer, at: Date(timeIntervalSince1970: 200))
    #expect(library.historySyncValues.count == 2)
    let items = library.historySyncValues.map { CloudSyncItem(id: $0.key, value: $0.value, stamp: Date(timeIntervalSince1970: 300)) }
    let other = MusicLibrary(file: nil)
    other.adoptHistory(items)
    #expect(other.history.map(\.id) == library.history.map(\.id))
    #expect(other.resumePoint == nil)
}
