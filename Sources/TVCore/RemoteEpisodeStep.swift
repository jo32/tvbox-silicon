import Foundation

/// The Siri Remote's up and down clicks while an episode plays with the picture bare (#10846): up plays the previous
/// episode and down the next, as the clicks go through a live channel's list (`LiveChannelZap`). Off unless turned on
/// in Settings. Swipes are untouched, and with the transport bar, a menu or the info panel up the clicks stay AVKit's.
public enum RemoteEpisodeStep {
    public static let key = "player.remoteStepsEpisodes"

    /// Whether the clicks are offered at all: turned on, for a video (not live) whose picture has started. While it
    /// loads or after it fails the clicks stay AVKit's, so one press never switches twice.
    public static func offered(enabled: Bool, live: Bool, showsPicture: Bool, failed: Bool) -> Bool {
        enabled && !live && showsPicture && !failed
    }

    /// Whether a click in one direction switches: there is an episode that way and none is being opened. At either end
    /// of a series the click stays AVKit's.
    public static func takes(hasStep: Bool, busy: Bool) -> Bool { hasStep && !busy }
}
