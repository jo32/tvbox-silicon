import Foundation
import Testing
@testable import TVCore

// The catalog search keeps its filters for the next search (#6173): per profile, nothing new in Incognito, and what
// can't be read is passed over without being removed.

private func freshDefaults() throws -> UserDefaults {
    let name = "discover-search-memory-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func freshIncognito(on: Bool = false) throws -> Incognito {
    let incognito = Incognito(defaults: try freshDefaults())
    incognito.isOn = on
    return incognito
}

private func everyField() -> TMDBCatalog.Filter {
    var filter = TMDBCatalog.Filter()
    filter.kind = .tv
    filter.genres = [18, 9648, 80]
    filter.matchAllGenres = true
    filter.sort = "vote_average.desc"
    filter.from = "2015"
    filter.to = "2024"
    filter.originalLanguage = "ko"
    filter.region = "KR"
    filter.company = "213"
    filter.rating = 7
    filter.votes = 200
    filter.minRuntime = "30"
    filter.maxRuntime = "70"
    filter.keywords = [TMDBCatalog.Keyword(id: 10714, name: "serial killer"), TMDBCatalog.Keyword(id: 9663, name: "sequel")]
    return filter
}

@Test func discoverSearchFiltersComeBackWithEveryField() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito()
    #expect(DiscoverSearchMemory.filter(in: defaults) == nil)
    let filter = everyField()
    DiscoverSearchMemory.save(filter, in: defaults, incognito: incognito)
    #expect(DiscoverSearchMemory.filter(in: defaults) == filter)
    // The next change replaces it; the request it makes is the same as before it was kept.
    var next = filter
    next.genres = [16]; next.keywords = []
    DiscoverSearchMemory.save(next, in: defaults, incognito: incognito)
    let back = try #require(DiscoverSearchMemory.filter(in: defaults))
    #expect(back == next && back.parameters == next.parameters)
    // Filters with nothing chosen yet are still filters: the search opens filtered, as it was left.
    DiscoverSearchMemory.save(TMDBCatalog.Filter(), in: defaults, incognito: incognito)
    #expect(DiscoverSearchMemory.filter(in: defaults) == TMDBCatalog.Filter())
}

@Test func discoverSearchFiltersResetForgetsOnlyThem() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito()
    defaults.set(["黑暗荣耀"], forKey: "discover.search.keywords")
    defaults.set(Data("[]".utf8), forKey: "discover.search.opened")
    DiscoverSearchMemory.save(everyField(), in: defaults, incognito: incognito)
    // Reset Filters (and the type chip's Any) set the filters to nil.
    DiscoverSearchMemory.save(nil, in: defaults, incognito: incognito)
    #expect(defaults.object(forKey: DiscoverSearchMemory.key) == nil)
    #expect(DiscoverSearchMemory.filter(in: defaults) == nil)
    DiscoverSearchMemory.save(everyField(), in: defaults, incognito: incognito)
    DiscoverSearchMemory.forget(in: defaults)
    #expect(DiscoverSearchMemory.filter(in: defaults) == nil)
    // The search history and the titles opened from it stay.
    #expect(defaults.stringArray(forKey: "discover.search.keywords") == ["黑暗荣耀"])
    #expect(defaults.data(forKey: "discover.search.opened") == Data("[]".utf8))
}

@Test @MainActor func discoverSearchFiltersStayWithTheirProfile() throws {
    let name = "discover-search-memory-profiles-" + UUID().uuidString
    let main = try #require(UserDefaults(suiteName: name))
    let root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    let profiles = Profiles(defaults: main, root: root, suitePrefix: name + ".")
    let kid = profiles.add(named: "Kid")
    defer {
        profiles.defaults(for: kid).removePersistentDomain(forName: name + "." + kid.id)
        main.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: root)
    }
    let incognito = try freshIncognito()
    var cartoons = TMDBCatalog.Filter()
    cartoons.genres = [16]
    DiscoverSearchMemory.save(cartoons, in: profiles.defaults(for: kid), incognito: incognito)
    #expect(DiscoverSearchMemory.filter(in: profiles.defaults(for: kid)) == cartoons)
    #expect(DiscoverSearchMemory.filter(in: profiles.defaults(for: .main)) == nil)
    // The main profile's own filters and reset leave the other profile's alone.
    let dramas = everyField()
    DiscoverSearchMemory.save(dramas, in: profiles.defaults(for: .main), incognito: incognito)
    #expect(DiscoverSearchMemory.filter(in: profiles.defaults(for: kid)) == cartoons)
    DiscoverSearchMemory.save(nil, in: profiles.defaults(for: .main), incognito: incognito)
    #expect(DiscoverSearchMemory.filter(in: profiles.defaults(for: kid)) == cartoons)
    #expect(DiscoverSearchMemory.filter(in: profiles.defaults(for: .main)) == nil)
}

