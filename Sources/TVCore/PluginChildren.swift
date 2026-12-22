#if os(macOS)
import Foundation

/// The plugin hosts the Mac runs as processes of their own (Node, Java, Python; `LocalJarProcess`, `PluginProcess`).
/// Each one leaves when its stdin closes, as it does when the app quits, but only once it gets to read that: a plugin
/// busy in a loop never does, and its Node went on at 100% CPU after the app had quit, adopted by launchd (#1588).
/// The app stops the ones still running as it quits.
final class PluginChildren: @unchecked Sendable {
    static let shared = PluginChildren()

    private let lock = NSLock()
    private var running: Set<pid_t> = []
    private var observing = false
    private let center: NotificationCenter

    /// `center`: a test's own, so that its "quit" stops only its own hosts.
    init(center: NotificationCenter = .default) { self.center = center }

    /// After `run()`. One that already ended (its termination handler may come first) isn't kept.
    func started(_ process: Process) {
        let pid = process.processIdentifier
        lock.withLock {
            running.insert(pid)
            guard !observing else { return }
            observing = true
            // NSApplication.willTerminateNotification, by name: TVCore doesn't link AppKit.
            center.addObserver(forName: .init("NSApplicationWillTerminateNotification"), object: nil, queue: nil) { [weak self] _ in
                self?.stopAll()
            }
        }
        if !process.isRunning { ended(pid) }
    }

    func ended(_ pid: pid_t) { _ = lock.withLock { running.remove(pid) } }

    func isKept(_ pid: pid_t) -> Bool { lock.withLock { running.contains(pid) } }

    /// SIGKILL: the app is leaving, a host keeps nothing that needs saving, and a plugin may catch SIGTERM.
    func stopAll() {
        let pids = lock.withLock { () -> Set<pid_t> in
            defer { running.removeAll() }
            return running
        }
        for pid in pids { kill(pid, SIGKILL) }
    }
}

extension Pipe {
    /// A pipe for a plugin host's stdin. A host can end between two calls, and writing to it then raised SIGPIPE, which
    /// ends the whole app before `write` can throw; with the signal off for this pipe the write fails with an error.
    static func toPluginHost() -> Pipe {
        let pipe = Pipe()
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return pipe
    }
}
#endif
