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

    /// The page noted before another launch page was chosen, when it is still a valid launch choice. Choosing a
    /// fixed page does not erase this, so switching back to "Last Opened Page" restores it instead of the page
    /// open now (item B-15 of #10999).
    public static func remembered(_ defaults: UserDefaults, valid: (String) -> Bool) -> String? {
        guard let page = defaults.string(forKey: key), valid(page) else { return nil }
        return page
    }
}
