import Foundation
import Testing
@testable import TVCore

/// Each profile keeps its own comics (#7714, #7700): its shelf in its own `UserDatabase`, its sources and source lists
/// in its own folder. The main profile's stay where they always were.
private final class ProfileFolders {
    let url = FileManager.default.temporaryDirectory.appending(path: "mangaprofiles-\(UUID().uuidString)", directoryHint: .isDirectory)
    deinit { try? FileManager.default.removeItem(at: url) }
    /// A stand-in for the main profile's comic folder and database.
    var main: MangaProfileStorage {
        MangaProfileStorage(root: url.appending(path: "Main/Manga", directoryHint: .isDirectory), database: UserDatabase.url(folder: url.appending(path: "Main")))
    }
    func profile(_ id: String) -> MangaProfileStorage { .profile(folder: url.appending(path: "Profiles/\(id)", directoryHint: .isDirectory)) }

    /// sources.json as `MangaSources.save()` writes it.
    func install(_ keys: [String], in storage: MangaProfileStorage) throws {
        try FileManager.default.createDirectory(at: storage.root, withIntermediateDirectories: true)
        let list = keys.map { MangaInstalledSource(key: $0, name: $0, version: "1.0.0", origin: nil, installed: Date(timeIntervalSince1970: 0), revision: $0) }
        try JSONEncoder().encode(list).write(to: storage.root.appending(path: "sources.json"))
    }
}

@Test @MainActor func aProfilesComicsLiveInItsOwnFolderAndTheMainOnesStayWhereTheyWere() throws {
    let name = "mangaprofiles-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    let root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    let profiles = Profiles(defaults: defaults, root: root, suitePrefix: name + ".")
    defer {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: root)
    }
    #expect(profiles.mangaStorage(for: .main) == .main)
    #expect(MangaProfileStorage.main.root == MangaLibrary.root && MangaProfileStorage.main.database == UserDatabase.mainURL)
    let kid = profiles.add(named: "Kid")
    let folder = try #require(profiles.folder(for: kid))
    let storage = profiles.mangaStorage(for: kid)
    #expect(storage.root == folder.appending(path: "Manga", directoryHint: .isDirectory))
    #expect(storage.database == UserDatabase.url(folder: folder))
    #expect(storage != .main)
}

@Test @MainActor func removalFromPreviousProfileDoesNotRemoveSameKeyInCurrentProfile() async throws {
    let folders = ProfileFolders()
    let kid = folders.profile("kid")
    try folders.install(["batch_test_source"], in: folders.main)
    try folders.install(["batch_test_source"], in: kid)

    let sources = MangaSources(root: folders.main.root)
    let requestedProfile = sources.root
    sources.open(root: kid.root)
    await sources.remove("batch_test_source", profile: requestedProfile)

    #expect(sources.installed("batch_test_source") != nil)
    #expect(MangaSources(root: folders.main.root).installed("batch_test_source") != nil)
    #expect(MangaSources(root: kid.root).installed("batch_test_source") != nil)
}

@Test func restoringAShelfFollowsTheBackupModeAndKeepsMarksOnlyForComicsStillThere() {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    var shelf = MangaShelfState(favorites: [MangaLibrary.Favorite(comic: syncComic(1), added: base)],
                                history: [syncProgress(1, chapter: 3, at: base), syncProgress(2, chapter: 5, at: base)])
    shelf.read.mark("c", of: syncComic(1).identity)
    shelf.read.mark("c", of: syncComic(2).identity)
    shelf.updates.found(10, for: syncComic(1).identity)

    // Merge adds the backup's; an older place in the backup doesn't win over a newer one here.
    var merged = shelf
    let changed = merged.restore(favorites: [MangaLibrary.Favorite(comic: syncComic(3), added: base)],
                                 history: [syncProgress(2, chapter: 1, at: base.addingTimeInterval(-60))], mode: .merge)
    #expect(changed.favorites && !changed.history)
    #expect(Set(merged.favorites.map(\.id)) == [syncComic(1).identity, syncComic(3).identity])
    #expect(merged.history == shelf.history && merged.read == shelf.read)

    // Replace takes the backup's: the comics gone lose their read marks and new-chapter counts.
    var replaced = shelf
    replaced.restore(favorites: [], history: [syncProgress(2, chapter: 9, at: base)], mode: .replace)
    #expect(replaced.favorites.isEmpty && replaced.history.map(\.chapterIndex) == [9])
    #expect(!replaced.read.isRead("c", of: syncComic(1).identity) && replaced.read.isRead("c", of: syncComic(2).identity))
    #expect(replaced.updates.newChapters(syncComic(1).identity) == 0)
}
