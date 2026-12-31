import Foundation

/// Respect the iPhone's silent switch (#7707): with the switch on, video and music follow the
/// Ring/Silent switch (or the Action button set to Silent Mode) instead of sounding through it, as
/// they do today. Off unless turned on, so nothing changes for anyone who leaves it off.
///
/// iOS offers no way to read the switch, and no notice when it flips: the audio session's category
/// is the whole mechanism. `.playback` ignores the switch; `.soloAmbient` and `.ambient` obey it.
/// The price of obeying it is the system's, not a choice here: neither ambient category plays in
/// the background, so Play Sound in Background, Picture in Picture sound and music with the screen
/// off stop while this is on. The Settings note says so.
public enum SilentSwitch {
    public static let key = "player.respectSilentSwitch"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }

    /// Settings' note under the switch.
    public static var note: String {
        L10n.text("With Respect Silent Switch on, video and music are silent while the iPhone's silent switch is on. Sound then stops in the background and with the screen off, even with Play Sound in Background or Picture in Picture on.")
    }

    /// The audio session a player asks for, named without AVFoundation so the choice is testable
    /// everywhere; the app maps each name to its `AVAudioSession` value.
    public struct Session: Equatable, Sendable {
        public enum Category: Equatable, Sendable {
            /// Sounds through the silent switch, and plays in the background: today's behaviour.
            case playback
            /// Obeys the silent switch and interrupts other apps, as playback does.
            case soloAmbient
            /// Obeys the silent switch and mixes with other apps, as Play Alongside Other Apps asks.
            case ambient
        }

        public var category: Category
        /// Movie playback's mode, which only the playback category takes; the ambient ones use the
        /// default mode.
        public var movieMode: Bool
        /// Mix with other apps' sound instead of interrupting it. Ambient mixes by itself, so it
        /// never carries the option.
        public var mixesWithOthers: Bool

        public init(category: Category, movieMode: Bool, mixesWithOthers: Bool) {
            self.category = category
            self.movieMode = movieMode
            self.mixesWithOthers = mixesWithOthers
        }
    }

    /// The session for one player. `movie` is the video player (its mode, never mixing); music
    /// passes its Play Alongside Other Apps choice as `mixesWithOthers`.
    public static func session(respecting: Bool, movie: Bool, mixesWithOthers: Bool = false) -> Session {
        guard respecting else {
            return Session(category: .playback, movieMode: movie, mixesWithOthers: mixesWithOthers)
        }
        if mixesWithOthers {
            return Session(category: .ambient, movieMode: false, mixesWithOthers: false)
        }
        return Session(category: .soloAmbient, movieMode: false, mixesWithOthers: false)
    }

    /// The session as the switch in Settings currently stands.
    public static func session(movie: Bool, mixesWithOthers: Bool = false,
                               defaults: UserDefaults = .standard) -> Session {
        session(respecting: isOn(defaults), movie: movie, mixesWithOthers: mixesWithOthers)
    }
}
