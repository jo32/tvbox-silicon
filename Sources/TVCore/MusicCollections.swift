import Foundation

/// What a music search looks for.
public enum MusicSearchKind: String, Codable, Sendable, CaseIterable, Hashable {
    /// `top` is songs, albums and playlists at once, for results in rows, as Music on the Mac and
    /// Spotify on Apple TV show them. `artists` is the songs of the artist the query names (#649).
    case songs, albums, playlists, top, artists
    /// One kind each; `top` is all of them.
    public static let filters: [MusicSearchKind] = [.songs, .artists, .albums, .playlists]
    public var name: String {
        switch self {
        case .top: L10n.text("All")
        case .songs: L10n.text("Songs")
        case .artists: L10n.text("Artists")
        case .albums: L10n.text("Albums")
        case .playlists: L10n.text("Playlists")
        }
    }
    public var collectionKind: MusicCollection.Kind? {
        switch self {
        case .songs, .top, .artists: nil
        case .albums: .album
        case .playlists: .playlist
        }
    }
}

/// An album or a playlist in one catalog. Its tracks are fetched when opened.
public struct MusicCollection: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable, Hashable { case album, playlist }
    public var kind: Kind
    public var platform: MusicPlatform
    public var collectionID: String
    public var title: String
    /// The artist of an album, the creator of a playlist.
    public var subtitle: String?
    public var artwork: URL?
    public var trackCount: Int?
    /// An album's release year.
    public var year: String?
    public init(kind: Kind, platform: MusicPlatform, collectionID: String, title: String, subtitle: String? = nil,
                artwork: URL? = nil, trackCount: Int? = nil, year: String? = nil) {
        self.kind = kind; self.platform = platform; self.collectionID = collectionID; self.title = title
        self.subtitle = subtitle.flatMap { $0.isEmpty ? nil : $0 }; self.artwork = artwork
        self.trackCount = trackCount.flatMap { $0 > 0 ? $0 : nil }; self.year = year.flatMap { $0.isEmpty ? nil : $0 }
    }
    public var id: String { platform.rawValue + ":" + kind.rawValue + ":" + collectionID }

    var releaseYear: Int? {
        guard let year, let value = Int(year.prefix(4)), value > 0 else { return nil }
        return value
    }
}

/// Albums and playlists in a catalog: search, and their tracks.
public protocol MusicCollectionSource: Sendable {
    var platform: MusicPlatform { get }
    func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection]
    /// The tracks in order, at most `MusicCollections.trackLimit` (an album: `albumLimit`).
    func tracks(of collection: MusicCollection) async throws -> [MusicTrack]
}

public enum MusicCollections {
    /// A playlist can hold thousands of songs; a queue this long is plenty to play through.
    public static let trackLimit = 500
    /// A catalog's album, whole: QQ Music lists audiobooks as albums of thousands of chapters (#11140).
    public static let albumLimit = 6000
    /// One title's chapters on a source: an audiobook runs past a thousand, and the rest could not be reached (#8770).
    public static let chapterLimit = 3000

    /// Best first: the title the query names, then the artist or creator who is the whole query (by name, or by pinyin
    /// typed in Latin letters: "xufei" is 许飞), then titles holding the query, then an owner the query mentions;
    /// ties keep catalog order. An artist's own albums come before someone else's titled "… ft. Xufei Gao".
    public static func rank(_ collections: [MusicCollection], query: String) -> [MusicCollection] {
        let core = MusicMatching.coreQuery(query)
        let scores: [Int] = collections.map { collection in
            let title = MusicMatching.normalize(collection.title)
            let owner = MusicMatching.normalize(collection.subtitle ?? "")
            var score = 0
            if title == core { score = 100 }
            else if !title.isEmpty && core.contains(title) && !owner.isEmpty && core.contains(owner) { score = 110 }
            else if !core.isEmpty && MusicMatching.names(core, artist: collection.subtitle ?? "", whole: true) { score = 70 }
            else if !title.isEmpty && (core.contains(title) || title.contains(core)) { score = 60 }
            else if MusicMatching.mentions(core, artist: collection.subtitle ?? "") { score = 40 }
            return score
        }
        let order: [Int] = collections.indices.sorted { (a: Int, b: Int) -> Bool in scores[a] == scores[b] ? a < b : scores[a] > scores[b] }
        return order.map { collections[$0] }
    }
}

/// The order of album search results (#2559).
public enum MusicAlbumSearchOrder: CaseIterable, Sendable {
    case relevance, newestFirst, oldestFirst

