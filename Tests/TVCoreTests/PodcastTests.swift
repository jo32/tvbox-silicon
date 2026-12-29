import Foundation
import Testing
@testable import TVCore

// Music › Podcasts (#7406): feeds read as shows and episodes, listening places, played marks and their sync.

private let feedURL = URL(string: "https://feeds.example.com/show.xml")!

private let podcastRSS = """
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
 <channel>
  <title>Example Talk</title>
  <link>https://example.com/</link>
  <itunes:author>Example Network</itunes:author>
  <itunes:summary>Two people talk about things.</itunes:summary>
  <itunes:image href="https://example.com/cover.jpg"/>
  <itunes:owner><itunes:name>Owner Name</itunes:name></itunes:owner>
  <item>
   <title>Episode 1</title>
   <guid isPermaLink="false">ep-1</guid>
   <pubDate>Mon, 01 Dec 2026 08:00:00 GMT</pubDate>
   <itunes:duration>1:02:03</itunes:duration>
   <enclosure url="https://cdn.example.com/1.mp3" type="audio/mpeg" length="1234"/>
  </item>
  <item>
   <title>Episode 3</title>
   <guid>ep-3</guid>
   <pubDate>Wed, 17 Dec 2026 08:00:00 GMT</pubDate>
   <itunes:duration>45:10</itunes:duration>
   <itunes:image href="https://example.com/ep3.jpg"/>
   <description><![CDATA[<p>Notes <b>here</b></p>]]></description>
   <enclosure url="/files/3.m4a" type="" />
  </item>
  <item>
   <title>Bonus: a page without sound</title>
   <guid>post</guid>
   <pubDate>Thu, 18 Dec 2026 08:00:00 GMT</pubDate>
  </item>
  <item>
   <title>Episode 2</title>
   <guid>ep-2</guid>
   <pubDate>Mon, 08 Dec 2026 08:00:00 GMT</pubDate>
   <itunes:duration>3600</itunes:duration>
   <enclosure url="https://cdn.example.com/2.mp3" type="audio/mpeg"/>
  </item>
  <item>
   <title>Show art</title>
   <guid>art</guid>
   <enclosure url="https://cdn.example.com/art.png" type="image/png"/>
  </item>
 </channel>
</rss>
"""

@Test func podcastFeedReadsShowAndEpisodesNewestFirst() throws {
    let document = try FeedParser.parse(Data(podcastRSS.utf8), baseURL: feedURL)
    #expect(PodcastFeed.isPodcast(document))
    let episodes = PodcastFeed.episodes(document, feed: feedURL)
    // The item without a file and the picture are no episodes.
    #expect(episodes.map(\.guid) == ["ep-3", "ep-2", "ep-1"])
    #expect(episodes.map(\.duration) == [2710, 3600, 3723])
    // An empty type with a sound file's extension is an episode; relative files resolve against the feed.
    #expect(episodes[0].audio.absoluteString == "https://feeds.example.com/files/3.m4a")
    #expect(episodes[0].image?.absoluteString == "https://example.com/ep3.jpg")
    #expect(episodes[0].summary == "Notes here")
    let show = PodcastFeed.show(document, feed: feedURL, episodes: episodes)
    #expect(show.title == "Example Talk")
    // <itunes:author>, not the owner's <itunes:name>.
    #expect(show.author == "Example Network")
    #expect(show.image?.absoluteString == "https://example.com/cover.jpg")
    #expect(show.summary == "Two people talk about things.")
    #expect(show.latest == episodes[0].published)
}

@Test func itunesDurationFormats() {
    #expect(FeedParser.duration("3723") == 3723)
    #expect(FeedParser.duration("3723.5") == 3723.5)
    #expect(FeedParser.duration("62:03") == 3723)
    #expect(FeedParser.duration("1:02:03") == 3723)
    #expect(FeedParser.duration(" 45:00 ") == 2700)
    #expect(FeedParser.duration("00:00:00") == nil)
    #expect(FeedParser.duration("") == nil)
    #expect(FeedParser.duration("about an hour") == nil)
    #expect(FeedParser.duration("1:2:3:4") == nil)
    #expect(FeedParser.duration("-5") == nil)
    #expect(FeedParser.duration("1:-2:03") == nil)
}

@Test func atomPodcastFeedTakesEnclosureLinksAndAuthor() throws {
    let atom = """
    <?xml version="1.0" encoding="utf-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom">
      <title>Atom Cast</title>
      <author><name>Atom Host</name></author>
      <link href="https://atom.example.com/"/>
      <entry>
        <title>First</title>
        <id>urn:uuid:1</id>
        <published>2026-12-10T10:00:00Z</published>
        <link rel="alternate" href="https://atom.example.com/1"/>
        <link rel="enclosure" href="https://atom.example.com/1.mp3" type="audio/mpeg" length="10"/>
      </entry>
      <entry>
        <title>Second</title>
        <id>urn:uuid:2</id>
        <updated>2026-12-12T10:00:00Z</updated>
        <link rel="enclosure" href="https://atom.example.com/2.mp3" type="audio/mpeg"/>
      </entry>
    </feed>
    """
    let document = try FeedParser.parse(Data(atom.utf8), baseURL: URL(string: "https://atom.example.com/feed"))
    #expect(document.author == "Atom Host")
    #expect(PodcastFeed.isPodcast(document))
    let episodes = PodcastFeed.episodes(document, feed: feedURL)
    // An entry with only <updated> is dated by it.
    #expect(episodes.map(\.guid) == ["urn:uuid:2", "urn:uuid:1"])
    #expect(episodes[1].link?.absoluteString == "https://atom.example.com/1")
    #expect(episodes[1].audio.absoluteString == "https://atom.example.com/1.mp3")
}

