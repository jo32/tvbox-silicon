import Foundation

/// Scope and search for the source page's local switcher (#7177).
public enum SitePageSwitch {
    /// Only sources from the same known subscription; a merged origin is never used as a fallback.
    public static func inSubscription(of current: Site, from sites: [Site]) -> [Site] {
        guard let origin = current.provenance?.origin else { return [] }
        return sites.filter { $0.provenance?.origin == origin }
    }

    /// Display at most 200 results in their existing order, with the current source reachable even for large groups.
    public static func matching(_ sites: [Site], query: String, selectedID: String) -> [Site] {
        let match = SourceNameMatch.Query(query)
        var seen = Set<String>()
        let matching = sites.filter {
            (SourceNameMatch.matches(match, $0.name) || SourceNameMatch.matches(match, key: $0.sourceKey))
                && seen.insert($0.id).inserted
        }
        let limited = Array(matching.prefix(200))
        if match.isEmpty, !limited.contains(where: { $0.id == selectedID }),
           let current = matching.first(where: { $0.id == selectedID }) {
            return Array(limited.prefix(199)) + [current]
        }
        return limited
    }
}
