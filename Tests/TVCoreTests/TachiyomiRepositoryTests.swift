import Foundation
import Testing
@testable import TVCore

// A Tachiyomi/Mihon repository index (#10852, #10807): the extension's icon and its one
// source's own name reach the row, and a source that reads in dozens of languages does not
// spell every one of them out in the detail line.

private func index(_ extensions: String) -> Data {
    Data("{\"extensionList\":{\"extensions\":[\(extensions)]}}".utf8)
}

@Test func tachiyomiIndexKeepsTheIconAndTheOneSourcesOwnName() throws {
    let data = index("""
    {"name":"Bilibili Comics","packageName":"eu.kanade.tachiyomi.extension.zh.bilibili",
     "versionName":"1.4.2",
     "resources":{"apkUrl":"https://example.com/bilibili.apk","jarUrl":"https://example.com/bilibili.jar",
                  "iconUrl":"https://example.com/bilibili.png"},
     "sources":[{"name":"哔哩哔哩漫画","language":"zh","homeUrl":"https://manga.bilibili.com"}]}
    """)
    let entry = try #require(TachiyomiRepository.extensions(in: data)?.first?.entry)
    #expect(entry.icon == URL(string: "https://example.com/bilibili.png"))
    #expect(entry.description.hasPrefix("哔哩哔哩漫画"))
    #expect(entry.languages == ["zh"])
}

@Test func tachiyomiIndexCapsTheLanguagesSpelledOut() throws {
    let languages = ["en", "zh", "ja", "ko", "fr", "de", "es", "pt", "ru", "id"]
    let sources = languages.map { "{\"name\":\"Multi (\($0))\",\"language\":\"\($0)\",\"homeUrl\":\"https://example.com\"}" }
        .joined(separator: ",")
    let data = index("""
    {"name":"Multi","packageName":"eu.kanade.tachiyomi.extension.all.multi","versionName":"1.0",
     "resources":{"jarUrl":"https://example.com/multi.jar"},"sources":[\(sources)]}
    """)
    let entry = try #require(TachiyomiRepository.extensions(in: data)?.first?.entry)
    // The filter still reads every language; the row spells out three and counts the rest.
    #expect(entry.languages == languages)
    #expect(entry.description.contains("en, zh, ja +7"))
    #expect(!entry.description.contains("Multi (id)") && !entry.description.contains(", id"))
    #expect(entry.icon == nil)
}

@Test func tachiyomiEntrySavedBeforeTheIconStillReads() throws {
    let saved = Data("""
    {"name":"Old","address":"https://example.com/old.jar","version":"1.0","description":"zh"}
    """.utf8)
    let entry = try JSONDecoder().decode(MangaRepositoryEntry.self, from: saved)
    #expect(entry.icon == nil && entry.languages.isEmpty)
}
