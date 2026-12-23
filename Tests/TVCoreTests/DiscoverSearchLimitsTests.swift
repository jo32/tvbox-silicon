import Foundation
import Testing
@testable import TVCore

// #4925: Discover's title page asks the first 30 sources, 20 seconds each; the rest wait for the viewer.

private func site(_ key: String, type: Int = 1, api: String? = nil) -> Site {
    Site(key: key, name: key, type: type, api: api ?? "https://limits.invalid/" + key, raw: ["key": .string(key)])
}

@Test func discoverAsksThirtySourcesForTwentySecondsEach() {
    #expect(SearchLimits.discover.sources == 30)
    #expect(SearchLimits.discover.perSource == .seconds(20))
    // A limit that would ask nothing, or wait no time at all, isn't one.
    #expect(SearchLimits(sources: 0, perSource: .zero).sources == 1)
    #expect(SearchLimits(sources: -5, perSource: .seconds(-1)).perSource == .seconds(1))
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

@Test func aSourceListedTwiceTakesOnePlace() {
    let a = site("a"), b = site("b"), c = site("c")
    let split = SearchLimits(sources: 2, perSource: .seconds(20)).split([a, a, b, c])
    #expect(split.asked.map(\.key) == ["a", "b"])
    #expect(split.leftOut.map(\.key) == ["c"])
}

@Test func theSourceATitleLastPlayedFromIsAskedWhereverItComes() {
    let sites = (1...40).map { site("s\($0)") }
    // Further down than the first 30: it takes the last place, and the order stays the subscription's.
    let split = SearchLimits.discover.split(sites, keeping: ["s35"])
    #expect(split.asked.count == 30)
    #expect(split.asked.map(\.key) == (1...29).map { "s\($0)" } + ["s35"])
    #expect(split.leftOut.map(\.key) == ["s30", "s31", "s32", "s33", "s34", "s36", "s37", "s38", "s39", "s40"])
    // Among the first 30 already: nothing changes.
    #expect(SearchLimits.discover.split(sites, keeping: ["s3"]).asked.map(\.key) == (1...30).map { "s\($0)" })
    // A source that isn't in the list changes nothing either.
    #expect(SearchLimits.discover.split(sites, keeping: ["gone"]).asked.map(\.key) == (1...30).map { "s\($0)" })
}

@Test func aPluginSourceWaitsOutAColdJavaRuntime() {
    let cms = site("cms")
    let jar = site("csp_A", type: 3, api: "csp_A")
    #expect(jar.preferredRuntime == .jar)
    let limits = SearchLimits.discover
    #expect(limits.deadline(for: cms, javaReady: false) == .seconds(20))
    #expect(limits.deadline(for: jar, javaReady: false) == nil)
    #expect(limits.deadline(for: jar, javaReady: true) == .seconds(20))
}

private actor Flag {
    var raised = false
    func raise() { raised = true }
}

@Test func anAnswerInTimeIsTheAnswer() async throws {
    let value = try await SearchDeadline.run(within: .seconds(5)) { 42 }
    #expect(value == 42)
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

private struct SourceDown: Error, Equatable {}

@Test func aFailureInTimeIsTheSourcesOwnFailure() async {
    await #expect(throws: SourceDown.self) {
        _ = try await SearchDeadline.run(within: .seconds(5)) { () async throws -> Int in throw SourceDown() }
    }
}

@Test func aCancelledSearchIsACancellationNotATimeout() async {
    let task = Task {
        try await SearchDeadline.run(within: .seconds(30)) { () async throws -> Int in
            try await Task.sleep(for: .seconds(30))
            return 1
        }
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { _ = try await task.value }
}

@Test func theTimeoutSaysHowLongTheSourceHad() {
    #expect(SearchDeadline.Expired(limit: .seconds(20)).seconds == 20)
    // Under a second never reads as zero seconds.
    #expect(SearchDeadline.Expired(limit: .milliseconds(50)).seconds == 1)
    #expect(SearchDeadline.Expired(limit: .milliseconds(20_500)).seconds == 21)
    let text = SearchDeadline.Expired(limit: .seconds(20)).localizedDescription
    #expect(text.contains("20"))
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

@Test func aSourceThatDoesntAnswerInTimeIsReportedAndTheOthersStillAnswer() async {
    let (http, session) = limitsClient()
    defer { session.invalidateAndCancel() }
    let run = UUID().uuidString
    let fast = site("fast-" + run), slow = site("slow-" + run)
    let answers = Answers()
    let clock = ContinuousClock()
    let began = clock.now
    await GlobalSearch.search(sites: [slow, fast], origin: URL(string: "https://limits.invalid/")!, jarURL: nil, query: "title",
                              http: http, limits: SearchLimits(sources: 30, perSource: .seconds(2))) { await answers.add($0) }
    let all = await answers.all
    #expect(Set(all.map(\.id)) == [fast.id, slow.id])
    #expect(all.first { $0.id == fast.id }?.error == nil)
    #expect(all.first { $0.id == slow.id }?.error == SearchDeadline.Expired(limit: .seconds(2)).localizedDescription)
    #expect(began.duration(to: clock.now) < .seconds(20))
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

private func subscription(_ keys: [String], at address: String = "https://limits.invalid/config") throws -> Subscription {
    let sites = keys.map { #"{"key":"\#($0)","type":1,"api":"https://limits.invalid/\#($0)"}"# }.joined(separator: ",")
    return try Subscription.parse(Data(#"{"sites":[\#(sites)]}"#.utf8), origin: URL(string: address)!)
}

@MainActor private func finish(_ model: SearchModel) async throws {
    for _ in 0..<200 where model.busy || model.completed < model.total {
        try await Task.sleep(for: .milliseconds(50))
    }
}

@Test @MainActor func aLimitedSearchAsksThirtyAndLeavesTheRestForTheViewer() async throws {
    let (http, session) = limitsClient()
    defer { session.invalidateAndCancel() }
    let run = UUID().uuidString
    let keys = (1...40).map { "limited-\(run)-\($0)" }
    let config = try subscription(keys)
    let model = SearchModel(http: http, store: nil, limits: .discover)
    model.keeping = [keys[39]]
    model.search("title", config: config)
    #expect(model.total == 30)
    #expect(model.asking.count == 30)
    #expect(model.leftOut.count == 10)
    #expect(model.asking.contains(keys[39]))
    #expect(Set(model.leftOut.map(\.key)).isDisjoint(with: model.asking))
    try await finish(model)
    #expect(model.completed == 30)

    // Carrying the search on doesn't ask the sources left out.
    model.resume(config: config)
    model.resume(config: config, retryFailures: true)
    try await finish(model)
    #expect(model.total == 30)
    #expect(model.leftOut.count == 10)

    // The viewer asks for them: all forty are asked, and the search is whole.
    model.askLeftOut(config: config)
    #expect(model.total == 40)
    #expect(model.leftOut.isEmpty)
    #expect(model.asking == Set(keys))
    try await finish(model)
    #expect(model.completed == 40)

    // A new search leaves the same ten out again; reset forgets them.
    model.reset()
    #expect(model.leftOut.isEmpty)
}

@Test @MainActor func theSearchTabStillAsksEverySource() async throws {
    let (http, session) = limitsClient()
    defer { session.invalidateAndCancel() }
    let run = UUID().uuidString
    let keys = (1...40).map { "unlimited-\(run)-\($0)" }
    let model = SearchModel(http: http, store: nil)
    #expect(model.limits == nil)
    model.search("title", config: try subscription(keys))
    #expect(model.total == 40)
    #expect(model.leftOut.isEmpty)
    try await finish(model)
    #expect(model.completed == 40)
}

@Test @MainActor func leftOutSourcesWaitForTheSearchToFinishAndItsOwnSubscription() async throws {
    let (http, session) = limitsClient()
    defer { session.invalidateAndCancel() }
    let run = UUID().uuidString
    let config = try subscription((1...35).map { "wait-\(run)-\($0)" })
    let other = try subscription((1...35).map { "other-\(run)-\($0)" }, at: "https://other.limits.invalid/config")
    let model = SearchModel(http: http, store: nil, limits: .discover)
    // Nothing searched yet: nothing to ask.
    model.askLeftOut(config: config)
    #expect(model.total == 0)
    model.search("title", config: config)
    try await finish(model)
    // Another subscription's sources are never asked for this one's search.
    model.askLeftOut(config: other)
    #expect(model.total == 30)
    #expect(model.leftOut.count == 5)
}

@Test @MainActor func theAskingOrderIsTheViewersOwnOrBuiltInSourcesFirst() {
    let a = site("a"), b = site("b"), c = site("c")
    #expect(SearchModel.askingOrder([a, b, c], warm: ["c"], ownOrder: true).map(\.key) == ["a", "b", "c"])
    #expect(SearchModel.askingOrder([a, b, c], warm: ["c"], ownOrder: false).map(\.key) == ["c", "a", "b"])
    #expect(SearchModel.askingOrder([a, b, c], ownOrder: false).map(\.key) == ["a", "b", "c"])
}

/// The page wires the limits into its own search, and only there: not when the viewer chose a source or a group for the title.
@Test func discoverTitlePagesSearchWithTheLimitsAndNothingElseDoes() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let page = try String(contentsOf: root.appendingPathComponent("App/DiscoverDetailView.swift"), encoding: .utf8)
    #expect(page.contains("search.limits = asks == nil && groupKeys == nil ? .discover : nil"))
    #expect(page.contains("search.askLeftOut(config: config)"))
    #expect(page.contains("search.keeping = rememberedSource"))
    for other in ["App/Store.swift", "App/PlayerSources.swift"] {
        let text = try String(contentsOf: root.appendingPathComponent(other), encoding: .utf8)
        #expect(!text.contains("limits: .discover"), "\(other) searches every source")
    }
}