    public var name: String {
        switch self {
        case .relevance: L10n.text("Default")
        case .newestFirst: L10n.text("Newest First")
        case .oldestFirst: L10n.text("Oldest First")
        }
    }

    /// Albums of the same year keep their search rank, as do the undated ones at the end.
    public func sorted(_ albums: [MusicCollection]) -> [MusicCollection] {
        guard self != .relevance else { return albums }
        let undated = self == .newestFirst ? Int.min : Int.max
        let years = albums.map { $0.releaseYear ?? undated }
        return albums.indices.sorted { a, b in
            if years[a] == years[b] { return a < b }
            return self == .newestFirst ? years[a] > years[b] : years[a] < years[b]
        }.map { albums[$0] }
    }
}

/// The album a song is on, as its page opens (Go to Album, #3862): from the album ID the song's catalog listed, or else
/// (a song saved before those were kept, or one only Migu or Kuwo listed) by searching albums for its album and artist.
public enum MusicAlbumLookup {
    /// The catalogs whose album pages open, in the order tried.
    public static let platforms: [MusicPlatform] = [.qq, .netease]

    /// Whether Go to Album has anything to look for: a catalog song that names its album.
    public static func canLook(_ track: MusicTrack) -> Bool {
        track.source == nil && !(track.album ?? "").isEmpty
    }

    /// Whether a song has an album identifier that makes its cover a navigation target.
    public static func hasAlbumID(_ track: MusicTrack) -> Bool {
        canLook(track) && track.albumIDs?.values.contains(where: { !$0.isEmpty }) == true
    }

    /// The album from an ID the song carries, without a request.
    public static func known(_ track: MusicTrack) -> MusicCollection? {
        // A song of the listener's own server or folder opens its album there, never a catalog's.
        if canLook(track), let title = track.album, let platform = [MusicPlatform.server, .local].first(where: { track.albumIDs?[$0] != nil }),
           let id = track.albumIDs?[platform] {
            return MusicCollection(kind: .album, platform: platform, collectionID: id, title: title, subtitle: track.artistLine, artwork: track.artwork)
        }
        guard canLook(track), !track.isOwn, let title = track.album, let ids = track.albumIDs,
              let platform = platforms.first(where: { ids[$0] != nil }), let id = ids[platform] else { return nil }
        return MusicCollection(kind: .album, platform: platform, collectionID: id, title: title,
                               subtitle: track.artistLine, artwork: track.artwork)
    }

    /// The album, from an ID the song carries, or else the first catalog whose album search lists it.
    public static func find(_ track: MusicTrack, in sources: [any MusicCollectionSource]) async -> MusicCollection? {
        if let known = known(track) { return known }
        guard canLook(track), !track.isOwn, let title = track.album else { return nil }
        let query = ([title] + track.artists.prefix(1)).joined(separator: " ")
        for platform in platforms {
            guard let source = sources.first(where: { $0.platform == platform }),
                  let albums = try? await source.searchCollections(query, kind: .album, page: 1) else { continue }
            if Task.isCancelled { return nil }
            if let album = best(albums, for: track) { return album }
        }
        return nil
    }

    /// The album named as the song names it, by one of its artists: catalogs list other artists' albums of that name
    /// ("Greatest Hits"), which are not this song's.
    static func best(_ albums: [MusicCollection], for track: MusicTrack) -> MusicCollection? {
        let title = MusicMatching.normalize(track.album ?? "")
        let artists = track.artists.map(MusicMatching.normalize).filter { !$0.isEmpty }
        guard !title.isEmpty else { return nil }
        return albums.first { album in
            guard album.kind == .album, MusicMatching.normalize(album.title) == title else { return false }
            let owner = MusicMatching.normalize(album.subtitle ?? "")
            return owner.isEmpty || artists.isEmpty || artists.contains { owner.contains($0) || $0.contains(owner) }
        }
    }
}

/// An artist's own releases, for their page and an album's More by This Artist (#7269): what an album search for the
/// name finds in the first catalog that answers, kept to releases the artist is credited on, one of each, newest first,
/// albums apart from EPs and singles.
public struct MusicDiscography: Hashable, Sendable {
    public var albums: [MusicCollection]
    /// Releases of `shortRelease` songs or fewer.
    public var singles: [MusicCollection]
    public var count: Int { albums.count + singles.count }
    public var isEmpty: Bool { albums.isEmpty && singles.isEmpty }
    /// Everything, albums first.
    public var all: [MusicCollection] { albums + singles }

    public static let empty = MusicDiscography(albums: [], singles: [])
    /// Apple Music and Spotify call a release of up to six songs an EP or a single.
    public static let shortRelease = 6
    /// Search pages read; QQ Music lists 20 albums to a page.
    public static let pages = 2

