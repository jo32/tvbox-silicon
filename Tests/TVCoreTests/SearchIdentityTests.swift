import Foundation
import Testing
@testable import TVCore

@MainActor @Test func eligibleSearchUsesFirstEligibleSourceForEachIdentity() {
    let first = Site(key: "same", name: "first", type: 1, api: "https://one.invalid", raw: [:])
    let duplicate = Site(key: "same", name: "second", type: 1, api: "https://two.invalid", raw: [:])
    let namespaced = Site(key: "other:same", name: "other subscription", type: 1, api: "https://three.invalid", raw: [:])
    let result = SearchModel.eligible([first, duplicate, namespaced], jarURL: nil, excluding: { _ in false })
    #expect(result.map(\.name) == ["first", "other subscription"])
    let filtered = SearchModel.eligible([first, duplicate], jarURL: nil, excluding: { $0.name == "first" })
    #expect(filtered.map(\.name) == ["second"])
}

@MainActor @Test func duplicateVideosKeepFirstCardInSourceOrder() {
    let site = Site(key: "one", name: "one", type: 1, api: "https://one.invalid", raw: [:])
    let model = SearchModel()
    let page = CatalogPage(json: ["list": .array([
        .object(["vod_id": .string("a"), "vod_name": .string("first")]),
        .object(["vod_id": .string("a"), "vod_name": .string("duplicate")]),
        .object(["vod_id": .string("b"), "vod_name": .string("last")])
    ])], origin: URL(string: "https://one.invalid")!)
    model.results = [SearchSourceResult(site: site, page: page, error: nil)]
    #expect(model.videos(for: site.id).map(\.name) == ["first", "last"])
}

/// With "search only the chosen source" on and that source paused for failing, the choice was
/// dropped because it was not among the unpaused sources, and the search asked every source
/// instead. The choice now survives while the source is in the subscription at all.
@MainActor @Test func aPausedChosenSourceStaysChosenAndAsksNothingElse() throws {
    let chosen = Site(key: "chosen", name: "Chosen", type: 1, api: "https://chosen.invalid", raw: [:])
    let other = Site(key: "other", name: "Other", type: 1, api: "https://other.invalid", raw: [:])
    // `eligible` holds both; only `other` is unpaused, as `search` splits them.
    #expect(SearchModel.selection(chosen.id, eligible: [chosen, other]) == chosen.id)
    #expect(SearchModel.selection("gone", eligible: [chosen, other]) == nil)
    #expect(SearchModel.selection(nil, eligible: [chosen, other]) == nil)

    let suite = "search.restricted." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: SearchModel.restrictsKey)
    // The paused chosen source is not among the sites to ask, and nothing else is asked either.
    #expect(SearchModel.restricted([other], to: chosen.id, defaults: defaults).isEmpty)
    #expect(SearchModel.restricted([chosen, other], to: chosen.id, defaults: defaults).map(\.id) == [chosen.id])
    // No choice (the source left the subscription) still leaves every source in, as before.
    #expect(SearchModel.restricted([other], to: nil, defaults: defaults).map(\.id) == [other.id])
    defaults.set(false, forKey: SearchModel.restrictsKey)
    #expect(SearchModel.restricted([chosen, other], to: chosen.id, defaults: defaults).count == 2)
}
