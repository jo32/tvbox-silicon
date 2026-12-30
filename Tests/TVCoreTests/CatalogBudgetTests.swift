import Foundation
import Testing
@testable import TVCore

@Test func catalogComplexityRejectsDepthAndStructuralWidth() async throws {
    let deep = Data(("{\"list\":" + String(repeating: "[", count: 65) + "0" + String(repeating: "]", count: 65) + "}").utf8)
    await #expect(throws: (any Error).self) { _ = try await CatalogResponseParser.decode(deep) }
    let wide = Data(("{\"list\":[" + Array(repeating: "0", count: CatalogResponseParser.maximumElements + 1).joined(separator: ",") + "]}").utf8)
    await #expect(throws: (any Error).self) { _ = try await CatalogResponseParser.decode(wide) }
}
@Test func searchPayloadIncludesLongMetadataAndPreservesExistingBudget() {
    let site = Site(key: "one", name: "one", type: 1, api: "https://one.invalid", raw: [:])
    func result(_ synopsis: String) -> SearchSourceResult {
        SearchSourceResult(site: site, page: CatalogPage(json: ["list": .array([.object([
            "vod_id": .string("a"), "vod_name": .string("title"), "vod_content": .string(synopsis)
        ])])], origin: URL(string: "https://one.invalid")!), error: nil)
    }
    let first = result("small"), oversized = result(String(repeating: "x", count: 4096))
    var budget = SearchPayloadBudget(maximumBytes: 3000, maximumItems: 10)
    let accepted = budget.reserve(SearchPayloadBudget.cost(first))
    #expect(accepted)
    let before = budget.used
    let rejected = budget.reserve(SearchPayloadBudget.cost(oversized))
    #expect(!rejected)
    #expect(budget.used == before)
}
@MainActor @Test func rejectedSearchResultDoesNotDiscardExistingCards() throws {
    let site = Site(key: "one", name: "one", type: 1, api: "https://one.invalid", raw: [:])
    let model = SearchModel()
    let page = CatalogPage(json: ["list": .array([.object(["vod_id": .string("small"), "vod_name": .string("existing")])])], origin: URL(string: "https://one.invalid")!)
    model.record(SearchSourceResult(site: site, page: page, error: nil))
    let huge = CatalogPage(json: ["list": .array([.object(["vod_id": .string("large"), "vod_content": .string(String(repeating: "x", count: SearchPayloadBudget().maximumBytes + (1 << 20)))])])], origin: URL(string: "https://one.invalid")!)
    let rejected = try #require(model.retain(SearchSourceResult(site: site, page: huge, error: nil)))
    #expect(rejected.error != nil)
    #expect(rejected.page == nil)
    #expect(model.results.first?.page?.videos.first?.id == "small")
}
@Test func validLargeCatalogStillDecodesAndMalformedJSONIsRejected() async throws {
    let data = Data(("{\"list\":[" + Array(repeating: "0", count: 20_000).joined(separator: ",") + "]}").utf8)
    #expect(try await CatalogResponseParser.decode(data)["list"]?.array?.count == 20_000)
    await #expect(throws: (any Error).self) { _ = try await CatalogResponseParser.decode(Data("{\"list\":[1,}".utf8)) }
}
@Test func unicodeJSONEncodingsCannotHideStructuralDepth() async throws {
    // The low byte of U+0122 is 0x22, which must not act as a structural quote in a UTF-16 scan.
    let deep = "{\"Ģ\":" + String(repeating: "[", count: 80) + "0" + String(repeating: "]", count: 80) + "}"
    for encoding in [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian, .utf32, .utf32LittleEndian, .utf32BigEndian] {
        let data = try #require(deep.data(using: encoding))
        await #expect(throws: (any Error).self) { _ = try await CatalogResponseParser.decode(data) }
    }
}
