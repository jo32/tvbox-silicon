import Foundation

/// A two-finger swipe to the right over a pushed Mac page goes back, as in Safari and Finder (#1132).
/// macOS SwiftUI's `NavigationStack` has no such gesture of its own, and the page's vertical scroll view
/// would otherwise swallow the sideways movement, so the detail stack watches the scroll events itself
/// (`MacSwipeBack` in App/RootView.swift) and asks this tracker when a swipe has gone far enough.
///
/// Only precise deltas (a trackpad or a Magic Mouse) are fed in, in points. A gesture keeps the axis it
/// started on (`ScrollAxisLock`), so a page being scrolled up and down never turns into a Back halfway,
/// and momentum after the fingers lift never fires one either.
public struct SwipeBackTracker: Sendable {
    public enum Outcome: Sendable {
        /// Not a sideways swipe: the event belongs to the page under the pointer.
        case ignore
        /// A sideways swipe that has not gone back (yet, or any more): the page should not scroll with it.
        case sideways
        /// The swipe crossed the threshold: pop one page. Fires once per gesture.
        case back
    }

    /// How far right the fingers travel before the page goes back. Short enough to feel like Safari's,
    /// long enough that a sideways drift while scrolling a list does not leave the page.
    public static let threshold = 60.0

    private var axisLock = ScrollAxisLock()
    private var distance = 0.0
    private var fired = false

    public init() {}

    /// One scroll event. `starts` is the gesture's first event, `momentum` the glide after the fingers
    /// lift, and `directionInverted` is the event's `isDirectionInvertedFromDevice` (natural scrolling):
    /// with it, fingers moving right report a positive `dx`; without it, a negative one. Either way,
    /// fingers moving right is Back, as it is in Safari.
    public mutating func swipe(dx: Double, dy: Double, directionInverted: Bool, starts: Bool, momentum: Bool) -> Outcome {
        if starts {
            distance = 0
            fired = false
        }
        guard axisLock.axis(dx: dx, dy: dy, starts: starts, tracked: true) == .horizontal else { return .ignore }
        guard !momentum, !fired else { return .sideways }
        distance += directionInverted ? dx : -dx
        guard distance >= Self.threshold else { return .sideways }
        fired = true
        return .back
    }
}
