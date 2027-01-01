import Foundation

/// A comic in a list (Venera's `Comic`).
public struct MangaComic: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var sourceKey: String
    public var title: String
    public var subtitle: String
    public var cover: String
    public var tags: [String]
    public var description: String
    public var stars: Double?
    /// List identity keeps the two values separate even when either contains the shelf key's separator.
    public struct ListID: Hashable, Sendable {
        let source: String
        let id: String
    }
    public var listID: ListID { ListID(source: sourceKey, id: id) }
    /// The shelf key: the source percent-escaped (`%` and `@` only), then `@`, then the ID as it is.
    /// The escaped source holds no `@`, so the first `@` is the separator and no two (source, ID)
    /// pairs share a key — plain `sourceKey + "@" + id` gave ("a@b", "c") and ("a", "b@c") the same
    /// "a@b@c", and the shelf took one comic for the other. A source with neither character (nearly
    /// every source) keeps the key it always had, so only comics whose source contains `%` or `@`
    /// change key; what was saved under their old key is moved on read (`legacyIdentity`).
    public var identity: String { Self.identity(source: sourceKey, id: id) }
    /// `identity` for a comic known by its source and ID.
    public static func identity(source: String, id: String) -> String {
        source.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "@", with: "%40") + "@" + id
    }
    /// The key builds before the escaping saved this comic under; the same as `identity` unless the
    /// source contains `%` or `@`. Only for reading what those builds saved (read marks, update
    /// counts, reader modes, cached chapters, widget links) — never for saving.
    public var legacyIdentity: String { sourceKey + "@" + id }
    /// Old key to new key for the comics in `comics` whose key changed, where the old key can only
    /// be theirs: it names one new key among them, and it is no comic's current key. ("a@b", "c")
    /// and ("a", "b@c") shared the old key "a@b@c", which is still ("a", "b@c")'s key, so what was
    /// saved under it stays that comic's and ("a@b", "c") starts fresh rather than taking it over;
    /// with only ("a@b", "c") known, its saved marks move to its new key.
    static func legacyIdentityMap(_ comics: [MangaComic]) -> [String: String] {
        let current = Set(comics.map(\.identity))
        var news: [String: Set<String>] = [:]
        for comic in comics where comic.legacyIdentity != comic.identity {
            news[comic.legacyIdentity, default: []].insert(comic.identity)
        }
        return news.compactMapValues { $0.count == 1 ? $0.first : nil }.filter { !current.contains($0.key) }
    }
    /// A spider may put its session port in the comic ID as well as the cover.
    public var carriesPythonProxy: Bool { id.contains("/py-proxy") || cover.contains("/py-proxy") }

    public init(id: String, sourceKey: String, title: String, subtitle: String = "", cover: String = "", tags: [String] = [], description: String = "", stars: Double? = nil) {
        self.id = id; self.sourceKey = sourceKey; self.subtitle = subtitle; self.cover = cover
        // As a page's markup has it, a title starts with a line break and tabs: the card's first line was blank and its
        // second only "..." (#10941).
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tags = tags; self.description = description; self.stars = stars
    }

    /// Whether every word typed is in the title, the subtitle (often the author) or a tag, ignoring
    /// case and width: what searching Favorites, Continue Reading and Bookmarks keeps (#4720).
    /// A word in Traditional Chinese also finds the Simplified title a source gave it, and the other
    /// way round, as KiokuYomi searches across both scripts: both sides are compared simplified
    /// (`TitleMatch.normalize`, which also drops punctuation), beside the spelling as typed.
    public func matches(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        let fields = [title, subtitle] + tags
        return words.allSatisfy { word in
            if fields.contains(where: { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }) {
                return true
            }
            let wanted = TitleMatch.normalize(String(word))
            guard !wanted.isEmpty else { return false }
            return fields.contains { TitleMatch.normalize($0).contains(wanted) }
        }
    }

    init?(_ value: Any?, source: String) {
        guard let item = value as? [String: Any], let id = MangaValue.string(item["id"]), !id.isEmpty else { return nil }
        self.init(id: id, sourceKey: source, title: MangaValue.string(item["title"]) ?? "",
                  subtitle: MangaValue.string(item["subtitle"]) ?? MangaValue.string(item["subTitle"]) ?? "",
                  cover: MangaValue.string(item["cover"]) ?? "", tags: MangaValue.strings(item["tags"]),
                  description: MangaValue.string(item["description"]) ?? "", stars: MangaValue.double(item["stars"]))
    }
    static func list(_ value: Any?, source: String) -> [MangaComic] {
        var seen = Set<String>()
        return (value as? [Any] ?? []).compactMap { MangaComic($0, source: source) }.filter { seen.insert($0.id).inserted }
    }
}

