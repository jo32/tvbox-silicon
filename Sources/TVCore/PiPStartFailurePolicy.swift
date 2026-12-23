import Foundation

/// Keeps one failed iOS Picture in Picture start from becoming a retry loop or a burst of identical diagnostics.
///
/// AVKit can call `failedToStartPictureInPictureWithError` twice within microseconds for the same refusal, and
/// reinstalling the controller's content source after a failure makes it try again on every frame. The policy
/// suppresses callbacks while cooling down and deduplicates the same error once the cooldown expires. An explicit
/// viewer action (tapping the PiP button) or a successful start clears the cooldown through `reset()`.
public struct PiPStartFailurePolicy: Sendable, Equatable {
    public let dedupeInterval: TimeInterval
    public let cooldown: TimeInterval
    private var lastFailure: (detail: String, at: Date)?
    private var blockedUntil: Date?

    public init(dedupeInterval: TimeInterval = 60, cooldown: TimeInterval = 60) {
        self.dedupeInterval = dedupeInterval
        self.cooldown = cooldown
    }

    /// Records a start failure and returns true only when this failure should be written to the diagnostics log.
    /// Every failure in the cooldown — including a near-simultaneous second delegate callback — is suppressed.
    public mutating func recordFailure(_ detail: String, now: Date = Date()) -> Bool {
        guard allowsAutomaticStart(now: now) else { return false }
        let sameRecentFailure = lastFailure.map { $0.detail == detail && now.timeIntervalSince($0.at) < dedupeInterval } ?? false
        blockedUntil = now.addingTimeInterval(cooldown)
        guard !sameRecentFailure else { return false }
        lastFailure = (detail, now)
        return true
    }

    /// False while the player must not reinstall the PiP content source or let AVKit start the window on its own.
    public func allowsAutomaticStart(now: Date = Date()) -> Bool {
        guard let blockedUntil else { return true }
        return now >= blockedUntil
    }

    /// Called when the viewer explicitly retries or the window actually starts floating.
    public mutating func reset() {
        lastFailure = nil
        blockedUntil = nil
    }
}

/// Process-wide gate shared by every `PictureInPicture` instance so two delegate callbacks or two player objects
/// cannot each log the same refusal and each reinstall a controller.
public final class PiPStartFailureGate: @unchecked Sendable {
    public static let shared = PiPStartFailureGate()

    private let lock = NSLock()
    private var policy = PiPStartFailurePolicy()

    public init() {}

    public func recordFailure(_ detail: String, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return policy.recordFailure(detail, now: now)
    }

    public func allowsAutomaticStart(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return policy.allowsAutomaticStart(now: now)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        policy.reset()
    }
}
