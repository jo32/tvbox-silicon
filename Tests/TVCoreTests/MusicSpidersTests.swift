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
