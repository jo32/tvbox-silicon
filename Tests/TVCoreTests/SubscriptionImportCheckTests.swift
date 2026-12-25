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

/// A held subscription for the queue tests: which page asked, and in which profile.
private struct HeldLink: SubscriptionImportCheck.Held, Equatable {
    let id = UUID()
    let name: String
    let presenter: UUID
    let origin: SubscriptionImportCheck.Origin
}

private let mainOpen = SubscriptionImportCheck.Origin(profileID: "main", generation: 0)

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

@Test func subscriptionImportCheckVerifiedOnlyImportsNothingWhenNothingWasVerified() async {
    let subscription = makeSubscription(sites: [site("a"), site("b")], lives: [live("one")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 2, siteProbe: { _ in .failed("down") },
                                                       liveProbe: { _ in throw URLError(.cannotConnectToHost) })
    #expect(report.failingSites.map(\.key) == ["a", "b"])
    #expect(report.failingLives.map(\.name) == ["one"])
    #expect(report.verifiedCount == 0)
    // "Import Verified Only (0)" has nothing to import and never brings everything in instead.
    #expect(!SubscriptionImportCheck.canImportVerifiedOnly(report))
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .verifiedOnly) == nil)
    let kept = SubscriptionImportCheck.filtered(subscription, report: report)
    #expect(kept.sites.isEmpty && kept.lives.isEmpty)
    #expect(kept.origin == subscription.origin)
    let all = SubscriptionImportCheck.selected(subscription, report: report, choice: .all)
    #expect(all?.sites.map(\.key) == ["a", "b"])
    #expect(all?.lives.map(\.name) == ["one"])
    #expect(all?.raw == subscription.raw)
}

@Test func subscriptionImportCheckDoesNotCountUncheckedAsVerified() async {
    // Offline: nothing failed, but nothing was asked either. It is not "all verified": the viewer is asked, and
    // Import Verified Only has nothing to bring.
    let subscription = makeSubscription(sites: [site("a"), site("b")], lives: [live("one")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 2, siteProbe: { _ in .skipped },
                                                       liveProbe: { _ in throw URLError(.notConnectedToInternet) })
    #expect(!report.hasFailures)
    #expect(report.hasUnchecked && report.needsReview)
    #expect(report.uncheckedCount == 3 && report.verifiedCount == 0)
    #expect(!SubscriptionImportCheck.canImportVerifiedOnly(report))
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .verifiedOnly) == nil)
    #expect(SubscriptionImportCheck.selected(subscription, report: report, choice: .all)?.sites.map(\.key) == ["a", "b"])

    // One verified, one unchecked: Import Verified Only brings the verified one alone.
    let mixed = await SubscriptionImportCheck.inspect(subscription, width: 2, siteProbe: { site in
        site.key == "a" ? .working(seconds: 0.1) : .skipped
    }, liveProbe: { _ in [channel] })
    #expect(mixed.needsReview && !mixed.hasFailures)
    #expect(SubscriptionImportCheck.selected(subscription, report: mixed, choice: .verifiedOnly)?.sites.map(\.key) == ["a"])
    #expect(SubscriptionImportCheck.selected(subscription, report: mixed, choice: .verifiedOnly)?.lives.map(\.name) == ["one"])
}

