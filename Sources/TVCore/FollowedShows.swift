import Foundation
import Observation

/// A TMDB series the viewer follows (追剧, #1186): enough to list it and open its Discover page without asking TMDB.
public struct FollowedShow: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public var name: String
    public var originalName: String
    public var year: Int?
    public var overview: String
    public var poster: URL?
    public var backdrop: URL?
    /// New-episode alerts muted for this series alone (#11000); nil (every list saved before this) is not muted,
    /// so an older list still decodes.
    public var alertsMuted: Bool?
    public var key: String { "tv:\(id)" }
    public var isAlertsMuted: Bool { alertsMuted == true }

    public init(id: Int, name: String, originalName: String = "", year: Int? = nil, overview: String = "", poster: URL? = nil, backdrop: URL? = nil, alertsMuted: Bool? = nil) {
        self.id = id; self.name = name; self.originalName = originalName; self.year = year
        self.overview = overview; self.poster = poster; self.backdrop = backdrop; self.alertsMuted = alertsMuted
    }

    public init(item: TMDBCatalog.Item) {
        self.init(id: item.id, name: item.name, originalName: item.originalName, year: item.year, overview: item.overview,
                  poster: item.poster, backdrop: item.backdrop)
    }

    /// The Discover page's item for it.
    public var catalogItem: TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: .tv, name: name, originalName: originalName, year: year, overview: overview,
                         poster: poster, backdrop: backdrop, rating: nil, genreIDs: [])
    }
}

/// The series the viewer follows, newest first, kept in user defaults and synced through iCloud like favorites.
@MainActor @Observable public final class FollowedShows {
    public private(set) var shows: [FollowedShow] = []
    /// The saved list couldn't be decoded at load and its bytes were set aside (`DamagedFile`): an empty list
    /// is not saved (or synced) over it until the viewer follows a series again.
    @ObservationIgnored private var listWasDamaged = false
    private let defaults: UserDefaults
    static let storageKey = "followedShows"
    /// Called after the viewer changes the list (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    public init(defaults: UserDefaults = .standard, damagedFolder: URL? = nil) {
        self.defaults = defaults
        let rawList = defaults.data(forKey: Self.storageKey)
        if let rawList, let saved = try? JSONDecoder().decode([FollowedShow].self, from: rawList) {
            var seen = Set<Int>()
            shows = saved.filter { seen.insert($0.id).inserted }
        } else if let rawList, !rawList.isEmpty {
            // A list that is there but can't be decoded is not an empty list: its bytes are set aside, and no
            // empty list is saved or synced over it (`persist`).
            listWasDamaged = true
            DamagedFile.preserve(rawList, as: "followed-shows-list", in: damagedFolder ?? DamagedFile.folder)
            DamagedFile.damaged("followedShows")
            Diagnostics.shared.record(.warning, "followed", "saved shows can't be decoded; set aside")
        }
    }

    public func contains(_ id: Int) -> Bool { shows.contains { $0.id == id } }

    /// Follows a series once: following it again keeps its place and only refreshes its name and artwork.
    public func follow(_ item: TMDBCatalog.Item) {
        guard item.mediaType == .tv else { return }
        var show = FollowedShow(item: item)
        if let index = shows.firstIndex(where: { $0.id == item.id }) {
            // Refreshing the name and artwork keeps the viewer's mute.
            show.alertsMuted = shows[index].alertsMuted
            guard shows[index] != show else { return }
            shows[index] = show
        } else {
            shows.insert(show, at: 0)
        }
        if persist() { onChange?() }
    }

    public func unfollow(_ id: Int) {
        guard let index = shows.firstIndex(where: { $0.id == id }) else { return }
        shows.remove(at: index)
        if persist() { onChange?() }
    }

    /// Mutes or unmutes one series' new-episode alerts, keeping its place in the list.
    public func setAlertsMuted(_ id: Int, _ muted: Bool) {
        guard let index = shows.firstIndex(where: { $0.id == id }), shows[index].isAlertsMuted != muted else { return }
        shows[index].alertsMuted = muted ? true : nil
        if persist() { onChange?() }
    }

    public func toggle(_ item: TMDBCatalog.Item) {
        if contains(item.id) { unfollow(item.id) } else { follow(item) }
    }

    /// Every show by its key, as iCloud sync compares them.
    public var syncValues: [String: FollowedShow] { Dictionary(shows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) }

    /// The list merged with other devices': the newest change first; shows changed at the same moment keep this device's order.
    public func adopt(_ synced: [CloudSyncItem<FollowedShow>]) {
        let rank = Dictionary(shows.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: min)
        var seen = Set<Int>()
        shows = synced.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value).filter { seen.insert($0.id).inserted }
        persist()
    }

    /// The list a backup restored, in its order (#3049).
    public func restore(_ shows: [FollowedShow]) {
        var seen = Set<Int>()
        self.shows = shows.filter { seen.insert($0.id).inserted }
        if persist() { onChange?() }
    }

    /// Whether the list was saved. Never an empty list over a damaged one: that would finish the loss the
    /// set-aside copy was kept from, and sync the empty list to the viewer's other devices. A list with
    /// something in it saves as usual; unfollowing the last show on a readable list was never damaged, so
    /// that empty list saves (and syncs) too.
    @discardableResult private func persist() -> Bool {
        guard !listWasDamaged || !shows.isEmpty else { return false }
        guard let data = try? JSONEncoder().encode(shows) else { return false }
        defaults.set(data, forKey: Self.storageKey)
        if !shows.isEmpty { listWasDamaged = false }
        return true
    }
}
