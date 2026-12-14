import Foundation

/// The source whose picks Watch Now and Discover show. Before profiles (#1456) this lived in one global
/// defaults key, so switching profiles could overwrite the choice: picking a non-recommended source in the
/// main profile, switching away and back, and finding the pick reset to Recommended (#6786). It now belongs
/// to the open profile, like the search histories and the other source choices.
public enum RecommendationSource {
    /// Kept for the main profile, whose defaults are the standard ones the app always used.
    public static let key = "recommendationSource"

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
