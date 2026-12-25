import Foundation
import Testing
@testable import TVCore

private func temporaryStore() throws -> SearchResultStore {
    try SearchResultStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("search-store-\(UUID().uuidString)/SearchResults.sqlite"))
}

private func cards(_ prefix: String, _ count: Int, synopsis: String = "") -> [Video] {
    (0..<count).map { Video(id: "\(prefix)-\($0)", name: "\(prefix) \($0)", synopsis: synopsis) }
}

private func site(_ key: String) -> Site { Site(key: key, name: key, type: 1, api: "https://\(key).invalid", raw: [:]) }

@Test func storeStreamsAnswersAndReadsPagesInOrder() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    let run = try #require(store.begin(owner: "a", keyword: "k", identity: "s"))
    store.append(run: run, source: "one", page: 1, videos: cards("p1", 3), answer: (1, nil, 4))
    store.append(run: run, source: "two", page: 1, videos: [], answer: (2, "failed", 1))
    store.append(run: run, source: "one", page: 2, videos: cards("p2", 2))
    #expect(store.videos(run: run, source: "one").map(\.id) == ["p1-0", "p1-1", "p1-2", "p2-0", "p2-1"])
    #expect(store.videos(run: run, source: "one", from: 2).map(\.id) == ["p2-0", "p2-1"])
    #expect(store.videos(run: run, source: "two").isEmpty)
    // Not finished: a repeated search can't use it yet.
    #expect(store.reusable(owner: "a", keyword: "k", identity: "s") == nil)
    store.finish(run: run)
    let hit = try #require(store.reusable(owner: "a", keyword: "k", identity: "s"))
    #expect(hit.run == run)
    #expect(hit.answers == [.init(source: "one", error: nil, pageCount: 4), .init(source: "two", error: "failed", pageCount: 1)])
    // Other words, another subscription or another model's runs are never reused.
    #expect(store.reusable(owner: "a", keyword: "other", identity: "s") == nil)
    #expect(store.reusable(owner: "a", keyword: "k", identity: "other") == nil)
    #expect(store.reusable(owner: "b", keyword: "k", identity: "s") == nil)
    #expect(store.reusable(owner: "a", keyword: "k", identity: "s", now: Date().addingTimeInterval(301)) != nil)
    #expect(store.reusable(owner: "a", keyword: "k", identity: "s", now: Date().addingTimeInterval(601)) == nil)
}

@Test func aNewSearchDeletesTheOwnersRunsARepeatCannotUse() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    let start = Date()
    var runs: [Int] = []
    for index in 0..<8 {
        let run = try #require(store.begin(owner: "a", keyword: "k\(index)", identity: "s", now: start.addingTimeInterval(Double(index))))
        store.append(run: run, source: "one", page: 1, videos: cards("k\(index)", 2), answer: (1, nil, 1))
        if index != 6 { store.finish(run: run) }
        runs.append(run)
    }
    let other = try #require(store.begin(owner: "b", keyword: "k", identity: "s", now: start))
    store.append(run: other, source: "one", page: 1, videos: cards("b", 2), answer: (1, nil, 1))
    // The ninth search of "a": its five newest complete runs stay (the unfinished one goes), "b"'s too.
    _ = store.begin(owner: "a", keyword: "k8", identity: "s", now: start.addingTimeInterval(9))
    for index in [2, 3, 4, 5, 7] { #expect(store.reusable(owner: "a", keyword: "k\(index)", identity: "s", now: start.addingTimeInterval(10)) != nil) }
    for index in [0, 1] { #expect(store.reusable(owner: "a", keyword: "k\(index)", identity: "s", now: start.addingTimeInterval(10)) == nil) }
    #expect(store.videos(run: runs[6], source: "one").isEmpty)
    #expect(store.videos(run: other, source: "one").count == 2)
    // Five minutes on, a new search deletes them all.
    _ = store.begin(owner: "a", keyword: "later", identity: "s", now: start.addingTimeInterval(400))
    #expect(store.counts().runs == 2)
    store.discard(owner: "a")
    store.discard(owner: "b")
    #expect(store.counts() == (0, 0))
}

@Test func shrinkingTheFileKeepsTheRunsOnScreen() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    let padding = String(repeating: "x", count: 4000)
    var runs: [Int] = []
    for owner in ["a", "b", "c"] {
        let run = try #require(store.begin(owner: owner, keyword: "k", identity: "s"))
        store.append(run: run, source: "one", page: 1, videos: cards(owner, 300, synopsis: padding), answer: (1, nil, 1))
        runs.append(run)
    }
    store.discard(owner: "b")
    let shown = try #require(store.begin(owner: "b", keyword: "k2", identity: "s"))
    store.append(run: shown, source: "one", page: 1, videos: cards("b2", 300, synopsis: padding), answer: (1, nil, 1))
    #expect(store.usedBytes > 4 << 20)
    store.shrink(to: 1 << 20)
    // Every model's current run stays, however full the file is.
    #expect(store.videos(run: runs[0], source: "one").count == 300)
    #expect(store.videos(run: runs[2], source: "one").count == 300)
    #expect(store.videos(run: shown, source: "one").count == 300)
}

@Test func memoryWindowScalesWithTheDevice() {
    #expect(SearchPayloadBudget.window(physicalMemory: 8 << 30).bytes == 64 << 20)
    #expect(SearchPayloadBudget.window(physicalMemory: 8 << 30).items == 24_000)
    #expect(SearchPayloadBudget.window(physicalMemory: 3 << 30).bytes == 32 << 20)
    #expect(SearchPayloadBudget.window(physicalMemory: 1 << 30).bytes == 16 << 20)
}

