import Foundation
import Observation

/// A TMDB movie the viewer favorited from Discover (#2782): enough to list it and open its Discover page without
/// asking TMDB, and the title itself rather than one source's copy of it.
public struct FollowedTitle: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public var name: String
    public var originalName: String
    public var year: Int?
    public var overview: String
    public var poster: URL?
    public var backdrop: URL?
    public var key: String { "movie:\(id)" }

    public init(id: Int, name: String, originalName: String = "", year: Int? = nil, overview: String = "", poster: URL? = nil, backdrop: URL? = nil) {
        self.id = id; self.name = name; self.originalName = originalName; self.year = year
        self.overview = overview; self.poster = poster; self.backdrop = backdrop
    }

    /// Fails for a series: `FollowedShows` keeps those, and its keys must not meet this list's.
    public init?(item: TMDBCatalog.Item) {
        guard item.mediaType == .movie else { return nil }
        self.init(id: item.id, name: item.name, originalName: item.originalName, year: item.year, overview: item.overview,
                  poster: item.poster, backdrop: item.backdrop)
    }

    /// The Discover page's item for it.
    public var catalogItem: TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: .movie, name: name, originalName: originalName, year: year, overview: overview,
                         poster: poster, backdrop: backdrop, rating: nil, genreIDs: [])
    }
}

/// Discover favorites, newest first within each list. Older builds read every entry in `titles` as a movie,
/// so series have their own defaults and iCloud keys, apart from both movies and the Following Calendar (#8574).
@MainActor @Observable public final class FollowedTitles {
    public private(set) var titles: [FollowedTitle] = []
    public let series: FollowedShows
    public var count: Int { titles.count + series.shows.count }
    /// The saved list couldn't be decoded at load and its bytes were set aside (`DamagedFile`): an empty list
    /// is not saved (or synced) over it until the viewer favorites a movie again.
    @ObservationIgnored private var listWasDamaged = false
    private let defaults: UserDefaults
    static let storageKey = "followedTitles"
    /// Called after the viewer changes the list (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    public init(defaults: UserDefaults = .standard, damagedFolder: URL? = nil) {
        self.defaults = defaults
        series = FollowedShows(defaults: defaults, damagedFolder: damagedFolder, favorites: true)
        let rawList = defaults.data(forKey: Self.storageKey)
        if let rawList, let saved = try? JSONDecoder().decode([FollowedTitle].self, from: rawList) {
            var seen = Set<Int>()
            titles = saved.filter { seen.insert($0.id).inserted }
        } else if let rawList, !rawList.isEmpty {
            // A list that is there but can't be decoded is not an empty list: its bytes are set aside, and no
            // empty list is saved or synced over it (`persist`).
            listWasDamaged = true
            DamagedFile.preserve(rawList, as: "followed-titles-list", in: damagedFolder ?? DamagedFile.folder)
            DamagedFile.damaged("followedTitles")
            Diagnostics.shared.record(.warning, "followed", "saved titles can't be decoded; set aside")
        }
    }

    public func contains(_ id: Int) -> Bool { titles.contains { $0.id == id } }

    public func contains(_ item: TMDBCatalog.Item) -> Bool {
        item.mediaType == .tv ? series.contains(item.id) : contains(item.id)
    }

    /// Favoriting again keeps the title's place and only refreshes its name and artwork.
    public func favorite(_ item: TMDBCatalog.Item) {
        if item.mediaType == .tv { series.follow(item); return }
        guard let title = FollowedTitle(item: item) else { return }
        if let index = titles.firstIndex(where: { $0.id == item.id }) {
            guard titles[index] != title else { return }
            titles[index] = title
        } else {
            titles.insert(title, at: 0)
        }
        if persist() { onChange?() }
    }

    public func unfavorite(_ item: TMDBCatalog.Item) {
        if item.mediaType == .tv { series.unfollow(item.id) } else { unfavorite(item.id) }
    }

    public func unfavorite(_ id: Int) {
        guard let index = titles.firstIndex(where: { $0.id == id }) else { return }
        titles.remove(at: index)
        if persist() { onChange?() }
    }

    public func toggle(_ item: TMDBCatalog.Item) {
        if contains(item) { unfavorite(item) } else { favorite(item) }
    }

    /// Every title by its key, as iCloud sync compares them.
    public var syncValues: [String: FollowedTitle] { Dictionary(titles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) }

    /// The list merged with other devices': the newest change first; titles changed at the same moment keep this
    /// device's order.
    public func adopt(_ synced: [CloudSyncItem<FollowedTitle>]) {
        let rank = Dictionary(titles.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: min)
        var seen = Set<Int>()
        titles = synced.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value).filter { seen.insert($0.id).inserted }
        persist()
    }

    /// The list a backup restored, in its order (#3049).
    public func restore(_ titles: [FollowedTitle]) {
        var seen = Set<Int>()
        self.titles = titles.filter { seen.insert($0.id).inserted }
        if persist() { onChange?() }
    }

    /// Whether the list was saved. Never an empty list over a damaged one: that would finish the loss the
    /// set-aside copy was kept from, and sync the empty list to the viewer's other devices. A list with
    /// something in it saves as usual; unfavoriting the last movie on a readable list was never damaged, so
    /// that empty list saves (and syncs) too.
    @discardableResult private func persist() -> Bool {
        guard !listWasDamaged || !titles.isEmpty else { return false }
        guard let data = try? JSONEncoder().encode(titles) else { return false }
        defaults.set(data, forKey: Self.storageKey)
        if !titles.isEmpty { listWasDamaged = false }
        return true
    }
}

/// One cover in Watch Now's Favorites row: a favorite of a source, or a title favorited in Discover (#11881).
public enum HomeFavorite: Identifiable, Sendable {
    case saved(FavoriteItem)
    case movie(FollowedTitle)
    case series(FollowedShow)

    public var id: String {
        switch self {
        case .saved(let item): item.id
        case .movie(let title): "discover|" + title.key
        case .series(let show): "discover|" + show.key
        }
    }

    /// The lists take turns, each newest first: none of them knows when something was added, and one after the other the
    /// last would never be seen. A title also saved from a source shows once, as the source's.
    public static func row(_ saved: [FavoriteItem], movies: [FollowedTitle], series: [FollowedShow]) -> [HomeFavorite] {
        let names = Set(saved.compactMap { item -> String? in
            switch item {
            case .video(let video): video.videoName
            case .episode(let episode): episode.video.videoName
            default: nil
            }
        })
        let lists: [[HomeFavorite]] = [saved.map { .saved($0) }, movies.filter { !names.contains($0.name) }.map { .movie($0) },
                                       series.filter { !names.contains($0.name) }.map { .series($0) }]
        return (0..<(lists.map(\.count).max() ?? 0)).flatMap { place in lists.compactMap { place < $0.count ? $0[place] : nil } }
    }
}
