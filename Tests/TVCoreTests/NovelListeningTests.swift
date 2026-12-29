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
