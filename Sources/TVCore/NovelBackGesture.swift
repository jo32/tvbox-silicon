import CoreGraphics
import Foundation

// Reading-page back gestures. The reader has two content gestures: a horizontal swipe turns the
// page in the paged layout, and a vertical drag scrolls the chapter in the scroll layout. A back gesture must never
// steal either. The rule here is spatial: a drag belongs to the back gesture only when it begins inside a narrow
// screen edge, and only when its movement is clearly along that edge's axis. A drag beginning in the content keeps
// its old meaning, whatever distance it travels. The side edges are on by default (#9093), as elsewhere in the
// app; a viewer who turned them off keeps that choice, and the bottom edge stays opt-in.

/// The arbitration rules for the two reading-page back gestures. Pure values so the boundary cases can be tested
/// without a device.
public enum NovelBackGesture {
    /// How far in from the side edge a drag must start to be considered a back gesture. Narrower than the
    /// page margin: a page turn often starts a thumb's width in from the edge, and at 28 pt those turns
    /// were read as backs and closed the book by chance (user report, on device).
    public static let edgeWidth: CGFloat = 12
    /// The bottom edge is taller: its lowest strip is the iPhone's own Home gesture.
    public static let bottomEdgeHeight: CGFloat = 48
    /// Travel before the gesture counts as a back, not a tap or a small accidental drag. Not longer: a short swipe from
    /// the edge itself that isn't a back turns the page instead, which is what #9093 reported.
    public static let minTravel: CGFloat = 80
    /// How far a drag goes before the back gesture is recognized beside the page's own gestures.
    public static let recognitionDistance: CGFloat = 28
    /// A drag's main axis must be this much longer than its other axis, so a diagonal scroll near the edge still scrolls.
    public static let axisRatio: CGFloat = 1.3

    /// A drag from the leading edge moving right: back. The horizontal motion must dominate the vertical one.
    public static func isSwipeBack(_ translation: CGSize) -> Bool {
        translation.width >= minTravel && translation.width > abs(translation.height) * axisRatio
    }

    /// A drag from the trailing edge moving left: the mirror of the leading-edge gesture. Keeping the direction
    /// in the rule means a leftward swipe at the leading edge still turns the page instead of going back.
    public static func isSwipeBackFromTrailing(_ translation: CGSize) -> Bool {
        -translation.width >= minTravel && -translation.width > abs(translation.height) * axisRatio
    }

    /// A drag from the bottom edge moving up: back. The vertical motion must dominate the horizontal one.
    public static func isSwipeUpBack(_ translation: CGSize) -> Bool {
        -translation.height >= minTravel && -translation.height > abs(translation.width) * axisRatio
    }

    /// Whether a point is inside the leading edge (for the swipe gesture's hit region).
    public static func inLeadingEdge(_ point: CGPoint) -> Bool {
        point.x >= 0 && point.x <= edgeWidth
    }

    /// Whether a point is inside the trailing edge, measured from the reader's size like the bottom edge.
    public static func inTrailingEdge(_ point: CGPoint, in size: CGSize) -> Bool {
        point.x >= size.width - edgeWidth && point.x <= size.width
    }

    /// Whether a point is inside the bottom edge (for the swipe-up gesture's hit region). The reader's size is
    /// supplied by the view so the rule stays a pure value test.
    public static func inBottomEdge(_ point: CGPoint, in size: CGSize) -> Bool {
        point.y >= size.height - bottomEdgeHeight
    }
}
