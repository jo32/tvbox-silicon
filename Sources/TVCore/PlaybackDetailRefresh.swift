import Foundation

/// When a failed link is replaced by reading its title's detail list again, once per playback.
///
/// Some plugin sources put a share token in each address their detail list returns, bound to the token the plugin
/// held at that moment (Quark's `fids_token` in 哈吉米's 夸克无限 line is one). The app keeps a title's detail list
/// for 6 hours, and the plugin may keep a single token per share for about an hour: after the hour, or after
/// playing another share, the cached address no longer matches the plugin's token and is refused (Quark answers
/// `41020`, which the plugin turns into a short error body AVPlayer cannot open: AVFoundation -11828/-11829).
/// Asking the source to play the cached episode again sends the same stale address; only reading the detail list
/// again gives links bound to the token the plugin holds now.
public struct PlaybackDetailRefresh: Sendable {
    /// The HTTP statuses an address the source has since invalidated answers with.
    static let refusedStatuses: Set<Int> = [401, 403, 404, 410]
    /// AVFoundation's codes for a file it can't open at all (-11828, -11829).
    static let unreadableFile: Set<Int> = [-11828, -11829]

    /// Whether the playback already read the detail list again since it started.
    public private(set) var tried = false

    public init() {}

    /// Whether `failure` looks like an address the source has since invalidated: a refusal (HTTP 401/403/404/410,
    /// or a refused URL / Core Media code) or a file AVFoundation could not open (-11828, -11829).
    public static func mayHelp(_ error: Error?, httpStatus: Int?, refused: Bool) -> Bool {
        if refused || refusedStatuses.contains(httpStatus ?? 0) { return true }
        var current = error as NSError?
        while let error = current {
            if error.domain == "AVFoundationErrorDomain", unreadableFile.contains(error.code) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Whether to read the title's detail list again for this failure: at most once per playback, and only for the
    /// failures above. Other failures don't use the attempt, so a later one still can.
    public mutating func claim(after failure: Error?, httpStatus: Int?, refused: Bool) -> Bool {
        guard !tried, Self.mayHelp(failure, httpStatus: httpStatus, refused: refused) else { return false }
        tried = true
        return true
    }

    /// Starts the count again for a new playback.
    public mutating func reset() { tried = false }
}