@Test func discoverSearchFiltersKeepNothingNewInIncognito() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito(on: true)
    // Nothing is written while it is on.
    DiscoverSearchMemory.save(everyField(), in: defaults, incognito: incognito)
    #expect(defaults.object(forKey: DiscoverSearchMemory.key) == nil)
    // Filters kept before still come back, as the search history still shows, and aren't changed.
    incognito.isOn = false
    var kept = TMDBCatalog.Filter()
    kept.kind = .tv; kept.region = "JP"
    DiscoverSearchMemory.save(kept, in: defaults, incognito: incognito)
    let written = defaults.data(forKey: DiscoverSearchMemory.key)
    incognito.isOn = true
    DiscoverSearchMemory.save(everyField(), in: defaults, incognito: incognito)
    #expect(defaults.data(forKey: DiscoverSearchMemory.key) == written)
    #expect(DiscoverSearchMemory.filter(in: defaults) == kept)
    // A reset still forgets, as clearing the search history does.
    DiscoverSearchMemory.save(nil, in: defaults, incognito: incognito)
    #expect(DiscoverSearchMemory.filter(in: defaults) == nil)
}

@Test func discoverSearchFiltersThatMakeNoSearchAreNeitherKeptNorRestored() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito()
    var good = TMDBCatalog.Filter()
    good.from = "2010"
    DiscoverSearchMemory.save(good, in: defaults, incognito: incognito)
    // A year still being typed, or a range the wrong way round, leaves the last good filters kept.
    var typing = good
    typing.to = "20"
    DiscoverSearchMemory.save(typing, in: defaults, incognito: incognito)
    #expect(DiscoverSearchMemory.filter(in: defaults) == good)
    // One written that way some other way isn't restored, and isn't removed.
    var backwards = TMDBCatalog.Filter()
    backwards.from = "2024"; backwards.to = "2001"
    let data = try JSONEncoder().encode(backwards)
    defaults.set(data, forKey: DiscoverSearchMemory.key)
    #expect(DiscoverSearchMemory.filter(in: defaults) == nil)
    #expect(defaults.data(forKey: DiscoverSearchMemory.key) == data)
}

@Test func discoverSearchFiltersThatCantBeReadArePassedOver() throws {
    let defaults = try freshDefaults()
    for damaged in [Data("not json".utf8), Data("[1,2]".utf8), Data(), "a string", 42] as [Any] {
        defaults.set(damaged, forKey: DiscoverSearchMemory.key)
        #expect(DiscoverSearchMemory.filter(in: defaults) == nil)
        // Left as it was: nothing of the viewer's is thrown away by reading it.
        #expect(defaults.object(forKey: DiscoverSearchMemory.key) != nil)
    }
}

@Test func discoverSearchFiltersFromAnotherVersionComeBackWithWhatTheyHave() throws {
    let defaults = try freshDefaults()
    // Fewer fields than today's, one this version doesn't know, and one of a type it can't read.
    let other = #"{"kind":"tv","genres":[35,18],"region":"TW","mood":"cosy","rating":"high"}"#
    defaults.set(Data(other.utf8), forKey: DiscoverSearchMemory.key)
    let back = try #require(DiscoverSearchMemory.filter(in: defaults))
    var expected = TMDBCatalog.Filter()
    expected.kind = .tv; expected.genres = [35, 18]; expected.region = "TW"
    #expect(back == expected)
    // A kind this version doesn't know falls back to the default kind rather than losing the rest.
    defaults.set(Data(#"{"kind":"anime","region":"JP"}"#.utf8), forKey: DiscoverSearchMemory.key)
    let unknown = try #require(DiscoverSearchMemory.filter(in: defaults))
    #expect(unknown.kind == TMDBCatalog.Filter().kind && unknown.region == "JP")
}
