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
    /// Settings › Playback's fine-speed switch: offer 0.1× steps as well as the standard menu values (#4032).
    public static let fineControlKey = "player.fineSpeedControl"
    public static let standard: Float = 1.0

    /// The speeds offered by the in-player menus, the only legal values with fine control off.
    public static let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3, 4, 5, 6]

    /// The same menus with fine control on: 0.1× steps between 0.5× and 2×, plus the slower and faster options.
    /// Built from integers so the values match the floats a picker tags exactly.
    public static let fineSpeeds: [Float] = [0.25] + (5...20).map { Float($0) / 10 } + [2.5, 3, 4, 5, 6]

    /// Whether the menus offer the 0.1× steps.
    public static func fineControlEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: fineControlKey)
    }

    /// The speeds the player and Settings menus should show now.
    public static func menuSpeeds(defaults: UserDefaults = .standard) -> [Float] {
        fineControlEnabled(defaults: defaults) ? fineSpeeds : speeds
    }

    /// `speeds` turned so the one playing sits in the middle, its slower and faster neighbours beside it in their
    /// usual order (#11213). A menu can't be scrolled to a row, and listing the one playing first (#5174) put it
    /// at the far end from the speeds next to it, so switching meant hunting through the whole list. Turning the
    /// list keeps every speed next to the ones it sits between and puts the current one where the menu opens.
    /// A speed the list doesn't offer leaves the order as it is.
    public static func menuOrder(_ speeds: [Float], playing: Float) -> [Float] {
        guard let index = speeds.firstIndex(of: playing), speeds.count > 1 else { return speeds }
        let start = (index - speeds.count / 2 + speeds.count) % speeds.count
        return Array(speeds[start...]) + Array(speeds[..<start])
    }

    /// A speed is kept only when the current menus offer it, so an old fine value survives a switch back to coarse.
    public static func isValid(_ speed: Float, defaults: UserDefaults = .standard) -> Bool {
        speeds.contains(speed) || (fineControlEnabled(defaults: defaults) && fineSpeeds.contains(speed))
    }

    /// The speed a new player should start at.
    public static func load(defaults: UserDefaults = .standard) -> Float {
        let value = defaults.float(forKey: key)
        return isValid(value, defaults: defaults) ? value : standard
    }

    /// The speed set in Settings › Playback, or nil when none was ever set (videos then keep the player's speed).
    public static func chosen(defaults: UserDefaults = .standard) -> Float? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.float(forKey: key)
        return isValid(value, defaults: defaults) ? value : nil
    }

    /// Records the speed a new player should start at.
    public static func save(_ speed: Float, defaults: UserDefaults = .standard) {
        guard isValid(speed, defaults: defaults) else { return }
        defaults.set(speed, forKey: key)
    }

    /// The fastest an item that can't fast-forward plays: HLS without I-frame playlists, as nearly every online m3u8
    /// is, and every stream this app repackages as HLS on the device (MKV, DASH, FLV). Above 2× AVPlayer scans such a
    /// stream instead of playing it: it drops the buffered video, fetches the segments again and shows a few frames a
    /// second, so 3× played as a slideshow (#2550, #2679) and a 2.5× hold kept stopping to buffer (#2601). A file
    /// plays at 3× and faster in full.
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
