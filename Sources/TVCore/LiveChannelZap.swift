import Foundation

/// The Siri Remote's up and down clicks while a live channel plays with the picture bare (#5044, #4538): up plays the
/// channel above in the list it was picked from, down the one below, round from the end to the start as the player's
/// Previous and Next Channel buttons go (`LiveLineup.neighbor`, #1010). Swipes are untouched, so a swipe down still opens
/// the info panel, and with the transport bar, a menu or the info panel up the clicks stay AVKit's own.
public enum LiveChannelZap {
    public enum Direction: Sendable, Equatable {
        case previous, next
        /// `LiveLineup.neighbor(of:back:)`'s `back`.
        public var back: Bool { self == .previous }
        /// The click on the remote: up for the channel above, down for the one below, as the list reads.
        public init(up: Bool) { self = up ? .previous : .next }
    }

    /// The channel the click switches to: its neighbour in the list it was picked from. Nil for a programme replayed from
    /// the guide, a channel that isn't in the list, a list of one, or a neighbour that is itself a replay.
    public static func target(from channel: Channel, in lineup: LiveLineup?, going direction: Direction) -> Channel? {
        guard channel.replay == nil, let lineup, let other = lineup.neighbor(of: channel, back: direction.back),
              other.id != channel.id, other.replay == nil else { return nil }
        return other
    }

    /// Whether the clicks are offered at all for what is playing: a live channel (not a replay) whose picture has
    /// started, with another channel to switch to. While it loads or after it fails, the clicks stay AVKit's, so a
    /// channel that won't start isn't skipped past by a press that only meant to wait, and one press never switches
    /// twice before the new channel shows.
    public static func offered(live: Bool, channel: Channel, showsPicture: Bool, failed: Bool, lineup: LiveLineup?) -> Bool {
        live && showsPicture && !failed && target(from: channel, in: lineup, going: .next) != nil
    }

    /// Whether the Select click opens the channel list over the picture (#8742, #6686, #6594), where it brought up AVKit's
    /// bar. On unless turned off in Settings; touching the remote's surface still brings the bar up.
    public static let selectKey = "live.selectOpensChannels"

    /// Whether this click switches channel: offered, and nothing of AVKit's is up for the click to move through (the
    /// transport bar with its menus and the info panel, or a sheet over the player such as Subtitle & Sound Sync).
    public static func handles(offered: Bool, controlsShown: Bool, presenting: Bool) -> Bool {
        offered && !controlsShown && !presenting
    }

    /// Whether a swipe up opens the live lines panel (#11197): swiping down opens AVKit's info panel, but swiping up
    /// bare did nothing, and the clicks switch channel or open the channel list, so Lines had no gesture reaching it.
    /// Live only, with another line or a channel list to show, and nothing of AVKit's up for the swipe to move through.
    public static func swipeUpOpensPanel(live: Bool, lineCount: Int, hasChannels: Bool,
                                         controlsShown: Bool, presenting: Bool) -> Bool {
        live && (lineCount > 1 || hasChannels) && !controlsShown && !presenting
    }
}
