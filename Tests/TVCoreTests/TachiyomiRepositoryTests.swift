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
}
