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

/// A subscription or starred list this build can't decode is set aside whole, so the next save
/// (adding a feed, starring an article) doesn't overwrite the only copy of it.
@Test func damagedFeedListsAreSetAsideNotOverwritten() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("FeedLibraryTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let damagedFeeds = Data("[{\"address\":".utf8), damagedStarred = Data("[{\"feed\":".utf8)
    try damagedFeeds.write(to: root.appendingPathComponent("feeds.json"))
    try damagedStarred.write(to: root.appendingPathComponent("starred.json"))

    let library = FeedLibrary(root: root)
    #expect(library.isEmpty && library.starredIDs.isEmpty)
    let kept = try FileManager.default.contentsOfDirectory(atPath: root.path)
    let feedsCopy = try #require(kept.first { $0.hasPrefix("feeds.json.corrupt-") })
    let starredCopy = try #require(kept.first { $0.hasPrefix("starred.json.corrupt-") })
    #expect(try Data(contentsOf: root.appendingPathComponent(feedsCopy)) == damagedFeeds)
    #expect(try Data(contentsOf: root.appendingPathComponent(starredCopy)) == damagedStarred)

    // Saving again writes fresh lists beside the copies, never over them.
    let address = URL(string: "https://feeds.example.com/thepaper")!
    library.add(address, document: FeedDocument(title: "Example Daily", items: [item("1", "One", day: 1)]))
    library.setStarred(true, FeedArticle(feed: address, item: item("1", "One", day: 1)))
    #expect(FeedLibrary(root: root).subscriptions.count == 1)
    #expect(try Data(contentsOf: root.appendingPathComponent(feedsCopy)) == damagedFeeds)
    #expect(try Data(contentsOf: root.appendingPathComponent(starredCopy)) == damagedStarred)
}

/// #11200: a feed moves one place among its own folder's feeds; other folders keep their places,
/// and the new order is the one saved.
@Test func feedMoveKeepsFoldersApart() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "feed-move-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = FeedLibrary(root: root)
    func outline(_ title: String, _ folder: String?) -> FeedOutline {
        FeedOutline(title: title, address: URL(string: "https://\(title.lowercased()).example.com/feed")!, folder: folder)
    }
    _ = library.add([outline("One", "News"), outline("Other", "Blog"), outline("Two", "News"), outline("Three", "News")])
    let two = URL(string: "https://two.example.com/feed")!
    #expect(library.move(two, by: -1))
    #expect(library.subscriptions.map(\.title) == ["Two", "Other", "One", "Three"])
    #expect(!library.move(two, by: -1))
    #expect(library.move(two, by: 1) && library.move(two, by: 1))
    #expect(library.subscriptions.map(\.title) == ["One", "Other", "Three", "Two"])
    #expect(!library.move(two, by: 1))
    #expect(!library.move(URL(string: "https://missing.example.com/feed")!, by: -1))
    #expect(FeedLibrary(root: root).subscriptions.map(\.title) == ["One", "Other", "Three", "Two"])
}

/// A damaged full copy (`Articles/`) doesn't take the listing copy (`Lists/`) with it: marking an
/// article read, or refreshing, writes back the articles the listing still holds, and the damaged
/// bytes are kept beside themselves instead of being overwritten.
@Test func damagedArticlesCacheDoesNotWipeTheListing() throws {
    let (library, root) = temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let address = URL(string: "https://feeds.example.com/thepaper")!
    library.add(address, document: FeedDocument(title: "Example Daily",
                                                items: [item("1", "One", day: 1), item("2", "Two", day: 2)]))
    let articlesFolder = root.appendingPathComponent("Articles", isDirectory: true)
    func damageArticles() throws -> Data {
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: articlesFolder.path)
            .first { $0.hasSuffix(".json") })
        let damaged = Data("{\"items\":".utf8)
        try damaged.write(to: articlesFolder.appendingPathComponent(name))
        return damaged
    }

    let damaged = try damageArticles()
    library.setRead(true, feed: address, item: "1")
    #expect(library.articles(in: address).map(\.item.id) == ["2", "1"])
    #expect(library.articles(in: address).map(\.read) == [false, true])
    let kept = try FileManager.default.contentsOfDirectory(atPath: articlesFolder.path)
    let copy = try #require(kept.first { $0.contains(".json.corrupt-") })
    #expect(try Data(contentsOf: articlesFolder.appendingPathComponent(copy)) == damaged)

    // A refresh merging into a damaged full copy keeps the older articles too.
    _ = try damageArticles()
    library.add(address, document: FeedDocument(title: "Example Daily", items: [item("3", "Three", day: 3)]))
    #expect(library.articles(in: address).map(\.item.id) == ["3", "2", "1"])
    #expect(FeedLibrary(root: root).articles(in: address).map(\.read) == [false, false, true])
}
