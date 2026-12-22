import Foundation
import Testing
@testable import TVCore

private let bookList = Data("""
[{"bookSourceUrl":"https://a.example","bookSourceName":"A","searchUrl":"/s?q={{key}}","ruleSearch":{"bookList":"class.item"}},
 {"bookSourceUrl":"https://b.example","bookSourceName":"B","searchUrl":"/s","ruleSearch":{}}]
""".utf8)

@Test @MainActor func comicSourcesAndRepositoriesFollow() async throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), pad = SourceSyncDevice(cloud)
    defer { phone.clean(); pad.clean() }
    phone.manga.addRepository(MangaSources.veneraRepository)
    phone.installComic("sync_test_copy", origin: "https://cdn.example.com/venera/copy_manga.js", code: "class CopyManga {}")
    phone.installComic("sync_test_pasted", code: "class Pasted {}")
    phone.sync.flush()
    pad.sync.flush()
    #expect(pad.manga.repositories == [MangaSources.veneraRepository])
    #expect(pad.manga.installed.map(\.key) == ["sync_test_copy", "sync_test_pasted"])
    #expect(pad.manga.installed.first?.origin?.absoluteString == "https://cdn.example.com/venera/copy_manga.js")
    // Pasted code comes along; the other downloads from its address on first use.
    #expect(try pad.manga.code("sync_test_pasted") == "class Pasted {}")
    #expect((try? pad.manga.code("sync_test_copy")) == nil)

    // Updated on the phone: the pad's old copy goes, so the next use downloads the new one.
    pad.write("class OldCopyManga {}", to: pad.manga.file("sync_test_copy"))
    phone.installComic("sync_test_copy", version: "1.1.0", origin: "https://cdn.example.com/venera/copy_manga.js", code: "class CopyManga2 {}")
    phone.sync.flush()
    pad.sync.flush()
    #expect(pad.manga.installed("sync_test_copy")?.version == "1.1.0")
    #expect((try? pad.manga.code("sync_test_copy")) == nil)

    pad.manga.move(fromOffsets: [1], toOffset: 0)
    pad.sync.flush()
    phone.sync.flush()
    #expect(phone.manga.installed.map(\.key) == ["sync_test_pasted", "sync_test_copy"])

    await phone.manga.remove("sync_test_pasted")
    phone.manga.removeRepository(MangaSources.veneraRepository)
    phone.sync.flush()
    pad.sync.flush()
    phone.sync.flush()
    #expect(pad.manga.installed.map(\.key) == ["sync_test_copy"])
    #expect(pad.manga.repositories.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: pad.manga.file("sync_test_pasted").path))
    #expect(phone.manga.installed.map(\.key) == ["sync_test_copy"])
}

/// A comic source that came through iCloud downloads its script on first use. A host that answers with a web page then
/// (a sign-in page on a hotel's Wi-Fi, an offline notice) must not have the page kept as the script for good.
@Test @MainActor func aWebPageIsNotKeptAsAComicSource() async throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), pad = SourceSyncDevice(cloud)
    let name = "comic-\(UUID().uuidString).js", file = ImportedFiles.directory.appending(path: name)
    defer { phone.clean(); pad.clean(); try? FileManager.default.removeItem(at: file) }
    phone.installComic("sync_test_page", origin: ImportedFiles.address(name).absoluteString, code: "class Page {}")
    phone.sync.flush()
    pad.sync.flush()
    pad.write("<!DOCTYPE html><html><body>Sign in to Wi-Fi</body></html>", to: file)
    await #expect(throws: TVError.self) { try await pad.manga.fetchedCode("sync_test_page") }
    #expect(!FileManager.default.fileExists(atPath: pad.manga.file("sync_test_page").path))
    pad.write("class Page {}", to: file)
    #expect(try await pad.manga.fetchedCode("sync_test_page") == "class Page {}")
}