@Test func articleAndVideoFeedsAreNotPodcasts() throws {
    let articles = """
    <rss version="2.0"><channel><title>News</title>
      <item><title>A</title><link>https://n.example.com/a</link></item>
      <item><title>B</title><link>https://n.example.com/b</link><enclosure url="https://n.example.com/b.jpg" type="image/jpeg"/></item>
    </channel></rss>
    """
    let news = try FeedParser.parse(Data(articles.utf8))
    #expect(!PodcastFeed.isPodcast(news))
    #expect(PodcastFeed.episodes(news, feed: feedURL).isEmpty)
    let videos = """
    <rss version="2.0"><channel><title>Clips</title>
      <item><title>A</title><guid>a</guid><enclosure url="https://v.example.com/a.mp4" type="video/mp4"/></item>
    </channel></rss>
    """
    let clips = try FeedParser.parse(Data(videos.utf8))
    // A video feed stays in RSS when added as a subscription, but its page still lists the episode.
    #expect(!PodcastFeed.isPodcast(clips))
    #expect(PodcastFeed.episodes(clips, feed: feedURL).count == 1)
}

@Test func podcastFeedKeepsEachEpisodeOnceAndUndatedLast() throws {
    let rss = """
    <rss version="2.0"><channel><title>Loose</title>
      <item><title>Undated</title><guid>u</guid><enclosure url="https://x.example.com/u.mp3" type="audio/mpeg"/></item>
      <item><title>Dated</title><guid>d</guid><pubDate>Mon, 01 Dec 2026 08:00:00 GMT</pubDate><enclosure url="https://x.example.com/d.mp3" type="audio/mpeg"/></item>
      <item><title>Dated again</title><guid>d</guid><enclosure url="https://x.example.com/d2.mp3" type="audio/mpeg"/></item>
      <item><enclosure url="https://x.example.com/no-guid-or-title.mp3"/></item>
    </channel></rss>
    """
    let episodes = PodcastFeed.episodes(try FeedParser.parse(Data(rss.utf8)), feed: feedURL)
    #expect(episodes.map(\.title) == ["Dated", "Undated", "no-guid-or-title"])
    #expect(episodes[2].guid == "https://x.example.com/no-guid-or-title.mp3")
}

// MARK: Listening places

@Test func progressCountsTheEndAsPlayed() {
    let hour = 3600.0
    #expect(PodcastProgress.listened(position: 600, duration: hour).resumePosition == 600)
    #expect(PodcastProgress.listened(position: 600, duration: hour).played == false)
    // The last 30 seconds of a long episode are its end.
    let end = PodcastProgress.listened(position: hour - 20, duration: hour)
    #expect(end.played && end.position == 0 && end.resumePosition == nil)
    #expect(!PodcastProgress.listened(position: hour - 40, duration: hour).played)
    // A short one ends in its last 5%.
    #expect(!PodcastProgress.listened(position: 100, duration: 120).played)
    #expect(PodcastProgress.listened(position: 115, duration: 120).played)
    // Barely started starts over; an unknown length is never played.
    #expect(PodcastProgress.listened(position: 5, duration: hour).resumePosition == nil)
    #expect(!PodcastProgress.listened(position: 9_000, duration: 0).played)
    #expect(PodcastProgress.listened(position: .nan, duration: hour).position == 0)
}

@Test func episodeStateFollowsProgress() {
    #expect(PodcastEpisodeState(nil) == .unplayed)
    #expect(PodcastEpisodeState(.listened(position: 3, duration: 100)) == .unplayed)
    #expect(PodcastEpisodeState(.listened(position: 30, duration: 120)) == .inProgress(remaining: 90, fraction: 0.25))
    // The feed's length stands in when the player didn't know one.
    #expect(PodcastEpisodeState(.listened(position: 60, duration: 0), duration: 240) == .inProgress(remaining: 180, fraction: 0.25))
    #expect(PodcastEpisodeState(.marked(played: true)) == .played)
    #expect(PodcastEpisodeState(.marked(played: false)) == .unplayed)
}

private func temporaryStore() throws -> (PodcastStore, URL) {
    let url = FileManager.default.temporaryDirectory.appending(path: "podcasts-\(UUID().uuidString)/Podcasts.sqlite")
    return (try PodcastStore(url: url), url)
}

private func episode(_ guid: String, daysAgo: Double, duration: Double? = 3600) -> PodcastEpisode {
    PodcastEpisode(feed: feedURL, guid: guid, title: guid, published: Date(timeIntervalSinceNow: -daysAgo * 86_400), duration: duration,
                   audio: URL(string: "https://cdn.example.com/\(guid).mp3")!, type: "audio/mpeg")
}

