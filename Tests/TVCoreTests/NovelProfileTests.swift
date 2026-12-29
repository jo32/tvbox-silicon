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