@Test func subscriptionImportCheckImportsWithoutAskingOnlyWhenEverythingIsVerified() async {
    let subscription = makeSubscription(sites: [site("a")], lives: [live("one")])
    let report = await SubscriptionImportCheck.inspect(subscription, width: 1, siteProbe: { _ in .working(seconds: 0.1) },
                                                       liveProbe: { _ in [channel] })
    #expect(!report.needsReview)
    #expect(report.verifiedSites.map(\.key) == ["a"] && report.verifiedLives.map(\.name) == ["one"])
    let filtered = SubscriptionImportCheck.filtered(subscription, report: report)
    #expect(filtered.sites == subscription.sites)
    #expect(filtered.lives == subscription.lives)
    #expect(filtered.raw == subscription.raw)

    // A subscription with nothing to check needs no review either.
    let empty = makeSubscription(sites: [], lives: [])
    let emptyReport = await SubscriptionImportCheck.inspect(empty, siteProbe: { _ in .working(seconds: 0.1) }, liveProbe: { _ in [] })
    #expect(emptyReport.sites.isEmpty && emptyReport.lives.isEmpty && !emptyReport.needsReview)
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

@Test func subscriptionImportCheckSwitchesUseTheSealSymbol() {
    #expect(SubscriptionImportCheck.symbol == "checkmark.seal.fill")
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

@Test func subscriptionImportCheckReviewsHeldSubscriptionsOneByOne() {
    let page = UUID()
    var queue = SubscriptionImportCheck.ReviewQueue<HeldLink>()
    let one = HeldLink(name: "one", presenter: page, origin: mainOpen)
    let two = HeldLink(name: "two", presenter: page, origin: mainOpen)
    let three = HeldLink(name: "three", presenter: page, origin: mainOpen)
    // Links held while the batch is still running are not shown yet, and none replaces another.
    for held in [one, two, three] { queue.hold(held) }
    #expect(queue.current == nil && queue.count == 3)
    queue.show(for: page)
    #expect(queue.current(for: page) == one)
    #expect(queue.waitingCount(for: page) == 2)
    // Showing again changes nothing while one is on screen.
    queue.show(for: page)
    #expect(queue.current == one)
    // Deciding takes it off and leaves the screen empty: the next comes up only when the page asks again.
    #expect(queue.decide(one.id) == one)
    #expect(queue.current == nil && queue.holds(for: page))
    // A second tap on the same one, or a tap for one that isn't on screen, decides nothing.
    #expect(queue.decide(one.id) == nil)
    #expect(queue.decide(three.id) == nil)
    queue.show(for: page)
    #expect(queue.current == two)
    #expect(queue.decide(three.id) == nil && queue.current == two)
    #expect(queue.decide(two.id) == two)
    queue.show(for: page)
    #expect(queue.decide(three.id) == three)
    #expect(queue.isEmpty && !queue.holds(for: page))
}

@Test func subscriptionImportCheckKeepsEachPagesHeldOnesToThatPage() {
    let first = UUID(), second = UUID()
    var queue = SubscriptionImportCheck.ReviewQueue<HeldLink>()
    let a = HeldLink(name: "a", presenter: first, origin: mainOpen)
    let b = HeldLink(name: "b", presenter: second, origin: mainOpen)
    let c = HeldLink(name: "c", presenter: first, origin: mainOpen)
    for held in [a, b, c] { queue.hold(held) }
    // The second page's review shows its own, never the first page's.
    queue.show(for: second)
    #expect(queue.current(for: second) == b)
    #expect(queue.current(for: first) == nil)
    #expect(queue.waitingCount(for: first) == 2 && queue.waitingCount(for: second) == 0)
    // The first page closes: its held ones go, the second page's stays on screen.
    #expect(queue.drop(presenter: first) == 2)
    #expect(!queue.holds(for: first) && queue.current == b)
    // The second page closes while its review shows: that one goes too.
    #expect(queue.drop(presenter: second) == 1)
    #expect(queue.isEmpty)
}

@Test func subscriptionImportCheckDropsHeldOnesOfAnotherProfile() {
    let page = UUID()
    var queue = SubscriptionImportCheck.ReviewQueue<HeldLink>()
    let main = HeldLink(name: "main", presenter: page, origin: mainOpen)
    let kidsOpen = SubscriptionImportCheck.Origin(profileID: "kids", generation: 1)
    let kids = HeldLink(name: "kids", presenter: page, origin: kidsOpen)
    queue.hold(main); queue.hold(kids)
    queue.show(for: page)
    #expect(queue.current == main)
    // Opening the "kids" profile drops what the main profile held, the one on screen included.
    #expect(queue.drop(notFrom: kidsOpen) == 1)
    #expect(queue.current == nil && queue.count == 1)
    // Before saving, a held one is checked against the open profile: it belongs only to the one it was asked in.
    #expect(SubscriptionImportCheck.belongs(kids, to: kidsOpen))
    #expect(!SubscriptionImportCheck.belongs(main, to: kidsOpen))
    // Back in the main profile after "kids": the same profile, but another opening of it, so the old one doesn't belong.
    #expect(!SubscriptionImportCheck.belongs(main, to: SubscriptionImportCheck.Origin(profileID: "main", generation: 2)))
}

@Test func subscriptionImportCheckHonorsEachPickInTheQueue() async {
    // Three checked subscriptions held in turn: each is imported exactly as the viewer picks it.
    struct Checked: SubscriptionImportCheck.Held {
        let id = UUID()
        let subscription: Subscription
        let report: SubscriptionImportCheck.Report
        let presenter: UUID
        let origin = mainOpen
    }
    let page = UUID()
    let mixed = makeSubscription(sites: [site("a"), site("b")], lives: [live("one")])
    let dead = makeSubscription(sites: [site("c")], lives: [])
    let other = makeSubscription(sites: [site("d"), site("e")], lives: [])
    func check(_ subscription: Subscription) async -> SubscriptionImportCheck.Report {
        await SubscriptionImportCheck.inspect(subscription, width: 2, siteProbe: { site in
            ["a", "d"].contains(site.key) ? .working(seconds: 0.1) : .failed("down")
        }, liveProbe: { _ in [] })
    }
    var queue = SubscriptionImportCheck.ReviewQueue<Checked>()
    for subscription in [mixed, dead, other] {
        queue.hold(Checked(subscription: subscription, report: await check(subscription), presenter: page))
    }
    let picks: [SubscriptionImportCheck.Choice] = [.verifiedOnly, .verifiedOnly, .all]
    var imported: [[String]?] = []
    for pick in picks {
        queue.show(for: page)
        guard let shown = queue.current, let held = queue.decide(shown.id) else { break }
        imported.append(SubscriptionImportCheck.selected(held.subscription, report: held.report, choice: pick).map { $0.sites.map(\.key) })
    }
    #expect(queue.isEmpty)
    // Verified only: the one that answered. Verified only with none answering: nothing. All: every source.
    #expect(imported == [["a"], nil, ["d", "e"]])
}

/// The profile an import belongs to, switched by a test while the import's download waits.
@MainActor private final class OpenProfile {
    var origin = SubscriptionImportCheck.Origin(profileID: "A", generation: 0)
    /// Set by a download once it has started waiting, so the test switches profiles in the middle of it.
    var downloading = false
    func open(_ id: String) { origin = .init(profileID: id, generation: origin.generation + 1) }
    func untilDownloading() async {
        while !downloading { await Task.yield() }
        downloading = false
    }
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

@MainActor @Test func subscriptionImportCheckKeepsADownloadOnlyForTheProfileItStartedIn() async {
    let profiles = OpenProfile()
    let started = profiles.origin
    // Nothing changes while the address downloads: the import goes on.
    let kept = await SubscriptionImportCheck.owned(by: started, current: { profiles.origin }) { "subscription" }
    #expect(kept == "subscription")

    // A → B while the download waits: it returns to profile B, and nothing of it is kept.
    let gate = Gate()
    let toB = Task { @MainActor in
        await SubscriptionImportCheck.owned(by: started, current: { profiles.origin }) { profiles.downloading = true; await gate.wait(); return "subscription" }
    }
    await profiles.untilDownloading()
    profiles.open("B")
    await gate.open()
    #expect(await toB.value == nil)

    // A → B → A while it waits: back in A, but not the opening it started in, so it is dropped too.
    let back = Gate()
    let startedAgain = SubscriptionImportCheck.Origin(profileID: "A", generation: profiles.origin.generation)
    profiles.origin = startedAgain
    let roundTrip = Task { @MainActor in
        await SubscriptionImportCheck.owned(by: startedAgain, current: { profiles.origin }) { profiles.downloading = true; await back.wait(); return "subscription" }
    }
    await profiles.untilDownloading()
    profiles.open("B"); profiles.open("A")
    #expect(profiles.origin.profileID == "A")
    await back.open()
    #expect(await roundTrip.value == nil)
}

@MainActor @Test func subscriptionImportCheckDropsADownloadWhosePageClosed() async {
    let profiles = OpenProfile()
    let started = profiles.origin
    // The page closes (its task is cancelled) while the address downloads; the download still answers.
    let gate = Gate()
    let page = Task { @MainActor in
        await SubscriptionImportCheck.owned(by: started, current: { profiles.origin }) { profiles.downloading = true; await gate.wait(); return "subscription" }
    }
    await profiles.untilDownloading()
    page.cancel()
    await gate.open()
    #expect(await page.value == nil)

    // Once the import no longer belongs, the next step (the check) is not started at all.
    let probes = Counter()
    let late = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return await SubscriptionImportCheck.owned(by: started, current: { profiles.origin }) { await probes.add(); return 1 }
    }
    #expect(await late.value == nil)
    profiles.open("B")
    let stale = await SubscriptionImportCheck.owned(by: started, current: { profiles.origin }) { await probes.add(); return 1 }
    #expect(stale == nil)
    #expect(await probes.value == 0)
}

private actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}

@Test func subscriptionImportCheckDistinguishesLiveHeaders() {
    let first = live("same")
    let second = LiveSource(name: first.name, url: first.url, headers: ["Referer": "https://example.org"])
    let value = makeSubscription(sites: [], lives: [first, second])
    let report = SubscriptionImportCheck.Report(sites: [], lives: [.init(source: first, channels: 1),
                                                                 .init(source: second, failure: "failed")])
    #expect(SubscriptionImportCheck.filtered(value, report: report).lives == [first])
}

@MainActor @Test func subscriptionImportCheckWaitsForDismissalBeforeSecondDownload() async throws {
    let session = SubscriptionImportCheck.ReviewSession<HeldLink>()
    let page = UUID()
    var downloaded = 0
    let batch = Task {
        for name in ["one", "two"] {
            downloaded += 1
            _ = await session.review(HeldLink(name: name, presenter: page, origin: mainOpen))
        }
    }
    for _ in 0..<1000 where session.queue.current == nil { await Task.yield() }
    let first = try #require(session.queue.current)
    session.finishPendingImport(.all, id: first.id)
    await Task.yield()
    #expect(downloaded == 1)
    session.reviewClosed(for: page)
    for _ in 0..<1000 where session.queue.current == nil { await Task.yield() }
    #expect(session.queue.current?.name == "two")
    batch.cancel()
    await batch.value
    #expect(session.queue.isEmpty)
}

@Test func subscriptionImportCheckStagedScriptIsVisibleOnlyDuringProbe() async throws {
    let url = URL(string: "https://example.org/test.js")!
    let cache = PluginDownloads()
    let old = Data("original".utf8), new = Data("replacement".utf8)
    await cache.store(old, for: url)
    let stage = ImportScript()
    await stage.stage(new, for: url)
    _ = await stage.probe {
        let data = try? await cache.data(at: url, http: HTTPClient())
        #expect(data == new)
        return .init(sites: [], lives: [])
    }
    let after = try await cache.data(at: url, http: HTTPClient())
    #expect(after == old)
}

/// Dead playlists were read one after another with no deadline of their own, and nothing ended the check (#9589).
@Test func subscriptionImportCheckGivesUpOnPlaylistsThatNeverAnswer() async {
    let subscription = makeSubscription(sites: [site("a")], lives: [live("one"), live("stuck"), live("three")])
    let report = await SubscriptionImportCheck.inspect(subscription, liveTimeout: .milliseconds(100), siteProbe: { _ in .working(seconds: 0.1) },
                                                       liveProbe: { source in
        if source.name == "stuck" { try await Task.sleep(for: .seconds(600)) }
        return [channel]
    })
    #expect(report.lives.map(\.source.name) == ["one", "stuck", "three"])
    #expect(report.failingLives.map(\.name) == ["stuck"])
    #expect(report.verifiedLives.map(\.name) == ["one", "three"])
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
