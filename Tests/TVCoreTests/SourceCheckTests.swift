import Foundation
import Testing
@testable import TVCore

/// Counts probes running at once, and holds each probe until the test lets it answer. The tests wait for probes to
/// start rather than sleep: under load a probe can start late, and probes that run at once start in any order.
private actor Gauge {
    var now = 0, most = 0, started: [Int] = []
    private var released: Set<Int> = []
    private var holding: [Int: CheckedContinuation<Void, Never>] = [:]
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func enter(_ item: Int) {
        now += 1; most = max(most, now); started.append(item)
        let ready = startWaiters.filter { started.count >= $0.0 }
        startWaiters.removeAll { started.count >= $0.0 }
        for (_, waiter) in ready { waiter.resume() }
    }
    func leave() { now -= 1 }

    /// Waits until the test calls `release(item)`.
    func hold(_ item: Int) async {
        if released.contains(item) { return }
        await withCheckedContinuation { holding[item] = $0 }
    }
    func release(_ item: Int) {
        released.insert(item)
        holding.removeValue(forKey: item)?.resume()
    }

    /// Returns once `count` probes have started.
    func waitForStarts(_ count: Int) async {
        if started.count >= count { return }
        await withCheckedContinuation { startWaiters.append((count, $0)) }
    }
}

@Test(.timeLimit(.minutes(1))) @MainActor func sourceCheckAsksAFewAtATimeInOrder() async {
    let gauge = Gauge()
    let reported = Reported()
    let run = Task { @MainActor in
        await SourceCheck.run(Array(0..<10), width: 3, probe: { item in
            await gauge.enter(item)
            await gauge.hold(item)
            await gauge.leave()
            return item * 2
        }, report: { item, answer in reported.items.append((item, answer)) })
    }
    // The first three are asked at once, so they may start in any order.
    await gauge.waitForStarts(3)
    #expect(Set(await gauge.started) == [0, 1, 2])
    // Each answer frees one place, and the next source in the list takes it.
    for item in 0..<10 {
        await gauge.release(item)
        guard item + 3 < 10 else { continue }
        await gauge.waitForStarts(item + 4)
        #expect(await gauge.started.count == item + 4)
        #expect(await gauge.started.last == item + 3)
    }
    await run.value
    #expect(await gauge.most == 3)
    #expect(Array(await gauge.started.dropFirst(3)) == Array(3..<10))
    let answers = reported.items
    // The last three were let go together, so their answers may come in any order.
    #expect(answers.count == 10)
    #expect(Set(answers.map(\.0)) == Set(0..<10))
    #expect(answers.allSatisfy { $0.1 == $0.0 * 2 })
}

@MainActor private final class Reported { var items: [(Int, Int)] = [] }

@Test(.timeLimit(.minutes(1))) func sourceCheckStopsAskingOnceCancelled() async {
    let gauge = Gauge()
    let task = Task {
        await SourceCheck.run(Array(0..<20), width: 2, probe: { item in
            await gauge.enter(item)
            // Answers only when cancelled.
            try? await Task.sleep(for: .seconds(600))
            await gauge.leave()
            return item
        }, report: { _, _ in })
    }
    await gauge.waitForStarts(2)
    task.cancel()
    await task.value
    // The two under way when the check was cancelled, in either order, and nothing after them.
    let started = await gauge.started
    #expect(started.count == 2)
    #expect(Set(started) == [0, 1])
}

@Test func sourceCheckProbeTimesOutWithoutWaitingForTheOperation() async {
    let clock = ContinuousClock()
    let started = clock.now
    // An operation that ignores cancellation for a long time.
    let outcome = await SourceCheck.probe(timeout: .milliseconds(100)) {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { done.resume() }
        }
    }
    #expect(outcome == .timedOut)
    // Well under the operation's 30 s, with room for a busy machine.
    #expect(started.duration(to: clock.now) < .seconds(15))

    let working = await SourceCheck.probe(timeout: .seconds(30)) {}
    if case .working = working {} else { Issue.record("expected working, got \(working)") }
    let failed = await SourceCheck.probe(timeout: .seconds(30)) { throw URLError(.cannotConnectToHost) }
    #expect(failed.isFailure)
    // Offline and cancelled say nothing about the source.
    let offline = await SourceCheck.probe(timeout: .seconds(30)) { throw URLError(.notConnectedToInternet) }
    #expect(offline == .skipped)
    let cancelled = await SourceCheck.probe(timeout: .seconds(30)) { throw CancellationError() }
    #expect(cancelled == .skipped)
}

