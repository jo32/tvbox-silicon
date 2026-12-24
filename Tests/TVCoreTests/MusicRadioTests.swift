import Foundation
import Testing
@testable import TVCore

// Similar Songs radio (#7286) and Find Instrumental Version (#7432).

private func song(_ platform: MusicPlatform = .qq, _ id: String, _ title: String, _ artists: [String], _ seconds: Double? = 240) -> MusicTrack {
    MusicTrack(platform: platform, songID: id, title: title, artists: artists, duration: seconds)
}

private struct FixedSimilar: MusicSimilarSource {
    let lists: [String: [MusicTrack]]
    func similar(to track: MusicTrack) async throws -> [MusicTrack] {
        guard let list = lists[track.id] else { throw MusicProviderError.invalidResponse("no script") }
        return list
    }
}

private struct FixedCatalog: MusicCatalogSource {
    let platform: MusicPlatform
    let answers: [String: [MusicTrack]]
    func search(_ query: String, page: Int) async throws -> [MusicTrack] { answers[query] ?? answers["*"] ?? [] }
}

// MARK: - Radio

@Test func radioSkipsRepeatsOtherVersionsAndClips() {
    let seed = song(.qq, "0039MnYb0qxYhV", "晴天", ["周杰伦"], 269)
    let candidates = [
        song(.qq, "0039MnYb0qxYhV", "晴天", ["周杰伦"]),            // the seed itself
        song(.netease, "186016", "晴天 (Live)", ["周杰伦"]),        // a live version: not for a studio seed
        song(.qq, "003PSWcB4EDl6P", "开始懂了", ["孙燕姿"]),
        song(.netease, "287035", "开始懂了", ["孙燕姿"]),       // the same song again from another catalog
        song(.qq, "0020qX4u2JJRxK", "开不了口", ["周杰伦"]),        // played an hour ago
        song(.qq, "001DvEcY3bTsCu", "可不可以不勇敢", ["范玮琪"], 30),   // a clip
        song(.qq, "0001loOV0GSHDS", "Melody", ["陶喆"]),
    ]
    let recent = [song(.netease, "185811", "开不了口", ["周杰伦"])]
    let fresh = MusicRadio.fresh(candidates, seed: seed, avoiding: recent)
    #expect(fresh.map(\.title) == ["开始懂了", "Melody"])
}

@Test func radioKeepsTheSeedsOwnVersion() {
    let seed = song(.qq, "a", "十年 (Live)", ["陈奕迅"])
    let fresh = MusicRadio.fresh([song(.qq, "b", "浮夸 (Live)", ["陈奕迅"]), song(.qq, "c", "浮夸 (Remix)", ["陈奕迅"])], seed: seed, avoiding: [])
    #expect(fresh.map(\.title) == ["浮夸 (Live)"])
}

@Test func radioSpreadsOneArtistsSongs() {
    let tracks = [song(.qq, "1", "A", ["x"]), song(.qq, "2", "B", ["x"]), song(.qq, "3", "C", ["y"]), song(.qq, "4", "D", ["x"]), song(.qq, "5", "E", ["z"])]
    #expect(MusicRadio.spread(tracks).map(\.title) == ["A", "C", "B", "E", "D"])
}

@Test func radioTakesTheCatalogsSimilarSongsFirst() async {
    let seed = song(.qq, "seed", "晴天", ["周杰伦"])
    let similar = FixedSimilar(lists: [seed.id: (1...12).map { song(.qq, "s\($0)", "歌 \($0)", ["歌手\($0)"]) }])
    let catalog = FixedCatalog(platform: .qq, answers: ["*": [song(.qq, "x", "七里香", ["周杰伦"])]])
    let found = await MusicRadio(similar: similar, catalogs: [catalog]).more(seeds: [seed], avoiding: [])
    #expect(found.count == MusicRadio.batch)
    #expect(found.allSatisfy { $0.title.hasPrefix("歌") })
}

