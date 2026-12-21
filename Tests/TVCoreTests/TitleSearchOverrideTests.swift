import Foundation
import Testing
@testable import TVCore

// A Discover title's own search keyword and source (#8141): kept per title in the profile's defaults, bounded, and
// nothing set leaves the page's search as it was.

private func freshDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "title-search-\(UUID().uuidString)"))
}

private let origin = URL(string: "https://example.com/sub.json")!
private let other = URL(string: "https://mirror.example/other.json")!

private func site(_ key: String, from subscription: URL? = nil) -> Site {
    var site = Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
    if let subscription { site.provenance = SourceProvenance(origin: subscription, spider: nil) }
    return site
}

@Test func titleSearchOverrideKeepsAKeywordAndASource() throws {
    let defaults = try freshDefaults()
    #expect(TitleSearchOverride.choice(for: "tv:1", defaults: defaults) == nil)
    let source = TitleSearchOverride.Source(site("a"), origin: origin)
    #expect(TitleSearchOverride.set(keyword: "  斗罗大陆 年番 ", source: source, for: "tv:1", defaults: defaults))
    let choice = try #require(TitleSearchOverride.choice(for: "tv:1", defaults: defaults))
    #expect(choice.keyword == "斗罗大陆 年番")
    #expect(choice.source == source)
    #expect(TitleSearchOverride.choice(for: "tv:2", defaults: defaults) == nil)
}

@Test func titleSearchOverrideKeepsEachProfilesOwn() throws {
    let first = try freshDefaults(), second = try freshDefaults()
    TitleSearchOverride.set(keyword: "One", source: nil, for: "movie:7", defaults: first)
    #expect(TitleSearchOverride.choice(for: "movie:7", defaults: second) == nil)
    TitleSearchOverride.set(keyword: "Two", source: nil, for: "movie:7", defaults: second)
    #expect(TitleSearchOverride.choice(for: "movie:7", defaults: first)?.keyword == "One")
    #expect(TitleSearchOverride.choice(for: "movie:7", defaults: second)?.keyword == "Two")
}

@Test func titleSearchOverrideClearsWhenBothPartsAreEmpty() throws {
    let defaults = try freshDefaults()
    TitleSearchOverride.set(keyword: "Alias", source: nil, for: "tv:1", defaults: defaults)
    #expect(TitleSearchOverride.set(keyword: "   ", source: nil, for: "tv:1", defaults: defaults))
    #expect(TitleSearchOverride.choice(for: "tv:1", defaults: defaults) == nil)
    // Nothing kept leaves no key behind.
    #expect(defaults.data(forKey: TitleSearchOverride.key) == nil)
    TitleSearchOverride.set(keyword: "Alias", source: nil, for: "tv:1", defaults: defaults)
    TitleSearchOverride.clear("tv:1", defaults: defaults)
    #expect(TitleSearchOverride.choice(for: "tv:1", defaults: defaults) == nil)
}

@Test func titleSearchOverrideRefusesARejectedKeywordAndKeepsTheOldOne() throws {
    let defaults = try freshDefaults()
    TitleSearchOverride.set(keyword: "Kept", source: nil, for: "tv:1", defaults: defaults)
    let long = String(repeating: "长", count: TitleSearchOverride.maxKeywordLength + 1)
    #expect(!TitleSearchOverride.set(keyword: long, source: nil, for: "tv:1", defaults: defaults))
    #expect(!TitleSearchOverride.set(keyword: "two\nlines", source: nil, for: "tv:1", defaults: defaults))
    #expect(!TitleSearchOverride.set(keyword: "tab\there", source: nil, for: "tv:1", defaults: defaults))
    #expect(TitleSearchOverride.choice(for: "tv:1", defaults: defaults)?.keyword == "Kept")
    // At the limit is fine; an emoji joined with ZWJ is not a control character.
    let atLimit = String(repeating: "长", count: TitleSearchOverride.maxKeywordLength)
    #expect(TitleSearchOverride.keyword(atLimit) == .keyword(atLimit))
    #expect(TitleSearchOverride.keyword("👨‍👩‍👧 家") == .keyword("👨‍👩‍👧 家"))
    #expect(TitleSearchOverride.keyword(" \n ") == .cleared)
}