public struct MangaChapter: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

public struct MangaChapterGroup: Codable, Hashable, Sendable, Identifiable {
    public var title: String
    public var chapters: [MangaChapter]
    public var id: String { title }
    public init(title: String, chapters: [MangaChapter]) { self.title = title; self.chapters = chapters }
}

/// A comic's page (Venera's `ComicDetails`).
public struct MangaDetails: Sendable {
    public var comic: MangaComic
    public var tags: [(name: String, values: [String])]
    /// One untitled group when the source doesn't group its chapters.
    public var groups: [MangaChapterGroup]
    public var thumbnails: [String]
    public var recommend: [MangaComic]
    public var updateTime: String
    public var uploader: String
    public var url: String
    public var maxPage: Int?
    public var subId: String?
    public var isFavorite: Bool?
    /// When each chapter came out, by chapter ID, for the sources that say (a Tachiyomi extension's upload dates).
    public var chapterDates: [String: Date] = [:]
    /// Every chapter in reading order.
    public var chapters: [MangaChapter] { groups.flatMap(\.chapters) }
    /// Where each group ends in `chapters`: groups are often the same comic told twice (chapters and volumes, two
    /// translations), so what is left to read is counted in one of them.
    public var groupEnds: [Int] {
        var end = 0
        return groups.map { end += $0.chapters.count; return end }
    }
    /// A one-shot comic: Venera reads it with `loadEp(id, null)`.
    public var isSingle: Bool { chapters.isEmpty }

    /// Built directly, for a source that is not a Venera script (`ComicPythonSource`, `TachiyomiSource`).
    init(comic: MangaComic, tags: [(name: String, values: [String])] = [], groups: [MangaChapterGroup] = [],
         thumbnails: [String] = [], recommend: [MangaComic] = [], updateTime: String = "", uploader: String = "",
         url: String = "", maxPage: Int? = nil, subId: String? = nil, isFavorite: Bool? = nil) {
        self.comic = comic; self.tags = tags; self.groups = groups; self.thumbnails = thumbnails
        self.recommend = recommend; self.updateTime = Self.displayDate(updateTime); self.uploader = uploader; self.url = url
        self.maxPage = maxPage; self.subId = subId; self.isFavorite = isFavorite
    }

    init(_ value: Any?, id: String, source: String) throws {
        guard let item = value as? [String: Any] else { throw TVError.unsupported(L10n.text("The source returned no details for this comic.")) }
        var comic = MangaComic(id: id, sourceKey: source, title: MangaValue.string(item["title"]) ?? "",
                               subtitle: MangaValue.string(item["subtitle"]) ?? MangaValue.string(item["subTitle"]) ?? "",
                               cover: MangaValue.string(item["cover"]) ?? "", description: MangaValue.string(item["description"]) ?? "",
                               stars: MangaValue.double(item["stars"]))
        tags = MangaValue.pairs(item["tags"]).map { (name: $0.0, values: MangaValue.strings($0.1)) }.filter { !$0.values.isEmpty }
        comic.tags = tags.flatMap(\.values)
        self.comic = comic
        var groups: [MangaChapterGroup] = []
        var flat: [MangaChapter] = []
        for (key, value) in MangaValue.pairs(item["chapters"]) {
            if MangaValue.isMap(value) {
                let chapters = MangaValue.pairs(value).map { MangaChapter(id: $0.0, title: MangaValue.string($0.1) ?? $0.0) }
                if !chapters.isEmpty { groups.append(MangaChapterGroup(title: key, chapters: chapters)) }
            } else {
                flat.append(MangaChapter(id: key, title: MangaValue.string(value) ?? key))
            }
        }
        self.groups = flat.isEmpty ? groups : [MangaChapterGroup(title: "", chapters: flat)]
        thumbnails = MangaValue.strings(item["thumbnails"])
        recommend = MangaComic.list(item["recommend"], source: source)
        updateTime = Self.displayDate(MangaValue.string(item["updateTime"]) ?? MangaValue.string(item["uploadTime"]) ?? "")
        uploader = MangaValue.string(item["uploader"]) ?? ""
        url = MangaValue.string(item["url"]) ?? ""
        maxPage = MangaValue.int(item["maxPage"])
        subId = MangaValue.string(item["subId"])
        isFavorite = item["isFavorite"] as? Bool
    }
}

