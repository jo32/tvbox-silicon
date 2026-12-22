import Foundation

/// The player's fine speed as a vertical slider, the way iOS sets the volume and brightness (#5363). With Settings ›
/// Playback › Fine Playback Speed on, the speed button lists the usual speeds and a Fine Playback Speed… row that opens
/// the slider, rather than twenty rows of 0.1× steps. The slider runs from 0.5× at the bottom to 2× at the top.
///
/// Every value it gives is built from whole tenths, as `PlaybackSpeed.fineSpeeds` is, so it is one of those floats
/// exactly and `PlaybackSpeed.isValid` keeps it.
public enum FineSpeedSlider {
    /// The slider's ends, in tenths of normal speed.
    public static let lowestTenths = 5
    public static let highestTenths = 20

    public static var lowest: Float { Float(lowestTenths) / 10 }
    public static var highest: Float { Float(highestTenths) / 10 }

    /// How many 0.1× steps the slider spans.
    static var stepCount: Int { highestTenths - lowestTenths }

    /// Every speed on the slider, slowest first.
    public static var stops: [Float] { (lowestTenths...highestTenths).map { Float($0) / 10 } }

    /// Where a speed sits on the slider: 0 at the bottom (0.5×), 1 at the top (2×). A speed off the slider (0.25×, 3×)
    /// sits at its nearer end; a speed that isn't a number sits at normal speed.
    public static func fraction(for speed: Float) -> Double {
        guard speed.isFinite else { return fraction(for: PlaybackSpeed.standard) }
        let tenths = min(max(Double(speed) * 10, Double(lowestTenths)), Double(highestTenths))
        return (tenths - Double(lowestTenths)) / Double(stepCount)
    }

    /// The speed at a point of the slider, to the nearest 0.1×. Points past the ends give the ends.
    public static func speed(at fraction: Double) -> Float {
        let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        return Float(lowestTenths + Int((clamped * Double(stepCount)).rounded())) / 10
    }

    /// The speed a drag has reached. `moved` is how far the finger went down the screen since it touched (a drag's
    /// vertical translation), `length` the slider's height: up is faster, and the whole height crosses the whole range.
    /// The drag starts from where `start` sits on the slider, so a speed off it starts from the nearer end.
    public static func speed(from start: Float, moved: Double, length: Double) -> Float {
        guard length > 0, length.isFinite, moved.isFinite else { return speed(at: fraction(for: start)) }
        return speed(at: fraction(for: start) - moved / length)
    }

    /// One 0.1× step faster or slower than `speed`, for VoiceOver's swipe up and down: the next stop past it, so 0.25×
    /// steps up to 0.5× and 3× steps down to 2×. Nil past the slider's end in that direction.
    public static func step(from speed: Float, faster: Bool) -> Float? {
        guard speed.isFinite else { return nil }
        // Counted in tenths, with a little slack, so a stop read back as 1.1000000238 is still 11 tenths, not past 11.
        let tenths = Double(speed) * 10
        let next = faster
            ? max(Int((tenths + 0.001).rounded(.down)) + 1, lowestTenths)
            : min(Int((tenths - 0.001).rounded(.up)) - 1, highestTenths)
        guard (lowestTenths...highestTenths).contains(next) else { return nil }
        return Float(next) / 10
    }

    /// The speeds the speed button lists with fine control on: the usual menu's, and the speed playing when it is a
    /// 0.1× step the usual menu lacks, so it can be seen and picked again. In order, slowest first.
    public static func menuSpeeds(playing: Float) -> [Float] {
        guard !PlaybackSpeed.speeds.contains(playing), PlaybackSpeed.fineSpeeds.contains(playing) else {
            return PlaybackSpeed.speeds
        }
        return (PlaybackSpeed.speeds + [playing]).sorted()
    }
}
