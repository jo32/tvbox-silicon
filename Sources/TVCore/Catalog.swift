import Foundation

public struct Category: Identifiable, Sendable, Codable {
    public let id: String
    public let name: String
    /// The source's filters for this category (TVBox `filters`), such as 类型, 地区 or 年份, in its order.
    public let filters: [CategoryFilter]
    /// The shape the source gives this category's covers, width over height (TVBox `style`, CatPaw `ratio`); nil when
    /// it gives none (#3622).
    public let coverRatio: Double?
    public init(id: String, name: String, filters: [CategoryFilter] = [], coverRatio: Double? = nil) {
        self.id = id; self.name = name; self.filters = filters; self.coverRatio = coverRatio
    }
}

extension Category {
    /// The source's own recommendations category: a TVBox source lists "推荐" among its categories, and the app
    /// shows the home's recommendations under a chip of its own, so the source's copy would be a second chip with
    /// the same name (#2209).
    public var isRecommendations: Bool {
        name == "推荐" || name == L10n.text("Recommendations")
    }
}

/// One of a category's filters: a group of values (TVBox `{key, name, init, value: [{n, v}]}`) of which the chosen one
/// goes to the source's category request in `extend`, under `key`.
public struct CategoryFilter: Identifiable, Hashable, Sendable, Codable {
    public struct Option: Hashable, Sendable, Codable {
        public let name: String
        public let value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
    }
    public let key: String
    public let name: String
    public let options: [Option]
    /// The value chosen before the viewer picks one: the source's `init`, else its first option's.
    public let initial: String
    public var id: String { key }

    public init(key: String, name: String, options: [Option], initial: String? = nil) {
        self.key = key; self.name = name; self.options = options
        self.initial = initial ?? options.first?.value ?? ""
    }

    init?(json: [String: JSONValue]) {
        guard let key = json["key"]?.string, !key.isEmpty else { return nil }
        var seen = Set<String>()
        let options = (json["value"]?.array ?? []).compactMap { entry -> Option? in
            guard let fields = entry.object, let value = fields["v"]?.string ?? fields["value"]?.string else { return nil }
            let name = (fields["n"]?.string ?? fields["name"]?.string).map(HTMLText.name) ?? value
            return seen.insert(value).inserted ? Option(name: name.isEmpty ? value : name, value: value) : nil
        }
        guard options.count > 1 else { return nil }
        let name = json["name"]?.string.map(HTMLText.name) ?? key
        let initial = json["init"]?.string
        // Some sources (CatPaw's 玩偶) list only real values and let the filter's own name (全部剧情, 全部地区) stand for
        // "all". Opening on the first value then narrowed every page to 喜剧 + 中国大陆 + 2026 + A and showed nothing. As
        // in other TVBox clients, a filter without `init` sends nothing until the viewer picks; the empty choice is
        // offered under the filter's name.
        if initial == nil, !options.contains(where: { $0.value.isEmpty }) {
            self.init(key: key, name: name, options: [Option(name: name, value: "")] + options, initial: "")
        } else {
            self.init(key: key, name: name, options: options, initial: initial)
        }
    }

    /// A home answer's `filters`: an object of category id to filter list, sometimes sent as JSON text.
    static func all(_ value: JSONValue?) -> [String: [CategoryFilter]] {
        var value = value
        if let text = value?.string, let data = text.data(using: .utf8) { value = try? JSONDecoder().decode(JSONValue.self, from: data) }
        return (value?.object ?? [:]).compactMapValues { list in
            let filters = group(list)
            return filters.isEmpty ? nil : filters
        }
    }

    /// One list of filters: a category's, or a home answer's `searchFilters`.
    static func group(_ value: JSONValue?) -> [CategoryFilter] {
        (value?.array ?? []).compactMap { $0.object.flatMap(CategoryFilter.init(json:)) }
    }

    /// The choices a category opens with: each filter's initial value, as other TVBox clients send them.
    public static func initialChoices(_ filters: [CategoryFilter]) -> [String: String] {
        Dictionary(filters.map { ($0.key, $0.initial) }, uniquingKeysWith: { first, _ in first })
    }

    /// Past this many choices a filter gets a search box (#11007, item 5): a source browsing by performer,
    /// studio or tag can offer 400 choices, and scrolling a menu for one name is the hard part. The Mac
    /// panel already starts scrolling past 30, so the same line decides here.
    public static let searchableOptionCount = 30
    public var isSearchable: Bool { options.count > Self.searchableOptionCount }

    /// The choices whose name contains `query`, in the source's order; a blank query keeps them all.
    /// Case and accents don't matter, so "sato" finds "Satō" while a half-typed name narrows the list.
    public func matchingOptions(query: String) -> [Option] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return options }
        return options.filter { $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

/// The last filter choices picked in a category (#10339), kept per source and category so the bar can offer
/// them back in one tap instead of picking 类型, 地区 and 年份 again every visit. A category still opens on
/// its initial choices; nothing is applied until the viewer asks. Resetting doesn't erase the memory.
public enum CategoryFilterMemory {
    public static let key = "categoryFilters.lastUsed"
    /// Categories remembered; beyond this the ones picked longest ago go, so the store stays small.
    static let limit = 100

    /// `choices` kept to what `filters` still offer, over their initial values.
    public static func validated(_ choices: [String: String], for filters: [CategoryFilter]) -> [String: String] {
        var result = CategoryFilter.initialChoices(filters)
        for filter in filters {
            if let value = choices[filter.key], filter.options.contains(where: { $0.value == value }) {
                result[filter.key] = value
            }
        }
        return result
    }

    /// Remembers a picked set, unless it is the initial one.
    public static func save(_ choices: [String: String], for filters: [CategoryFilter], scope: String,
                            defaults: UserDefaults = .standard) {
        let kept = validated(choices, for: filters)
        guard kept != CategoryFilter.initialChoices(filters) else { return }
        var all = load(defaults).filter { $0.scope != scope }
        all.append(Saved(scope: scope, choices: kept))
        all.removeFirst(max(0, all.count - limit))
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
    }

    /// The remembered set for a category, validated against what it offers now; nil when there is none or
    /// it no longer differs from the initial choices.
    public static func last(for filters: [CategoryFilter], scope: String,
                            defaults: UserDefaults = .standard) -> [String: String]? {
        guard let saved = load(defaults).last(where: { $0.scope == scope }) else { return nil }
        let kept = validated(saved.choices, for: filters)
        return kept == CategoryFilter.initialChoices(filters) ? nil : kept
    }

    /// Oldest first.
    private struct Saved: Codable {
        let scope: String
        let choices: [String: String]
    }
    private static func load(_ defaults: UserDefaults) -> [Saved] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
    }
}

public struct Episode: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let name: String
    public let address: String
    public let flag: String
    public let videoID: String?
    public init(id: String, name: String, address: String, flag: String, videoID: String? = nil) {
        self.id = id; self.name = name; self.address = address; self.flag = flag; self.videoID = videoID
    }
}
/// A person a source credits for a video (`vod_director`, `vod_actor`). A TVBox credit link
/// (`[a=cr:{"id":"…","name":"…"}/]name[/a]`, FongMi's markup) also names a category of the source that lists their
/// works; the page opens it as a listing, as it opens a drive's folder.
public struct VideoCredit: Hashable, Sendable, Codable {
    public enum Role: String, Hashable, Sendable, Codable { case director, actor }
    public let name: String
    public let role: Role
    /// The category the link opens; nil for a plain name.
    public let category: String?
    public init(name: String, role: Role, category: String? = nil) { self.name = name; self.role = role; self.category = category }

