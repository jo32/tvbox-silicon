import Foundation
import Testing
@testable import TVCore

/// An RSSHub-style feed as a feed directory serves it (plink.anyfeeder.com): no file extension on
/// the address, `atom:link` self, iTunes fields, HTML in the description. Content invented here.
private let rssHubFeed = """
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
 <channel>
  <title>Example Daily</title>
  <link>https://daily.example.com/</link>
  <atom:link href="https://feeds.example.com/thepaper" rel="self" type="application/rss+xml"/>
  <description>Example Daily - headlines</description>
  <language>zh-cn</language>
  <itunes:author>Example Daily</itunes:author>
  <image><url>https://daily.example.com/logo.png</url><title>Example Daily</title><link>https://daily.example.com/</link></image>
  <item>
   <title>Morning briefing</title>
   <link>https://daily.example.com/news/1</link>
   <guid isPermaLink="false">https://daily.example.com/news/1</guid>
   <pubDate>Sat, 12 Dec 2026 08:00:00 GMT</pubDate>
   <author>Desk</author>
   <description>&lt;p&gt;First paragraph, with a comma and https://daily.example.com/news/1 inside.&lt;/p&gt;&lt;p&gt;Second.&lt;/p&gt;</description>
  </item>
  <item>
   <title>Evening briefing</title>
   <link>https://daily.example.com/news/2</link>
   <guid isPermaLink="false">https://daily.example.com/news/2</guid>
   <pubDate>Sat, 12 Dec 2026 20:00:00 GMT</pubDate>
   <description>&lt;p&gt;Later news.&lt;/p&gt;</description>
  </item>
 </channel>
</rss>
"""

private let opmlList = """
<?xml version="1.0" encoding="UTF-8"?>
<opml version="2.0">
 <head><title>Example feeds</title></head>
 <body>
  <outline text="News" title="News">
   <outline text="Example Daily" title="Example Daily" type="rss" xmlUrl="https://feeds.example.com/thepaper" htmlUrl="https://daily.example.com/"/>
   <outline title="Weekly Notes" type="rss" xmlURL="https://notes.example.com/feed.xml"/>
  </outline>
  <outline text="Example Daily again" type="rss" xmlUrl="https://feeds.example.com/thepaper"/>
  <outline text="Not a feed address" type="rss" xmlUrl="ftp://example.com/feed"/>
  <outline text="Blog" type="rss" xmlUrl="https://blog.example.com/atom.xml"/>
 </body>
</opml>
"""

/// Add Subscription recognises a feed by its content, extensionless address and all, and an OPML
/// list by its outlines; other XML and other kinds are not feeds.
@Test func feedImportRecognisesFeedsAndOPMLByContent() throws {
    let address = URL(string: "https://feeds.example.com/thepaper")!
    guard case .feed(let origin, let document) = HTTPClient.feedImport(Data(rssHubFeed.utf8), origin: address) else {
        Issue.record("not a feed"); return
    }
    #expect(origin == address)
    #expect(document.title == "Example Daily")
    #expect(document.items.count == 2)
    #expect(document.items[0].summary?.contains("Second.") == true)

    let atom = """
    <?xml version="1.0" encoding="utf-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom"><title>Atom Example</title>
    <entry><title>One</title><id>urn:example:1</id></entry></feed>
    """
    guard case .feed = HTTPClient.feedImport(Data(atom.utf8), origin: URL(string: "https://example.com/atom")!) else {
        Issue.record("not an Atom feed"); return
    }

    guard case .feedList(let outlines) = HTTPClient.feedImport(Data(opmlList.utf8),
                                                               origin: URL(string: "https://feeds.example.com/feeds-zh.opml")!) else {
        Issue.record("not an OPML list"); return
    }
    // Nested outlines count, a feed listed twice is kept once, non-http addresses are skipped.
    #expect(outlines.map(\.title) == ["Example Daily", "Weekly Notes", "Blog"])
    #expect(outlines.map(\.address.absoluteString) == ["https://feeds.example.com/thepaper",
                                                       "https://notes.example.com/feed.xml",
                                                       "https://blog.example.com/atom.xml"])
    // The folder outline categorises the feeds under it; a top-level feed has none.
    #expect(outlines.map(\.folder) == ["News", "News", nil])

    // Other XML, a web page, a TVBox configuration and a playlist are none of them feeds.
    let others = [
        #"<?xml version="1.0"?><tv><channel id="1"><display-name>One</display-name></channel></tv>"#,
        "<!doctype html><html><head><title>Daily</title></head><body>News, https://example.com/</body></html>",
        #"{"sites":[{"key":"a","type":4,"api":"https://example.com/api"}]}"#,
        "#EXTM3U\n#EXTINF:-1,Channel\nhttps://example.com/live.m3u8\n",
        #"<?xml version="1.0"?><opml version="2.0"><body><outline text="Folder"/></body></opml>"#,
        #"<?xml version="1.0"?><!DOCTYPE rss [<!ENTITY x "y">]><rss version="2.0"><channel><title>&x;</title></channel></rss>"#,
    ]
    for other in others {
        #expect(HTTPClient.feedImport(Data(other.utf8), origin: address) == nil, "\(other.prefix(40))")
    }
    #expect(OPMLParser.outlines(Data(rssHubFeed.utf8)) == nil)
}

