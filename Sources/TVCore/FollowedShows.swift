import Foundation
import Observation

/// A TMDB work the viewer follows (追剧/关注, #1186, #9110): enough to list it and open its Discover page without asking
/// TMDB. A series is followed for its episodes; a film not out yet is followed for the day it opens (#9110), which is
/// why one list holds both: the Following Calendar and the update check read the works the viewer waits for, whatever
/// their kind. `TMDBMatch.MediaType` decides that, and no series is ever read as a film or the other way round.
public struct FollowedShow: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public var name: String
    public var originalName: String
    public var year: Int?
    public var overview: String
    public var poster: URL?
    public var backdrop: URL?
    /// The work's kind. Absent in lists written before a film could be followed, which held series only (#9110), so a
    /// missing value reads as a series and every older list keeps its meaning.
    public var mediaType: TMDBMatch.MediaType = .tv
    /// What the work said when it was followed: "Released", "Post Production", "In Production", or a series' "Returning
    /// Series". A catalogue's own status is not a schedule (FollowUpdates asks TMDB's dates), but the app says what it
    /// knows without a second request. Absent in older lists.
    public var status: String?
    /// A film's opening day as it stood when it was followed, "yyyy-MM-dd" (#9110): the reminder's own date, which a
    /// check compares with the day instead of asking TMDB for one film at a time. A moved date is written again by the
    /// check that finds it. Nil for a series, whose dates are its episodes'.
    public var date: String?
    public var isSeries: Bool { mediaType == .tv }
    public var key: String { "\(mediaType.rawValue):\(id)" }

    public init(id: Int, name: String, originalName: String = "", year: Int? = nil, overview: String = "", poster: URL? = nil,
                backdrop: URL? = nil, mediaType: TMDBMatch.MediaType = .tv, status: String? = nil, date: String? = nil) {
        self.id = id; self.name = name; self.originalName = originalName; self.year = year
        self.overview = overview; self.poster = poster; self.backdrop = backdrop
        self.mediaType = mediaType; self.status = status; self.date = date
    }

    public init(item: TMDBCatalog.Item, status: String? = nil) {
        self.init(id: item.id, name: item.name, originalName: item.originalName, year: item.year, overview: item.overview,
                  poster: item.poster, backdrop: item.backdrop, mediaType: item.mediaType, status: status,
                  date: item.mediaType == .movie ? item.date : nil)
    }

    /// The Discover page's item for it. A film's opening day goes with it, so the page it opens reads the same bell the
    /// shelf drew (#9110); a series keeps none, its dates being its episodes'.
    public var catalogItem: TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: mediaType, name: name, originalName: originalName, year: year, overview: overview,
                         poster: poster, backdrop: backdrop, rating: nil, genreIDs: [], date: isSeries ? nil : date)
    }

    /// Lists written before films were followed hold a series' fields only (#9110): a saved work without a `mediaType`
    /// is a series, so every list synced, backed up or kept on a device keeps the meaning it had.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        originalName = try values.decodeIfPresent(String.self, forKey: .originalName) ?? ""
        year = try values.decodeIfPresent(Int.self, forKey: .year)
        overview = try values.decodeIfPresent(String.self, forKey: .overview) ?? ""
        poster = try values.decodeIfPresent(URL.self, forKey: .poster)
        backdrop = try values.decodeIfPresent(URL.self, forKey: .backdrop)
        mediaType = try values.decodeIfPresent(TMDBMatch.MediaType.self, forKey: .mediaType) ?? .tv
        status = try values.decodeIfPresent(String.self, forKey: .status)
        date = try values.decodeIfPresent(String.self, forKey: .date)
    }
}

/// The works the viewer follows — series and the films still to come — newest first, kept in user defaults and synced
/// through iCloud like favorites. One list holds both kinds (#9110); `series` and `films` are the two readings of it.
@MainActor @Observable public final class FollowedShows {
    public private(set) var shows: [FollowedShow] = []
    private let defaults: UserDefaults
    static let storageKey = "followedShows"
    /// Called after the viewer changes the list (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey), let saved = try? JSONDecoder().decode([FollowedShow].self, from: data) {
            var seen = Set<String>()
            shows = saved.filter { seen.insert($0.key).inserted }
        }
    }

    /// Whether the work is followed. A series by default, as every caller before films could be followed meant it
    /// (#9110): a film and a series can share a TMDB id, so the kind is asked for rather than assumed.
    public func contains(_ id: Int, as mediaType: TMDBMatch.MediaType = .tv) -> Bool {
        shows.contains { $0.id == id && $0.mediaType == mediaType }
    }

    /// The followed work with that key ("tv:1399", "movie:693134").
    public func show(_ key: String) -> FollowedShow? { shows.first { $0.key == key } }

    /// The series followed, which are the ones with an episode schedule: the calendar and the episode check read these.
    /// The list holds films too (#9110), and a film has no episodes to schedule or announce.
    public var series: [FollowedShow] { shows.filter(\.isSeries) }

    /// The films followed, which are the ones with an opening day: the release check reads these (#9110).
    public var films: [FollowedShow] { shows.filter { $0.mediaType == .movie } }

    /// Writes down the opening day a list just gave the followed films (#9110): TMDB moves a date, and the check
    /// compares what is kept with the day, so a moved film is known the next time the list is drawn — no request of
    /// its own, and nothing written when the date is already what is kept.
    public func refreshDates(from items: [TMDBCatalog.Item]) {
        var changed = false
        for item in items where item.mediaType == .movie {
            guard let index = shows.firstIndex(where: { $0.key == item.key }), let date = item.date,
                  ReleaseUpdates.isDay(date), shows[index].date != date else { continue }
            shows[index].date = date
            changed = true
        }
        guard changed else { return }
        persist()
        onChange?()
    }

    /// Follows a work once: following it again keeps its place and only refreshes its name, artwork and status.
    public func follow(_ item: TMDBCatalog.Item, status: String? = nil) {
        let show = FollowedShow(item: item, status: status)
        if let index = shows.firstIndex(where: { $0.key == show.key }) {
            guard shows[index] != show else { return }
            shows[index] = show
        } else {
            shows.insert(show, at: 0)
        }
        persist()
        onChange?()
    }

    public func unfollow(_ id: Int, as mediaType: TMDBMatch.MediaType = .tv) {
        guard let index = shows.firstIndex(where: { $0.id == id && $0.mediaType == mediaType }) else { return }
        shows.remove(at: index)
        persist()
        onChange?()
    }

    public func unfollow(_ key: String) {
        guard let index = shows.firstIndex(where: { $0.key == key }) else { return }
        shows.remove(at: index)
        persist()
        onChange?()
    }

    public func toggle(_ item: TMDBCatalog.Item, status: String? = nil) {
        if contains(item.id, as: item.mediaType) { unfollow(item.id, as: item.mediaType) } else { follow(item, status: status) }
    }

    /// Every work by its key, as iCloud sync compares them.
    public var syncValues: [String: FollowedShow] { Dictionary(shows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) }

    /// The list merged with other devices': the newest change first; works changed at the same moment keep this device's order.
    public func adopt(_ synced: [CloudSyncItem<FollowedShow>]) {
        let rank = Dictionary(shows.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: min)
        var seen = Set<String>()
        shows = synced.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value).filter { seen.insert($0.key).inserted }
        persist()
    }

    /// The list a backup restored, in its order (#3049).
    public func restore(_ shows: [FollowedShow]) {
        var seen = Set<String>()
        self.shows = shows.filter { seen.insert($0.key).inserted }
        persist()
        onChange?()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(shows), forKey: Self.storageKey)
    }
}
