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

/// Waits (generously: a busy machine is slow) until the check has finished.
@MainActor private func finish(_ check: SourceCheck) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while check.running, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!check.running)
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

@Test @MainActor func removableFailingSourcesAreOnlySingleSourceSubscriptions() throws {
    func part(_ name: String, _ json: String) throws -> Subscription {
        try Subscription.parse(Data(json.utf8), origin: URL(string: "https://\(name).example/config.json")!)
    }
    // A lone script file's subscription, a subscription with two sources, one that also brings live
    // playlists, and one added twice under two addresses answering from the same origin.
    let lone = try part("lone", #"{"sites":[{"key":"lone","name":"Lone","type":3,"api":"./lone.py"}]}"#)
    let pair = try part("pair", #"{"sites":[{"key":"one","name":"One","type":1,"api":"./one"},{"key":"two","name":"Two","type":1,"api":"./two"}]}"#)
    let withLive = try part("live", #"{"sites":[{"key":"live","name":"Live","type":1,"api":"./live"}],"lives":[{"name":"Channels","url":"https://live.example/list.m3u"}]}"#)
    let twice = try part("twice", #"{"sites":[{"key":"twice","name":"Twice","type":1,"api":"./twice"}]}"#)
    let merged = try #require(Subscription.merge([lone, pair, withLive, twice]))
    let entries = [
        SubscriptionEntry(address: "file:lone.py"),
        SubscriptionEntry(address: "https://pair.example/config.json"),
        SubscriptionEntry(address: "https://live.example/config.json"),
        SubscriptionEntry(address: "https://twice.example/config.json"),
        SubscriptionEntry(address: "https://mirror.example/twice.json"),
    ]
    let documents = [entries[0].address: lone, entries[1].address: pair, entries[2].address: withLive,
                     entries[3].address: twice, entries[4].address: twice]
    // Every source failed the check; only the lone one's subscription can be removed for it.
    #expect(RemovableFailingSources.addresses(failing: merged.sites, entries: entries, documents: documents)
            == ["file:lone.py"])
    // A switched-off lone subscription is not the one the merged source came from, so nothing is removed.
    var off = entries; off[0].enabled = false
    #expect(RemovableFailingSources.addresses(failing: merged.sites, entries: off, documents: documents).isEmpty)
}

@Test @MainActor func sourceCheckForgetDropsRemovedSourcesOnly() async throws {
    let suite = "sourceCheck.forget.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func part(_ name: String) throws -> Subscription {
        let json = #"{"sites":[{"key":"x","name":"\#(name)","type":1,"api":"./api"}]}"#
        return try Subscription.parse(Data(json.utf8), origin: URL(string: "https://\(name).example/config.json")!)
    }
    let merged = try #require(Subscription.merge([try part("gone"), try part("kept")]))
    let check = SourceCheck(defaults: defaults)
    check.start(merged.sites, origin: merged.origin) { _ in .failed("no answer") }
    try await finish(check)
    #expect(check.failing.count == 2)
    check.forget(merged.sites.filter { $0.name == "gone" })
    #expect(check.failing.map(\.name) == ["kept"])
    #expect(check.sites.map(\.name) == ["kept"])
    // The saved check no longer lists the removed source either.
    let restored = SourceCheck(defaults: defaults)
    restored.restore(from: merged)
    #expect(restored.failing.map(\.name) == ["kept"])
}
