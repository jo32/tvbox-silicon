import Foundation

/// A TVBox Python spider read as a comic source (#7055, #7009): the spider keeps answering the
/// TVBox calls it already knows (`homeContent`, `categoryContent`, `searchContent`,
/// `detailContent`, `playerContent`) and this maps its `vod_*` answers onto the comic models
/// the reader already shows for Venera scripts. Nothing in the spider changes: a comic spider
/// is the one whose episodes are chapters and whose `playerContent` answers the chapter's page
/// images (`pics`, a `pics://a&&b` address, or a single image address). Cover and page
/// addresses are handed to the image loader as they come, so a spider's loopback proxy
/// addresses (`self.proxyUrl(...)`, answered by its `proxy(params)`) load like any other image.
enum ComicPythonSource {
    /// Whether a script is a Python spider rather than a Venera script: its address says so,
    /// or its text does. A Venera script is JavaScript and never declares a Python `Spider`.
    static func isPython(code: String, origin: URL?) -> Bool {
        if origin?.pathExtension.lowercased() == "py" { return true }
        if origin?.pathExtension.lowercased() == "js" { return false }
        return code.contains("class Spider") || code.contains("base.spider")
            || code.contains("def homeContent") || code.contains("def categoryContent")
    }

    /// What a Python spider is installed as. Spiders do not describe themselves the way a
    /// Venera script does, so the name is the literal its `getName` returns when it has one,
    /// else the file it came from; the key is that name reduced to a file name, else a digest
    /// of the script, so reinstalling the same spider replaces it under the same key.
    static func identity(code: String, origin: URL?) -> (key: String, name: String) {
        let declared = declaredName(code)
        let file = origin.map { $0.deletingPathExtension().lastPathComponent }
        let named = declared ?? file.flatMap { $0.isEmpty ? nil : $0 }
        // Only a real name makes the key: every unnamed spider keyed "Python" would replace the one before it.
        let cleaned = String((named ?? "").unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_"
        })
        guard let named else {
            return ("py_" + String(PluginChecksum.sha256(Data(code.utf8)).prefix(16)), "Python")
        }
        // Reducing a name to ASCII is lossy: "SM涩漫" and "SM漫画" both clean to "SM", and the
        // second install silently replaced the first under that key, while a name with no
        // ASCII at all fell back to a digest of the script, so every new version installed
        // as a different source and its favorites pointed at the old one. A lossy name
        // therefore carries a digest of the whole name: distinct names stay distinct, and
        // the key survives a new version of the script as long as the name does. A name
        // that is already a plain file name keeps it as its key, as before.
        guard cleaned != named else { return (cleaned, named) }
        let digest = String(PluginChecksum.sha256(Data((named as NSString).precomposedStringWithCanonicalMapping.utf8)).prefix(16))
        let prefix = cleaned.isEmpty ? "py" : String(cleaned.prefix(32))
        return (prefix + "_" + digest, named)
    }

    /// Whether `key` is the one a spider named `name` was installed under before a lossy name carried its digest: a new
    /// version of an installed source goes on under it, so its favorites keep pointing at it.
    static func isEarlierKey(_ key: String, of name: String) -> Bool {
        let cleaned = String(name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_" })
        return cleaned.isEmpty ? key.hasPrefix("py_") : key == cleaned
    }

    /// The string literal a spider's `getName` returns, when it returns one outright.
    private static func declaredName(_ code: String) -> String? {
        guard let start = code.range(of: "def getName") else { return nil }
        let tail = code[start.upperBound...].prefix(400)
        guard let quote = tail.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
        let mark = tail[quote]
        let rest = tail[tail.index(after: quote)...]
        guard let end = rest.firstIndex(of: mark) else { return nil }
        let name = String(rest[..<end]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// What the source offers, from `homeContent`: its classes are the categories (their ids
    /// ride as the category params), its filters are the category options, and the home list
    /// the host merged in is the one explore page. `filterKeys` names, per category id, the
    /// option at each position that category shows, so a category call can hand its picks
    /// back as the spider's `extend` dict.
    struct Category: Sendable {
        var id: String
        var name: String
    }

    struct Home: Sendable {
        var info: MangaSourceInfo
        var filterKeys: [String: [String]]
        var categories: [Category]
        var comics: [MangaComic]
        /// Why the home list is empty, when the spider or its site said (`msg` beside the
        /// categories): the explore page shows it instead of an unexplained empty grid.
        var message: String = ""
    }

    static func home(_ value: [String: Any], key: String, name: String) -> Home {
        var categories: [Category] = []
        for item in value["class"] as? [[String: Any]] ?? [] {
            guard let id = MangaValue.string(item["type_id"]), !id.isEmpty else { continue }
            categories.append(Category(id: id, name: MangaValue.string(item["type_name"]) ?? id))
        }
        // Filters are per category in TVBox (`filters[type_id]`): a group, choices included,
        // belongs only to the category that declared it. Each group therefore becomes its
        // own option limited to that category (`showWhen`, as Venera options declare it), and
        // `filterKeys` keeps that category's keys in the order its visible options hand their
        // picks back. Unioning groups by key across categories showed every category the
        // others' filters and sent foreign keys and values in `extend`.
        let filters = value["filters"] as? [String: Any] ?? [:]
        var options: [MangaSourceInfo.Option] = []
        var filterKeys: [String: [String]] = [:]
        for category in categories {
            var keys: [String] = []
            var seen: [String: Int] = [:]
            for group in filters[category.id] as? [[String: Any]] ?? [] {
                guard let filterKey = MangaValue.string(group["key"]), !filterKey.isEmpty else { continue }
                var choices: [(value: String, text: String)] = []
                for choice in group["value"] as? [[String: Any]] ?? [] {
                    guard let choiceValue = MangaValue.string(choice["v"]) else { continue }
                    if !choices.contains(where: { $0.value == choiceValue }) {
                        choices.append((choiceValue, MangaValue.string(choice["n"]) ?? choiceValue))
                    }
                }
                guard !choices.isEmpty else { continue }
                if let index = seen[filterKey] {
                    // One category declaring a key twice: its choices join the first group,
                    // so the category still shows and sends that key once.
                    for choice in choices where !options[index].choices.contains(where: { $0.value == choice.value }) {
                        options[index].choices.append(choice)
                    }
                    continue
                }
                seen[filterKey] = options.count
                keys.append(filterKey)
                options.append(MangaSourceInfo.Option(type: "select",
                                                      label: MangaValue.string(group["name"]) ?? filterKey,
                                                      choices: choices,
                                                      defaultValue: MangaValue.string(group["init"]),
                                                      showWhen: [category.name]))
            }
            // A repeated type_id declares the same filters; the first key list stands, so
            // the keys stay position for position with either entry's visible options.
            if filterKeys[category.id] == nil { filterKeys[category.id] = keys }
        }
        let info = MangaSourceInfo(
            name: name, key: key, version: "",
            explore: [MangaSourceInfo.ExplorePage(title: name, type: "singlePage", paged: false)],
            categoryTitle: nil,
            categoryParts: categories.isEmpty ? [] : [MangaSourceInfo.CategoryPart(
                name: "", itemType: "category", categories: categories.map(\.name),
                params: categories.map { Optional($0.id) })],
            categoryOptions: options, hasCategoryComics: !categories.isEmpty, canSearch: true)
        return Home(info: info, filterKeys: filterKeys, categories: categories,
                    comics: comics(value["list"], source: key),
                    message: Diagnostics.redact(MangaValue.string(value["comicFailure"] ?? value["msg"]) ?? ""))
    }

    /// The `extend` dict for a category call: the reader's positional picks under their
    /// filter keys, a pick the viewer never made left to the spider's own default.
    static func extend(options: [String], filterKeys: [String]) -> [String: String] {
        var extend: [String: String] = [:]
        for (index, filterKey) in filterKeys.enumerated() where options.indices.contains(index) {
            if !options[index].isEmpty { extend[filterKey] = options[index] }
        }
        return extend
    }

    /// A `vod_*` list as comics: remarks are the subtitle a Venera comic shows under its title.
    static func comics(_ value: Any?, source: String) -> [MangaComic] {
        var seen = Set<String>()
        return (value as? [[String: Any]] ?? []).compactMap { item in
            guard let id = MangaValue.string(item["vod_id"]), !id.isEmpty, seen.insert(id).inserted else { return nil }
            return MangaComic(id: id, sourceKey: source, title: MangaValue.string(item["vod_name"]) ?? "",
                              subtitle: MangaValue.string(item["vod_remarks"]) ?? "",
                              cover: MangaValue.string(item["vod_pic"]) ?? "",
                              description: MangaValue.string(item["vod_content"]) ?? "")
        }
    }

    /// A paged `vod_*` answer (`page`/`pagecount` beside the list) as a comic page.
    static func page(_ value: [String: Any], source: String, requested: Int) -> MangaPage {
        let comics = comics(value["list"], source: source)
        let page = MangaValue.int(value["page"]) ?? requested
        let pageCount = MangaValue.int(value["pagecount"])
        let more = pageCount.map { page < $0 } ?? !comics.isEmpty
        return MangaPage(comics: comics, next: more && !comics.isEmpty ? .page(page + 1) : nil)
    }

    /// A chapter's identity inside a comic: the play line it came from and the episode value
    /// the spider expects back, so `pages` can answer `playerContent(flag, value, [])` exactly.
    static func chapterID(flag: String, value: String) -> String { flag + "\n" + value }
    static func chapterParts(_ id: String) -> (flag: String, value: String) {
        guard let split = id.firstIndex(of: "\n") else { return ("", id) }
        return (String(id[..<split]), String(id[id.index(after: split)...]))
    }

    /// The tags in a `type_name`: spiders join several with 、 or commas (SM涩漫18 does), and each
    /// tag is its own capsule whose tap searches that tag, so the joined string must not stay one
    /// value. Trimmed, empties and repeats dropped, order kept, capped so a runaway field cannot
    /// flood the detail page; a single tag comes back as itself.
    static func tagValues(_ text: String) -> [String] {
        var seen = Set<String>(), values: [String] = []
        for part in text.split(whereSeparator: { ",，、|｜;；\n".contains($0) }) {
            let value = part.trimmingCharacters(in: .whitespaces)
            if !value.isEmpty, seen.insert(value).inserted { values.append(value) }
            if values.count == 32 { break }
        }
        return values
    }

    /// A `detailContent` answer's first vod as comic details: each play line is a chapter
    /// group, each `name$value` episode a chapter. A vod with no episodes is a one-shot,
    /// which the reader opens with no chapter and `pages` answers from the comic's own id.
    static func details(_ value: [String: Any], id: String, source: String) throws -> MangaDetails {
        guard let vod = (value["list"] as? [[String: Any]])?.first else {
            throw TVError.unsupported(L10n.text("The source returned no details for this comic."))
        }
        var tags: [(name: String, values: [String])] = []
        if let type = MangaValue.string(vod["type_name"]) {
            let values = tagValues(type)
            if !values.isEmpty { tags.append((name: L10n.text("Category"), values: values)) }
        }
        if let year = MangaValue.string(vod["vod_year"]), !year.isEmpty {
            tags.append((name: L10n.text("Year"), values: [year]))
        }
        let comic = MangaComic(id: MangaValue.string(vod["vod_id"]) ?? id, sourceKey: source,
                               title: MangaValue.string(vod["vod_name"]) ?? "",
                               subtitle: MangaValue.string(vod["vod_remarks"]) ?? "",
                               cover: MangaValue.string(vod["vod_pic"]) ?? "",
                               tags: tags.flatMap(\.values),
                               description: MangaValue.string(vod["vod_content"]) ?? "")
        let lines = (MangaValue.string(vod["vod_play_from"]) ?? "").components(separatedBy: "$$$")
        let urls = (MangaValue.string(vod["vod_play_url"]) ?? "").components(separatedBy: "$$$")
        var groups: [MangaChapterGroup] = []
        for (index, line) in urls.enumerated() {
            let flag = lines.indices.contains(index) ? lines[index] : ""
            let chapters = line.components(separatedBy: "#").compactMap { episode -> MangaChapter? in
                guard !episode.isEmpty else { return nil }
                let parts = episode.split(separator: "$", maxSplits: 1).map(String.init)
                let value = parts.count > 1 ? parts[1] : parts[0]
                guard !value.isEmpty else { return nil }
                return MangaChapter(id: chapterID(flag: flag, value: value),
                                    title: parts.count > 1 && !parts[0].isEmpty ? parts[0] : value)
            }
            if !chapters.isEmpty {
                groups.append(MangaChapterGroup(title: lines.count > 1 ? flag : "", chapters: chapters))
            }
        }
        return MangaDetails(comic: comic, tags: tags, groups: groups,
                            updateTime: MangaValue.string(vod["vod_time"]) ?? "")
    }

    /// A `playerContent` answer's page images: its `pics` list, a `pics://a&&b` address, or
    /// the single image address in `url`. The answer's `header` is kept beside each image
    /// it came with, so the loader sends it for that page and no other: a spider whose
    /// pages answer 403 without a Referer no longer has to serve them through its proxy.
    static func pics(_ value: [String: Any]) -> [String] {
        let listed = MangaValue.strings(value["pics"]).filter { !$0.isEmpty }
        let images: [String]
        if !listed.isEmpty {
            images = listed
        } else if let url = MangaValue.string(value["url"]), !url.isEmpty {
            images = url.hasPrefix("pics://")
                ? url.dropFirst("pics://".count).components(separatedBy: "&&").filter { !$0.isEmpty }
                : [url]
        } else {
            images = []
        }
        PageHeaders.shared.keep(pageHeaders(value), for: images)
        return images
    }

    /// The headers a `playerContent` answer carries for its pages, as a dict or as the
    /// JSON text TVBox players also accept. Only the fields a page load may repeat are
    /// kept: a cookie or authorization the spider names is not forwarded, because the
    /// image session cannot strip it when a redirect crosses to another host, and a
    /// credential must only ever reach the host it was meant for. A spider that needs
    /// those on its pages still serves them through its proxy.
    static func pageHeaders(_ value: [String: Any]) -> [String: String] {
        let raw: [String: Any]
        if let fields = value["header"] as? [String: Any] {
            raw = fields
        } else if let text = MangaValue.string(value["header"]), let data = text.data(using: .utf8),
                  let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            raw = fields
        } else {
            return [:]
        }
        let allowed: Set<String> = ["referer", "user-agent", "origin", "accept", "accept-language"]
        var headers: [String: String] = [:]
        for (field, item) in raw {
            guard allowed.contains(field.lowercased()), let text = MangaValue.string(item),
                  !text.isEmpty, text.count <= 4096,
                  !(field + text).contains(where: \.isNewline) else { continue }
            headers[field] = text
        }
        return headers
    }

    /// The headers kept for one page image, if its chapter's answer carried any.
    static func headers(forPage url: String) -> [String: String] {
        PageHeaders.shared.headers(for: url)
    }

    /// Page headers by image address, never by host: two chapters on one host can need
    /// different Referers, and one chapter's must not ride on another's pages. An answer
    /// with no header clears what an earlier answer kept for the same image. Bounded and
    /// short-lived, like the page lists themselves (30 minutes).
    final class PageHeaders: @unchecked Sendable {
        static let shared = PageHeaders()
        private let lock = NSLock()
        private var kept: [String: (date: Date, headers: [String: String])] = [:]
        private var order: [String] = []

        func keep(_ headers: [String: String], for images: [String]) {
            lock.withLock {
                for image in images {
                    if kept.removeValue(forKey: image) != nil { order.removeAll { $0 == image } }
                    guard !headers.isEmpty else { continue }
                    kept[image] = (Date(), headers)
                    order.append(image)
                }
                while order.count > 1024 {
                    kept.removeValue(forKey: order.removeFirst())
                }
            }
        }

        func headers(for image: String) -> [String: String] {
            lock.withLock {
                guard let entry = kept[image] else { return [:] }
                guard Date().timeIntervalSince(entry.date) < 30 * 60 else {
                    kept.removeValue(forKey: image)
                    order.removeAll { $0 == image }
                    return [:]
                }
                return entry.headers
            }
        }
    }
}