/// A page of comics; `next` is the next page number or token, nil at the end.
public struct MangaPage: Sendable {
    public var comics: [MangaComic]
    public var next: MangaCursor?
}

public enum MangaCursor: Hashable, Sendable {
    case page(Int)
    case token(String)
}

/// One part of a multi-part explore page.
public struct MangaShelf: Identifiable, Sendable {
    public var title: String
    public var comics: [MangaComic]
    public var viewMore: MangaJump?
    public var id: String { title + "\(comics.first?.identity ?? "")" }
}

/// Where a "View more" button or a tag leads (Venera's PageJumpTarget).
public enum MangaJump: Hashable, Sendable {
    case search(String)
    case category(String, param: String?)

    init?(_ value: Any?) {
        if let text = value as? String {
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            if parts[0] == "search" { self = .search(parts[1]); return }
            if parts[0] == "category" {
                let pieces = parts[1].split(separator: "@", maxSplits: 1).map(String.init)
                guard let name = pieces.first else { return nil }
                self = .category(name, param: pieces.count > 1 ? pieces[1] : nil); return
            }
            return nil
        }
        guard let item = value as? [String: Any] else { return nil }
        let page = MangaValue.string(item["page"]) ?? MangaValue.string(item["action"])
        let attributes = item["attributes"] as? [String: Any] ?? [:]
        switch page {
        case "search": self = .search(MangaValue.string(attributes["keyword"]) ?? MangaValue.string(attributes["text"]) ?? MangaValue.string(item["keyword"]) ?? "")
        case "category": self = .category(MangaValue.string(attributes["category"]) ?? MangaValue.string(item["keyword"]) ?? "",
                                          param: MangaValue.string(attributes["param"]) ?? MangaValue.string(item["param"]))
        default: return nil
        }
    }
}

