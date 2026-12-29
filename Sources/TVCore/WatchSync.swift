import Foundation

/// Keeps one player where the room is (Watch Together), and tells a viewer's own pause or skip from everything else that
/// moves a picture: a slow connection, a seek landing, or the room itself. Asked twice a second; it only decides, and the
/// app's player does it, whichever engine plays.
///
/// The clock and the gentle speeding up came from Bosco0927's pull request (#10660).
public struct WatchSync: Equatable, Sendable {
    /// How the player is right now.
    public struct Player: Equatable, Sendable {
        public var position: Double
        public var duration: Double
        public var paused: Bool
        /// Waiting for the network: it stands still, but nobody paused it.
        public var buffering: Bool
        /// The picture is on screen, so its position means something.
        public var showing: Bool
        /// The app is in front. Leaving it can pause the video, which is nobody else's business.
        public var active: Bool
        public init(position: Double, duration: Double, paused: Bool, buffering: Bool = false, showing: Bool = true, active: Bool = true) {
            self.position = position; self.duration = duration; self.paused = paused; self.buffering = buffering
            self.showing = showing; self.active = active
        }
    }

    public enum Step: Equatable, Sendable {
        case play, pause, seek(Double)
        /// Plays at this speed until it has caught up; nil is the speed everyone watches at.
        case speed(Float?)
        /// The viewer did this: tell the room.
        case tell(playing: Bool, position: Double, seek: Bool)
    }

    /// Left alone: nobody sees or hears a quarter of a second between two rooms.
    static let close = 0.25
    /// Further apart than this it jumps; closer, it plays a little faster or slower until it is there.
    static let far = 2.5
    static let nudge: Float = 0.05

    /// Seconds this viewer's copy runs ahead of everyone's (an intro the others don't have).
    public var ahead = 0.0

    private var last: (player: Player, at: Double)?
    /// Until then the player is still doing what the last step asked for, so nothing it does is the viewer's.
    private var quiet = 0.0
    private var nudging = false
    private var jumps = 0

    public init() {}
    public static func == (a: WatchSync, b: WatchSync) -> Bool { a.ahead == b.ahead && a.quiet == b.quiet && a.nudging == b.nudging && a.jumps == b.jumps }

    /// Another video opened, or the player went.
    public mutating func reset() { last = nil; quiet = 0; jumps = 0; nudging = false }
    /// The room changed: what the player does next is the room's doing.
    public mutating func roomChanged(at now: Double) { last = nil; quiet = max(quiet, now) }

    /// `now`: milliseconds on the room's clock.
    public mutating func step(_ player: Player, room: WatchPlay, at now: Double) -> [Step] {
        guard player.showing, player.position.isFinite else { last = nil; return [] }
        guard player.active else { last = nil; return [] }
        defer { last = (player, now) }
        if let told = viewerDid(player, room: room, at: now) {
            // A skip still has to land. A pause has happened already, and may be taken back at once.
            if case .tell(_, _, true) = told { quiet = now + 1200 }
            nudging = false
            return [.speed(nil), told]
        }

        let target = room.position(at: now) + ahead, runs = room.runs(at: now)
        // This copy is shorter than where the others are.
        if player.duration > 1, target > player.duration - 1 { return settle() }
        let goal = max(0, target), drift = goal - player.position
        var steps: [Step] = []
        if now < quiet { return [] }
        if runs == player.paused {
            if abs(drift) > Self.close * 2 { steps.append(.seek(goal)) }
            steps.append(runs ? .play : .pause)
            quiet = now + 1500
            return settle() + steps
        }
        guard runs else {
            guard abs(drift) > 0.5 else { return settle() }
            quiet = now + 1500
            return settle() + [.seek(goal)]
        }
        guard !player.buffering else { return settle() }
        if abs(drift) > Self.far {
            // Each jump that didn't get there waits longer: on a slow line, jumping again and again never plays anything.
            jumps = min(jumps + 1, 6)
            quiet = now + 1500 * Double(jumps)
            // It lands a moment later, when everyone is a little further on.
            return settle() + [.seek(goal + min(1.5, 0.3 * Double(jumps)))]
        }
        if abs(drift) <= Self.close { jumps = 0 }
        if nudging ? abs(drift) > Self.close / 2.5 : abs(drift) > Self.close {
            nudging = true
            return [.speed(1 + (drift > 0 ? Self.nudge : -Self.nudge))]
        }
        return settle()
    }

    private mutating func settle() -> [Step] {
        guard nudging else { return [] }
        nudging = false
        return [.speed(nil)]
    }

    private func viewerDid(_ player: Player, room: WatchPlay, at now: Double) -> Step? {
        guard let last, now >= quiet, now >= room.at, !(player.duration > 1 && player.position > player.duration - 1.5) else { return nil }
        let elapsed = max(0, now - last.at) / 1000, moved = player.position - last.player.position
        // Forwards by more than it could have played, or backwards at all. Standing still is only a slow connection.
        let skipped = moved > elapsed * 1.2 + 1.5 || moved < -1
        let toggled = player.paused != last.player.paused && player.paused == room.playing
        guard skipped || toggled else { return nil }
        return .tell(playing: toggled ? !player.paused : room.playing, position: max(0, player.position - ahead), seek: skipped)
    }
}
