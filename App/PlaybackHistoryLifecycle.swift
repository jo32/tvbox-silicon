import TVCore
#if os(iOS) || os(tvOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Saves the final sampled position and lets the history's background writer finish: before an iPhone, iPad or
/// Apple TV app is suspended, and before a Mac or Apple TV app quits.
@MainActor enum PlaybackHistoryLifecycle {
    #if os(iOS) || os(tvOS)
    static func enterBackground(history: PlaybackHistory) {
        let lease = BackgroundLease()
        lease.begin()
        let session = PlaybackSession.current
        session?.saveHistory()
        let playerHistory = session?.history
        Task { @MainActor in
            _ = await history.flushPersistence()
            if let playerHistory, playerHistory !== history { _ = await playerHistory.flushPersistence() }
            lease.end()
        }
    }

    @MainActor private final class BackgroundLease {
        private var identifier = UIBackgroundTaskIdentifier.invalid
        func begin() {
            identifier = UIApplication.shared.beginBackgroundTask(withName: "Playback history save") { [weak self] in
                Task { @MainActor [weak self] in self?.end() }
            }
        }
        func end() {
            guard identifier != .invalid else { return }
            let finished = identifier
            identifier = .invalid
            UIApplication.shared.endBackgroundTask(finished)
        }
    }
    #endif

    #if os(macOS) || os(tvOS)
    private static var terminationObserver: NSObjectProtocol?
    /// Switching Apple TV users can terminate the foreground app (#806). As on Mac, finish the writes
    /// for the profile open at that moment before the notification returns.
    static func saveOnTermination(_ store: Store) {
        guard terminationObserver == nil else { return }
        #if os(tvOS)
        let notification = UIApplication.willTerminateNotification
        #else
        let notification = NSApplication.willTerminateNotification
        #endif
        // No queue: the observer runs on the posting (main) thread before the app exits.
        terminationObserver = NotificationCenter.default.addObserver(forName: notification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                let history = store.playbackHistory
                let session = PlaybackSession.current
                session?.saveHistory()
                #if os(tvOS)
                // Merging another device's changes can queue a final history write too.
                store.cloudSync?.flushPending()
                #endif
                history.waitForPendingWrites()
                if let playerHistory = session?.history, playerHistory !== history { playerHistory.waitForPendingWrites() }
            }
        }
    }
    #endif
}
