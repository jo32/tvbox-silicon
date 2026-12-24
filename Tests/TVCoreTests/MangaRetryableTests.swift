import Foundation
import Testing
@testable import TVCore

@Test func mangaLoadFailuresAskedOfOnLoadFailed() {
    // A refusal status and a 200 page that is not a picture.
    #expect(MangaImages.retryable(TVError.http(403)))
    #expect(MangaImages.retryable(MangaNotAnImage()))
    // The network never answering: no status exists to retry on.
    #expect(MangaImages.retryable(URLError(.cannotFindHost)))
    #expect(MangaImages.retryable(URLError(.dnsLookupFailed)))
    #expect(MangaImages.retryable(URLError(.timedOut)))
    #expect(MangaImages.retryable(URLError(.networkConnectionLost)))
    // Not load failures to retry past: the caller went away, the size bound held,
    // or the source's own script failed.
    #expect(!MangaImages.retryable(URLError(.cancelled)))
    #expect(!MangaImages.retryable(CancellationError()))
    #expect(!MangaImages.retryable(URLError(.dataLengthExceedsMaximum)))
    #expect(!MangaImages.retryable(TVError.unsupported("script failed")))
}