/// The whole Add Subscription path: an extensionless feed address and an OPML address are
/// recognised, and a TVBox configuration still reads as a subscription, not a feed.
@Test func subscriptionImportDetectsFeeds() async throws {
    guard case .feed(let address, let document) =
            try await feedClient().subscriptionImport(URL(string: "https://feeds.example.com/thepaper")!) else {
        Issue.record("not a feed"); return
    }
    #expect(address.absoluteString == "https://feeds.example.com/thepaper")
    #expect(document.title == "Example Daily")

    guard case .feedList(let outlines) =
            try await feedClient().subscriptionImport(URL(string: "https://feeds.example.com/feeds-zh.opml")!) else {
        Issue.record("not an OPML list"); return
    }
    #expect(outlines.count == 3)

    guard case .subscription(let config) =
            try await feedClient().subscriptionImport(URL(string: "https://feeds.example.com/config.json")!) else {
        Issue.record("not a subscription"); return
    }
    #expect(config.sites.count == 1)
}

private final class FeedMockProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body: String
        switch request.url!.path {
        case "/thepaper": body = rssHubFeed
        case "/feeds-zh.opml": body = opmlList
        default: body = #"{"sites":[{"key":"a","type":4,"api":"https://example.com/api"}]}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/xml"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func feedClient() -> HTTPClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FeedMockProtocol.self]
    return HTTPClient(session: URLSession(configuration: config))
}

private func temporaryLibrary() -> (FeedLibrary, URL) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("FeedLibraryTests-\(UUID().uuidString)", isDirectory: true)
    return (FeedLibrary(root: root), root)
}

private func item(_ id: String, _ title: String, day: Int) -> FeedDocument.Item {
    FeedDocument.Item(id: id, title: title, link: URL(string: "https://daily.example.com/\(id)"),
                      published: Date(timeIntervalSince1970: TimeInterval(day) * 86_400))
}

/// Adding a feed caches its articles newest first; fetching again merges by item key — a corrected
/// story updates in place, a new one joins, a dropped one stays — and read state survives.
@Test func feedLibraryMergesAndKeepsReadState() throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let address = URL(string: "https://feeds.example.com/thepaper")!
    let first = FeedDocument(title: "Example Daily", link: URL(string: "https://daily.example.com/"),
                             items: [item("1", "One", day: 1), item("2", "Two", day: 2)])
    let added = library.add(address, document: first)
    #expect(added.title == "Example Daily")
    #expect(library.articles(in: address).map(\.item.id) == ["2", "1"])
    #expect(library.unreadCount(in: address) == 2)

    library.setRead(true, feed: address, item: "2")
    let second = FeedDocument(title: "Example Daily", items: [item("2", "Two, corrected", day: 2),
                                                              item("3", "Three", day: 3)])
    library.add(address, document: second)
    let articles = library.articles(in: address)
    #expect(articles.map(\.item.id) == ["3", "2", "1"])
    #expect(articles.map(\.item.title) == ["Three", "Two, corrected", "One"])
    #expect(articles.map(\.read) == [false, true, false])
    #expect(library.subscriptions.count == 1)
    #expect(library.unreadCount == 2)

    // Everything is still there, read state included, when the library is opened again.
    let reopened = FeedLibrary(root: root)
    #expect(reopened.subscriptions.map(\.title) == ["Example Daily"])
    #expect(reopened.articles(in: address).map(\.read) == [false, true, false])
    #expect(reopened.allArticles.map(\.item.id) == ["3", "2", "1"])

    reopened.markAllRead(in: address)
    #expect(reopened.unreadCount(in: address) == 0)
    reopened.setRead(false, feed: address, item: "1")
    #expect(reopened.unreadCount(in: address) == 1)
}