@Test @MainActor func sourceCheckListsFailuresAndCanBeStopped() async throws {
    let sites = (0..<6).map { Site(key: "s\($0)", name: "s\($0)", type: 1, api: "https://api.example/\($0)", raw: [:]) }
    let check = SourceCheck()
    check.start(sites, width: 2) { site in
        site.key == "s1" ? .failed("refused") : site.key == "s4" ? .timedOut : .working(seconds: 0.1)
    }
    #expect(check.running)
    // A generous limit: on a busy machine the six answers can take a while to arrive.
    let deadline = ContinuousClock.now + .seconds(30)
    while check.running, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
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

@Test @MainActor func sourceCheckListsResponsesFastestFirst() async throws {
    let sites = (0..<4).map { Site(key: "s\($0)", name: "s\($0)", type: 1, api: "https://api.example/\($0)", raw: [:]) }
    let check = SourceCheck()
    check.start(sites, width: 2) { site in
        switch site.key {
        case "s0": .working(seconds: 0.9)
        case "s1": .failed("refused")
        case "s2": .working(seconds: 0.2)
        default: .timedOut
        }
    }
    let deadline = ContinuousClock.now + .seconds(30)
    while check.running, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!check.running)
    // Only the two that answered are listed, quickest first (#4105).
    #expect(check.responding.map(\.site.key) == ["s2", "s0"])
    #expect(check.responding.map(\.seconds) == [0.2, 0.9])
}

/// Waits (generously: a busy machine is slow) until the check has finished.
@MainActor private func finish(_ check: SourceCheck) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while check.running, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!check.running)
}

// #4418: Check These Again asks only the not-responding sources. The others keep their answers, a source that answers
// now moves to Response Times, and one whose answer says nothing (offline, stopped) keeps its last outcome.
@Test @MainActor func sourceCheckAsksTheFailingOnesAgain() async throws {
    let sites = (0..<5).map { Site(key: "s\($0)", name: "s\($0)", type: 1, api: "https://api.example/\($0)", raw: [:]) }
    let check = SourceCheck()
    check.start(sites, width: 2) { site in
        switch site.key {
        case "s0", "s2": .working(seconds: 0.3)
        case "s1": .failed("refused")
        default: .timedOut
        }
    }
    try await finish(check)
    #expect(check.failing.map(\.key) == ["s1", "s3", "s4"])
    #expect(check.rechecked == nil)

    let asked = AskedKeys()
    let gate = Gate()
    check.recheck(check.failing, width: 3) { site in
        await asked.add(site.key)
        await gate.wait()
        switch site.key {
        case "s1": return .working(seconds: 0.5)
        case "s3": return .skipped
        default: return .failed("still down")
        }
    }
    // While they're asked, they stay listed with their old reasons, and the round counts only them.
    #expect(check.running && check.rechecking)
    #expect(check.total == 3 && check.done == 0)
    #expect(check.failing.map(\.key) == ["s1", "s3", "s4"])
    #expect(check.isAsking(sites[1]) && !check.isAsking(sites[0]))
    await gate.open()
    try await finish(check)

    #expect(Set(await asked.keys) == ["s1", "s3", "s4"])
    #expect(check.done == 2)
    #expect(check.failing.map(\.key) == ["s3", "s4"])
    #expect(check.outcome(sites[3]) == .timedOut)
    #expect(check.outcome(sites[4]) == .failed("still down"))
    #expect(check.responding.map(\.site.key) == ["s0", "s2", "s1"])
    #expect(check.rechecked == SourceCheck.Rechecked(responding: 1, failing: 1))
    #expect(!check.isAsking(sites[1]))

    // A full check afterwards starts over and forgets the recheck.
    check.start(sites, width: 5) { _ in .working(seconds: 0.1) }
    #expect(!check.rechecking && check.rechecked == nil && check.total == 5)
    try await finish(check)
    #expect(check.failing.isEmpty)
}

