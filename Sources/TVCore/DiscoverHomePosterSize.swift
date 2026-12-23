import Foundation

/// The home poster wall can grow on wide Mac windows without shrinking the existing compact-window layout.
public enum DiscoverHomePosterSize {
    public static func width(available: Double, base: Double, gutter: Double, spacing: Double) -> Double {
        guard available.isFinite, available > 0 else { return base }
        // Aim for six full portrait cards on a wide content area; keep horizontal browsing on very large displays.
        let ideal = ((available - 2 * gutter - 5 * spacing) / 6).rounded(.down)
        return min(base * 5 / 3, max(base, ideal))
    }
}
