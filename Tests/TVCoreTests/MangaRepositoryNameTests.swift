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

    @Test func theNameGivenAtImportIsKept() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(URL(string: "https://example.com/comics/index.json"))
        let sources = MangaSources(root: root)
        sources.addRepository(url, name: "  我的漫画源  ")
        #expect(sources.repositoryName(url) == "我的漫画源")
        // Added again without a name, it keeps the one it has; with another, it takes that.
        sources.addRepository(url)
        #expect(sources.repositoryName(url) == "我的漫画源")
        sources.addRepository(url, name: "Renamed")
        #expect(sources.repositoryName(url) == "Renamed")
        #expect(sources.repositories == [url])
        // And it survives a relaunch: the file now carries the name beside the address.
        #expect(MangaSources(root: root).repositoryName(url) == "Renamed")
    }

    @Test func aNamelessRepositoryStaysABareAddressOnDisk() throws {
        let url = try #require(URL(string: "https://example.com/comics/index.json"))
        let bare = try JSONEncoder().encode([MangaRepository(address: url)])
        #expect(String(decoding: bare, as: UTF8.self) == #"["https:\/\/example.com\/comics\/index.json"]"#)
        let named = try JSONEncoder().encode([MangaRepository(address: url, name: "Mine")])
        let read = try JSONDecoder().decode([MangaRepository].self, from: named)
        #expect(read == [MangaRepository(address: url, name: "Mine")])
    }

    @Test func syncCarriesTheNameAndOldPlacesStillRead() throws {
        let old = try JSONDecoder().decode(SyncedMangaRepository.self, from: Data("2".utf8))
        #expect(old == SyncedMangaRepository(name: nil, rank: 2))
        // Without a name it still goes up as the bare place older builds read.
        #expect(String(decoding: try JSONEncoder().encode(SyncedMangaRepository(name: nil, rank: 3)), as: UTF8.self) == "3")
        let named = try JSONEncoder().encode(SyncedMangaRepository(name: "Mine", rank: 1))
        #expect(try JSONDecoder().decode(SyncedMangaRepository.self, from: named) == SyncedMangaRepository(name: "Mine", rank: 1))
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(URL(string: "https://example.com/comics/index.json"))
        let sources = MangaSources(root: root)
        sources.addRepository(url, name: "Mine")
        #expect(sources.syncRepositories[url.absoluteString] == SyncedMangaRepository(name: "Mine", rank: 0))
    }
}
