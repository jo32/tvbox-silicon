import Foundation
import Testing
@testable import TVCore

private let mixedOPML = """
<?xml version="1.0" encoding="UTF-8"?>
<opml version="2.0"><head><title>Mixed</title></head><body>
 <outline text="Shows" title="Shows">
  <outline text="Talk Show" type="podcast" xmlUrl="https://shows.example.com/talk.xml"/>
  <outline text="Daily" type="rss" xmlUrl="https://feeds.example.com/daily.xml"/>
 </outline>
 <outline text="Odd" type="link" xmlUrl="https://feeds.example.com/odd.xml"/>
 <outline text="Plain" xmlUrl="https://feeds.example.com/plain.xml"/>
 <outline text="Loud" type=" PODCAST " xmlUrl="https://shows.example.com/loud.xml"/>
</body></opml>
"""

/// Only `type="podcast"` marks a podcast outline; every other type, or none, is an article
/// feed, as OPML lists have always been read. The folder path is kept either way.
@Test func opmlPodcastOutlinesAreMarked() throws {
    let outlines = try #require(OPMLParser.outlines(Data(mixedOPML.utf8)))
    #expect(outlines.map(\.kind) == [.podcast, .article, .article, .article, .podcast])
    #expect(outlines.map(\.folder) == ["Shows", "Shows", nil, nil, nil])
}

/// An OPML list's podcasts join Podcasts unfetched, under the list's name, once however often
/// the list is imported; a show already subscribed is left as it was.
@MainActor @Test func opmlPodcastsJoinPodcastsOnce() {
    let library = PodcastLibrary(store: nil)
    var changes = 0
    library.onShowsChange = { changes += 1 }
    let existing = URL(string: "https://shows.example.com/existing.xml")!
    library.subscribe(PodcastShow(feed: existing, title: "Fetched Title"), episodes: [])
    changes = 0
    let outlines = [
        FeedOutline(title: "Talk Show", address: URL(string: "https://shows.example.com/talk.xml")!, kind: .podcast),
        FeedOutline(title: " ", address: URL(string: "https://shows.example.com/blank.xml")!, kind: .podcast),
        FeedOutline(title: "From the list", address: existing, kind: .podcast),
    ]
    #expect(library.add(outlines) == 2)
    #expect(changes == 1)
    #expect(library.show(outlines[0].address)?.title == "Talk Show")
    #expect(library.show(outlines[0].address)?.fetched == nil)
    #expect(library.show(outlines[1].address)?.title == "shows.example.com")
    #expect(library.show(existing)?.title == "Fetched Title")
    // The same list again adds nothing and announces nothing.
    #expect(library.add(outlines) == 0)
    #expect(changes == 1)
    #expect(library.shows.count == 3)
}

/// A show turned off stays subscribed and keeps its switch across launches, leaves the newest
/// episodes, and is not carried to other devices; a list saved before the switch reads as on.
@MainActor @Test func podcastShowSwitchStaysOnThisDevice() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "podcasts-\(UUID().uuidString)/Podcasts.sqlite")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = try PodcastStore(url: url)
    let library = PodcastLibrary(store: store)
    let feed = URL(string: "https://shows.example.com/talk.xml")!
    let episode = PodcastEpisode(feed: feed, guid: "one", title: "One", published: Date(),
                                 audio: URL(string: "https://cdn.example.com/one.mp3")!, type: "audio/mpeg")
    library.subscribe(PodcastShow(feed: feed, title: "Talk"), episodes: [episode])
    #expect(library.recent.map(\.guid) == ["one"])

    library.setEnabled(feed, false)
    #expect(library.show(feed)?.isEnabled == false)
    #expect(library.recent.isEmpty)
    #expect(library.syncValues[feed.absoluteString]?.enabled == nil)
    store.flush()

    let reopened = PodcastLibrary(store: try PodcastStore(url: url))
    #expect(reopened.show(feed)?.isEnabled == false)
    await reopened.reloadRecent()
    #expect(reopened.recent.isEmpty)
    // iCloud bringing the show back (without a switch) leaves this device's switch alone.
    reopened.adopt([CloudSyncItem(id: feed.absoluteString, value: PodcastShow(feed: feed, title: "Talk"), stamp: Date())])
    #expect(reopened.show(feed)?.isEnabled == false)
    reopened.setEnabled(feed, true)
    await reopened.reloadRecent()
    #expect(reopened.recent.map(\.guid) == ["one"])

    let old = Data(#"{"feed":"https://shows.example.com/old.xml","title":"Old","added":0}"#.utf8)
    #expect(try JSONDecoder().decode(PodcastShow.self, from: old).isEnabled)
}

/// Podcasts an earlier import put in RSS leave it in one go; addresses RSS doesn't hold are skipped.
@Test func feedsMoveOutOfRSSTogether() {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("OPMLPodcastTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let feeds = FeedLibrary(root: root)
    let talk = URL(string: "https://shows.example.com/talk.xml")!
    let daily = URL(string: "https://feeds.example.com/daily.xml")!
    #expect(feeds.add([FeedOutline(title: "Talk", address: talk), FeedOutline(title: "Daily", address: daily)]) == 2)
    #expect(feeds.remove(Set([talk, URL(string: "https://shows.example.com/other.xml")!])) == 1)
    #expect(feeds.subscriptions.map(\.address) == [daily])
    #expect(feeds.remove(Set<URL>()) == 0)
    #expect(FeedLibrary(root: root).subscriptions.map(\.address) == [daily])
}
