import Foundation

/// A Tachiyomi/Mihon extension source read as a comic source: the Java host answers the
/// `tachiyomi` calls (`TachiyomiHost`) with JSON, and this maps it onto the comic models the
/// reader already shows for Venera scripts. The extension's own filters become the search and
/// category options, its preferences become the source settings, and its image headers are
/// asked per address (`hasImageConfig`/`hasThumbnailConfig`), as a Venera source's are.
enum TachiyomiSource {
    /// One source inside an extension, as the host's `info` call describes it. A comic's and a
    /// chapter's identity is its address, with the source's memo JSON after a newline when it
    /// keeps one, so `details` and `pages` can hand both back exactly.
    struct Info: Sendable {
        var id: String
        var name: String
        var lang: String
        var baseUrl: String
        var packageName: String
        var supportsLatest: Bool
        var filters: [Filter]
        var settings: [Setting]
        /// The installed source's key: one entry per source, an extension may hold several.
        var key: String { packageName + "#" + id }
    }

    /// One of the source's search filters, flattened by the host: a group keeps its children as
    /// `choices` (their values are child indexes) and names their kind in `childType`.
    struct Filter: Sendable {
        var type: String
        var label: String
        var choices: [(value: String, text: String)]
        var childType: String
        /// The state the source starts in, as the search call takes it back: a choice value, a
        /// text filter's text, or a group's picked child indexes as a JSON array string.
        var fallback: String

        /// Whether the reader can show it as an option row. A text filter has no menu to pick
        /// from, so it keeps its starting state and is not shown.
        var shown: Bool {
            switch type {
            case "select", "sort", "checkbox", "tristate": return !choices.isEmpty
            case "group": return childType != "text" && !choices.isEmpty
            default: return false
            }
        }

        var option: MangaSourceInfo.Option {
            if type == "group", childType == "checkbox" || childType == "tristate" {
                return MangaSourceInfo.Option(type: "multi-select", label: label, choices: choices,
                                              defaultValue: nil,
                                              defaultValues: MangaSourceInfo.Option.decodeMulti(fallback))
            }
            return MangaSourceInfo.Option(type: "select", label: label, choices: choices,
                                          defaultValue: fallback.isEmpty ? nil : fallback)
        }
    }

    /// One of the source's preferences, as the host lists it (`switch`, `select`, `multi` or
    /// `text`); the settings page writes it back through the `preferences` call.
    struct Setting: Sendable {
        var key: String
        var title: String
        var type: String
        var options: [(value: String, text: String)]
        var fallback: String

        var setting: MangaSourceInfo.Setting {
            switch type {
            case "switch":
                return MangaSourceInfo.Setting(key: key, title: title, type: "switch", options: [],
                                               optionTexts: [], defaultValue: fallback)
            case "select":
                return MangaSourceInfo.Setting(key: key, title: title, type: "select",
                                               options: options.map(\.value), optionTexts: options.map(\.text),
                                               defaultValue: fallback)
            default:
                // A multi-choice preference is edited as its JSON array of values; there is no
                // multi-select row on the settings page.
                return MangaSourceInfo.Setting(key: key, title: title, type: "input", options: [],
                                               optionTexts: [], defaultValue: fallback)
            }
        }
    }

    /// The sources an extension holds, from an `info` call with no source named.
    static func infos(_ value: [String: Any]) -> [Info] {
        (value["sources"] as? [[String: Any]] ?? []).compactMap { info($0) }
    }

    static func info(_ value: [String: Any]) -> Info? {
        guard let id = MangaValue.string(value["id"]), !id.isEmpty,
              let packageName = MangaValue.string(value["packageName"]), !packageName.isEmpty,
              !packageName.contains("/") else { return nil }
        let filters = (value["filters"] as? [[String: Any]] ?? []).map { filter in
            Filter(type: MangaValue.string(filter["type"]) ?? "select",
                   label: MangaValue.string(filter["label"]) ?? "",
                   choices: (filter["choices"] as? [[String: Any]] ?? []).compactMap { choice in
                       MangaValue.string(choice["value"]).map { (value: $0, text: MangaValue.string(choice["text"]) ?? $0) }
                   },
                   childType: MangaValue.string(filter["childType"]) ?? "",
                   fallback: MangaValue.string(filter["default"]) ?? "")
        }
        let settings = (value["settings"] as? [[String: Any]] ?? []).compactMap { setting -> Setting? in
            guard let key = MangaValue.string(setting["key"]), !key.isEmpty else { return nil }
            return Setting(key: key, title: MangaValue.string(setting["title"]) ?? key,
                           type: MangaValue.string(setting["type"]) ?? "text",
                           options: (setting["options"] as? [[String: Any]] ?? []).compactMap { option in
                               MangaValue.string(option["value"]).map { (value: $0, text: MangaValue.string(option["text"]) ?? $0) }
                           },
                           fallback: MangaValue.string(setting["default"]) ?? "")
        }
        return Info(id: id, name: MangaValue.string(value["name"]) ?? id,
                    lang: MangaValue.string(value["lang"]) ?? "",
                    baseUrl: MangaValue.string(value["baseUrl"]) ?? "",
                    packageName: packageName,
                    supportsLatest: value["supportsLatest"] as? Bool ?? false,
                    filters: filters, settings: settings)
    }

