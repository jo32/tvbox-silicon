import Foundation
import Testing
@testable import TVCore

private func checkSource(_ name: String, _ address: String) -> LiveSource {
    LiveSource(name: name, url: URL(string: address)!)
}

private actor CheckMeter {
    private(set) var active = 0
    private(set) var maxActive = 0
    func enter() { active += 1; maxActive = max(maxActive, active) }
    func leave() { active -= 1 }
}

@MainActor
@Test func liveSourceCheckRecordsEveryPlaylistsOutcome() async throws {
    let sources = [checkSource("A", "https://a.example/tv.m3u"), checkSource("B", "https://b.example/tv.m3u")]
    let check = LiveSourceCheck()
    check.start(sources, width: 2) { source in
        if source.name == "A" { return .working(channels: 42, seconds: 0.2) }
        return .failed("HTTP 500")
    }
    #expect(check.running)
    #expect(check.total == 2)
    for _ in 0..<200 where check.running { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(!check.running)
    #expect(check.done == 2)
    #expect(check.outcome(sources[0]) == .working(channels: 42, seconds: 0.2))
    #expect(check.outcome(sources[1]) == .failed("HTTP 500"))
    #expect(check.failing.map(\.name) == ["B"])
    #expect(check.finishedAt != nil)
    #expect(check.outcome(sources[0])?.channels == 42)
    #expect(check.outcome(sources[1])?.isFailure == true)
}

@Test func liveSourceProbeTellsWorkingEmptyFailedAndTimedOut() async {
    let working = await LiveSourceCheck.probe(timeout: .seconds(1)) { 12 }
    guard case .working(let channels, _) = working else {
        Issue.record("expected working, got \(working)")
        return
    }
    #expect(channels == 12)
    // A playlist that lists no channel is a failure.
    let empty = await LiveSourceCheck.probe(timeout: .seconds(1)) { 0 }
    #expect(empty.isFailure)
    struct Boom: Error {}
    let failed = await LiveSourceCheck.probe(timeout: .seconds(1)) { throw Boom() }
    guard case .failed = failed else {
        Issue.record("expected failed, got \(failed)")
        return
    }
    #expect(failed.isFailure)
    let timedOut = await LiveSourceCheck.probe(timeout: .milliseconds(20)) {
        try await Task.sleep(for: .seconds(5))
        return 1
    }
    #expect(timedOut == .timedOut)
    #expect(LiveSourceCheck.outcome(for: CancellationError()) == .skipped)
    #expect(LiveSourceCheck.outcome(for: URLError(.notConnectedToInternet)) == .skipped)
    #expect(LiveSourceCheck.outcome(for: URLError(.timedOut)) == .timedOut)
    #expect(LiveSourceCheck.outcome(for: URLError(.cannotConnectToHost)).isFailure)
}

@MainActor
@Test func liveSourceCheckAsksThreeAtATimeAndIgnoresLateAnswersAfterStop() async throws {
    let sources = (0..<8).map { checkSource("S\($0)", "https://s\($0).example/live.m3u") }
    let meter = CheckMeter()
    let check = LiveSourceCheck()
    check.start(sources, width: 3) { source in
        await meter.enter()
        try? await Task.sleep(for: .milliseconds(15))
        await meter.leave()
        return .working(channels: 1, seconds: 0.01)
    }
    for _ in 0..<300 where check.running { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(!check.running)
    #expect(check.done == 8)
    #expect(check.unchecked == 0)
    let maxActive = await meter.maxActive
    #expect(maxActive <= 3)
    #expect(maxActive >= 2)

    // Stop keeps the answers so far and ignores the one still in flight.
    let slow = [checkSource("Fast", "https://fast.example/live.m3u"), checkSource("Slow", "https://slow.example/live.m3u")]
    check.start(slow, width: 1) { source in
        if source.name == "Fast" { return .working(channels: 3, seconds: 0.1) }
        try? await Task.sleep(for: .milliseconds(200))
        return .working(channels: 4, seconds: 0.2)
    }
    for _ in 0..<200 where check.outcome(slow[0]) == nil { try? await Task.sleep(for: .milliseconds(2)) }
    #expect(check.outcome(slow[0]) == .working(channels: 3, seconds: 0.1))
    check.stop()
    #expect(!check.running)
    #expect(check.finishedAt != nil)
    #expect(check.done == 1)
    #expect(check.unchecked == 1)
    try? await Task.sleep(for: .milliseconds(260))
    #expect(check.outcome(slow[1]) == nil)
    #expect(check.failing.isEmpty)
}

@MainActor
@Test func liveSourceCheckSkipsOfflineAndClearsOldResults() async throws {
    let source = checkSource("A", "https://a.example/list")
    let check = LiveSourceCheck()
    check.start([source]) { _ in .skipped }
    for _ in 0..<200 where check.running { try await Task.sleep(for: .milliseconds(5)) }
    #expect(check.done == 1 && check.unchecked == 1)
    check.reset()
    #expect(check.sources.isEmpty && check.outcomes.isEmpty && check.finishedAt == nil)
    check.start([source]) { _ in .timedOut }
    check.reset()
    try await Task.sleep(for: .milliseconds(20))
    #expect(!check.running && check.sources.isEmpty && check.outcomes.isEmpty && check.finishedAt == nil)
}
