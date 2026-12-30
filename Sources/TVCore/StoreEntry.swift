import Foundation

/// Settings › Appearance › Hide Store (#10968): takes the store's entry out of Settings (the banner on iPhone and iPad, the
/// row on Mac and Apple TV). Off until the viewer turns it on. The switch itself stays in Appearance either way.
public enum StoreEntry {
    public static let key = "settings.hidesStore"

    public static func isHidden(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }
}
