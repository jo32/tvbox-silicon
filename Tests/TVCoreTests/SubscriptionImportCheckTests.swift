import Foundation
import Testing
@testable import TVCore

// #3216: check a subscription's sources and live playlists before importing, when the viewer asks, and import
// exactly what they pick.

private func site(_ key: String) -> Site {
    Site(key: key, name: key, type: 1, api: "https://api.example/\(key)", raw: ["key": .string(key), "name": .string(key)])
}

private func live(_ name: String) -> LiveSource {
    LiveSource(name: name, url: URL(string: "https://live.example/\(name).m3u")!)
}

private func makeSubscription(sites: [Site], lives: [LiveSource]) -> Subscription {
    Subscription(origin: URL(string: "https://sub.example/tv.json")!, importedAt: Date(timeIntervalSince1970: 1_700_000_000),
                 sites: sites, lives: lives, raw: ["name": .string("Test Subscription")])
}

private let channel = Channel(name: "CCTV1", url: URL(string: "https://live.example/1.m3u8")!)

@Test func subscriptionImportCheckTellsVerifiedFailedAndUncheckedApart() async {
    let sites = ["a", "b", "c", "d", "e", "f"].map(site)
    let subscription = makeSubscription(sites: sites, lives: [live("one"), live("two"), live("off")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 3, siteProbe: { site in
        switch site.key {
        case "b": .failed("refused")
        case "d": .timedOut
        case "f": .skipped
        default: .working(seconds: 0.2)
        }
    }, liveProbe: { source in
        switch source.name {
        case "one": return [channel]
        case "off": throw URLError(.notConnectedToInternet)
        default: return []
        }
    })

    #expect(report.sites.map(\.site.key) == ["a", "b", "c", "d", "e", "f"])
    #expect(report.sites.map(\.status) == [.verified, .failed, .verified, .failed, .verified, .unchecked])
    #expect(report.verifiedSites.map(\.key) == ["a", "c", "e"])
    #expect(report.failingSites.map(\.key) == ["b", "d"])
    // Not checked is its own state: neither verified nor failed.
    #expect(report.uncheckedSites.map(\.key) == ["f"])
    #expect(report.lives.map(\.status) == [.verified, .failed, .unchecked])
    #expect(report.verifiedLives.map(\.name) == ["one"])
    #expect(report.failingLives.map(\.name) == ["two"])
    // Being offline says nothing about the playlist.
    #expect(report.uncheckedLives.map(\.name) == ["off"])
    #expect(report.verifiedCount == 4 && report.failingCount == 3 && report.uncheckedCount == 2 && report.totalCount == 9)
    #expect(report.hasFailures && report.hasUnchecked && report.needsReview)
    #expect(report.summary.contains(L10n.text("%lld not checked", 2)))
    #expect(report.summary.contains(L10n.text("%lld verified", 4)))

    // Import Verified Only brings only what answered: the unchecked source and playlist are left out with the failed.
    let verified = SubscriptionImportCheck.selected(subscription, report: report, choice: .verifiedOnly)
    #expect(verified?.sites.map(\.key) == ["a", "c", "e"])
    #expect(verified?.lives.map(\.name) == ["one"])
    // The subscription's identity and raw document stay untouched.
    #expect(verified?.origin == subscription.origin)
    #expect(verified?.importedAt == subscription.importedAt)
    #expect(verified?.raw == subscription.raw)
    #expect(verified?.sites[0].raw == subscription.sites[0].raw)
    // Import All brings every item, unchecked ones included; Cancel nothing.
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .all)?.sites.map(\.key) == ["a", "b", "c", "d", "e", "f"])
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .all)?.lives.map(\.name) == ["one", "two", "off"])
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .cancel) == nil)
}

@Test func subscriptionImportCheckStopsWhenCancelledAndCountsNothingItDidNotAsk() async {
    // The page closed or the profile changed while the check ran: what it had not asked yet is not checked, never
    // verified, and the probes after the cancel are not called.
    let subscription = makeSubscription(sites: ["a", "b", "c", "d"].map(site), lives: [live("one"), live("two")])
    let asked = Counter()
    let secondStarted = Gate(), finish = Gate()
    let run = Task {
        await SubscriptionImportCheck.inspect(subscription, width: 1, siteProbe: { site in
            await asked.add()
            if site.key == "a" { return .working(seconds: 0.1) }
            await secondStarted.open()
            await finish.wait()
            return Task.isCancelled ? .skipped : .working(seconds: 30)
        }, liveProbe: { _ in await asked.add(); return [channel] })
    }
    await secondStarted.wait()
    run.cancel()
    await finish.open()
    let report = await run.value
    #expect(report.sites.map(\.site.key) == ["a", "b", "c", "d"])
    #expect(report.verifiedSites.map(\.key) == ["a"])
    #expect(report.uncheckedSites.map(\.key) == ["b", "c", "d"])
    #expect(report.uncheckedLives.map(\.name) == ["one", "two"])
    #expect(report.failingCount == 0)
    // "a", then "b" (cancelled while it waited); nothing after.
    #expect(await asked.value == 2)
}

/// A download that answers only when the test lets it, as a slow subscription address does.
private actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { isOpen = true; waiters.forEach { $0.resume() }; waiters = [] }
}

private actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}

@Test func subscriptionImportCheckEndsAtItsLimitAndLeavesTheRestUnchecked() async {
    let subscription = makeSubscription(sites: ["a", "b", "c"].map(site), lives: [live("one")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 1, limit: .milliseconds(300), siteProbe: { site in
        if site.key == "a" { return .working(seconds: 0.1) }
        return await SourceCheck.probe(timeout: .seconds(600)) { try await Task.sleep(for: .seconds(600)) }
    }, liveProbe: { _ in [channel] })
    #expect(report.verifiedSites.map(\.key) == ["a"])
    #expect(report.uncheckedSites.map(\.key) == ["b", "c"] && report.uncheckedLives.map(\.name) == ["one"])
    // The viewer is asked, and can still bring everything in.
    #expect(report.needsReview && !report.hasFailures)
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .all)?.sites.count == 3)
}
