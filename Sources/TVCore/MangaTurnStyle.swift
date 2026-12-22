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

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .slide: L10n.text("Slide")
        case .curl: L10n.text("Curl")
        }
    }

    public var symbol: String {
        switch self {
        case .slide: "arrow.left.and.right"
        case .curl: "book.closed"
        }
    }
}

public enum MangaTurnDecision {
    /// The screens beside `at`, used to lay out the neighbouring pages before the gesture starts, so a turn does not
    /// reveal a page that still has to find its place. `count` is the number of real screens; `count` itself is the
    /// end screen after the last page.
    public static func neighbours(at: Int, count: Int) -> (previous: Int?, next: Int?) {
        guard count > 0, at >= 0, at <= count else { return (nil, nil) }
        return (at > 0 ? at - 1 : nil, at + 1 < count ? at + 1 : nil)
    }
}
