import Foundation
import Testing
@testable import TVCore

/// A comic source list keeps the name it was added with (#3501), and the bare-address file older
/// builds wrote still reads.
struct MangaRepositoryNameTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "mangarepo-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func theOldBareAddressFileStillReads() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // repositories.json as older builds wrote it: bare addresses, no names.
        try Data(#"["https://example.com/comics/index.json","https://cdn.example.com/list.json"]"#.utf8)
            .write(to: root.appendingPathComponent("repositories.json"))
        let sources = MangaSources(root: root)
        #expect(sources.repositories.map(\.absoluteString) ==
                ["https://example.com/comics/index.json", "https://cdn.example.com/list.json"])
        #expect(sources.namedRepositories.allSatisfy { $0.name == nil })
    }

    @Test func lateRepositoryImportCannotWriteToAnotherProfile() {
        let first = folder(), second = folder()
        defer { for root in [first, second] { try? FileManager.default.removeItem(at: root) } }
        let sources = MangaSources(root: first)
        let profile = sources.root
        sources.open(root: second)
        #expect(!sources.addRepository(MangaSources.veneraRepository, profile: profile))
        #expect(sources.repositories.isEmpty)
        #expect(MangaSources(root: second).repositories.isEmpty)
    }

    /// Lists on one host are told apart by repository and file, as subscriptions are (#11528), not
    /// all named for the host they share.
    @Test func unnamedListsOnOneHostAreToldApart() {
        let one = URL(string: "https://raw.githubusercontent.com/alice/comics/main/index.json")!
        let two = URL(string: "https://raw.githubusercontent.com/bob/comics/main/index.json")!
        #expect(MangaSources.title(of: one) == "alice/comics · index.json")
        #expect(MangaSources.title(of: two) == "bob/comics · index.json")
        #expect(MangaSources.title(of: URL(string: "https://example.com/comics/index.json")!) == "example.com · index.json")
    }
}
