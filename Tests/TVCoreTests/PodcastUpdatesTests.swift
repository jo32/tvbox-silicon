import Foundation
import Testing
@testable import TVCore

private let feed = URL(string: "https://example.com/show.xml")!
private let other = URL(string: "https://example.com/other.xml")!
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 24 * 3600

private func show(_ address: URL = feed, title: String = "Show", enabled: Bool? = nil) -> PodcastShow {
    PodcastShow(feed: address, title: title, enabled: enabled)
}

/// Episodes `guids`, the first newest, a day apart from `newest`.
private func episodes(_ guids: [String], feed address: URL = feed, newest: Date = now) -> [PodcastEpisode] {
    guids.enumerated().map { item in
        PodcastEpisode(feed: address, guid: item.element, title: "Episode \(item.element)",
                       published: newest.addingTimeInterval(-Double(item.offset) * day),
                       audio: URL(string: "https://example.com/\(item.offset).mp3")!)
    }
}

private func defaults(_ name: String) -> UserDefaults {
    let suite = "PodcastUpdatesTests.\(name).\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

@Test func podcastUpdatesFirstLookOnlyWritesTheBaseline() {
    let first = episodes(["3", "2", "1"])
    let result = PodcastUpdates.evaluate(shows: [show()], episodes: [feed.absoluteString: first], baseline: [:], now: now)
    // A new subscription, or the first check after an update, announces nothing already out.
    #expect(result.updates.isEmpty)
    #expect(Set(result.baseline[PodcastUpdates.key(feed.absoluteString)].map { Array($0.episodes.keys) } ?? []) == Set(["1", "2", "3"].map(PodcastUpdates.key)))
}

@Test func podcastUpdatesReportsNewEpisodesOnce() {
    let shows = [show()]
    let before = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: episodes(["2", "1"], newest: now - day)],
                                         baseline: [:], now: now - day).baseline
    let later = episodes(["4", "3", "2", "1"], newest: now)
    let result = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: later], baseline: before, now: now)
    #expect(result.updates.count == 1)
    #expect(result.updates.first?.show == "Show")
    #expect(result.updates.first?.episodes.map(\.guid) == ["4", "3"])
    // The same episodes looked at again say nothing.
    let again = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: later], baseline: result.baseline, now: now)
    #expect(again.updates.isEmpty)
}

@Test func podcastUpdatesIgnoreOldAndUndatedEpisodes() {
    let shows = [show()]
    let before = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: episodes(["2", "1"], newest: now - 100 * day)],
                                         baseline: [:], now: now - 100 * day).baseline
    var later = episodes(["5"], newest: now - 40 * day) + episodes(["2", "1"], newest: now - 100 * day)
    later.append(PodcastEpisode(feed: feed, guid: "undated", title: "Undated", audio: URL(string: "https://example.com/u.mp3")!))
    let result = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: later], baseline: before, now: now)
    // Forty days old is past `maxAge`; an episode without a date is neither news nor written down.
    #expect(result.updates.isEmpty)
    #expect(result.baseline[PodcastUpdates.key(feed.absoluteString)]?.episodes[PodcastUpdates.key("5")] != nil)
    #expect(result.baseline[PodcastUpdates.key(feed.absoluteString)]?.episodes[PodcastUpdates.key("undated")] == nil)
}

@Test func podcastUpdatesIgnoreTheBackCatalogueArrivingLate() {
    let shows = [show()]
    // The feed answered with its newest two; later with the whole list, older ones under new keys too.
    let before = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: episodes(["b", "a"], newest: now)],
                                         baseline: [:], now: now).baseline
    let whole = episodes(["b", "a", "older1", "older2"], newest: now)
    let result = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: whole], baseline: before, now: now)
    #expect(result.updates.isEmpty)
}

