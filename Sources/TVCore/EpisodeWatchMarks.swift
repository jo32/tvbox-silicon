import Foundation

/// How far an episode was watched, as its tile in an episode picker shows it (#7263, #4391).
public enum EpisodeWatchState: Hashable, Sendable {
    case unwatched
    /// Played to its end, or an episode before the one watched last on its line.
    case watched
    /// The episode watched last, stopped partway: how far, 0...1.
    case partial(Double)

    public var isWatched: Bool { self == .watched }
    public var progress: Double? { if case .partial(let value) = self { return value }; return nil }
}

/// The watched marks of a video's episodes, worked out once per list from the title's one history entry: the history
/// keeps where a title stopped, not every episode, so the episodes before the one watched last on its line count as
/// watched, as read chapters do in a novel's contents. That one shows how far it got, or a checkmark once finished;
/// a title marked watched as a whole marks its whole line. Other lines have no marks.
public struct EpisodeWatchMarks: Sendable, Equatable {
    public static let none = EpisodeWatchMarks()
    private var watched: Set<String> = []
    private var partial: (id: String, progress: Double)?

    public init() {}

    /// `playing`: the episode playing now, which is the current one even before its entry is saved.
    public init(entry: PlaybackHistoryEntry?, in episodes: [Episode], playing: PlaybackHistoryContext? = nil) {
        guard let current = (playing ?? entry?.context)?.episode(in: episodes) else { return }
        let line = episodes.filter { $0.flag == current.flag }
        guard let index = line.firstIndex(of: current) else { return }
        let saved = entry.flatMap { $0.context.episode(in: line)?.id == current.id ? $0 : nil }
        if saved?.isWatched == true {
            watched = Set(line.map(\.id))
            return
        }
        // A line listed newest first (第30集 … 第1集) was watched from its end.
        let first = line.first.flatMap { CatalogDanmakuMatcher.episodeNumber($0.name) }
        let last = line.last.flatMap { CatalogDanmakuMatcher.episodeNumber($0.name) }
        let descending = line.count > 1 && first != nil && last != nil && first! > last!
        let before = descending ? line[(index + 1)...] : line[..<index]
        watched = Set(before.map(\.id))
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
