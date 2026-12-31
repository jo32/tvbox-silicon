import Foundation

public enum HomeHeroPosterPreference {
    public static let key = "watchNow.heroPoster"
    public static let standard = true

    public static func current(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? standard
    }
}
