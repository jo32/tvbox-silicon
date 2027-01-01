import Foundation

/// An artist the listener liked from their page (#5389): Liked Artists on the Music page lists them, newest first.
public struct MusicLikedArtist: Identifiable, Codable, Hashable, Sendable {
    public var name: String
    /// Their picture, from Apple Music's catalog, once their page found one.
    public var artwork: URL?
    public var liked: Date

    public init(name: String, artwork: URL? = nil, liked: Date = Date()) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines); self.artwork = artwork; self.liked = liked
    }

    /// One artist however the catalogs spell their name's width and case ("Ｊａｙ" and "jay").
    public var id: String { Self.key(name) }

    public static func key(_ name: String) -> String {
        let folded = MusicMatching.normalize(name)
        return folded.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : folded
    }
}

/// How Liked Songs are ordered (#5536): as they were liked, newest or oldest first (#11756, as a playlist's page
/// offers), or by title, artist or album, the last two under a heading for each artist or album.
public enum MusicLikedOrder: String, CaseIterable, Codable, Sendable {
    case added, addedOldest, title, artist, album

    public var name: String {
        switch self {
        case .added: L10n.text("Date Added") + " · " + L10n.text("Newest First")
        case .addedOldest: L10n.text("Date Added") + " · " + L10n.text("Oldest First")
        case .title: L10n.text("Title")
        case .artist: L10n.text("Artist")
        case .album: L10n.text("Album")
        }
    }

    public var symbol: String {
        switch self {
        case .added, .addedOldest: "calendar"
        case .title: "textformat"
        case .artist: "music.mic"
        case .album: "square.stack"
        }
    }
}

/// Liked songs under one heading: an artist's, an album's, or none (`title` nil) when the order has no headings.
public struct MusicLikedGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String?
    public let tracks: [MusicTrack]
}

/// An artist among the liked songs, with how many of them are theirs, for the artist filter (#5536).
public struct MusicLikedArtistCount: Identifiable, Equatable, Sendable {
    public let name: String
    public let count: Int
    public var id: String { MusicLikedArtist.key(name) }
}

/// Sorting, grouping and filtering Liked Songs (#5536). Chinese names sort by their pinyin among Latin ones, as
/// Music sorts them: 周杰伦 (zhoujielun) comes after Taylor Swift.
public enum MusicLikedArrangement {
    /// The songs in `order`, narrowed to one artist's when `artist` names one (by `MusicLikedArtist.key`).
    public static func groups(_ tracks: [MusicTrack], order: MusicLikedOrder, artist: String? = nil) -> [MusicLikedGroup] {
        let shown = artist.map { wanted in tracks.filter { $0.artists.contains { MusicLikedArtist.key($0) == wanted } } } ?? tracks
        switch order {
        case .added, .addedOldest:
            // Liked songs arrive newest first, so oldest first is the same list read back.
            let listed = order == .added ? shown : Array(shown.reversed())
            return shown.isEmpty ? [] : [MusicLikedGroup(id: "all", title: nil, tracks: listed)]
        case .title:
            return shown.isEmpty ? [] : [MusicLikedGroup(id: "all", title: nil, tracks: sorted(shown, by: \.title))]
        case .artist:
            return grouped(shown, heading: { $0.artists.first(where: { !$0.isEmpty }) }, unknown: L10n.text("Unknown Artist"))
        case .album:
            return grouped(shown, heading: { $0.album }, unknown: L10n.text("Unknown Album"))
        }
    }

    /// Every artist singing the songs, the most liked first, then by name. A song sung by two counts for both.
    public static func artists(in tracks: [MusicTrack]) -> [MusicLikedArtistCount] {
        var counts: [String: (name: String, count: Int)] = [:]
        for track in tracks {
            for name in Set(track.artists.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty {
                let key = MusicLikedArtist.key(name)
                counts[key] = (counts[key]?.name ?? name, (counts[key]?.count ?? 0) + 1)
            }
        }
        return counts.values.map { MusicLikedArtistCount(name: $0.name, count: $0.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : precedes($0.name, $1.name) }
    }

    /// Headings in name order, songs under each by title; songs naming none go last, under `unknown`.
    private static func grouped(_ tracks: [MusicTrack], heading: (MusicTrack) -> String?, unknown: String) -> [MusicLikedGroup] {
        var names: [String: String] = [:]
        var members: [String: [MusicTrack]] = [:]
        var missing: [MusicTrack] = []
        for track in tracks {
            guard let name = heading(track)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { missing.append(track); continue }
            let key = MusicLikedArtist.key(name)
            if names[key] == nil { names[key] = name }
            members[key, default: []].append(track)
        }
        var groups = names.sorted { precedes($0.value, $1.value) }.map { key, name in
            MusicLikedGroup(id: "group:" + key, title: name, tracks: sorted(members[key] ?? [], by: \.title))
        }
        if !missing.isEmpty { groups.append(MusicLikedGroup(id: "unknown", title: unknown, tracks: sorted(missing, by: \.title))) }
        return groups
    }

    private static func sorted(_ tracks: [MusicTrack], by field: KeyPath<MusicTrack, String>) -> [MusicTrack] {
        // Keys worked out once per song: a pinyin transform per comparison made a long list slow to sort.
        let keys = tracks.map { sortKey($0[keyPath: field]) }
        return tracks.indices.sorted { a, b in
            keys[a] != keys[b] ? keys[a] < keys[b] : a < b
        }.map { tracks[$0] }
    }

    static func precedes(_ a: String, _ b: String) -> Bool {
        let x = sortKey(a), y = sortKey(b)
        return x != y ? x < y : a < b
    }

    /// Han characters as pinyin, everything folded to lowercase letters and digits; names with neither sort last.
    static func sortKey(_ text: String) -> String {
        let key = MusicMatching.pinyin(text) ?? MusicMatching.normalize(text)
        return key.isEmpty ? "\u{10FFFF}" + text : key
    }
}
