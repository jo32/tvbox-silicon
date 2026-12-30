import Foundation
import Observation

/// The viewer's own source order. While it is on, it replaces the automatic one (`SourceStrategy`):
/// the Sources page lists sources in it, and search asks sources and lists their matches in it, top first.
/// Keys are subscription-qualified like `PinnedSources`, so the order survives re-imports.
@MainActor @Observable public final class SourceOrder {
    public var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "sourceOrder.enabled"); revision += 1; onChange?() }
    }
    /// While the viewer's own order is off, the Sources page lists the sources watched last first (#10932).
    public var recentFirst: Bool {
        didSet { defaults.set(recentFirst, forKey: "sourceOrder.recentFirst") }
    }
    private var keys: [String]
    /// Bumps when the saved order or its switch changes, so a cached source row can be reused until then.
    public private(set) var revision = 0
    private let defaults: UserDefaults
    /// Called after the list changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "sourceOrder.enabled")
        recentFirst = defaults.bool(forKey: "sourceOrder.recentFirst")
        keys = defaults.packedList(forKey: "sourceOrder.v1") ?? []
    }
    /// Nothing arranged yet: `arrange` keeps the order it is given.
    public var isEmpty: Bool { keys.isEmpty }
    private func key(_ site: Site, origin: URL) -> String { EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: "") }

    /// `sites` in the saved order; sources it has not seen yet (a new subscription's) follow, in the order given.
    public func arrange(_ sites: [Site], origin: URL) -> [Site] {
        // Each source's key is worked out once, not twice per comparison: a key is a JSON encoding, and sorting a few
        // thousand sources that way held the main thread for seconds on every redraw of the search page, until the
        // system killed the app (#4088). Nothing saved keeps the order given.
        guard !keys.isEmpty else { return sites }
        let rank = Dictionary(keys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let ranks = sites.map { rank[key($0, origin: origin)] ?? Int.max }
        return sites.indices.sorted { ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] < ranks[$1] }.map { sites[$0] }
    }

    /// Each group's sources in the saved order, so moving a source on the Sources page moves it inside its group.
    /// The Pinned group keeps pin order: its menu's Move Up/Down/to Top/to Bottom move within that order, so
    /// re-sorting it here made those moves change nothing on screen while this order was on (#6029).
    public func arrange(_ groups: [SourceGroup], origin: URL) -> [SourceGroup] {
        groups.map { group in
            guard group.kind != .pinned else { return group }
            var group = group
            group.sites = arrange(group.sites, origin: origin)
            return group
        }
    }

    /// Saves `sites` as the order. Saved sources not among them (a subscription that is turned off)
    /// keep their places after them, so turning it back on doesn't lose its order.
    public func save(_ sites: [Site], origin: URL) {
        let ordered = sites.map { key($0, origin: origin) }, listed = Set(ordered)
        keys = ordered + keys.filter { !listed.contains($0) }
        defaults.set(packedList: keys, forKey: "sourceOrder.v1")
        revision += 1
        onChange?()
    }

    /// Keys saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        let next = EpisodeSkipSettings.rescope(keys, from: old, to: new)
        guard next != keys else { return }
        keys = next
        defaults.set(packedList: keys, forKey: "sourceOrder.v1")
        revision += 1
        onChange?()
    }

    /// The saved keys, in order, as iCloud sync compares them.
    public var savedKeys: [String] { keys }
    /// The list merged with other devices'.
    public func adopt(_ keys: [String]) {
        guard keys != self.keys else { return }
        self.keys = keys
        defaults.set(packedList: keys, forKey: "sourceOrder.v1")
        revision += 1
    }
}
