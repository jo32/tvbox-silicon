#if os(macOS)
import Foundation

/// The plugin hosts the Mac runs as processes of their own (Node, Java, Python; `LocalJarProcess`, `PluginProcess`).
/// Each one leaves when its stdin closes, as it does when the app quits, but only once it gets to read that: a plugin
/// busy in a loop never does, and its Node went on at 100% CPU after the app had quit, adopted by launchd (#1588).
/// The app stops the ones still running as it quits.
enum PluginChildren {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var running: Set<pid_t> = []
    nonisolated(unsafe) private static var observing = false

    /// After `run()`. One that already ended (its termination handler may come first) isn't kept.
    static func started(_ process: Process) {
        let pid = process.processIdentifier
        lock.withLock {
            running.insert(pid)
            guard !observing else { return }
            observing = true
            // NSApplication.willTerminateNotification, by name: TVCore doesn't link AppKit.
            NotificationCenter.default.addObserver(forName: .init("NSApplicationWillTerminateNotification"), object: nil, queue: nil) { _ in
                stopAll()
            }
        }
        if !process.isRunning { ended(pid) }
    }

    static func ended(_ pid: pid_t) { _ = lock.withLock { running.remove(pid) } }

    static func isKept(_ pid: pid_t) -> Bool { lock.withLock { running.contains(pid) } }

    /// SIGKILL: the app is leaving, a host keeps nothing that needs saving, and a plugin may catch SIGTERM.
    static func stopAll() {
        let pids = lock.withLock { () -> Set<pid_t> in
            defer { running.removeAll() }
            return running
        }
        for pid in pids { kill(pid, SIGKILL) }
    }
}
#endif
