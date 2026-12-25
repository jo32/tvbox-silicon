import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://sub.example/config.json")!

private func site(_ key: String, _ name: String) -> Site { Site(key: key, name: name, type: 3, api: "./\(key).js", raw: [:]) }

private func scratchDefaults() -> UserDefaults {
    let name = "MusicSpidersTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

// The report: one spider file was music as "明明音乐-映匣.js" and video as "Mingming.js". A mark decides, whatever the name.
@Test func aMarkDecidesWhatASourceIsWhateverItsName() {
    let defaults = scratchDefaults()
    let named = site("mm1", "明明音乐-映匣"), plain = site("mm2", "Mingming")
    #expect(SourceMediaKinds.kind(named, origin: origin, defaults: defaults) == .automatic)
    SourceMediaKinds.set(.music, for: plain, origin: origin, defaults: defaults)
    SourceMediaKinds.set(.video, for: named, origin: origin, defaults: defaults)
    #expect(SourceMediaKinds.kind(plain, origin: origin, defaults: defaults) == .music)
    #expect(SourceMediaKinds.kind(named, origin: origin, defaults: defaults) == .video)
    // Back to automatic forgets the mark.
    SourceMediaKinds.set(.automatic, for: plain, origin: origin, defaults: defaults)
    #expect(SourceMediaKinds.all(defaults: defaults).count == 1)
    // Another subscription's source with the same key is another source.
    #expect(SourceMediaKinds.kind(named, origin: URL(string: "https://other.example/")!, defaults: defaults) == .automatic)
}

@Test func musicSubscriptionSourcesAreOnlyTheMarkedOnes() {
    let defaults = scratchDefaults()
    let sites = [site("a", "视频"), site("b", "Mingming"), site("c", "音乐")]
    let subscription = Subscription(origin: origin, importedAt: Date(), sites: sites, lives: [], raw: [:])
    #expect(MusicSpiders.marked(in: subscription, defaults: defaults).isEmpty)
    SourceMediaKinds.set(.music, for: sites[1], origin: origin, defaults: defaults)
    #expect(MusicSpiders.marked(in: subscription, defaults: defaults).map(\.name) == ["Mingming"])
}

@Test func spiderSongsReadTheirArtistsFromRemarksOrEpisodeNames() throws {
    let spider = MusicSpider(id: "s", name: "明明", client: CatalogClient(site: site("s", "明明"), origin: origin))
    let song = Video(id: "wy:1:%E6%99%B4%E5%A4%A9:%E5%91%A8%E6%9D%B0%E4%BC%A6", name: "晴天", remarks: "周杰伦 / 林俊杰 · 网易云")
    let track = MusicSpiderItems.track(song, spider: spider)
    #expect(track.title == "晴天")
    #expect(track.artists == ["周杰伦", "林俊杰"])
    let songID = try #require(track.ids[.spider])
    #expect(MusicSpiderReference.decode(songID) == ["vod", "s", song.id])

    // Remarks combining artist and length, either way round and with or without spaces:
    // read whole, the artist was "周杰伦·3:45" and the length was lost.
    for remarks in ["周杰伦·3:45", "周杰伦 · 3:45", "3:45 · 周杰伦", "周杰伦 · 3:45 · 网易云"] {
        let combined = MusicSpiderItems.track(Video(id: "wy:3", name: "晴天", remarks: remarks), spider: spider)
        #expect(combined.artists == ["周杰伦"], "\(remarks)")
        #expect(combined.duration == 225, "\(remarks)")
    }
    #expect(MusicSpiderItems.artists("周杰伦 / 林俊杰 · 3:45") == ["周杰伦", "林俊杰"])
    // The dot inside a transliterated name isn't a separator.
    #expect(MusicSpiderItems.artists("泰勒·斯威夫特") == ["泰勒·斯威夫特"])
    #expect(MusicSpiderItems.artists("泰勒·斯威夫特·3:45") == ["泰勒·斯威夫特"])
    #expect(MusicSpiderItems.artists("无损 · 泰勒·斯威夫特 · 网易云") == ["泰勒·斯威夫特"])
    #expect(MusicSpiderItems.length(inRemarks: "周杰伦 · 网易云") == nil)
    #expect(MusicSpiderItems.length(inRemarks: "3:45") == 225)

    let list = Video(id: "playlist:9", name: "热歌")
    let episode = Episode(id: "wy:2", name: "稻香 - 周杰伦", address: "wy:2", flag: "专线")
    let fromList = MusicSpiderItems.track(episode, of: list, spider: spider)
    #expect(fromList.title == "稻香")
    #expect(fromList.artists == ["周杰伦"])
    let episodeID = try #require(fromList.ids[.spider])
    #expect(MusicSpiderReference.decode(episodeID) == ["ep", "s", "playlist:9", "专线", "wy:2"])
}

@Test func aSpiderMatchNeedsTheTitleAndAnArtist() {
    let catalog = MusicTrack(platform: .qq, songID: "q1", title: "晴天", artists: ["周杰伦"], duration: 269)
    let same = MusicTrack(platform: .spider, songID: "x", title: "晴天", artists: ["周杰伦", "林俊杰"])
    let other = MusicTrack(platform: .spider, songID: "y", title: "晴天", artists: ["别人"])
    let live = MusicTrack(platform: .spider, songID: "z", title: "晴天 (Live)", artists: ["周杰伦"])
    #expect(MusicMatching.sameSong(catalog, same))
    #expect(!MusicMatching.sameSong(catalog, other))
    #expect(!MusicMatching.sameSong(catalog, live))
}

@Test func musicNamesAreSuggestedButNotBooksOrKaraoke() {
    #expect(AudioSources.looksLikeMusic(name: "明明音乐-映匣"))
    #expect(AudioSources.looksLikeMusic(name: "🎼易听┃音乐🎼"))
    #expect(!AudioSources.looksLikeMusic(name: "🎼KTV┃音乐🎼"))
    #expect(!AudioSources.looksLikeMusic(name: "🎃‍小红┃听书🎃"))
}

// The report: a podcaster among a search's results ("削傻龙", remarks "歌曲9997首") played as a song by "歌曲9997首" (#6709).
@Test func aResultThatSaysHowManySongsItHoldsIsAList() throws {
    #expect(MusicSpiderItems.songCount("歌曲9997首") == 9997)
    for remarks in ["歌曲:9997首", "歌曲：10000首", "歌曲 : 28首", "9997首", "共30首", " 共 30 首 ", "声音:12集", "120期", "30首歌曲", "單曲 8 首"] { #expect(MusicSpiderItems.songCount(remarks) != nil, "\(remarks)") }
    for remarks in ["", "周杰伦", "周杰伦 / 林俊杰 · 网易云", "第3首", "1989", "五月天 · 12首精选", "2024-12-01期待"] { #expect(MusicSpiderItems.songCount(remarks) == nil, "\(remarks)") }

    let spider = MusicSpider(id: "s", name: "酷我", client: CatalogClient(site: site("s", "酷我"), origin: origin))
    let list = try #require(MusicSpiderItems.playlist(Video(id: "artist:7", name: "削傻龙", remarks: "歌曲9997首"), spider: spider))
    #expect(list.kind == .playlist && list.title == "削傻龙" && list.trackCount == 9997)
    #expect(MusicSpiderReference.decode(list.collectionID) == ["vod", "s", "artist:7"])
    #expect(MusicSpiderItems.playlist(Video(id: "1", name: "晴天", remarks: "周杰伦"), spider: spider) == nil)
}

@Test func aSourceSearchGivesSongsAndListsFromOneAnswer() async throws {
    let asked = Locked(0)
    AgentStubProtocol.register("music-source.example") { _, _ in
        asked.value += 1
        Thread.sleep(forTimeInterval: 0.5)
        return .init(text: #"""
        {"list": [{"vod_id": "artist:7", "vod_name": "削傻龙", "vod_pic": "https://img.example/7.jpg", "vod_remarks": "歌曲9997首"},
                  {"vod_id": "song:1", "vod_name": "晴天", "vod_pic": "https://img.example/1.jpg", "vod_remarks": "周杰伦"}]}
        """#)
    }
    let source = Site(key: "kw", name: "酷我", type: 1, api: "https://music-source.example/api", raw: [:])
    let spiders = MusicSpiders()
    spiders.set([MusicSpider(id: "kw", name: "酷我", client: CatalogClient(site: source, origin: origin, http: HTTPClient(session: AgentStubProtocol.session())))])
    let catalog = MusicSpiderCatalog(registry: spiders)
    async let songs = catalog.search("test", page: 1)
    async let lists = catalog.searchCollections("test", kind: .playlist, page: 1)
    let (found, opened) = try await (songs, lists)
    #expect(found.map(\.title) == ["晴天"])
    #expect(opened.map(\.title) == ["削傻龙"])
    #expect(asked.value == 1)
    #expect(try await catalog.searchCollections("test", kind: .album, page: 1).isEmpty)
}

/// An audiobook runs past the five hundred songs a playlist is cut at: every chapter is listed (#8770).
@Test func aLongAudiobookListsAllItsChapters() async throws {
    let chapters = (1...1200).map { "第\($0)集$https://audio.example/\($0).mp3" }.joined(separator: "#")
    AgentStubProtocol.register("audiobook-source.example") { _, _ in
        .init(text: #"{"list": [{"vod_id": "book", "vod_name": "神秘复苏", "vod_play_from": "听书", "vod_play_url": ""# + chapters + #""}]}"#)
    }
    let source = Site(key: "book", name: "听书", type: 1, api: "https://audiobook-source.example/api", raw: [:])
    let spiders = MusicSpiders()
    spiders.set([MusicSpider(id: "book", name: "听书", client: CatalogClient(site: source, origin: origin, http: HTTPClient(session: AgentStubProtocol.session())))])
    let book = MusicCollection(kind: .playlist, platform: .spider, collectionID: MusicSpiderReference.encode(["vod", "book", "book"]), title: "神秘复苏")
    #expect(try await MusicSpiderCatalog(registry: spiders).tracks(of: book).count == 1200)
}

/// A subscription's common type (#9092): one kind for all its sources, or nil when they differ.
@Test func subscriptionCommonKind() throws {
    let suite = "sourceKinds." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://example.com/config.json")!
    let sites = [site("a", "A"), site("b", "B")]
    #expect(SourceMediaKinds.common(sites, origin: origin, defaults: defaults) == .automatic)
    SourceMediaKinds.set(.music, for: sites.map { (site: $0, origin: origin) }, defaults: defaults)
    #expect(SourceMediaKinds.common(sites, origin: origin, defaults: defaults) == .music)
    SourceMediaKinds.set(.video, for: sites[0], origin: origin, defaults: defaults)
    #expect(SourceMediaKinds.common(sites, origin: origin, defaults: defaults) == nil)
    #expect(SourceMediaKinds.common([], origin: origin, defaults: defaults) == nil)
}
