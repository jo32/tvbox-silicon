import Foundation

/// What the listener says a TVBox source is. `automatic` leaves it to the source's name (`AudioSources.isCandidate`),
/// which went by words such as 音乐: the same spider was music under one file name and video under another.
public enum SourceMediaKind: String, Codable, Sendable, CaseIterable {
    case automatic, music, video
}

/// The listener's choice for each source, by subscription and source key, in standard defaults: the same for every
/// profile, like the spider files themselves. A source marked music is also a music source: its search, its charts
/// on the Music page, and a fallback for songs the music channels can't play (`MusicSpiderCatalog`).
public enum SourceMediaKinds {
    static let key = "sourceMediaKinds.v1"
    /// The viewer's order of the sources marked music (#6891), by `id`: their shelves, search and fallback
    /// follow it instead of the subscription's order, which put duplicates and clutter where it pleased.
    static let orderKey = "sourceMediaKinds.order.v1"
    /// Posted on the main thread after a change.
    public static let changed = Notification.Name("SourceMediaKindsChanged")
    /// Read for every source when sources are searched: kept in memory, read from defaults once.
    private static let cache = Locked<[String: String]?>(nil)

    /// The same key `AudioSourceVerdicts` uses.
    public static func id(origin: URL, sourceKey: String) -> String { origin.absoluteString + "|" + sourceKey }
    public static func id(_ site: Site, origin: URL) -> String { id(origin: site.origin(or: origin), sourceKey: site.sourceKey) }

    static func values(_ defaults: UserDefaults) -> [String: String] {
        if defaults == .standard, let cached = cache.value { return cached }
        let saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        if defaults == .standard { cache.value = saved }
        return saved
    }

    public static func kind(_ site: Site, origin: URL, defaults: UserDefaults = .standard) -> SourceMediaKind {
        kind(id: id(site, origin: origin), defaults: defaults)
    }

    public static func kind(id: String, defaults: UserDefaults = .standard) -> SourceMediaKind {
        values(defaults)[id].flatMap(SourceMediaKind.init(rawValue:)) ?? .automatic
    }

    /// The sources marked music or video.
    public static func all(defaults: UserDefaults = .standard) -> [String: SourceMediaKind] {
        values(defaults).compactMapValues(SourceMediaKind.init(rawValue:))
    }

    public static func set(_ kind: SourceMediaKind, for site: Site, origin: URL, defaults: UserDefaults = .standard) {
        set(kind, for: [(site: site, origin: origin)], defaults: defaults)
    }

    /// The marked-music order as last arranged; sources not in it keep their subscription order, after it.
    public static func order(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: orderKey) ?? []
    }

    /// `items` in the arranged order: arranged ones first, in that order, the rest as they came.
    public static func ordered<T>(_ items: [T], id: (T) -> String, defaults: UserDefaults = .standard) -> [T] {
        let rank = Dictionary(order(defaults: defaults).enumerated().map { ($0.element, $0.offset) },
                              uniquingKeysWith: min)
        guard !rank.isEmpty else { return items }
        return items.sorted { (rank[id($0)] ?? .max) < (rank[id($1)] ?? .max) }
    }

    /// Saves the arranged order and says so, as a mark change does: the shelves follow it at once.
    public static func setOrder(_ ids: [String], defaults: UserDefaults = .standard) {
        guard order(defaults: defaults) != ids else { return }
        defaults.set(ids, forKey: orderKey)
        if Thread.isMainThread { NotificationCenter.default.post(name: changed, object: nil) }
        else { DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) } }
    }

    /// Marks several sources at once, writing defaults and posting `changed` once, so adding every suggested
    /// source doesn't refresh the music catalog once per source (#9145).
    public static func set(_ kind: SourceMediaKind, for sources: [(site: Site, origin: URL)], defaults: UserDefaults = .standard) {
        var saved = values(defaults)
        let value = kind == .automatic ? nil : kind.rawValue
        var anyChange = false
        for source in sources {
            let id = id(source.site, origin: source.origin)
            if saved[id] != value { saved[id] = value; anyChange = true }
        }
        guard anyChange else { return }
        defaults.set(saved, forKey: key)
        if defaults == .standard { cache.value = saved }
        if Thread.isMainThread { NotificationCenter.default.post(name: changed, object: nil) }
        else { DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) } }
    }
}