/// What an installed source offers, as its script describes itself.
public struct MangaSourceInfo: Sendable {
    public struct ExplorePage: Sendable, Hashable { public var title: String; public var type: String; public var paged: Bool }
    public struct Option: Sendable, Hashable {
        public var type: String
        public var label: String
        public var choices: [(value: String, text: String)]
        public var defaultValue: String?
        /// A multi-select's default picks, when the script gives them as a list or a JSON string.
        public var defaultValues: [String] = []
        /// Category names this option is limited to (`showWhen`), or kept away from
        /// (`notShowWhen`), as Venera's category page reads them. Nil when the script
        /// declares neither; an empty `showWhen` shows for no category, as in Venera.
        public var showWhen: [String]? = nil
        public var notShowWhen: [String]? = nil
        public var isMultiSelect: Bool { type == "multi-select" }
        /// Whether this option belongs on `category`'s page. Venera drops the ones that
        /// do not before showing the rows and before handing `load` its options array,
        /// so a source reading that array by position sees only the visible options.
        public func shows(forCategory category: String) -> Bool {
            if notShowWhen?.contains(category) == true { return false }
            if let showWhen { return showWhen.contains(category) }
            return true
        }
        /// The value `load` receives before the viewer changes anything: a select's default (or first
        /// choice), or a multi-select's default picks as the JSON array string Venera passes.
        public var defaultOptionValue: String {
            if isMultiSelect { return Self.encodeMulti(defaultValues.filter { value in choices.contains { $0.value == value } }) }
            return defaultValue ?? choices.first?.value ?? ""
        }
        /// A multi-select's picks as Venera hands them to `load`: a JSON string of the selected values.
        public static func encodeMulti(_ values: [String]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: values),
                  let text = String(data: data, encoding: .utf8) else { return "[]" }
            return text
        }
        public static func decodeMulti(_ value: String) -> [String] {
            guard let data = value.data(using: .utf8),
                  let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
            return list.compactMap { $0 as? String }
        }
        public static func == (a: Option, b: Option) -> Bool { a.label == b.label && a.choices.map(\.value) == b.choices.map(\.value) }
        public func hash(into hasher: inout Hasher) { hasher.combine(label); hasher.combine(choices.map(\.value)) }
    }
    public struct CategoryPart: Sendable, Hashable {
        public var name: String
        public var itemType: String
        public var categories: [String]
        public var params: [String?]
    }
    public struct Setting: Sendable, Hashable {
        public var key: String
        public var title: String
        public var type: String
        public var options: [String]
        public var optionTexts: [String]
        public var defaultValue: String?
    }
    public var name: String
    public var key: String
    public var version: String
    public var explore: [ExplorePage]
    public var categoryTitle: String?
    public var categoryParts: [CategoryPart]
    public var categoryOptions: [Option]
    public var rankingOptions: [(value: String, text: String)]
    public var hasCategoryComics: Bool
    public var canSearch: Bool
    public var searchPaged: Bool
    public var searchOptions: [Option]
    public var settings: [Setting]
    public var canSignIn: Bool
    public var cookieFields: [String]
    public var signInPage: String?
    public var hasClickTag: Bool
    public var hasImageConfig: Bool
    public var hasThumbnailConfig: Bool
    public var hasThumbnails: Bool
    public var translation: [String: String]

    public func text(_ key: String) -> String { translation[key] ?? key }

    /// What the source calls its categories; nil when it has no name for them, or gives its own name, as many do: beside
    /// the source's name that read as the same name twice (#9071).
    public var ownCategoryTitle: String? {
        guard let title = categoryTitle.map({ text($0).trimmingCharacters(in: .whitespacesAndNewlines) }), !title.isEmpty else { return nil }
        let names = [name, text(name), key].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return names.contains { $0.localizedCaseInsensitiveCompare(title) == .orderedSame } ? nil : title
    }

    /// A stable identity per explore page, position for position with `explore`, for pins: the page's
    /// type and raw title, which a source update that only reorders its pages keeps, unlike the index
    /// pins used before. Pages declaring the same type and title are told apart by their order among
    /// themselves, the only difference they have. A page the source renames is a new page to a pin.
    public var explorePinIDs: [String] {
        var seen: [String: Int] = [:]
        return explore.map { page in
            let base = page.type + "\u{1}" + page.title
            let nth = seen[base, default: 0]
            seen[base] = nth + 1
            return nth == 0 ? base : base + "\u{1}\(nth)"
        }
    }

    /// The category options that belong on `category`'s page, in script order: the rows
    /// to show and, position for position, the values `load` receives.
    public func visibleCategoryOptions(for category: String) -> [Option] {
        categoryOptions.filter { $0.shows(forCategory: category) }
    }

    /// Built directly, for a source that is not a Venera script (`ComicPythonSource`, `TachiyomiSource`).
    init(name: String, key: String, version: String, explore: [ExplorePage] = [], categoryTitle: String? = nil,
         categoryParts: [CategoryPart] = [], categoryOptions: [Option] = [], rankingOptions: [(value: String, text: String)] = [],
         hasCategoryComics: Bool = false, canSearch: Bool = false, searchPaged: Bool = true, searchOptions: [Option] = [],
         settings: [Setting] = [], canSignIn: Bool = false, cookieFields: [String] = [], signInPage: String? = nil,
         hasClickTag: Bool = false, hasImageConfig: Bool = false, hasThumbnailConfig: Bool = false, hasThumbnails: Bool = false,
         translation: [String: String] = [:]) {
        self.name = name; self.key = key; self.version = version; self.explore = explore
        self.categoryTitle = categoryTitle; self.categoryParts = categoryParts; self.categoryOptions = categoryOptions
        self.rankingOptions = rankingOptions; self.hasCategoryComics = hasCategoryComics; self.canSearch = canSearch
        self.searchPaged = searchPaged; self.searchOptions = searchOptions; self.settings = settings
        self.canSignIn = canSignIn; self.cookieFields = cookieFields; self.signInPage = signInPage
        self.hasClickTag = hasClickTag; self.hasImageConfig = hasImageConfig; self.hasThumbnailConfig = hasThumbnailConfig
        self.hasThumbnails = hasThumbnails; self.translation = translation
    }

    init(_ value: Any?) throws {
        // The key becomes a file name (`<key>.js`) and a profile folder, so a key carrying a
        // path separator would write outside the sources folder on install.
        guard let item = value as? [String: Any], let key = MangaValue.string(item["key"]), !key.isEmpty,
              !key.contains("/"), key != ".", key != ".." else { throw TVError.unsupported(L10n.text("This is not a Venera comic source.")) }
        self.key = key
        name = MangaValue.string(item["name"]) ?? key
        version = MangaValue.string(item["version"]) ?? ""
        translation = (item["translation"] as? [String: Any] ?? [:]).compactMapValues { MangaValue.string($0) }
        explore = (item["explore"] as? [[String: Any]] ?? []).map { ExplorePage(title: MangaValue.string($0["title"]) ?? "", type: MangaValue.string($0["type"]) ?? "", paged: $0["paged"] as? Bool ?? true) }
        let category = item["category"] as? [String: Any]
        categoryTitle = category.flatMap { MangaValue.string($0["title"]) }
        categoryParts = (category?["parts"] as? [[String: Any]] ?? []).map { part in
            let categories = MangaValue.strings(part["categories"])
            let params = (part["categoryParams"] as? [Any]).map { $0.map { MangaValue.string($0) } } ?? Array(repeating: nil, count: categories.count)
            return CategoryPart(name: MangaValue.string(part["name"]) ?? "", itemType: MangaValue.string(part["itemType"]) ?? "category", categories: categories, params: params)
        }
        let comics = item["categoryComics"] as? [String: Any]
        hasCategoryComics = comics != nil
        categoryOptions = Self.options(comics?["optionList"])
        rankingOptions = Self.uniqueChoices(MangaValue.strings((comics?["ranking"] as? [String: Any])?["options"]).map(Self.choice))
        let search = item["search"] as? [String: Any]
        canSearch = search != nil
        searchPaged = search?["paged"] as? Bool ?? true
        searchOptions = Self.options(search?["optionList"])
        settings = (item["settings"] as? [[String: Any]] ?? []).compactMap { setting in
            guard let key = MangaValue.string(setting["key"]) else { return nil }
            let options = setting["options"] as? [[String: Any]] ?? []
            return Setting(key: key, title: MangaValue.string(setting["title"]) ?? key, type: MangaValue.string(setting["type"]) ?? "input",
                           options: options.compactMap { MangaValue.string($0["value"]) }, optionTexts: options.compactMap { MangaValue.string($0["text"]) ?? MangaValue.string($0["value"]) },
                           defaultValue: MangaValue.string(setting["default"]))
        }
        let account = item["account"] as? [String: Any]
        canSignIn = account?["login"] as? Bool ?? false
        cookieFields = MangaValue.strings(account?["cookieFields"])
        // The page website sign-in opens (#10508): `loginWithWebview`'s, or failing that the source's
        // `registerWebsite`, which the prelude already hands over as `register`. A source that only
        // declares where to register still names a page on its own site, and signing in there keeps
        // the same cookies; without this it got no website sign-in at all, however the account page
        // downstream (`signInOnWebsite`) asks for no declaration. A source declaring neither page
        // still has none.
        signInPage = [account?["webview"], account?["register"]]
            .compactMap { MangaValue.string($0) }.first { !$0.isEmpty }
        let comic = item["comic"] as? [String: Any] ?? [:]
        hasClickTag = comic["clickTag"] as? Bool ?? false
        hasImageConfig = comic["imageConfig"] as? Bool ?? false
        hasThumbnailConfig = comic["thumbnailConfig"] as? Bool ?? false
        hasThumbnails = comic["thumbnails"] as? Bool ?? false
    }

    /// "value-Text" as Venera writes options; a bare value is its own text.
    static func choice(_ text: String) -> (value: String, text: String) {
        guard let dash = text.firstIndex(of: "-") else { return (text, text) }
        return (String(text[..<dash]), String(text[text.index(after: dash)...]))
    }
    private static func options(_ value: Any?) -> [Option] {
        (value as? [[String: Any]] ?? []).map { item in
            Option(type: MangaValue.string(item["type"]) ?? "select", label: MangaValue.string(item["label"]) ?? "",
                   choices: Self.uniqueChoices(MangaValue.strings(item["options"]).map(choice)), defaultValue: MangaValue.string(item["default"]),
                   defaultValues: Self.defaultValues(item["default"]),
                   showWhen: Self.categoryList(item["showWhen"]), notShowWhen: Self.categoryList(item["notShowWhen"]))
        }.filter { !$0.choices.isEmpty }
    }
    /// A script may list the same value twice (two labels, one value). The chips are keyed by
    /// value in SwiftUI (`ForEach(choices, id: \.value)`), so a repeat collides there and the
    /// selection cannot tell the rows apart either: keep the first row of each value.
    private static func uniqueChoices(_ choices: [(value: String, text: String)]) -> [(value: String, text: String)] {
        var seen = Set<String>()
        return choices.filter { seen.insert($0.value).inserted }
    }
    /// A `showWhen`/`notShowWhen` category list, keeping "not declared" (nil) apart from
    /// an empty list: Venera shows an empty `showWhen` for no category at all.
    private static func categoryList(_ value: Any?) -> [String]? {
        guard let value, !(value is NSNull) else { return nil }
        return MangaValue.strings(value)
    }
    /// A multi-select default as scripts write it: a list of values, one value, or a JSON array string.
    private static func defaultValues(_ value: Any?) -> [String] {
        if let text = value as? String { return text.hasPrefix("[") ? Option.decodeMulti(text) : [text] }
        return MangaValue.strings(value)
    }
}

