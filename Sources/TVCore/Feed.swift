import Foundation

/// One RSS 2.0 or Atom feed as read (#6035): the channel's own names and its items, in the feed's order.
/// The first step of RSS reading — parsing only; subscribing, storing and showing feeds come later.
public struct FeedDocument: Codable, Hashable, Sendable {
    /// An item's attached file (`<enclosure>`, Atom `rel="enclosure"`): a podcast episode, a picture.
    public struct Enclosure: Codable, Hashable, Sendable {
        public var url: URL
        /// The MIME type the feed claims (`audio/mpeg`), empty when it claims none.
        public var type: String
        /// The byte count the feed claims, when it claims one.
        public var length: Int?

        public init(url: URL, type: String = "", length: Int? = nil) {
            self.url = url; self.type = type; self.length = length
        }
    }

    public struct Item: Codable, Hashable, Sendable, Identifiable {
        /// The feed's own key for the item (`<guid>`, Atom `<id>`), or its link, or its title.
        public var id: String
        public var title: String
        public var link: URL?
        public var author: String?
        public var published: Date?
        public var updated: Date?
        /// The short text (`<description>`, Atom `<summary>`), as plain text.
        public var summary: String?
        /// The full text as the feed carries it (`<content:encoded>`, Atom `<content>`): HTML, usually.
        public var content: String?
        /// A picture for the item (`<media:thumbnail>`, `<itunes:image>`, an image enclosure).
        public var image: URL?
        public var enclosure: Enclosure?
        /// How long the attached episode plays, in seconds (`<itunes:duration>`, #7406), when the feed says.
        public var duration: Double?

        public init(id: String, title: String, link: URL? = nil, author: String? = nil,
                    published: Date? = nil, updated: Date? = nil, summary: String? = nil,
                    content: String? = nil, image: URL? = nil, enclosure: Enclosure? = nil, duration: Double? = nil) {
            self.id = id; self.title = title; self.link = link; self.author = author
            self.published = published; self.updated = updated; self.summary = summary
            self.content = content; self.image = image; self.enclosure = enclosure; self.duration = duration
        }

        /// The body as paragraphs of plain text, for reading without a web view (tvOS has none):
        /// the full content when the feed carries it, else the summary.
        public var paragraphs: [String] {
            if let content { return HTMLText.paragraphs(content) }
            return summary.map { [$0] } ?? []
        }
    }

    public var title: String
    /// The site the feed belongs to (the channel `<link>`, Atom's alternate link).
    public var link: URL?
    /// The channel's own description (`<description>`, Atom `<subtitle>`), as plain text.
    public var summary: String?
    public var image: URL?
    public var updated: Date?
    public var items: [Item]
    /// Who makes it (`<itunes:author>`, Atom's `<author><name>`): a podcast's host or network (#7406).
    public var author: String?
    /// Whether a script made it (`FeedScript`), which can give an article's text later; nil for a feed read as XML.
    public var isScript: Bool?
    /// A script's categories and their filters (TVBox `class` and `filters`), as JSON text (`FeedScript.menu`).
    public var menu: String?
    /// How many pages a script's own list has (TVBox `pagecount`); its items here are the first.
    public var pages: Int?

    public init(title: String, link: URL? = nil, summary: String? = nil, image: URL? = nil,
                updated: Date? = nil, items: [Item] = [], author: String? = nil, isScript: Bool? = nil,
                menu: String? = nil, pages: Int? = nil) {
        self.title = title; self.link = link; self.summary = summary
        self.image = image; self.updated = updated; self.items = items; self.author = author
        self.isScript = isScript; self.menu = menu; self.pages = pages
    }
}

/// Reads RSS 2.0 and Atom documents. Namespaces are left unprocessed, so the fields feeds actually use
/// keep their written names (`content:encoded`, `dc:date`, `media:thumbnail`, `itunes:image`).
public enum FeedParser {
    /// The feed in `data`. Relative links resolve against `baseURL` (the address the feed was fetched
    /// from), or against the channel link when no base is given. A document cut short keeps the items
    /// already read; anything that is not a feed at all throws.
    public static func parse(_ data: Data, baseURL: URL? = nil) throws -> FeedDocument {
        // No entity expansion: a feed is untrusted input, and external entities are never resolved.
        guard !String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("<!ENTITY") else {
            throw TVError.invalidConfiguration
        }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        let whole = parser.parse()
        guard reader.isFeed else { throw parser.parserError ?? TVError.invalidConfiguration }
        if !whole, reader.items.isEmpty { throw parser.parserError ?? TVError.invalidConfiguration }
        return reader.document(baseURL: baseURL)
    }

