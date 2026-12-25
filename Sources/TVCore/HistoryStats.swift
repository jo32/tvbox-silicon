import Foundation

/// What Playback History can say about itself (#8311): how many titles, how many finished, how many episodes
/// were played to their end, and on how many days something was watched. Counted from the entries history
/// already keeps — one per title, with its finished episodes — so nothing new is recorded. Watching time is
/// not among them: an entry holds where playback stopped, not how long it ran, and a total built from
/// positions would claim time nobody spent.
public struct HistoryStats: Equatable, Sendable {
    public let titles: Int
    public let finished: Int
    public let episodes: Int
    public let activeDays: Int

    public init(entries: [PlaybackHistoryEntry], calendar: Calendar = .current) {
        titles = entries.count
        finished = entries.count { $0.completed || $0.isWatched }
        episodes = entries.reduce(0) { $0 + ($1.watchedEpisodes?.count ?? ($1.completed ? 1 : 0)) }
        activeDays = Set(entries.map { calendar.startOfDay(for: $0.updatedAt) }).count
    }
}
