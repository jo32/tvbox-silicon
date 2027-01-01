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

@Test func catalogLyricsAnswersParse() throws {
    let qq = try #require(QQMusicCatalog.parseLyrics(try json(#"{"retcode":0,"code":0,"lyric":"[00:01.00]Don&apos;t stop","trans":""}"#)))
    #expect(qq.lines.first?.text == "Don't stop" && qq.platform == .qq)
    #expect(QQMusicCatalog.parseLyrics(try json(#"{"retcode":-1901,"code":-1901}"#)) == nil)
    let netease = try #require(NeteaseMusicCatalog.parseLyrics(try json(
        #"{"code":200,"lrc":{"lyric":"[00:16.24]We were both young"},"tlyric":{"lyric":"[00:16.240]我们都还很年轻"}}"#)))
    #expect(netease.lines.first?.translation == "我们都还很年轻")
    #expect(NeteaseMusicCatalog.parseLyrics(try json(#"{"code":200,"nolyric":true}"#)) == nil)
}

// MARK: - Albums and playlists

@Test func collectionAnswersParse() throws {
    let qqAlbums = QQMusicCatalog.parseCollections(try json(#"{"code":0,"req":{"code":0,"data":{"body":{"item_album":[{"albummid":"000MkMni19ClKG","name":"<em>叶惠美</em>","singer":"周杰伦","singer_list":[{"name":"周杰伦"}],"song_num":11,"publish_date":"2003-07-31"}]}}}}"#), kind: .album)
    #expect(qqAlbums.first == MusicCollection(kind: .album, platform: .qq, collectionID: "000MkMni19ClKG", title: "叶惠美", subtitle: "周杰伦",
                                              artwork: URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000000MkMni19ClKG.jpg"), trackCount: 11, year: "2003"))
    let qqLists = QQMusicCatalog.parseCollections(try json(#"{"req":{"code":0,"data":{"body":{"item_songlist":[{"dissid":"7039749142","dissname":"百听不厌的<em>周杰伦</em>","nickname":"今晚月色很美","songnum":99,"logo":"http://qpic.y.qq.com/a/300"}]}}}}"#), kind: .playlist)
    #expect(qqLists.first?.title == "百听不厌的周杰伦" && qqLists.first?.trackCount == 99 && qqLists.first?.subtitle == "今晚月色很美")
    let (albumSongs, _, total) = QQMusicCatalog.parseAlbum(try json(#"{"req":{"code":0,"data":{"totalNum":11,"songList":[{"songInfo":{"mid":"0039MnYb0qxYhV","title":"晴天","singer":[{"name":"周杰伦"}],"album":{"mid":"000MkMni19ClKG","name":"叶惠美"},"interval":269}}]}}}"#))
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

@Test func albumSearchKeepsRankWithinEachYearAndUndatedAlbumsLast() {
    func album(_ title: String, _ year: String?) -> MusicCollection {
        MusicCollection(kind: .album, platform: .qq, collectionID: title, title: title, year: year)
    }
    let hit = album("Blue", "2003"), live = album("Blue Live", "2003年")
    let newer = album("Sky", "2020"), older = album("Sea", "1979")
    let missing = album("Blue Sessions", nil), unknown = album("Demo", "0000")
    let ranked = MusicCollections.rank([missing, live, newer, hit, unknown, older], query: "Blue")
    #expect(MusicAlbumSearchOrder.newestFirst.sorted(ranked) == [newer, hit, live, older, missing, unknown])
    #expect(MusicAlbumSearchOrder.oldestFirst.sorted(ranked) == [older, hit, live, newer, missing, unknown])
    #expect(ranked.filter(MusicSearchFilter(decade: .earlier).admits) == [older])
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

/// A radio station is live (#11107): it leaves no Continue Listening card, and never overwrites
/// where a book or a song stopped. A station's point saved by an older version is dropped on load.
@MainActor @Test func radioKeepsNoResumePoint() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "music-library-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let book = MusicTrack(source: PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "book",
                                                         sourceName: "听书", videoID: "b1", videoName: "某书", poster: nil,
                                                         episodeID: "e1", episodeName: "第一章", episodeFlag: "flag"),
                          address: "https://example.com/e1.m4a")
    let station = RadioStation(name: "某台", stream: URL(string: "https://example.com/live.mp3")!).track
    let bookPoint = MusicResumePoint(queue: MusicQueue(tracks: [book]), position: 120, savedAt: Date(timeIntervalSince1970: 1))
    let songPoint = MusicResumePoint(queue: MusicQueue(tracks: [song("A", "a")]), position: 30, savedAt: Date(timeIntervalSince1970: 2))
    let radioPoint = MusicResumePoint(queue: MusicQueue(tracks: [station]), position: 600, savedAt: Date(timeIntervalSince1970: 3))
    let library = MusicLibrary(file: file)
    library.saveResumePoint(radioPoint)
    #expect(library.listeningResumePoint == nil && library.musicResumePoint == nil && library.resumePoint == nil)
    library.saveResumePoint(bookPoint); library.saveResumePoint(songPoint); library.saveResumePoint(radioPoint)
    #expect(library.listeningResumePoint == bookPoint && library.musicResumePoint == songPoint)
    library.flush()
    let reopened = MusicLibrary(file: file)
    #expect(reopened.listeningResumePoint == bookPoint && reopened.musicResumePoint == songPoint)
    // Points an older version saved for a station, in either slot, are dropped; a song's stays.
    func saved(_ resume: MusicResumePoint?, _ listening: MusicResumePoint?) throws -> URL {
        func json(_ point: MusicResumePoint?) throws -> Any {
            guard let point else { return NSNull() }
            return try JSONSerialization.jsonObject(with: JSONEncoder().encode(point))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "music-library-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: ["history": [], "resumePoint": try json(resume),
                                                    "listeningResumePoint": try json(listening)]).write(to: url)
        return url
    }
    let legacy = try saved(radioPoint, nil); defer { try? FileManager.default.removeItem(at: legacy) }
    #expect(MusicLibrary(file: legacy).resumePoint == nil)
    let split = try saved(songPoint, radioPoint); defer { try? FileManager.default.removeItem(at: split) }
    let dropped = MusicLibrary(file: split)
    #expect(dropped.listeningResumePoint == nil && dropped.musicResumePoint == songPoint)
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

// MARK: - Searching Liked Songs (#1854)

@Test func aStallAtTheVeryEndCountsAsTheEnd() {
    #expect(MusicQueue.isAtEnd(position: 189.9, duration: 190.4))
    #expect(MusicQueue.isAtEnd(position: 191, duration: 190.4))
    #expect(!MusicQueue.isAtEnd(position: 120, duration: 190.4))
    #expect(!MusicQueue.isAtEnd(position: 0, duration: nil))
    #expect(!MusicQueue.isAtEnd(position: 1, duration: 1.5))
    #expect(!MusicQueue.isAtEnd(position: .nan, duration: 190))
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

/// One unreadable entry or point must not empty the whole library (#11411): Recently Played, the
/// songs' Continue point and the listening point share one file, and reading a damaged file as
/// empty let the next save overwrite it, so music and audiobooks remembered nothing.
@MainActor @Test func damagedLibraryKeepsReadableParts() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "music-library-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let a = song("A", "a")
    let point = MusicResumePoint(queue: MusicQueue(tracks: [a]), position: 42, savedAt: Date(timeIntervalSince1970: 4))
    func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
    let entry = MusicHistoryEntry(track: a, playedAt: Date(timeIntervalSince1970: 3))
    try JSONSerialization.data(withJSONObject: [
        "history": [try json(entry), ["track": ["id": 7], "playedAt": 0]],
        "resumePoint": try json(point),
        "listeningResumePoint": ["queue": ["tracks": "gone"]],
    ]).write(to: file)
    let library = MusicLibrary(file: file)
    #expect(library.history.map(\.id) == [a.id])
    #expect(library.musicResumePoint == point)
    #expect(library.listeningResumePoint == nil)
    // The damaged bytes are kept beside the file, not overwritten by the next save.
    #expect(DamagedFile.exists(beside: file))
    library.recordPlay(song("B", "b"))
    library.flush()
    #expect(MusicLibrary(file: file).history.count == 2)
    #expect(DamagedFile.exists(beside: file))
}
