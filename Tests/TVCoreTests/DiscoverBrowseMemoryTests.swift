import Foundation
import Testing
@testable import TVCore

// Discover's genre, studio and network pages open on the sort the last one was left on (#7629): per profile, nothing
// new in Incognito, Popularity keeps nothing, and a value this version doesn't offer is passed over without being removed.

private func freshDefaults() throws -> UserDefaults {
    let name = "discover-browse-memory-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func freshIncognito(on: Bool = false) throws -> Incognito {
    let incognito = Incognito(defaults: try freshDefaults())
    incognito.isOn = on
    return incognito
}

@Test func discoverBrowseOpensOnPopularityUntilASortIsPicked() throws {
    let defaults = try freshDefaults()
    #expect(DiscoverBrowseMemory.sort(in: defaults) == "popularity.desc")
    #expect(DiscoverBrowseMemory.standard == "popularity.desc")
    #expect(defaults.object(forKey: DiscoverBrowseMemory.key) == nil)
}

@Test func discoverBrowseKeepsEverySortItOffers() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito()
    for sort in DiscoverBrowseMemory.sorts.map(\.value) where sort != DiscoverBrowseMemory.standard {
        DiscoverBrowseMemory.save(sort, in: defaults, incognito: incognito)
        #expect(DiscoverBrowseMemory.sort(in: defaults) == sort)
    }
    // The next pick replaces the last.
    DiscoverBrowseMemory.save("vote_average.desc", in: defaults, incognito: incognito)
    DiscoverBrowseMemory.save("date.desc", in: defaults, incognito: incognito)
    #expect(DiscoverBrowseMemory.sort(in: defaults) == "date.desc")
}

@Test func discoverBrowseBackOnPopularityKeepsNothing() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito()
    DiscoverBrowseMemory.save("vote_count.desc", in: defaults, incognito: incognito)
    #expect(defaults.string(forKey: DiscoverBrowseMemory.key) == "vote_count.desc")
    DiscoverBrowseMemory.save("popularity.desc", in: defaults, incognito: incognito)
    #expect(defaults.object(forKey: DiscoverBrowseMemory.key) == nil)
    #expect(DiscoverBrowseMemory.sort(in: defaults) == "popularity.desc")
}

@Test func discoverBrowseIncognitoKeepsNothingNewAndLeavesTheKeptSort() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito(on: true)
    DiscoverBrowseMemory.save("vote_average.desc", in: defaults, incognito: incognito)
    #expect(defaults.object(forKey: DiscoverBrowseMemory.key) == nil)
    // A sort kept before Incognito still comes back, and neither another pick nor Popularity changes it there.
    incognito.isOn = false
    DiscoverBrowseMemory.save("date.asc", in: defaults, incognito: incognito)
    incognito.isOn = true
    DiscoverBrowseMemory.save("vote_count.desc", in: defaults, incognito: incognito)
    DiscoverBrowseMemory.save("popularity.desc", in: defaults, incognito: incognito)
    #expect(DiscoverBrowseMemory.sort(in: defaults) == "date.asc")
}

@Test func discoverBrowseSortsArePerProfile() throws {
    let first = try freshDefaults(), second = try freshDefaults(), incognito = try freshIncognito()
    DiscoverBrowseMemory.save("vote_average.desc", in: first, incognito: incognito)
    #expect(DiscoverBrowseMemory.sort(in: first) == "vote_average.desc")
    #expect(DiscoverBrowseMemory.sort(in: second) == "popularity.desc")
}

@Test func discoverBrowseUnknownSortsArePassedOverNotRemoved() throws {
    let defaults = try freshDefaults(), incognito = try freshIncognito()
    // A sort the pages don't offer is never written.
    DiscoverBrowseMemory.save("revenue.desc", in: defaults, incognito: incognito)
    DiscoverBrowseMemory.save("", in: defaults, incognito: incognito)
    #expect(defaults.object(forKey: DiscoverBrowseMemory.key) == nil)
    // One another version kept, or a damaged value, opens on Popularity and stays until the next pick replaces it.
    defaults.set("first_air_date.desc", forKey: DiscoverBrowseMemory.key)
    #expect(DiscoverBrowseMemory.sort(in: defaults) == "popularity.desc")
    #expect(defaults.string(forKey: DiscoverBrowseMemory.key) == "first_air_date.desc")
    defaults.set(42, forKey: DiscoverBrowseMemory.key)
    #expect(DiscoverBrowseMemory.sort(in: defaults) == "popularity.desc")
    DiscoverBrowseMemory.save("date.desc", in: defaults, incognito: incognito)
    #expect(DiscoverBrowseMemory.sort(in: defaults) == "date.desc")
}

@Test func discoverBrowseSortsAreDistinctAndStartWithPopularity() {
    let values = DiscoverBrowseMemory.sorts.map(\.value)
    #expect(values.first == DiscoverBrowseMemory.standard)
    #expect(Set(values).count == values.count)
    #expect(values == ["popularity.desc", "vote_average.desc", "vote_count.desc", "date.desc", "date.asc"])
    #expect(DiscoverBrowseMemory.offers("date.asc") && !DiscoverBrowseMemory.offers("popularity.asc"))
}
