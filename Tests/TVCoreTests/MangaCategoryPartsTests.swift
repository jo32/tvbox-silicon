import Foundation
import Testing
@testable import TVCore

/// A Venera script's category page parts: a "dynamic" part's items come from its `loader` (MangaDex lists its tags that
/// way), with the older {action, keyword, param} targets as well as {page, attributes}; a fixed part keeps its list.
@Suite struct MangaCategoryPartsTests {
    @Test func dynamicPartsListWhatTheirLoaderReturns() async throws {
        let code = """
        class PartsTest extends ComicSource {
            name = "Parts Test"
            key = "partstest"
            version = "1.0.0"
            minAppVersion = "1.0.0"
            url = ""
            tags = {"Action": "id-action", "Romance": "id-romance"}
            category = {
                title: "Parts Test",
                parts: [
                    { name: "Tags", type: "dynamic", loader: () => Object.keys(this.tags).map(tag => ({
                        label: tag, target: { action: "category", keyword: tag, param: this.tags[tag] } })) },
                    { name: "Words", type: "dynamic", loader: () => [{ label: "Cats", target: { page: "search", attributes: { keyword: "tag:cats" } } }] },
                    { name: "Broken", type: "dynamic", loader: () => { throw new Error("no") } },
                    { name: "Fixed", type: "fixed", categories: ["A", "B"], itemType: "category", categoryParams: ["a", "b"] },
                ],
                enableRankingPage: false,
            }
            categoryComics = { load: async (category, param, options, page) => ({ comics: [], maxPage: 1 }) }
        }
        """
        let info = try await MangaRuntime.shared.inspect(code: code)
        let parts = info.categoryParts
        #expect(parts.map(\.name) == ["Tags", "Words", "Broken", "Fixed"])
        #expect(parts[0].categories == ["Action", "Romance"])
        #expect(parts[0].params == ["id-action", "id-romance"])
        #expect(parts[0].itemType == "category")
        #expect(parts[1].categories == ["Cats"])
        #expect(parts[1].itemType == "search")
        #expect(parts[1].params == ["tag:cats"])
        #expect(parts[2].categories.isEmpty)
        #expect(parts[3].categories == ["A", "B"])
        #expect(parts[3].params == ["a", "b"])
    }
}