@Test func radioFallsBackToTheArtistAndTheStyle() async {
    var seed = song(.qq, "seed", "晴天", ["周杰伦"])
    seed.genre = .pop
    var popular = song(.qq, "p1", "听妈妈的话", ["周杰伦"]); popular.genre = .pop
    var other = song(.qq, "p2", "小幸运", ["田馥甄"]); other.genre = .pop
    var rock = song(.qq, "r1", "蓝莲花", ["许巍"]); rock.genre = .rock
    let catalog = FixedCatalog(platform: .qq, answers: [
        "周杰伦": [song(.qq, "seed", "晴天", ["周杰伦"]), popular, song(.qq, "p3", "稻香", ["周杰伦"]), song(.qq, "x", "周杰伦的歌", ["某人"])],
        "流行": [other, rock],
    ])
    // No script that lists similar songs: the radio searches.
    let found = await MusicRadio(similar: FixedSimilar(lists: [:]), catalogs: [catalog]).more(seeds: [seed], avoiding: [], count: 4)
    #expect(Set(found.map(\.title)) == ["听妈妈的话", "稻香", "小幸运"])
    #expect(!found.contains { $0.title == "晴天" || $0.title == "蓝莲花" || $0.title == "周杰伦的歌" })
}

@Test func similarScriptAnswersBecomeTracks() throws {
    let reply = try JSONDecoder().decode([String: JSONValue].self, from: Data("""
    {"list": [{"platform": "qq", "id": "003PSWcB4EDl6P", "title": "开始懂了", "artists": ["孙燕姿"], "album": "我要的幸福",
      "albumID": "004KRIQr1oCp2A", "duration": 271, "artwork": "https://y.gtimg.cn/music/photo_new/T002R300x300M000004KRIQr1oCp2A.jpg",
      "number": "5646", "year": 2000},
     {"platform": "netease", "id": 569200213, "title": "消愁", "artists": ["毛不易"], "duration": 261.346},
     {"platform": "spider", "id": "1", "title": "x", "artists": []}, {"platform": "qq", "id": "", "title": "no id"}]}
    """.utf8))
    let tracks = try CloudMusicSimilar.tracks(reply)
    #expect(tracks.map(\.id) == ["qq:003PSWcB4EDl6P", "netease:569200213"])
    #expect(tracks[0].qqSongID == "5646" && tracks[0].albumIDs?[.qq] == "004KRIQr1oCp2A" && tracks[0].year == 2000 && tracks[0].duration == 271)
    #expect(throws: MusicProviderError.self) { try CloudMusicSimilar.tracks(["error": .string("network")]) }
}

/// A queue that ran out asks again for an empty batch, so an ask cut off by the app being suspended is not taken for
/// a catalog with nothing left (#9162); the asks stop after three, so a catalog that really has nothing ends the radio.
@Test func radioAsksAgainAfterAnEmptyBatchWhileTheQueueWaits() {
    var wait = MusicRadioWait()
    let asks = (1...MusicRadioWait.limit).map { _ in wait.next() }
    #expect(asks.allSatisfy { $0 })
    #expect(wait.asked == MusicRadioWait.limit)
    // A fourth empty answer ends the radio, as #7286 has it.
    let fourth = wait.next()
    #expect(!fourth)
    #expect(wait.asked == MusicRadioWait.limit)
}

/// One batch that lands clears the asks: the next time the queue runs out it gets its own three (#9162).
@Test func radioWaitStartsOverAfterABatchArrives() {
    var wait = MusicRadioWait()
    let first = wait.next()
    wait = MusicRadioWait()
    let again = wait.next()
    #expect(first && again)
    #expect(wait.asked == 1)
}

// MARK: - Instrumental

