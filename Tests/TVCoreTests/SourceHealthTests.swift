import Foundation
import Observation
import Testing
@testable import TVCore

private let origin = URL(string: "https://one.example/a.json")!
private func source(_ key: String, _ name: String) -> Site {
    Site(key: key, name: name, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}
private struct Failure: Error {}

@MainActor @Test func repeatedFailuresStartADoublingCooldown() {
    let health = SourceHealth(file: nil), site = source("a", "A"), now = Date()
    #expect(health.status(site, origin: origin, now: now) == .unknown)
    health.record(site, origin: origin, seconds: 1, error: Failure(), now: now)
    #expect(health.status(site, origin: origin, now: now) == .unstable)
    #expect(!health.paused(site, origin: origin, now: now))
    health.record(site, origin: origin, seconds: 1, error: Failure(), now: now)
    #expect(health.paused(site, origin: origin, now: now))
    #expect(health.pausedUntil(site, origin: origin, now: now) == now.addingTimeInterval(30 * 60))
    #expect(health.failedRepeatedly(site, origin: origin))
    #expect(!health.paused(site, origin: origin, now: now.addingTimeInterval(31 * 60)))
    #expect(health.pausedUntil(site, origin: origin, now: now.addingTimeInterval(31 * 60)) == nil)
    // The cooldown ending does not reset the run of failures.
    #expect(health.failedRepeatedly(site, origin: origin))
    health.record(site, origin: origin, seconds: 1, error: Failure(), now: now)
    #expect(health.paused(site, origin: origin, now: now.addingTimeInterval(59 * 60)))
    #expect(!health.paused(site, origin: origin, now: now.addingTimeInterval(61 * 60)))
    for _ in 0..<10 { health.record(site, origin: origin, seconds: 1, error: Failure(), now: now) }
    #expect(!health.paused(site, origin: origin, now: now.addingTimeInterval(6 * 3600 + 1)))
    // One answer clears it.
    health.record(site, origin: origin, seconds: 1, error: nil, now: now)
    #expect(health.status(site, origin: origin, now: now) == .healthy)
    #expect(!health.failedRepeatedly(site, origin: origin))
}

@MainActor @Test func onlyTheSourcesOwnFailuresCount() {
    let health = SourceHealth(file: nil), site = source("a", "A")
    for _ in 0..<3 {
        health.record(site, origin: origin, seconds: 1, error: CancellationError())
        health.record(site, origin: origin, seconds: 1, error: PluginQueue.Failure.busy)
    }
    #expect(health.status(site, origin: origin) == .unknown)
}

@MainActor @Test func healthFollowsTheSourceAcrossMerges() throws {
    let health = SourceHealth(file: nil)
    let renamed = Site(key: "a@123456", name: "A", type: 1, api: "https://api.example/a", raw: ["key": .string("a")],
                       provenance: SourceProvenance(origin: origin, spider: nil))
    health.record(renamed, origin: URL(string: "https://other.example/")!, seconds: 1, error: Failure())
    health.record(source("a", "A"), origin: origin, seconds: 1, error: Failure())
    #expect(health.paused(source("a", "A"), origin: origin))
}
