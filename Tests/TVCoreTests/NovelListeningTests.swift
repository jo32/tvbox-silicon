import Foundation
import Testing
@testable import TVCore

/// Legado audio sources (听书, #1130): read as sources, kept apart from the text of the same title, queued for the music
/// player, and their chapters' sounds found by the engine. No network: pages are `data:` addresses.
@Test func legadoAudioSourcesAreRead() throws {
    #expect(try #require(NovelSource(object: ["bookSourceUrl": "https://a.example", "bookSourceType": 1])).isAudio)
    #expect(try #require(NovelSource(object: ["bookSourceUrl": "https://b.example", "bookSourceType": "1"])).isAudio)
    #expect(try !#require(NovelSource(object: ["bookSourceUrl": "https://t.example", "bookSourceType": 0])).isAudio)
    #expect(try !#require(NovelSource(object: ["bookSourceUrl": "https://u.example"])).isAudio)
    // Image and file sources still aren't.
    #expect(NovelSource(object: ["bookSourceUrl": "https://i.example", "bookSourceType": 2]) == nil)
    #expect(NovelSource(object: ["bookSourceUrl": "https://f.example", "bookSourceType": "3"]) == nil)
}

/// The Audiobooks page's search asks the searchable audio sources alone (#11219): a searchable-only
/// audio source counts, a browsable-only one and a searchable book source do not.
@Test func audioSearchableSourcesAreTheSearchableAudioOnes() throws {
    func source(_ key: String, _ type: Int, search: Bool, explore: Bool) throws -> NovelSource {
        var object: [String: Any] = ["bookSourceUrl": key, "bookSourceType": type]
        if search { object["searchUrl"] = "https://a.example/search" }
        if explore { object["exploreUrl"] = "https://a.example/explore" }
        return try #require(NovelSource(object: object))
    }
    let sources = try [
        source("https://search-audio.example", 1, search: true, explore: false),
        source("https://browse-audio.example", 1, search: false, explore: true),
        source("https://search-book.example", 0, search: true, explore: true),
    ]
    #expect(NovelSource.audioSearchable(sources).map(\.key) == ["https://search-audio.example"])
    #expect(NovelSource.audioExplorable(sources).map(\.key) == ["https://browse-audio.example"])
}

/// A JSON item handed to a script reads as a Java map, as in Legado: `String(result)` is `{id=7, ...}` (Missevan's sources).
@Test func legadoScriptsSeeJsonItemsAsJavaMaps() async throws {
    prepareNovelListeningTests()
    let list = #"{"info":{"Datas":[{"id":7,"name":"北派盗墓笔记","catalog_name":"有声"},{"id":8,"name":"单曲"}]}}"#
    let key = "https://maps-\(UUID().uuidString.prefix(8).lowercased()).example"
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": key, "bookSourceName": "Maps", "bookSourceType": 1,
        "searchUrl": "data:application/json;base64," + Data(list.utf8).base64EncodedString(),
        "ruleSearch": [
            "bookList": "$.info.Datas[*]", "name": "$.name",
            "bookUrl": #"<js>var id = String(result).match(/id=(\d+)/)[1]; String(result).match(/catalog_name/) ? 'https://x.example/drama?id=' + id : 'https://x.example/sound?id=' + id</js>"#,
        ],
    ]))
    let books = try await NovelRuntime.shared.search(source, keyword: "盗墓", page: 1)
    #expect(books.map(\.url) == ["https://x.example/drama?id=7", "https://x.example/sound?id=8"])
    #expect(books.allSatisfy { $0.isAudio })
}

/// Set once however many tests ask at the same time: they run in parallel, and two of them setting it crashed the run.
private let novelListeningRoot: Void = {
    if NovelRuntime.profilesRoot == nil {
        NovelRuntime.profilesRoot = FileManager.default.temporaryDirectory.appendingPathComponent("novel-listening-tests-\(UUID().uuidString)")
    }
}()
private func prepareNovelListeningTests() { novelListeningRoot }

/// A site that lists its newest chapter first still plays in the story's order (#10969); a list in order stays.
@Test func listeningQueueFollowsTheStory() throws {
    let book = NovelBook(sourceKey: "a", url: "https://a.example/book", name: "X")
    func titles(_ names: [String], from index: Int) -> (all: [String], start: String) {
        let chapters = names.enumerated().map { NovelChapter(index: $0.offset, title: $0.element, url: "https://a.example/\($0.offset)") }
        let queue = NovelListening.queue(book: book, chapters: chapters, from: index)
        let shown = queue.tracks.compactMap { $0.source.flatMap(NovelListening.item)?.chapter.title }
        return (shown, shown[queue.index])
    }
    let story = ["序", "《X》第001-005集", "《X》第006-010集", "《X》第011-015集", "《X》第016-020集"]
    let newest = titles(story.reversed(), from: 1)
    #expect(newest.all == story)
    #expect(newest.start == "《X》第011-015集")
    #expect(titles(story, from: 1).all == story)
}
