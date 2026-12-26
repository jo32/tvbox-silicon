import Foundation

/// Rows for managing visibility from a subscription's last good copy, without fetching or merging it.
public enum SubscriptionSourceVisibility {
    /// User-hidden sources remain editable here. A source the subscription itself marks search-only, an
    /// unsupported source, or a source with another origin cannot be made visible on the Sources page by a switch.
    public static func sources(in copy: Subscription) -> [Site] {
        let spider = copy.spiderURL
        var seen = Set<String>()
        return copy.sites.filter {
            $0.origin(or: copy.origin) == copy.origin && !$0.hidden && $0.canBrowse(jarURL: spider)
                && seen.insert($0.sourceKey).inserted
        }
    }

    /// The subscriptions the Recent Subscriptions shelf may show (#10087): never one switched off, and never
    /// one whose sources are all hidden — hiding a subscription's sources, or turning it off, used to leave
    /// its card on the shelf, where it read as exposed. `origin` is a subscription's copy's origin, nil while
    /// its copy hasn't loaded; `hiddenOrigins` are the origins with a hidden source, `visibleOrigins` those
    /// with a source still shown. See All still lists every subscription for managing it.
    public static func recentShelf(_ entries: [SubscriptionEntry], origin: (SubscriptionEntry) -> URL?,
                                   hiddenOrigins: Set<URL>, visibleOrigins: Set<URL>) -> [SubscriptionEntry] {
        entries.filter { entry in
            guard entry.enabled else { return false }
            guard let origin = origin(entry), hiddenOrigins.contains(origin) else { return true }
            return visibleOrigins.contains(origin)
        }
    }

    /// The same, from the page's groups made without the hidden sources (`SourceGroups.make`, `includeHidden: false`): only
    /// those hold the Hidden group. Made with them there is none, so nothing read as hidden and every card stayed (#8963).
    public static func recentShelf(_ entries: [SubscriptionEntry], origin: (SubscriptionEntry) -> URL?,
                                   groups: [SourceGroup]) -> [SubscriptionEntry] {
        var hidden = Set<URL>(), visible = Set<URL>()
        for group in groups {
            let origins = group.sites.compactMap { $0.provenance?.origin }
            if group.kind == .hidden { hidden.formUnion(origins) } else { visible.formUnion(origins) }
        }
        return recentShelf(entries, origin: origin, hiddenOrigins: hidden, visibleOrigins: visible)
    }

    /// A bounded page of the (possibly filtered) cached list. Every row is reachable, with no eager rendering
    /// of thousands of switches. Clamp an old page after a refresh removes sources.
    public static func page(of sites: [Site], index: Int) -> (sites: ArraySlice<Site>, index: Int, count: Int) {
        let size = 100
        let count = max(1, sites.count / size + (sites.count % size == 0 ? 0 : 1))
        let index = min(max(index, 0), count - 1)
        let start = index * size
        return (sites.dropFirst(start).prefix(size), index, count)
    }
}