@MainActor @Test func libraryKeepsSubscriptionsAndPlacesAcrossLaunches() async throws {
    let (store, url) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let library = PodcastLibrary(store: store)
    var showChanges = 0, progressChanges = 0
    library.onShowsChange = { showChanges += 1 }
    library.onProgressChange = { progressChanges += 1 }
    let episodes = [episode("b", daysAgo: 1), episode("a", daysAgo: 8)]
    library.subscribe(PodcastShow(feed: feedURL, title: "Show", summary: "Long text", image: URL(string: "https://example.com/c.jpg")), episodes: episodes)
    library.subscribe(PodcastShow(feed: feedURL, title: "Show again"), episodes: [])
    #expect(library.shows.count == 1 && showChanges == 1)
    library.record(episodes[1].id, position: 1200, duration: 3600)
    library.setPlayed(true, [episodes[0]])
    #expect(progressChanges == 2)
    // The same place again is no change to save or sync.
    library.record(episodes[1].id, position: 1200.4, duration: 3600)
    #expect(progressChanges == 2)
    store.flush()

    let second = try PodcastStore(url: url)
    let reopened = PodcastLibrary(store: second)
    #expect(reopened.shows.map(\.title) == ["Show"])
    #expect(reopened.resumePosition(of: episodes[1]) == 1200)
    #expect(reopened.state(of: episodes[0]) == .played)
    await reopened.loadEpisodes(feedURL)
    #expect(reopened.episodes[feedURL.absoluteString]?.map(\.guid) == ["b", "a"])
    await reopened.reloadRecent()
    #expect(reopened.recent.map(\.guid) == ["b", "a"])

    reopened.setPlayed(false, [episodes[0]])
    #expect(reopened.state(of: episodes[0]) == .unplayed)
    reopened.unsubscribe(feedURL)
    #expect(reopened.shows.isEmpty && reopened.recent.isEmpty)
    second.flush()
    #expect(try second.episodes(feed: feedURL).isEmpty)
}

@MainActor @Test func podcastSyncMergesShowsAndNewestPlaces() {
    let library = PodcastLibrary(store: nil)
    let other = URL(string: "https://other.example.com/feed")!
    library.subscribe(PodcastShow(feed: feedURL, title: "Here", summary: "Kept here"), episodes: [])
    // What iCloud carries leaves out the description and fetch times.
    #expect(library.syncValues[feedURL.absoluteString]?.summary == nil)
    let now = Date()
    library.adopt([CloudSyncItem(id: feedURL.absoluteString, value: PodcastShow(feed: feedURL, title: "Here"), stamp: now),
                   CloudSyncItem(id: other.absoluteString, value: PodcastShow(feed: other, title: "There"), stamp: now)])
    #expect(Set(library.shows.map(\.title)) == ["Here", "There"])
    #expect(library.show(feedURL)?.summary == "Kept here")
    // Unsubscribed on another device.
    library.adopt([CloudSyncItem(id: other.absoluteString, value: PodcastShow(feed: other, title: "There"), stamp: now)])
    #expect(library.shows.map(\.title) == ["There"])

    library.record("k1", position: 100, duration: 1000)
    let local = library.progress["k1"]!
    // An older place from elsewhere loses; a newer one wins; places missing from iCloud stay.
    library.adoptProgress([CloudSyncItem(id: "k1", value: PodcastProgress(position: 50, duration: 1000, played: false,
                                                                           updated: local.updated.addingTimeInterval(-60)), stamp: now)])
    #expect(library.progress["k1"]?.position == 100)
    library.adoptProgress([CloudSyncItem(id: "k2", value: .marked(played: true, at: now), stamp: now)])
    #expect(library.progress["k1"] != nil && library.progress["k2"]?.played == true)
    library.adoptProgress([CloudSyncItem(id: "k1", value: PodcastProgress(position: 700, duration: 1000, played: false,
                                                                           updated: local.updated.addingTimeInterval(60)), stamp: now)])
    #expect(library.progress["k1"]?.position == 700)
    // iCloud carries only the newest places.
    for index in 0..<10 { library.record("many\(index)", position: 100, duration: 1000) }
    #expect(library.progressSyncValues(limit: 5).count == 5)
}

// MARK: Directory and playback

@Test func directoryResultsNeedAFeed() throws {
    let json = """
    {"resultCount": 3, "results": [
      {"collectionId": 1, "collectionName": "Has Feed", "artistName": "Host", "feedUrl": "https://feed.example.com/a",
       "artworkUrl600": "https://img.example.com/600.jpg", "primaryGenreName": "Comedy", "trackCount": 12},
      {"collectionId": 2, "collectionName": "Apple only"},
      {"collectionId": 3, "collectionName": "Same feed", "feedUrl": "https://feed.example.com/a"}
    ]}
    """
    let results = try PodcastDirectory.results(Data(json.utf8))
    #expect(results.map(\.title) == ["Has Feed"])
    #expect(results[0].artwork?.absoluteString == "https://img.example.com/600.jpg")
    #expect(results[0].episodeCount == 12)
    let url = try #require(PodcastDirectory.searchURL("开始 说", country: "cn"))
    #expect(url.absoluteString.hasPrefix("https://itunes.apple.com/search?media=podcast"))
    #expect(url.query()?.contains("country=cn") == true)
    #expect(PodcastDirectory.appleID(in: "https://podcasts.apple.com/cn/podcast/some-show/id1234567890") == 1234567890)
    #expect(PodcastDirectory.appleID(in: "https://podcasts.apple.com/us/podcast/x/id42?i=1000") == 42)
    #expect(PodcastDirectory.appleID(in: "https://example.com/id42") == nil)
    #expect(PodcastDirectory.link(" https://feeds.example.com/a.xml ")?.host() == "feeds.example.com")
    #expect(PodcastDirectory.link("some show name") == nil)
    #expect(PodcastDirectory.link("ftp://example.com/feed") == nil)
}

