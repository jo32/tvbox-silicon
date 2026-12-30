import Foundation

/// Launch Page's choice to open where the viewer left off (#10550). The choice itself is kept with the launch page, as
/// `value` under "launchSection", so backups carry it; the page last opened stays on this device.
public enum LastOpenedPage {
    public static let value = "lastOpened"
    static let key = "lastOpenedPage"

    public static func isChosen(_ defaults: UserDefaults) -> Bool { defaults.string(forKey: "launchSection") == value }

    /// Notes `page` as the one open now. Nothing is written while another launch page is chosen.
    public static func remember(_ page: String, in defaults: UserDefaults) {
        guard isChosen(defaults), defaults.string(forKey: key) != page else { return }
        defaults.set(page, forKey: key)
    }

    /// The page to open on, or nil when another launch page is chosen or none was noted yet.
    public static func page(in defaults: UserDefaults) -> String? { isChosen(defaults) ? defaults.string(forKey: key) : nil }
}
