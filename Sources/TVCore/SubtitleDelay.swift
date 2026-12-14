import Foundation

/// How late subtitles show, in seconds (#599). A source's subtitle file can sit ahead of its picture, and the
/// player has no other way to pull it back: the delay waits before a line AVPlayer hands over is drawn. Zero
/// keeps AVPlayer's own timing, so a viewer who never sets it sees no change.
public enum SubtitleDelay {
    public static let key = "subtitleDelay"
    /// Posted on the main thread when `save` stores a new delay, so a video playing takes it at once.
    public static let changed = Notification.Name("SubtitleDelayChanged")
    /// A subtitle running far ahead of the picture is a mismatched file, not a timing to correct by a minute.
    public static let range: ClosedRange<Double> = 0...30
    /// A tenth of a second: half-second steps overshot often enough that one tap was too little and two too much (#6303).
    public static let step: Double = 0.1

    public static func load(_ defaults: UserDefaults = .standard) -> Double {
        clamped(defaults.double(forKey: key))
    }

    public static func save(_ seconds: Double, _ defaults: UserDefaults = .standard) {
        defaults.set(clamped(seconds), forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// A delay the player can wait: a number in `range`, and 0 for anything that isn't one.
    public static func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        // To the millisecond: tenth-of-a-second steps (#6303) add up in binary to 0.30000000000000004, and stepping
        // back from there left 5.6e-17, shown as "+0.0 s" instead of In sync.
        return min(max((seconds * 1000).rounded() / 1000, range.lowerBound), range.upperBound)
    }

    /// How the delay reads in Settings and in the player's menu.
    public static func title(_ seconds: Double) -> String {
        clamped(seconds) == 0 ? L10n.text("In sync") : String(format: "%+.1f s", clamped(seconds))
    }
}