@Test func episodePlaysAsASourceEpisodeOfItsShow() {
    let item = episode("ep-9", daysAgo: 0, duration: 1800)
    let track = item.track(show: "The Show", cover: URL(string: "https://example.com/cover.jpg"))
    #expect(track.title == "ep-9" && track.artists == ["The Show"])
    #expect(track.artwork?.absoluteString == "https://example.com/cover.jpg")
    #expect(track.duration == 1800)
    #expect(track.source?.address == item.audio.absoluteString)
    #expect(track.source?.podcastKey == item.id)
    // Talk: no lyrics are looked up for it.
    #expect(MusicSourceSong.guesses(for: track).isEmpty)
    let other = MusicTrack(source: PlaybackHistoryContext(origin: feedURL, sourceKey: "site", sourceName: "Site", videoID: "v", videoName: "V",
                                                          episodeID: "e", episodeName: "E", episodeFlag: ""), address: "x")
    #expect(other.source?.podcastKey == nil)
}

/// Against Apple's directory and a real feed: `TVBOX_PODCAST_LIVE=1 swift test --filter livePodcast`.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_PODCAST_LIVE"] == "1"))
func livePodcastSearchAndFeed() async throws {
    let found = try await PodcastDirectory.search("technology")
    let first = try #require(found.first)
    let library = PodcastLibrary(store: nil)
    let fetched = try await library.refresh(first.feed)
    print("[live] \(first.title): \(fetched.episodes.count) episodes, newest \(fetched.episodes.first?.title ?? "-") \(fetched.episodes.first?.duration ?? 0)s")
    #expect(!fetched.episodes.isEmpty)
    #expect(fetched.episodes.allSatisfy { $0.audio.scheme == "https" || $0.audio.scheme == "http" })
}

// MARK: Apple Podcasts links and the directory's episodes

@Test func applePodcastsLinksGiveTheShowID() {
    // With and without the country, an episode's ?i= (its show), the older itunes.apple.com form, no scheme.
    #expect(PodcastDirectory.appleID(in: "https://podcasts.apple.com/cn/podcast/%E5%BF%BD%E5%B7%A6%E5%BF%BD%E5%8F%B3/id1493503146") == 1493503146)
    #expect(PodcastDirectory.appleID(in: "https://podcasts.apple.com/podcast/the-daily/id1200361736") == 1200361736)
    #expect(PodcastDirectory.appleID(in: "https://podcasts.apple.com/us/podcast/the-daily/id1200361736?i=1000690000000") == 1200361736)
    #expect(PodcastDirectory.appleID(in: "https://itunes.apple.com/us/podcast/the-daily/id1200361736?mt=2") == 1200361736)
    #expect(PodcastDirectory.appleID(in: "https://itunes.apple.com/WebObjects/MZStore.woa/wa/viewPodcast?id=1200361736") == 1200361736)
    #expect(PodcastDirectory.appleID(in: "podcasts.apple.com/cn/podcast/忽左忽右/id1493503146") == 1493503146)
    // In the words a Share button copies, and with punctuation pasted onto its end.
    #expect(PodcastDirectory.appleID(in: "Listen to The Daily on Apple Podcasts. https://podcasts.apple.com/us/podcast/the-daily/id1200361736 enjoy") == 1200361736)
    #expect(PodcastDirectory.appleID(in: "在 Apple 播客上收听忽左忽右：https://podcasts.apple.com/cn/podcast/忽左忽右/id1493503146。") == 1493503146)
    #expect(PodcastDirectory.appleID(in: "see (https://podcasts.apple.com/us/podcast/x/id42).") == 42)
    // Not Apple's, or only named inside another address.
    #expect(PodcastDirectory.appleID(in: "https://example.com/podcast/id42") == nil)
    #expect(PodcastDirectory.appleID(in: "https://example.com/go?to=https://podcasts.apple.com/us/podcast/x/id42") == nil)
    #expect(PodcastDirectory.appleID(in: "https://example.com/podcasts.apple.com/id42") == nil)
    #expect(PodcastDirectory.appleID(in: "https://podcasts.apple.com/us/browse") == nil)
    #expect(PodcastDirectory.appleID(in: "I like Apple Podcasts") == nil)
}

private let refusalPage = """
\u{FEFF}
<!doctype html>
<html lang="zh-CN"><head><title>403 · 无法访问</title></head><body>denied by IP ACL</body></html>
"""

@Test func aWebPageInsteadOfAFeedIsSaidPlainly() throws {
    #expect(PodcastFeed.isWebPage(Data(refusalPage.utf8)))
    #expect(PodcastFeed.isWebPage(Data("  <HTML><body>hi</body></HTML>".utf8)))
    #expect(!PodcastFeed.isWebPage(Data(podcastRSS.utf8)))
    #expect(throws: PodcastFeedError.noEpisodeList) { try PodcastFeed.read(Data(refusalPage.utf8), feed: feedURL, baseURL: nil) }
    #expect(throws: PodcastFeedError.noEpisodeList) { try PodcastFeed.read(Data("not xml at all".utf8), feed: feedURL, baseURL: nil) }
    #expect(try PodcastFeed.read(Data(podcastRSS.utf8), feed: feedURL, baseURL: nil).show.title == "Example Talk")
    #expect(PodcastFeedError.noEpisodeList.errorDescription?.contains("NSXMLParser") == false)
}