    /// What the reader shows for the source: Popular (and Latest, when the source has one) as
    /// explore pages and as the category list, the filters as both option lists, and the
    /// preferences as settings. Image headers are always asked: an extension's pages and
    /// covers commonly need its Referer.
    static func sourceInfo(_ info: Info, key: String, version: String) -> MangaSourceInfo {
        var kinds = [(value: "popular", text: L10n.text("Popular"))]
        if info.supportsLatest { kinds.append((value: "latest", text: L10n.text("Latest"))) }
        let options = info.filters.filter(\.shown).map(\.option)
        return MangaSourceInfo(
            name: info.name, key: key, version: version,
            explore: kinds.map { MangaSourceInfo.ExplorePage(title: $0.text, type: "singlePage", paged: true) },
            categoryTitle: nil,
            categoryParts: [MangaSourceInfo.CategoryPart(name: "", itemType: "category",
                                                         categories: kinds.map(\.text),
                                                         params: kinds.map { Optional($0.value) })],
            categoryOptions: options, hasCategoryComics: true, canSearch: true, searchOptions: options,
            settings: info.settings.map(\.setting),
            hasImageConfig: true, hasThumbnailConfig: true)
    }

    /// The `filters` parameter of a search call: one state per filter, in the host's order.
    /// `picks` are the reader's option rows (only the shown filters, in order); a filter the
    /// reader never showed, or a pick left unset, keeps the state the source starts in.
    static func filterStates(_ info: Info, picks: [String?]) -> String {
        var states = info.filters.map(\.fallback)
        var row = 0
        for (index, filter) in info.filters.enumerated() where filter.shown {
            if picks.indices.contains(row), let pick = picks[row] { states[index] = pick }
            row += 1
        }
        let data = (try? JSONSerialization.data(withJSONObject: states)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether the picks are all the state the source starts in, so a category is its plain
    /// Popular or Latest list rather than a filtered search.
    static func isDefault(_ info: Info, picks: [String]) -> Bool {
        let shown = info.filters.filter(\.shown)
        guard picks.count == shown.count else { return picks.isEmpty }
        return zip(shown, picks).allSatisfy { filter, pick in
            filter.option.defaultOptionValue == pick || filter.fallback == pick
        }
    }

    /// A comic or chapter identity: its address, and the source's memo after a newline.
    static func identity(url: String, memo: String) -> String {
        memo.isEmpty ? url : url + "\n" + memo
    }
    static func identityParts(_ id: String) -> (url: String, memo: String) {
        guard let split = id.firstIndex(of: "\n") else { return (id, "") }
        return (String(id[..<split]), String(id[id.index(after: split)...]))
    }

    static func comics(_ value: Any?, source: String) -> [MangaComic] {
        var seen = Set<String>()
        return (value as? [[String: Any]] ?? []).compactMap { item in
            let url = MangaValue.string(item["url"]) ?? MangaValue.string(item["id"]) ?? ""
            guard !url.isEmpty else { return nil }
            let id = identity(url: url, memo: MangaValue.string(item["memo"]) ?? "")
            guard seen.insert(id).inserted else { return nil }
            return MangaComic(id: id, sourceKey: source, title: MangaValue.string(item["title"]) ?? "",
                              subtitle: MangaValue.string(item["subtitle"]) ?? "",
                              cover: MangaValue.string(item["cover"]) ?? "",
                              description: MangaValue.string(item["description"]) ?? "")
        }
    }

    /// A paged list answer (`hasNext` beside the comics) as a comic page.
    static func page(_ value: [String: Any], source: String, requested: Int) -> MangaPage {
        let comics = comics(value["comics"], source: source)
        let more = value["hasNext"] as? Bool ?? false
        return MangaPage(comics: comics, next: more && !comics.isEmpty ? .page(requested + 1) : nil)
    }

    /// A comic's details and chapters. Chapters arrive in the source's order, which is newest
    /// first in Tachiyomi; the reader reads a chapter list oldest first, so it is turned
    /// around. A comic with no chapters is a one-shot, read with no chapter.
    static func details(_ value: [String: Any], id: String, source: String) throws -> MangaDetails {
        guard let item = value["comic"] as? [String: Any] else {
            throw TVError.unsupported(L10n.text("The source returned no details for this comic."))
        }
        var tags: [(name: String, values: [String])] = []
        let genre = MangaValue.strings(value["genre"]).filter { !$0.isEmpty }
        if !genre.isEmpty { tags.append((name: L10n.text("Genre"), values: genre)) }
        let author = MangaValue.string(value["author"]) ?? ""
        if !author.isEmpty { tags.append((name: L10n.text("Author"), values: [author])) }
        let artist = MangaValue.string(value["artist"]) ?? ""
        if !artist.isEmpty, artist != author { tags.append((name: L10n.text("Artist"), values: [artist])) }
        let status = MangaValue.string(value["status"]) ?? ""
        if !status.isEmpty { tags.append((name: L10n.text("Status"), values: [status])) }
        let url = MangaValue.string(item["url"]) ?? MangaValue.string(item["id"]) ?? identityParts(id).url
        let comic = MangaComic(id: identity(url: url, memo: MangaValue.string(item["memo"]) ?? identityParts(id).memo),
                               sourceKey: source, title: MangaValue.string(item["title"]) ?? "",
                               subtitle: MangaValue.string(item["subtitle"]) ?? "",
                               cover: MangaValue.string(value["cover"]) ?? MangaValue.string(item["cover"]) ?? "",
                               tags: genre, description: MangaValue.string(value["description"]) ?? "")
        var dates: [String: Date] = [:]
        let chapters = (value["chapters"] as? [[String: Any]] ?? []).compactMap { chapter -> MangaChapter? in
            let chapterURL = MangaValue.string(chapter["url"]) ?? MangaValue.string(chapter["id"]) ?? ""
            guard !chapterURL.isEmpty else { return nil }
            let name = MangaValue.string(chapter["name"]) ?? ""
            let number = MangaValue.double(chapter["number"])
            let title = !name.isEmpty ? name
                : number.map { $0.rounded() == $0 ? L10n.text("Chapter %lld", Int64($0)) : L10n.text("Chapter %@", String($0)) } ?? chapterURL
            let scanlator = MangaValue.string(chapter["scanlator"]) ?? ""
            let id = identity(url: chapterURL, memo: MangaValue.string(chapter["memo"]) ?? "")
            // `date_upload` in milliseconds; 0 when the extension doesn't know.
            if let millis = MangaValue.double(chapter["date"]), millis > 0 { dates[id] = Date(timeIntervalSince1970: millis / 1000) }
            return MangaChapter(id: id, title: scanlator.isEmpty ? title : title + " · " + scanlator)
        }
        let groups = chapters.isEmpty ? [] : [MangaChapterGroup(title: "", chapters: Array(chapters.reversed()))]
        // Extensions send no update time of their own: the newest chapter's upload day stands for it.
        let updated = MangaValue.string(value["updateTime"]).flatMap { $0.isEmpty ? nil : $0 }
            ?? dates.values.max().map(MangaDetails.dayText) ?? ""
        var details = MangaDetails(comic: comic, tags: tags, groups: groups, updateTime: updated,
                                   uploader: author, url: MangaValue.string(value["url"]) ?? "")
        details.chapterDates = dates
        return details
    }

    /// A chapter's page image addresses. A page the source has not resolved yet answers its
    /// page address in `url` and no `imageUrl`; that address is not an image. Dropping such a
    /// page silently would shift every later page number (and the reading progress kept by
    /// page), and the shortened list would then be kept for 30 minutes, so an unresolved page
    /// fails the chapter instead: the reader shows why, and a retry asks the source again.
    static func pages(_ value: [String: Any]) throws -> [String] {
        let pages = value["pages"] as? [[String: Any]] ?? []
        let images = pages.map { MangaValue.string($0["imageUrl"]) ?? "" }
        let unresolved = images.filter(\.isEmpty).count
        guard unresolved == 0 else {
            throw TVError.unsupported(L10n.text("The source left %lld of %lld pages unresolved. Try again.", Int64(unresolved), Int64(pages.count)))
        }
        return images
    }

    /// The headers the source asks for an image address.
    static func headers(_ value: [String: Any]) -> [String: String] {
        (value["headers"] as? [String: Any] ?? [:]).compactMapValues { MangaValue.string($0) }
    }
}