    /// The names in a credit field, in order. Plain names are separated by commas, slashes or 、; a field of Chinese
    /// names may separate them with spaces only.
    static func parse(_ field: String, role: Role) -> [VideoCredit] {
        var credits: [VideoCredit] = [], seen = Set<String>()
        func add(_ name: String, _ category: String?) {
            let name = HTMLText.name(name)
            guard !name.isEmpty, seen.insert(name).inserted else { return }
            credits.append(VideoCredit(name: name, role: role, category: category))
        }
        func plain(_ text: Substring) {
            let text = HTMLText.plain(String(text))
            for part in text.split(whereSeparator: { ",，/、|｜;；\n".contains($0) }) {
                let words = part.split(separator: " ")
                // "张三 李四" lists two people; "Tom Hanks" is one.
                if words.count > 1, !part.contains(where: { $0.isASCII && $0.isLetter }) { words.forEach { add(String($0), nil) } } else { add(String(part), nil) }
            }
        }
        var rest = field[...]
        while let match = rest.firstMatch(of: /\[a=cr:(\{.*?\})\/\](.*?)\[\/a\]/) {
            plain(rest[..<match.range.lowerBound])
            let fields = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(match.1.utf8))) ?? [:]
            let name = String(match.2).isEmpty ? fields["name"]?.string ?? "" : String(match.2)
            add(name, fields["id"]?.string.flatMap { $0.isEmpty ? nil : $0 })
            rest = rest[match.range.upperBound...]
        }
        plain(rest)
        return credits
    }
}

