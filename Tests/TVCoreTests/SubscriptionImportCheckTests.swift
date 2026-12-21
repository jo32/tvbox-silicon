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

@Test func subscriptionImportCheckKeepsWorkingAndSkippedItemsInOrder() async {
    let sites = ["a", "b", "c", "d", "e", "f"].map(site)
    let subscription = makeSubscription(sites: sites, lives: [live("one"), live("two")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 3, siteProbe: { site in
        switch site.key {
        case "b": .failed("refused")
        case "d": .timedOut
        case "f": .skipped
        default: .working(seconds: 0.2)
        }
    }, liveProbe: { source in
        source.name == "one" ? [Channel(name: "CCTV1", url: URL(string: "https://live.example/1.m3u8")!)] : []
    })

    #expect(report.sites.map(\.site.key) == ["a", "b", "c", "d", "e", "f"])
    #expect(report.failingSites.map(\.key) == ["b", "d"])
    #expect(report.skippedSites.map(\.key) == ["f"])
    // Working and skipped are kept; failed and timed out are not.
    #expect(report.keptSites.map(\.key) == ["a", "c", "e", "f"])
    #expect(report.failingLives.map(\.name) == ["two"])
    #expect(report.keptLives.map(\.name) == ["one"])
    #expect(report.lives.first?.channels == 1)
    #expect(report.lives.last?.channels == 0)
    #expect(report.hasFailures)
    #expect(report.keptCount == 5)
    #expect(!report.summary.isEmpty)

    let filtered = SubscriptionImportCheck.filtered(subscription, report: report)
    #expect(filtered.sites.map(\.key) == ["a", "c", "e", "f"])
    #expect(filtered.lives.map(\.name) == ["one"])
    // The subscription's identity and raw document stay untouched.
    #expect(filtered.origin == subscription.origin)
    #expect(filtered.importedAt == subscription.importedAt)
    #expect(filtered.raw == subscription.raw)
    #expect(filtered.sites[0].raw == subscription.sites[0].raw)
    // "Import All" keeps everything.
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .all)?.sites.map(\.key) == ["a", "b", "c", "d", "e", "f"])
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .all)?.lives.map(\.name) == ["one", "two"])
    #expect(SubscriptionImportCheck.canImportValidOnly(report))
    let validOnly = SubscriptionImportCheck.selected(subscription, report: report, choice: .validOnly)
    #expect(validOnly?.sites.map(\.key) == ["a", "c", "e", "f"])
    #expect(validOnly?.lives.map(\.name) == ["one"])
    // Cancel imports nothing.
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .cancel) == nil)
}

@Test func subscriptionImportCheckValidOnlyImportsNothingWhenEverythingFails() async {
    let subscription = makeSubscription(sites: [site("a"), site("b")], lives: [live("one")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 2, siteProbe: { _ in .failed("down") },
                                                       liveProbe: { _ in throw URLError(.cannotConnectToHost) })
    #expect(report.failingSites.map(\.key) == ["a", "b"])
    #expect(report.failingLives.map(\.name) == ["one"])
    #expect(report.keptSites.isEmpty && report.keptLives.isEmpty)
    #expect(report.keptCount == 0)
    #expect(report.hasFailures)
    // "Import Valid Only (0)" has nothing to import and never brings everything in instead.
    #expect(!SubscriptionImportCheck.canImportValidOnly(report))
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .validOnly) == nil)
    let kept = SubscriptionImportCheck.filtered(subscription, report: report)
    #expect(kept.sites.isEmpty && kept.lives.isEmpty)
    #expect(kept.origin == subscription.origin)
    // Import All still brings every item the viewer chose to keep, untouched.
    let all = SubscriptionImportCheck.selected(subscription, report: report, choice: .all)
    #expect(all?.sites.map(\.key) == ["a", "b"])
    #expect(all?.lives.map(\.name) == ["one"])
    #expect(all?.raw == subscription.raw)
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .cancel) == nil)
}

@Test func subscriptionImportCheckValidOnlyKeepsUncheckedSourcesWhenOnlyThoseAreLeft() async {
    // Sources that were not asked (offline, stopped) are not failures: Import Valid Only keeps them, and only them.
    let subscription = makeSubscription(sites: [site("a"), site("b")], lives: [live("one")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 2, siteProbe: { site in
        site.key == "a" ? .skipped : .timedOut
    }, liveProbe: { _ in [] })
    #expect(report.keptCount == 1)
    #expect(SubscriptionImportCheck.canImportValidOnly(report))
    let validOnly = SubscriptionImportCheck.selected(subscription, report: report, choice: .validOnly)
    #expect(validOnly?.sites.map(\.key) == ["a"])
    #expect(validOnly?.lives.isEmpty == true)
}

@Test func subscriptionImportCheckKeepsAllWhenNothingFails() async {
    let subscription = makeSubscription(sites: [site("a")], lives: [live("one")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 1, siteProbe: { _ in .working(seconds: 0.1) },
                                                       liveProbe: { _ in [Channel(name: "CCTV1", url: URL(string: "https://live.example/1.m3u8")!)] })
    #expect(!report.hasFailures)
    #expect(report.failingSites.isEmpty && report.failingLives.isEmpty)
    #expect(report.keptSites.map(\.key) == ["a"])
    #expect(SubscriptionImportCheck.filtered(subscription, report: report).sites.map(\.key) == ["a"])
    #expect(SubscriptionImportCheck.filtered(subscription, report: report).lives.map(\.name) == ["one"])
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .validOnly)?.sites.map(\.key) == ["a"])
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .validOnly)?.lives.map(\.name) == ["one"])
}

