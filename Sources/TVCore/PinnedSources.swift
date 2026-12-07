import Foundation
import Observation

/// Subscription-qualified keys survive imports and cannot pin an unrelated site's reused key.
@MainActor @Observable public final class PinnedSources {
    /// In the order they were pinned, as saved and synced.
    private var keys: [String] { didSet { lookup = Set(keys) } }
    /// The same keys for `contains`, which runs for every source on the Sources page. A key is a JSON
    /// encoding (`EpisodeSkipSettings.scope`), and scanning the array for each of a few thousand cards
    /// while scrolling held the main thread long enough to kill the app (#4930, as in `HiddenSources`).
    /// Rebuilt with `keys`, so a pin, sync or move costs nothing extra per lookup.
    private var lookup: Set<String>
    /// Bumps when the pin list changes, so a cached source row can be reused until then.
    public private(set) var revision = 0
    private let defaults: UserDefaults
    /// Called after the list changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: "pinnedSources.v1") ?? []
        keys = saved
        lookup = Set(saved)
    }
    private func key(_ site: Site, origin: URL) -> String { EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: "") }
    public func contains(_ site: Site, origin: URL) -> Bool { lookup.contains(key(site, origin: origin)) }
    public var isEmpty: Bool { keys.isEmpty }
    public func toggle(_ site: Site, origin: URL) {
        let key = key(site, origin: origin)
        if lookup.contains(key) { keys.removeAll { $0 == key } } else { keys.append(key) }
        defaults.set(keys, forKey: "pinnedSources.v1")
        revision += 1
        onChange?()
    }

    /// Keys saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        let next = EpisodeSkipSettings.rescope(keys, from: old, to: new)
        guard next != keys else { return }
        keys = next
        defaults.set(keys, forKey: "pinnedSources.v1")
        revision += 1
        onChange?()
    }

    /// The saved keys, in order, as iCloud sync compares them.
    public var savedKeys: [String] { keys }
    /// The list merged with other devices'.
    public func adopt(_ keys: [String]) {
        guard keys != self.keys else { return }
        self.keys = keys
        defaults.set(keys, forKey: "pinnedSources.v1")
        revision += 1
    }
    public func arrange(_ sites: [Site], origin: URL) -> [Site] {
        // Each source's key is worked out once, not twice per comparison: a key is a JSON encoding, and with a few
        // thousand sources that sort held the main thread for seconds (#4088, as in `SourceOrder.arrange`). No pins
        // keep the order given.
        guard !keys.isEmpty else { return sites }
        let rank = Dictionary(keys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let ranks = sites.map { rank[key($0, origin: origin)] ?? Int.max }
        return sites.indices.sorted { ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] < ranks[$1] }.map { sites[$0] }
    }
}
