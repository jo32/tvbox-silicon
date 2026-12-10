import Foundation

/// Optional ceiling on the video player's own volume.
///
/// Video playback keeps its volume in `playerVolume` and multiplies the system output by it. That value
/// defaults to full scale (1), so on a device/IPadOS combination that applies a high output level to
/// the `.playback` category, a viewer has no in-app way to bring video down without also silencing
/// music and the rest of the system. A cap limits only the player's multiplier.
///
/// The standard value is 1 (no cap): existing installs play exactly as before. It never changes the
/// system volume, and it is separate from the music player's volume.
public enum VideoVolumeCap {
    public static let key = "player.videoVolumeCap"
    /// No cap. Stored as 1 so no UserDefaults entry is needed for the default.
    public static let standard = 1.0
    /// Choices shown in Settings, with 1 (Off) first.
    public static let choices: [Double] = [1, 0.75, 0.5, 0.25]

    /// The stored cap, clamped to 0...1. A missing or invalid value means no cap.
    public static func stored(_ defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: key) != nil else { return standard }
        let value = defaults.double(forKey: key)
        return value.isFinite ? min(1, max(0, value)) : standard
    }

    /// Limits `level` to the cap. Both values end up in 0...1, and a cap of 1 leaves the level alone.
    public static func applied(_ level: Float, cap: Double) -> Float {
        let safeLevel = level.isFinite ? min(1, max(0, level)) : 0
        let safeCap = Float(cap.isFinite ? min(1, max(0, cap)) : standard)
        return min(safeLevel, safeCap)
    }

    /// Writes a cap and returns the value actually stored.
    @discardableResult
    public static func save(_ cap: Double, defaults: UserDefaults = .standard) -> Double {
        let value = cap.isFinite ? min(1, max(0, cap)) : standard
        defaults.set(value, forKey: key)
        return value
    }
}
