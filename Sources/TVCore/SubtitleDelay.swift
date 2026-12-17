import Foundation

/// How late (positive) or early (negative) the video's own subtitles show, in seconds (#599, #6030): Settings' Primary
/// Subtitle Delay, the starting point of every show the player's Sync panel hasn't adjusted (`PlaybackSyncStore`).
/// AVPlayer's lines wait before they are drawn, or are handed over early enough to show ahead of their time
/// (`SubtitleCues.ahead`); mpv and AetherEngine shift them themselves. Zero keeps the player's own timing.
public enum SubtitleDelay {
    public static let key = "subtitleDelay"
    /// Posted on the main thread when `save` stores a new delay, so a video playing takes it at once.
    public static let changed = Notification.Name("SubtitleDelayChanged")
    /// Either way (#6030): early subtitles used to have no fix. Beyond half a minute it's a mismatched file, not timing.
    public static let range: ClosedRange<Double> = -30...30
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