/// The cache keeps the newest `maxArticlesPerFeed` articles, and removing a feed removes its
/// articles and read state with it.
@Test func feedLibraryCapsCacheAndRemovesFeeds() {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let address = URL(string: "https://feeds.example.com/thepaper")!
    let many = (0..<(FeedLibrary.maxArticlesPerFeed + 5)).map { item("\($0)", "Story \($0)", day: $0) }
    library.add(address, document: FeedDocument(title: "Example Daily", items: many))
    let articles = library.articles(in: address)
    #expect(articles.count == FeedLibrary.maxArticlesPerFeed)
    #expect(articles.first?.item.id == "\(FeedLibrary.maxArticlesPerFeed + 4)")
    #expect(articles.last?.item.id == "5")

    library.remove(address)
    #expect(library.isEmpty)
    #expect(library.articles(in: address).isEmpty)
    #expect(FeedLibrary(root: root).isEmpty)
}

/// An OPML import adds each feed once under the list's name, with no articles until first fetched;
/// importing the same list again adds nothing.
@Test func feedLibraryAddsOPMLFeedsOnce() throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let outlines = try #require(OPMLParser.outlines(Data(opmlList.utf8)))
    var added = 0
    for outline in outlines where library.add(outline.address, title: outline.title) { added += 1 }
    #expect(added == 3)
    #expect(library.subscriptions.map(\.title) == ["Example Daily", "Weekly Notes", "Blog"])
    #expect(library.subscriptions.allSatisfy { $0.updated == nil })
    #expect(library.allArticles.isEmpty)

    for outline in outlines { #expect(!library.add(outline.address, title: outline.title)) }
    #expect(library.subscriptions.count == 3)

    // The first fetch fills in the channel's own names and articles, keeping the place in the list.
    let address = outlines[0].address
    library.add(address, document: try FeedParser.parse(Data(rssHubFeed.utf8), baseURL: address))
    #expect(library.subscriptions.map(\.title) == ["Example Daily", "Weekly Notes", "Blog"])
    #expect(library.articles(in: address).count == 2)
    #expect(library.subscription(address)?.updated != nil)
}

/// Refreshing fetches the feed and merges it into the cache, subscribing it if it wasn't.
@Test func feedLibraryRefreshFetchesAndMerges() async throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let address = URL(string: "https://feeds.example.com/thepaper")!
    let feed = try await library.refresh(address, http: feedClient())
    #expect(feed.title == "Example Daily")
    #expect(library.articles(in: address).map(\.item.title) == ["Evening briefing", "Morning briefing"])
    library.setRead(true, feed: address, item: "https://daily.example.com/news/2")
    _ = try await library.refresh(address, http: feedClient())
    #expect(library.articles(in: address).map(\.read) == [true, false])
    #expect(library.subscriptions.count == 1)
}

/// Lists hold no full text: a feed's articles come back as listing copies with a short summary, the reader
/// reads one article in full from disk, and the unread counts live with the feed list, so a library opened
/// again counts without reading any article.
@Test func feedLibraryListsLightCopiesAndKeepsCounts() throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let address = URL(string: "https://feeds.example.com/long")!
    let body = String(repeating: "<p>A long paragraph of the article.</p>", count: 200)
    let items = (0..<3).map { index in
        FeedDocument.Item(id: "\(index)", title: "Story \(index)", published: Date(timeIntervalSince1970: TimeInterval(index) * 86_400),
                          summary: String(repeating: "s", count: 1_000), content: body)
    }
    library.add(address, document: FeedDocument(title: "Long Reads", items: items))
    let listed = library.articles(in: address)
    #expect(listed.count == 3)
    #expect(listed.allSatisfy { $0.item.content == nil && ($0.item.summary?.count ?? 0) <= 280 })
    #expect(library.item("1", in: address)?.content == body)
    #expect(library.item("1", in: address)?.paragraphs.count == 200)
    #expect(library.newestArticles(limit: 2).map(\.item.id) == ["2", "1"])

    library.setRead(true, feed: address, item: "2")
    #expect(library.unreadCount == 2)
    let reopened = FeedLibrary(root: root)
    #expect(reopened.subscription(address)?.unread == 2)
    #expect(reopened.articles(in: address).map(\.read) == [true, false, false])
    #expect(reopened.item("2", in: address)?.content == body)
}