private let lookupJSON = """
{"resultCount": 4, "results": [
  {"wrapperType": "track", "kind": "podcast", "collectionId": 1703939182, "collectionName": "投资ABC", "artistName": "有知有行",
   "feedUrl": "https://feed.example.com/abc", "collectionViewUrl": "https://podcasts.apple.com/cn/podcast/abc/id1703939182",
   "artworkUrl600": "https://is1-ssl.mzstatic.com/abc/600x600bb.jpg", "trackCount": 70, "genres": ["Business", "Podcasts"]},
  {"wrapperType": "podcastEpisode", "kind": "podcast-episode", "collectionId": 1703939182, "trackId": 1000806080065,
   "trackName": "E68 older", "releaseDate": "2026-11-30T00:00:00Z", "trackTimeMillis": 1800000,
   "episodeUrl": "https://media.example.com/e68.m4a", "episodeGuid": "guid-68", "description": " Notes\\nline two ",
   "episodeFileExtension": "m4a", "episodeContentType": "audio", "artworkUrl600": "https://img.example.com/e68.jpg",
   "trackViewUrl": "https://podcasts.apple.com/cn/podcast/e68/id1703939182?i=1000806080065",
   "genres": [{"name": "Business", "id": "1321"}]},
  {"wrapperType": "podcastEpisode", "trackName": "E69 newest", "releaseDate": "2026-12-07T00:00:00.000Z", "trackTimeMillis": 3602000,
   "episodeUrl": "https://media.example.com/e69.mp3", "episodeGuid": "guid-69", "shortDescription": "Short",
   "episodeFileExtension": "mp3", "episodeContentType": "audio"},
  {"wrapperType": "podcastEpisode", "trackName": "No file", "episodeGuid": "guid-x"},
  {"wrapperType": "podcastEpisode", "trackName": "Odd values", "trackTimeMillis": "60000", "releaseDate": 5,
   "episodeUrl": "https://media.example.com/odd.mp3"}
]}
"""

@Test func directoryEpisodesStandInForTheFeed() throws {
    let feed = URL(string: "https://feed.example.com/abc")!
    let (show, episodes) = try #require(try PodcastDirectory.show(lookup: Data(lookupJSON.utf8), appleID: 1703939182, feed: feed))
    #expect(show.title == "投资ABC" && show.author == "有知有行" && show.appleID == 1703939182 && show.feed == feed)
    #expect(show.image?.absoluteString == "https://is1-ssl.mzstatic.com/abc/600x600bb.jpg")
    // Newest first; the one without a file is left out; odd values don't lose the list.
    #expect(episodes.map(\.title) == ["E69 newest", "E68 older", "Odd values"])
    let e68 = episodes[1]
    // The feed's own keys, so places kept while the feed was read stay theirs.
    #expect(e68.id == PodcastEpisode.key(feed: feed, guid: "guid-68"))
    #expect(e68.duration == 1800 && e68.type == "audio/mp4" && e68.summary == "Notes\nline two")
    #expect(e68.audio.absoluteString == "https://media.example.com/e68.m4a" && e68.image?.absoluteString == "https://img.example.com/e68.jpg")
    #expect(e68.published == Date(timeIntervalSince1970: 1_795_996_800))
    #expect(episodes[0].type == "audio/mpeg" && episodes[0].summary == "Short" && episodes[0].published != nil)
    #expect(episodes[2].guid == "https://media.example.com/odd.mp3" && episodes[2].duration == 60)
    #expect(show.latest == episodes[0].published)
    // No feed given: the directory's.
    #expect(try PodcastDirectory.show(lookup: Data(lookupJSON.utf8), appleID: 1, feed: nil)?.show.feed == feed)
    #expect(try PodcastDirectory.show(lookup: Data(#"{"results": []}"#.utf8), appleID: 1, feed: feed) == nil)
    let url = try #require(PodcastDirectory.episodesURL(appleID: 1703939182, country: "cn"))
    #expect(url.absoluteString == "https://itunes.apple.com/lookup?id=1703939182&entity=podcastEpisode&limit=300&country=cn")
}

/// The feed host answers with its refusal page; Apple's directory lists the episodes.
private final class RefusingFeedProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var lookups = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String
        if url.host() == "itunes.apple.com" { Self.lookups += 1; body = lookupJSON } else { body = refusalPage }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Test func refreshFallsBackToTheDirectoryAndRemembersTheAppleID() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RefusingFeedProtocol.self]
    let http = HTTPClient(session: URLSession(configuration: configuration))
    let feed = URL(string: "https://feed.example.com/abc")!
    let library = PodcastLibrary(store: nil)
    // No Apple ID known: the plain words, not the parser's.
    await #expect(throws: PodcastFeedError.noEpisodeList) { try await library.refresh(feed, http: http) }
    #expect(library.failures[feed.absoluteString] == PodcastFeedError.noEpisodeList.errorDescription)
    // Known (from search or a link): the directory's episodes.
    let fetched = try await library.refresh(feed, appleID: 1703939182, http: http)
    #expect(fetched.show.appleID == 1703939182 && fetched.episodes.count == 3)
    #expect(library.failures[feed.absoluteString] == nil)
    var changes = 0
    library.onShowsChange = { changes += 1 }
    library.subscribe(fetched.show, episodes: fetched.episodes)
    // The ID goes with the subscription to other devices, and a later refresh falls back on its own.
    #expect(library.syncValues[feed.absoluteString]?.appleID == 1703939182)
    let before = RefusingFeedProtocol.lookups
    #expect(try await library.refresh(feed, http: http).episodes.count == 3)
    #expect(RefusingFeedProtocol.lookups == before + 1 && changes == 1)
    // A device that subscribed without it learns it from iCloud.
    let other = PodcastLibrary(store: nil)
    other.subscribe(PodcastShow(feed: feed, title: "投资ABC"), episodes: [])
    other.adopt([CloudSyncItem(id: feed.absoluteString, value: library.syncValues[feed.absoluteString]!, stamp: Date())])
    #expect(other.show(feed)?.appleID == 1703939182)
}

