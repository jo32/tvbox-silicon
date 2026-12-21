import Foundation

/// A long title on an Apple TV search result (#6807). The poster card shows two lines of it and cuts the rest in the
/// middle, and on the TV there is no list layout, no pointer to hover and no text to select, so the rest could not be
/// read anywhere on the page. While the card has focus, the whole title, wrapped at the card's width, moves up through
/// those two lines and back. This works out whether it needs to move and how far and how long.
public struct TitleScroll: Equatable, Sendable {
    /// How far the wrapped title moves up: its height less the lines the card shows.
    public let distance: Double
    /// How long the move up takes: `distance` at `speed`, never quicker than `shortest`.
    public let duration: Double

    /// Points a second. A line of the card's title is about 36 pt on the TV, so about a line every second and a half:
    /// slow enough to read from the sofa.
    public static let speed = 24.0
    /// The quickest a move may be, so a title one word too long doesn't jump.
    public static let shortest = 1.2
    /// How long the start of the title stays before it moves, so focus landing on a card shows its first lines first.
    public static let leadIn = 1.0
    /// How long the end of the title stays before it goes back to the start.
    public static let hold = 1.6
    /// How long the way back takes.
    public static let back = 0.3
    /// Less than this over the lines shown is rounding in the layout, not a hidden line.
    public static let slack = 1.0

    /// Nil when the title fits the lines shown, or when either height isn't a usable number: tvOS 17 and iOS 17 hand
    /// sizes that aren't finite to a layout pass before the grid is laid out (#5622).
    public init?(titleHeight: Double, shownHeight: Double, speed: Double = TitleScroll.speed) {
        guard titleHeight.isFinite, shownHeight.isFinite, speed.isFinite, shownHeight > 0, speed > 0 else { return nil }
        let distance = titleHeight - shownHeight
        guard distance > Self.slack else { return nil }
        self.distance = distance
        duration = max(distance / speed, Self.shortest)
    }

    /// One round: the start held, the move up, the end held, and the way back.
    public var period: Double { Self.leadIn + duration + Self.hold + Self.back }
}

/// The title in the iPhone and iPad player's top row (#4859): one line, cut at its end when the video's name is longer
/// than the room beside Back and the buttons, so the end of a long file name, often the episode, couldn't be read while
/// watching. While the controls show, the whole name moves sideways through that line in the same rounds as a TV
/// search result's title: the start held, the move, the end held, the way back.
extension TitleScroll {
    /// Points a second for one line moving sideways. The player's title is the headline font, about 17 pt a CJK
    /// character, so a little over two characters a second: slower than reading, so no word goes by unread.
    public static let lineSpeed = 40.0

    /// Nil when the name fits the line, or when either width isn't a usable number yet.
    public init?(titleWidth: Double, shownWidth: Double, speed: Double = TitleScroll.lineSpeed) {
        self.init(titleHeight: titleWidth, shownHeight: shownWidth, speed: speed)
    }

    /// How far the title has moved `time` seconds into its rounds, from 0 (its start shown) to `distance` (its end
    /// shown). The player keeps the time across the controls hiding and showing again, so a round the 3 s auto-hide cut
    /// short goes on from where it stopped rather than starting over and never reaching the end.
    public func offset(at time: Double) -> Double {
        guard time.isFinite, time > 0 else { return 0 }
        var into = time.truncatingRemainder(dividingBy: period)
        if into < Self.leadIn { return 0 }
        into -= Self.leadIn
        if into < duration { return distance * into / duration }
        into -= duration
        if into < Self.hold { return distance }
        into -= Self.hold
        // The way back eases in and out, as the TV card's does.
        let part = min(into / Self.back, 1)
        return distance * (1 - part * part * (3 - 2 * part))
    }
}