@MainActor @Test func answersPastTheMemoryWindowWaitOnDisk() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    let model = SearchModel(store: store)
    model.beginRun("k", identity: "s")
    let first = SearchSourceResult(site: site("one"), page: CatalogPage(videos: cards("one", 20), pageCount: 1), error: nil)
    let cost = SearchPayloadBudget.cost(first)
    // Room for the first answer and a few small ones, not for a second answer of 20 cards.
    model.payloadBudget = SearchPayloadBudget(maximumBytes: cost.bytes + 4096, maximumItems: 1000)
    model.record(first)
    model.record(SearchSourceResult(site: site("two"), page: CatalogPage(videos: cards("two", 20) + cards("two", 1), pageCount: 3), error: nil))
    model.record(SearchSourceResult(site: site("three"), page: nil, error: "failed"))
    #expect(model.results.count == 3)
    #expect(model.results[1].page?.videos.isEmpty == true)
    #expect(model.results[1].page?.pageCount == 3)
    #expect(model.matches.map(\.id) == ["one", "two"])
    // Counted (one card per id) and listed as if in memory; the source's chip reads them back.
    #expect(model.videoCount == 40)
    #expect(model.videoCount(for: "two") == 20)
    #expect(model.videos(for: "two").map(\.id) == cards("two", 20).map(\.id))
    #expect(model.complete(model.results[1]).page?.videos.count == 20)
    #expect(model.failures.map(\.id) == ["three"])
    #expect(model.resultLimitMessage != nil)
    #expect(model.payloadBudget.used.bytes <= model.payloadBudget.maximumBytes)
}

@MainActor @Test func cardsLeaveRoomForEverySourceThatWaitsOnDisk() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    let model = SearchModel(store: store)
    model.beginRun("k", identity: "s")
    let one = SearchSourceResult(site: site("s0"), page: CatalogPage(videos: cards("s0", 20), pageCount: 1), error: nil)
    // Cards fill the window (its item cap) after 14 answers; the 50 sources after them must still be listed, not dropped.
    model.payloadBudget = SearchPayloadBudget(maximumBytes: SearchPayloadBudget.cost(one).bytes * 24, maximumItems: 400)
    for index in 0..<64 {
        model.record(SearchSourceResult(site: site("s\(index)"), page: CatalogPage(videos: cards("s\(index)", 20), pageCount: 1),
                                        error: nil))
    }
    #expect(model.results.count == 64)
    #expect(model.failures.isEmpty)
    #expect(model.videoCount == 64 * 20)
    #expect(model.videos(for: "s63").count == 20)
    #expect(model.payloadBudget.used.bytes <= model.payloadBudget.maximumBytes)
}

@MainActor @Test func anAnswerLargerThanTheWholeWindowIsStillRefused() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    let model = SearchModel(store: store)
    model.beginRun("k", identity: "s")
    model.payloadBudget = SearchPayloadBudget(maximumBytes: 8192, maximumItems: 1000)
    model.record(SearchSourceResult(site: site("huge"), page: CatalogPage(videos: cards("huge", 5, synopsis: String(repeating: "x", count: 9000))), error: nil))
    #expect(model.results.first?.error != nil)
    #expect(model.matches.isEmpty)
}

@MainActor @Test func modelsShareTheStoreWithoutSeeingEachOthersRuns() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    var model: SearchModel? = SearchModel(store: store)
    model?.beginRun("k", identity: "s")
    model?.record(SearchSourceResult(site: site("one"), page: CatalogPage(videos: cards("one", 3)), error: nil))
    #expect(store.counts().videos == 3)
    // A model that goes away takes its runs with it.
    model = nil
    #expect(store.counts() == (0, 0))
}

@Test func aRepeatedSearchReadsOnlyTheFirstPageBack() throws {
    let store = try temporaryStore()
    defer { Database.remove(store.url) }
    let run = try #require(store.begin(owner: "a", keyword: "k", identity: "s"))
    store.append(run: run, source: "one", page: 1, videos: cards("p1", 2), answer: (1, nil, 3))
    store.append(run: run, source: "one", page: 2, videos: cards("p2", 2))
    store.finish(run: run)
    // The repeated search takes the first page alone, and the spilled second page goes, so
    // paging can ask for it again instead of finding it already read.
    #expect(store.videos(run: run, source: "one", through: 1).map(\.id) == ["p1-0", "p1-1"])
    store.discardPages(run: run, source: "one", after: 1)
    #expect(store.videos(run: run, source: "one").map(\.id) == ["p1-0", "p1-1"])
    // Rewriting a page with fewer cards leaves none of the old page behind.
    store.append(run: run, source: "one", page: 2, videos: cards("p2", 2))
    store.append(run: run, source: "one", page: 2, videos: cards("new", 1))
    #expect(store.videos(run: run, source: "one", from: 2).map(\.id) == ["new-0"])
}

/// A second copy of the app deleted the file under the first, which then stored no more answers.
@Test func aNewLaunchLeavesARunningCopysSearches() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("search-old-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let own = ProcessInfo.processInfo.processIdentifier
    for name in ["SearchResults.sqlite", "SearchResults.sqlite-wal", "SearchResults-11.sqlite", "SearchResults-11.sqlite-wal", "SearchResults-22.sqlite",
                 "SearchResults-\(own).sqlite", "Lookups.sqlite"] {
        try Data().write(to: folder.appendingPathComponent(name))
    }
    SearchResultStore.removeOld(in: folder) { $0 == 22 || $0 == own }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Lookups.sqlite", "SearchResults-22.sqlite"])
}