@Test func podcastUpdatesKeepABoundedBaselinePerShow() {
    let shows = [show()]
    let many = episodes((0..<120).map { "e\(120 - $0)" }, newest: now)
    let result = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: many], baseline: [:], now: now)
    let kept = result.baseline[PodcastUpdates.key(feed.absoluteString)]?.episodes ?? [:]
    #expect(kept.count == PodcastUpdates.rememberedPerShow)
    #expect(kept[PodcastUpdates.key("e120")] != nil && kept[PodcastUpdates.key("e1")] == nil)
    // Even a long GUID uses the entire value.
    let long = String(repeating: "x", count: 5_000)
    let longEpisode = episodes([long], newest: now + day)
    let next = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: longEpisode + many],
                                       baseline: result.baseline, now: now + day)
    #expect(next.updates.first?.episodes.map(\.guid) == [long])
    #expect(next.baseline[PodcastUpdates.key(feed.absoluteString)]?.episodes.keys.allSatisfy { $0.count == 64 } == true)
    let again = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: longEpisode + many],
                                        baseline: next.baseline, now: now + day)
    #expect(again.updates.isEmpty)
    #expect(again.baseline[PodcastUpdates.key(feed.absoluteString)]?.episodes.count == PodcastUpdates.rememberedPerShow)
}

@Test func podcastUpdatesDropShowsUnsubscribedOrTurnedOff() {
    let both = [show(), show(other, title: "Other")]
    let lists = [feed.absoluteString: episodes(["1"]), other.absoluteString: episodes(["1"], feed: other)]
    let baseline = PodcastUpdates.evaluate(shows: both, episodes: lists, baseline: [:], now: now).baseline
    #expect(baseline.count == 2)
    // `other` unsubscribed, `feed` turned off: neither is kept, and an off show is never announced.
    let off = PodcastUpdates.evaluate(shows: [show(enabled: false)], episodes: [feed.absoluteString: episodes(["2", "1"], newest: now + day)],
                                      baseline: baseline, now: now + day)
    #expect(off.updates.isEmpty)
    #expect(off.baseline.isEmpty)
}

@Test func podcastUpdatesKeepAShowWithoutEpisodesInHand() {
    let baseline = PodcastUpdates.evaluate(shows: [show()], episodes: [feed.absoluteString: episodes(["1"])], baseline: [:], now: now).baseline
    // Subscribed on another device and not fetched here, or its fetch failed: what it had stays.
    let result = PodcastUpdates.evaluate(shows: [show()], episodes: [:], baseline: baseline, now: now + day)
    #expect(result.updates.isEmpty)
    #expect(result.baseline == baseline)
}

@Test func podcastUpdatesListShowsInOrderAndEpisodesNewestFirst() {
    let shows = [show(other, title: "Other"), show()]
    let start = [feed.absoluteString: episodes(["1"], newest: now - day), other.absoluteString: episodes(["1"], feed: other, newest: now - day)]
    let baseline = PodcastUpdates.evaluate(shows: shows, episodes: start, baseline: [:], now: now - day).baseline
    let later = [feed.absoluteString: episodes(["3", "2", "1"], newest: now + day),
                 other.absoluteString: episodes(["2", "1"], feed: other, newest: now)]
    let result = PodcastUpdates.evaluate(shows: shows, episodes: later, baseline: baseline, now: now + day)
    #expect(result.updates.map(\.show) == ["Other", "Show"])
    #expect(result.updates.last?.episodes.map(\.guid) == ["3", "2"])
}

