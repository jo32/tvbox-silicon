import Foundation
import Testing
@testable import TVCore

private struct Probe: Error {}

private func fresh() -> (AnswerCache, URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    return (AnswerCache(media: MediaCache(root: root)), root)
}

private let page = TMDBCatalog.Page(items: [TMDBCatalog.Item(id: 1, mediaType: .tv, name: "此刻的生活", originalName: "", year: 2026,
                                                            overview: "", poster: nil, backdrop: nil, rating: 8.1, genreIDs: [18])],
                                    page: 1, totalPages: 1)

/// Counts calls, for checking what `refresh` asked for.
private actor Calls {
    var count = 0
    func add() { count += 1 }
}

@Test func incompleteAnswerHeaderIsTreatedAsACacheMiss() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }

    let media = MediaCache(root: root)
    let cache = AnswerCache(media: media)
    var incomplete = Data("YXA1".utf8)
    incomplete.append(contentsOf: [UInt8](repeating: 0, count: 8))

    #expect(incomplete.count == 12)
    #expect(media.store(incomplete, for: "incomplete", kind: .catalog, scope: AnswerCache.scope, ttl: 60, ticket: media.ticket()))
    #expect(cache.fetchedDate("incomplete") == nil)
}

@Test func keptAnswerComesBackWithItsFetchTime() throws {
    let (cache, root) = fresh()
    defer { try? FileManager.default.removeItem(at: root) }
    let at = Date(timeIntervalSince1970: 1_797_000_000)
    #expect(cache.kept(TMDBCatalog.Page.self, for: "k") == nil)
    #expect(cache.store(page, for: "k", fetched: at))
    #expect(cache.fetchedDate("k") == at)
    let kept = try #require(cache.kept(TMDBCatalog.Page.self, for: "k"))
    #expect(kept.value.items.map(\.name) == ["此刻的生活"])
    #expect(abs(kept.fetched.timeIntervalSince1970 - at.timeIntervalSince1970) <= 1e-6)
    #expect(kept.age(at.addingTimeInterval(90)) == 90)
    // Another shape doesn't decode into a wrong value.
    #expect(cache.kept([String].self, for: "k") == nil)
}

@Test func refreshSkipsAFreshAnswerAndAsksForAStaleOne() async throws {
    let (cache, root) = fresh()
    defer { try? FileManager.default.removeItem(at: root) }
    let calls = Calls()
    let now = Date()
    cache.store(["old"], for: "k", fetched: now.addingTimeInterval(-60))
    let skipped = await cache.refresh("k", freshFor: 300, now: now) { await calls.add(); return ["new"] }
    guard case .fresh = skipped else { Issue.record("asked again within freshFor"); return }
    #expect(await calls.count == 0)
    let forced = await cache.refresh("k", freshFor: 300, force: true, now: now) { await calls.add(); return ["forced"] }
    guard case .fetched(let value) = forced else { Issue.record("force didn't ask"); return }
    #expect(value == ["forced"])
    // Older than freshFor: asked, and the new answer is kept.
    let later = await cache.refresh("k", freshFor: 300, now: now.addingTimeInterval(600)) { await calls.add(); return ["new"] }
    guard case .fetched = later else { Issue.record("stale answer not refreshed"); return }
    #expect(await calls.count == 2)
    #expect(cache.kept([String].self, for: "k")?.value == ["new"])
}

@Test func failedRefreshKeepsTheKeptAnswer() async throws {
    let (cache, root) = fresh()
    defer { try? FileManager.default.removeItem(at: root) }
    let at = Date().addingTimeInterval(-3600)
    cache.store(page, for: "k", fetched: at)
    let outcome = await cache.refresh("k", freshFor: 300) { () async throws -> TMDBCatalog.Page in throw Probe() }
    guard case .failed = outcome else { Issue.record("failure not reported"); return }
    let kept = try #require(cache.kept(TMDBCatalog.Page.self, for: "k"))
    #expect(kept.value.items.first?.id == 1)
    #expect(abs(kept.fetched.timeIntervalSince1970 - at.timeIntervalSince1970) <= 1e-6)
    // With nothing kept a failure is just a failure.
    let none = await cache.refresh("other", freshFor: 300) { () async throws -> [String] in throw Probe() }
    guard case .failed = none else { Issue.record("failure not reported"); return }
    #expect(cache.kept([String].self, for: "other") == nil)
}

@Test func keysKeepLanguagesAndListsApart() {
    let (cache, root) = fresh()
    defer { try? FileManager.default.removeItem(at: root) }
    let chinese = AnswerCache.discoverKey("catalog.trending", language: "zh-CN")
    let english = AnswerCache.discoverKey("catalog.trending", language: "en-US")
    let other = AnswerCache.discoverKey("catalog.netflix", language: "zh-CN")
    #expect(Set([chinese, english, other]).count == 3)
    cache.store(["中文"], for: chinese)
    cache.store(["English"], for: english)
    #expect(cache.kept([String].self, for: chinese)?.value == ["中文"])
    #expect(cache.kept([String].self, for: english)?.value == ["English"])
    #expect(cache.kept([String].self, for: other) == nil)
    cache.remove(chinese)
    #expect(cache.kept([String].self, for: chinese) == nil)
    #expect(cache.kept([String].self, for: english) != nil)
}

@Test func answersAreCompressedAndClearedWithTheMediaCache() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let media = MediaCache(root: root)
    let cache = AnswerCache(media: media)
    let big = Array(repeating: page.items[0], count: 200)
    #expect(cache.store(big, for: "big"))
    let json = try JSONEncoder().encode(big)
    let stored = try #require(media.data(for: "big", kind: .catalog, scope: AnswerCache.scope))
    #expect(stored.count < json.count / 5)
    media.clear()
    #expect(cache.kept([TMDBCatalog.Item].self, for: "big") == nil)
    // A clear while a fetch was under way: its answer isn't kept.
    let before = media.ticket()
    media.clear()
    #expect(!cache.store(page, for: "late", ticket: before))
}

@Test func expiredAnswersAreGone() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let media = MediaCache(root: root)
    let cache = AnswerCache(media: media, keep: 1)
    cache.store(["x"], for: "k")
    #expect(media.data(for: "k", kind: .catalog, scope: AnswerCache.scope, now: Date().addingTimeInterval(5)) == nil)
}
