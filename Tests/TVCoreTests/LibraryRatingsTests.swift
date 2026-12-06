import Foundation
import Testing
@testable import TVCore

@MainActor struct LibraryRatingsTests {
    /// Asks the Worker for the viewer's titles, again shortly for those still without scores, and not again soon after.
    @Test func asksForTheLibrarysTitlesAndKeepsTheAnswers() async throws {
        let host = "library-ratings.test"
        let calls = Counter()
        AgentStubProtocol.register(host) { request, body in
            let call = calls.next()
            let sent = try? JSONSerialization.jsonObject(with: body) as? [String: [[String: Any]]]
            #expect(request.httpMethod == "POST" && request.url?.path == "/v1/ratings")
            #expect(sent?["titles"]?.first?["type"] as? String == "tv" && sent?["titles"]?.first?["name"] as? String == "骑有此理")
            // The first answer has IMDb's score for the movie only; Douban's for the series comes on the second.
            let series = call == 1 ? "null" : #"{"douban":{"rating":7.9,"votes":1200}}"#
            return .init(text: #"{"ratings":{"tv:5":\#(series),"movie:7":{"imdb":{"rating":8.1,"votes":90000}}}}"#)
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "library-ratings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let ratings = LibraryRatings(file: file, session: AgentStubProtocol.session(), base: URL(string: "https://\(host)/v1/")!)
        ratings.retryDelay = .milliseconds(10)
        let titles = [LibraryRatings.Title(type: .tv, id: 5, name: "骑有此理", year: 2026), LibraryRatings.Title(type: .movie, id: 7, name: "挽救计划")]
        let now = Date()
        await ratings.load(titles, now: now)
        #expect(calls.count == 2)
        #expect(ratings.ratings(.tv, 5)?.douban?.rating == 7.9)
        #expect(ratings.ratings(.movie, 7)?.imdb?.rating == 8.1)

        await ratings.load(titles, now: now.addingTimeInterval(3600))
        #expect(calls.count == 2, "kept a day")
        // Read back from disk.
        #expect(LibraryRatings(file: file, session: AgentStubProtocol.session()).ratings(.tv, 5)?.douban?.votes == 1200)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func next() -> Int { lock.withLock { value += 1; return value } }
}
