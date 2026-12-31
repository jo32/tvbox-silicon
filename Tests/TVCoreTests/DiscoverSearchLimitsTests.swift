import Foundation
import Testing
@testable import TVCore

// #4925: Discover's title page asks the first 30 sources, 20 seconds each; the rest wait for the viewer.

private func site(_ key: String, type: Int = 1, api: String? = nil) -> Site {
    Site(key: key, name: key, type: type, api: api ?? "https://limits.invalid/" + key, raw: ["key": .string(key)])
}

@Test func theFirstSourcesInOrderAreAskedAndTheRestLeftOutInOrder() {
    let sites = (1...40).map { site("s\($0)") }
    let split = SearchLimits.discover.split(sites)
    #expect(split.asked.map(\.key) == (1...30).map { "s\($0)" })
    #expect(split.leftOut.map(\.key) == (31...40).map { "s\($0)" })
    // Thirty or fewer: every source, as before.
    let few = Array(sites.prefix(30))
    #expect(SearchLimits.discover.split(few).asked.map(\.key) == few.map(\.key))
    #expect(SearchLimits.discover.split(few).leftOut.isEmpty)
    #expect(SearchLimits.discover.split([]).asked.isEmpty)
}

private actor Flag {
    var raised = false
    func raise() { raised = true }
}

@Test func anAnswerTooLateIsCancelledAndTheCallReturnsAtTheLimit() async throws {
    let cancelled = Flag()
    let clock = ContinuousClock()
    let began = clock.now
    await #expect(throws: SearchDeadline.Expired.self) {
        _ = try await SearchDeadline.run(within: .milliseconds(50)) { () async throws -> Int in
            do { try await Task.sleep(for: .seconds(30)) } catch { await cancelled.raise(); throw error }
            return 1
        }
    }
    // The work was told to stop, and the call didn't wait out its 30 seconds.
    #expect(await cancelled.raised)
    #expect(began.duration(to: clock.now) < .seconds(10))
}

/// Answers every source at once with an empty list, except those whose address has `slow`: they never answer.
private final class LimitsProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard request.url?.absoluteString.contains("slow") != true else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"list\":[]}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func limitsClient() -> (HTTPClient, URLSession) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LimitsProtocol.self]
    let session = URLSession(configuration: configuration)
    return (HTTPClient(session: session), session)
}

private actor Answers {
    var all: [SearchSourceResult] = []
    func add(_ result: SearchSourceResult) { all.append(result) }
}

/// A few dead sites don't hold up the API sources after them (#8582): at four at a time, the fast one here waited for them.
@Test func deadAPISourcesDontHoldUpTheOnesAfterThem() async {
    let (http, session) = limitsClient()
    defer { session.invalidateAndCancel() }
    let run = UUID().uuidString
    let dead = (1...6).map { site("slow-\(run)-\($0)") }, fast = site("fast-" + run)
    let answers = Answers()
    await GlobalSearch.search(sites: dead + [fast], origin: URL(string: "https://limits.invalid/")!, jarURL: nil, query: "title",
                              http: http, limits: SearchLimits(sources: 30, perSource: .seconds(2))) { await answers.add($0) }
    let all = await answers.all
    #expect(all.count == 7)
    #expect(all.first?.id == fast.id)
}

/// Global Search's own limit bounds one source's time without leaving any source out, and a cold Java runtime
/// keeps its allowance, as Discover's does.
@Test func globalSearchBoundsOneSourceWithoutLeavingAnyOut() {
    let sites = (1...40).map { site("g\($0)") }
    let split = SearchLimits.global.split(sites)
    #expect(split.asked.count == sites.count)
    #expect(split.leftOut.isEmpty)
    #expect(SearchLimits.global.deadline(for: sites[0]) == .seconds(60))
}
