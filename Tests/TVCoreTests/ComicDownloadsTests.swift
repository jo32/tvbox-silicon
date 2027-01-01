import Foundation
import Testing
@testable import TVCore

/// A comic site for the cache's queue: page lists of `count` pages, pages that take a moment, pages that fail once,
/// and pages from `holdFrom` on that never come (until cancelled).
private actor ComicSite {
    var count: Int
    var holdFrom: Int?
    var failOnce: Set<String> = []
    private(set) var lists = 0
    private(set) var pageCalls: [String] = []
    private var active: [String: Int] = [:]
    private(set) var peakPages = 0, peakChapters = 0

    init(count: Int = 6, holdFrom: Int? = nil) { self.count = count; self.holdFrom = holdFrom }

    func grow(to count: Int) { self.count = count }

    func list(_ comic: MangaComic, _ chapter: String?) -> [String] {
        lists += 1
        return (0..<count).map { "https://img.test/\(comic.id)/\(chapter ?? "one")/\($0).jpg" }
    }

    func page(_ url: String) async throws -> Data {
        pageCalls.append(url)
        let parts = url.split(separator: "/"), chapter = String(parts[parts.count - 2])
        let index = Int(parts.last!.split(separator: ".").first!)!
        if failOnce.remove(url) != nil { throw URLError(.timedOut) }
        active[chapter, default: 0] += 1
        peakPages = max(peakPages, active.values.reduce(0, +))
        peakChapters = max(peakChapters, active.values.filter { $0 > 0 }.count)
        defer { active[chapter, default: 1] -= 1 }
        if let holdFrom, index >= holdFrom { try await Task.sleep(for: .seconds(600)) }
        try await Task.sleep(for: .milliseconds(15))
        return Data(url.utf8)
    }

    nonisolated var fetcher: ComicDownloadFetcher {
        ComicDownloadFetcher(pages: { comic, chapter, _ in await self.list(comic, chapter) }, page: { _, _, url in try await self.page(url) },
                             cover: { _ in Data("cover".utf8) }, retry: { _, failures in failures < 1 ? .milliseconds(10) : nil })
    }
}

/// A flag a test flips while the library reads it as it would the network monitor's word.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

/// A page fetch that ignores cancellation and answers only when released: the first call says "old", later "new".
private final class PageGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false, count = 0
    var calls: Int { lock.withLock { count } }
    func release() { lock.withLock { opened = true } }
    func page() async -> Data {
        let mine = lock.withLock { count += 1; return count }
        while !lock.withLock({ opened }) { try? await Task.sleep(for: .milliseconds(10)) }
        return Data((mine == 1 ? "old" : "new").utf8)
    }
}

