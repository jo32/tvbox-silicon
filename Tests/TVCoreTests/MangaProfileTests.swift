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

@Test func openingAnotherProfilesSourcesShowsOnlyThatProfilesSources() throws {
    let folders = ProfileFolders()
    let kid = folders.profile("kid")
    try folders.install(["copy_manga"], in: folders.main)
    let a = try #require(URL(string: "https://example.com/main/index.json"))
    let b = try #require(URL(string: "https://example.com/kid/index.json"))

    let sources = MangaSources(root: folders.main.root)
    sources.addRepository(a, name: "Main list")
    #expect(sources.installed.map(\.key) == ["copy_manga"])

    // The other profile starts empty: nothing the main profile added shows there (#7700).
    sources.open(root: kid.root)
    #expect(sources.installed.isEmpty && sources.repositories.isEmpty)
    sources.addRepository(b)
    #expect(sources.repositories == [b])

    // Back in the main profile, its own are there as they were, and the other profile's aren't.
    sources.open(root: folders.main.root)
    #expect(sources.repositories == [a] && sources.repositoryName(a) == "Main list")
    #expect(sources.installed.map(\.key) == ["copy_manga"])
    #expect(MangaSources(root: kid.root).repositories == [b])
    #expect(MangaSources(root: folders.main.root).repositories == [a])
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

@Test @MainActor func aSourcesOwnDataStaysWhileAnotherProfileStillHasIt() throws {
    let folders = ProfileFolders()
    let kid = folders.profile("kid"), guest = folders.profile("guest")
    try folders.install(["copy_manga", "ehentai"], in: folders.main)
    try folders.install(["copy_manga"], in: kid)
    let saved = MangaSources.profileRoots
    MangaSources.profileRoots = { [folders.main.root, kid.root, guest.root] }
    defer { MangaSources.profileRoots = saved }

    let main = MangaSources(root: folders.main.root)
    #expect(main.installedElsewhere("copy_manga"))
    #expect(!main.installedElsewhere("ehentai"))
    #expect(MangaSources(root: kid.root).installedElsewhere("copy_manga"))
    #expect(!MangaSources(root: guest.root).installedElsewhere("other"))
}

@Test @MainActor func eachProfilesShelfIsItsOwn() throws {
    let folders = ProfileFolders()
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let main = MangaProfileLibrary(folders.main), kid = MangaProfileLibrary(folders.profile("kid"))
    var mine = main.shelf.load()
    mine.favorites = [MangaLibrary.Favorite(comic: syncComic(1), added: base)]
    mine.history = [syncProgress(1, chapter: 4, at: base)]
    mine.read.mark("chapter-1", of: syncComic(1).identity)
    main.shelf.save(mine)
    main.shelf.flush()

    // A new profile's shelf is empty, and what it reads never reaches the main profile's.
    #expect(kid.shelf.load() == MangaShelfState())
    kid.restoreShelf(ProfileComics(history: [syncProgress(2, chapter: 7, at: base)]), mode: .merge)
    #expect(MangaProfileLibrary(folders.profile("kid")).shelf.load().history.map(\.id) == [syncComic(2).identity])
    #expect(MangaProfileLibrary(folders.main).shelf.load() == mine)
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

@Test func aBackupCarriesEachOtherProfilesComicsApartFromTheMainOnes() throws {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    var document = BackupDocument(created: base, device: "Test", appVersion: "1")
    document.mainComics = ProfileComics(favorites: [MangaLibrary.Favorite(comic: syncComic(1), added: base)],
                                        repositories: [MangaRepository(address: URL(string: "https://example.com/a.json")!)])
    var kid = ProfileBackup(id: "kid", name: "Kid")
    kid.comics = ProfileComics(history: [syncProgress(2, chapter: 3, at: base), syncProgress(3, chapter: 1, at: base)],
                               sources: [BackupScript(name: "Copy", key: "copy_manga", origin: nil, script: "class A {}")])
    document.profiles = [ProfileBackup(id: Profile.mainID, name: ""), kid]

    let read = try BackupDocument.decode(document.encoded())
    #expect(read.profiles[0].comics == nil)
    #expect(read.profiles[1].comics == kid.comics)
    // The main profile's stay in the document's own fields, where older builds read them.
    #expect(read.comicFavorites.map(\.id) == [syncComic(1).identity] && read.comicRepositories.count == 1)
    #expect(read.summary.comics == 3 && read.count(.comics) == 3 && read.count(.comicSources) == 2)

    // Leaving Comics out leaves every profile's shelf out, but not its sources.
    let parts = read.only(Set(BackupPart.allCases).subtracting([.comics]))
    #expect(parts.comicFavorites.isEmpty && parts.profiles[1].comics?.history.isEmpty == true)
    #expect(parts.profiles[1].comics?.sources.count == 1)

    // A backup from before profiles had their own comics has none for them.
    var older = try JSONSerialization.jsonObject(with: document.encoded()) as? [String: Any] ?? [:]
    older["profiles"] = [["id": "kid", "name": "Kid"]]
    let old = try BackupDocument.decode(JSONSerialization.data(withJSONObject: older))
    #expect(old.profiles.first?.comics == nil)
}

@Test func profileComicsKeepsReadableRowsAndSeparatesShelfFromSources() throws {
    let first = MangaComic(id: "1", sourceKey: "synthetic-a", title: "Synthetic one")
    let second = MangaComic(id: "1", sourceKey: "synthetic-b", title: "Synthetic two")
    let now = Date(timeIntervalSince1970: 100)
    let favorite = MangaLibrary.Favorite(comic: first, added: now)
    let history = [first, second].map {
        MangaLibrary.Progress(comic: $0, chapterID: "chapter", chapterTitle: "Chapter", chapterIndex: 0,
                              chapterCount: 1, page: 2, pageCount: 5, updated: now)
    }
    let repo = MangaRepository(address: URL(string: "https://fixture.example/list")!)
    let script = BackupScript(name: "Synthetic source", key: "synthetic-a", origin: nil, script: nil)
    let profile = ProfileComics(favorites: [favorite], history: history, repositories: [repo], sources: [script])
    let encoded = try JSONEncoder().encode(profile)
    var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    // A malformed row between good ones must not cause the rest of that list to disappear.
    for name in ["favorites", "history", "repositories", "sources"] {
        var rows = try #require(object[name] as? [Any])
        rows.insert(["futureField": true], at: min(1, rows.count))
        object[name] = rows
    }
    let read = try JSONDecoder().decode(ProfileComics.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(read == profile)
    // Same raw comic ID from a different source is a different comic; a favorite
    // also in the history counts once.
    #expect(read.comicCount == 2)
    #expect(read.sourceCount == 2)
    #expect(read.only([.comics]) == ProfileComics(favorites: [favorite], history: history))
    #expect(read.only([.comicSources]) == ProfileComics(repositories: [repo], sources: [script]))
    #expect(read.only([.comics, .comicSources]) == read)
    #expect(read.only([.settings]) == ProfileComics())
    #expect(try JSONDecoder().decode(ProfileComics.self, from: Data("{}".utf8)) == ProfileComics())
}