@Test @MainActor func bookSourceListsNamesAndSwitchesFollow() throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let first = URL(string: "https://example.com/yuedu/sources.json")!, second = URL(string: "https://example.org/shuyuan.json")!
    try phone.novels.add(first, data: bookList)
    try phone.novels.add(second, data: bookList, name: "精品书源")
    phone.novels.setEnabled(false, for: ["https://b.example"])
    phone.sync.flush()
    mac.sync.flush()
    // The lists show at once and download in the background (not in tests); the switches are there already.
    #expect(mac.novels.lists.map(\.address) == [first, second])
    #expect(mac.novels.lists.map(\.name) == [nil, "精品书源"])
    #expect(mac.novels.syncSwitches == ["https://b.example": false])

    // Adding the list's data later (the background download) changes nothing that syncs.
    try mac.novels.add(first, data: bookList)
    #expect(mac.novels.syncLists == phone.novels.syncLists)

    mac.novels.rename(second, to: "我的书源")
    mac.novels.setEnabled(true, for: ["https://b.example"])
    mac.novels.remove(first)
    mac.sync.flush()
    phone.sync.flush()
    mac.sync.flush()
    #expect(phone.novels.lists.map(\.address) == [second])
    #expect(phone.novels.lists.first?.name == "我的书源")
    #expect(phone.novels.syncSwitches == ["https://b.example": true])
    #expect(mac.novels.lists.map(\.address) == [second])
}

/// #7294: a list synced to an Apple TV that couldn't download it there stayed empty, launch after launch, and its books
/// said their source is no longer in the book source lists.
@Test func bookSourceListsThatDidNotDownloadAreTriedAgain() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "novel-lists-" + UUID().uuidString, directoryHint: .isDirectory)
    // Addresses the app answers from its own folder, so the test needs no network: one has its file only later.
    let late = "late-\(UUID().uuidString).json", gone = "gone-\(UUID().uuidString).json"
    let file = ImportedFiles.directory.appending(path: late)
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: file) }
    let address = ImportedFiles.address(late), other = ImportedFiles.address(gone)
    let items = [other, address].enumerated().map { rank, url in
        CloudSyncItem(id: url.absoluteString, value: SyncedNovelList(name: nil, rank: rank), stamp: .now)
    }

    let first = NovelSources(root: root)
    first.adoptLists(items, downloads: false)
    await first.downloadMissing(after: 0)
    #expect(first.lists.count == 2 && first.all.isEmpty)

    try FileManager.default.createDirectory(at: ImportedFiles.directory, withIntermediateDirectories: true)
    try bookList.write(to: file)
    // Not again right away, for a list whose address stays down.
    await first.downloadMissing(after: 3600)
    #expect(first.all.isEmpty)
    // The list that still fails, first in order, doesn't keep the next one from downloading.
    await first.downloadMissing(after: 0)
    #expect(first.source("https://a.example")?.name == "A")
    #expect(first.lists.map(\.address) == [other, address])
    #expect(first.lists.last?.count == 2)

    // The next launch reads it from disk, and downloads it again when the system cleared the file.
    let second = NovelSources(root: root)
    await second.loaded()
    #expect(second.all.count == 2)
    try FileManager.default.removeItem(at: second.file(address))
    let third = NovelSources(root: root)
    await third.loaded()
    #expect(third.all.isEmpty)
    await third.downloadMissing()
    #expect(third.all.count == 2)
}

@Test @MainActor func livePluginsAndTheirSourcesFollow() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), tv = SourceSyncDevice(cloud)
    defer { phone.clean(); tv.clean() }
    phone.plugins.addSource(URL(string: "https://plugins.example.com/index.json")!, name: "插件源")
    phone.installPlugin("douyu")
    phone.installPlugin("huya")
    phone.sync.flush()
    tv.sync.flush()
    #expect(tv.plugins.sources.map(\.name) == ["插件源"])
    #expect(tv.plugins.installed.map(\.pluginId) == ["douyu", "huya"])
    #expect(tv.plugins.installed == phone.plugins.installed)

    // A new version on the phone: the TV drops its old files, so the new ones download when it is next used.
    let old = tv.plugins.directory("douyu").appending(path: "manifest.json")
    tv.write("{\"pluginId\":\"douyu\"}", to: old)
    phone.installPlugin("douyu", version: "1.1.0", sha: "bb")
    phone.plugins.uninstall("huya")
    phone.sync.flush()
    tv.sync.flush()
    #expect(tv.plugins.installed.map(\.version) == ["1.1.0"])
    #expect(!FileManager.default.fileExists(atPath: old.path))
    tv.sync.flush()
    phone.sync.flush()
    #expect(phone.plugins.installed.map(\.pluginId) == ["douyu"])
}

/// A list added from a file keeps the sources read then: updating it failed every time, its copy not kept (1.8.61).
@Test func aBookListFromAFileIsNotUpdated() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "lists-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let novels = NovelSources(root: root)
    try novels.add(ImportedFiles.address("gone-\(UUID().uuidString).json"), data: bookList)
    #expect(await novels.refreshAll().isEmpty)
    #expect(novels.all.count == 2)
}
