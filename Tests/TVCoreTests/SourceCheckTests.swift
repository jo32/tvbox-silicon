import Foundation
import Testing
@testable import TVCore

/// Counts probes running at once.
private actor Gauge {
    var now = 0, most = 0, started: [Int] = []
    func enter(_ item: Int) { now += 1; most = max(most, now); started.append(item) }
    func leave() { now -= 1 }
}

@Test @MainActor func sourceCheckAsksAFewAtATimeInOrder() async {
    let gauge = Gauge()
    let reported = Reported()
    await SourceCheck.run(Array(0..<10), width: 3, probe: { item in
        await gauge.enter(item)
        try? await Task.sleep(for: .milliseconds(20 + (item % 3) * 10))
        await gauge.leave()
        return item * 2
    }, report: { item, answer in reported.items.append((item, answer)) })
    #expect(await gauge.most == 3)
    #expect(await gauge.started == Array(0..<10))
    let answers = reported.items
    #expect(answers.count == 10)
    #expect(answers.allSatisfy { $0.1 == $0.0 * 2 })
}

@MainActor private final class Reported { var items: [(Int, Int)] = [] }

@Test func sourceCheckStopsAskingOnceCancelled() async {
    let gauge = Gauge()
    let task = Task {
        await SourceCheck.run(Array(0..<20), width: 2, probe: { item in
            await gauge.enter(item)
            try? await Task.sleep(for: .seconds(10))
            await gauge.leave()
            return item
        }, report: { _, _ in })
    }
    try? await Task.sleep(for: .milliseconds(100))
    task.cancel()
    await task.value
    #expect(await gauge.started == [0, 1])
}

@Test func sourceCheckProbeTimesOutWithoutWaitingForTheOperation() async {
    let clock = ContinuousClock()
    let started = clock.now
    // An operation that ignores cancellation for a long time.
    let outcome = await SourceCheck.probe(timeout: .milliseconds(100)) {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { done.resume() }
        }
    }
    #expect(outcome == .timedOut)
    #expect(started.duration(to: clock.now) < .seconds(2))

    let working = await SourceCheck.probe(timeout: .seconds(5)) {}
    if case .working = working {} else { Issue.record("expected working, got \(working)") }
    let failed = await SourceCheck.probe(timeout: .seconds(5)) { throw URLError(.cannotConnectToHost) }
    #expect(failed.isFailure)
    // Offline and cancelled say nothing about the source.
    let offline = await SourceCheck.probe(timeout: .seconds(5)) { throw URLError(.notConnectedToInternet) }
    #expect(offline == .skipped)
    let cancelled = await SourceCheck.probe(timeout: .seconds(5)) { throw CancellationError() }
    #expect(cancelled == .skipped)
}

@Test @MainActor func sourceCheckListsFailuresAndCanBeStopped() async throws {
    let sites = (0..<6).map { Site(key: "s\($0)", name: "s\($0)", type: 1, api: "https://api.example/\($0)", raw: [:]) }
    let check = SourceCheck()
    check.start(sites, width: 2) { site in
        site.key == "s1" ? .failed("refused") : site.key == "s4" ? .timedOut : .working(seconds: 0.1)
    }
    #expect(check.running)
    for _ in 0..<100 where check.running { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!check.running)
    #expect(check.done == 6)
    #expect(check.failing.map(\.key) == ["s1", "s4"])
    #expect(check.finishedAt != nil)

    check.start(sites, width: 1) { _ in
        try? await Task.sleep(for: .seconds(10))
        return .skipped
    }
    #expect(check.done == 0)
    check.stop()
    #expect(!check.running)
    #expect(check.failing.isEmpty)
}
