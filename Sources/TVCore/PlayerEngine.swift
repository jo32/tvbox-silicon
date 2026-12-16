import Foundation

/// Which engine plays a video (`Docs/mpv-player-plan.md`), picked in the player's menu and kept for the next video.
public enum PlayerEngine: String, CaseIterable, Sendable {
    /// mpv for a file AVPlayer can only show converted (HDR on a screen that shows no HDR); AVPlayer for the rest,
    /// so Dolby Vision, Atmos and AirPlay keep working.
    case automatic
    /// AVPlayer for everything, as before mpv: such files play converted.
    case avPlayer = "avplayer"
    /// mpv for every file the app repackages (MKV and the other formats AVPlayer can't open itself).
    case mpv
    /// AetherEngine for every file the app repackages (`Docs/aether-engine.md`): FFmpeg reads the file, VideoToolbox
    /// decodes and AVFoundation shows it, so Dolby Vision, HDR and Atmos keep the system's own handling. Only where
    /// the YXAether framework runs (iOS and tvOS 17.4, every Mac, builds with it): the app's `PlayerEngine.offered`.
    /// Elsewhere mpv plays those files, except on Apple TVs below tvOS 17.4 (`applying(aetherRuns:mpvStandsIn:)`).
    case aether

    public static let key = "player.engine"

    public static var current: PlayerEngine {
        get { UserDefaults.standard.string(forKey: key).flatMap(PlayerEngine.init(rawValue:)) ?? .automatic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// The engines the Player Engine menu offers: Automatic, AVPlayer and mpv, and AetherEngine where it runs.
    public static func offered(aetherRuns: Bool) -> [PlayerEngine] {
        allCases.filter { $0 != .aether || aetherRuns }
    }

    /// This choice as it applies here: AetherEngine picked where it can't run (below iOS 17.4, a build without it, a
    /// framework that wouldn't load) plays in mpv, which takes the same files. Where mpv doesn't stand in
    /// (`mpvStandsIn` false: Apple TVs below tvOS 17.4, where mpv was never tried on a real one) it counts as Automatic.
    public func applying(aetherRuns: Bool, mpvStandsIn: Bool = true) -> PlayerEngine {
        guard self == .aether, !aetherRuns else { return self }
        return mpvStandsIn ? .mpv : .automatic
    }

    /// The engine that plays a file the repackager opens, after `failed` engines already failed on it, for this
    /// choice as it applies: AetherEngine falls back to mpv, and mpv to AVPlayer (nil: the file plays converted
    /// through AVPlayer, as before the other engines). AVPlayer's choice never uses another engine.
    public func engine(after failed: Set<PlayerEngine>) -> PlayerEngine? {
        switch self {
        case .avPlayer: nil
        case .aether where !failed.contains(.aether): .aether
        case .automatic, .mpv, .aether: failed.contains(.mpv) ? nil : .mpv
        }
    }

    public var title: String {
        switch self {
        case .automatic: L10n.text("Automatic")
        case .avPlayer: "AVPlayer"
        case .mpv: "mpv"
        case .aether: "AetherEngine"
        }
    }
}