@Test func podcastUpdatesCheckSavesAndAlertsOffStartsQuiet() {
    let store = defaults("check")
    let incognito = Incognito(defaults: defaults("check.incognito"))
    let shows = [show()]
    #expect(PodcastUpdates.check(shows: shows, episodes: [feed.absoluteString: episodes(["1"], newest: now - day)], defaults: store,
                                 now: now - day, alerting: true, incognito: incognito).isEmpty)
    #expect(PodcastUpdates.loadBaseline(from: store)[PodcastUpdates.key(feed.absoluteString)] != nil)
    let later = [feed.absoluteString: episodes(["2", "1"], newest: now)]
    // Alerts off: nothing returned and the baseline goes, so turning them on later announces nothing that came out meanwhile.
    #expect(PodcastUpdates.check(shows: shows, episodes: later, defaults: store, now: now, alerting: false, incognito: incognito).isEmpty)
    #expect(store.data(forKey: PodcastUpdates.storageKey) == nil)
    #expect(PodcastUpdates.check(shows: shows, episodes: later, defaults: store, now: now, alerting: true, incognito: incognito).isEmpty)
    let next = [feed.absoluteString: episodes(["3", "2", "1"], newest: now + day)]
    let updates = PodcastUpdates.check(shows: shows, episodes: next, defaults: store, now: now + day, alerting: true, incognito: incognito)
    #expect(updates.first?.episodes.map(\.guid) == ["3"])
}

@Test func podcastUpdatesCheckWritesNothingInIncognito() {
    let store = defaults("incognito")
    let incognito = Incognito(defaults: defaults("incognito.switch"))
    incognito.isOn = true
    let list = [feed.absoluteString: episodes(["1"])]
    #expect(PodcastUpdates.check(shows: [show()], episodes: list, defaults: store, now: now, alerting: true, incognito: incognito).isEmpty)
    #expect(store.data(forKey: PodcastUpdates.storageKey) == nil)
    // Turning alerts off in Incognito leaves what was there, too: nothing is read or written.
    incognito.isOn = false
    PodcastUpdates.check(shows: [show()], episodes: list, defaults: store, now: now, alerting: true, incognito: incognito)
    let saved = store.data(forKey: PodcastUpdates.storageKey)
    #expect(saved != nil)
    incognito.isOn = true
    PodcastUpdates.check(shows: [show()], episodes: list, defaults: store, now: now, alerting: false, incognito: incognito)
    #expect(store.data(forKey: PodcastUpdates.storageKey) == saved)
}

@Test func podcastUpdatesBaselineSurvivesSavingAndBadDataReadsEmpty() {
    let store = defaults("roundtrip")
    let baseline = PodcastUpdates.evaluate(shows: [show()], episodes: [feed.absoluteString: episodes(["2", "1"])], baseline: [:], now: now).baseline
    PodcastUpdates.saveBaseline(baseline, to: store)
    #expect(PodcastUpdates.loadBaseline(from: store) == baseline)
    #expect(PodcastUpdates.loadBaseline(from: defaults("other")).isEmpty)
    store.set(Data("not json".utf8), forKey: PodcastUpdates.storageKey)
    #expect(PodcastUpdates.loadBaseline(from: store).isEmpty)
}

@MainActor @Test func podcastUpdatesOptOutDuringFetchDiscardsResultsAndReseedsQuietly() async {
    let store = defaults("optOut")
    let consent = Incognito(defaults: defaults("pause"))
    let prefix = String(repeating: "secret", count: 100)
    let items = episodes([prefix + "A", prefix + "B"])
    let result = await PodcastUpdates.scan(shows: [show()], defaults: store, now: now, allowed: { consent.remembers }) { _ in
        consent.isOn = true
        PodcastUpdates.saveBaseline([:], to: store)
        return items
    }
    #expect(result == nil)
    #expect(PodcastUpdates.loadBaseline(from: store).isEmpty)
    consent.isOn = false
    let first = await PodcastUpdates.scan(shows: [show()], defaults: store, now: now, allowed: { consent.remembers }) { _ in items }
    #expect(first == [])
    #expect(PodcastUpdates.loadBaseline(from: store).values.first?.episodes.count == 2)
    let saved = String(decoding: store.data(forKey: PodcastUpdates.storageKey) ?? Data(), as: UTF8.self)
    #expect(!saved.contains(prefix) && !saved.contains(feed.absoluteString))
}