@Test @MainActor func sourceCheckRechecksOnlySourcesItChecked() {
    let check = SourceCheck()
    let stranger = Site(key: "x", name: "x", type: 1, api: "https://api.example/x", raw: [:])
    check.recheck([stranger]) { _ in .working(seconds: 0.1) }
    #expect(!check.running && check.total == 0)
}

// #8332: a finished check is saved, and the next launch brings it back against the sources there are now
// instead of starting over; sources gone since drop out, and with none left nothing is restored.
@Test @MainActor func sourceCheckRestoresTheLatestFinishedCheck() async throws {
    let suite = "sourceCheck.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let sites = (0..<4).map { Site(key: "s\($0)", name: "s\($0)", type: 1, api: "https://api.example/\($0)", raw: [:]) }
    let origin = URL(string: "https://one.example/feed")!
    func config(_ sites: [Site]) -> Subscription {
        Subscription(origin: origin, importedAt: Date(), sites: sites, lives: [], raw: [:])
    }
    let check = SourceCheck(defaults: defaults)
    check.start(sites, origin: origin, width: 4, deadline: 10) { site in
        switch site.key {
        case "s1": .failed("refused")
        case "s3": .timedOut
        default: .working(seconds: 0.2)
        }
    }
    try await finish(check)

    // s3 is gone from the subscription now; the rest come back with their answers and the deadline used.
    let restored = SourceCheck(defaults: defaults)
    #expect(restored.finishedAt == nil)
    restored.restore(from: config(Array(sites.dropLast())))
    #expect(restored.finishedAt == check.finishedAt)
    #expect(restored.deadline == 10)
    #expect(restored.sites.map(\.key) == ["s0", "s1", "s2"])
    #expect(restored.failing.map(\.key) == ["s1"])
    #expect(restored.responding.map(\.site.key) == ["s0", "s2"])
    #expect(restored.done == restored.total)

    restored.restore(from: config(sites))
    #expect(restored.total == 4)
    restored.restore(from: config([]))
    #expect(restored.finishedAt == nil && restored.sites.isEmpty)
    restored.restore(from: config(sites))
    restored.restore(from: nil)
    #expect(restored.finishedAt == nil && restored.outcomes.isEmpty)
    restored.restore(from: config(sites))
    restored.recheck(restored.failing, deadline: 30) { $0.key == "s3" ? .skipped : .timedOut }
    try await finish(restored)
    let retry = SourceCheck(defaults: defaults)
    retry.restore(from: config(sites))
    #expect(retry.done == 3 && retry.total == 4)
    #expect(retry.timeout(for: sites[1]) == 30)
    #expect(retry.timeout(for: sites[3]) == 10)
    restored.recheck(restored.failing) { _ in .working(seconds: 1) }
    try await finish(restored)
    let next = SourceCheck(defaults: defaults)
    next.restore(from: config(sites))
    #expect(next.responding.count == 4)
}

// tvOS stops an app whose preferences pass about 1 MB: there a long check is saved with shorter messages, or not at
// all, and one an earlier build saved too long goes at launch.
@Test @MainActor func sourceCheckSavesNoMoreThanItsLimit() async throws {
    let suite = "sourceCheck.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func size() -> Int { defaults.data(forKey: "sourceCheck.latest.v1")?.count ?? 0 }
    let sites = (0..<100).map { Site(key: "s\($0)", name: "s\($0)", type: 1, api: "https://api.example/\($0)", raw: [:]) }
    let origin = URL(string: "https://one.example/feed")!
    func check(_ limit: Int?) async throws {
        let check = SourceCheck(defaults: defaults, limit: limit)
        check.start(sites, origin: origin, width: 8, deadline: 10) { _ in .failed(String(repeating: "no answer ", count: 40)) }
        try await finish(check)
        #expect(check.failing.count == 100)
    }
    try await check(nil)
    let whole = size()
    #expect(whole > 30_000)
    try await check(20_000)
    #expect(size() > 0 && size() <= 20_000)
    let restored = SourceCheck(defaults: defaults, limit: 20_000)
    restored.restore(from: Subscription(origin: origin, importedAt: Date(), sites: sites, lives: [], raw: [:]))
    #expect(restored.failing.count == 100)
    try await check(1_000)
    #expect(size() == 0)
    try await check(nil)
    _ = SourceCheck(defaults: defaults, limit: 20_000)
    #expect(size() == 0)
}

