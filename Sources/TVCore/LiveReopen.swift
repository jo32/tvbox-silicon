import Foundation

/// When a live room that stopped opens again with a fresh stream address, as the viewer's Try Again would.
///
/// A room's address runs out: Huya's edge servers refuse it with HTTP 403 about two minutes in (error reports put
/// the stop at 124–141 s on every platform), and Douyu's playlists sometimes contradict themselves (CoreMedia
/// -12312) long into a broadcast. A room that played a while before it stopped asks its platform for a new address
/// each time (#488). One that fails sooner gets one new address for a contradicting playlist, which an edge server
/// can send while it starts serving the room, and one for an address refused after the room was playing: Huya also
/// refuses one a few seconds in (#5758). Having played a while, the room gets both of these again: watched for an hour,
/// it is refused early more than once (#8461). Otherwise it shows the error, so a room that can't play doesn't loop.
public struct LiveReopen: Sendable {
    /// Playing this long since the room last opened means its address worked: a failure after it is the address
    /// running out, or the connection dropping, rather than a room that can't play.
    public static let played: Duration = .seconds(20)

    private var contradictionRetried = false
    private var refusalRetried = false
    /// The room played a while since the viewer opened it.
    private var hasPlayed = false

    public init() {}

    /// Whether the room opens again after `failure`, having played for `playedFor` since it last opened (nil: it
    /// never became ready).
    public mutating func shouldReopen(after failure: Error?, playedFor: Duration?) -> Bool {
        if let playedFor, playedFor >= Self.played {
            hasPlayed = true
            contradictionRetried = false; refusalRetried = false
            return true
        }
        // Refused after the picture came: the address ran out early. One new address; a room refused again before it
        // has played a while shows the error. A refusal before the room ever played is not an address running out;
        // the new address of a room that played can be refused before its picture comes.
        if playedFor != nil || hasPlayed, !refusalRetried, Self.refused(failure) {
            refusalRetried = true
            return true
        }
        guard !contradictionRetried, Self.contradicted(failure) else { return false }
        contradictionRetried = true
        return true
    }

    /// An address its server refused, as AVPlayer reports it: NSURL -1102 or CoreMedia -12660 (HTTP 403), on its own or
    /// as the underlying error.
    static func refused(_ failure: Error?) -> Bool {
        var error = failure as NSError?
        while let current = error {
            if current.domain == NSURLErrorDomain && current.code == NSURLErrorNoPermissionsToReadFile { return true }
            if current.domain == "CoreMediaErrorDomain" && current.code == -12660 { return true }
            error = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// A playlist that contradicted an earlier reload of it.
    public static func contradicted(_ failure: Error?) -> Bool {
        guard let failure = failure as NSError? else { return false }
        return failure.domain == "CoreMediaErrorDomain" && failure.code == -12312
    }
}
