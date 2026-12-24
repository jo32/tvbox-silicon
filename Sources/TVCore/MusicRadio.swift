import Foundation

/// Songs a catalog lists as like a song: its own recommendations, not a guess from titles.
public protocol MusicSimilarSource: Sendable {
    func similar(to track: MusicTrack) async throws -> [MusicTrack]
}

/// The catalogs' "similar songs", asked through the recommended sources' music script (`CloudMusic`), which knows which
/// catalogs keep such lists and how to ask them. The script's contract: `similar(flag, id)` with `flag` the JSON
/// `{platform, number?}` (`number`: QQ Music's numeric song ID, when known) answers `{list: [song]}` or `{error, detail?}`,
/// each song `{platform, id, title, artists, album?, albumID?, duration?, artwork?, number?, year?}`. An empty list is an
/// answer: the catalog has none for the song. A subscription whose script predates it fails, and the radio searches instead.
public struct CloudMusicSimilar: MusicSimilarSource {
    let api: String
    /// The catalogs asked, when the song has an ID in them.
    static let platforms: [MusicPlatform] = [.qq, .netease]

    public init?(listing: CloudMusic.Listing? = CloudMusic.current) {
        guard let listing else { return nil }
        api = listing.api
    }

    public func similar(to track: MusicTrack) async throws -> [MusicTrack] {
        let asks = Self.platforms.compactMap { platform in track.ids[platform].map { (platform, $0) } }
        guard !asks.isEmpty else { return [] }
        let number = track.qqSongID
        let answers = await withTaskGroup(of: (Int, Result<[MusicTrack], Error>).self) { group in
            for (index, ask) in asks.enumerated() {
                group.addTask {
                    do { return (index, .success(try await self.ask(ask.0, ask.1, number: ask.0 == .qq ? number : nil))) } catch { return (index, .failure(error)) }
                }
            }
            var answers = [Result<[MusicTrack], Error>?](repeating: nil, count: asks.count)
            for await (index, answer) in group { answers[index] = answer }
            return answers.compactMap { $0 }
        }
        let lists = answers.compactMap { try? $0.get() }
        if lists.isEmpty, case .failure(let error)? = answers.first { throw error }
        // QQ's list first: the catalogs merge in that order elsewhere too, its entries carrying durations and covers.
        return MusicMatching.merge(lists)
    }

    private func ask(_ platform: MusicPlatform, _ songID: String, number: String?) async throws -> [MusicTrack] {
        var asked: [String: JSONValue] = ["platform": .string(platform.rawValue)]
        if let number, !number.isEmpty { asked["number"] = .string(number) }
        let flag = String(decoding: try JSONEncoder().encode(asked), as: UTF8.self)
        let site = Site(key: "music.similar", name: "similar", type: 3, api: api,
                        raw: ["yingxia": .object(["builtin": .bool(true)]), "ext": .object([:])])
        let reply: [String: JSONValue]
        do {
            reply = try await ScriptRuntime.shared.request(site: site, scriptURL: try WebAddress.resolve(api, relativeTo: CloudSources.address),
                                                           params: ["similar": songID, "flag": flag], http: HTTPClient(), origin: CloudSources.address)
        } catch { throw MusicProviderError.invalidResponse("similar script") }
        return try Self.tracks(reply)
    }

    static func tracks(_ reply: [String: JSONValue]) throws -> [MusicTrack] {
        if let failure = reply["error"]?.string { throw MusicProviderError.invalidResponse("similar: " + failure) }
        return (reply["list"]?.array ?? []).compactMap(track)
    }

