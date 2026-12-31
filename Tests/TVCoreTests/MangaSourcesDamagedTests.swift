import Foundation
import Testing
@testable import TVCore

struct MangaSourcesDamagedTests {
    @Test func damagedListsAreSetAsideOnOpen() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mangadamaged-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bad = Data("not json".utf8)
        try bad.write(to: root.appendingPathComponent("sources.json"))
        try bad.write(to: root.appendingPathComponent("repositories.json"))
        // A read-only lookup renames nothing.
        #expect(MangaSources.savedSources(in: root).isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("sources.json").path))
        let sources = MangaSources(root: root)
        #expect(sources.installed.isEmpty)
        #expect(sources.repositories.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.filter { $0.hasPrefix("sources.json.corrupt-") }.count == 1)
        #expect(names.filter { $0.hasPrefix("repositories.json.corrupt-") }.count == 1)
        sources.addRepository(URL(string: "https://example.com/list.json")!)
        let after = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(after.filter { $0.hasPrefix("sources.json.corrupt-") }.count == 1)
    }
}
