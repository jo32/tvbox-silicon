import Foundation

/// The posters at the top of Watch Now and Discover on iPhone and iPad go round (#8907, #10186): on the last one,
/// pulling on past the end comes back to the first, and on the first one, pulling on past the start comes back to
/// the last, as the Mac's Next and Previous arrows do. Before, the last page could go on, but the first page
/// would not go the other way.
public enum HeroLoop {
    /// How far past an end the pages are held, in points: about twice that far for the finger, since the pages give
    /// less and less there. A swipe that only meets the end bounces, as before.
    public static let pull = 36.0

    /// Which page a wrap lands on.
    public enum Wrap: Equatable, Sendable {
        /// Pulled past the last page: go on to the first.
        case first
        /// Pulled past the first page: go back to the last.
        case last
    }

    /// Whether a drag from `start`, let go at `released`, goes on to the first page. `end` is the last page's offset:
    /// a drag that began on an earlier page stops at the last one, however far it went.
    public static func goesRound(from start: Double, released: Double, end: Double) -> Bool {
        wrap(from: start, released: released, end: end) == .first
    }

    /// Whether a drag from `start`, let go at `released`, goes back to the last page. A drag that began on a later
    /// page stops at the first one, however far it went.
    public static func goesBack(from start: Double, released: Double, end: Double) -> Bool {
        wrap(from: start, released: released, end: end) == .last
    }

    /// Where a drag wraps, if it pulled far enough past the first or last page. `end` is the last page's offset.
    public static func wrap(from start: Double, released: Double, end: Double) -> Wrap? {
        guard end > 0 else { return nil }
        if abs(start - end) < 12, released - end >= pull { return .first }
        if abs(start) < 12, -released >= pull { return .last }
        return nil
    }
}
