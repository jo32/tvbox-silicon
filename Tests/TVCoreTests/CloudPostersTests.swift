import Foundation
import Testing
@testable import TVCore

@Suite struct CloudPostersTests {
    private func results(_ items: [(String, String, String?, Int?, Int)]) -> [TMDBMatch.SearchResult] {
        let json = items.map { type, name, original, year, id in
            """
            {"mediaType":"\(type)","id":\(id),"name":"\(name)","originalName":\(original.map { "\"\($0)\"" } ?? "null"),\
            "year":\(year.map(String.init) ?? "null"),"poster":"https://images.tmdb.org/t/p/w342/\(id).jpg","sources":0}
            """
        }
        return try! JSONDecoder().decode([TMDBMatch.SearchResult].self, from: Data("[\(json.joined(separator: ","))]".utf8))
    }

    @Test func picksTheTitleInAYearThatFits() {
        let found = results([("movie", "小城良方外传", nil, 2026, 1), ("tv", "小城良方", "小城良方", 2026, 2)])
        #expect(CloudPosters.best(found, for: MediaName("小城良方（2026）", isFile: false))?.id == 2)
        // Another year is another work.
        #expect(CloudPosters.best(results([("movie", "Dune", "Dune", 1984, 3)]), for: MediaName("Dune.2021.2160p", isFile: false)) == nil)
        #expect(CloudPosters.best(results([("movie", "Dune", "Dune", 1984, 3), ("movie", "沙丘", "Dune", 2021, 4)]),
                                  for: MediaName("Dune.2021.2160p", isFile: false))?.id == 4)
    }

    @Test func seriesPreferShowsAndTraditionalMatchesSimplified() {
        let found = results([("movie", "三体", "三体", 2024, 5), ("tv", "三体", "三体", 2023, 6)])
        #expect(CloudPosters.best(found, for: MediaName("三體 S01", isFile: false))?.id == 6)
        #expect(CloudPosters.best(found, for: MediaName("三体", isFile: false))?.id == 5)
    }

    @Test func aNameThatIsOnlyAPrefixNeedsItsYear() {
        let found = results([("tv", "庆余年 第二季花絮", nil, 2024, 7)])
        #expect(CloudPosters.best(found, for: MediaName("庆余年", isFile: false)) == nil)
        #expect(CloudPosters.best(found, for: MediaName("庆余年 2024", isFile: false))?.id == 7)
    }

    @Test func aLatinNameTakesTheFirstResultWhenTheYearAgrees() {
        let found = results([("tv", "葬送的芙莉莲", "葬送のフリーレン", 2023, 8), ("movie", "Other", nil, 2020, 9)])
        #expect(CloudPosters.best(found, for: MediaName("Sousou no Frieren (2023)", isFile: false))?.id == 8)
        #expect(CloudPosters.best(found, for: MediaName("Sousou no Frieren", isFile: false)) == nil)
        // A Chinese name never falls back on a result that isn't it.
        #expect(CloudPosters.best(results([("tv", "别的", nil, 2023, 10)]), for: MediaName("葬送 (2023)", isFile: false)) == nil)
    }

    @Test func asksOncePerNameAndKeepsTheAnswer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Counter()
        let found = results([("tv", "小城良方", nil, 2026, 2)])
        let posters = CloudPosters(database: LookupDatabase.open(url: folder.appending(path: "lookups.sqlite")), spacing: .milliseconds(1)) { _ in
            await calls.add(); try await Task.sleep(for: .milliseconds(50)); return found
        }
        let name = MediaName("小城良方（2026）", isFile: false)
        async let first = posters.work(for: name)
        async let second = posters.work(for: name)
        let (a, b) = await (first, second)
        #expect(a?.id == 2 && b?.id == 2)
        #expect(await posters.work(for: name)?.id == 2)
        #expect(await calls.value == 1)
        // Nothing found is kept too, so the wall doesn't ask again on every visit.
        let missing = MediaName("没有这部片", isFile: false)
        #expect(await posters.work(for: missing) == nil)
        if case .some(.none) = await posters.kept(missing) {} else { Issue.record("nothing found isn't kept") }
        // Category and season folders never ask.
        #expect(await posters.work(for: MediaName("电影", isFile: false)) == nil)
        #expect(await posters.work(for: MediaName("Season 1", isFile: false)) == nil)
        #expect(await calls.value == 2)
    }

    /// A work the viewer chose by hand (#6232) is asked for once, by its id; a failure keeps nothing.
    @Test func aChosenWorkIsAskedForOnceAndAFailureIsNotKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Counter()
        let posters = CloudPosters(database: LookupDatabase.open(url: folder.appending(path: "lookups.sqlite")), spacing: .milliseconds(1)) { _ in
            Issue.record("a chosen work is never searched for"); return []
        }
        struct Offline: Error {}
        #expect(await posters.work(chosen: .tv, id: 7, season: 1) { _, _, _ in throw Offline() } == nil)
        let details: @Sendable (TMDBMatch.MediaType, Int, Int?) async throws -> CloudPosters.Work = { type, id, _ in
            await calls.add()
            return CloudPosters.Work(mediaType: type, id: id, name: "倩女幽魂", year: 2003, poster: nil)
        }
        #expect(await posters.work(chosen: .tv, id: 7, season: 1, details: details)?.year == 2003)
        #expect(await posters.work(chosen: .tv, id: 7, season: 1, details: details)?.name == "倩女幽魂")
        #expect(await calls.value == 1)
        // A film and a series can share a number.
        #expect(await posters.work(chosen: .movie, id: 7, season: nil, details: details)?.mediaType == .movie)
        #expect(await calls.value == 2)
    }

    @Test func aCardThatLeavesGivesUpItsTurnAndFailuresAreNotKept() async {
        let calls = Counter()
        let posters = CloudPosters(database: LookupDatabase.open(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".sqlite")),
                                   spacing: .seconds(30)) { _ in await calls.add(); throw URLError(.notConnectedToInternet) }
        // The first search starts at once and fails: nothing is kept for it.
        #expect(await posters.work(for: MediaName("三体", isFile: false)) == nil)
        #expect(await posters.kept(MediaName("三体", isFile: false)) == nil)
        // The next waits its turn; cancelled meanwhile, it never asks.
        let waiting = Task { await posters.work(for: MediaName("繁花", isFile: false)) }
        try? await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        #expect(await waiting.value == nil)
        #expect(await calls.value == 1)
    }

    @Test func cancelledCardsDoNotDelayLaterPosters() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Counter()
        // Room enough that cancelling 20 queued cards always beats the next turn, even under a full parallel test run.
        let posters = CloudPosters(database: LookupDatabase.open(url: folder.appending(path: "lookups.sqlite")), spacing: .seconds(2)) { query in
            await calls.add()
            return results([("tv", query, query, 2026, 1)])
        }
        // First lookup consumes one real slot.
        #expect(await posters.work(for: MediaName("多喜一家人", isFile: false))?.name == "多喜一家人")
        // 20 cards queue up as if the viewer scrolled past or left a folder, then cancel before their turn.
        let abandoned = (1...20).map { index in
            Task { await posters.work(for: MediaName("剧集\(index)", isFile: false)) }
        }
        try? await Task.sleep(for: .milliseconds(15))
        for task in abandoned { task.cancel() }
        for task in abandoned { #expect(await task.value == nil) }
        // The next visible card only waits the one real spacing interval, not 20 phantom slots (40 s+).
        let start = ContinuousClock.now
        let found = await posters.work(for: MediaName("小欢喜", isFile: false))
        let elapsed = ContinuousClock.now - start
        #expect(found?.name == "小欢喜")
        #expect(elapsed < .seconds(4))
        #expect(await calls.value == 2)
    }

    @Test func episodesSharingOneTitleCoalesceWithoutConsumingExtraSlots() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Counter()
        let posters = CloudPosters(database: LookupDatabase.open(url: folder.appending(path: "lookups.sqlite")), spacing: .milliseconds(80)) { query in
            await calls.add()
            try? await Task.sleep(for: .milliseconds(20))
            return results([("tv", query, query, 2026, 42)])
        }
        // Seed the pacing gate so the episode burst arrives while waiting for the next slot.
        #expect(await posters.work(for: MediaName("繁花", isFile: false))?.name == "繁花")
        let start = ContinuousClock.now
        let works = await withTaskGroup(of: CloudPosters.Work?.self) { group in
            for episode in 1...12 {
                group.addTask {
                    await posters.work(for: MediaName(title: "多喜一家人", season: 1, episode: episode))
                }
            }
            var list: [CloudPosters.Work?] = []
            for await work in group { list.append(work) }
            return list
        }
        // A follow-up distinct title should also start after just one more slot, not 12.
        let next = await posters.work(for: MediaName("小欢喜", isFile: false))
        let elapsed = ContinuousClock.now - start
        #expect(works.allSatisfy { $0?.name == "多喜一家人" })
        #expect(next?.name == "小欢喜")
        #expect(await calls.value == 3)
        #expect(elapsed < .milliseconds(600))
    }

    @Test func cloudPosterFindsAreRowsCappedByAge() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "lookups-\(UUID().uuidString).sqlite")
        let database = LookupDatabase.open(url: url)
        defer { Database.remove(url) }
        let calls = Counter()
        let posters = CloudPosters(database: database, spacing: .milliseconds(0)) { query in
            await calls.add()
            return results([("tv", query, nil, 2026, 1)])
        }
        #expect(await posters.work(for: MediaName("繁花 (2026)", isFile: false))?.name == "繁花")
        // Kept in the file: a new instance (the next launch) answers without asking.
        _ = await posters.count() // the row's write has run
        let again = CloudPosters(database: LookupDatabase.open(url: url), spacing: .milliseconds(0)) { _ in Issue.record("asked again"); return [] }
        #expect(await again.work(for: MediaName("繁花 (2026)", isFile: false))?.name == "繁花")
        #expect(await calls.value == 1)
        // The cap: the newest `limit` rows stay.
        try #require(database).write { db in
            for index in 0..<(CloudPosters.limit + 10) {
                try db.execute("INSERT INTO cloud_posters(key, saved, work) VALUES (?, ?, NULL)", [.text("k\(index)"), .real(Double(index))])
            }
        }
        _ = await posters.work(for: MediaName("小欢喜 (2026)", isFile: false))
        #expect(await posters.count() == CloudPosters.limit)
        #expect(await posters.kept(MediaName("繁花 (2026)", isFile: false)) != nil)
    }
}

private actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}
