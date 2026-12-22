import Foundation

/// A short-video feed the viewer entered on purpose: the titles of the list they were browsing (a source's home,
/// a category, a search), in that list's order, swiped through one after another in the full-screen player.
/// Entries are favorite items, as a video playlist's are, so a title plays the way its favorite does and no
/// playback address is kept. Unlike a playlist it is not saved: it lasts while it is being swiped through,
/// and playing anything else leaves it behind.
public struct ShortsFeed: Equatable, Sendable {
    /// Bounded like a playlist's entries: a long category list is a feed of its first titles, not the whole source.
    public static let maxItems = 200
    public private(set) var items: [FavoriteItem]
    public private(set) var index: Int
    /// New for every start, so work begun for an earlier feed can tell it is stale.
    public let token: UUID

    /// The feed over `items`, starting at `index`. Live channels and songs have their own lists and are left
    /// out, as are repeats of a title already in the feed; nil when fewer than two titles remain to swipe
    /// between.
    public init?(items: [FavoriteItem], startingAt index: Int = 0, token: UUID = UUID()) {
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
            if kept.count == Self.maxItems { break }
        }
        guard kept.count > 1 else { return nil }
        self.items = kept
        self.index = min(start, kept.count - 1)
        self.token = token
    }

    public var current: FavoriteItem { items[index] }
    public var hasNext: Bool { index + 1 < items.count }
    public var hasPrevious: Bool { index > 0 }

    /// The title a swipe would go to, without moving: up for the next, down for the one before.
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
