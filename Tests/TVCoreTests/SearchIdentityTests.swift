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
