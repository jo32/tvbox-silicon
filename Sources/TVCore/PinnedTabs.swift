import Foundation
import Observation

/// Category chips the viewer keeps at the front of their scrolling row: a long press on a chip pins it.
/// Keys pair the row's owner — a source under its subscription, a live playlist, a live platform or a
/// comic or book source — with the chip's id, so a pin on one row never moves another. A subscription
/// source's owner scope is EpisodeSkipSettings', so `moveOrigin` follows an address change (#982).
@MainActor @Observable public final class PinnedTabs {
    private var keys: [String]
    private let defaults: UserDefaults
    /// Called after the list changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        keys = defaults.stringArray(forKey: "pinnedTabs.v1") ?? []
    }

    /// A source's row under its subscription (the video slot stays empty, as in PinnedSources).
    public static func scope(site: Site, origin: URL) -> String {
        EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: "")
    }
    /// Rows not owned by a subscription source: the kind prefix and the owner's own id — a playlist's
    /// `LiveSource.id`, a `LivePlatform.id`, or a comic or book source's key. Not a JSON triple, so an
    /// address change never rescopes it.
    public static func scope(kind: String, owner: String) -> String { kind + "|" + owner }

    private static func key(_ scope: String, _ id: String) -> String {
        // JSON encoding avoids collisions between identifiers containing delimiters, as in EpisodeSkipSettings.
        String(data: try! JSONEncoder().encode([scope, id]), encoding: .utf8)!
    }
    private static func split(_ key: String) -> (scope: String, id: String)? {
        guard let parts = try? JSONDecoder().decode([String].self, from: Data(key.utf8)), parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    public func contains(scope: String, id: String) -> Bool { keys.contains(Self.key(scope, id)) }
    public var isEmpty: Bool { keys.isEmpty }

    public func toggle(scope: String, id: String) {
        let key = Self.key(scope, id)
        if keys.contains(key) { keys.removeAll { $0 == key } } else { keys.append(key) }
        defaults.set(keys, forKey: "pinnedTabs.v1")
        onChange?()
    }

    /// The first of the row's pins present in `items`, in pin order: the row's selection when the viewer
    /// opens the page with pins saved. Nil without any, so callers keep their own default.
    public func firstPinned<Item>(_ items: [Item], scope: String, id: (Item) -> String) -> Item? {
        arrange(items, scope: scope, id: id).first { contains(scope: scope, id: id($0)) }
    }

    /// The pinned items first, in pin order, then the rest in the row's own order.
    public func arrange<Item>(_ items: [Item], scope: String, id: (Item) -> String) -> [Item] {
        guard !keys.isEmpty else { return items }
        let rank = Dictionary(keys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return items.enumerated().sorted {
            let lhs = rank[Self.key(scope, id($0.element))] ?? Int.max
            let rhs = rank[Self.key(scope, id($1.element))] ?? Int.max
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map(\.element)
    }

    /// Pins in `scope` saved under an older id scheme, renamed to their current ids in place: pin order
    /// is kept, a rename landing on a pin already saved drops the older copy, and an unmapped id the
    /// caller calls stale (one the old scheme could leave behind for a chip that is gone) is removed
    /// rather than kept pointing at whatever now sits in its place. Other scopes are untouched, and a
    /// call with nothing to rename saves nothing, so callers may run it on every load.
    public func rename(scope: String, ids: [String: String], droppingUnmappedWhere isStale: (String) -> Bool = { _ in false }) {
        var kept = Set<String>()
        var next: [String] = []
        for stored in keys {
            guard let pair = Self.split(stored), pair.scope == scope else { next.append(stored); continue }
            if let renamed = ids[pair.id] {
                let key = Self.key(scope, renamed)
                if kept.insert(key).inserted { next.append(key) }
            } else if !isStale(pair.id), kept.insert(stored).inserted {
                next.append(stored)
            }
        }
        guard next != keys else { return }
        keys = next
        defaults.set(keys, forKey: "pinnedTabs.v1")
        onChange?()
    }

    /// Keys saved under a subscription's old address, moved to its new one, as in PinnedSources.
    public func moveOrigin(from old: URL, to new: URL) {
        let next = keys.map { stored in
            guard let pair = Self.split(stored), let moved = EpisodeSkipSettings.rescope(pair.scope, from: old, to: new) else { return stored }
            return Self.key(moved, pair.id)
        }
        guard next != keys else { return }
        keys = next
        defaults.set(keys, forKey: "pinnedTabs.v1")
        onChange?()
    }

    /// The saved keys, in order, as iCloud sync compares them.
    public var savedKeys: [String] { keys }
    /// The list merged with other devices'.
    public func adopt(_ keys: [String]) {
        guard keys != self.keys else { return }
        self.keys = keys
        defaults.set(keys, forKey: "pinnedTabs.v1")
    }
}
