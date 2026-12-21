import CoreGraphics

/// Where a horizontal pager is clipped on a screen with insets at its sides. iPhone Duo's outer screen has them on one
/// side only (84 pt beside the camera and the side bar, 0 on the other, #6206). A SwiftUI scroll view there draws its
/// content into that side's inset, past its own frame, so a pager showed the next page's opening in the strip beside the
/// current one: a long title, whose two lines fill most of the page's width, reached into the strip under the side bar
/// (#8492). Clipping to the pager's own width keeps each page inside it. Above and below, the clip reaches far past the
/// frame, so nothing drawn over the top or the foot of the page is cut off.
public enum SideClip {
    /// How far the clip reaches above and below the frame.
    public static let reach: CGFloat = 1000

    /// The clip for a view with these bounds: exactly as wide, and `reach` taller at each end.
    public static func rect(_ bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX, y: bounds.minY - reach, width: bounds.width, height: bounds.height + reach * 2)
    }
}
