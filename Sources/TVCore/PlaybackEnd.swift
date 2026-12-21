import Foundation

/// What the player does when the playing item reaches its end and the queue did not move on to another (#8293).
public enum PlaybackEndDecision: Equatable, Sendable {
    /// Play the next file of the list the channel came from.
    case nextFile
    /// Play the video's next episode.
    case nextEpisode
    /// Nothing more to play: the player stays where it is.
    case stay
    /// Nothing more to play, and the player closes back to the page it was opened from (the video's detail page), as
    /// Apple TV does at the end of the last episode.
    case exit
}

public enum PlaybackEnd {
    /// The choice after playback finished: the next file, else the video's next episode, while Auto-play Next is on.
    /// With neither left, Apple TV (`leavesAtEnd`) closes the player back to the detail page instead of leaving the
    /// finished picture on screen; the other players stay as they did. With Auto-play Next off the player stays on
    /// every platform, as before.
    public static func decision(hasNextFile: Bool, hasNextEpisode: Bool, autoPlayNext: Bool, leavesAtEnd: Bool) -> PlaybackEndDecision {
        guard autoPlayNext else { return .stay }
        if hasNextFile { return .nextFile }
        if hasNextEpisode { return .nextEpisode }
        return leavesAtEnd ? .exit : .stay
    }
}
