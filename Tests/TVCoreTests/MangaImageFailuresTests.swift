import Foundation
import Testing
@testable import TVCore

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ line: String) { lock.withLock { list.append(line) } }
    var all: [String] { lock.withLock { list } }
}

@Test func mangaImageFailureNamesHostAndStatusNotTheAddress() {
    let lines = Lines()
    let failures = MangaImageFailures(log: lines.add)
    failures.fetchFailed(source: "demo", url: "https://img.example.com/comic/secret-title/001.jpg?token=abc", error: TVError.http(403))
    #expect(lines.all == ["source=demo page fetch failed host=img.example.com status=403"])
    #expect(!lines.all[0].contains("secret") && !lines.all[0].contains("token"))
}

@Test func mangaImageFailureReasons() {
    #expect(MangaImageFailures.reason(CancellationError()) == nil)
    #expect(MangaImageFailures.reason(URLError(.cancelled)) == nil)
    #expect(MangaImageFailures.reason(URLError(.timedOut)) == "error=\(NSURLErrorDomain) \(NSURLErrorTimedOut)")
    #expect(MangaImageFailures.reason(MangaNotAnImage()) == "not-an-image")
    // A script's message can quote the address: it isn't logged.
    #expect(MangaImageFailures.reason(TVError.unsupported("failed https://img.example.com/a.jpg")) == "error=source")
    #expect(MangaImageFailures.host("file:///var/mobile/Comics/c-1/0001") == "file")
    #expect(MangaImageFailures.host("https://例子.com/页 1.jpg") != "invalid")
}

@Test func mangaImageFailuresOfAChapterAreOneLineAMinute() {
    let lines = Lines()
    let failures = MangaImageFailures(log: lines.add)
    let start = Date()
    for page in 0..<30 {
        failures.fetchFailed(source: "demo", url: "https://img.example.com/\(page).jpg", error: TVError.http(404), now: start.addingTimeInterval(Double(page)))
    }
    failures.decodeFailed(source: "demo", url: "https://img.example.com/x.webp", now: start)
    #expect(lines.all.count == 2)
    failures.fetchFailed(source: "demo", url: "https://img.example.com/31.jpg", error: TVError.http(404), now: start.addingTimeInterval(61))
    #expect(lines.all.last == "source=demo page fetch failed host=img.example.com status=404 (+29 more)")
    #expect(lines.all.contains("source=demo page decode failed host=img.example.com undecodable"))
}

@Test func mangaPageThatIsNotAPictureFailsAsSuch() async throws {
    let server = try await ImageBodyServer.start(count: 1)
    defer { server.stop() }
    // Eight bytes of 0x01 are not a picture.
    await #expect(throws: MangaNotAnImage.self) {
        _ = try await MangaImages.shared.data(source: "qa-\(UUID().uuidString)", url: server.url.absoluteString + "page.jpg", kind: .page, keeps: false)
    }
}
