import Foundation

/// The posters at the top of Watch Now and Discover on iPhone and iPad go round (#8907, #10186): the last one stands once
/// more before the first, and the first once more after the last, so going round is a swipe like any other (#10423). Once
/// the pages rest on such a copy, the pager moves to the page itself, which looks the same.
public enum HeroLoop {
    /// How many pages the pager has for this many titles, and how many of them stand before the first title.
    public static func pages(_ count: Int) -> Int { count > 1 ? count + 2 : count }
    public static func lead(_ count: Int) -> Int { count > 1 ? 1 : 0 }

    /// The title at a place counted from the first one: -1 is the last title, `count` the first again.
    public static func title(at place: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let rest = place % count
        return rest < 0 ? rest + count : rest
    }

    /// The two titles a swipe is between, and how far it is from the first of them to the second (0 to 1).
    public static func blend(at place: Double, count: Int) -> (from: Int, to: Int, mix: Double) {
        guard count > 1, place.isFinite else { return (0, 0, 0) }
        let held = min(max(place, -1), Double(count)), whole = held.rounded(.down)
        return (title(at: Int(whole), count: count), title(at: Int(whole) + 1, count: count), held - whole)
    }
}