@Test func titleSearchOverrideRefusesASourceOrTitleItCannotKeep() throws {
    let defaults = try freshDefaults()
    let huge = String(repeating: "k", count: TitleSearchOverride.maxIDLength + 1)
    #expect(!TitleSearchOverride.set(keyword: "", source: TitleSearchOverride.Source(origin: origin.absoluteString, key: huge), for: "tv:1", defaults: defaults))
    #expect(!TitleSearchOverride.set(keyword: "", source: TitleSearchOverride.Source(origin: "", key: "a"), for: "tv:1", defaults: defaults))
    #expect(!TitleSearchOverride.set(keyword: "Alias", source: nil, for: "", defaults: defaults))
    #expect(!TitleSearchOverride.set(keyword: "Alias", source: nil, for: huge, defaults: defaults))
    #expect(defaults.data(forKey: TitleSearchOverride.key) == nil)
}

@Test func titleSearchOverrideKeepsAtMostTheLimitDroppingTheOldest() throws {
    let defaults = try freshDefaults()
    let start = Date(timeIntervalSince1970: 1_000_000)
    for index in 0..<(TitleSearchOverride.limit + 5) {
        TitleSearchOverride.set(keyword: "k\(index)", source: nil, for: "tv:\(index)", defaults: defaults,
                                now: start.addingTimeInterval(Double(index)))
    }
    let kept = TitleSearchOverride.load(defaults)
    #expect(kept.count == TitleSearchOverride.limit)
    #expect(kept["tv:0"] == nil && kept["tv:4"] == nil)
    #expect(kept["tv:5"]?.keyword == "k5")
    #expect(kept["tv:\(TitleSearchOverride.limit + 4)"] != nil)
}

@Test func titleSearchOverrideReadsEachSavedEntryOnItsOwn() throws {
    let defaults = try freshDefaults()
    // An entry from a later version (extra field), one missing its date, one that isn't an entry, an over-long keyword.
    let json = """
    {"tv:1": {"keyword": "Alias", "updated": 0, "later": true},
     "tv:2": {"source": {"origin": "https://example.com/sub.json", "key": "a"}},
     "tv:3": 42,
     "tv:4": {"keyword": "\(String(repeating: "x", count: 61))", "updated": 0},
     "tv:5": {"keyword": "Fine", "source": {"origin": "", "key": "b"}, "updated": 0}}
    """
    defaults.set(Data(json.utf8), forKey: TitleSearchOverride.key)
    let kept = TitleSearchOverride.load(defaults)
    #expect(kept["tv:1"]?.keyword == "Alias")
    #expect(kept["tv:2"]?.source == TitleSearchOverride.Source(origin: "https://example.com/sub.json", key: "a"))
    #expect(kept["tv:2"]?.updated == Date.distantPast)
    #expect(kept["tv:3"] == nil)
    #expect(kept["tv:4"] == nil)
    #expect(kept["tv:5"]?.keyword == "Fine" && kept["tv:5"]?.source == nil)
    // Unreadable data reads as nothing kept.
    defaults.set(Data("not json".utf8), forKey: TitleSearchOverride.key)
    #expect(TitleSearchOverride.load(defaults).isEmpty)
}

@Test func titleSearchOverrideLeavesTheTitlesOwnChoicesAlone() throws {
    let defaults = try freshDefaults()
    TitleChoice.remember(season: 2, for: "tv:1", defaults: defaults)
    TitleChoice.remember(source: "a\u{1F}v1", for: "tv:1", defaults: defaults)
    TitleSearchOverride.set(keyword: "Alias", source: nil, for: "tv:1", defaults: defaults)
    TitleSearchOverride.clear("tv:1", defaults: defaults)
    #expect(TitleChoice.season(for: "tv:1", defaults: defaults) == 2)
    #expect(TitleChoice.source(for: "tv:1", defaults: defaults) == "a\u{1F}v1")
}

