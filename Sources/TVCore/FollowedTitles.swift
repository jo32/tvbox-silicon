import Foundation
import Observation

/// A TMDB title the viewer favorited from Discover (#2782, #8574): enough to list it and open its Discover page
/// without asking TMDB, and the title itself rather than one source's copy of it. A series can be favorited as
/// well as followed, so a finished one stays findable in Favorites; `mediaType` keeps a series and a movie with
/// the same TMDB id apart, in `key` and everywhere the list is compared.
public struct FollowedTitle: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public var mediaType: TMDBMatch.MediaType
    public var name: String
    public var originalName: String
    public var year: Int?
    public var overview: String
    public var poster: URL?
    public var backdrop: URL?
    public var key: String { "\(mediaType.rawValue):\(id)" }

    public init(id: Int, mediaType: TMDBMatch.MediaType = .movie, name: String, originalName: String = "", year: Int? = nil, overview: String = "", poster: URL? = nil, backdrop: URL? = nil) {
        self.id = id; self.mediaType = mediaType; self.name = name; self.originalName = originalName; self.year = year
        self.overview = overview; self.poster = poster; self.backdrop = backdrop
    }

    public init(item: TMDBCatalog.Item) {
        self.init(id: item.id, mediaType: item.mediaType, name: item.name, originalName: item.originalName, year: item.year, overview: item.overview,
                  poster: item.poster, backdrop: item.backdrop)
    }

    private enum CodingKeys: String, CodingKey { case id, mediaType, name, originalName, year, overview, poster, backdrop }

    /// Lists saved before a series could be favorited have no `mediaType`: every title in them is a movie.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        mediaType = try values.decodeIfPresent(TMDBMatch.MediaType.self, forKey: .mediaType) ?? .movie
        name = try values.decode(String.self, forKey: .name)
        originalName = try values.decode(String.self, forKey: .originalName)
        year = try values.decodeIfPresent(Int.self, forKey: .year)
        overview = try values.decode(String.self, forKey: .overview)
        poster = try values.decodeIfPresent(URL.self, forKey: .poster)
        backdrop = try values.decodeIfPresent(URL.self, forKey: .backdrop)
    }

    /// The Discover page's item for it.
    public var catalogItem: TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: mediaType, name: name, originalName: originalName, year: year, overview: overview,
                         poster: poster, backdrop: backdrop, rating: nil, genreIDs: [])
    }
}

/// The titles the viewer favorited, newest first, kept in user defaults and synced through iCloud like followed shows.
@MainActor @Observable public final class FollowedTitles {
    public private(set) var titles: [FollowedTitle] = []
    /// The saved list couldn't be decoded at load and its bytes were set aside (`DamagedFile`): an empty list
    /// is not saved (or synced) over it until the viewer favorites a title again.
    @ObservationIgnored private var listWasDamaged = false
    private let defaults: UserDefaults
    static let storageKey = "followedTitles"
    /// Called after the viewer changes the list (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    public init(defaults: UserDefaults = .standard, damagedFolder: URL? = nil) {
        self.defaults = defaults
        let rawList = defaults.data(forKey: Self.storageKey)
        if let rawList, let saved = try? JSONDecoder().decode([FollowedTitle].self, from: rawList) {
            var seen = Set<String>()
            titles = saved.filter { seen.insert($0.key).inserted }
        } else if let rawList, !rawList.isEmpty {
            // A list that is there but can't be decoded is not an empty list: its bytes are set aside, and no
            // empty list is saved or synced over it (`persist`).
            listWasDamaged = true
            DamagedFile.preserve(rawList, as: "followed-titles-list", in: damagedFolder ?? DamagedFile.folder)
            DamagedFile.damaged("followedTitles")
            Diagnostics.shared.record(.warning, "followed", "saved titles can't be decoded; set aside")
        }
    }

    /// Whether the movie with this TMDB id is favorited. A series with the same id is a different title:
    /// ask with the item itself for that.
    public func contains(_ id: Int) -> Bool { titles.contains { $0.mediaType == .movie && $0.id == id } }
    public func contains(_ item: TMDBCatalog.Item) -> Bool { titles.contains { $0.key == "\(item.mediaType.rawValue):\(item.id)" } }
    /// The favorited movies' ids, for the coming-soon and release-reminder paths, which are about films.
    public var movieIDs: Set<Int> { Set(titles.filter { $0.mediaType == .movie }.map(\.id)) }

    /// Favorites a title once: favoriting it again keeps its place and only refreshes its name and artwork.
    public func favorite(_ item: TMDBCatalog.Item) {
        let title = FollowedTitle(item: item)
        if let index = titles.firstIndex(where: { $0.key == title.key }) {
            guard titles[index] != title else { return }
            titles[index] = title
        } else {
            titles.insert(title, at: 0)
        }
        if persist() { onChange?() }
    }

    /// Removes the movie with this TMDB id; a series with the same id stays.
    public func unfavorite(_ id: Int) { unfavorite(key: "movie:\(id)") }

    public func unfavorite(_ title: FollowedTitle) { unfavorite(key: title.key) }

    private func unfavorite(key: String) {
        guard let index = titles.firstIndex(where: { $0.key == key }) else { return }
        titles.remove(at: index)
        if persist() { onChange?() }
    }

    public func toggle(_ item: TMDBCatalog.Item) {
        if contains(item) { unfavorite(key: "\(item.mediaType.rawValue):\(item.id)") } else { favorite(item) }
    }

    /// Every title by its key, as iCloud sync compares them.
    public var syncValues: [String: FollowedTitle] { Dictionary(titles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) }

    /// The list merged with other devices': the newest change first; titles changed at the same moment keep this
    /// device's order.
    public func adopt(_ synced: [CloudSyncItem<FollowedTitle>]) {
        let rank = Dictionary(titles.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: min)
        var seen = Set<String>()
        titles = synced.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value).filter { seen.insert($0.key).inserted }
        persist()
    }

    /// The list a backup restored, in its order (#3049).
    public func restore(_ titles: [FollowedTitle]) {
        var seen = Set<String>()
        self.titles = titles.filter { seen.insert($0.key).inserted }
        if persist() { onChange?() }
    }

    /// Whether the list was saved. Never an empty list over a damaged one: that would finish the loss the
    /// set-aside copy was kept from, and sync the empty list to the viewer's other devices. A list with
    /// something in it saves as usual; unfavoriting the last title on a readable list was never damaged, so
    /// that empty list saves (and syncs) too.
    @discardableResult private func persist() -> Bool {
        guard !listWasDamaged || !titles.isEmpty else { return false }
        guard let data = try? JSONEncoder().encode(titles) else { return false }
        defaults.set(data, forKey: Self.storageKey)
        if !titles.isEmpty { listWasDamaged = false }
        return true
    }
}
