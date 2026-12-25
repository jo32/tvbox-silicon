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
