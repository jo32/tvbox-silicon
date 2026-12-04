import Foundation

/// An episode whose line failed to resolve, played after all (#4081, #4131): a plugin's per-title line data expires
/// (after the Mac slept, say), so every line of the title fails until its details are asked for again. Resume does this
/// already; picking an episode, Next and Previous go the same way.
public enum EpisodeRecovery {
    public struct Recovered<Played> {
        /// The details the episode was found in: the fresh ones when they came, for the player's later Next/Previous.
        public let video: Video
        public let episode: Episode
        public let played: Played
    }

    /// `context`'s episode again from fresh `details` (the cache skipped), then the same episode on each other line
    /// `otherLine` allows. Nil when nothing plays; only cancellation throws.
    public static func recover<Played>(_ context: PlaybackHistoryContext, in video: Video,
                                       isolation: isolated (any Actor)? = #isolation,
                                       otherLine: (Episode) -> Bool = { _ in true },
                                       details: () async throws -> Video,
                                       play: (Episode) async throws -> Played) async throws -> Recovered<Played>? {
        var current = video
        var failed: Episode?
        if let fresh = try? await details() {
            try Task.checkCancellation()
            // Many sources leave the poster out of their detail answer.
            current = fresh.keepingPoster(video.poster, headers: video.posterHeaders)
            if let again = context.episode(in: current.episodes) {
                if let played = try? await play(again) { return Recovered(video: current, episode: again, played: played) }
                try Task.checkCancellation()
                failed = again
            }
        }
        for alternate in EpisodePlaylist(current.episodes).alternates(for: context) where alternate != failed && otherLine(alternate) {
            try Task.checkCancellation()
            if let played = try? await play(alternate) { return Recovered(video: current, episode: alternate, played: played) }
        }
        try Task.checkCancellation()
        return nil
    }
}