@MainActor @Suite struct ComicDownloadsTests {
    let comic = MangaComic(id: "c1", sourceKey: "src", title: "Comic", cover: "https://img.test/cover.jpg")
    let chapters = (1...5).map { MangaChapter(id: "ch\($0)", title: "Chapter \($0)") }

    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "ComicDownloadsTests-\(UUID().uuidString)") }

    private func wait(_ what: String = "", timeout: Duration = .seconds(20), until condition: () -> Bool) async throws {
        let end = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < end else { Issue.record("timed out \(what)"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func pageFiles(_ root: URL, _ chapter: String) -> [String] {
        let folder = ComicDownloadPaths.chapterFolder(root, comic: comic.identity, chapter: chapter)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func cachesChaptersWithinLimits() async throws {
        let root = folder(), site = ComicSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ComicDownloadLibrary(root: root, fetcher: site.fetcher)
        library.download([chapters[2], chapters[0], chapters[1]], of: comic, in: chapters)
        // In reading order, whatever order they were picked in.
        #expect(library.items.map(\.chapter) == ["ch1", "ch2", "ch3"])
        #expect(library.items.map(\.index) == [0, 1, 2])
        try await wait("all cached") { library.completed.count == 3 }
        for item in library.items {
            #expect(item.status == .completed)
            #expect(item.saved == 6 && item.pages.count == 6)
            #expect(item.size > 0)
            #expect(pageFiles(root, item.chapter) == (1...6).map { String(format: "%04d", $0) })
        }
        #expect(await site.peakChapters <= ComicDownloadLibrary.chaptersAtOnce)
        #expect(await site.peakPages <= ComicDownloadLibrary.chaptersAtOnce * ComicDownloadLibrary.pagesAtOnce)
        #expect(await site.peakPages > 1)
        #expect(await site.lists == 3)
        #expect(FileManager.default.fileExists(atPath: ComicDownloadPaths.cover(root, comic: comic.identity).path))
        // The reader's lookups: the chapter's pages and each page's file, also from a fresh index read from disk.
        for index in [library.index, ComicDownloadIndex(root: root)] {
            let pages = try #require(index.pages(comic: comic.identity, chapter: "ch2"))
            #expect(pages.count == 6)
            let file = try #require(index.file(comic: comic.identity, chapter: "ch2", url: pages[3]))
            #expect(try Data(contentsOf: file) == Data(pages[3].utf8))
            #expect(index.cover(source: "src", url: comic.cover) != nil)
            #expect(index.details(comic: comic.identity)?.chapters.map(\.id) == chapters.map(\.id))
            #expect(index.pages(comic: comic.identity, chapter: "ch5") == nil)
        }
        // Asking again for cached chapters queues nothing new.
        library.download(chapters.prefix(3).map { $0 }, of: comic, in: chapters)
        #expect(library.items.count == 3 && library.pending.isEmpty)
    }

    /// A chapter cached, then its folder on the drive gains a picture (#11629): asking to cache
    /// it again queues nothing, but Update Cache lists it afresh and caches the new page.
    @Test func updateCachePicksUpNewPages() async throws {
        let root = folder(), site = ComicSite(count: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ComicDownloadLibrary(root: root, fetcher: site.fetcher)
        library.download([chapters[0]], of: comic, in: chapters)
        let id = ComicDownload.id(comic: comic.identity, chapter: "ch1")
        try await wait("cached") { library.item(id: id)?.status == .completed }
        #expect(pageFiles(root, "ch1").count == 2)
        await site.grow(to: 3)
        library.download([chapters[0]], of: comic, in: chapters)
        #expect(library.pending.isEmpty)
        library.updateCache(id)
        try await wait("updated") { library.item(id: id)?.status == .completed && library.item(id: id)?.pages.count == 3 }
        #expect(library.item(id: id)?.saved == 3)
        #expect(pageFiles(root, "ch1") == (1...3).map { String(format: "%04d", $0) })
        let folder = ComicDownloadPaths.chapterFolder(root, comic: comic.identity, chapter: "ch1")
        let third = try #require(library.item(id: id)?.pages.last)
        #expect(try Data(contentsOf: ComicDownloadPaths.page(folder, 2)) == Data(third.utf8))
        // The reader's lookup answers with the new list too.
        #expect(library.index.pages(comic: comic.identity, chapter: "ch1")?.count == 3)
    }

    @Test func resumesAfterRelaunch() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = ComicSite(holdFrom: 3)
        let before = ComicDownloadLibrary(root: root, fetcher: first.fetcher)
        before.download([chapters[0]], of: comic, in: chapters)
        try await wait("three pages") { pageFiles(root, "ch1").count == 3 }
        before.suspend()
        // As if the app had quit mid-chapter: the saved state still says it was running.
        let state = try #require(DownloadIndex.open(root: root))
        try state.write { db in
            for (id, item) in try db.query("SELECT id, item FROM items WHERE list = 'chapters'", [], { ($0.string(0) ?? "", $0.data(1) ?? Data()) }) {
                let text = String(decoding: item, as: UTF8.self).replacingOccurrences(of: "\"queued\"", with: "\"downloading\"")
                try db.execute("UPDATE items SET item = ? WHERE list = 'chapters' AND id = ?", [.blob(Data(text.utf8)), .text(id)])
            }
        }

        let second = ComicSite()
        let after = ComicDownloadLibrary(root: root, fetcher: second.fetcher)
        let id = ComicDownload.id(comic: comic.identity, chapter: "ch1")
        #expect(after.item(id: id)?.saved == 3)
        try await wait("resumed") { after.item(id: id)?.status == .completed }
        // Only the missing pages, from the list kept before the relaunch.
        #expect(await second.lists == 0)
        #expect(await second.pageCalls.count == 3)
        #expect(pageFiles(root, "ch1").count == 6)
    }

    @Test func refusalStopsTheChapter() async throws {
        let root = folder(), site = ComicSite(count: 40)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ComicDownloadLibrary(root: root, fetcher: ComicDownloadFetcher(
            pages: { comic, chapter, _ in await site.list(comic, chapter) },
            page: { _, _, url in _ = try await site.page(url); throw TVError.http(402) }))
        library.download([chapters[0]], of: comic, in: chapters)
        let id = ComicDownload.id(comic: comic.identity, chapter: "ch1")
        try await wait("failed") { library.item(id: id)?.status == .failed }
        // The first refusals end it: not every page asked, none asked twice.
        let calls = await site.pageCalls
        #expect(calls.count <= ComicDownloadLibrary.pagesAtOnce * 2)
        #expect(Set(calls).count == calls.count)
    }

    @Test func deleteRemovesFilesAndLookups() async throws {
        let root = folder(), site = ComicSite(count: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ComicDownloadLibrary(root: root, fetcher: site.fetcher)
        library.download(Array(chapters.prefix(2)), of: comic, in: chapters)
        try await wait("cached") { library.completed.count == 2 }
        let first = library.items[0], url = first.pages[0]
        library.remove([first.id])
        #expect(!FileManager.default.fileExists(atPath: ComicDownloadPaths.chapterFolder(root, comic: comic.identity, chapter: "ch1").path))
        #expect(library.index.file(comic: comic.identity, chapter: "ch1", url: url) == nil)
        #expect(library.comics.count == 1)
        // The last chapter takes the comic, its cover and its folder with it.
        library.remove(comic: comic.identity)
        #expect(library.items.isEmpty && library.comics.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: ComicDownloadPaths.comicFolder(root, comic: comic.identity).path))
        #expect(library.index.details(comic: comic.identity) == nil)
        #expect(ComicDownloadIndex(root: root).details(comic: comic.identity) == nil)
    }

    @Test func wifiOnlyHoldsTheQueue() async throws {
        let root = folder(), site = ComicSite(count: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "comic-wifi." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "downloadsWifiOnly")
        let offWifi = LockedFlag(true)
        let library = ComicDownloadLibrary(root: root, fetcher: site.fetcher, defaults: defaults, offWifi: { offWifi.value })
        library.download(Array(chapters.prefix(2)), of: comic, in: chapters)
        // Off Wi-Fi with the switch on: nothing starts, not even a page list, and the queue says why.
        #expect(library.items.allSatisfy { $0.status == .queued })
        #expect(library.waitingForWifi)
        #expect(await site.lists == 0)
        // Wi-Fi is back: the waiting chapters go on (`wake()` stands in for the monitor's word).
        offWifi.value = false
        library.wake()
        try await wait("cached") { library.completed.count == 2 }
        #expect(!library.waitingForWifi)
    }

    @Test func stoppedRunCannotWriteIntoRedownloadedChapter() async throws {
        let root = folder(), gate = PageGate()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ComicDownloadLibrary(root: root, fetcher: ComicDownloadFetcher(
            pages: { comic, chapter, _ in ["https://img.test/\(comic.id)/\(chapter ?? "one")/0.jpg"] },
            page: { _, _, _ in await gate.page() },
            retry: { _, _ in nil }))
        library.download([chapters[0]], of: comic, in: chapters)
        let id = ComicDownload.id(comic: comic.identity, chapter: "ch1")
        try await wait("first fetch") { gate.calls >= 1 }
        // Delete and re-download while the first fetch is still out; it answers after the folder is recreated.
        library.remove([id])
        library.download([chapters[0]], of: comic, in: chapters)
        try await wait("second fetch") { gate.calls >= 2 }
        gate.release()
        try await wait("cached") { library.completed.count == 1 }
        let folder = ComicDownloadPaths.chapterFolder(root, comic: comic.identity, chapter: "ch1")
        #expect(try Data(contentsOf: ComicDownloadPaths.page(folder, 0)) == Data("new".utf8))
        // The stopped run's staged page is discarded with its staging folder, not left beside the chapter.
        let comicFolder = ComicDownloadPaths.comicFolder(root, comic: comic.identity)
        try await wait("staging discarded") {
            ((try? FileManager.default.contentsOfDirectory(atPath: comicFolder.path)) ?? []) == [folder.lastPathComponent]
        }
    }

}