    /// A feed date: Atom's ISO 8601, or RSS's RFC 822 in the shapes feeds write it, named zones included.
    static func date(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        var rfc = text
        for (name, offset) in [("GMT", "+0000"), ("UT", "+0000"), ("UTC", "+0000"), ("Z", "+0000"),
                               ("EST", "-0500"), ("EDT", "-0400"), ("CST", "-0600"), ("CDT", "-0500"),
                               ("MST", "-0700"), ("MDT", "-0600"), ("PST", "-0800"), ("PDT", "-0700")]
        where rfc.hasSuffix(" " + name) {
            rfc = String(rfc.dropLast(name.count)) + offset
            break
        }
        // RFC 822's obsolete two-digit year ("11 Dec 26"): expand it before
        // formatting, or the yyyy formats below read it as the year 26.
        // RFC 2822's rule: 00-49 are 2000-2049, 50-99 are 1950-1999.
        if let match = rfc.range(of: #"(\d{1,2} [A-Za-z]{3} )(\d{2})( )"#,
                                 options: .regularExpression) {
            let parts = rfc[match].split(separator: " ")
            if parts.count == 3, let short = Int(parts[2]) {
                let year = short < 50 ? 2000 + short : 1900 + short
                rfc.replaceSubrange(match, with: "\(parts[0]) \(parts[1]) \(year) ")
            }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z",
                       "dd MMM yyyy HH:mm:ss Z",
                       "EEE, dd MMM yyyy HH:mm:ss", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: rfc) { return date }
        }
        return nil
    }

    /// An episode's length as `<itunes:duration>` writes it: seconds ("3723", "3723.5"), or "MM:SS" / "H:MM:SS".
    /// Nil for anything else, and for zero.
    static func duration(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3, let last = Double(parts[parts.count - 1]), last >= 0, last.isFinite else { return nil }
        var seconds = last
        for (index, part) in parts.dropLast().reversed().enumerated() {
            guard let value = Int(part), value >= 0 else { return nil }
            seconds += Double(value) * (index == 0 ? 60 : 3600)
        }
        return seconds > 0 ? seconds : nil
    }

    /// An http(s) address from a feed field, resolved against `base`; anything else is no address.
    static func address(_ text: String?, base: URL?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text, relativeTo: base)?.absoluteURL,
              url.scheme == "http" || url.scheme == "https", url.host != nil else { return nil }
        return url
    }
}

/// Reads a feed as XMLParser goes, keeping the channel's fields and each item's, so a long feed's
/// markup doesn't stay in memory.
private final class Reader: NSObject, XMLParserDelegate {
    private(set) var isFeed = false
    private(set) var items: [FeedDocument.Item] = []
    private var channelTitle = "", channelLink: String?, channelSummary: String?
    private var channelImage: String?, channelUpdated: Date?, channelAuthor: String?
    private var stack: [String] = []
    private var texts: [String] = []
    private var item: ItemBuilder?

    /// Atom entries may carry the original feed's metadata in a direct <source> child. Those fields
    /// describe the feed, not the entry, regardless of their order among the entry's own fields.
    private var insideAtomSource: Bool {
        stack.count >= 3 && stack[0] == "feed" && stack[1] == "entry" && stack[2] == "source"
    }

    private struct ItemBuilder {
        var id: String?, title = "", link: String?, author: String?
        /// An Atom source's author is the entry's author only when the entry has none of its own.
        var sourceAuthor: String?
        var published: Date?, updated: Date?
        var summary: String?, content: String?, image: String?
        var enclosure: (url: String, type: String, length: Int?)?
        var duration: Double?
    }