/// 投资ABC's feed refuses some networks with a web page; its episodes come from Apple's directory and play.
/// `TVBOX_PODCAST_LIVE=1 swift test --filter liveApplePodcasts`.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_PODCAST_LIVE"] == "1"))
func liveApplePodcastsLinksAndFallback() async throws {
    let id = try #require(PodcastDirectory.appleID(in: "https://podcasts.apple.com/cn/podcast/%E5%BF%BD%E5%B7%A6%E5%BF%BD%E5%8F%B3/id1493503146"))
    #expect(try await PodcastDirectory.feed(appleID: id)?.feed.absoluteString == "https://feed.xyzfm.space/cv4bkgpuglwp")
    let dailyID = try #require(PodcastDirectory.appleID(in: "https://podcasts.apple.com/us/podcast/the-daily/id1200361736"))
    let daily = try #require(try await PodcastDirectory.feed(appleID: dailyID))
    print("[live] The Daily feed \(daily.feed)")
    let library = PodcastLibrary(store: nil)
    let dailyFetched = try await library.refresh(daily.feed, appleID: daily.id)
    print("[live] The Daily: \(dailyFetched.episodes.count) episodes")
    #expect(!dailyFetched.episodes.isEmpty)

    let abc = try #require(try await PodcastDirectory.feed(appleID: 1703939182))
    #expect(abc.feed.absoluteString == "https://feed.xyzfm.space/9bmupxfae9qd")
    let fetched = try await library.refresh(abc.feed, appleID: abc.id)
    print("[live] 投资ABC: \(fetched.episodes.count) episodes, newest \(fetched.episodes.first?.title ?? "-") \(fetched.episodes.first?.audio.absoluteString ?? "-")")
    #expect(fetched.show.title == "投资ABC" && fetched.episodes.count >= 50)
    // The newest episode's file answers with sound.
    var request = URLRequest(url: try #require(fetched.episodes.first?.audio))
    request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
    let (_, response) = try await URLSession.shared.data(for: request)
    let http = try #require(response as? HTTPURLResponse)
    print("[live] newest file: \(http.statusCode) \(http.value(forHTTPHeaderField: "Content-Type") ?? "-")")
    #expect((200..<300).contains(http.statusCode))
    #expect(http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("audio/") == true)
}

/// #8140: downloaded episodes play from their file, and go once they have been played, never while the player holds them.
@MainActor @Test func downloadedEpisodesPlayFromTheirFileAndGoOncePlayed() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "podcast-downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let episodes = (1...14).map {
        PodcastEpisode(feed: feedURL, guid: "e\($0)", title: "Episode \($0)", published: Date(timeIntervalSince1970: Double($0) * 86_400),
                       duration: 1000, audio: URL(string: "https://cdn.example.com/e\($0).mp3")!)
    }
    let saved = Date().addingTimeInterval(-60)
    let items = episodes.prefix(2).map { MusicDownload(track: $0.track(show: "Show", cover: nil), created: saved, status: .completed, media: "audio.mp3") }
    for item in items {
        let folder = root.appending(path: item.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("ID3".utf8).write(to: folder.appending(path: "audio.mp3"))
    }
    try JSONEncoder().encode(items).write(to: root.appending(path: "music-downloads.json"))
    let downloads = MusicDownloadLibrary(root: root)
    #expect(downloads.episodeFile(episodes[0].id)?.isFileURL == true && downloads.episodeFile(episodes[2].id) == nil)

    let library = PodcastLibrary(store: nil)
    var played = 0
    library.onPlayed = { played += 1 }
    library.record(episodes[0].id, position: 500, duration: 1000)
    #expect(played == 0 && library.playedDownloads(in: downloads.items, playing: nil).isEmpty)
    // Half a minute from its end it counts as played, and is still playing.
    library.record(episodes[0].id, position: 975, duration: 1000)
    #expect(played == 1 && library.playedDownloads(in: downloads.items, playing: episodes[0].id).isEmpty)
    // The player goes back to its start when it ends: still played.
    library.record(episodes[0].id, position: 0, duration: 1000)
    #expect(library.state(of: episodes[0]) == .played)
    #expect(library.playedDownloads(in: downloads.items, playing: episodes[1].id) == [items[0].id])
    // Heard again, it is in progress; saved again after it was played, it stays.
    library.record(episodes[0].id, position: 40, duration: 1000)
    #expect(library.state(of: episodes[0]) != .played)
    library.setPlayed(true, [episodes[0]])
    var again = items[0]
    again.finished = Date().addingTimeInterval(60)
    #expect(library.playedDownloads(in: [again], playing: nil).isEmpty)

    // The bulk button takes the ten newest not played.
    library.setPlayed(true, [episodes[13]])
    #expect(library.latestUnplayed(episodes).map(\.guid) == (4...13).reversed().map { "e\($0)" })
}

