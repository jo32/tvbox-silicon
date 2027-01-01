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

// MARK: Listening places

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

// MARK: Apple Podcasts links and the directory's episodes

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

/// The feed host sends a refusal page or just the show notes. Apple's directory lists the episodes.
private final class RefusingFeedProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var lookups = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String
        if url.host() == "itunes.apple.com" {
            Self.lookups += 1; body = lookupJSON
        } else if url == feedURL {
            body = """
            <rss version="2.0"><channel><title>Show</title>
              <item><title>Notes</title></item>
              <item><title>Cover</title><enclosure url="https://cdn.example.com/art.png" type="image/png"/></item>
            </channel></rss>
            """
        } else {
            body = refusalPage
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Test func refreshWithoutPlayableFilesKeepsSavedEpisodes() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RefusingFeedProtocol.self]
    let http = HTTPClient(session: URLSession(configuration: configuration))
    let (store, url) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let library = PodcastLibrary(store: store)
    let saved = [episode("a", daysAgo: 1)]
    library.subscribe(PodcastShow(feed: feedURL, title: "Show", fetched: Date()), episodes: saved)
    await #expect(throws: PodcastFeedError.noPlayableEpisodes) { try await library.refresh(feedURL, http: http) }
    #expect(library.failures[feedURL.absoluteString] == PodcastFeedError.noPlayableEpisodes.errorDescription)
    #expect(library.episodes[feedURL.absoluteString] == saved)
    store.flush()
    #expect(try store.episodes(feed: feedURL).map(\.guid) == ["a"])
}

@Test func podcastFeedWithNoItemsIsEmpty() throws {
    let empty = "<rss version=\"2.0\"><channel><title>Show</title></channel></rss>"
    #expect(try PodcastFeed.read(Data(empty.utf8), feed: feedURL, baseURL: nil).episodes.isEmpty)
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

    // A feed with no playable files falls back before the show's page opens. Apple lists only part of the archive.
    let (store, url) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let saved = (1..<PodcastFeed.episodeLimit).map { index in
        var item = episode("old-\(index)", daysAgo: 0)
        item.published = Date(timeIntervalSince1970: Double(index))
        return item
    }
    let show = PodcastShow(feed: feedURL, title: "投资ABC", appleID: 1703939182)
    PodcastLibrary(store: store).subscribe(show, episodes: [episode("guid-68", daysAgo: 1)] + saved)
    store.flush()
    let reopened = PodcastLibrary(store: store)
    let refreshed = try await reopened.refresh(feedURL, http: http, retainEpisodes: false)
    let expected = ["guid-69", "guid-68"] + saved.dropFirst().reversed().map(\.guid)
    #expect(refreshed.episodes.map(\.guid) == expected)
    #expect(refreshed.episodes.first { $0.guid == "guid-68" }?.title == "E68 older")
    store.flush()
    #expect(try store.episodes(feed: feedURL).map(\.guid) == expected)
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

/// A saved show this build can't decode is left out of the list, but saving that list
/// (subscribing or unsubscribing another show) doesn't delete its row; subscribing the
/// same feed again replaces it.
@Test func unreadableShowRowSurvivesSavingTheList() throws {
    let (store, url) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let damagedFeed = "https://damaged.example.com/feed"
    let damaged = Data("{\"feed\":".utf8)
    try store.database.write { db in
        try db.execute("INSERT INTO shows(feed, ord, show) VALUES (?, ?, ?)", [.text(damagedFeed), .init(0), .init(damaged)])
    }
    #expect(try store.loadShows().isEmpty)

    store.save(shows: [PodcastShow(feed: feedURL, title: "Show")])
    store.flush()
    let reopened = try PodcastStore(url: url)
    #expect(try reopened.loadShows().map(\.title) == ["Show"])
    let feeds = try reopened.database.read { db in
        try db.query("SELECT feed, show FROM shows ORDER BY ord") { row in (row.string(0) ?? "", row.data(1)) }
    }
    #expect(feeds.map(\.0) == [feedURL.absoluteString, damagedFeed])
    #expect(feeds.last?.1 == damaged)

    reopened.save(shows: [PodcastShow(feed: URL(string: damagedFeed)!, title: "Back")])
    reopened.flush()
    #expect(try reopened.loadShows().map(\.title) == ["Back"])
}
