import Foundation

/// Covers the viewer set by hand, remembered per resource so an incremental merge never overwrites them. A protected
/// resource is skipped as a fill target and is not used as the cover source for its sibling lines. Local to this
/// device, like `TitleSearchOverride`; a blank entry removes the mark.
public enum UnifiedCoverProtection {
    public static let key = "unifiedCover.protected.v1"
    private static let limit = 2000

    /// The resource keys currently protected.
    public static func protectedKeys(defaults: UserDefaults = .standard) -> Set<String> {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    public static func isProtected(_ resourceKey: String, defaults: UserDefaults = .standard) -> Bool {
        protectedKeys(defaults: defaults).contains(resourceKey)
    }

    /// Marks or clears a resource. Clearing lets the next merge fill it from the best line again.
    public static func setProtected(_ resourceKey: String, _ protected: Bool, defaults: UserDefaults = .standard) {
        var keys = protectedKeys(defaults: defaults)
        if protected { keys.insert(resourceKey) } else { keys.remove(resourceKey) }
        save(keys, defaults: defaults)
    }

    private static func save(_ keys: Set<String>, defaults: UserDefaults) {
        if keys.isEmpty { defaults.removeObject(forKey: key); return }
        let kept = Array(keys.prefix(limit))
        guard let data = try? JSONEncoder().encode(kept) else { return }
        defaults.set(data, forKey: key)
    }
}