public struct Video: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let name: String
    public let poster: URL?
    public let posterHeaders: [String: String]
    public let year: String?
    public let remarks: String
    public let synopsis: String
    public let episodes: [Episode]
    /// The source's category and genre tags (type_name, vod_class, vod_tag), comma-separated; nil when it gave none.
    public let category: String?
    /// A plugin setting listed among titles (`action`, e.g. FTY's "LoginShow" or "quarkClean"): TVBox runs
    /// `Spider.action` for it instead of opening details, which the plugin can't answer for such an item.
    public let action: String?
    /// Directors, then actors, as the source credits them; nil when it gave none.
    public let credits: [VideoCredit]?
    /// Optional film or TV subject supplied by the source.
    public let doubanID: String?
    /// The source's tag → category-id map (`vod_tag_ids: "羞耻:12,OL:35"`): a detail page's capsule for such a tag
    /// opens the source's own category, which lists the tag's titles in full, instead of a global search (#3645).
    public let tagIDs: [String: String]?
    /// How long it runs, in minutes, when the source says (`vod_duration`, #7409): a trailer and the feature
    /// itself are told apart on the search page without opening either.
    public let durationMinutes: Int?
    public init(id: String, name: String, poster: URL? = nil, posterHeaders: [String: String] = [:], year: String? = nil,
                remarks: String = "", synopsis: String = "", episodes: [Episode] = [], category: String? = nil, action: String? = nil,
                credits: [VideoCredit]? = nil, doubanID: String? = nil, tagIDs: [String: String]? = nil,
                durationMinutes: Int? = nil) {
        self.id = id; self.name = name; self.poster = poster; self.posterHeaders = posterHeaders
        self.year = year; self.remarks = remarks; self.synopsis = synopsis; self.episodes = episodes; self.category = category
        self.action = action; self.credits = credits; self.doubanID = doubanID; self.tagIDs = tagIDs
        self.durationMinutes = durationMinutes
    }
    /// `vod_duration` as minutes: a bare number is minutes, `1:42:10` and `42:10` are clock time, and
    /// `102分钟` / `1小时42分` say it in words. Anything else, and nothing, is nil.
    static func durationMinutes(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        // Past ten hours a bare number is more likely seconds, or no length at all.
        if let minutes = Int(value) { return (1...600).contains(minutes) ? minutes : nil }
        let clock = value.split(separator: ":").map { Int($0) }
        if clock.count == 2 || clock.count == 3, clock.allSatisfy({ $0 != nil }) {
            let parts = clock.compactMap { $0 }
            guard parts.allSatisfy({ (0...600).contains($0) }) else { return nil }
            let minutes = parts.count == 3 ? parts[0] * 60 + parts[1] : parts[0]
            return minutes > 0 ? minutes : nil
        }
        var rest = value, total = 0
        for (unit, scale) in [("小时", 60), ("小時", 60), ("时", 60), ("時", 60), ("h", 60), ("分钟", 1), ("分鐘", 1), ("分", 1), ("min", 1), ("m", 1)] {
            guard let range = rest.range(of: unit) else { continue }
            let head = rest[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            guard let amount = Int(head), (0...600).contains(amount) else { return nil }
            total += amount * scale
            rest = String(rest[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { break }
        }
        return total > 0 && rest.isEmpty ? total : nil
    }
    /// A folder of a drive source (AList, 小雅 and other cloud-drive spiders tag it `vod_tag: "folder"`). As in
    /// TVBox it opens as a listing of its own (the category request with the folder's id), not as details.
    public var isFolder: Bool { category?.split(separator: ",").contains("folder") ?? false }
    /// The source's tags a detail page shows, each once: the listing's, then those only the detail answer has. Many
    /// sources give them only there, and a page opened from history or a favorite may have no others (#4696). Sources
    /// separate them with commas, slashes or 、, and type_name often repeats a vod_class tag. The `folder` marker of a
    /// drive isn't one.
    public func tags(with detail: Video?) -> [String] {
        var seen = Set<String>()
        return [category, detail?.category].compactMap { $0 }
            .flatMap { $0.split(whereSeparator: { ",，/、|".contains($0) }) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "folder" && seen.insert($0).inserted }
    }
    /// Whether this names a title, rather than a list (a folder) or a plugin setting (`action`). An index source's
    /// titles are searched for across sources; its lists and settings open, as TVBox runs `Spider.action` before
    /// anything else (a drive source's 网盘配置 had searched for its own name).
    public var namesTitle: Bool { action == nil && !isFolder }
    /// The title, remarks, synopsis and tags as shown, in the app's script (`ContentText`); the stored
    /// fields stay as the source wrote them.
    public var displayName: String { ContentText.display(name) }
    public var displayRemarks: String { ContentText.display(remarks) }
    public var displaySynopsis: String { ContentText.display(synopsis) }
    public var displayCategory: String? { category.map { ContentText.display($0) } }
    /// The tag → category-id pairs of `vod_tag_ids` ("羞耻:12,OL:35"), half-width or full-width separators; nil
    /// when the source gave none. A site's tags are category ids (tid), not searchable words (#3645).
    static func tagIDs(_ text: String) -> [String: String]? {
        var ids: [String: String] = [:]
        for pair in text.split(whereSeparator: { ",，;；".contains($0) }) {
            let parts = pair.split(maxSplits: 1, whereSeparator: { ":：".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { ids[parts[0]] = parts[1] }
        }
        return ids.isEmpty ? nil : ids
    }
    /// This video with `poster` when it has none of its own. Many sources leave `vod_pic` out of the detail
    /// answer although their list or search answer had it, and history, favorites and Now Playing keep what plays.
    public func keepingPoster(_ poster: URL?, headers: [String: String]? = nil) -> Video {
        guard self.poster == nil, let poster else { return self }
        return Video(id: id, name: name, poster: poster, posterHeaders: headers ?? [:], year: year,
                     remarks: remarks, synopsis: synopsis, episodes: episodes, category: category, action: action,
                     credits: credits, doubanID: doubanID, tagIDs: tagIDs, durationMinutes: durationMinutes)
    }
    /// This video under the ID its page was opened with. A plugin that lists a title as folders (a drive aggregator's
    /// movie, its drives, its shares) answers a share's details with the movie's own `vod_id`, and asking for that ID
    /// again gives the folders, with no episodes. History, resume and favorites keep the ID that asks for these
    /// details again (#6032). The episodes keep theirs, which the source's playback request carries.
    public func opened(as openedID: String) -> Video {
        guard openedID != id, !openedID.isEmpty else { return self }
        return Video(id: openedID, name: name, poster: poster, posterHeaders: posterHeaders, year: year, remarks: remarks,
                     synopsis: synopsis, episodes: episodes, category: category, action: action, credits: credits,
                     doubanID: doubanID, tagIDs: tagIDs, durationMinutes: durationMinutes)
    }
    public init?(json: [String: JSONValue], origin: URL) {
        guard let id = json["vod_id"]?.string, !id.isEmpty else { return nil }
        self.id = id; name = json["vod_name"]?.string.map(HTMLText.name).flatMap { $0.isEmpty ? nil : $0 } ?? id
        year = json["vod_year"]?.string.flatMap { $0.count == 4 && $0.allSatisfy(\.isNumber) ? $0 : nil }
        let artwork = json["vod_pic"]?.string.flatMap { PosterResource(address: $0, origin: origin) }
        poster = artwork?.url; posterHeaders = artwork?.headers ?? [:]
        remarks = HTMLText.plain(json["vod_remarks"]?.string ?? "")
        synopsis = HTMLText.synopsis(json["vod_content"]?.string ?? "")
        var labels = ["type_name", "vod_class", "vod_tag"].compactMap { json[$0]?.string.map(HTMLText.name) }.filter { !$0.isEmpty }
        // CatPaw's sub-list (`cate: {}`): a list inside a category, such as a Douban chart, opened as TVBox opens a
        // `vod_tag: "folder"` (#3739).
        if json["cate"]?.object != nil, !labels.contains("folder") { labels.append("folder") }
        category = labels.isEmpty ? nil : labels.joined(separator: ",")
        action = json["action"]?.string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let credited = VideoCredit.parse(json["vod_director"]?.string ?? "", role: .director) + VideoCredit.parse(json["vod_actor"]?.string ?? "", role: .actor)
        credits = credited.isEmpty ? nil : credited
        doubanID = ["vod_douban_id", "douban_id", "vod_douban_url", "douban_url"].lazy
            .compactMap { json[$0]?.string.flatMap(DoubanRating.subjectID) }.first
        tagIDs = Self.tagIDs(json["vod_tag_ids"]?.string ?? "")
        durationMinutes = Self.durationMinutes(json["vod_duration"]?.string ?? "")
        let flags = (json["vod_play_from"]?.string ?? "").components(separatedBy: "$$$")
        var groups: [[Episode]] = []
        for (groupIndex, group) in (json["vod_play_url"]?.string ?? "").components(separatedBy: "$$$").enumerated() {
            let flag = groupIndex < flags.count ? flags[groupIndex] : ""
            var episodes: [Episode] = []
            for (index, item) in group.components(separatedBy: "#").enumerated() where !item.isEmpty {
                let parts = item.split(separator: "$", maxSplits: 1).map(String.init)
                episodes.append(Episode(id: "\(groupIndex)-\(index)", name: parts.count == 2 ? HTMLText.name(parts[0]) : L10n.text("Play"), address: parts.last ?? item, flag: flag, videoID: id))
            }
            // A line listed in neither direction (E01, E08, …) is put in episode-number order (#7550);
            // ascending and newest-first lines keep the source's order.
            groups.append(EpisodeLabels.inNumberOrder(episodes))
        }
        // Collection APIs often list a web player group (".../share/<id>") before the m3u8 group of the
        // same episodes, so groups of direct media come first and are what playback starts with.
        let playable = groups.map { $0.first.map { CatalogClient.isDirectMedia($0.address) } ?? false }
        self.episodes = groups.indices.sorted { playable[$0] != playable[$1] ? playable[$0] : $0 < $1 }.flatMap { groups[$0] }
    }
}
/// Plugins pass through site HTML, often entity-escaped twice ("&amp;nbsp;"), so decode until stable before stripping tags.
enum HTMLText {
    private static let entity = try! NSRegularExpression(pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});?")
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "lsquo": "\u{2018}", "rsquo": "\u{2019}",
        "hellip": "\u{2026}", "mdash": "\u{2014}", "ndash": "\u{2013}", "middot": "\u{00B7}",
    ]

    static func plain(_ html: String) -> String {
        var text = html
        for _ in 0..<3 {
            let decoded = decodeEntities(text)
            if decoded == text { break }
            text = decoded
        }
        return text
            .replacingOccurrences(of: "<br\\s*/?>|</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[ \\t\u{00A0}\u{3000}]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " *\n\\s*", with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An article body as paragraphs (#6035): block elements end a paragraph, `<br>` ends a line, list items
    /// keep a bullet, and scripts and styles go. Tags are stripped before entities are decoded, so escaped
    /// markup in the text (`&lt;div&gt;` in a code sample) stays text; a body escaped whole, with no real
    /// tags at all, is decoded first so its paragraphs still split.
    static func paragraphs(_ html: String) -> [String] {
        var text = html
        // Only a body escaped whole (escaped closing block tags, no real ones) is decoded first;
        // a lone escaped tag in otherwise plain text is a code sample and stays text.
        if !text.contains("<"),
           ["&lt;/p&gt;", "&lt;/div&gt;", "&lt;/li&gt;", "&lt;br"].contains(where: { text.contains($0) }) {
            for _ in 0..<3 {
                let decoded = decodeEntities(text)
                if decoded == text { break }
                text = decoded
            }
        }
        text = text
            .replacingOccurrences(of: "<(script|style)[^>]*>[\\s\\S]*?</\\1>", with: "",
                                  options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<li[^>]*>", with: "\n\n• ",
                                  options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "</(p|div|li|h[1-6]|blockquote|tr|section|article|header|footer|figure|figcaption|ul|ol|table)>",
                                  with: "\n\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n",
                                  options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for _ in 0..<3 {
            let decoded = decodeEntities(text)
            if decoded == text { break }
            text = decoded
        }
        return text.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n").map {
                $0.replacingOccurrences(of: "[ \\t\u{00A0}\u{3000}]+", with: " ",
                                        options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    /// A synopsis (`vod_content`): `plain`, minus the lines that hold nothing but a 线路 label ("线路1", "播放线路")
    /// or a quality word ("蓝光", "1080P"), which aggregator pages leave behind as layout. Everything else is the
    /// provider's own text and stays as written, links and promotion included: a plugin's synopsis can carry the
    /// address the app opens (the Wex config center, #360), and a plot can mention 地址 or 弹幕.
    static func synopsis(_ html: String) -> String {
        let text = plain(html)
        return text.split(separator: "\n").filter { line in
            line.count > 12 || layoutLabel.firstMatch(in: String(line), range: NSRange(line.startIndex..., in: line)) == nil
        }.joined(separator: "\n")
    }
    /// A whole line that is only a 线路 label or a quality word. Anchored at both ends, so plot text never matches.
    private static let layoutLabel = try! NSRegularExpression(
        pattern: "^\\s*(?:(?:播放|高清|蓝光|超清|备用|高速)?\\s*线路[一二三四五六七八九十0-9]*[:：]?|超清|高清|蓝光|标清|流畅|4k|1080p|720p|2160p)\\s*$",
        options: [.caseInsensitive])

    /// A title or name: entities decoded ("太阳&amp;月亮" is "太阳&月亮"), spaces tidied, and nothing else touched,
    /// so a name that reads like markup after decoding ("&lt;3") keeps its text.
    static func name(_ text: String) -> String {
        var text = text
        for _ in 0..<3 {
            let decoded = decodeEntities(text)
            if decoded == text { break }
            text = decoded
        }
        return text.replacingOccurrences(of: "[\\s\u{00A0}\u{3000}]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let source = text as NSString
        var output = "", cursor = 0
        for match in entity.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let body = source.substring(with: match.range(at: 1))
            let scalar: UInt32? = body.hasPrefix("#x") || body.hasPrefix("#X") ? UInt32(body.dropFirst(2), radix: 16)
                : body.hasPrefix("#") ? UInt32(body.dropFirst()) : nil
            guard let replacement = scalar.flatMap(Unicode.Scalar.init).map({ String(Character($0)) }) ?? named[body.lowercased()]
            else { continue }
            output += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)) + replacement
            cursor = match.range.location + match.range.length
        }
        return output + source.substring(from: cursor)
    }
}

public struct CatalogPage: Sendable {
    public let categories: [Category]
    public let videos: [Video]
    public let pageCount: Int
    /// The filters the source's search takes (Yingxia extension: a home answer's `searchFilters`, a list like one
    /// category's `filters`). Their choices reach the script's `search` as a fourth argument, `extend`.
    public let searchFilters: [CategoryFilter]
    /// The shape the answer gives its covers (TVBox `style`), width over height; nil when it gives none (#3622).
    public let coverRatio: Double?
    init(videos: [Video], pageCount: Int = 1) {
        categories = []; self.videos = videos; self.pageCount = pageCount; searchFilters = []; coverRatio = nil
    }
    public init(json: [String: JSONValue], origin: URL) {
        let filters = CategoryFilter.all(json["filters"])
        categories = (json["class"]?.array ?? []).compactMap {
            guard let v = $0.object, let id = v["type_id"]?.string else { return nil }
            return Category(id: id, name: v["type_name"]?.string.map(HTMLText.name) ?? id, filters: filters[id] ?? [],
                            coverRatio: CoverShape.ratio(style: v["style"]) ?? CoverShape.ratio(v["ratio"]))
        }
        videos = (json["list"]?.array ?? []).compactMap { $0.object.flatMap { Video(json: $0, origin: origin) } }
        pageCount = max(1, json["pagecount"]?.int ?? 1)
        searchFilters = CategoryFilter.group(json["searchFilters"])
        coverRatio = CoverShape.ratio(style: json["style"])
    }
}

public struct CatalogClient: Sendable {
    public let site: Site
    public let origin: URL
    public let http: HTTPClient
    public let jarURL: URL?
    /// The subscription's parse services, used when a source hands back a web player page.
    public private(set) var parses: [ParseService] = []
    public private(set) var sniffAds: [String] = []
    public private(set) var sniffRules: [SniffRule] = []
    public private(set) var sniffer: (any WebSniffing)?
    /// A merged source runs against its own subscription, whatever `origin` and `jarURL` the caller has.
    public init(site: Site, origin: URL, http: HTTPClient = HTTPClient(), jarURL: URL? = nil) {
        self.site = site; self.origin = site.origin(or: origin); self.http = http; self.jarURL = site.spider(or: jarURL)
    }
    /// Names the source in an error report: its key, its spider or API, and its type.
    public var reportContext: String { "source=\(site.key) api=\(site.api) type=\(site.type)" }
    public func with(parses: [ParseService]) -> CatalogClient {
        var client = self; client.parses = parses; return client
    }
    /// What a subscription says of playing web pages, read out of its document once: a page of watched titles asks for
    /// one client per card, and reading the whole document for each held the main thread (217fc83bf089).
    public struct PageRules: Sendable {
        let parses: [ParseService], ads: [String], rules: [SniffRule]
        public init(_ subscription: Subscription) {
            parses = subscription.parseServices; ads = subscription.sniffAds; rules = subscription.sniffRules
        }
    }
    public func applying(_ subscription: Subscription) -> CatalogClient { applying(PageRules(subscription)) }
    public func applying(_ page: PageRules) -> CatalogClient {
        var client = with(parses: page.parses)
        client.sniffAds = page.ads
        client.sniffRules = page.rules
        return client
    }
    public func with(sniffer: any WebSniffing) -> CatalogClient {
        var client = self
        client.sniffer = sniffer
        return client
    }
    public func requestURL(_ params: [String: String]) throws -> URL {
        guard site.native else { throw TVError.unsupported(L10n.text("%@: this source cannot run in this version.", site.compatibility)) }
        let endpoint = try WebAddress.resolve(site.api, relativeTo: origin)
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: true) else { throw TVError.invalidURL }
        var values = params
        if let ext = site.raw["ext"] {
            if let text = ext.string { values["extend"] = text }
            else if let data = try? JSONEncoder().encode(ext) { values["extend"] = String(data: data, encoding: .utf8) }
        }
        parts.queryItems = (parts.queryItems ?? []).filter { values[$0.name] == nil } + values.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // A query item keeps `+`, which servers read as a space: escape it in every value this request adds
        // (base64 in ext/extend/f, but equally a search word, an id or a token in any other parameter).
        // The endpoint's own query is left exactly as written: those items are not in `values`.
        parts.percentEncodedQueryItems = parts.percentEncodedQueryItems?.map { item in
            values[item.name] == nil ? item
                : URLQueryItem(name: item.name, value: item.value?.replacingOccurrences(of: "+", with: "%2B"))
        }
        guard let url = parts.url else { throw TVError.invalidURL }
        return url
    }
    /// Every answer, or failure, feeds the source's `SourceHealth` — except a line that won't play.
    private func request(_ params: [String: String], fresh: Bool = false) async throws -> [String: JSONValue] {
        let started = ContinuousClock.now
        // Its proxy addresses (`getProxy()`) go to this source from now on, the posters of this very answer among them.
        if answersOwnProxy { SpiderProxy.note(self) }
        do {
            let json = try await perform(params, fresh: fresh)
            await SourceHealth.shared.record(site, origin: origin, seconds: started.duration(to: .now).seconds, error: nil)
            DeveloperServer.shared.call(site: site, origin: origin, params: params, seconds: started.duration(to: .now).seconds, answer: json, error: nil)
            return json
        } catch {
            if !(error is CancellationError) {
                DeveloperServer.shared.call(site: site, origin: origin, params: params, seconds: started.duration(to: .now).seconds, answer: nil, error: error)
            }
            // #3521: a line that won't play is that line's, or the viewer's drive account's (Quark full or signed out,
            // a UC transfer timing out), not the source's. Two such lines in a row paused a cloud-drive source in
            // Global Search for hours, while its search answered every time it was asked on its own page.
            if !Task.isCancelled, params["play"] == nil {
                await SourceHealth.shared.record(site, origin: origin, seconds: started.duration(to: .now).seconds, error: error)
            }
            throw error
        }
    }
    /// A JavaScript source run as a script (not a CatPawOpen bundle, which serves its own proxy), whose `getProxy()`
    /// addresses its own `proxy(params)` answers (SpiderProxy).
    var answersOwnProxy: Bool {
        site.runtime == .javascript && site.raw["catPawOpen"] == nil && !site.isCloudFiles && !site.isTelegram
    }
    /// The source's JAR spider's answer to a query on Android TVBox's local proxy (`do=live&…`), which a
    /// subscription's live playlists can point at (`LoopbackPlaylist`). FongMi hands these to the archive's
    /// `Proxy.proxy`, and to the spider's own `proxy` for `do=jar`; the plugin runtime does the same.
    func spiderProxy(_ query: String) async throws -> LoopbackPlaylist.Answer {
        // A JavaScript source's own proxy (`getProxy()`, SpiderProxy) is its script's `proxy(params)`.
        if answersOwnProxy { return try LoopbackPlaylist.Answer(try await perform(["proxy": query])) }
        guard site.runtime == .jar, EmbeddedJarHost.available, let archive = try site.pluginURL(origin: origin, fallback: jarURL) else {
            throw LoopbackPlaylist.needsPlugin
        }
        let json = try await EmbeddedJarHost.shared.request(site: site, jarURL: archive, params: ["proxy": query], http: http, configurationOrigin: origin)
        return try LoopbackPlaylist.Answer(json)
    }
    /// Opens this source's JAR spider ahead of the viewer (`PluginWarmUp`), from the archive a request would use.
    func warmPlugin() async throws {
        guard PluginWarmUp.eligible(site), EmbeddedJarHost.available, var plugin = try site.pluginURL(origin: origin, fallback: jarURL) else { return }
        let ownArchive = site.raw["jar"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        if !ownArchive {
            if let known = await PluginLocator.shared.known(source: site.key) { plugin = known }
            else if let known = await PluginLocator.shared.known(String(site.api.dropFirst("csp_".count))) { plugin = known }
        }
        try await EmbeddedJarHost.shared.warm(site: site, jarURL: plugin, http: http, configurationOrigin: origin)
    }

    /// A feed script's answer (`FeedScript`), from the runtime a video source's would come from. It isn't one of the
    /// viewer's video sources, so nothing is recorded about its health.
    func scriptAnswer(_ params: [String: String]) async throws -> [String: JSONValue] { try await perform(params) }

    /// A Python or JavaScript source reads drive sign-ins through `ENV`, and gets only those its subscription was
    /// allowed (`DriveAccess`). When it read one the viewer hasn't answered for, the viewer is asked; once allowed,
    /// the call runs again with the sign-in, once.
    private func perform(_ params: [String: String], fresh: Bool = false) async throws -> [String: JSONValue] {
        guard DriveAccess.applies(to: site) else { return try await performCall(params, fresh: fresh) }
        let access = DriveAccess.shared
        let call = await access.begin(config: origin)
        let outcome: Result<[String: JSONValue], Error>
        do { outcome = .success(try await DriveAccess.$call.withValue(call) { try await performCall(params, fresh: fresh) }) }
        catch { outcome = .failure(error) }
        if case .failure(let error) = outcome, error is CancellationError || Task.isCancelled {
            _ = await access.finish(call, source: site.name, asking: false)
            throw error
        }
        guard await access.finish(call, source: site.name) else { return try outcome.get() }
        try Task.checkCancellation()
        Diagnostics.shared.record(.info, "drive.env", "source=\(site.key) allowed a drive sign-in; calling again")
        // A spider may have looked for the sign-in in init() and kept the empty answer: start it afresh, as it would
        // have started had the sign-in been allowed already.
        await restartForDrives()
        let again = await access.begin(config: origin)
        do {
            let json = try await DriveAccess.$call.withValue(again) { try await performCall(params, fresh: true) }
            _ = await access.finish(again, source: site.name, asking: false)
            return json
        } catch {
            _ = await access.finish(again, source: site.name, asking: false)
            throw error
        }
    }

    /// Closes this Python or JavaScript source's running spider, so that the next call starts it afresh. CatPaw bundles
    /// read `ENV` as they answer and keep running.
    private func restartForDrives() async {
        guard site.raw["catPawOpen"] == nil, let script = try? site.scriptURL(origin: origin) else { return }
        if site.runsInProcess { await ScriptRuntime.shared.forget(scriptURL: script); return }
        #if os(macOS)
        await LocalJarHost.shared.close(sourceKey: site.key)
        #else
        if site.runtime == .javascript { await ScriptRuntime.shared.forget(scriptURL: script) }
        #if os(iOS) || os(tvOS)
        if site.runtime == .python { _ = await EmbeddedPythonHost.shared.restart(site: site, scriptURL: script, origin: origin) }
        #endif
        #endif
    }

    private func performCall(_ params: [String: String], fresh: Bool = false) async throws -> [String: JSONValue] {
        if site.isCloudFiles { return try await CloudFilesSource.request(site, params: params) }
        if site.isTelegram { return try await TelegramSource.request(site, params: params, http: http) }
        // Yingxia's own sources run in-process on every platform, the Mac's included.
        if site.runsInProcess {
            return try await ScriptRuntime.shared.request(site: site, scriptURL: site.scriptURL(origin: origin), params: params, http: http, origin: origin)
        }
        // A bundled lite port runs first, in-process on QuickJS everywhere; when it fails or answers
        // with nothing usable, the source's JAR spider answers instead.
        if let script = site.liteScript, ScriptRuntime.available, await LiteFallback.shared.prefersPort(site.key) {
            let jarReady = !site.isBuiltIn && EmbeddedJarHost.available && (try? site.pluginURL(origin: origin, fallback: jarURL)) != nil
            let reason: String
            do {
                #if DEBUG
                // TVBOX_LITE_FAIL=<source key> fails that source's port, to exercise the JAR fallback.
                if ProcessInfo.processInfo.environment["TVBOX_LITE_FAIL"] == site.key { throw TVError.unsupported("forced port failure") }
                #endif
                let json = try await ScriptRuntime.shared.request(site: site, scriptURL: script, params: params, http: http, origin: origin)
                guard jarReady, let problem = LiteSites.unusable(json, params: params) else { return json }
                reason = problem
            } catch {
                if !jarReady || error is CancellationError { throw error }
                reason = error.localizedDescription
            }
            await LiteFallback.shared.record(site.key)
            Diagnostics.shared.record(.warning, "lite.fallback", "\(site.key) \(site.api): port failed (\(reason)); using the JAR")
        }
        #if os(macOS)
        if site.runtime == .javascript || site.runtime == .python {
            return try await LocalJarHost.shared.request(site: site, jarURL: site.scriptURL(origin: origin), params: params, http: http, scriptOrigin: origin)
        }
        #else
        #if os(iOS) || os(tvOS)
        if site.raw["catPawOpen"] != nil, site.runtime == .javascript {
            return try await EmbeddedNodeHost.shared.request(site: site, bundleURL: site.scriptURL(origin: origin), params: params, http: http, origin: origin)
        }
        #endif
        if site.runtime == .javascript {
            return try await ScriptRuntime.shared.request(site: site, scriptURL: site.scriptURL(origin: origin), params: params, http: http, origin: origin)
        }
        #if os(iOS) || os(tvOS)
        if site.runtime == .python {
            return try await EmbeddedPythonHost.shared.request(site: site, scriptURL: site.scriptURL(origin: origin), params: params, http: http, origin: origin)
        }
        #endif
        #endif
        if site.runtime == .jar, var plugin = try site.pluginURL(origin: origin, fallback: jarURL) {
            func run(_ archive: URL) async throws -> [String: JSONValue] {
                let progress = PluginPreparation(site: site, origin: origin)
                defer { progress.finish() }
                return try await EmbeddedJarHost.shared.request(site: site, jarURL: archive, params: params, http: http, configurationOrigin: origin, progress: progress)
            }
            // Only sources on the shared spider borrow; a source's own archive keeps its class version.
            let ownArchive = site.raw["jar"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let className = String(site.api.dropFirst("csp_".count))
            let locator = PluginLocator.shared
            if !ownArchive {
                if let known = await locator.known(source: site.key) { plugin = known }
                else if let known = await locator.known(className) { plugin = known }
            }
            do { return try await run(plugin) }
            catch let missing as PluginClassMissing {
                // Another archive in the subscription may define the class this one lacks.
                guard let other = await locator.archive(containing: missing.className, excluding: plugin, http: http) else { throw missing }
                return try await run(other)
            } catch let crashed as PluginIncompatible where !ownArchive {
                // A merged subscription can pair a source's configuration with the wrong version of
                // its spider; another archive's version may be the one the source was written for.
                for other in await locator.alternatives(containing: className, excluding: [plugin], limit: 3, http: http) {
                    if let result = try? await run(other) {
                        await locator.remember(source: site.key, archive: other)
                        return result
                    }
                }
                throw crashed
            }
        }
        // A play answer is a link that may expire: never one from this device's HTTP cache (a renewal would get the
        // expired link again).
        let (data, _) = try await http.get(requestURL(params), headers: site.raw["header"]?.object?.compactMapValues(\.string) ?? [:],
                                           fresh: fresh || params["play"] != nil)
        do { return try await CatalogResponseParser.decode(data) }
        catch {
            // Dead or bot-protected sites answer with a web page; say that rather than a decoding error.
            let start = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
            if start.contains("<html") || start.contains("<!doctype") || start.contains("<head") {
                throw TVError.unsupported(L10n.text("The source returned a web page instead of data. It may be offline or blocking apps."))
            }
            throw error
        }
    }
    /// Check Sources (#3626): one home request, asked of the server rather than this device's HTTP cache, recorded in
    /// `SourceHealth` like any other. An answer with nothing in it still counts: some sources only search.
    public func check() async throws {
        _ = try await PluginQueue.retrying(delays: [1, 2]) { try await request(site.type == 4 ? ["filter": "true"] : [:], fresh: true) }
    }
    public func home() async throws -> CatalogPage {
        CatalogPage(json: try await homeJSON(), origin: origin)
    }
    /// The source's home answer. A CMS API (type 1) answers its plain home call like `ac=list`: names and remarks
    /// but no `vod_pic`. As other TVBox clients do, the posters then come from one `ac=detail` call for those ids.
    private func homeJSON() async throws -> [String: JSONValue] {
        let json = try await request(site.type == 4 ? ["filter": "true"] : [:])
        guard site.type == 1, let list = json["list"]?.array else { return json }
        let ids = Self.idsMissingPosters(list)
        guard !ids.isEmpty else { return json }
        let details: [String: JSONValue]
        do { details = try await request(["ac": "detail", "ids": ids.joined(separator: ",")]) }
        catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            Diagnostics.shared.record(.warning, "catalog", "\(reportContext) home posters: \(error.localizedDescription)")
            return json
        }
        var result = json
        result["list"] = .array(Self.fillingPosters(list, from: details["list"]?.array ?? []))
        return result
    }
    static func idsMissingPosters(_ list: [JSONValue]) -> [String] {
        list.compactMap { entry in
            guard let fields = entry.object, (fields["vod_pic"]?.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return fields["vod_id"]?.string
        }
    }
    /// `list` with each entry's missing `vod_pic` taken from the detail entry with the same `vod_id`.
    static func fillingPosters(_ list: [JSONValue], from details: [JSONValue]) -> [JSONValue] {
        var posters: [String: JSONValue] = [:]
        for entry in details {
            guard let fields = entry.object, let id = fields["vod_id"]?.string,
                  let pic = fields["vod_pic"], !(pic.string ?? "").isEmpty else { continue }
            posters[id] = pic
        }
        return list.map { entry in
            guard var fields = entry.object, (fields["vod_pic"]?.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
                  let id = fields["vod_id"]?.string, let pic = posters[id] else { return entry }
            fields["vod_pic"] = pic
            return .object(fields)
        }
    }
    public func recommendations() async throws -> [Recommendation] { try await recommendationPage().items }
    /// The home answer as recommendations plus the source's categories, from one plugin call.
    public func recommendationPage() async throws -> (items: [Recommendation], categories: [Category]) {
        let json = try await homeJSON()
        var seen = Set<String>()
        let items = (json["list"]?.array ?? []).compactMap { entry in
            entry.object.flatMap { Recommendation(json: $0, origin: origin, isIndex: (site.raw["indexs"]?.int ?? 0) == 1) }
        }.filter { seen.insert($0.id).inserted }
        return (items, CatalogPage(json: json, origin: origin).categories)
    }
    /// Whether a search can carry filter choices: only the app's own JavaScript runtime hands them to `search`.
    public var takesSearchFilters: Bool { site.type == 3 && site.runtime == .javascript && !site.isCatPawOpen }
    /// A search (`query`) or one page of a category, narrowed by its filter `choices` (key to value): the category's,
    /// or the search's own (`CatalogPage.searchFilters`).
    public func list(category: String?, query: String, page: Int, filters choices: [String: String] = [:]) async throws -> CatalogPage {
        var params = ["pg": String(page)]
        if !query.isEmpty {
            params["wd"] = query; params["quick"] = "false"
            if takesSearchFilters { params.merge(Self.filterParameters(choices, siteType: site.type)) { _, new in new } }
        } else {
            params["ac"] = "detail"; params["t"] = category
            params.merge(Self.filterParameters(choices, siteType: site.type)) { _, new in new }
        }
        var json = try await request(params)
        // Search never shows category/filter catalogs, including filters encoded as another JSON string.
        if !query.isEmpty { json["class"] = nil; json["filters"] = nil }
        return CatalogPage(json: json, origin: origin)
    }

    /// A category's filter choices as the source reads them, leaving out empty ("全部") values: as other TVBox clients
    /// send them, base64 JSON in `ext` for an HTTP spider (type 4) and JSON in `f` for a CMS API; a plugin host gets the
    /// JSON in `filters` and hands the spider its `extend` map.
    static func filterParameters(_ choices: [String: String], siteType: Int) -> [String: String] {
        let extend = choices.filter { !$0.value.isEmpty }
        guard !extend.isEmpty, let data = try? JSONSerialization.data(withJSONObject: extend, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return [:] }
        switch siteType {
        case 4: return ["ext": data.base64EncodedString()]
        case 0, 1: return ["f": String(decoding: data, as: UTF8.self)]
        default: return ["filters": String(decoding: data, as: UTF8.self)]
        }
    }
    /// The details kept when the video was last played, for some hours. The file read and the whole
    /// `Video` decode run detached: a detail can carry every episode of a long series, and neither
    /// belongs on the caller's thread (the page that asked is usually on the main actor).
    public func storedDetail(_ id: String) async -> Video? {
        let scope = EpisodeSkipSettings.scope(origin: origin, source: site.sourceKey, video: id)
        return await Task.detached(priority: .userInitiated) {
            guard let data = MediaCache.shared.data(for: "detail", kind: .catalog, scope: scope),
                  let video = try? JSONDecoder().decode(Video.self, from: data), video.id == id else { return nil }
            return video
        }.value
    }
    public func detail(_ id: String, cached: Bool = false) async throws -> Video {
        if cached, let video = await storedDetail(id) { return video }
        var json = try await request(["ac": "detail", "ids": id])
        if let list = json["list"]?.array {
            json["list"] = .array(list.map { item in
                guard var fields = item.object else { return item }
                if fields["vod_id"] == nil { fields["vod_id"] = .string(id) }
                return .object(fields)
            })
        }
        let result = CatalogPage(json: json, origin: origin)
        guard let video = result.videos.first else { throw TVError.unsupported(L10n.text("The API did not return video details.")) }
        return video
    }
    /// Runs a listed plugin setting (`Video.action`) with the source's JAR spider, as TVBox does with
    /// `Spider.action`: what the plugin then shows (its own window, its toasts, the pages it opens).
    public func runAction(_ action: String) async throws -> PluginScreen {
        guard site.type == 3, site.runtime == .jar else { throw TVError.unsupported(L10n.text("This plugin setting only works in Android TVBox.")) }
        // Settings are not browsing: they stay out of the source's health (`request`).
        let result = try await perform(["spiderAction": action])
        if let failure = result["errMsg"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !failure.isEmpty {
            throw TVError.unsupported(failure)
        }
        return PluginScreen(json: result)
    }
    /// Sends the viewer's input to the plugin window a setting opened, and returns what it shows then.
    public func pluginWindow(_ event: PluginEvent) async throws -> PluginScreen {
        PluginScreen(json: try await perform(["spiderUI": event.json]))
    }
    /// Closes the source's plugin so that its next request starts it afresh, for a plugin whose own local playback
    /// server no longer listens after the app was suspended (`PlaybackFailure.loopbackPortRefuses`). Python sources on
    /// iOS and tvOS; false when nothing was restarted.
    public func restartPlugin() async -> Bool {
        #if os(iOS) || os(tvOS)
        guard site.type == 3, site.runtime == .python, !site.runsInProcess, let script = try? site.scriptURL(origin: origin) else { return false }
        return await EmbeddedPythonHost.shared.restart(site: site, scriptURL: script, origin: origin)
        #else
        return false
        #endif
    }

    public func playback(_ episode: Episode) async throws -> Channel {
        let plan = try await preparePlayback(episode)
        // Keep the quality picked for this source across episodes: the next episode re-prepares its own choices,
        // so always taking choices[0] dropped the viewer's pick (#2806). A source with no pick of its own plays the
        // app's default quality (Settings › Playback); nothing here can ask, so Ask plays the source's first.
        RememberedQuality.noteChoices(in: plan, for: site.key)
        guard let picked = RememberedQuality.automaticChoice(in: plan, for: site.key), picked.id != plan.choices[0].id else {
            return try await resolvePlayback(plan, choice: plan.choices[0])
        }
        do { return try await resolvePlayback(plan, choice: picked) } catch {
            // That quality didn't play for this episode: the source's default still keeps playback going.
            if error is CancellationError || Task.isCancelled { throw error }
            return try await resolvePlayback(plan, choice: plan.choices[0])
        }
    }

    static func playbackClick(site: Site, result: [String: JSONValue]?) -> String {
        let siteClick = site.raw["click"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !siteClick.isEmpty { return siteClick }
        return result?["click"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public func preparePlayback(_ episode: Episode, forDownload: Bool = false) async throws -> PlaybackPlan {
        var headers = site.raw["header"]?.object?.compactMapValues(\.string) ?? [:]
        if site.type == 4 || site.type == 3 {
            if !forDownload { CatPawDanmaku.remember(self) }
            var params = ["play": episode.address, "flag": episode.flag]
            if site.type == 3 { params["detailID"] = episode.videoID }
            let result = try await request(params)
            if let message = Self.providerError(result) { throw TVError.unsupported(message) }
            if let fields = result["header"]?.object { headers.merge(fields.compactMapValues(\.string)) { _, new in new } }
            else if let text = result["header"]?.string, let data = text.data(using: .utf8),
                    let fields = try? JSONDecoder().decode([String: String].self, from: data) { headers.merge(fields) { _, new in new } }
            if let ua = result["UA"]?.string ?? result["ua"]?.string, !ua.isEmpty { headers["User-Agent"] = ua }
            let prefix = result["playUrl"]?.string ?? ""
            let click = Self.playbackClick(site: site, result: result)
            if prefix.hasPrefix("json:") || prefix.hasPrefix("parse:") {
                let choices = PlaybackChoice.parse(result["url"], prefix: "", fallbackName: episode.name)
                guard !choices.isEmpty else { throw TVError.unsupported(L10n.text("The API did not return a single playback URL.")) }
                return PlaybackPlan(choices: choices, headers: headers, group: episode.flag, requiresWebDetection: true, click: click, webPlayURL: prefix)
            }
            var choices = PlaybackChoice.parse(result["url"], prefix: prefix, fallbackName: episode.name)
            guard !choices.isEmpty else { throw TVError.unsupported(L10n.text("The API did not return a single playback URL.")) }
            let duration = result["duration"]?.double.flatMap { $0 > 0 ? $0 : nil }
            let danmaku = result["danmaku"]?.string
            // Separate video and audio files (DASH), which the app describes as HLS for the player.
            if let dash = result["dash"]?.object {
                do {
                    guard let master = try await DashStreams.stream(dash, headers: headers, danmaku: danmaku, session: http.session) else {
                        throw TVError.unsupported(L10n.text("The API did not return a single playback URL."))
                    }
                    return PlaybackPlan(choices: [PlaybackChoice(id: 0, name: episode.name, address: master.absoluteString)], headers: headers,
                                        group: episode.flag, requiresWebDetection: false, subtitles: ExternalSubtitle.parse(result["subs"]),
                                        skips: PlaybackSkip.parse(result["skips"]))
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    throw error
                }
            }
            // An encrypted MP4 with its key (`decryptKey`), which the app decrypts as it plays; `backupUrls` are the same
            // file elsewhere, and `retryHeader` what to add when a node answers 403.
            if let key = result["decryptKey"]?.string, !key.isEmpty {
                do {
                    let remote = try WebAddress.resolve(choices[0].address)
                    let backups = (result["backupUrls"]?.array ?? []).compactMap { $0.string.flatMap { try? WebAddress.resolve($0) } }
                    let retry = result["retryHeader"]?.object?.compactMapValues(\.string) ?? [:]
                    let address: URL
                    if forDownload {
                        address = try await CENCFiles.shared.prepare(url: remote, backups: backups, key: key, headers: headers, retry: retry, http: http)
                    } else {
                        address = try CENCStreams.register(url: remote, backups: backups, key: key, headers: headers, retry: retry, http: http)
                    }
                    DanmakuSource.register(address, feed: danmaku, duration: duration)
                    choices = [PlaybackChoice(id: 0, name: episode.name, address: address.absoluteString)]
                    headers = [:]
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    throw TVError.unsupported(L10n.text("This video could not be prepared for playback. Please try again."))
                }
            } else if danmaku != nil, let url = try? WebAddress.resolve(choices[0].address) {
                DanmakuSource.register(url, feed: danmaku, duration: duration)
            }
            return PlaybackPlan(choices: choices, headers: headers, group: episode.flag,
                                requiresWebDetection: (result["parse"]?.int ?? 0) != 0 || (result["jx"]?.int ?? 0) != 0 || !prefix.isEmpty, click: click, webPlayURL: "",
                                subtitles: ExternalSubtitle.parse(result["subs"]), skips: PlaybackSkip.parse(result["skips"]))
        }
        let prefix = site.raw["playUrl"]?.string ?? ""
        let click = Self.playbackClick(site: site, result: nil)
        if prefix.hasPrefix("json:") || prefix.hasPrefix("parse:") {
            return PlaybackPlan(choices: [PlaybackChoice(id: 0, name: episode.name, address: episode.address)], headers: headers, group: episode.flag, requiresWebDetection: true, click: click, webPlayURL: prefix)
        }
        return PlaybackPlan(choices: [PlaybackChoice(id: 0, name: episode.name, address: prefix + episode.address)], headers: headers, group: episode.flag, requiresWebDetection: !prefix.isEmpty, click: click, webPlayURL: "")
    }

    /// Playback routing, in TVBox order, with one extra step Yingxia already had.
    ///
    /// A direct media address plays immediately. `json:` asks that one JSON service and
    /// stops, even when the answer is empty. `parse:` runs the named parser: type 0 sniffs
    /// `parser + page`, type 1 asks that JSON service, type 2 and 3 fail, and type 4 races
    /// every type 0 and type 1 parser. A flag list on a parser limits that type to the
    /// parsers that contain the episode flag; if none contain it, that type uses them all.
    /// Any other page runs the HTML and JSON fast path first (its JSON parsers under the
    /// same flag rule), then sniffs the page.
    /// The 15 second clock belongs to the sniffer, not to this function.
    ///
    /// A client sniffer wins. Otherwise the process-wide `WebSniff.current` is used.
    /// Neither exists on Apple TV, which throws the existing web-detection error.
    /// This does not call a spider `isVideoFormat`.
    public func resolvePlayback(_ plan: PlaybackPlan, choice: PlaybackChoice) async throws -> Channel {
        var channel = try await resolveChoice(plan, choice: choice)
        // The plan's other qualities travel with the channel, for the player's Quality menu (#2371). By name, which is
        // how a switch finds the choice again: choices without a name of their own all carry the episode's, and can't.
        var seen = Set<String>()
        let names = plan.choices.map(\.name).filter { seen.insert($0).inserted }
        if names.count > 1 {
            channel.qualities = names
            channel.quality = choice.name
        }
        return channel
    }

    private func resolveChoice(_ plan: PlaybackPlan, choice: PlaybackChoice) async throws -> Channel {
        // Addresses the app made itself from the play result: a keyed MP4 or DASH described as HLS.
        if let url = URL(string: choice.address), url.scheme == CENCStreams.scheme || url.scheme == DashStreams.scheme {
            return Channel(name: choice.name, group: plan.group, url: url, headers: url.scheme == DashStreams.scheme ? plan.headers : [:],
                           subtitles: plan.subtitles, skips: plan.skips)
        }
        // A registered Cloud Files stream carries the CDN's headers itself. Cloud Files' own source
        // hands these over from its `play` request; Telegram's channel source does too when it saves a
        // drive share into the signed-in drive. The stream is registered before its address is returned,
        // so this only passes addresses the app made itself — a source inventing the scheme has no stream.
        if (site.isCloudFiles || site.isTelegram), let url = URL(string: choice.address), url.scheme == CloudStreams.scheme {
            return Channel(name: choice.name, group: plan.group, url: url, headers: [:])
        }
        if !plan.requiresWebDetection || Self.isDirectMedia(choice.address) {
            return try await playResolved(plan, choice: choice)
        }
        let playURL = plan.webPlayURL
        if playURL.hasPrefix("json:") {
            let service = String(playURL.dropFirst("json:".count))
            if let found = await WebPlayback.askJSON(service: service, page: choice.address, headers: plan.headers, http: http) {
                return Channel(name: choice.name, group: plan.group, url: found.url, headers: found.headers)
            }
            throw Self.webDetectionError
        }
        if playURL.hasPrefix("parse:") {
            let name = String(playURL.dropFirst("parse:".count))
            guard let item = parses.first(where: { $0.name == name }) else { throw Self.webDetectionError }
            switch item.type {
            case 0:
                return try await sniff(plan, choice: choice, target: item.url + choice.address, headers: item.headers.isEmpty ? plan.headers : item.headers, click: plan.click)
            case 1:
                let headers = item.headers.isEmpty ? plan.headers : item.headers
                if let found = await WebPlayback.askJSON(service: item.url, page: choice.address, headers: headers, http: http) {
                    return Channel(name: choice.name, group: plan.group, url: found.url, headers: found.headers)
                }
                throw Self.webDetectionError
            case 4:
                if let found = await superParse(plan, page: choice.address) {
                    return Channel(name: choice.name, group: plan.group, url: found.url, headers: found.headers)
                }
                throw Self.webDetectionError
            default:
                throw Self.webDetectionError
            }
        }
        if let found = await WebPlayback.resolve(page: choice.address, headers: plan.headers, parses: parses, flag: plan.group, http: http) {
            return Channel(name: choice.name, group: plan.group, url: found.url, headers: found.headers)
        }
        return try await sniff(plan, choice: choice, target: choice.address, headers: plan.headers, click: plan.click)
    }

    private static var webDetectionError: TVError { TVError.unsupported(L10n.text("This source requires web video detection or additional parsing. Only resolved media URLs are supported.")) }
    /// The sniffer ran and the 15 second clock ended with no playable address.
    private static var sniffTimeoutError: TVError { TVError.unsupported(L10n.text("Video detection timed out before a playable address appeared.")) }

    private func playResolved(_ plan: PlaybackPlan, choice: PlaybackChoice) async throws -> Channel {
        let address = Self.unwrapPluginProxy(choice.address)
        if address.lowercased().hasPrefix("magnet:") { throw TVError.unsupported(L10n.text("This source returned a magnet link. Torrent playback is not supported.")) }
        // A JavaScript source's own proxy address: its script answers with the playlist (SpiderPlayback).
        if answersOwnProxy, let url = try? WebAddress.resolve(LoopbackPlaylist.normalize(address)), SpiderProxy.handles(url) {
            return Channel(name: choice.name, group: plan.group, url: try await SpiderPlayback.shared.open(url, siteKey: site.sourceKey),
                           headers: plan.headers, subtitles: plan.subtitles, skips: plan.skips)
        }
        if Self.isPluginProxy(address), !Self.servesOwnProxy(address, catPaw: site.isCatPawOpen) {
            // A Bili JAR spider's proxy id: Yingxia's own Bilibili source plays the same video.
            if let id = Self.bilibiliProxyID(address), let bilibili = CloudSources.site(where: \.isBilibili) {
                let channel = try await CatalogClient(site: bilibili, origin: CloudSources.address, http: http)
                    .playback(Episode(id: id, name: choice.name, address: id, flag: plan.group))
                return Channel(name: choice.name, group: plan.group, url: channel.url, headers: channel.headers, subtitles: channel.subtitles, skips: plan.skips)
            }
            throw TVError.unsupported(L10n.text("This source needs a playback proxy that is not supported yet."))
        }
        return Channel(name: choice.name, group: plan.group, url: try WebAddress.resolve(address), headers: plan.headers, subtitles: plan.subtitles, skips: plan.skips)
    }

    /// `aid_cid[_ep]` from a Bili spider's proxy address (`…/proxy?do=bili&aid=…&cid=…&ep=…`). Its film and TV
    /// sibling asks for the same video with `do=biliys` (and a `bvid` the id doesn't need) (#4101).
    static func bilibiliProxyID(_ address: String) -> String? {
        let items = pluginProxyQuery(address)
        func parameter(_ name: String) -> String? { items.first(where: { $0.name == name })?.value.flatMap { UInt64($0) != nil ? $0 : nil } }
        guard let mode = items.first(where: { $0.name == "do" })?.value, mode == "bili" || mode == "biliys", let aid = parameter("aid"), let cid = parameter("cid") else { return nil }
        return [aid, cid, parameter("ep")].compactMap { $0 }.joined(separator: "_")
    }

    private func sniff(_ plan: PlaybackPlan, choice: PlaybackChoice, target: String, headers: [String: String], click: String) async throws -> Channel {
        let detect = !target.contains("player/?url=")
        guard let sniffer = sniffer ?? WebSniff.current else { throw Self.webDetectionError }
        guard let found = await sniffer.sniff(url: target, headers: headers, click: click, detect: detect, ads: sniffAds, rules: sniffRules) else {
            throw Self.sniffTimeoutError
        }
        if found.url.absoluteString.lowercased().hasPrefix("magnet:") {
            throw TVError.unsupported(L10n.text("This source returned a magnet link. Torrent playback is not supported."))
        }
        return Channel(name: choice.name, group: plan.group, url: found.url, headers: found.headers)
    }

    /// Every type 0 and type 1 parser races, a few at a time: a web parser is a hidden page and window,
    /// and a dead JSON service holds its slot until the HTTP timeout.
    private func superParse(_ plan: PlaybackPlan, page: String) async -> (url: URL, headers: [String: String])? {
        let json = Self.parsers(parses, type: 1, flag: plan.group)
        let webs = Self.parsers(parses, type: 0, flag: plan.group)
        let active = sniffer ?? WebSniff.current
        let http = self.http, ads = sniffAds, rules = sniffRules
        return await withTaskGroup(of: (web: Bool, found: (url: URL, headers: [String: String])?).self) { group in
            var pendingJSON = json.makeIterator(), pendingWebs = webs.makeIterator()
            func askNextJSON() {
                guard let item = pendingJSON.next() else { return }
                group.addTask { (false, await WebPlayback.askJSON(service: item.url, page: page, headers: item.headers, http: http)) }
            }
            func sniffNextWeb() {
                guard let active, let item = pendingWebs.next() else { return }
                let target = item.url + page
                group.addTask {
                    (true, await active.sniff(url: target, headers: item.headers, click: item.click, detect: !target.contains("player/?url="), ads: ads, rules: rules))
                }
            }
            for _ in 0..<Self.superParseJSONWidth { askNextJSON() }
            for _ in 0..<Self.superParseWebWidth { sniffNextWeb() }
            while let next = await group.next() {
                if let found = next.found { group.cancelAll(); return found }
                if next.web { sniffNextWeb() } else { askNextJSON() }
            }
            return nil
        }
    }
    static let superParseJSONWidth = 4
    static let superParseWebWidth = 2

    private static func parsers(_ items: [ParseService], type: Int, flag: String) -> [ParseService] {
        let typed = items.filter { $0.type == type }
        let flagged = typed.filter { $0.flags.contains(flag) }
        return flagged.isEmpty ? typed : flagged
    }
    static func isDirectMedia(_ address: String) -> Bool {
        guard let url = try? WebAddress.resolve(address) else { return false }
        return ["mp4", "m4v", "m3u8", "mp3", "m4a", "aac"].contains(url.pathExtension.lowercased())
    }
    static func providerError(_ result: [String: JSONValue]) -> String? {
        // Providers often supply the useful login/authorization reason beside an empty URL.
        guard result["url"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              result["url"]?.array?.isEmpty != false else { return nil }
        for key in ["errMsg", "msg", "message"] {
            if let message = result[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty { return message }
        }
        return nil
    }
    static func isPluginProxy(_ address: String) -> Bool {
        guard let marker = address.range(of: "/proxy?") else { return false }
        let authority = String(address[..<marker.lowerBound])
        for host in ["http://127.0.0.1", "http://localhost"] {
            if authority == host { return true }
            if authority.hasPrefix(host + ":"), let port = Int(authority.dropFirst(host.count + 1)), (-1...65535).contains(port) { return true }
        }
        return false
    }
    /// A CatPawOpen bundle answers its own `/proxy?url=` on the port its Node server listens on, as it does its
    /// `/m3u8-proxy?`, so that address plays as it is (#990). A spider's TVBox proxy (port -1, or one the app doesn't
    /// run) still can't.
    static func servesOwnProxy(_ address: String, catPaw: Bool) -> Bool {
        guard catPaw, isPluginProxy(address), let marker = address.range(of: "/proxy?") else { return false }
        let authority = address[..<marker.lowerBound]
        guard let colon = authority.lastIndex(of: ":"), let port = Int(authority[authority.index(after: colon)...]) else { return false }
        return port > 0
    }
    /// The query of a plugin proxy address, split by hand. Plugins don't always percent-encode the wrapped
    /// address (spaces, CJK, `|` headers, a bare `%`), and `URLComponents.percentEncodedQuery` traps on those.
    static func pluginProxyQuery(_ address: String) -> [URLQueryItem] {
        guard isPluginProxy(address), let marker = address.range(of: "/proxy?") else { return [] }
        func decode(_ text: Substring) -> String { String(text).removingPercentEncoding ?? String(text) }
        return address[marker.upperBound...].split(separator: "&", omittingEmptySubsequences: false).map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return URLQueryItem(name: decode(parts[0]), value: parts.count > 1 ? decode(parts[1]) : nil)
        }
    }
    /// Plugins wrap HLS addresses in their own loopback proxy (`http://127.0.0.1:<port>/proxy?do=m3u8&url=...`).
    /// This app hosts no such proxy, and in `m3u8` mode the wrapped address is the real playlist.
    static func unwrapPluginProxy(_ address: String) -> String {
        let items = pluginProxyQuery(address)
        guard items.first(where: { $0.name == "do" })?.value == "m3u8",
              let inner = items.first(where: { $0.name == "url" })?.value, !inner.isEmpty else { return address }
        return inner
    }
}