    /// Release years by title (`MusicMatching.baseTitle`), for songs no catalog dated.
    private let years: [String: Int]

    public init(albums: [MusicCollection], singles: [MusicCollection]) {
        self.albums = albums; self.singles = singles
        var years: [String: Int] = [:]
        for release in albums + singles {
            guard let year = release.year.flatMap({ Int($0.prefix(4)) }) else { continue }
            years[MusicMatching.baseTitle(release.title)] = years[MusicMatching.baseTitle(release.title)] ?? year
        }
        self.years = years
    }

    /// The year of the artist's release named `album`.
    public func year(ofAlbum album: String?) -> Int? {
        guard let album, !album.isEmpty else { return nil }
        return years[MusicMatching.baseTitle(album)]
    }

    /// The artist's releases among `found`: one of the artists each credits is the artist (by name, whole), the same
    /// title once for an album and once for a single (the album's "(Explicit)" copy, or a deluxe one, is left out), newest
    /// first. A release with no year comes after the dated ones, in the order found.
    public static func of(_ artist: String, in found: [MusicCollection]) -> MusicDiscography {
        let name = MusicMatching.normalize(artist)
        guard !name.isEmpty else { return .empty }
        var seen = Set<String>(), kept: [MusicCollection] = []
        for collection in found where collection.kind == .album {
            let owners = (collection.subtitle ?? "").components(separatedBy: " / ").map(MusicMatching.normalize)
            guard owners.contains(name), seen.insert("\(isShort(collection))|\(MusicMatching.baseTitle(collection.title))").inserted else { continue }
            kept.append(collection)
        }
        let sorted = kept.indices.sorted { a, b in
            let (x, y) = (kept[a].year ?? "", kept[b].year ?? "")
            return x == y ? a < b : x > y
        }.map { kept[$0] }
        return MusicDiscography(albums: sorted.filter { !isShort($0) }, singles: sorted.filter(isShort))
    }

    static func isShort(_ collection: MusicCollection) -> Bool {
        collection.trackCount.map { $0 <= shortRelease } ?? false
    }

    /// The releases from the first of `MusicAlbumLookup.platforms` that lists any: its album pages open.
    public static func load(_ artist: String, from sources: [any MusicCollectionSource]) async -> MusicDiscography {
        for platform in MusicAlbumLookup.platforms {
            guard let source = sources.first(where: { $0.platform == platform }) else { continue }
            var found: [MusicCollection] = []
            for page in 1...pages {
                guard let more = try? await source.searchCollections(artist, kind: .album, page: page), !more.isEmpty else { break }
                found += more
            }
            if Task.isCancelled { return .empty }
            let discography = of(artist, in: found)
            if !discography.isEmpty { return discography }
        }
        return .empty
    }
}

/// The order of an artist's All Songs (#7269).
public enum MusicArtistSongOrder: String, CaseIterable, Sendable {
    /// As the artist page ranks them: Apple Music's top songs first, then as the catalogs found them.
    case popular
    /// Newest release first; a song whose year no catalog gave comes last, in popular order.
    case latest

    public var name: String {
        switch self {
        case .popular: L10n.text("Popular")
        case .latest: L10n.text("Latest")
        }
    }

    /// A song's year is its catalog's, or else its album's among the artist's releases: QQ Music dates its songs, the
    /// other catalogs don't.
    public func sorted(_ tracks: [MusicTrack], releases: MusicDiscography? = nil) -> [MusicTrack] {
        switch self {
        case .popular: return tracks
        case .latest:
            let years = tracks.map { Self.year($0, releases) ?? .min }
            return tracks.indices.sorted { a, b in years[a] == years[b] ? a < b : years[a] > years[b] }.map { tracks[$0] }
        }
    }

    /// Whether Latest would order these at all: one of them has a year.
    public static func canDate(_ tracks: [MusicTrack], releases: MusicDiscography?) -> Bool {
        tracks.contains { year($0, releases) != nil }
    }

    static func year(_ track: MusicTrack, _ releases: MusicDiscography?) -> Int? {
        track.year ?? releases?.year(ofAlbum: track.album)
    }
}

/// Catalog text sometimes carries search highlighting (`<em>…</em>`) and HTML entities.
enum MusicText {
    static func plain(_ text: String) -> String {
        entities(text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// QQ's lyrics escape apostrophes and the like.
    static func entities(_ text: String) -> String {
        var value = text
        for (entity, character) in [("&apos;", "'"), ("&#39;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: entity, with: character)
        }
        return value
    }
}
