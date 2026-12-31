import Foundation

/// What the player does when the playing item reaches its end and the queue did not move on to another (#8293).
public enum PlaybackEndDecision: Equatable, Sendable {
    /// Play the same video again from the start (#11402).
    case repeatCurrent
    /// Play the next file of the list the channel came from.
    case nextFile
    /// Play the video's next episode.
    case nextEpisode
    /// Play the next entry of the video playlist being played in order (#6024).
    case nextInPlaylist
    /// Nothing more to play: the player stays where it is.
    case stay
    /// Nothing more to play, and the player closes back to the page it was opened from (the video's detail page), as
    /// Apple TV does at the end of the last episode.
    case exit
}

public enum PlaybackEnd {
    /// The choice after playback finished: the next file, else the video's next episode, while Auto-play Next is on.
    /// With neither left, Apple TV (`leavesAtEnd`) closes the player back to the detail page instead of leaving the
    /// finished picture on screen; the other players stay as they did, unless Return to Video Page at End is on
    /// (`PlaybackEndReturn`, #1827). With Auto-play Next off the player stays on every platform, as before.
    public static func decision(hasNextFile: Bool, hasNextEpisode: Bool, autoPlayNext: Bool, leavesAtEnd: Bool,
                                repeatCurrent: Bool = false) -> PlaybackEndDecision {
        // Repeat Current Video (#11402) is its own switch, separate from Auto-play Next: while it is on the
        // same video starts over and nothing queues after it, whatever Auto-play Next says.
        if repeatCurrent { return .repeatCurrent }
        guard autoPlayNext else { return .stay }
        if hasNextFile { return .nextFile }
        if hasNextEpisode { return .nextEpisode }
        return leavesAtEnd ? .exit : .stay
    }

    /// The same choice while a video playlist may be playing in order (#6024). Its next entry comes after a single
    /// episode or file, in place of the title's next episode or the folder's next file, and after a whole title's last
    /// episode. Once its last entry ends the playlist is done: the player stays, or on Apple TV closes, as at the end of
    /// a last episode. Anything else (no playlist, or what ended isn't its entry) ends as `decision` says. With Auto-play
    /// Next off the player stays, as for episodes.
    public static func decision(hasNextFile: Bool, hasNextEpisode: Bool, autoPlayNext: Bool, leavesAtEnd: Bool,
                                playlist: VideoPlaylistStep, repeatCurrent: Bool = false) -> PlaybackEndDecision {
        if repeatCurrent { return .repeatCurrent }
        guard autoPlayNext else { return .stay }
        switch playlist {
        case .next: return .nextInPlaylist
        case .finished: return leavesAtEnd ? .exit : .stay
        case .withinItem, .notPlaylist:
            return decision(hasNextFile: hasNextFile, hasNextEpisode: hasNextEpisode, autoPlayNext: autoPlayNext, leavesAtEnd: leavesAtEnd)
        }
    }
}
