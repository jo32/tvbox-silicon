import Foundation
import Testing
@testable import TVCore

@Test func missingPictureIsRememberedForAnHour() {
    let missing = MissingPictures(), now = Date(timeIntervalSince1970: 1_800_000_000)
    let url = URL(string: "https://example.com/v1/avatars/a?v=1")!
    #expect(!missing.contains(url, now: now))
    missing.note(TVError.http(404), for: url, now: now)
    #expect(missing.contains(url, now: now.addingTimeInterval(3599)))
    // A new picture has a new address.
    #expect(!missing.contains(URL(string: "https://example.com/v1/avatars/a?v=2")!, now: now))
    #expect(!missing.contains(url, now: now.addingTimeInterval(3601)))
}

@Test func failedConnectionIsNotAMissingPicture() {
    let missing = MissingPictures(), url = URL(string: "https://example.com/a.jpg")!
    for error in [TVError.http(429), TVError.http(503), URLError(.timedOut), CancellationError()] as [Error] { missing.note(error, for: url) }
    #expect(!missing.contains(url))
}
