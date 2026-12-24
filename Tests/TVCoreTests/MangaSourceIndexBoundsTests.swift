import Foundation
import Testing
@testable import TVCore

struct MangaSourceIndexBoundsTests {
    @Test func versionComparisonUsesNumericComponentsAndTrailingZeros() {
        #expect(MangaSources.compare("1.10.0", "1.9.9") == .orderedDescending)
        #expect(MangaSources.compare("1.9.9", "1.10.0") == .orderedAscending)
        #expect(MangaSources.compare("2", "2.0.0") == .orderedSame)
        #expect(MangaSources.compare("2.0.1", "2") == .orderedDescending)
        #expect(MangaSources.compare("1.0", "2") == .orderedAscending)
    }

    @Test func repositoryIndexRecognitionRequiresAtLeastHalfScriptEntries() {
        let script = #"{"key":"fixture","filename":"source.js"}"#
        let other = #"{"name":"not a source"}"#
        #expect(MangaSources.listedCount(Data("[\(script),\(other)]".utf8)) == 2)
        #expect(MangaSources.listedCount(Data("[\(script),\(other),\(other)]".utf8)) == nil)
        #expect(MangaSources.listedCount(Data(#"[{"fileName":"missing-key.js"}]"#.utf8)) == nil)
        #expect(MangaSources.listedCount(Data("[]".utf8)) == nil)
        #expect(MangaSources.listedCount(Data("not JSON".utf8)) == nil)
    }

    @Test func oldRepositoryEntriesDecodeWithCompatibilityDefaults() throws {
        let legacy = Data(#"{"name":"Fixture","address":"https://example.invalid/source.js","version":"1","description":""}"#.utf8)
        let entry = try JSONDecoder().decode(MangaRepositoryEntry.self, from: legacy)
        #expect(entry.installable)
        #expect(entry.languages.isEmpty)
        #expect(entry.id == "https://example.invalid/source.js")
        let current = MangaRepositoryEntry(name: "Fixture", key: "fixture", address: entry.address,
                                           version: "1", description: "", installable: false, languages: ["en", "ja"])
        let roundTrip = try JSONDecoder().decode(MangaRepositoryEntry.self, from: JSONEncoder().encode(current))
        #expect(roundTrip == current)
        #expect(roundTrip.id == "fixture")
    }
}