/// A value behind a lock, for the few caches read from any thread.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A source of the current subscription the listener marked music.
public struct MusicSpider: Identifiable, Sendable {
    /// `SourceMediaKinds.id`.
    public let id: String
    public let name: String
    public let client: CatalogClient
    public init(id: String, name: String, client: CatalogClient) { self.id = id; self.name = name; self.client = client }
}

/// The sources marked music in the current subscription, which the app sets when the subscription or a mark changes.
public final class MusicSpiders: @unchecked Sendable {
    public static let shared = MusicSpiders()
    private let items = Locked<[MusicSpider]>([])
    public init() {}
    public var all: [MusicSpider] { items.value }
    public func set(_ list: [MusicSpider]) { items.value = list }
    public func item(_ id: String) -> MusicSpider? { items.value.first { $0.id == id } }
    /// The name of the source a spider song ID belongs to.
    public func name(ofSong songID: String) -> String? {
        MusicSpiderReference.decode(songID).flatMap { item($0[1])?.name }
    }

    /// The subscription's sources marked music, in the viewer's arranged order (#6891).
    public static func marked(in subscription: Subscription, defaults: UserDefaults = .standard) -> [MusicSpider] {
        let kinds = SourceMediaKinds.all(defaults: defaults)
        guard kinds.values.contains(.music) else { return [] }
        let marked = subscription.sites.compactMap { site -> MusicSpider? in
            let id = SourceMediaKinds.id(site, origin: subscription.origin)
            guard kinds[id] == .music else { return nil }
            let client = CatalogClient(site: site, origin: subscription.origin, jarURL: subscription.spiderURL).applying(subscription)
            return MusicSpider(id: id, name: ContentText.display(site.name), client: client)
        }
        return SourceMediaKinds.ordered(marked, id: \.id, defaults: defaults)
    }
}

