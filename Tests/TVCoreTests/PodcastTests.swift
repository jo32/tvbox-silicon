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
