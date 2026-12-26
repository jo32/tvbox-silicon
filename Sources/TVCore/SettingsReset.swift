import Foundation

/// Restore Default Settings (#6292): puts the app's preferences back to what a new install has, by removing what was saved
/// for them. Only the keys it is given: never subscriptions, accounts, favorites, history or downloads.
public enum SettingsReset {
    /// How many of `keys` had been changed. `keeping` stay as they are.
    @discardableResult public static func reset(_ defaults: UserDefaults, keys: some Sequence<String>, keeping: Set<String> = []) -> Int {
        var count = 0
        for key in Set(keys).subtracting(keeping) where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
            count += 1
        }
        return count
    }
}
