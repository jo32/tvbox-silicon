import Foundation

/// Settings › Appearance › Show Full Poster Titles (#1753). Off retains the existing two-line poster titles.
/// Only growing, scrollable grids use the opt-in layout, not fixed-height shelves or Apple TV.
public enum PosterTitlePreference {
    public static let key = "lists.fullPosterTitles"
    public static let standard = false

    public static func current(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? standard
    }

    /// No cap when the full-title layout is active on an eligible grid.
    public static func lineLimit(fullTitles: Bool) -> Int? { fullTitles ? nil : 2 }
}
