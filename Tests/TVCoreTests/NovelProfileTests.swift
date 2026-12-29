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

@Test func eachBookshelfKeepsItsOwnBooks() {
    let root = shelfFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let one = NovelProfileStorage.profile(folder: root.appending(path: "one"))
    let two = NovelProfileStorage.profile(folder: root.appending(path: "two"))
    #expect(one.shelf().isEmpty)
    one.save(shelf: [syncBook(1, chapter: 7)])
    #expect(two.shelf().isEmpty)
    two.save(shelf: [syncBook(1, chapter: 3)])
    #expect(one.shelf().map(\.chapterIndex) == [7] && two.shelf().map(\.chapterIndex) == [3])
}

@Test func aBookshelfThatIsNotOpenTakesInABackup() {
    let root = shelfFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = NovelProfileStorage(root: root)
    storage.save(shelf: [syncBook(1)])
    #expect(storage.restore([syncBook(2)], mode: .merge).isEmpty)
    #expect(Set(storage.shelf().map(\.id)) == [syncBook(1).id, syncBook(2).id])
    #expect(storage.restore([syncBook(2)], mode: .replace).map(\.id) == [syncBook(1).id])
    #expect(storage.shelf().map(\.id) == [syncBook(2).id])
}

@Test func savedTextStaysWhileAnotherShelfHasTheBook() {
    let unused = NovelProfileStorage.unused([syncBook(1).book, syncBook(2).book], kept: [syncBook(1, chapter: 2)])
    #expect(unused.map(\.id) == [syncBook(2).book.id])
}

@Test func aBackupCarriesEachOtherProfilesBookshelf() throws {
    var document = BackupDocument(created: Date(timeIntervalSince1970: 1_800_000_000), device: "Test", appVersion: "1")
    document.bookShelf = BackupShelves.books([syncBook(1)])
    var kid = ProfileBackup(id: "kid", name: "Kid")
    kid.bookShelf = BackupShelves.books([syncBook(2, chapter: 8), syncBook(3, chapter: 9)])
    document.profiles = [ProfileBackup(id: Profile.mainID, name: ""), kid]

    let read = try BackupDocument.decode(document.encoded())
    #expect(read.profiles[0].bookShelf == nil && read.bookShelf.count == 1)
    #expect(read.profiles[1].bookShelf?.map(\.chapterIndex) == [8, 9])
    #expect(read.summary.books == 3 && read.count(.books) == 3)
    #expect(read.only([.profiles, .books]).profiles[1].bookShelf?.count == 2)
    #expect(read.only([.profiles]).profiles[1].bookShelf == nil)

    var older = try JSONSerialization.jsonObject(with: document.encoded()) as? [String: Any] ?? [:]
    older["profiles"] = [["id": "kid", "name": "Kid"]]
    let old = try BackupDocument.decode(JSONSerialization.data(withJSONObject: older))
    #expect(old.profiles.first?.bookShelf == nil)
}