/// An OPML list's feeds are added in one go, each once, with nothing unread until fetched.
@Test func feedLibraryAddsAnOPMLListAtOnce() {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let outlines = (0..<250).map { FeedOutline(title: "Feed \($0)", address: URL(string: "https://feeds.example.com/\($0 % 200)")!) }
    #expect(library.add(outlines) == 200)
    #expect(library.add(outlines) == 0)
    #expect(library.subscriptions.count == 200)
    #expect(library.unreadCount == 0)
    #expect(library.newestArticles(limit: 300).isEmpty)
    #expect(FeedLibrary(root: root).subscriptions.count == 200)
}

/// A feed turned off is not refreshable but keeps its articles; a failed refresh is recorded on
/// the feed until a success clears it; a list saved before these fields decodes as on and unfailed.
@Test func feedLibraryTurnOffAndFailureState() throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let address = URL(string: "https://feeds.example.com/thepaper")!
    library.add(address, document: FeedDocument(title: "Example Daily", items: [item("1", "One", day: 1)]))
    #expect(library.subscription(address)?.isEnabled == true)
    #expect(library.refreshable.count == 1)

    library.setEnabled(address, false)
    #expect(library.subscription(address)?.isEnabled == false)
    #expect(library.refreshable.isEmpty)
    #expect(library.allArticles.map(\.item.id) == ["1"])
    #expect(FeedLibrary(root: root).subscription(address)?.enabled == false)

    library.recordFailure(address, message: "boom")
    let failed = try #require(library.subscription(address))
    #expect(failed.isFailed)
    #expect(failed.lastError == "boom")
    #expect(failed.lastFailedAt != nil)
    #expect(FeedLibrary(root: root).subscription(address)?.lastError == "boom")

    library.add(address, document: FeedDocument(title: "Example Daily", items: [item("2", "Two", day: 2)]))
    let recovered = try #require(library.subscription(address))
    #expect(!recovered.isFailed)
    #expect(recovered.lastError == nil)
    #expect(recovered.enabled == false)

    // A feeds.json saved before enabled/lastError existed.
    let legacy = #"[{"address":"https://feeds.example.com/old","title":"Old","added":0,"unread":0}]"#
    let decoded = try JSONDecoder().decode([FeedSubscription].self, from: Data(legacy.utf8))
    #expect(decoded.first?.isEnabled == true)
    #expect(decoded.first?.isFailed == false)
}


/// OPML folders are kept with each feed, nested folders as a path; re-importing a list fills in
/// the folder of a feed imported before folders were kept, without adding it again or losing
/// its articles; a list saved before folders decodes ungrouped.
@Test func feedLibraryKeepsOPMLFolders() throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let nested = """
    <?xml version="1.0"?><opml version="2.0"><body>
     <outline text="News"><outline text="Tech">
      <outline text="Daily" type="rss" xmlUrl="https://feeds.example.com/thepaper"/>
     </outline></outline>
     <outline text="Blog" type="rss" xmlUrl="https://blog.example.com/atom.xml"/>
    </body></opml>
    """
    let outlines = try #require(OPMLParser.outlines(Data(nested.utf8)))
    #expect(outlines.map(\.folder) == ["News / Tech", nil])

    // Imported the old way first: no folder. Re-importing the list categorises it in place.
    #expect(library.add(outlines[0].address, title: outlines[0].title))
    library.add(outlines[0].address,
                document: FeedDocument(title: "Example Daily", items: [item("1", "One", day: 1)]))
    #expect(library.subscription(outlines[0].address)?.folder == nil)
    #expect(library.add(outlines) == 1)
    #expect(library.subscriptions.map(\.folder) == ["News / Tech", nil])
    #expect(library.articles(in: outlines[0].address).count == 1)
    #expect(FeedLibrary(root: root).subscriptions.map(\.folder) == ["News / Tech", nil])

    // A feeds.json saved before folder existed.
    let legacy = #"[{"address":"https://feeds.example.com/old","title":"Old","added":0,"unread":0}]"#
    let decoded = try JSONDecoder().decode([FeedSubscription].self, from: Data(legacy.utf8))
    #expect(decoded.first?.folder == nil)
}

