#if os(iOS) || os(tvOS)
import SwiftUI
import TVCore

/// The moment between one episode's end and the next one's first picture. With the app in the background nothing plays
/// then, so iOS may suspend it before the next link is found, and the next episode never started (#4704).
@MainActor final class EpisodeHandover {
    private var task = UIBackgroundTaskIdentifier.invalid

    /// Keeps the app running until `session` plays something other than `ended`, for half a minute at most.
    static func hold(_ session: PlaybackSession, after ended: Channel) {
        guard UIApplication.shared.applicationState != .active else { return }
        let handover = EpisodeHandover()
        handover.begin()
        Task { [weak session] in
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let session else { break }
                if session.castChannel != nil, session.castChannel != ended, session.position >= 1 || session.error != nil { break }
            }
            handover.end()
        }
    }

    private func begin() {
        task = UIApplication.shared.beginBackgroundTask(withName: "Next episode") { [self] in
            MainActor.assumeIsolated { end() }
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }

    /// Starts the episode after `channel` in the window that floats, for one the queue couldn't carry on into: a file
    /// the player converts as it plays, or a link found too late. `moved` learns the episode before it starts;
    /// `isCurrent` says whether the window still shows `channel`. mpv draws in a layer of its own, which an open window
    /// can't change to, so there the window stays on the end as before, or closes when only the next episode needs it.
    static func playOn(_ session: PlaybackSession, after channel: Channel, store: Store, isCurrent: @escaping (Channel) -> Bool,
                       moved: @escaping (Channel) -> Void, close: @escaping () -> Void) {
        guard channel.replay == nil, store.autoPlayNext, session.mpv == nil, !store.videoPlaylists.endsAtItem(channel.historyContext) else { return }
        hold(session, after: channel)
        Task { [weak store, weak session] in
            guard let store, let next = await store.upcomingEpisode(after: channel, isCurrent: isCurrent), let session, isCurrent(channel) else { return }
            Diagnostics.shared.record(.info, "player", "next episode started in the floating window name=\(next.name)")
            store.followFloating(to: next, from: channel)
            session.keepsLastFrame = true
            startCatalogPlayback(session, channel: next, store: store)
            moved(next)
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(500))
                guard isCurrent(next) else { return }
                if session.mpv != nil { return close() }
                if session.position >= 1 || session.error != nil { return }
            }
        }
    }
}
#endif
