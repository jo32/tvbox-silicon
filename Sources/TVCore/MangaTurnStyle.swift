import Foundation
import CoreGraphics

/// How the manga paged reader moves from one screen to the next (#8408). The vertical (webtoon) reader keeps its
/// own scrolling and never uses this: a continuous strip has no leaf to turn.
///
/// The choice is the reader's, remembered across comics; `Slide` is the default so existing behaviour is unchanged.
public enum MangaTurnStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The current paged TabView: the page slides sideways under the finger.
    case slide
    /// A paper leaf curls after the finger, its back shows the mirrored page, with a shadow and a settling bounce.
    case curl
    /// The next page slides over the one being read, as a card laid on top.
    case cover

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .slide: L10n.text("Slide")
        case .curl: L10n.text("Curl")
        case .cover: L10n.text("Cover Turn")
        }
    }

    public var symbol: String {
        switch self {
        case .slide: "arrow.left.and.right"
        case .curl: "book.closed"
        case .cover: "square.on.square"
        }
    }
}

/// Pure geometry for a page turn. Kept out of the view so the decision, the travel limit and the neighbour screens
/// can be tested without a device (#8408's "flip flicker / moved past the end / positions not precomputed").
public enum MangaTurnDecision {
    /// A drag this fraction of a screen across turns the page on its own.
    public static let distanceRatio: CGFloat = 0.25
    /// A shorter drag still turns when the finger is moving fast enough.
    public static let flingDistanceRatio: CGFloat = 0.08
    public static let flingVelocityRatio: CGFloat = 0.6

    /// Caps the travel so a page never follows the finger past the screen it is turning to.
    public static func clamped(_ distance: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        return min(width, max(-width, distance))
    }

    /// How far through the turn the finger is, 0...1.
    public static func progress(distance: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(1, max(0, Double(abs(clamped(distance, width: width)) / width)))
    }

    /// Speed and displacement together: a long enough drag turns, or a short one thrown fast enough.
    /// A slow, short drag springs back.
    public static func shouldTurn(distance: CGFloat, velocity: CGFloat, width: CGFloat) -> Bool {
        guard width > 0 else { return false }
        let travelled = abs(distance)
        if travelled >= width * distanceRatio { return true }
        return travelled >= width * flingDistanceRatio && abs(velocity) >= width * flingVelocityRatio
    }

    /// Reading direction of a horizontal drag. A left-to-right comic turns forward when dragged left; a Japanese
    /// right-to-left comic reverses it. Returns +1 for the next screen, -1 for the previous.
    public static func step(translation: CGFloat, rightToLeft: Bool) -> Int {
        let forward = rightToLeft ? translation > 0 : translation < 0
        return forward ? 1 : -1
    }

    /// The screens beside `at`, used to lay out the neighbouring pages before the gesture starts, so a turn does not
    /// reveal a page that still has to find its place. `count` is the number of real screens; `count` itself is the
    /// end screen after the last page.
    public static func neighbours(at: Int, count: Int) -> (previous: Int?, next: Int?) {
        guard count > 0, at >= 0, at <= count else { return (nil, nil) }
        return (at > 0 ? at - 1 : nil, at + 1 < count ? at + 1 : nil)
    }
}