    /// One song of the script's list; only the four catalogs' songs, which the channels play.
    static func track(_ song: JSONValue) -> MusicTrack? {
        guard let platform = song["platform"]?.string.flatMap(MusicPlatform.init(rawValue:)), [.qq, .netease, .migu, .kuwo].contains(platform),
              let id = song["id"]?.string, !id.isEmpty,
              let title = song["title"]?.string.map(MusicText.plain), !title.isEmpty else { return nil }
        var track = MusicTrack(platform: platform, songID: id, title: title,
                               artists: (song["artists"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty },
                               album: song["album"]?.string, duration: song["duration"]?.double,
                               artwork: song["artwork"]?.string.flatMap(URL.init(string:)))
        if let album = song["albumID"]?.string, !album.isEmpty { track.albumIDs = [platform: album] }
        if platform == .qq, let number = song["number"]?.string, !number.isEmpty { track.qqSongID = number }
        track.year = song["year"]?.int.flatMap { $0 > 1900 ? $0 : nil }
        return track
    }
}

/// Similar Songs (#7286): a queue started from one song that keeps filling with songs like it as it plays. Each batch
/// comes from the catalogs' own similar-songs lists for the song playing and the song it started from; when they have
/// none, from the same artist's most played songs and songs of the same style (genre and language, where the catalog
/// names them). Never a song already queued or played in the last hours, nor another version or copy of one.
public struct MusicRadio: Sendable {
    /// Songs added at a time.
    public static let batch = 10
    /// More are found once this few songs are left after the one playing.
    public static let lowWater = 3
    /// Songs played this recently are not queued again.
    public static let recentWindow: TimeInterval = 6 * 3600

    let similar: (any MusicSimilarSource)?
    let catalogs: [any MusicCatalogSource]

    public init(similar: (any MusicSimilarSource)?, catalogs: [any MusicCatalogSource]) {
        self.similar = similar; self.catalogs = catalogs
    }

    /// The catalogs searched when the similar-songs lists run dry: the two whose results carry popularity order,
    /// durations and (QQ) genres.
    public static func defaultCatalogs(transport: MusicTransport = URLSessionMusicTransport(), health: MusicHealth = .shared) -> [any MusicCatalogSource] {
        [QQMusicCatalog(transport: transport), NeteaseMusicCatalog(transport: transport, health: health)]
    }

    /// Up to `count` songs to queue. `seeds`: the songs to start from, the one playing first, then the one the radio
    /// started from. `avoiding`: the queue and the songs played recently.
    public func more(seeds: [MusicTrack], avoiding: [MusicTrack], count: Int = batch) async -> [MusicTrack] {
        var seeds = seeds.filter { $0.source == nil }
        seeds = seeds.enumerated().filter { item in !seeds.prefix(item.offset).contains { $0.id == item.element.id } }.map(\.element)
        guard let lead = seeds.first else { return [] }
        var found: [MusicTrack] = []
        func add(_ candidates: [MusicTrack], limit: Int = .max) {
            let fresh = Self.fresh(candidates, seed: lead, avoiding: avoiding + found)
            found += fresh.prefix(max(0, min(limit, count - found.count)))
        }
        if let similar {
            for seed in seeds.prefix(2) where found.count < count {
                if let list = try? await similar.similar(to: seed) { add(list) }
            }
        }
        if found.count < count {
            // Half from the artist at most, so a batch is not one artist's songs; the style's songs fill the rest.
            let byArtist = await artistSongs(lead)
            add(byArtist, limit: max(1, (count - found.count) / 2))
            add(await styleSongs(lead))
            add(byArtist)
        }
        return Self.spread(found)
    }

    /// The artist's songs, most played first (the catalogs list a name's search results so).
    func artistSongs(_ seed: MusicTrack) async -> [MusicTrack] {
        guard let artist = seed.separateArtists.first else { return [] }
        return MusicMatching.byArtist(await search(artist), query: artist)
    }

    /// Songs of the seed's genre (and language, when both are named), found by the genre's name. Only catalogs that name
    /// a song's genre can say; nothing for a seed whose genre no catalog named.
    func styleSongs(_ seed: MusicTrack) async -> [MusicTrack] {
        guard let genre = seed.genre else { return [] }
        let found = await search(Self.styleQuery(genre), page: Int.random(in: 1...3))
        return found.filter { $0.genre == genre && (seed.language == nil || $0.language == nil || $0.language == seed.language) }
    }