@Test @MainActor func sourceCheckKeepsProfilesAndOriginalKeysSeparate() async throws {
    let suite = "sourceCheck.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let other = try #require(UserDefaults(suiteName: suite + ".other"))
    defer { defaults.removePersistentDomain(forName: suite) }
    func part(_ name: String) throws -> Subscription {
        let json = #"{"sites":[{"key":"x","name":"\#(name)","type":1,"api":"./api"}]}"#
        return try Subscription.parse(Data(json.utf8), origin: URL(string: "https://\(name).example/secret")!)
    }
    let a = try part("a"), b = try part("b")
    let first = try #require(Subscription.merge([a, b]))
    let check = SourceCheck(defaults: defaults)
    check.start(first.sites, origin: first.origin) { site in
        site.name == "a" ? .failed("token=secret") : .working(seconds: 1)
    }
    try await finish(check)
    let reversed = Subscription.merge([b, a])
    let second = SourceCheck(defaults: other)
    second.restore(from: reversed)
    #expect(second.sites.isEmpty)
    let restored = SourceCheck(defaults: defaults)
    restored.restore(from: reversed)
    #expect(restored.failing.map(\.name) == ["a"])
    let data = try #require(defaults.data(forKey: "sourceCheck.latest.v1"))
    #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
}

private actor AskedKeys {
    var keys: [String] = []
    func add(_ key: String) { keys.append(key) }
}

/// Holds every probe until the test opens it.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

@Test @MainActor func sourceCheckRestoresOnlyConclusiveAnswers() async throws {
    let defaults = try #require(UserDefaults(suiteName: "check-\(UUID())"))
    let sites = ["a", "b"].map { Site(key: $0, name: $0, type: 1, api: "https://example.org", raw: [:]) }
    let config = Subscription(origin: URL(string: "https://example.org")!, importedAt: Date(), sites: sites, lives: [], raw: [:])
    let check = SourceCheck(defaults: defaults)
    check.start(sites, origin: config.origin) { $0.key == "a" ? .working(seconds: 1) : .skipped }
    try await finish(check)
    let restored = SourceCheck(defaults: defaults)
    restored.restore(from: config)
    #expect(restored.done == 1 && restored.total == 2)
    check.start(sites, origin: config.origin) { _ in .skipped }
    try await finish(check)
    restored.restore(from: config)
    #expect(restored.outcomes.isEmpty && restored.finishedAt == nil)
    check.start(sites, origin: config.origin) { _ in .skipped }
    check.stop()
    restored.restore(from: config)
    #expect(restored.stopped && restored.done == 0 && restored.total == 2)
}

@Test(.timeLimit(.minutes(1))) @MainActor func sourceCheckPausesAndAsksTheRestLater() async throws {
    let suite = "check.pause." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let sites = (0..<3).map { Site(key: "p\($0)", name: "p\($0)", type: 1, api: "https://api.example/\($0)", raw: [:]) }
    let gauge = Gauge()
    let check = SourceCheck(defaults: defaults)
    check.start(sites, width: 1) { site in
        let index = Int(site.key.dropFirst())!
        await gauge.enter(index)
        await gauge.hold(index)
        await gauge.leave()
        return .failed("first")
    }
    await gauge.release(0)
    await gauge.waitForStarts(2)
    check.pause()
    #expect(check.running && check.paused && !check.stopped)
    #expect(check.finishedAt == nil)
    #expect(check.waiting == [sites[1].id, sites[2].id])
    // The request under way answers late, as one cut off by the system does: it says nothing about its source.
    await gauge.release(1)
    let resumed = Reported()
    check.resume(width: 1) { site in
        await MainActor.run { resumed.items.append((Int(site.key.dropFirst())!, 0)) }
        return .working(seconds: 1)
    }
    #expect(!check.paused)
    while check.running { await Task.yield() }
    #expect(resumed.items.map(\.0) == [1, 2])
    #expect(check.outcome(sites[0]) == .failed("first"))
    #expect(check.outcome(sites[1]) == .working(seconds: 1))
    #expect(check.waiting.isEmpty && check.finishedAt != nil)
}
