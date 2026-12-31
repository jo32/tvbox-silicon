import Foundation
import Testing
@testable import TVCore

/// Each profile keeps its own bookshelf (#7599).
private func shelfFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "novelprofiles-\(UUID().uuidString)", directoryHint: .isDirectory)
}

@Test @MainActor func otherProfilesKeepTheirBookshelfInTheirOwnFolder() throws {
    let name = "novelprofiles-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    let root = shelfFolder()
    defer {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: root)
    }
    let profiles = Profiles(defaults: defaults, root: root, suitePrefix: name + ".")
    #expect(profiles.novelStorage(for: .main).root == NovelLibrary.root)
    let kid = profiles.add(named: "Kid")
    let folder = try #require(profiles.folder(for: kid))
    #expect(profiles.novelStorage(for: kid) == .profile(folder: folder))
}

@Test func savedTextStaysWhileAnotherShelfHasTheBook() {
    let unused = NovelProfileStorage.unused([syncBook(1).book, syncBook(2).book], kept: [syncBook(1, chapter: 2)])
    #expect(unused.map(\.id) == [syncBook(2).book.id])
}

/// A shelf file this build can't decode is set aside under a `.corrupt-` name, not read
/// as an empty shelf that the next save then writes over the only copy.
@Test func damagedShelfIsSetAsideInsteadOfOverwritten() throws {
    let root = shelfFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = NovelProfileStorage(root: root)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let damaged = Data("[{\"book\":".utf8)
    try damaged.write(to: root.appendingPathComponent("shelf.json"))

    #expect(storage.shelf().isEmpty)
    let kept = try FileManager.default.contentsOfDirectory(atPath: root.path)
        .filter { $0.hasPrefix("shelf.json.corrupt-") }
    #expect(kept.count == 1)
    #expect(try Data(contentsOf: root.appendingPathComponent(try #require(kept.first))) == damaged)

    // Saving the new (empty) shelf leaves the set-aside copy where it is.
    storage.save(shelf: [])
    #expect(storage.shelf().isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path)
        .filter { $0.hasPrefix("shelf.json.corrupt-") }.count == 1)
}
