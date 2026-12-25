import Foundation

/// The source whose picks Watch Now and Discover show. Before profiles (#1456) this lived in one global
/// defaults key, so switching profiles could overwrite the choice: picking a non-recommended source in the
/// main profile, switching away and back, and finding the pick reset to Recommended (#6786). It now belongs
/// to the open profile, like the search histories and the other source choices.
public enum RecommendationSource {
    /// Kept for the main profile, whose defaults are the standard ones the app always used.
    public static let key = "recommendationSource"

    /// An optional source to start on when Watch Now is the launch page (#5442). It does not replace the
    /// current recommendation choice until the profile opens, so the viewer can freely switch sources afterwards.
    public static let launchKey = "recommendationLaunchSource"

    /// The merge's temporary `key` can change when subscriptions are reordered. Qualify the original key by
    /// its own subscription, not the merged origin or a display name. Hash the scope so this setting carries no
    /// subscription address or sign-in information in a backup.
    public static func launchID(_ site: Site, origin: URL) -> String {
        SourceLists.accessibilityID(EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: ""))
    }

    /// Only accept a unique, currently browsable source supplied by the caller. Duplicate scopes must not pick
    /// one of two candidates by list order, nor should a disappeared or hidden source resolve to its namesake.
    public static func launchSite(_ id: String?, sites: [Site], origin: URL) -> Site? {
        guard let id, !id.isEmpty else { return nil }
        let matches = sites.filter { launchID($0, origin: origin) == id }
        return matches.count == 1 ? matches.first : nil
    }

    /// The same set for presentation: do not offer a choice we could not resolve unambiguously at launch.
    public static func launchChoices(sites: [Site], origin: URL) -> [Site] {
        let ids = sites.map { launchID($0, origin: origin) }
        let counts = Dictionary(ids.map { ($0, 1) }, uniquingKeysWith: +)
        return zip(sites, ids).compactMap { counts[$0.1] == 1 ? $0.0 : nil }
    }

    /// Open on the opted-in source, if it still exists. Otherwise leave the ordinary last-choice/fallback path alone.
    public static func applyLaunchPreference(to defaults: UserDefaults, sites: [Site], origin: URL) {
        guard let site = launchSite(defaults.string(forKey: launchKey), sites: sites, origin: origin) else { return }
        defaults.set(site.key, forKey: key)
    }

    /// Brings a profile created before this key was per-profile onto its own value. The main profile already
    /// reads the standard defaults, so its existing pick needs no work; another profile that never chose a
    /// source inherits the value that used to be shared, once, so upgrading does not silently reset it.
    /// Later changes in either profile are kept apart.
    ///
    /// - Parameters:
    ///   - legacy: the standard defaults holding the pre-profile, shared value.
    ///   - store: the open profile's defaults; when it is `legacy` (the main profile) there is nothing to move.
    public static func adopt(from legacy: UserDefaults = .standard, into store: UserDefaults) {
        guard store !== legacy, store.object(forKey: key) == nil else { return }
        guard let shared = legacy.string(forKey: key), !shared.isEmpty else { return }
        store.set(shared, forKey: key)
    }
}
