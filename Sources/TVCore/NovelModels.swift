import Foundation

/// One Legado book source (github.com/gedoor/legado `BookSource`). The source object itself is kept as JSON
/// and handed to the rule engine (ScriptAssets/legado, NovelRuntime); the app reads only these fields.
public struct NovelSource: Codable, Hashable, Sendable, Identifiable {
    /// `bookSourceUrl`: Legado's key for a source.
    public var key: String
    public var name: String
    public var group: String
    public var comment: String
    /// The groups it is filed under (`bookSourceGroup`, comma separated).
    public var groups: [String] {
        group.split(whereSeparator: { ",，;；".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// Whether it has a `searchUrl`.
    public var searchable: Bool
    /// Whether it has an `exploreUrl` and doesn't switch exploring off.
    public var explorable: Bool
    /// Whether the list itself marks it as switched off (`enabled: false`).
    public var disabledByList: Bool
    /// An audio source (`bookSourceType` 1, 听书): its chapters are sounds, which play in the music player (#1130).
    public var isAudio: Bool
    /// Whether it signs in: with a form (`loginUi`), or on a web page (`loginUrl` an address). A login script
    /// with no form has nothing to ask, as in Legado.
    public var signsIn: Bool
    /// The source object, as JSON text.
    public var json: String
    /// The JSON's checksum: a changed source restarts its runtime.
    public var revision: String
    public var id: String { key }

    /// The pause the source asks for between requests (`concurrentRate`): Legado's "1000" is one every 1000 ms, "2/5000"
    /// two in 5000 ms. Nil when it sets none.
    var requestInterval: Duration? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let rate = Self.string(object["concurrentRate"]) ?? (object["concurrentRate"] as? NSNumber)?.stringValue else { return nil }
        let parts = rate.split(separator: "/").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard let milliseconds = parts.count == 2 ? (parts[0] > 0 ? parts[1] / parts[0] : 0) : parts.first,
              milliseconds.isFinite, milliseconds > 0 else { return nil }
        return .milliseconds(Int(min(milliseconds, 60_000)))
    }

    /// How many requests may be under way at once at that pace: "2/5000" allows two, a plain "1000" one after another.
    var requestOverlap: Int {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let rate = Self.string(object["concurrentRate"]) else { return 1 }
        let parts = rate.split(separator: "/").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return parts.count == 2 ? Int(min(Double(NovelBooks.downloadLanes), max(1, parts[0]))) : 1
    }

    public init?(object: [String: Any]) {
        guard let key = Self.string(object["bookSourceUrl"])?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        // 0 = text, 1 = audio. Image (2) and file (3) sources aren't read here.
        let type = (object["bookSourceType"] as? NSNumber)?.intValue ?? Self.string(object["bookSourceType"]).flatMap { Int($0) } ?? 0
        guard type == 0 || type == 1 else { return nil }
        isAudio = type == 1
        self.key = key
        name = Self.string(object["bookSourceName"]).flatMap { $0.isEmpty ? nil : $0 } ?? key
        group = Self.string(object["bookSourceGroup"]) ?? ""
        comment = Self.string(object["bookSourceComment"]) ?? ""
        searchable = !(Self.string(object["searchUrl"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        explorable = (object["enabledExplore"] as? Bool ?? true) && !(Self.string(object["exploreUrl"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        disabledByList = (object["enabled"] as? Bool) == false
        let form = (Self.string(object["loginUi"]) ?? "").filter { !$0.isWhitespace }
        let login = (Self.string(object["loginUrl"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        signsIn = !(form.isEmpty || form == "[]") || (login.lowercased().hasPrefix("http") && !login.contains(where: \.isWhitespace))
        json = String(decoding: data, as: UTF8.self)
        revision = PluginChecksum.sha256(data)
    }

    /// The audiobook sources among `sources` that can be browsed (#10045): the Audiobooks page
    /// lists these beside the shelf, so a 听书 source is reachable from the listening page itself
    /// and not only through Novels' explore picker. A searchable-only audio source stays out:
    /// it has no explore lists to open, and search already asks it.
    public static func audioExplorable(_ sources: [NovelSource]) -> [NovelSource] {
        sources.filter { $0.isAudio && $0.explorable }
    }

    /// The sources a Legado book source file holds: a JSON array of sources, or one source object.
    /// Nil when the data isn't one.
    public static func list(from data: Data) -> [NovelSource]? {
        guard let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let objects: [[String: Any]]
        if let array = value as? [Any] { objects = array.compactMap { $0 as? [String: Any] } }
        else if let object = value as? [String: Any] { objects = [object] }
        else { return nil }
        let books = objects.filter { $0["bookSourceUrl"] != nil && ($0["ruleSearch"] != nil || $0["searchUrl"] != nil || $0["ruleToc"] != nil) }
        guard !books.isEmpty, books.count * 2 >= objects.count else { return nil }
        var seen = Set<String>()
        return books.compactMap(NovelSource.init(object:)).filter { seen.insert($0.key).inserted }
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }
}

/// A book as a source describes it (Legado's `SearchBook`/`Book`).
public struct NovelBook: Codable, Hashable, Sendable, Identifiable {
    public var sourceKey: String
    /// `bookUrl`: the book's page, which identifies it within its source.
    public var url: String
    public var name: String
    public var author: String
    public var kind: String
    public var intro: String
    public var cover: String
    public var lastChapter: String
    public var wordCount: String
    /// The table of contents' address once the book's page was read; empty means `url`.
    public var tocURL: String
    /// Legado's `book.variable`: what a source keeps with the book (`book.putVariable`, `@put`).
    public var variables: [String: String]
    /// From an audio source (听书, #1130): its chapters play in the music player.
    public var isAudio: Bool
    public var id: String { sourceKey + "@" + url }

    public init(sourceKey: String, url: String, name: String, author: String = "", kind: String = "", intro: String = "", cover: String = "",
                lastChapter: String = "", wordCount: String = "", tocURL: String = "", variables: [String: String] = [:], isAudio: Bool = false) {
        self.sourceKey = sourceKey; self.url = url; self.name = name; self.author = author; self.kind = kind; self.intro = intro
        self.cover = cover; self.lastChapter = lastChapter; self.wordCount = wordCount; self.tocURL = tocURL; self.variables = variables
        self.isAudio = isAudio
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil) ?? "" }
        sourceKey = text(.sourceKey); url = text(.url); name = text(.name); author = text(.author); kind = text(.kind)
        intro = text(.intro); cover = text(.cover); lastChapter = text(.lastChapter); wordCount = text(.wordCount); tocURL = text(.tocURL)
        variables = ((try? c.decodeIfPresent([String: String].self, forKey: .variables)) ?? nil) ?? [:]
        isAudio = ((try? c.decodeIfPresent(Bool.self, forKey: .isAudio)) ?? nil) ?? false
    }

    /// The cover's address and the headers its source asks for: Legado writes them as `url,{"headers":{…}}`.
    public var coverRequest: (url: URL, headers: [String: String])? {
        var text = cover.trimmingCharacters(in: .whitespacesAndNewlines)
        var headers: [String: String] = [:]
        if let comma = text.range(of: ",{") {
            let options = String(text[text.index(after: comma.lowerBound)...])
            if let object = (try? JSONSerialization.jsonObject(with: Data(options.utf8))) as? [String: Any] {
                if let given = object["headers"] as? [String: Any] { for (name, value) in given { headers[name] = "\(value)" } }
                else if let given = (object["headers"] as? String).flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any] {
                    for (name, value) in given { headers[name] = "\(value)" }
                }
                text = String(text[..<comma.lowerBound])
            }
        }
        if text.hasPrefix("//") { text = "https:" + text }
        guard text.lowercased().hasPrefix("http"), let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) else { return nil }
        return (url, headers)
    }

    /// The same title by the same author, whichever source lists it: how search merges results. An audiobook is
    /// another book than the text of the same title, on the shelf too.
    public var match: String { Self.normalized(name) + "|" + Self.normalizedAuthor(author) + (isAudio ? "|audio" : "") }

    /// The same book from another source, even when the sources spell the author differently or one leaves it out
    /// (#2308, #2315): the same title (an audiobook apart), and authors that agree — or one side has none.
    public func sameBook(as other: NovelBook) -> Bool {
        guard isAudio == other.isAudio, Self.normalized(name) == Self.normalized(other.name) else { return false }
        let mine = Self.normalizedAuthor(author), theirs = Self.normalizedAuthor(other.author)
        return mine == theirs || mine.isEmpty || theirs.isEmpty
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
    }

    /// An author as sources spell it: "作者：张三", "张三著" and "张三" are the same person (#2308).
    static func normalizedAuthor(_ text: String) -> String {
        var author = normalized(text)
        if author.hasPrefix("作者") { author = String(author.dropFirst(2)) }
        for suffix in ["编著", "著者", "原著", "著"] where author.hasSuffix(suffix) { author = String(author.dropLast(suffix.count)); break }
        return author
    }
}

/// One entry of a book's table of contents (Legado's `BookChapter`).
public struct NovelChapter: Codable, Hashable, Sendable, Identifiable {
    public var index: Int
    public var title: String
    public var url: String
    /// A volume heading, not a chapter to read.
    public var isVolume: Bool
    /// Marked paid/VIP by the source.
    public var isVip: Bool
    /// The source's note on it, e.g. its update time.
    public var tag: String
    /// Legado's `chapter.variable`: what the table of contents rules kept with the chapter (`@put`), for the content rules.
    public var variables: [String: String]
    public var id: String { "\(index)|" + url }

    public init(index: Int, title: String, url: String, isVolume: Bool = false, isVip: Bool = false, tag: String = "", variables: [String: String] = [:]) {
        self.index = index; self.title = title; self.url = url; self.isVolume = isVolume; self.isVip = isVip; self.tag = tag; self.variables = variables
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = ((try? c.decodeIfPresent(Int.self, forKey: .index)) ?? nil) ?? 0
        title = ((try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil) ?? ""
        url = ((try? c.decodeIfPresent(String.self, forKey: .url)) ?? nil) ?? ""
        isVolume = ((try? c.decodeIfPresent(Bool.self, forKey: .isVolume)) ?? nil) ?? false
        isVip = ((try? c.decodeIfPresent(Bool.self, forKey: .isVip)) ?? nil) ?? false
        tag = ((try? c.decodeIfPresent(String.self, forKey: .tag)) ?? nil) ?? ""
        variables = ((try? c.decodeIfPresent([String: String].self, forKey: .variables)) ?? nil) ?? [:]
    }
}

/// A source's sign-in form (Legado's `loginUi`) and what it holds now.
public struct NovelSignInForm: Codable, Hashable, Sendable {
    public struct Field: Codable, Hashable, Sendable {
        public var name: String
        /// `text`, `password`, `select`, `toggle` (choices, as `select`), `button` or `label`.
        public var type: String
        /// A button's script or web page; a toggle's script run when it changes.
        public var action: String?
        /// A select's or toggle's choices.
        public var chars: [String]
        public init(name: String, type: String, action: String? = nil, chars: [String] = []) { self.name = name; self.type = type; self.action = action; self.chars = chars }
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? ""
            type = ((try? c.decodeIfPresent(String.self, forKey: .type)) ?? nil) ?? "text"
            action = (try? c.decodeIfPresent(String.self, forKey: .action)) ?? nil
            chars = ((try? c.decodeIfPresent([String].self, forKey: .chars)) ?? nil) ?? []
        }
    }
    public var rows: [Field]
    /// Each field's value, by its name: what was saved, else its default.
    public var values: [String: String]
    /// With no form: the web page the source signs in on.
    public var web: String?
    public var signedIn: Bool
    public init(rows: [Field], values: [String: String], web: String? = nil, signedIn: Bool = false) { self.rows = rows; self.values = values; self.web = web; self.signedIn = signedIn }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = ((try? c.decodeIfPresent([Field].self, forKey: .rows)) ?? nil) ?? []
        values = ((try? c.decodeIfPresent([String: String].self, forKey: .values)) ?? nil) ?? [:]
        web = (try? c.decodeIfPresent(String.self, forKey: .web)) ?? nil
        signedIn = ((try? c.decodeIfPresent(Bool.self, forKey: .signedIn)) ?? nil) ?? false
    }
}

/// What signing in, or a form's button, came to.
public struct NovelSignInOutcome: Codable, Hashable, Sendable {
    /// What the source's script said (`java.toast`).
    public var said: [String]
    /// Values the script put in the form (`java.upLoginData`).
    public var values: [String: String]?
    /// A web page the button opens.
    public var open: String?
    /// A login page to present in the app so its cookies can be saved.
    public var browser: String?
    /// A verification-code picture to show and ask about (`java.getVerificationCode`, #5384), as a data address.
    public var captcha: String?
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        said = ((try? c.decodeIfPresent([String].self, forKey: .said)) ?? nil) ?? []
        values = (try? c.decodeIfPresent([String: String].self, forKey: .values)) ?? nil
        open = (try? c.decodeIfPresent(String.self, forKey: .open)) ?? nil
        browser = (try? c.decodeIfPresent(String.self, forKey: .browser)) ?? nil
        captcha = (try? c.decodeIfPresent(String.self, forKey: .captcha)) ?? nil
    }
}

/// One entry of a source's explore page (`exploreUrl`): a list to open, or a heading when `url` is empty.
/// `wrap` is the kind's Legado style asking for a row of its own (`layout_wrapBefore`).
public struct NovelExploreKind: Codable, Hashable, Sendable, Identifiable {
    public var title: String
    public var url: String
    public var wrap: Bool?
    /// The source gives it a line of its own (`layout_flexBasisPercent` 1), as a genre over its lists.
    public var full: Bool?
    public var id: String { title + "|" + url }
    public init(title: String, url: String, wrap: Bool? = nil, full: Bool? = nil) { self.title = title; self.url = url; self.wrap = wrap; self.full = full }

    /// A heading's lists as a tree: a list with a line of its own heads those after it (玄幻 over 东方玄幻, 异世大陆…),
    /// the ones before the first such list stand alone. Each range is a list and what is under it. nil without two of them
    /// with something under one: then the lists are all alike.
    public static func branches(_ kinds: [NovelExploreKind]) -> [Range<Int>]? {
        let heads = kinds.indices.filter { kinds[$0].full == true }
        guard heads.count > 1 else { return nil }
        let nested = zip(heads, heads.dropFirst() + [kinds.count]).map { $0..<$1 }
        guard nested.contains(where: { $0.count > 1 }) else { return nil }
        return (0..<heads[0]).map { $0..<$0 + 1 } + nested
    }

    /// Each kind's identity among its source's kinds. A source repeating the same entry — each filter
    /// dimension's 全部 pointing at one address (#5462) — would otherwise share an `id`, and selection
    /// and pins would light every copy at once. Later copies take an occurrence suffix; the first keeps
    /// the plain `id` existing pins already hold.
    public static func keys(_ kinds: [NovelExploreKind]) -> [String] {
        var seen: [String: Int] = [:]
        return kinds.map { kind in
            let occurrence = seen[kind.id, default: 0]
            seen[kind.id] = occurrence + 1
            return occurrence == 0 ? kind.id : "\(kind.id)#\(occurrence)"
        }
    }

    /// The kinds as the rows the source lays out: a heading (empty `url`) or a `wrap` kind starts a row,
    /// the rest run on in it. A source with neither is one unheaded row, as before. Headings with no
    /// kinds under them are dropped.
    public static func groups(_ kinds: [NovelExploreKind]) -> [NovelExploreGroup] {
        var groups: [NovelExploreGroup] = []
        for kind in kinds {
            if kind.url.isEmpty {
                groups.append(NovelExploreGroup(heading: kind.title, kinds: []))
            } else if kind.wrap == true, !(groups.last?.kinds.isEmpty ?? true) {
                groups.append(NovelExploreGroup(heading: nil, kinds: [kind]))
            } else if groups.isEmpty {
                groups.append(NovelExploreGroup(heading: nil, kinds: [kind]))
            } else {
                groups[groups.count - 1].kinds.append(kind)
            }
        }
        return groups.filter { !$0.kinds.isEmpty }
    }
}

/// One row of a source's explore kinds, under its heading when the source gives one.
public struct NovelExploreGroup: Hashable, Sendable {
    public var heading: String?
    public var kinds: [NovelExploreKind]
    public init(heading: String?, kinds: [NovelExploreKind]) { self.heading = heading; self.kinds = kinds }
}

/// An image a chapter refers to. Imported books keep the bytes in the book's own folder and the reader draws
/// the picture between paragraphs. A source book's illustration (#3584) carries its address instead: it is
/// downloaded into the same folder under `file` the first time the chapter is read, so it reads offline after.
public struct NovelContentImage: Codable, Hashable, Sendable {
    /// File name inside the book's `Images` folder.
    public var file: String
    /// Original archive path, kept for diagnostics and stable re-imports.
    public var source: String
    public var alt: String
    /// A source illustration's address, when the bytes aren't in the book yet. Optional so chapters saved
    /// before this field existed still decode.
    public var url: String?
    /// Headers the address wants (a referer, usually), from the source's image options.
    public var headers: [String: String]?
    public init(file: String, source: String = "", alt: String = "", url: String? = nil,
                headers: [String: String]? = nil) {
        self.file = file; self.source = source; self.alt = alt; self.url = url; self.headers = headers
    }
}

/// A chapter's text: paragraphs, already cleaned of markup and the source's replace rules.
public struct NovelContent: Codable, Hashable, Sendable {
    public var title: String
    public var paragraphs: [String]
    /// Illustrations, indexed by the marker left in `paragraphs`. Optional so chapters saved before this
    /// field existed still decode: `images` is nil and the reader sees only the text, as before.
    public var images: [NovelContentImage]?

    public init(title: String, paragraphs: [String], images: [NovelContentImage]? = nil) {
        self.title = title; self.paragraphs = paragraphs; self.images = images
    }

    private enum CodingKeys: String, CodingKey { case title, paragraphs, images }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        paragraphs = (try? c.decodeIfPresent([String].self, forKey: .paragraphs)) ?? []
        images = try? c.decodeIfPresent([NovelContentImage].self, forKey: .images)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(paragraphs, forKey: .paragraphs)
        if let images { try c.encode(images, forKey: .images) }
    }
}

public extension NovelContent {
    /// A paragraph holding only this marker stands where an illustration belongs. A Private Use Area character
    /// cannot collide with book text. It is deliberately one UTF-16 unit: replacing it with an attachment keeps
    /// every character offset identical, so bookmarks, read-aloud ranges and page/scroll round trips still match.
    static let imageMarker = "\u{E000}"

    static func isImageMarker(_ paragraph: String) -> Bool { paragraph == imageMarker }
}

/// The table of contents in groups of 50 or 100 chapters, to jump through a long book instead of
/// scrolling it a screen at a time (#11142). A group is a stretch of the chapters as shown, so the
/// order chosen (oldest or newest first, #11143) decides which chapters a group holds; its label
/// is the chapters' places in the book, as the Apple TV grid's hundreds are labelled.
public enum NovelChapterGroups {
    public struct Group: Identifiable, Hashable, Sendable {
        /// Where the group starts among the chapters as shown.
        public let offset: Int
        /// "1–100", or "1757–1658" newest first.
        public let label: String
        public var id: Int { offset }
        public init(offset: Int, label: String) { self.offset = offset; self.label = label }
    }

    /// The sizes offered; anything else stored falls back to 100.
    public static let sizes = [50, 100]
    public static func size(_ stored: Int) -> Int { sizes.contains(stored) ? stored : 100 }

    /// The groups of a book of `count` chapters. One group is no choice, so a book that fits in
    /// one group has none to jump between.
    public static func make(count: Int, size: Int, newestFirst: Bool) -> [Group] {
        let size = self.size(size)
        guard count > size else { return [] }
        return stride(from: 0, to: count, by: size).map { offset in
            let first = offset + 1, last = min(offset + size, count)
            return Group(offset: offset,
                         label: newestFirst ? "\(count - first + 1)–\(count - last + 1)" : "\(first)–\(last)")
        }
    }

    /// Which group the chapter at `place` among those shown falls in, or nil when there are no groups.
    public static func group(ofPlace place: Int, count: Int, size: Int) -> Int? {
        let size = self.size(size)
        guard count > size, (0..<count).contains(place) else { return nil }
        return place / size
    }
}
