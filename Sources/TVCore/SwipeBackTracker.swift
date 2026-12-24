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

    /// Forgets the gesture followed so far: the next one started where a swipe isn't Back's (over a strip, the sidebar,
    /// under the player), and its later events must not go by this one's axis.
    public mutating func reset() { self = SwipeBackTracker() }

    /// One scroll event. `starts` is the gesture's first event, `momentum` the glide after the fingers
    /// lift, and `directionInverted` is the event's `isDirectionInvertedFromDevice` (natural scrolling):
    /// with it, fingers moving right report a positive `dx`; without it, a negative one. Either way,
    /// fingers moving right is Back, as it is in Safari.
    ///
    /// `tracked`: the event has a phase, so it is part of a gesture. A mouse smoothed by its driver or a scrolling tool
    /// sends precise deltas with none, so nothing would say where one gesture ends and the next starts: a single sideways
    /// event kept every later scroll from the page until the app was quit (#9462). Those events are the page's.
    public mutating func swipe(dx: Double, dy: Double, directionInverted: Bool, starts: Bool, momentum: Bool, tracked: Bool = true) -> Outcome {
        guard tracked else { return .ignore }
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
