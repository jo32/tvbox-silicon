import Foundation

/// One-shot fallback for a drive stream AVPlayer can't play through: either its reopenings keep stalling on small
/// Range reads (#10532 follow-up), or it gives up with CoreMedia -16170 on an MP4 whose QuickTime metadata left its
/// audio track out of the asset's track list while FFmpeg/mpv read it fine. A full read through the repackager plus
/// mpv plays both smoothly. This records that the fallback has already been used for the current playback generation.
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
        guard isRelay else { return false }
        return claimCoreMediaFailure(automatic: automatic, mpvEnabled: mpvEnabled, isLive: isLive,
                                     savedDownload: savedDownload, hasReplay: hasReplay)
    }

    /// Claims the same single fallback for a CoreMedia -16170 failure on a repackaged drive MP4, where the failure
    /// happens on the app's own HLS rather than a source's relay. Still Automatic only, and no engine setting is written.
    public mutating func claimCoreMediaFailure(
        automatic: Bool,
        mpvEnabled: Bool,
        isLive: Bool,
        savedDownload: Bool,
        hasReplay: Bool
    ) -> Bool {
        guard !tried, automatic, mpvEnabled, !isLive, !savedDownload, !hasReplay else { return false }
        tried = true
        return true
    }

    /// CoreMedia's "could not complete the operation" (-16170): AVPlayer gave up on a file its own track loader
    /// could only partly read. Checked along the underlying-error chain so a wrapped error still matches.
    public static func incompleteOperation(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if [NSOSStatusErrorDomain, "CoreMediaErrorDomain"].contains(error.domain), error.code == -16170 { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Forgets the attempt when a new episode starts.
    public mutating func reset() { tried = false }
}
