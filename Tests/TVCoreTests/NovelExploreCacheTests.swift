import Foundation
import Testing
@testable import TVCore

@Test func novelExploreCacheFollowsTheSourceAndStaysSmall() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "explore-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let cache = NovelExploreCache(folder: folder)
    let books = [NovelBook(sourceKey: "s", url: "u", name: "n")]
    #expect(cache.read("list", revision: "1", as: [NovelBook].self) == nil)
    cache.write(books, "list", revision: "1")
    #expect(cache.read("list", revision: "1", as: [NovelBook].self) == books)
    // An updated source starts over.
    #expect(cache.read("list", revision: "2", as: [NovelBook].self) == nil)
    for index in 0...NovelExploreCache.limit { cache.write(books, "list \(index)", revision: "1") }
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(files.count <= NovelExploreCache.limit)
    #expect(cache.read("list \(NovelExploreCache.limit)", revision: "1", as: [NovelBook].self) == books)
}
