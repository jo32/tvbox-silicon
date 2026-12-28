import Foundation

/// Picks where another screen should start from when the phone hands a video over (#10608). During an engine or
/// route change `AVPlayer.currentTime()` can momentarily read 0, which made a DLNA TV, an AirPlay receiver or
/// another Yingxia start the video from the beginning instead of from where the viewer was.
public enum CastResume {
    /// The best known playback position, or nil for a live stream or a video that hasn't started yet.
    /// `fallbacks` are in order of trust: an in-session resume target, a restored position, the channel's own
    /// resume position. A position of a second or less is treated as "not started", so a stale 0 never wins.
    public static func position(live: Bool, current: Double?, fallbacks: [Double?]) -> Double? {
        guard !live else { return nil }
        if let current = valid(current) { return current }
        for fallback in fallbacks { if let value = valid(fallback) { return value } }
        return nil
    }

    private static func valid(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 1 else { return nil }
        return value
    }
}
