import Foundation
import Testing
@testable import TVCore

struct PlaybackDetailRefreshTests {
    func error(_ domain: String, _ code: Int, underlying: NSError? = nil) -> NSError {
        NSError(domain: domain, code: code, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }

    /// The failure a phone logged for 哈吉米's 夸克无限 line: a Quark refusal served as a short error body shows up
    /// as a file AVPlayer can't open (-11829 / -11828), never as an HTTP status.
    @Test func unreadableFileAndRefusalsQualify() {
        let body11829 = error("AVFoundationErrorDomain", -11829, underlying: error("NSOSStatusErrorDomain", -12848))
        #expect(PlaybackDetailRefresh.mayHelp(body11829, httpStatus: nil, refused: false))
        #expect(PlaybackDetailRefresh.mayHelp(error("AVFoundationErrorDomain", -11828, underlying: error("NSOSStatusErrorDomain", -12847)),
                                              httpStatus: nil, refused: false))
        #expect(PlaybackDetailRefresh.mayHelp(nil, httpStatus: 403, refused: false))
        #expect(PlaybackDetailRefresh.mayHelp(nil, httpStatus: 410, refused: false))
        #expect(PlaybackDetailRefresh.mayHelp(error("NSURLErrorDomain", NSURLErrorNoPermissionsToReadFile), httpStatus: nil, refused: true))
    }

    @Test func unrelatedFailuresDontQualify() {
        // A server that ignores byte ranges, a dropped connection, an unsupported codec, a server error.
        #expect(!PlaybackDetailRefresh.mayHelp(error("CoreMediaErrorDomain", -12939), httpStatus: nil, refused: false))
        #expect(!PlaybackDetailRefresh.mayHelp(error(NSURLErrorDomain, NSURLErrorNetworkConnectionLost), httpStatus: nil, refused: false))
        #expect(!PlaybackDetailRefresh.mayHelp(error("CoreMediaErrorDomain", 1718449215), httpStatus: nil, refused: false))
        #expect(!PlaybackDetailRefresh.mayHelp(nil, httpStatus: 503, refused: false))
        #expect(!PlaybackDetailRefresh.mayHelp(nil, httpStatus: nil, refused: false))
    }

    @Test func claimsOncePerPlayback() {
        var refresh = PlaybackDetailRefresh()
        let failure = error("AVFoundationErrorDomain", -11828)
        #expect(refresh.claim(after: failure, httpStatus: nil, refused: false))
        #expect(refresh.tried)
        // The same failure reported again (or another one, or a refusal) doesn't read the detail list a second time.
        #expect(!refresh.claim(after: failure, httpStatus: nil, refused: false))
        #expect(!refresh.claim(after: nil, httpStatus: 403, refused: true))
    }

    @Test func unrelatedFailureDoesntUseTheAttempt() {
        var refresh = PlaybackDetailRefresh()
        #expect(!refresh.claim(after: error(NSURLErrorDomain, NSURLErrorTimedOut), httpStatus: nil, refused: false))
        #expect(!refresh.tried)
        #expect(refresh.claim(after: error("AVFoundationErrorDomain", -11829), httpStatus: nil, refused: false))
    }

    @Test func aNewPlaybackStartsAgain() {
        var refresh = PlaybackDetailRefresh()
        let failure = error("AVFoundationErrorDomain", -11829)
        #expect(refresh.claim(after: failure, httpStatus: nil, refused: false))
        refresh.reset()
        #expect(!refresh.tried)
        #expect(refresh.claim(after: failure, httpStatus: nil, refused: false))
    }
}
