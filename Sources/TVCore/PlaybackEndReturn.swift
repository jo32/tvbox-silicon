import Foundation

/// Return to Video Page at End (#1827), Settings › Playback. When the last episode of a series or a film ends and
/// Auto-play next episode has nothing more to play, Apple TV closes the player back to the video's page (#8293). On
/// iPhone, iPad and the Mac the player stayed on the finished picture; with this switch on they close back to the
/// page the same way. Off unless turned on, so these players keep stopping where they did.
///
/// The video's page is the page the player was opened from: on iPad a full-screen player goes away over it, on the Mac
/// the player window closes in front of the library window, and on an iPhone watch page the picture leaves Full Screen
/// and the page shows the video's cover again.
public enum PlaybackEndReturn {
    public static let key = "player.returnsToPageAtEnd"
    /// Off on iPhone, iPad and the Mac, as they were. Apple TV has no switch: it always returns (#8293).
    public static let standard = false

    /// The switch as Settings left it.
    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil ? standard : defaults.bool(forKey: key)
    }

    /// Settings' note under the switch.
    public static var note: String {
        L10n.text("With Return to Video Page at End on, the player closes when the last episode or a film ends, back to the page you opened it from, as on Apple TV. It needs Auto-play next episode on in the player; with it off, the player stays.")
    }

    /// Whether the player closes back to the video's page once nothing more plays (`PlaybackEnd.decision`'s
    /// `leavesAtEnd`).
    ///
    /// - `returnsAtEnd`: Apple TV, or this switch on another player.
    /// - `live`: a live channel has no end to return from; nil (no session) counts as live, so nothing closes.
    /// - `stillPlaying`: the player still holds the channel that ended, not one the viewer opened meanwhile.
    /// - `episodeOfPage`: the channel is one of the episodes of the video page it plays from. A video played without
    ///   such a page has nowhere to go back to, so it stays.
    public static func leaves(returnsAtEnd: Bool, live: Bool?, stillPlaying: Bool, episodeOfPage: Bool) -> Bool {
        returnsAtEnd && live == false && stillPlaying && episodeOfPage
    }
}
