import Foundation

/// The rate for listening sources (not songs or the novel reader's speech engine).
/// Keep the old presets and add 0.05× steps across the same supported range.
public enum MusicListeningSpeed {
    public static let key = "musicAudiobookSpeed"
    public static let presets: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]
    public static let range = 0.25...4.0
    public static let step = 0.05
    public static let standard = 1.0

    /// A short label for the rate, with the fine 0.05× steps (#4864).
    public static func label(_ rate: Double) -> String { rate.formatted(.number.precision(.fractionLength(0...2))) + "×" }
    /// The rate one fine step slower or faster; nil at the end of the range.
    public static func stepped(_ rate: Double, faster: Bool) -> Double? {
        let next = normalized(normalized(rate) + (faster ? step : -step))
        return next == normalized(rate) ? nil : next
    }

    /// Round through integer twentieths so dragging and stepping pick the same exact values.
    public static func normalized(_ rate: Double) -> Double {
        guard rate.isFinite, rate > 0 else { return standard }
        let bounded = min(range.upperBound, max(range.lowerBound, rate))
        return (bounded * 20).rounded() / 20
    }

    public static func load(defaults: UserDefaults = .standard) -> Double {
        normalized(defaults.double(forKey: key))
    }

    public static func save(_ rate: Double, defaults: UserDefaults = .standard) {
        defaults.set(normalized(rate), forKey: key)
    }
}