/// Radio stations (#9083) are made only from web stream addresses, an unnamed one takes its host,
/// adding the same stream twice keeps one, and the track carries the radio source key the player
/// resolves and records by.
@Test func radioStationMakeAddAndTrack() {
    #expect(RadioStation.make(name: "News", address: "https://radio.example.com/live.mp3")?.name == "News")
    #expect(RadioStation.make(name: "  ", address: " http://radio.example.com/live ")?.name == "radio.example.com")
    #expect(RadioStation.make(name: "News", address: "radio.example.com/live") == nil)
    #expect(RadioStation.make(name: "News", address: "ftp://radio.example.com/live") == nil)
    #expect(RadioStation.make(name: "News", address: "") == nil)
    let station = RadioStation.make(name: "News", address: "https://radio.example.com/live.mp3")!
    let once = RadioStation.adding(station, to: [])
    #expect(RadioStation.adding(station, to: once).count == 1)
    #expect(station.track.source?.isRadio == true)
    #expect(station.track.source?.address == "https://radio.example.com/live.mp3")
    #expect(station.track.title == "News" && station.track.artists == [L10n.text("Radio")])
}

@MainActor @Test func radioStationsAreKept() throws {
    let suite = "Radio-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let station = try #require(RadioStation.make(name: "News", address: "https://radio.example.com/live.mp3"))
    let file = FileManager.default.temporaryDirectory.appending(path: suite + ".json")
    let stations = RadioStations(defaults: defaults, file: file)
    stations.add(station); stations.add(station)
    #expect(RadioStations(defaults: defaults, file: file).all == [station])
    stations.remove(station)
    #expect(RadioStations(defaults: defaults, file: file).all.isEmpty)
}

/// "Play a podcast" (#8377) starts the newest episode not yet played, and nothing when caught up.
@MainActor @Test func podcastNextToPlaySkipsPlayed() async {
    let library = PodcastLibrary(store: nil)
    let episodes = [episode("b", daysAgo: 1), episode("a", daysAgo: 8)]
    library.subscribe(PodcastShow(feed: feedURL, title: "Show"), episodes: episodes)
    await library.reloadRecent()
    #expect(library.nextToPlay?.guid == "b")
    library.setPlayed(true, [episodes[0]])
    #expect(library.nextToPlay?.guid == "a")
    library.setPlayed(true, [episodes[1]])
    #expect(library.nextToPlay == nil)
}

// MARK: Radio playlists (#10356)

private let radioOrigin = URL(string: "https://lists.example/radio/zh.m3u")!
private let radioList = """
#EXTM3U
#EXTINF:-1 group-title="中国" tvg-logo="https://img.example/a.png" radio="true",中国之声
https://radio.example/a.m3u8
#EXTINF:-1 group-title="广东" radio="TRUE",广东新闻
https://radio.example/b.mp3
"""

/// Added as a subscription, only a list that marks every entry is radio: one TV channel keeps it a live playlist.
@Test func onlyAFullyMarkedListIsARadioPlaylist() throws {
    let stations = try #require(RadioStation.marked(in: Data(radioList.utf8), origin: radioOrigin))
    #expect(stations.map(\.name) == ["中国之声", "广东新闻"])
    #expect(stations.map(\.group) == ["中国", "广东"])
    #expect(stations[0].logo?.absoluteString == "https://img.example/a.png")
    let mixed = radioList + "\n#EXTINF:-1 radio=\"false\",CCTV1\nhttps://tv.example/1.m3u8"
    #expect(RadioStation.marked(in: Data(mixed.utf8), origin: radioOrigin) == nil)
    #expect(RadioStation.marked(in: Data("#EXTM3U\n#EXTINF:-1,radio=\"true\"\nhttps://tv.example/1.m3u8".utf8), origin: radioOrigin) == nil)
    // On the Radio page the marked ones are taken, and all of a list that marks none.
    #expect(RadioStation.listed(in: Data(mixed.utf8), origin: radioOrigin)?.count == 2)
    #expect(RadioStation.listed(in: Data("新闻,#genre#\n一台,https://radio.example/1.mp3\n二台,https://radio.example/2.mp3".utf8), origin: radioOrigin)?.count == 2)
    // A stream's own HLS playlist is one station.
    #expect(RadioStation.listed(in: Data("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\na.aac".utf8), origin: radioOrigin) == nil)
}

