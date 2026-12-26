import Foundation

/// The iPhone watch page hides the tab bar, so its details fill the bottom of the screen (#10120).
/// A leftover tab-bar strip otherwise clips that foot at two heights. The last row still needs
/// room to scroll clear of the home indicator.
public enum WatchPageFoot {
    public static let basePadding: CGFloat = 24

    /// Bottom padding under the details once the page draws through the bottom safe area.
    public static func scrollPadding(homeIndicator: CGFloat) -> CGFloat {
        basePadding + max(0, homeIndicator)
    }
}