    func document(baseURL: URL?) -> FeedDocument {
        let link = FeedParser.address(channelLink, base: baseURL)
        let base = baseURL ?? link
        return FeedDocument(
            title: HTMLText.name(channelTitle), link: link,
            summary: channelSummary.map(HTMLText.plain).flatMap { $0.isEmpty ? nil : $0 },
            image: FeedParser.address(channelImage, base: base), updated: channelUpdated,
            items: items.map { item in
                var item = item
                item.link = FeedParser.address(item.link?.absoluteString, base: base)
                item.image = FeedParser.address(item.image?.absoluteString, base: base)
                if let enclosure = item.enclosure,
                   let url = FeedParser.address(enclosure.url.absoluteString, base: base) {
                    item.enclosure = .init(url: url, type: enclosure.type, length: enclosure.length)
                } else {
                    item.enclosure = nil
                }
                if item.id.isEmpty { item.id = item.link?.absoluteString ?? item.enclosure?.url.absoluteString ?? item.title }
                return item
            },
            author: channelAuthor.map(HTMLText.name).flatMap { $0.isEmpty ? nil : $0 })
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        if stack.isEmpty { isFeed = element == "rss" || element == "feed" || element == "rdf:RDF" }
        stack.append(element)
        texts.append("")
        guard !insideAtomSource else { return }
        switch element {
        case "item", "entry":
            item = ItemBuilder()
        case "link" where item != nil:
            // Atom carries the address in attributes; RSS writes it as the element's text.
            switch attributes["rel"] {
            case nil, "alternate":
                if item?.link == nil { item?.link = attributes["href"] }
            case "enclosure":
                if let href = attributes["href"] {
                    item?.enclosure = (href, attributes["type"] ?? "", attributes["length"].flatMap(Int.init))
                }
            default:
                break
            }
        case "link" where attributes["rel"] == nil || attributes["rel"] == "alternate":
            if channelLink == nil { channelLink = attributes["href"] }
        case "enclosure":
            if let url = attributes["url"] {
                item?.enclosure = (url, attributes["type"] ?? "", attributes["length"].flatMap(Int.init))
                if item?.image == nil, attributes["type"]?.hasPrefix("image/") == true { item?.image = url }
            }
        case "media:thumbnail", "itunes:image":
            if item != nil {
                if item?.image == nil { item?.image = attributes["url"] ?? attributes["href"] }
            } else if channelImage == nil {
                channelImage = attributes["url"] ?? attributes["href"]
            }
        case "media:content":
            let picture = attributes["medium"] == "image" || attributes["type"]?.hasPrefix("image/") == true
            if picture, item?.image == nil { item?.image = attributes["url"] }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !texts.isEmpty { texts[texts.count - 1] += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if !texts.isEmpty { texts[texts.count - 1] += String(decoding: CDATABlock, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?,
                qualifiedName: String?) {
        let text = texts.popLast() ?? ""
        let inSource = insideAtomSource
        if inSource, stack.count == 5, stack[3] == "author", stack[4] == "name" {
            // Only the source's direct Atom author/name is an allowed inherited field (RFC 4287 §4.2.1).
            // Keep it apart from the entry author so the latter wins regardless of element order.
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if item?.sourceAuthor == nil, !name.isEmpty { item?.sourceAuthor = name }
        }
        stack.removeLast()
        guard !inSource else { return }
        // Nested markup (Atom XHTML content) hands its text up to the element that carries it.
        if !texts.isEmpty { texts[texts.count - 1] += text }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if element == "item" || element == "entry" {
            if let item { items.append(build(item)) }
            item = nil
            return
        }
        if item != nil {
            switch element {
            case "title": if item?.title.isEmpty == true { item?.title = value }
            case "link": if item?.link == nil, !value.isEmpty { item?.link = value }
            case "guid", "id": if item?.id == nil, !value.isEmpty { item?.id = value }
            case "author", "dc:creator", "name", "itunes:author":
                // Atom nests the name in <author><name>; RSS writes the author as the text itself.
                if item?.author == nil, !value.isEmpty, element != "author" || !value.contains("\n") {
                    item?.author = value
                }
            case "pubDate", "published", "dc:date":
                if item?.published == nil { item?.published = FeedParser.date(value) }
            case "updated":
                if item?.updated == nil { item?.updated = FeedParser.date(value) }
            case "description", "summary", "itunes:summary":
                if item?.summary == nil, !value.isEmpty { item?.summary = value }
            case "itunes:duration":
                if item?.duration == nil { item?.duration = FeedParser.duration(value) }
            case "content:encoded", "content":
                if item?.content == nil, !value.isEmpty { item?.content = value }
            default:
                break
            }
            return
        }
        switch element {
        case "title": if channelTitle.isEmpty { channelTitle = value }
        case "link": if channelLink == nil, !value.isEmpty { channelLink = value }
        case "description", "subtitle", "itunes:summary": if channelSummary == nil, !value.isEmpty { channelSummary = value }
        // Atom's <author><name>; RSS podcasts name their host in <itunes:author> (<itunes:owner> holds <itunes:name>).
        case "itunes:author", "name": if channelAuthor == nil, !value.isEmpty { channelAuthor = value }
        case "url", "icon", "logo", "itunes:image":
            if channelImage == nil, !value.isEmpty { channelImage = value }
        case "lastBuildDate", "updated", "dc:date":
            if channelUpdated == nil { channelUpdated = FeedParser.date(value) }
        default:
            break
        }
    }

    private func build(_ builder: ItemBuilder) -> FeedDocument.Item {
        // Addresses stay unresolved here; `document(baseURL:)` resolves them once the channel link is known.
        func raw(_ text: String?) -> URL? {
            text.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let summary = builder.summary.map(HTMLText.plain).flatMap { $0.isEmpty ? nil : $0 }
        return FeedDocument.Item(
            id: builder.id ?? "", title: HTMLText.name(builder.title), link: raw(builder.link),
            author: (builder.author ?? builder.sourceAuthor).map(HTMLText.name).flatMap { $0.isEmpty ? nil : $0 },
            published: builder.published, updated: builder.updated, summary: summary,
            content: builder.content, image: raw(builder.image),
            enclosure: builder.enclosure.flatMap { enclosure in
                raw(enclosure.url).map { .init(url: $0, type: enclosure.type, length: enclosure.length) }
            },
            duration: builder.duration)
    }
}
