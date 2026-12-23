import Foundation

/// A docked player's settings card, independent of the transient safe area of its moving Form.
public enum PlayerPanelLayout {
    public static let inset: CGFloat = 16
    public static let minimumTileWidth: CGFloat = 74
    public static let tileSpacing: CGFloat = 8

    /// The intended width between the card's two side insets, even while a slide moves across the safe area.
    public static func tileWidth(panelWidth: CGFloat) -> CGFloat {
        guard panelWidth.isFinite else { return 0 }
        return max(0, panelWidth - 2 * inset)
    }

    /// Three across on a typical phone in landscape, four on a broad card. A real window resize
    /// supplies a new card width; crossing the safe-area strip during a drag does not.
    public static func tileColumns(contentWidth: CGFloat) -> Int {
        guard contentWidth.isFinite, contentWidth > 0 else { return 1 }
        let count = (contentWidth + tileSpacing) / (minimumTileWidth + tileSpacing)
        return Int(min(4, max(1, count)))
    }
}
