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
}

/// Albums and playlists in a catalog: search, and their tracks.
public protocol MusicCollectionSource: Sendable {
    var platform: MusicPlatform { get }
    func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection]
    /// The tracks in order, at most `MusicCollections.trackLimit`.
    func tracks(of collection: MusicCollection) async throws -> [MusicTrack]
}

public enum MusicCollections {
    /// A playlist can hold thousands of songs; a queue this long is plenty to play through.
    public static let trackLimit = 500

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

/// The album a song is on, as its page opens (Go to Album, #3862): from the album ID the song's catalog listed, or else
/// (a song saved before those were kept, or one only Migu or Kuwo listed) by searching albums for its album and artist.
public enum MusicAlbumLookup {
    /// The catalogs whose album pages open, in the order tried.
    public static let platforms: [MusicPlatform] = [.qq, .netease]

    /// Whether Go to Album has anything to look for: a catalog song that names its album.
    public static func canLook(_ track: MusicTrack) -> Bool {
        track.source == nil && !(track.album ?? "").isEmpty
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
