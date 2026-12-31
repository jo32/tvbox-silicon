import Foundation

/// Sources in the order they were last watched (#10932), read from Playback History: nothing more is recorded, and what
/// Incognito or a hidden source keeps out of the history stays out of this too.
public struct RecentSourceOrder: Equatable, Sendable {
    private var ranks: [String: Int] = [:]

    public init(_ history: [PlaybackHistoryEntry]) {
        var seen: [URL: Set<String>] = [:]
        for entry in history.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let context = entry.context
            guard seen[context.origin, default: []].insert(context.sourceKey).inserted else { continue }
            ranks[EpisodeSkipSettings.scope(origin: context.origin, source: context.sourceKey, video: "")] = ranks.count
        }
    }

    /// The watched sources, latest first, then the others in the order given.
    public func arrange(_ sites: [Site], origin: URL) -> [Site] {
        guard !ranks.isEmpty else { return sites }
        let places = sites.map { ranks[EpisodeSkipSettings.scope(origin: $0.origin(or: origin), source: $0.sourceKey, video: "")] ?? Int.max }
        return sites.indices.sorted { places[$0] == places[$1] ? $0 < $1 : places[$0] < places[$1] }.map { sites[$0] }
    }

    /// Each group's sources that way. Pinned sources keep the order they were pinned in, and hidden ones stay as they are.
    public func arrange(_ groups: [SourceGroup], origin: URL) -> [SourceGroup] {
        guard !ranks.isEmpty else { return groups }
        return groups.map { group in
            guard group.kind != .pinned, group.kind != .hidden, group.sites.count > 1 else { return group }
            var group = group
            group.sites = arrange(group.sites, origin: origin)
            return group
        }
    }
}