/// A feed never fetched (an OPML import past the refresh limits) needs attention like a failed one,
/// so the Couldn't refresh filter can find it; and the article list can be narrowed to named feeds,
/// as the filter and the off state require.
@Test func feedLibraryAttentionAndScopedArticles() throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let on = URL(string: "https://feeds.example.com/on")!
    let off = URL(string: "https://feeds.example.com/off")!
    let waiting = URL(string: "https://feeds.example.com/waiting")!
    library.add(on, document: FeedDocument(title: "On", items: [item("1", "One", day: 1)]))
    library.add(off, document: FeedDocument(title: "Off", items: [item("2", "Two", day: 2)]))
    library.setEnabled(off, false)
    #expect(library.add(waiting, title: "Waiting"))

    let feeds = Dictionary(uniqueKeysWithValues: library.subscriptions.map { ($0.address, $0) })
    #expect(feeds[on]?.needsAttention == false)
    #expect(feeds[waiting]?.isUnfetched == true)
    #expect(feeds[waiting]?.isFailed == false)
    #expect(feeds[waiting]?.needsAttention == true)

    // All Feeds as the page scopes it (the feeds that are on) leaves the off feed's articles out;
    // naming the off feed brings them back, as the Off filter does.
    #expect(library.newestArticles(limit: 300, among: [on]).map(\.item.id) == ["1"])
    #expect(library.newestArticles(limit: 300, among: [off]).map(\.item.id) == ["2"])
    #expect(library.newestArticles(limit: 300, among: []).isEmpty)

    library.add(waiting, document: FeedDocument(title: "Waiting", items: [item("3", "Three", day: 3)]))
    #expect(library.subscription(waiting)?.needsAttention == false)
}

/// Unread Only (#6881) keeps the unread articles in order, asking read state per article so a
/// change since the list was read counts; off, the list is untouched.
@Test func feedUnreadOnlyKeepsUnreadInOrder() {
    let feed = URL(string: "https://feeds.example.com/thepaper")!
    let articles = [FeedArticle(feed: feed, item: item("1", "One", day: 1), read: true),
                    FeedArticle(feed: feed, item: item("2", "Two", day: 2)),
                    FeedArticle(feed: feed, item: item("3", "Three", day: 3), read: true),
                    FeedArticle(feed: feed, item: item("4", "Four", day: 4))]
    #expect(FeedArticleFilter.shown(articles, unreadOnly: false, isRead: \.read).map(\.item.id) == ["1", "2", "3", "4"])
    #expect(FeedArticleFilter.shown(articles, unreadOnly: true, isRead: \.read).map(\.item.id) == ["2", "4"])
    // Marked read since the list was read: the page's own state wins over the article's.
    #expect(FeedArticleFilter.shown(articles, unreadOnly: true) { $0.read || $0.item.id == "2" }.map(\.item.id) == ["4"])
    #expect(FeedArticleFilter.shown([], unreadOnly: true, isRead: \.read).isEmpty)
}

/// A starred article (#6881) outlives its feed's window, in full, and goes with its feed. Unread Only finds older unread
/// articles past the read ones.
@Test func feedStarsKeepTheArticle() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let feed = URL(string: "https://feeds.example.com/stars")!
    let library = FeedLibrary(root: root)
    var kept = item("0", "Kept", day: 1); kept.content = "<p>All of it</p>"
    library.add(feed, document: FeedDocument(title: "Stars", items: [kept]))
    library.setStarred(true, try #require(library.articles(in: feed).first))
    library.setRead(true, feed: feed, item: "0")
    // As many newer ones as a feed keeps push it out.
    library.add(feed, document: FeedDocument(title: "Stars", items: (1...FeedLibrary.maxArticlesPerFeed).map { item("n\($0)", "New \($0)", day: 2) }))
    #expect(!library.articles(in: feed).contains { $0.item.id == "0" })
    let again = FeedLibrary(root: root)
    #expect(again.starredArticles().map(\.item.title) == ["Kept"] && again.starredArticles().first?.read == true)
    #expect(again.item("0", in: feed)?.content == "<p>All of it</p>")
    again.setRead(true, feed: feed, items: (1..<FeedLibrary.maxArticlesPerFeed).map { "n\($0)" })
    #expect(again.newestArticles(limit: 5, unreadOnly: true).map(\.item.id) == ["n\(FeedLibrary.maxArticlesPerFeed)"])
    again.remove(feed)
    #expect(again.starredArticles().isEmpty && FeedLibrary(root: root).starredIDs.isEmpty)
}
