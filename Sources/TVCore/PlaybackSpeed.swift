import Foundation

/// The playback speed a new title starts at (Settings › Playback on iPhone and
/// iPad). It survives relaunching the app. A speed picked in the player stays
/// with its title (`TitleSpeed`); live channels and music are unaffected.
///
/// The value lives in `UserDefaults` under `key`, validated against the speeds
/// offered by the player menus, and defaults to `standard` (1×) when absent or
/// invalid.
public enum PlaybackSpeed {
    public static let key = "player.playbackSpeed"
    public static let standard: Float = 1.0

    /// The speeds offered by the in-player menus, the only legal values: 0.25×, 0.5× and 0.75×, then every tenth
    /// from 1× to 3× (the quarter steps 1.25× and 2.5× among them, #4032), then 4×.
    public static let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.1, 1.2, 1.25, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9,
                                         2, 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 3, 4]

    /// The speed a new player should start at.
    public static func load(defaults: UserDefaults = .standard) -> Float {
        let value = defaults.float(forKey: key)
        return speeds.contains(value) ? value : standard
    }

    /// The speed set in Settings › Playback, or nil when none was ever set (videos then keep the player's speed).
    public static func chosen(defaults: UserDefaults = .standard) -> Float? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.float(forKey: key)
        return speeds.contains(value) ? value : nil
    }

    /// Records the speed a new player should start at.
    public static func save(_ speed: Float, defaults: UserDefaults = .standard) {
        guard speeds.contains(speed) else { return }
        defaults.set(speed, forKey: key)
    }

    /// The fastest an item that can't fast-forward plays: HLS without I-frame playlists, as nearly every online m3u8
    /// is, and every stream this app repackages as HLS on the device (MKV, DASH, FLV). Above 2× AVPlayer scans such a
    /// stream instead of playing it: it drops the buffered video, fetches the segments again and shows a few frames a
    /// second, so 3× played as a slideshow (#2550, #2679) and a 2.5× hold kept stopping to buffer (#2601). A file
    /// plays at 3× and 4× in full.
    public static let withoutFastForward: Float = 2

    /// The fastest an item plays: nil for no limit, or while whether it can fast-forward isn't known yet.
    public static func limit(fastForward: Bool?) -> Float? {
        fastForward == false ? withoutFastForward : nil
    }

    /// `rate` as fast as `limit` allows.
    public static func playable(_ rate: Float, limit: Float?) -> Float {
        guard let limit, rate > limit else { return rate }
        return limit
    }

    /// A short label for a speed, matching the player menu ("1×", "1.5×", …).
    public static func speedLabel(_ speed: Float) -> String {
        speed == 1 ? "1×" : String(format: "%g×", speed)
    }
}
