import Foundation

/// The posters at the top of Watch Now and Discover on iPhone and iPad go round (#8907): on the last one, pulling on
/// past the end comes back to the first, as the Mac's Next arrow does. Before, the only way on was to swipe back.
public enum HeroLoop {
    /// How far past the end the pages are held, in points: about twice that far for the finger, since the pages give
    /// less and less there. A swipe that only meets the end bounces, as before.
    public static let pull = 36.0

    /// Whether a drag from `start`, let go at `released`, goes on to the first page. `end` is the last page's offset:
    /// a drag that began on an earlier page stops at the last one, however far it went.
    public static func goesRound(from start: Double, released: Double, end: Double) -> Bool {
        end > 0 && abs(start - end) < 12 && released - end >= pull
    }
}
