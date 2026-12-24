import Foundation
import Testing
@testable import TVCore

@Test @MainActor func mangaGridDoesNotKeepMixedCaseLoopbackAddresses() {
    let cache = MangaGridKept()
    let id = "example|page", request = UUID()
    cache.begin(id, request: request)
    let regular = MangaComic(id: "sample", sourceKey: "example", title: "Sample",
                             cover: "https://example.invalid/example.png")
    let routedID = MangaComic(id: "http://LOCALHOST:4321/example", sourceKey: "example", title: "Sample")
    let routedCover = MangaComic(id: "sample", sourceKey: "example", title: "Sample",
                                 cover: "http://LocalHost:4321/example.png")
    let ordinary = MangaComic(id: "https://LOCALHOST.example.invalid/sample", sourceKey: "example", title: "Sample",
                              cover: "https://example.invalid/path/http://LOCALHOST:4321/example.png")
    cache.keep(.init(comics: [ordinary], shelves: []), for: id, request: request)
    #expect(cache.state(for: id)?.comics == [ordinary])
    let states: [MangaGridKept.State] = [
        .init(comics: [routedID], shelves: []),
        .init(comics: [routedCover], shelves: []),
        .init(comics: [regular], next: .token("http://LOCALHOST:4321/next"), finished: false, shelves: []),
        .init(shelves: [MangaShelf(title: "Sample", comics: [routedCover])])
    ]
    for state in states {
        cache.keep(.init(comics: [regular], shelves: []), for: id, request: request)
        #expect(cache.state(for: id)?.comics == [regular])
        cache.keep(state, for: id, request: request)
        #expect(cache.state(for: id) == nil)
    }
}