/// Loose readers for what scripts return: numbers as text, Maps as {"__map": [[k, v]]}.
enum MangaValue {
    static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            let double = number.doubleValue
            return double.rounded() == double && abs(double) < 1e15 ? String(Int64(double)) : String(double)
        default: return nil
        }
    }
    static func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue ?? string(value).flatMap { Int($0) } }
    static func double(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue ?? string(value).flatMap { Double($0) } }
    static func strings(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap { string($0) } }
        if let text = value as? String, !text.isEmpty { return [text] }
        return []
    }
    static func isMap(_ value: Any?) -> Bool {
        guard let item = value as? [String: Any] else { return false }
        return true && (item["__bytes"] == nil)
    }
    /// The entries of a Map or a plain object, in order.
    static func pairs(_ value: Any?) -> [(String, Any)] {
        guard let item = value as? [String: Any] else { return [] }
        if let entries = item["__map"] as? [[Any]] {
            return entries.compactMap { pair in pair.count == 2 ? string(pair[0]).map { ($0, pair[1]) } : nil }
        }
        if let keys = item["__keys"] as? [String] { return keys.compactMap { key in item[key].map { (key, $0) } } }
        return item.keys.filter { $0 != "__keys" }.sorted { a, b in
            if let x = Int(a), let y = Int(b) { return x < y }
            return a < b
        }.map { ($0, item[$0]!) }
    }
}
