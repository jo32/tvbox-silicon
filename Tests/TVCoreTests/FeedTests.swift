import Foundation
import Testing
@testable import TVCore

private let rss = """
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"
     xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:media="http://search.yahoo.com/mrss/"
     xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
 <channel>
  <title>Example &amp; Friends</title>
  <link>https://example.com/</link>
  <description>Notes &lt;b&gt;weekly&lt;/b&gt;</description>
  <lastBuildDate>Sat, 12 Dec 2026 10:00:00 +0800</lastBuildDate>
  <image><url>/logo.png</url><title>Example</title></image>
  <item>
   <title>First &amp; foremost</title>
   <link>/posts/first</link>
   <guid isPermaLink="false">post-1</guid>
   <dc:creator>Ada</dc:creator>
   <pubDate>Fri, 11 Dec 2026 09:30:00 GMT</pubDate>
   <description>&lt;p&gt;Short &amp;amp; sweet.&lt;/p&gt;</description>
   <content:encoded><![CDATA[<p>One.</p><p>Two <b>bold</b> &amp; brave.</p><ul><li>Alpha</li><li>Beta</li></ul>]]></content:encoded>
   <media:thumbnail url="https://example.com/first.jpg"/>
   <enclosure url="https://example.com/first.mp3" type="audio/mpeg" length="12345"/>
  </item>
  <item>
   <title>Second</title>
   <link>https://example.com/posts/second</link>
   <dc:date>2026-12-10T08:00:00+08:00</dc:date>
   <description>Plain summary</description>
   <itunes:image href="https://example.com/second.jpg"/>
  </item>
 </channel>
</rss>
"""

private let atom = """
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
 <title>Atom Example</title>
 <subtitle>All the entries</subtitle>
 <link rel="self" href="https://example.com/feed.atom"/>
 <link rel="alternate" href="https://example.com/"/>
 <updated>2026-12-12T02:00:00Z</updated>
 <icon>/favicon.ico</icon>
 <entry>
  <title>Entry one</title>
  <id>urn:example:1</id>
  <link rel="alternate" href="entries/one"/>
  <link rel="enclosure" href="https://example.com/one.mp3" type="audio/mpeg" length="999"/>
  <author><name>Grace</name></author>
  <published>2026-12-11T01:02:03.5Z</published>
  <updated>2026-12-11T04:05:06Z</updated>
  <summary>Entry summary</summary>
  <content type="html">&lt;p&gt;Body &amp;amp; soul.&lt;/p&gt;&lt;p&gt;More.&lt;/p&gt;</content>
 </entry>
</feed>
"""

@Test func feedParserReadsRSS() throws {
    let feed = try FeedParser.parse(Data(rss.utf8), baseURL: URL(string: "https://example.com/feed.xml"))
    #expect(feed.title == "Example & Friends")
    #expect(feed.link == URL(string: "https://example.com/"))
    #expect(feed.summary == "Notes weekly")
    #expect(feed.image == URL(string: "https://example.com/logo.png"))
    #expect(feed.updated == FeedParser.date("2026-12-12T02:00:00Z"))
    #expect(feed.items.count == 2)

    let first = feed.items[0]
    #expect(first.id == "post-1")
    #expect(first.title == "First & foremost")
    #expect(first.link == URL(string: "https://example.com/posts/first"))
    #expect(first.author == "Ada")
    #expect(first.published == FeedParser.date("2026-12-11T09:30:00Z"))
    #expect(first.summary == "Short & sweet.")
    #expect(first.paragraphs == ["One.", "Two bold & brave.", "• Alpha", "• Beta"])
    #expect(first.image == URL(string: "https://example.com/first.jpg"))
    #expect(first.enclosure?.url == URL(string: "https://example.com/first.mp3"))
    #expect(first.enclosure?.type == "audio/mpeg")
    #expect(first.enclosure?.length == 12345)

    let second = feed.items[1]
    #expect(second.id == "https://example.com/posts/second")
    #expect(second.published == FeedParser.date("2026-12-10T00:00:00Z"))
    #expect(second.paragraphs == ["Plain summary"])
    #expect(second.image == URL(string: "https://example.com/second.jpg"))
}

