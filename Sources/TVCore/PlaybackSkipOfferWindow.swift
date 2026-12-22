import Foundation

/// How long a source's Skip Intro / Outro button stays on screen (#8293). A source marks a whole opening or ending
/// credits stretch as skippable, and the button used to show for all of it (a 90-second intro or a three-minute ending
/// covering the picture for minutes). It is now offered for 15 seconds from the first time that stretch is offered;
/// after that it goes away for that stretch, even if the viewer seeks back into it. A new episode or play-through
/// starts a new window.
public struct PlaybackSkipOfferWindow: Sendable {
    /// Seconds a Skip Intro / Outro offer stays once it shows.
    public static let duration: Double = 15
    public private(set) var deadline: ContinuousClock.Instant?
    /// Stretches whose window has passed: they are not offered again while this play-through lasts.
    private var finished: Set<PlaybackSkip> = []
    private var offered: PlaybackSkip?

    public init() {}

    /// The stretch to offer at `time`: the one playing (`PlaybackSkip.current`), for at most `duration` seconds from
    /// the first time it was offered. Nil before it starts, during its last second, and once the window has passed;
    /// nil for a time that is not finite.
    public mutating func offer(in skips: [PlaybackSkip], at time: Double, now: ContinuousClock.Instant = .now) -> PlaybackSkip? {
        let current = time.isFinite ? PlaybackSkip.current(skips, at: time) : nil
        if let offered, offered != current { finished.insert(offered); deadline = nil }
        guard let current, !finished.contains(current) else { offered = nil; return nil }
        if deadline == nil { deadline = now + .seconds(Self.duration) }
        guard let deadline, now < deadline else {
            self.deadline = nil
            finished.insert(current)
            offered = nil
            return nil
        }
        offered = current
        return current
    }

    /// Forgets every window, as another episode or a new play-through does.
    public mutating func reset() {
        deadline = nil
        finished.removeAll()
        offered = nil
    }
}