@Test func instrumentalTitlesAreRecognised() {
    let yes = [("晴天 (伴奏)", "晴天"), ("晴天（伴奏版）", "晴天"), ("晴天 - 伴奏", "晴天"), ("晴天伴奏", "晴天"), ("晴天 伴奏版", "晴天"),
               ("后来 (纯音乐)", "后来"), ("小幸运 (伴唱版)", "小幸运"), ("Shape of You (Instrumental)", "Shape of You"),
               ("Shape of You - Karaoke Version", "Shape of You"), ("Lemon (Instrumental)", "Lemon"), ("红莲华 (Off Vocal)", "红莲华"),
               ("夕日少年 (オリジナル・カラオケ)", "夕日少年"), ("Lemon Karaoke", "Lemon"), ("Dynamite (Inst.)", "Dynamite")]
    for (title, original) in yes { #expect(MusicInstrumental.names(title, accompanimentOf: original), "\(title)") }
    let no = [("晴天", "晴天"), ("晴天 (Live)", "晴天"), ("晴天的伴奏", "晴天"), ("雨天 (伴奏)", "晴天"),
              ("晴天娃娃 (伴奏)", "晴天"), ("Lemonade (Instrumental)", "Lemon"), ("爱 (伴奏)", "爱不将就"), ("晴天 (DJ版)", "晴天")]
    for (title, original) in no { #expect(!MusicInstrumental.names(title, accompanimentOf: original), "\(title)") }
}

@Test func instrumentalMatchesKeepTheSameSongByTheSameArtist() {
    let original = song(.qq, "0039MnYb0qxYhV", "晴天", ["周杰伦"], 269)
    let candidates = [
        song(.qq, "k1", "晴天 (伴奏)", ["KTV伴奏大师"], 268),        // someone else's karaoke track
        song(.qq, "k2", "晴天 (伴奏)", ["周杰伦"], 268),
        song(.netease, "k3", "晴天 (伴奏)", ["周杰伦"], 269),     // the same release again
        song(.kuwo, "k4", "晴天 (伴奏) (Live)", ["周杰伦"], 300),   // a concert's
        song(.qq, "k5", "晴天娃娃 (伴奏)", ["周杰伦"], 250),      // another song
        song(.qq, "k6", "晴天 (伴奏)", ["周杰伦"], 90),          // a 90-second cut
        song(.migu, "k7", "晴天 (纯音乐版)", ["周杰伦"], nil),
        song(.qq, "0039MnYb0qxYhV", "晴天", ["周杰伦"], 269),
    ]
    let found = MusicInstrumental.matches(MusicMatching.merge([candidates]), for: original)
    #expect(found.map(\.title) == ["晴天 (伴奏)", "晴天 (纯音乐版)"])
    #expect(found.first?.artists == ["周杰伦"])
    // A live song's accompaniment is the live one.
    let live = song(.qq, "l", "晴天 (Live)", ["周杰伦"], 300)
    #expect(MusicInstrumental.matches(candidates, for: live).map(\.id) == ["kuwo:k4"])
    // Nothing that fits: nothing at all, never a near title.
    #expect(MusicInstrumental.matches([candidates[0], candidates[4]], for: original).isEmpty)
}

@Test func instrumentalIsNotOfferedForAnInstrumentalOrAnEpisode() {
    #expect(!MusicInstrumental.canLook(song(.qq, "a", "晴天 (伴奏)", ["周杰伦"])))
    #expect(MusicInstrumental.canLook(song(.qq, "b", "晴天", ["周杰伦"])))
    #expect(MusicInstrumental.queries(for: song(.qq, "c", "晴天 (Live)", ["周杰伦"])) == ["晴天 周杰伦 伴奏", "晴天 周杰伦 instrumental"])
}

@Test func instrumentalFinderSearchesEveryCatalog() async {
    let original = song(.qq, "0039MnYb0qxYhV", "晴天", ["周杰伦"], 269)
    let qq = FixedCatalog(platform: .qq, answers: ["晴天 周杰伦 伴奏": [original, song(.qq, "k2", "晴天 (伴奏)", ["周杰伦"], 268)]])
    let netease = FixedCatalog(platform: .netease, answers: ["晴天 周杰伦 instrumental": [song(.netease, "n", "晴天 (Instrumental)", ["周杰伦"], 400)]])
    let found = await MusicInstrumentalFinder(catalogs: [qq, netease]).versions(of: original)
    #expect(found.map(\.id) == ["qq:k2"])
}

// MARK: - Live

/// Against the real catalogs and the subscription's music script, never by default:
/// `TVBOX_MUSIC_LIVE=1 SOURCES_URL=<subscription> swift test --filter MusicRadioLiveTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_MUSIC_LIVE"] == "1"), .serialized) struct MusicRadioLiveTests {
    @Test func similarSongsAndInstrumentals() async throws {
        if CloudMusic.current == nil {
            let address = try #require(ProcessInfo.processInfo.environment["SOURCES_URL"].flatMap(URL.init(string:)))
            CloudSources.current = try await CloudSources.fetch(http: HTTPClient(), address: address)
        }
        let catalogs = MusicSearchModel.defaultCatalogs()
        // A QQ song known only by its mid: the script finds its numeric ID first.
        let qq = MusicTrack(platform: .qq, songID: "0039MnYb0qxYhV", title: "晴天", artists: ["周杰伦"], duration: 269)
        let qqSimilar = try await #require(CloudMusicSimilar()).similar(to: qq)
        print("[radio-live] QQ 晴天 similar \(qqSimilar.count): \(qqSimilar.prefix(6).map { $0.title + "/" + $0.artistLine })")
        #expect(!qqSimilar.isEmpty)
        let qqInstrumental = await MusicInstrumentalFinder(catalogs: catalogs).versions(of: qq)
        print("[radio-live] QQ 晴天 instrumental \(qqInstrumental.map { "\($0.title)/\($0.artistLine) \($0.ids.keys.map(\.rawValue).sorted())" })")
        for query in ["晴天 周杰伦", "孤勇者 陈奕迅", "后来 刘若英", "Shape of You Ed Sheeran"] {
            let seed = try #require(MusicMatching.rank(MusicMatching.merge(await withTaskGroup(of: [MusicTrack].self) { group in
                for catalog in catalogs.prefix(2) { group.addTask { (try? await catalog.search(query, page: 1)) ?? [] } }
                var lists: [[MusicTrack]] = []
                for await list in group { lists.append(list) }
                return lists
            }), query: query).first)
            let similar = try await #require(CloudMusicSimilar()).similar(to: seed)
            print("[radio-live] \(query) → \(seed.title) / \(seed.artistLine) ids=\(seed.ids.keys.map(\.rawValue).sorted()): similar \(similar.count): \(similar.prefix(6).map { $0.title + "/" + $0.artistLine })")
            let batch = await MusicRadio(similar: CloudMusicSimilar(), catalogs: MusicRadio.defaultCatalogs()).more(seeds: [seed], avoiding: [])
            print("[radio-live]    batch \(batch.count): \(batch.map { $0.title + "/" + $0.artistLine })")
            let fallback = await MusicRadio(similar: nil, catalogs: MusicRadio.defaultCatalogs()).more(seeds: [seed], avoiding: [])
            print("[radio-live]    no-script batch \(fallback.count): \(fallback.map { $0.title + "/" + $0.artistLine })")
            let instrumentals = await MusicInstrumentalFinder(catalogs: catalogs).versions(of: seed)
            print("[radio-live]    instrumental \(instrumentals.count): \(instrumentals.map { "\($0.title)/\($0.artistLine) \($0.duration.map { String(format: "%.0fs", $0) } ?? "-") \($0.ids.keys.map(\.rawValue).sorted())" })")
            #expect(!batch.isEmpty)
        }
    }
}