@MainActor @Test func radioPlaylistsKeepTheirPlaceAndLeaveOwnStationsAlone() throws {
    let suite = "radio." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let file = FileManager.default.temporaryDirectory.appending(path: suite + ".json")
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
    let library = RadioStations(defaults: defaults, file: file)
    let mine = try #require(RadioStation.make(name: "Mine", address: "https://radio.example/a.m3u8"))
    library.add(mine)
    let stations = try #require(RadioStation.marked(in: Data(radioList.utf8), origin: radioOrigin))
    library.keep(stations, from: radioOrigin, name: "中文")
    let other = URL(string: "https://lists.example/other.m3u")!
    library.keep([RadioStation(name: "Loose", stream: URL(string: "https://radio.example/c.mp3")!)], from: other)
    // The stream added by hand shows once, under My Stations; one in no group is under its playlist.
    #expect(library.all.map(\.name) == ["Mine", "广东新闻", "Loose"])
    #expect(library.sections().map(\.title) == [L10n.text("My Stations"), "广东", "lists.example"])
    #expect(library.sections(matching: "广东").flatMap(\.stations).map(\.name) == ["广东新闻"])
    // The name typed for a playlist stands for its one group (#10894).
    let grouped = URL(string: "https://lists.example/tw.m3u")!
    var taipei = RadioStation(name: "Taipei", stream: URL(string: "https://radio.example/t.mp3")!)
    taipei.group = "Taiwan"
    library.keep([taipei], from: grouped, name: "台湾")
    #expect(library.sections().last?.title == "台湾")
    library.remove(try #require(library.playlists.last))
    // A refresh keeps the playlist's name and place.
    library.keep([RadioStation(name: "New", stream: URL(string: "https://radio.example/d.mp3")!)], from: radioOrigin)
    #expect(library.playlists.map(\.title) == ["中文", "lists.example"])
    #expect(library.all.map(\.name) == ["Mine", "New", "Loose"])
    let again = RadioStations(defaults: defaults, file: file)
    #expect(again.all == library.all)
    again.remove(again.playlists[0])
    #expect(again.all.map(\.name) == ["Mine", "Loose"])
    #expect(again.isOwn(mine))
}


/// Favorites (#10893) lead the page in their own order (#10891), stay in their own section too, and
/// outlive the playlist they came from; playlists and own stations keep an arranged order.
@MainActor @Test func radioFavoritesAndArrangedOrderAreKept() throws {
    let suite = "radio." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let file = FileManager.default.temporaryDirectory.appending(path: suite + ".json")
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
    let library = RadioStations(defaults: defaults, file: file)
    let a = RadioStation(name: "A", stream: URL(string: "https://radio.example/a.mp3")!)
    let b = RadioStation(name: "B", stream: URL(string: "https://radio.example/b.mp3")!)
    library.add(a); library.add(b)
    let listed = RadioStation(name: "Listed", stream: URL(string: "https://radio.example/l.mp3")!)
    library.keep([listed], from: radioOrigin, name: "List")
    let other = URL(string: "https://lists.example/other.m3u")!
    library.keep([RadioStation(name: "Other", stream: URL(string: "https://radio.example/o.mp3")!)], from: other)

    library.toggleFavorite(listed)
    library.toggleFavorite(a)
    #expect(library.isFavorite(a) && library.isFavorite(listed) && !library.isFavorite(b))
    // Favorites first, in pick order; the station still shows under its own heading as well.
    #expect(library.sections().first?.title == L10n.text("Favorites"))
    #expect(library.sections().first?.stations.map(\.name) == ["Listed", "A"])
    #expect(library.sections().dropFirst().flatMap(\.stations).map(\.name).contains("Listed"))
    #expect(library.sections(matching: "listed").first?.stations.map(\.name) == ["Listed"])

    // Arranging keeps what the order forgot, at the end, and drops what it doesn't know.
    library.arrangeFavorites(as: [a.stream.absoluteString, "https://gone.example/x.mp3"])
    #expect(library.favorites.map(\.name) == ["A", "Listed"])
    library.arrangeOwn(as: [b.stream.absoluteString, a.stream.absoluteString])
    #expect(library.own.map(\.name) == ["B", "A"])
    library.arrangePlaylists(as: [other.absoluteString, radioOrigin.absoluteString])
    #expect(library.playlists.map(\.title) == ["lists.example", "List"])
    #expect(library.sections().map(\.title) == [L10n.text("Favorites"), L10n.text("My Stations"), "lists.example", "List"])

    // Letting the playlist go keeps its favorite playable; unfavoriting is what removes it.
    library.remove(try #require(library.playlists.first { $0.address == radioOrigin }))
    #expect(library.favorites.map(\.name) == ["A", "Listed"])
    let again = RadioStations(defaults: defaults, file: file)
    #expect(again.favorites == library.favorites)
    #expect(again.own.map(\.name) == ["B", "A"])
    again.toggleFavorite(a)
    #expect(again.favorites.map(\.name) == ["Listed"])
    #expect(RadioStations(defaults: defaults, file: file).favorites.map(\.name) == ["Listed"])
}

/// Stations saved before playlists still read.
@Test func radioStationsSavedBeforePlaylistsDecode() throws {
    let old = Data(#"[{"name":"News","stream":"https://radio.example/live.mp3"}]"#.utf8)
    #expect(try JSONDecoder().decode([RadioStation].self, from: old).first?.group == nil)
}

@Test func podcastEpisodesSortOldestFirst() {
    // #10296: a show could only be listed and played newest first.
    let feed = URL(string: "https://example.com/feed.xml")!
    func episode(_ guid: String, _ day: Double?) -> PodcastEpisode {
        PodcastEpisode(feed: feed, guid: guid, title: guid, published: day.map { Date(timeIntervalSince1970: $0) }, audio: URL(string: "https://example.com/\(guid).mp3")!)
    }
    let episodes = [episode("new", 300), episode("old", 100), episode("undated", nil), episode("mid", 200)]
    #expect(PodcastEpisodeOrder.newestFirst.sorted(episodes).map(\.guid) == ["new", "old", "undated", "mid"])
    #expect(PodcastEpisodeOrder.oldestFirst.sorted(episodes).map(\.guid) == ["old", "mid", "new", "undated"])
}
