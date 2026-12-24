import Foundation

/// The home heroes can keep their art without tinting the whole page (#6604).
public enum HeroTintPreference {
    public static let key = "discover.heroTint"
    public static let standard = true

    /// End the neutral artwork fade before the hero's lower controls, including on a short, wide hero.
    /// The mask applies only to the hero, not its enclosing scrolling page.
    public static func fadeEnd(height: CGFloat) -> CGFloat {
        guard height.isFinite, height > 0 else { return 0 }
        return max(0, min(0.56, 1 - 230 / height))
    }
}
