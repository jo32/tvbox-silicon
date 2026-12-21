import Foundation
import Testing
@testable import TVCore

/// Each profile keeps its own books (#7599): its shelf, its Change Source lists, and its book source lists with their
/// switches, in a folder of its own. The main profile's stay where they always were.
private final class NovelFolders {
    let url = FileManager.default.temporaryDirectory.appending(path: "novelprofiles-\(UUID().uuidString)", directoryHint: .isDirectory)
    deinit { try? FileManager.default.removeItem(at: url) }
    /// A stand-in for the main profile's book folder.
    var main: NovelProfileStorage { NovelProfileStorage(root: url.appending(path: "Main/Novels", directoryHint: .isDirectory)) }
    func profile(_ id: String) -> NovelProfileStorage { .profile(folder: url.appending(path: "Profiles/\(id)", directoryHint: .isDirectory)) }
}

/// A Legado list with one source, whose key is `key`.
private func novelList(_ key: String) -> Data {
    Data(#"[{"bookSourceUrl":"\#(key)","bookSourceName":"\#(key)","searchUrl":"/s?q={{key}}","ruleSearch":{}}]"#.utf8)
}

private func shelfBook(_ name: String, source: String = "https://a.example", at date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> NovelLibrary.ShelfBook {
    NovelLibrary.ShelfBook(book: NovelBook(sourceKey: source, url: "/book/\(name)", name: name, author: "作者"), added: date,
                           chapterIndex: 3, chapterTitle: "第四章", chapterCount: 10, updated: date)
}

@Test @MainActor func aProfilesBooksLiveInItsOwnFolderAndTheMainOnesStayWhereTheyWere() throws {
    let name = "novelprofiles-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    let root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    let profiles = Profiles(defaults: defaults, root: root, suitePrefix: name + ".")
    defer {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: root)
    }
    // Nothing moves on update: the main profile's are where the Novels section always kept them.
    #expect(profiles.novelStorage(for: .main) == .main)
    #expect(NovelProfileStorage.main.root == NovelLibrary.root)
    let kid = profiles.add(named: "Kid")
    let folder = try #require(profiles.folder(for: kid))
    let storage = profiles.novelStorage(for: kid)
    #expect(storage.root == folder.appending(path: "Novels", directoryHint: .isDirectory))
    #expect(storage != .main)
}

@Test func openingAnotherProfilesListsShowsOnlyThatProfilesListsAndSwitches() async throws {
    let folders = NovelFolders()
    let kid = folders.profile("kid")
    let a = try #require(URL(string: "https://example.com/main/books.json"))
    let b = try #require(URL(string: "https://example.com/kid/books.json"))

    let sources = NovelSources(root: folders.main.root)
    try sources.add(a, data: novelList("https://a.example"), name: "主书源")
    sources.setEnabled(false, for: ["https://a.example"])
    #expect(sources.lists.map(\.address) == [a] && sources.root == folders.main.root)

    // The other profile starts empty: nothing the main profile added or switched off shows there.
    sources.open(root: kid.root)
    await sources.loaded()
    #expect(sources.lists.isEmpty && sources.all.isEmpty && sources.syncSwitches.isEmpty && sources.hasLoaded)
    try sources.add(b, data: novelList("https://b.example"))
    #expect(sources.lists.map(\.address) == [b])

    // Back in the main profile, its own are there as they were, and the other profile's aren't.
    sources.open(root: folders.main.root)
    await sources.loaded()
    #expect(sources.lists.map(\.address) == [a] && sources.lists.first?.name == "主书源")
    #expect(sources.all.map(\.key) == ["https://a.example"])
    #expect(sources.source("https://a.example").map(sources.isEnabled) == false)
    #expect(NovelSources(root: kid.root).lists.map(\.address) == [b])
    #expect(NovelSources(root: folders.main.root).lists.map(\.address) == [a])
}

@Test func aListDownloadedForTheLastProfileNeverLandsInTheOpenOne() throws {
    let folders = NovelFolders()
    let a = try #require(URL(string: "https://example.com/late.json"))
    let sources = NovelSources(root: folders.main.root)
    let before = sources.currentGeneration
    #expect(try sources.add(a, data: novelList("https://a.example"), ifOpen: before) != nil)

    // A download begun before another profile opened ends after it: the list stays out of both.
    sources.open(root: folders.profile("kid").root)
    let b = try #require(URL(string: "https://example.com/other.json"))
    #expect(try sources.add(b, data: novelList("https://b.example"), ifOpen: before) == nil)
    #expect(sources.lists.isEmpty)
    #expect(NovelSources(root: folders.main.root).lists.map(\.address) == [a])
    #expect(try sources.add(b, data: novelList("https://b.example"), ifOpen: sources.currentGeneration) != nil)
    #expect(sources.lists.map(\.address) == [b])
}

@Test func eachProfilesShelfIsItsOwnAndATextStaysWhileAnotherShelfHasTheBook() throws {
    let folders = NovelFolders()
    let kid = folders.profile("kid"), guest = folders.profile("guest")
    let shared = shelfBook("同一本书"), mine = shelfBook("只在主档案")
    NovelLibrary.save([shared, mine], as: "shelf.json", in: folders.main.root)
    NovelLibrary.save([shared], as: "shelf.json", in: kid.root)

    // A new profile's shelf is empty, and reading in one never shows in another.
    #expect(NovelLibrary.shelf(in: guest.root).isEmpty)
    #expect(NovelLibrary.shelf(in: kid.root).map(\.id) == [shared.id])
    #expect(NovelLibrary.shelf(in: folders.main.root).map(\.id) == [shared.id, mine.id])

    // Taking a book off the main shelf keeps its text while the kid's shelf still has it.
    let all = [folders.main.root, kid.root, guest.root]
    #expect(NovelLibrary.shelved(shared.book, in: all, besides: folders.main.root))
    #expect(!NovelLibrary.shelved(mine.book, in: all, besides: folders.main.root))
    // Its own shelf doesn't count.
    #expect(!NovelLibrary.shelved(shared.book, in: [folders.main.root], besides: folders.main.root))
    // Checked once every shelf is saved (a restore), every profile counts.
    #expect(NovelLibrary.shelved(mine.book, in: all) && !NovelLibrary.shelved(shelfBook("谁都没有").book, in: all))
}

@Test @MainActor func onlyBooksNoOtherShelfHasLoseTheirText() throws {
    let folders = NovelFolders()
    let kid = folders.profile("kid")
    let shared = shelfBook("同一本书"), mine = shelfBook("只在主档案")
    NovelLibrary.save([shared], as: "shelf.json", in: kid.root)
    let saved = NovelProfileStorage.profileRoots
    defer { NovelProfileStorage.profileRoots = saved }

    // One profile (tests, the probe): every book that left the shelf loses its text, as before.
    NovelProfileStorage.profileRoots = { [] }
    #expect(NovelLibrary.unshelved([shared.book, mine.book], besides: folders.main.root).map(\.id) == [shared.book.id, mine.book.id])
    NovelProfileStorage.profileRoots = { [folders.main.root, kid.root] }
    #expect(NovelLibrary.unshelved([shared.book, mine.book], besides: folders.main.root).map(\.id) == [mine.book.id])
    // After a restore every shelf is checked, the one the books left included.
    NovelLibrary.save([mine], as: "shelf.json", in: folders.main.root)
    #expect(NovelLibrary.unshelved([shared.book, mine.book]).isEmpty)
}

@Test func aBrokenShelfFileReadsAsEmptyKeepsEveryTextAndIsLeftAsItIs() throws {
    let folders = NovelFolders()
    let kid = folders.profile("kid")
    try FileManager.default.createDirectory(at: kid.root, withIntermediateDirectories: true)
    let file = kid.root.appending(path: "shelf.json")
    try Data("not json".utf8).write(to: file)
    #expect(NovelLibrary.shelf(in: kid.root).isEmpty)
    // A shelf that can't be read may hold any book: no text is cleared on a guess.
    #expect(NovelLibrary.shelved(shelfBook("任何一本").book, in: [folders.main.root, kid.root], besides: folders.main.root))
    #expect(try Data(contentsOf: file) == Data("not json".utf8))
}

@Test func restoringAProfilesShelfFollowsTheModeAndLeavesTheOthers() {
    let folders = NovelFolders()
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let main = NovelProfileLibrary(folders.main), kid = NovelProfileLibrary(folders.profile("kid"))
    NovelLibrary.save([shelfBook("主档案的书", at: base)], as: "shelf.json", in: folders.main.root)
    NovelLibrary.save([shelfBook("旧书", at: base)], as: "shelf.json", in: kid.storage.root)

    // Merge adds the backup's.
    kid.restoreShelf(ProfileNovels(shelf: [shelfBook("新书", at: base)]), mode: .merge)
    #expect(Set(kid.shelf.map(\.book.name)) == ["旧书", "新书"])
    // Replace takes the backup's, and says which books left.
    let removed = kid.restoreShelf(ProfileNovels(shelf: [shelfBook("新书", at: base)]), mode: .replace)
    #expect(kid.shelf.map(\.book.name) == ["新书"] && removed.map(\.book.name) == ["旧书"])
    // The main profile's shelf is untouched.
    #expect(main.shelf.map(\.book.name) == ["主档案的书"])
}

@Test func aProfilesListsAndSwitchesComeBackIntoThatProfileOnly() async throws {
    let folders = NovelFolders()
    let text = String(decoding: novelList("https://kid.example"), as: UTF8.self)
    let address = ImportedFiles.address(named: "kid-\(UUID().uuidString).json")
    let backup = ProfileNovels(lists: [BackupBookList(address: address, name: "孩子的书源", text: text)],
                               switches: ["https://kid.example": false])
    let kid = NovelProfileLibrary(folders.profile("kid"))
    var report = BackupReport()
    await BackupSources.restoreNovels(backup, into: kid.sources, mode: .merge, report: &report)
    #expect(report.sources == 1 && report.failed.isEmpty)
    #expect(kid.sources.lists.map(\.name) == ["孩子的书源"])
    #expect(kid.sources.source("https://kid.example").map(kid.sources.isEnabled) == false)
    #expect(NovelSources(root: folders.main.root).lists.isEmpty)

    // What a backup reads back of it: the list with its text, and the switch.
    let read = await NovelProfileLibrary(folders.profile("kid")).snapshot()
    #expect(read.lists.map(\.address) == [address] && read.lists.first?.text == text)
    #expect(read.switches == ["https://kid.example": false])

    // Replace drops the lists the backup doesn't have.
    await BackupSources.restoreNovels(ProfileNovels(), into: kid.sources, mode: .replace, report: &report)
    #expect(kid.sources.lists.isEmpty)
}

@Test func aBackupCarriesEachOtherProfilesBooksApartFromTheMainOnes() throws {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    var document = BackupDocument(created: base, device: "Test", appVersion: "1")
    document.mainNovels = ProfileNovels(shelf: [shelfBook("主档案的书", at: base)],
                                        lists: [BackupBookList(address: URL(string: "https://example.com/a.json")!, name: nil)],
                                        switches: ["https://a.example": false])
    var kid = ProfileBackup(id: "kid", name: "Kid")
    kid.novels = ProfileNovels(shelf: [shelfBook("孩子的书", at: base), shelfBook("另一本", at: base)],
                               lists: [BackupBookList(address: URL(string: "https://example.com/kid.json")!, name: "孩子的书源")])
    document.profiles = [ProfileBackup(id: Profile.mainID, name: ""), kid]

    let read = try BackupDocument.decode(document.encoded())
    #expect(read.profiles[0].novels == nil)
    #expect(read.profiles[1].novels?.lists == kid.novels?.lists && read.profiles[1].novels?.shelf.map(\.id) == kid.novels?.shelf.map(\.id))
    // The main profile's stay in the document's own fields, where older builds read them.
    #expect(read.bookShelf.map(\.book.name) == ["主档案的书"] && read.bookLists.count == 1 && read.bookSwitches == ["https://a.example": false])
    #expect(read.summary.books == 3 && read.count(.books) == 3 && read.count(.bookSources) == 2)

    // Leaving Books out leaves every profile's shelf out, but not its lists.
    let parts = read.only(Set(BackupPart.allCases).subtracting([.books]))
    #expect(parts.bookShelf.isEmpty && parts.profiles[1].novels?.shelf.isEmpty == true)
    #expect(parts.profiles[1].novels?.lists.count == 1)

    // A backup from before profiles had their own books has none for them, and an unreadable entry is skipped.
    var older = try JSONSerialization.jsonObject(with: document.encoded()) as? [String: Any] ?? [:]
    older["profiles"] = [["id": "kid", "name": "Kid"], ["id": "guest", "name": "Guest", "novels": ["shelf": [["nonsense": 1]], "lists": "bad"]]]
    let old = try BackupDocument.decode(JSONSerialization.data(withJSONObject: older))
    #expect(old.profiles.first?.novels == nil)
    #expect(old.profiles.last?.novels == ProfileNovels())
}
