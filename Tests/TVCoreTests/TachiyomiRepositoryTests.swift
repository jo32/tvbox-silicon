import Foundation
import Testing
@testable import TVCore

/// A Tachiyomi/Mihon extension repository index, read for its listing: the JAR build
/// installs, an APK-only extension is listed but not installable.
@Suite struct TachiyomiRepositoryTests {
    @Test func readsProtobufIndex() throws {
        // One extension "A" (en, example.com) with an APK and a JAR, gzip-compressed as served.
        let data = try #require(Data(base64Encoded: "H4sIAAAAAAACA+NiCUotyF/F1sHI1crIxegopJRaqpedmJeYkqpXkpickVmZn5upl1pRkppXnJmfp5eap5coZc4lmVFSUlBspa+fWpGYW5CTqpecn6ufqJdYkL1KHodcVmKREauhnoGegZOMEKOjFFNqnpIwFqUAAyN/Q5IAAAA="))
        let extensions = try #require(TachiyomiRepository.extensions(in: data))
        #expect(extensions.count == 1)
        #expect(extensions[0].name == "A")
        #expect(extensions[0].packageName == "eu.kanade.tachiyomi.extension.en.a")
        #expect(extensions[0].packageURL.absoluteString == "https://example.com/a.jar")
        #expect(extensions[0].version == "1.0.0")
        #expect(extensions[0].entry.installable == true)
        #expect(extensions[0].isJar)
        #expect(MangaSources.listedCount(data) == 1)
    }

    @Test func readsJSONIndex() throws {
        let data = Data("""
        {"name":"Repo","extensionList":{"extensions":[
          {"name":"A","packageName":"eu.kanade.tachiyomi.extension.en.a","versionName":"1.0.0",
           "resources":{"apkUrl":"https://example.com/a.apk","jarUrl":"https://example.com/a.jar"},
           "sources":[{"name":"A","language":"en","homeUrl":"https://example.com"}]}]}}
        """.utf8)
        let extensions = try #require(TachiyomiRepository.extensions(in: data))
        #expect(extensions.count == 1)
        #expect(extensions[0].languages == ["en"])
        #expect(extensions[0].home == "https://example.com")
        #expect(extensions[0].sourceNames == ["A"])
        #expect(MangaSources.listedCount(data) == 1)
    }

    @Test func apkOnlyExtensionIsNotInstallable() throws {
        let data = Data("""
        {"name":"Repo","extensionList":{"extensions":[
          {"name":"A","packageName":"eu.kanade.tachiyomi.extension.en.a","versionName":"1.0.0",
           "resources":{"apkUrl":"https://example.com/a.apk"},
           "sources":[{"name":"A","language":"en","homeUrl":"https://example.com"}]}]}}
        """.utf8)
        let extensions = try #require(TachiyomiRepository.extensions(in: data))
        #expect(extensions[0].isJar == false)
        #expect(extensions[0].entry.installable == false)
        #expect(extensions[0].entry.address.absoluteString == "https://example.com/a.apk")
    }

    @Test func rejectsOtherData() {
        #expect(TachiyomiRepository.extensions(in: Data("[]".utf8)) == nil)
        #expect(TachiyomiRepository.extensions(in: Data("not an index".utf8)) == nil)
    }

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
}