/// How a spider's song, list or chart is carried in a catalog ID: a JSON array, first the kind, then the source.
/// `["vod", source, vodID]` is a song the source lists (its details give the address), `["ep", source, vodID, flag,
/// address]` a song of a playlist's details, `["cat", source, typeID]` one of the source's categories.
enum MusicSpiderReference {
    static func encode(_ parts: [String]) -> String {
        (try? JSONEncoder().encode(parts)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    static func decode(_ text: String) -> [String]? {
        guard let parts = try? JSONDecoder().decode([String].self, from: Data(text.utf8)), parts.count >= 3 else { return nil }
        return parts
    }
}

/// Reading a TVBox source's videos as songs. Sources put the artist in the remarks ("周杰伦 / 林俊杰 · 网易云") or the
/// actors, and a playlist's episodes are named "title - artist". A song's own name often carries the artist the same
/// way ("晴天 - 周杰伦", sometimes reversed), while its remarks then hold only the length or the quality
/// ("3:45", "无损"): read as an artist, that remark could never match a catalog, so no lyrics or cover were found
/// for such a song (#8429).
enum MusicSpiderItems {
    private static let artistSeparators = CharacterSet(charactersIn: "/、,，&；;")

    /// Remarks that name a length, a quality or a count, never an artist.
    private static let notArtists: Set<String> = [
        "无损", "無損", "高品质", "高品質", "标准", "標準", "flac", "mp3", "aac", "ape", "wav", "hq", "sq", "hi-res", "hires",
    ]

    static func artists(_ text: String) -> [String] {
        // Remarks also combine the two ("周杰伦·3:45", "3:45 · 周杰伦 · 网易云"): the artist is the first " · " segment
        // with anything left once its lengths and qualities are out. Read whole, "周杰伦·3:45" was one bogus artist no
        // catalog could match. A "·" without spaces is otherwise part of a name ("泰勒·斯威夫特") and stays.
        let segments = text.components(separatedBy: " · ").map { segment in
            segment.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && duration($0) == nil && !notArtists.contains($0.lowercased()) }
                .joined(separator: "·")
        }
        guard let line = segments.first(where: { !$0.isEmpty }) else { return [] }
        return line.components(separatedBy: artistSeparators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && duration($0) == nil && !notArtists.contains($0.lowercased()) }
    }

    /// The length remarks carry, alone ("3:45") or beside the artist ("周杰伦·3:45"); nil when
    /// no segment of the remarks is a length.
    static func length(inRemarks text: String) -> Double? {
        text.components(separatedBy: "·").lazy.compactMap { duration($0) }.first
    }

    /// A length as remarks write it ("3:45", "1:02:03"), in seconds; nil for anything else.
    static func duration(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let seconds = parts.last.flatMap({ Double($0) }), seconds < 60 else { return nil }
        let total = parts.dropLast().reduce(0.0) { $0 * 60 + (Double($1) ?? 0) } * 60 + seconds
        return total > 0 ? total : nil
    }

    /// A name of the form "title - artist" (or reversed, when the credited artist says so) split into its two
    /// halves; the name whole, with the credited artists, when it is not of that form. A version suffix
    /// ("晴天 - Live") is part of the title, not an artist.
    static func split(_ name: String, credited: [String]) -> (title: String, artists: [String]) {
        let parts = name.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard parts.count >= 2, let last = parts.last, duration(last) == nil,
              isDJ(last) || MusicMatching.tags(in: "x - " + last).isEmpty else { return (name, credited) }
        let named = artists(last)
        guard credited.isEmpty else {
            // The artist is known: only a half that names them is cut ("Song - Remastered 2011" keeps its words).
            let known = Set(credited.map(MusicMatching.normalize))
            if known.contains(MusicMatching.normalize(parts[0])) { return (parts.dropFirst().joined(separator: " - "), credited) }
            if named.contains(where: { known.contains(MusicMatching.normalize($0)) }) { return (parts.dropLast().joined(separator: " - "), credited) }
            return (name, credited)
        }
        guard !named.isEmpty else { return (name, credited) }
        return (parts.dropLast().joined(separator: " - "), named)
    }

    /// "DJ阿卓" is an artist, though "DJ版" is a version.
    private static func isDJ(_ text: String) -> Bool { text.lowercased().hasPrefix("dj") && text.count > 2 && !text.hasSuffix("版") }

    static func track(_ video: Video, spider: MusicSpider) -> MusicTrack {
        let actors = video.credits?.filter { $0.role == .actor }.map(\.name) ?? []
        let credited = actors.isEmpty ? artists(video.remarks) : actors
        let (title, singers) = split(video.name.trimmingCharacters(in: .whitespacesAndNewlines), credited: credited)
        return MusicTrack(platform: .spider, songID: MusicSpiderReference.encode(["vod", spider.id, video.id]),
                          title: title, artists: singers, duration: length(inRemarks: video.remarks), artwork: video.poster)
    }

    static func track(_ episode: Episode, of video: Video, spider: MusicSpider) -> MusicTrack {
        let name = episode.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let (title, singers) = split(name, credited: [])
        return MusicTrack(platform: .spider, songID: MusicSpiderReference.encode(["ep", spider.id, video.id, episode.flag, episode.address]),
                          title: title, artists: singers, artwork: video.poster)
    }

    /// How many songs a video says it holds, when its remarks are that count alone ("歌曲9997首", "共 30 首", "120集"): a
    /// singer, a podcaster or a playlist among a search's songs, not a song by "歌曲9997首" (#6709).
    static func songCount(_ remarks: String) -> Int? {
        let names = "歌曲|单曲|單曲|曲目|音乐|音樂|声音|聲音|节目|節目|作品"
        let pattern = "^(?:共|\(names))?\\s*[:：]?\\s*\\d{1,7}\\s*(?:首|集|期)(?:\(names)|歌)?$"
        let text = remarks.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
        return Int(text[match].filter { $0.isASCII && $0.isNumber })
    }

    /// The video as a playlist to open, when it says it holds songs; nil for a song.
    static func playlist(_ video: Video, spider: MusicSpider) -> MusicCollection? {
        guard !video.isFolder, let count = songCount(video.remarks) else { return nil }
        return MusicCollection(kind: .playlist, platform: .spider, collectionID: MusicSpiderReference.encode(["vod", spider.id, video.id]),
                               title: video.displayName, subtitle: spider.name, artwork: video.poster, trackCount: count)
    }

    /// The episodes of a video's first line.
    static func firstLine(_ video: Video) -> [Episode] {
        guard let flag = video.episodes.first?.flag else { return [] }
        return video.episodes.filter { $0.flag == flag }
    }
}

/// A source's answer to a search, asked for once while songs and playlists are looked for side by side.
actor MusicSpiderSearches {
    static let shared = MusicSpiderSearches()
    private struct Search {
        let id = UUID()
        let task: Task<[Video], Error>
        var waiting = 0
    }
    private var running: [String: Search] = [:]

    func videos(_ spider: MusicSpider, query: String, page: Int) async throws -> [Video] {
        let key = MusicSpiderReference.encode([spider.id, String(page), query])
        var search = running[key] ?? Search(task: Task {
            try await MusicHTTP.withTimeout(MusicSpiderCatalog.seconds) { try await spider.client.list(category: nil, query: query, page: page) }.videos
        })
        search.waiting += 1
        running[key] = search
        let id = search.id, task = search.task
        defer { if running[key]?.id == id { running[key] = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { Task { await self.leave(key, id) } }
    }

    /// The source stops once nobody waits for its answer.
    private func leave(_ key: String, _ id: UUID) {
        guard running[key]?.id == id else { return }
        running[key]?.waiting -= 1
        if running[key]?.waiting == 0 { running.removeValue(forKey: key)?.task.cancel() }
    }
}

/// The sources marked music as one catalog: their search, their categories as Music page shelves, and the songs of
/// what they list. Each source answers in the CatVod way (home, category, detail, search, play), songs as videos.
public struct MusicSpiderCatalog: MusicCatalogSource, MusicCollectionSource, MusicBrowseSource {
    public let platform = MusicPlatform.spider
    let registry: MusicSpiders
    static let seconds: Double = 20
    /// Pages of a chart read when it opens.
    static let pages = 5
    /// Categories looked at for the Music page: a source's first ones are its charts.
    static let categoryLimit = 12

    public init(registry: MusicSpiders = .shared) { self.registry = registry }

    /// With none marked there is nothing to show, and that is no failure.
    public var mayBeEmpty: Bool { true }

    public func search(_ query: String, page: Int) async throws -> [MusicTrack] {
        try await each { spider in try await Self.songs(spider, query: query, page: page) }
    }

    /// One source's songs for `query`: its search, as on its video page.
    static func songs(_ spider: MusicSpider, query: String, page: Int = 1) async throws -> [MusicTrack] {
        try await MusicSpiderSearches.shared.videos(spider, query: query, page: page)
            .filter { !$0.isFolder && MusicSpiderItems.songCount($0.remarks) == nil }.map { MusicSpiderItems.track($0, spider: spider) }
    }

    /// Sources list songs when searched, and some a singer, a podcaster or a playlist among them, which open as one.
    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        guard kind == .playlist else { return [] }
        return try await each { spider in
            try await MusicSpiderSearches.shared.videos(spider, query: query, page: page).compactMap { MusicSpiderItems.playlist($0, spider: spider) }
        }
    }

    public func tracks(of collection: MusicCollection) async throws -> [MusicTrack] {
        guard let parts = MusicSpiderReference.decode(collection.collectionID), let spider = registry.item(parts[1]) else {
            throw MusicProviderError.noResource
        }
        switch parts[0] {
        case "cat":
            var tracks: [MusicTrack] = [], seen = Set<String>()
            for page in 1...Self.pages {
                let answer = try await MusicHTTP.withTimeout(Self.seconds) { try await spider.client.list(category: parts[2], query: "", page: page) }
                let found = answer.videos.map { MusicSpiderItems.track($0, spider: spider) }.filter { seen.insert($0.id).inserted }
                tracks += found
                guard !found.isEmpty, page < answer.pageCount, tracks.count < MusicCollections.trackLimit else { break }
            }
            return tracks
        case "home":
            // The source's own picks: its home lists them, with no category to ask.
            let home = try await MusicHTTP.withTimeout(Self.seconds) { try await spider.client.home() }
            return home.videos.filter { !$0.isFolder }.prefix(MusicCollections.trackLimit).map { MusicSpiderItems.track($0, spider: spider) }
        case "vod":
            let video = try await MusicHTTP.withTimeout(Self.seconds) { try await spider.client.detail(parts[2]) }
            return MusicSpiderItems.firstLine(video).prefix(MusicCollections.chapterLimit).map { MusicSpiderItems.track($0, of: video, spider: spider) }
        default:
            throw MusicProviderError.noResource
        }
    }

    /// For each source: its song categories (charts) as one shelf, and each category of playlists as its own.
    public func browseSections() async throws -> [MusicBrowseSection] {
        let spiders = registry.all
        guard !spiders.isEmpty else { return [] }
        let answers = await withTaskGroup(of: (Int, [MusicBrowseSection]).self) { group in
            for (index, spider) in spiders.enumerated() {
                group.addTask { (index, (try? await self.sections(spider)) ?? []) }
            }
            var answers: [Int: [MusicBrowseSection]] = [:]
            for await (index, sections) in group { answers[index] = sections }
            return answers
        }
        let sections = spiders.indices.flatMap { answers[$0] ?? [] }
        if sections.isEmpty { throw MusicProviderError.noResource }
        return sections
    }

    /// The source's picks (its home's list, 推荐) and its song categories (charts) as one shelf, each category of playlists as
    /// its own. `named` puts the source's name before each shelf's title, for a page that shows several sources.
    func sections(_ spider: MusicSpider, named: Bool = true) async throws -> [MusicBrowseSection] {
        let home = try await MusicHTTP.withTimeout(Self.seconds) { try await spider.client.home() }
        let prefix = named ? spider.name + " · " : ""
        var lists: [(id: String, name: String, reference: [String], videos: [Video]?)] = []
        let picks = home.videos.filter { !$0.isFolder }
        if !picks.isEmpty {
            let name = home.categories.first(where: \.isRecommendations).map { ContentText.display($0.name) } ?? L10n.text("Recommended")
            lists.append(("#home", name, ["home", spider.id, ""], picks))
        }
        for category in home.categories.filter({ !$0.isRecommendations }).prefix(Self.categoryLimit) {
            lists.append((category.id, ContentText.display(category.name), ["cat", spider.id, category.id], nil))
        }
        var charts: [MusicCollection] = [], shelves: [MusicBrowseSection] = []
        // One list after another: a source's script does one thing at a time anyway.
        for list in lists {
            var videos = list.videos ?? []
            if list.videos == nil {
                guard let page = try? await MusicHTTP.withTimeout(Self.seconds, { try await spider.client.list(category: list.id, query: "", page: 1) }) else { continue }
                videos = page.videos
            }
            guard let first = videos.first else { continue }
            // A list of playlists has videos with many episodes; a chart lists songs, one episode each.
            let details = try? await MusicHTTP.withTimeout(Self.seconds) { try await spider.client.detail(first.id) }
            if let details, MusicSpiderItems.firstLine(details).count > 1 {
                let items = videos.prefix(MusicBrowse.shelfSize).map { video in
                    MusicCollection(kind: .playlist, platform: .spider, collectionID: MusicSpiderReference.encode(["vod", spider.id, video.id]),
                                    title: video.displayName, subtitle: video.displayRemarks, artwork: video.poster)
                }
                shelves.append(MusicBrowseSection(id: "spider:\(spider.id):\(list.id)", title: prefix + list.name, collections: items))
            } else {
                charts.append(MusicCollection(kind: .playlist, platform: .spider, collectionID: MusicSpiderReference.encode(list.reference),
                                              title: list.name, subtitle: spider.name, artwork: first.poster))
            }
        }
        let chartShelf = charts.isEmpty ? [] : [MusicBrowseSection(id: "spider:\(spider.id):charts", title: prefix + L10n.text("Charts"), collections: charts)]
        return chartShelf + shelves
    }

    /// `body` for every source marked music, side by side, results in the subscription's order. Throws only when
    /// every one failed.
    private func each<T: Sendable>(_ body: @escaping @Sendable (MusicSpider) async throws -> [T]) async throws -> [T] {
        let spiders = registry.all
        guard !spiders.isEmpty else { return [] }
        var answers: [Int: [T]] = [:], failure: Error?
        await withTaskGroup(of: (Int, Result<[T], Error>).self) { group in
            for (index, spider) in spiders.enumerated() {
                group.addTask {
                    do { return (index, .success(try await body(spider))) } catch { return (index, .failure(error)) }
                }
            }
            for await (index, result) in group {
                switch result {
                case .success(let list): answers[index] = list
                case .failure(let error): failure = failure ?? error
                }
            }
        }
        if answers.isEmpty, let failure { throw MusicProviderError(failure) }
        return spiders.indices.flatMap { answers[$0] ?? [] }
    }
}

/// The sources marked music as a channel: a song from one plays from the address the source's `play` gives. Songs
/// from the music catalogs reach it too, when the channels before it failed: the resolver looks the song up in these
/// sources by title and artist (`MusicCompanionFinder`).
public struct MusicSpiderProvider: MusicStreamProvider {
    /// `.spider` for every source marked music; `spider:<id>` for one, placed on its own in the play order.
    public let id: MusicProviderID
    public let platforms: Set<MusicPlatform> = [.spider]
    let registry: MusicSpiders
    /// The one source this provider plays from, when it is one source's.
    let only: String?
    /// Within the resolver's eight seconds per channel: details, then the address.
    static let seconds: Double = 7.5

    public init?(registry: MusicSpiders = .shared, only: String? = nil) {
        guard !registry.all.isEmpty, only.map({ registry.item($0) != nil }) ?? true else { return nil }
        self.registry = registry; self.only = only
        id = only.map(MusicProviderID.spiderSource) ?? .spider
    }

    /// A spider song belongs to one source: one source's provider plays only its songs.
    public func serves(_ songID: String, platform: MusicPlatform) -> Bool {
        guard let only else { return true }
        return MusicSpiderReference.decode(songID)?[1] == only
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        guard serves(songID, platform: platform), let parts = MusicSpiderReference.decode(songID), let spider = registry.item(parts[1]) else {
            throw MusicProviderError.noResource
        }
        let channel = try await MusicHTTP.withTimeout(Self.seconds) { () -> Channel in
            let episode: Episode
            switch parts[0] {
            case "vod":
                let video = try await spider.client.detail(parts[2])
                guard let first = MusicSpiderItems.firstLine(video).first else { throw MusicProviderError.noResource }
                episode = first
            case "ep" where parts.count >= 5:
                episode = Episode(id: parts[4], name: "", address: parts[4], flag: parts[3], videoID: parts[2])
            default:
                throw MusicProviderError.noResource
            }
            return try await spider.client.playback(episode)
        }
        return ResolvedMusicStream(url: channel.url, headers: channel.headers, upstream: "spider:" + spider.name)
    }
}

extension AudioSources {
    /// Words in a source's name that mean songs, not books or radio: the Spider Sources page suggests these sources.
    static let musicWords = ["音乐", "音樂", "听歌", "歌曲", "舞曲", "Music", "music", "MUSIC"]

    public static func looksLikeMusic(name: String) -> Bool {
        !videoWords.contains(where: { name.localizedCaseInsensitiveContains($0) }) && musicWords.contains(where: { name.contains($0) })
    }
}