@Test func feedParserReadsAtom() throws {
    let feed = try FeedParser.parse(Data(atom.utf8), baseURL: URL(string: "https://example.com/feed.atom"))
    #expect(feed.title == "Atom Example")
    #expect(feed.link == URL(string: "https://example.com/"))
    #expect(feed.summary == "All the entries")
    #expect(feed.image == URL(string: "https://example.com/favicon.ico"))
    #expect(feed.items.count == 1)

    let entry = feed.items[0]
    #expect(entry.id == "urn:example:1")
    #expect(entry.link == URL(string: "https://example.com/entries/one"))
    #expect(entry.author == "Grace")
    #expect(entry.published == FeedParser.date("2026-12-11T01:02:03.5Z"))
    #expect(entry.updated == FeedParser.date("2026-12-11T04:05:06Z"))
    #expect(entry.summary == "Entry summary")
    #expect(entry.paragraphs == ["Body & soul.", "More."])
    #expect(entry.enclosure?.length == 999)
}

@Test func feedParserDates() {
    #expect(FeedParser.date("Fri, 11 Dec 2026 09:30:00 +0800") == FeedParser.date("2026-12-11T01:30:00Z"))
    #expect(FeedParser.date("11 Dec 2026 09:30:00 PST") == FeedParser.date("2026-12-11T17:30:00Z"))
    #expect(FeedParser.date("Fri, 11 Dec 26 09:30:00 GMT") == FeedParser.date("2026-12-11T09:30:00Z"))
    #expect(FeedParser.date("not a date") == nil)
    #expect(FeedParser.date("") == nil)
}

@Test func feedHTMLParagraphs() {
    #expect(HTMLText.paragraphs("<p>One</p><script>var x = 1;</script><p>Two<br>lines</p>")
            == ["One", "Two\nlines"])
    #expect(HTMLText.paragraphs("Use &lt;div&gt; &amp; &quot;quotes&quot;") == ["Use <div> & \"quotes\""])
    #expect(HTMLText.paragraphs("&lt;p&gt;Escaped whole&lt;/p&gt;&lt;p&gt;Still splits&lt;/p&gt;")
            == ["Escaped whole", "Still splits"])
    #expect(HTMLText.paragraphs("<style>p { color: red; }</style><h2>Head</h2><blockquote>Quote</blockquote>")
            == ["Head", "Quote"])
    #expect(HTMLText.paragraphs("<SCRIPT type='text/javascript'>\nlet a = 1;\nlet b = 2;\n</script><DIV class='b'>One\u{00A0}\u{3000}two<BR />three</DIV><UL><LI>Item\t1</LI><LI>Item 2</LI></UL>")
            == ["One two\nthree", "• Item 1", "• Item 2"])
    #expect(HTMLText.paragraphs("") == [])
    #expect(HTMLText.paragraphs("<p>  </p>") == [])
    #expect(HTMLText.paragraphs(" \t\u{00A0}\u{3000}\n ") == [])
}

@Test func feedParserRejectsNonFeedsAndKeepsCutShortItems() throws {
    #expect(throws: (any Error).self) { try FeedParser.parse(Data("<html><body>hi</body></html>".utf8)) }
    #expect(throws: (any Error).self) { try FeedParser.parse(Data("not xml at all".utf8)) }
    #expect(throws: (any Error).self) {
        try FeedParser.parse(Data("<!DOCTYPE rss [<!ENTITY x \"y\">]><rss><channel></channel></rss>".utf8))
    }
    // A feed cut short after a whole item keeps that item.
    let cut = """
    <rss version="2.0"><channel><title>Cut</title>
    <item><title>Kept</title><link>https://example.com/kept</link></item>
    <item><title>Lost
    """
    let feed = try FeedParser.parse(Data(cut.utf8))
    #expect(feed.title == "Cut")
    #expect(feed.items.map(\.title) == ["Kept"])
}
