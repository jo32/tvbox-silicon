import Foundation

/// Settings › Appearance › Show Store (#10968): the store's entry in Settings (the banner on iPhone and iPad,
/// the row on Mac and Apple TV) can be switched off, for people who already have Pro and don't want it taking
/// the top of the page. On unless turned off, so nothing changes until someone asks. The switch itself stays
/// in Appearance either way, so the entry can always be brought back.
public enum StoreEntry {
    public static let key = "settings.showsStore"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
