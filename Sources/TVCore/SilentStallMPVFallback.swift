import Foundation

/// One-shot fallback for a drive stream whose AVPlayer reopenings keep stalling on small Range reads (#10532 follow-up).
/// A source's relayed loopback address can stall indefinitely under AVPlayer while a full read through the repackager
/// plus mpv plays it smoothly. This records that the fallback has already been used for the current playback generation.
public struct SilentStallMPVFallback: Sendable, Equatable {
    public private(set) var tried = false

    public init() {}

    /// Claims the single fallback for this episode, only when it was playing in Automatic on a relayed drive stream.
    /// Callers keep their default engine setting; no user preference is written.
    public mutating func claim(
        automatic: Bool,
        mpvEnabled: Bool,
        isLive: Bool,
        savedDownload: Bool,
        hasReplay: Bool,
        isRelay: Bool
    ) -> Bool {
        guard !tried, automatic, mpvEnabled, !isLive, !savedDownload, !hasReplay, isRelay else { return false }
        tried = true
        return true
    }

    /// Forgets the attempt when a new episode starts.
    public mutating func reset() { tried = false }
}