    /// What the catalogs (Chinese ones) call the genre.
    static func styleQuery(_ genre: MusicGenre) -> String {
        switch genre {
        case .pop: "流行"
        case .rock: "摇滚"
        case .hipHop: "说唱"
        case .rnb: "R&B"
        case .electronic: "电子"
        case .folk: "民谣"
        case .jazz: "爵士"
        case .blues: "蓝调"
        case .classical: "古典"
        case .country: "乡村"
        case .latin: "拉丁"
        case .metal: "金属"
        case .reggae: "雷鬼"
        case .soundtrack: "影视原声"
        case .newAge: "轻音乐"
        }
    }

    private func search(_ query: String, page: Int = 1) async -> [MusicTrack] {
        let catalogs = catalogs
        return await withTaskGroup(of: (Int, [MusicTrack]).self) { group in
            for (index, catalog) in catalogs.enumerated() {
                group.addTask { (index, (try? await catalog.search(query, page: page)) ?? []) }
            }
            var lists = [[MusicTrack]](repeating: [], count: catalogs.count)
            for await (index, list) in group { lists[index] = list }
            return MusicMatching.merge(lists)
        }
    }

    /// Of `candidates`, those the radio may queue, in their order: catalog songs only; not the seed, nor any song in
    /// `avoiding`, nor another copy or version of one (same title and an artist in common); the original recording
    /// unless the seed is itself a live or other version; no clips under a minute; each once.
    public static func fresh(_ candidates: [MusicTrack], seed: MusicTrack, avoiding: [MusicTrack]) -> [MusicTrack] {
        var taken = [Key(seed)] + avoiding.map(Key.init)
        var kept: [MusicTrack] = []
        for track in candidates {
            guard track.source == nil, !track.ids.isEmpty, track.ids.keys.allSatisfy(catalogPlatforms.contains),
                  track.tags.isSubset(of: seed.tags), (track.duration ?? 60) >= 60 else { continue }
            let key = Key(track)
            guard !taken.contains(where: { $0.same(as: key) }) else { continue }
            taken.append(key)
            kept.append(track)
        }
        return kept
    }
    static let catalogPlatforms: Set<MusicPlatform> = [.qq, .netease, .migu, .kuwo]

    /// What tells two songs apart, worked out once per song.
    private struct Key {
        let ids: [MusicPlatform: String]
        let title: String
        let artists: Set<String>
        init(_ track: MusicTrack) {
            ids = track.ids
            title = MusicMatching.baseTitle(track.title)
            artists = Set(track.separateArtists.map(MusicMatching.normalize)).subtracting([""])
        }
        func same(as other: Key) -> Bool {
            if ids.contains(where: { other.ids[$0.key] == $0.value }) { return true }
            return title == other.title && !artists.isDisjoint(with: other.artists)
        }
    }

    /// The same songs, reordered so one artist's songs don't follow each other where another's can come between.
    public static func spread(_ tracks: [MusicTrack]) -> [MusicTrack] {
        func lead(_ track: MusicTrack) -> String { track.separateArtists.first.map(MusicMatching.normalize) ?? "" }
        var left = tracks, spread: [MusicTrack] = []
        while !left.isEmpty {
            let last = spread.last.map(lead)
            let next = left.firstIndex { lead($0) != last } ?? 0
            spread.append(left.remove(at: next))
        }
        return spread
    }
}

/// How many more times a Similar Songs queue that ran out of songs waits for a batch (#9162). Once the last song ends
/// nothing plays, and iOS suspends an app in the background within seconds (`MusicPlaybackSession.Phase`); a batch asked
/// for then has its requests cut off with the app, and its empty answer says nothing about the catalogs. A queue with
/// songs still to play is not waiting: an empty batch there is a real end (#7286) and the radio stops.
public struct MusicRadioWait: Equatable, Sendable {
    /// Asks after an empty batch. A batch asks two catalogs at once and takes seconds; three asks cover the time iOS
    /// needs to suspend the app and to answer again once the screen is unlocked.
    public static let limit = 3
    /// How many times the queue has asked again.
    public private(set) var asked = 0

    public init() {}

    /// Whether the queue asks again; counted, so a catalog with nothing left ends the radio after `limit` asks.
    public mutating func next() -> Bool {
        guard asked < Self.limit else { return false }
        asked += 1
        return true
    }
}
