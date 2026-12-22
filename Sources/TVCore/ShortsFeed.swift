import Foundation

/// A short-video feed the viewer entered on purpose: the titles of the list they were browsing (a source's home,
/// a category, a search), in that list's order, swiped through one after another in the full-screen player.
/// Entries are favorite items, as a video playlist's are, so a title plays the way its favorite does and no
/// playback address is kept. Unlike a playlist it is not saved: it lasts while it is being swiped through,
/// and playing anything else leaves it behind.
///
/// The queue is stepped by episode first: a swipe up goes to the current title's next episode, and only once
/// its episodes run out to the next title (which starts where Continue Watching has it, else at its first
/// episode). A swipe down is the mirror: the previous episode, and from a title's first episode the previous
/// title's last one, so swiping back retraces what swiping up played. The list keeps its order and the feed
/// starts at the title the viewer picked: titles before it are reached by swiping down, titles after it by
/// swiping up, and either end of the list is where the feed stops — it never wraps.
public struct ShortsFeed: Equatable, Sendable {
    /// Bounded like a playlist's entries: a long category list is a feed of a window of its titles around the
    /// one picked, not the whole source.
    public static let maxItems = 200
    public private(set) var items: [FavoriteItem]
    public private(set) var index: Int
    /// New for every start, so work begun for an earlier feed can tell it is stale.
    public let token: UUID

    /// Where one swipe (or one episode ending) goes, given where the playing episode sits in its title's line.
    public enum Target: Equatable, Sendable {
        case nextEpisode
        case previousEpisode
        case nextTitle
        case previousTitle
        case none
    }

    /// The step from episode `episodeIndex` of `episodeCount` on the playing title's line. A title whose
    /// episodes aren't known (`episodeIndex` nil — a cloud file, say) steps straight to the neighboring title.
    public static func target(back: Bool, episodeIndex: Int?, episodeCount: Int,
                              hasNextTitle: Bool, hasPreviousTitle: Bool) -> Target {
        if back {
            if let episodeIndex, episodeIndex > 0 { return .previousEpisode }
            return hasPreviousTitle ? .previousTitle : .none
        }
        if let episodeIndex, episodeIndex + 1 < episodeCount { return .nextEpisode }
        return hasNextTitle ? .nextTitle : .none
    }

    /// The feed over `items`, starting at `index` — the title picked, not always the first. Live channels and
    /// songs have their own lists and are left out, as are repeats of a title already in the feed; nil when
    /// fewer than two titles remain to swipe between, unless `allowSingleTitle` (a title's own page, where its
    /// episodes alone are the feed and any list it was reached from follows it).
    public init?(items: [FavoriteItem], startingAt index: Int = 0, allowSingleTitle: Bool = false,
                 token: UUID = UUID()) {
        var seen = Set<String>()
        var kept: [FavoriteItem] = []
        var start = 0
        for (position, item) in items.enumerated() {
            switch item {
            case .live, .music: continue
            case .video, .episode, .cloud: break
            }
            guard seen.insert(item.key).inserted else { continue }
            if position <= index { start = kept.count }
            kept.append(item)
        }
        guard kept.count > 1 || (allowSingleTitle && kept.count == 1) else { return nil }
        // A window of at most `maxItems` titles holding the picked one: from it forward where the list has
        // that many after it, else the list's last window, so the picked title is always in the feed.
        if kept.count > Self.maxItems {
            let lower = min(start, kept.count - Self.maxItems)
            kept = Array(kept[lower..<(lower + Self.maxItems)])
            start -= lower
        }
        self.items = kept
        self.index = min(start, kept.count - 1)
        self.token = token
    }

    public var current: FavoriteItem { items[index] }
    public var hasNext: Bool { index + 1 < items.count }
    public var hasPrevious: Bool { index > 0 }

    /// The title a swipe across titles would go to, without moving: up for the next, down for the one before.
    public func neighbor(back: Bool) -> FavoriteItem? {
        let target = index + (back ? -1 : 1)
        return items.indices.contains(target) ? items[target] : nil
    }

    /// Moves to the neighboring title and returns it, or nil at either end, where the feed stays.
    public mutating func step(back: Bool) -> FavoriteItem? {
        guard let item = neighbor(back: back) else { return nil }
        index += back ? -1 : 1
        return item
    }

    /// Whether `context` is the feed's current title playing. A whole title is every episode of it, as in a
    /// playlist (`FavoriteItem.plays`), so stepping between its episodes does not leave the feed.
    public func plays(_ context: PlaybackHistoryContext?) -> Bool {
        guard let context else { return false }
        return current.plays(context)
    }
}
