import Foundation

/// How far an episode was watched, as its tile in an episode picker shows it (#7263, #4391).
public enum EpisodeWatchState: Hashable, Sendable {
    case unwatched
    /// Played to its end, or marked watched (#7547: never merely before the one watched last — a skipped episode
    /// was never watched).
    case watched
    /// The episode watched last, stopped partway: how far, 0...1.
    case partial(Double)

    public var isWatched: Bool { self == .watched }
    public var progress: Double? { if case .partial(let value) = self { return value }; return nil }
}

/// The watched marks of a video's episodes, worked out once per list from the title's one history entry: the entry
/// keeps the episodes actually finished (`watchedEpisodes`), so skipping ahead marks nothing that was skipped
/// (#7547). The episode watched last shows how far it got, or a checkmark once finished; a title marked watched as
/// a whole marks its whole line.
public struct EpisodeWatchMarks: Sendable, Equatable {
    public static let none = EpisodeWatchMarks()
    private var watched: Set<String> = []
    private var partial: (id: String, progress: Double)?

    public init() {}

    /// `playing`: the episode playing now, which is the current one even before its entry is saved.
    public init(entry: PlaybackHistoryEntry?, in episodes: [Episode], playing: PlaybackHistoryContext? = nil) {
        let finished = Set(entry?.watchedEpisodes ?? [])
        watched = Set(episodes.filter { finished.contains(PlaybackHistoryEntry.episodeKey($0)) }.map(\.id))
        guard let current = (playing ?? entry?.context)?.episode(in: episodes) else { return }
        let line = episodes.filter { $0.flag == current.flag }
        let saved = entry.flatMap { $0.context.episode(in: line)?.id == current.id ? $0 : nil }
        if saved?.isWatched == true {
            watched = Set(line.map(\.id))
            return
        }
        if let saved {
            if saved.completed { watched.insert(current.id) }
            else if saved.progress >= 0.01 { partial = (current.id, saved.progress) }
        }
    }

    public func state(_ id: Episode.ID) -> EpisodeWatchState {
        if watched.contains(id) { return .watched }
        if let partial, partial.id == id { return .partial(partial.progress) }
        return .unwatched
    }

    public var isEmpty: Bool { watched.isEmpty && partial == nil }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.watched == rhs.watched && lhs.partial?.id == rhs.partial?.id && lhs.partial?.progress == rhs.partial?.progress
    }
}
