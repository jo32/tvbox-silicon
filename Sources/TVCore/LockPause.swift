import Foundation

/// Locking the iPhone or iPad pauses the video (#8520), also when Play Sound in Background or Picture in Picture
/// would keep it going on leaving the app. Off unless turned on: with both of those off, leaving the app or locking
/// the device already pauses it (#6454), and some keep the sound playing on purpose with the screen off.
///
/// iOS tells an app the device locked only as protected data becoming unavailable: a device with a passcode (Face ID
/// and Touch ID need one), a moment after the screen goes dark. No private lock notice is used.
public enum LockPause {
    public static let key = "player.pauseOnLock"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }

    /// Settings' note under the switch.
    public static var note: String {
        L10n.text("With Pause When Locked on, locking the device pauses the video, even with Play Sound in Background or Picture in Picture on. It needs a passcode on the device, and can take a few seconds after the screen goes dark.")
    }

    /// What the player is doing as the device locks.
    public struct Moment: Equatable, Sendable {
        /// The switch in Settings.
        public var isOn: Bool
        /// The video is playing here, not paused by the viewer or already by leaving the app (#6454).
        public var playing: Bool
        /// The app is in the background, as it always is once the device has locked. A notice while the app is
        /// active can't be a lock and is let be.
        public var away: Bool
        /// Played on another screen: cast, AirPlay or a playback handed to another device. The TV is the one being
        /// watched, so locking the phone leaves it playing, as the player's other pauses do (#6454).
        public var playingElsewhere: Bool

        public init(isOn: Bool, playing: Bool, away: Bool = true, playingElsewhere: Bool = false) {
            self.isOn = isOn
            self.playing = playing
            self.away = away
            self.playingElsewhere = playingElsewhere
        }
    }

    /// What locking the device does to the video.
    public enum Outcome: Equatable, Sendable {
        /// Left as it is: the switch is off, nothing plays here, or it plays on another screen.
        case keepsGoing
        /// Paused. `resumesOnReturn`: the player screen is open, so coming back to the app plays on, as leaving
        /// with both switches off does (#6454). A video floating in Picture in Picture after its screen closed
        /// stays paused in its window until the viewer plays it.
        case pauses(resumesOnReturn: Bool)
    }

    /// `playerOpen`: the player screen is up, rather than the video only floating in its window.
    public static func outcome(_ moment: Moment, playerOpen: Bool = true) -> Outcome {
        guard moment.isOn, moment.playing, moment.away, !moment.playingElsewhere else { return .keepsGoing }
        return .pauses(resumesOnReturn: playerOpen)
    }
}
