import Foundation

/// Tracks whether iOS Picture in Picture was started by the viewer inside the app or automatically by iOS on leaving
/// the app.
///
/// Manual PiP dismisses the player screen so the viewer can browse Yingxia under the floating window, remembering
/// whether the player was in landscape so returning restores it (#2483). Automatic PiP keeps the player screen open in
/// its orientation and returns straight into it when the viewer switches back to Yingxia via the home bar (#2441) or
/// taps the PiP window's return button (#2483).
public struct MobilePiPState: Sendable, Equatable {
    public private(set) var active = false
    /// True once manual in-app PiP is up and the player screen should dismiss so the video floats over the app.
    public private(set) var floating = false
    public private(set) var startedManually = false
    public private(set) var stopping = false
    /// When the button was tapped, so a start AVKit silently swallowed doesn't brand a later automatic
    /// window as manual: that window would dismiss the player screen and refuse to return on app active.
    private var manualStartAt: Date?
    /// How long a tap may still be the start that follows. The button waits for a first frame before it
    /// asks AVKit, and AVKit answers at once; anything later is a start of its own.
    static let manualStartWindow: TimeInterval = 15

    public init() {}

    /// Viewer tapped the player's Picture in Picture button to enter PiP.
    public mutating func beginManualStart(at date: Date = Date()) {
        startedManually = true
        manualStartAt = date
    }

    public mutating func willStart(at date: Date = Date()) {
        // A tap AVKit never answered (no will-start, no failure) expires: this start is automatic.
        if let manualStartAt, date.timeIntervalSince(manualStartAt) > Self.manualStartWindow {
            startedManually = false
        }
        manualStartAt = nil
        active = true
        stopping = false
    }

    /// Picture in Picture is now floating. Sets `floating` only for manual in-app PiP so automatic background PiP
    /// leaves the player screen (and its landscape orientation) intact.
    public mutating func didStart() {
        active = true
        if startedManually { floating = true }
    }

    public mutating func willStop() {
        stopping = true
    }

    public mutating func didStop() {
        active = false
        floating = false
        startedManually = false
        stopping = false
        manualStartAt = nil
    }

    public mutating func didFailToStart() {
        active = false
        floating = false
        startedManually = false
        stopping = false
        manualStartAt = nil
    }

    /// True when returning the app to the foreground should stop automatic PiP so playback lands straight back in
    /// the open player screen (#2441).
    public mutating func shouldStopOnAppActive() -> Bool {
        guard active, !startedManually, !stopping else { return false }
        stopping = true
        return true
    }
}

/// What a player does with its session coming back from the floating window. The queue can move the window on to the
/// next episode by itself, and only the window follows it then: the player still shows the episode it had (#4519).
public enum FloatingReturn: Equatable, Sendable {
    /// The episode the player shows: its links to the episode list are made again.
    case relink
    /// A later episode, while the player's episode is still the one playing: the player moves on to the episode the
    /// window reached, which links it. Linked to the episode shown, the queue queued again the one already playing.
    case follow
    /// A later episode the app already plays (the window's return button chose it): that change links the player.
    case wait

    public static func decide<Episode: Equatable>(reached: Episode, shown: Episode, playing: Episode?) -> FloatingReturn {
        if reached == shown { return .relink }
        return playing == shown ? .follow : .wait
    }
}