@Test func subscriptionImportCheckHandlesLivePlaylistsAndEmptySubscriptions() async {
    let subscription = makeSubscription(sites: [], lives: [live("fresh"), live("broken"), live("empty")])
    let report = await SubscriptionImportCheck.inspect(subscription, siteProbe: { _ in .working(seconds: 0.1) }, liveProbe: { source in
        switch source.name {
        case "fresh": return [Channel(name: "A", url: URL(string: "https://live.example/a.m3u8")!)]
        case "empty": return []
        default: throw URLError(.timedOut)
        }
    })
    #expect(report.sites.isEmpty)
    #expect(report.failingLives.map(\.name) == ["broken", "empty"])
    #expect(report.keptLives.map(\.name) == ["fresh"])
    let filtered = SubscriptionImportCheck.filtered(subscription, report: report)
    #expect(filtered.lives.map(\.name) == ["fresh"])
    #expect(filtered.sites.isEmpty)
    #expect(filtered.raw == subscription.raw)

    // A subscription with nothing to check comes back whole and reports no failures.
    let empty = makeSubscription(sites: [], lives: [])
    let emptyReport = await SubscriptionImportCheck.inspect(empty, siteProbe: { _ in .working(seconds: 0.1) }, liveProbe: { _ in [] })
    #expect(emptyReport.sites.isEmpty && emptyReport.lives.isEmpty && !emptyReport.hasFailures)
    #expect(emptyReport.summary == L10n.text("All sources responded"))
    let keptEmpty = SubscriptionImportCheck.filtered(empty, report: emptyReport)
    #expect(keptEmpty.sites.isEmpty && keptEmpty.lives.isEmpty)
    #expect(keptEmpty.origin == empty.origin)
}

@Test func subscriptionImportCheckDefaultProbesExist() {
    let subscription = makeSubscription(sites: [site("a")], lives: [live("one")])
    let siteProbe = SubscriptionImportCheck.siteProbe(subscription, timeout: .milliseconds(50))
    let liveProbe = SubscriptionImportCheck.liveProbe()
    // Only checks that the default probes can be made without touching the network.
    _ = siteProbe
    _ = liveProbe
    #expect(L10n.text("No channels found").isEmpty == false)
}

@Test func subscriptionImportCheckIsOffUntilTheViewerTurnsItOn() throws {
    let suite = "SubscriptionImportCheckTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(!SubscriptionImportCheck.isOn(defaults))
    defaults.set(true, forKey: SubscriptionImportCheck.key)
    #expect(SubscriptionImportCheck.isOn(defaults))
    defaults.set(false, forKey: SubscriptionImportCheck.key)
    #expect(!SubscriptionImportCheck.isOn(defaults))
}

@Test func subscriptionImportCheckReviewQueueKeepsEveryHeldLinkInOrder() {
    var queue = SubscriptionImportCheck.ReviewQueue<String>()
    #expect(queue.isEmpty && queue.current == nil)
    // Links held while the batch is still running are not shown yet, and none replaces another.
    queue.hold("https://one.example/tv.json")
    queue.hold("https://two.example/tv.json")
    queue.hold("https://three.example/tv.json")
    #expect(queue.current == nil)
    #expect(queue.count == 3)
    queue.show()
    #expect(queue.current == "https://one.example/tv.json")
    queue.show()
    #expect(queue.current == "https://one.example/tv.json")
    // One held while another is on screen waits behind the rest.
    queue.hold("https://four.example/tv.json")
    var decided: [String] = []
    while let item = queue.decide() { decided.append(item) }
    #expect(decided == ["https://one.example/tv.json", "https://two.example/tv.json",
                        "https://three.example/tv.json", "https://four.example/tv.json"])
    #expect(queue.isEmpty && queue.count == 0)
    #expect(queue.decide() == nil)
}

@Test func subscriptionImportCheckHonorsEachPickInTheQueue() async {
    // Three checked subscriptions held in turn: each is imported exactly as the viewer picks it.
    let mixed = makeSubscription(sites: [site("a"), site("b")], lives: [live("one")])
    let dead = makeSubscription(sites: [site("c")], lives: [])
    let other = makeSubscription(sites: [site("d"), site("e")], lives: [])
    func report(_ subscription: Subscription) async -> SubscriptionImportCheck.Report {
        await SubscriptionImportCheck.inspect(subscription, width: 2, siteProbe: { site in
            ["a", "d"].contains(site.key) ? .working(seconds: 0.1) : .failed("down")
        }, liveProbe: { _ in [] })
    }
    var queue = SubscriptionImportCheck.ReviewQueue<(Subscription, SubscriptionImportCheck.Report)>()
    for subscription in [mixed, dead, other] { queue.hold((subscription, await report(subscription))) }
    queue.show()
    let picks: [SubscriptionImportCheck.Choice] = [.validOnly, .validOnly, .all]
    var imported: [[String]?] = []
    for pick in picks {
        guard let held = queue.decide() else { break }
        imported.append(SubscriptionImportCheck.selected(held.0, report: held.1, choice: pick).map { $0.sites.map(\.key) })
    }
    #expect(queue.isEmpty)
    // Valid only: the one that answered. Valid only with none answering: nothing. All: every source.
    #expect(imported == [["a"], nil, ["d", "e"]])
}
