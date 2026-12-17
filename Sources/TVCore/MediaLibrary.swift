import Foundation

/// A library of an Emby or Jellyfin server, as the server's home shows it (#7237, #6322, #5154): its name, its picture,
/// and what it holds (`CollectionType`).
public struct MediaLibrary: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// The server's `CollectionType`, lowercased: movies, tvshows, musicvideos, homevideos, boxsets; empty for a mixed one.
    public let kind: String
    /// The library's own picture, sized for a tile. Its address has no token (`MediaServerArtwork`).
    public let artwork: URL?

    public init(id: String, name: String, kind: String, artwork: URL? = nil) {
        self.id = id; self.name = name; self.kind = kind.lowercased(); self.artwork = artwork
    }

    /// A film, series or music video library: it lists its titles as a poster wall, a page at a time, in the order the
    /// viewer picks. Other libraries (home videos, mixed folders) list folder by folder, as their files are kept.
    public var listsTitles: Bool { Emby.itemTypes[kind] != nil }

    /// The orders that fit the library: the latest episode's date only means something for series.
    public var sorts: [MediaLibrarySort] { MediaLibrarySort.allCases.filter { $0 != .latestEpisode || kind == "tvshows" } }
}

/// What a library's titles can be ordered by (#7118, #6014, #2336, #4303), as the servers' own apps offer.
public enum MediaLibrarySort: String, CaseIterable, Hashable, Sendable {
    case name, dateAdded, latestEpisode, releaseDate, year, rating

    /// The server's `SortBy`, then the name, so titles that tie keep one order from page to page.
    var field: String {
        let first = switch self {
        case .name: "SortName"
        case .dateAdded: "DateCreated"
        case .latestEpisode: "DateLastContentAdded"
        case .releaseDate: "PremiereDate"
        case .year: "ProductionYear"
        case .rating: "CommunityRating"
        }
        return self == .name ? first : first + ",SortName"
    }

    /// The order a sort starts in when picked: names from A, dates, years and ratings from the newest or highest.
    public var ascendsFirst: Bool { self == .name }

    /// Its name in the menu, an English key of Localizable.strings.
    public var title: String {
        switch self {
        case .name: "Name"
        case .dateAdded: "Date Added"
        case .latestEpisode: "Latest Episode"
        case .releaseDate: "Release Date"
        case .year: "Year"
        case .rating: "Rating"
        }
    }
}

/// A library's order: what it sorts by, and which way.
public struct MediaLibraryOrder: Hashable, Sendable {
    public var sort: MediaLibrarySort
    public var ascending: Bool
    public init(sort: MediaLibrarySort, ascending: Bool) { self.sort = sort; self.ascending = ascending }
    /// The servers' own default: by name, from A.
    public static let standard = MediaLibraryOrder(sort: .name, ascending: true)

    /// "dateAdded-desc", as it is kept.
    var text: String { sort.rawValue + (ascending ? "-asc" : "-desc") }
    init?(text: String) {
        let parts = text.split(separator: "-")
        guard parts.count == 2, let sort = MediaLibrarySort(rawValue: String(parts[0])), ["asc", "desc"].contains(parts[1]) else { return nil }
        self.init(sort: sort, ascending: parts[1] == "asc")
    }
}

/// Each library's order, remembered by server and library (#6014). A library left in the standard order keeps nothing,
/// and a few hundred at most are kept, so the setting can't grow without end as servers come and go.
public enum MediaLibraryOrders {
    static let key = "mediaLibraryOrders"
    static let limit = 300

    public static func order(server: String, library: String, defaults: UserDefaults = .standard) -> MediaLibraryOrder {
        let kept = (defaults.dictionary(forKey: key) as? [String: String])?[server + "|" + library]
        return kept.flatMap(MediaLibraryOrder.init(text:)) ?? .standard
    }

    public static func set(_ order: MediaLibraryOrder, server: String, library: String, defaults: UserDefaults = .standard) {
        var kept = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let name = server + "|" + library
        kept[name] = order == .standard ? nil : order.text
        if kept.count > limit { for extra in kept.keys.sorted().prefix(kept.count - limit) where extra != name { kept[extra] = nil } }
        defaults.set(kept, forKey: key)
    }
}

/// A film or series of a library or a search: the file it opens as, and what its poster card says.
public struct MediaLibraryTitle: Identifiable, Hashable, Sendable {
    /// The item as Cloud Files has it: a film is a file, a series a folder of seasons.
    public let file: CloudFile
    /// The server's name for it, without the year or extension the file's name carries.
    public let name: String
    public let year: Int?
    /// The community rating, out of 10.
    public let rating: Double?
    public var id: String { file.id }
    public init(file: CloudFile, name: String, year: Int? = nil, rating: Double? = nil) {
        self.file = file; self.name = name; self.year = year; self.rating = rating
    }
}