@Test func titleSearchOverrideWithNothingSetSearchesAsBefore() {
    let names = ["可能的爱", "假如愛有如果", "If Love Were"]
    #expect(TitleSearchOverride.searchKeyword("可能的爱", choice: nil) == "可能的爱")
    #expect(TitleSearchOverride.names(names, choice: nil) == names)
    #expect(TitleSearchOverride.onlySite(nil, in: [site("a")], origin: origin) == nil)
    #expect(!TitleSearchOverride.sourceMissing(nil, in: [site("a")], origin: origin))
    let sourceOnly = TitleSearchOverride.Choice(source: TitleSearchOverride.Source(site("a"), origin: origin))
    #expect(TitleSearchOverride.searchKeyword("可能的爱", choice: sourceOnly) == "可能的爱")
    #expect(TitleSearchOverride.names(names, choice: sourceOnly) == names)
}

@Test func titleSearchOverrideKeywordSearchesWhileTheOwnNamesStillMatch() {
    let choice = TitleSearchOverride.Choice(keyword: "斗罗大陆2")
    let base = ["斗罗大陆Ⅱ绝世唐门", "Soul Land 2"]
    #expect(TitleSearchOverride.searchKeyword(base[0], choice: choice) == "斗罗大陆2")
    let names = TitleSearchOverride.names(base, choice: choice)
    #expect(names == base + ["斗罗大陆2"])
    let wanted = SourceTitleMatch.Wanted(names: names, year: 2023, numberedSeasons: true)
    let videos = [Video(id: "1", name: "斗罗大陆2"), Video(id: "2", name: "斗罗大陆Ⅱ绝世唐门"), Video(id: "3", name: "斗破苍穹")]
    let found = SourceTitleMatch.candidates(videos, site: site("a"), wanted: wanted)
    #expect(Set(found.map(\.video.id)) == ["1", "2"])
    // The keyword already one of the names isn't added twice.
    #expect(TitleSearchOverride.names(["斗罗大陆2"], choice: choice) == ["斗罗大陆2"])
}

@Test func titleSearchOverrideSourceIsItsSubscriptionsAndPausesWhenGone() {
    let mine = site("a", from: origin), theirs = site("a", from: other), plain = site("b")
    let chosen = TitleSearchOverride.Choice(source: TitleSearchOverride.Source(mine, origin: origin))
    #expect(TitleSearchOverride.onlySite(chosen, in: [theirs, plain, mine], origin: origin)?.provenance?.origin == origin)
    // Another subscription's source with the same key is not the one chosen: the search stays paused.
    #expect(TitleSearchOverride.onlySite(chosen, in: [theirs, plain], origin: origin) == nil)
    #expect(TitleSearchOverride.sourceMissing(chosen, in: [theirs, plain], origin: origin))
    // A source with no provenance resolves against the merged subscription's own address.
    let unmerged = TitleSearchOverride.Choice(source: TitleSearchOverride.Source(plain, origin: origin))
    #expect(TitleSearchOverride.onlySite(unmerged, in: [plain], origin: origin)?.key == "b")
    #expect(TitleSearchOverride.onlySite(unmerged, in: [plain], origin: other) == nil)
}

@MainActor @Test func titleSearchOverrideHiddenSourceDoesNotSelectAnotherSubscriptionsTwin() throws {
    let hidden = HiddenSources(defaults: try freshDefaults())
    let mine = site("a", from: origin), twin = site("a", from: other)
    let choice = TitleSearchOverride.Choice(source: .init(mine, origin: origin))
    hidden.insert(mine, origin: origin)
    let shown = [mine, twin].filter { !hidden.contains($0, origin: origin) }
    #expect(TitleSearchOverride.sourceMissing(choice, in: shown, origin: origin))
    #expect(!TitleSearchOverride.sourceMissing(nil, in: shown, origin: origin))
}

@Test func titleSearchOverrideContextsChangeAcrossProfilesAndPrivateSessions() throws {
    let mode = Incognito(defaults: try freshDefaults())
    func context(_ id: String) -> TitleSearchOverride.Context { .init(profile: id, privacy: mode) }
    let regular = context("a")
    mode.isOn = true
    let first = context("a")
    #expect(first != regular && first != context("b"))
    mode.isOn = false
    #expect(context("a") == regular)
    mode.isOn = true
    #expect(context("a") != first)
}
