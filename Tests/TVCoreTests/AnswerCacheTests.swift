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

@Test func keptAnswerComesBackWithItsFetchTime() throws {
    let (cache, root) = fresh()
    defer { try? FileManager.default.removeItem(at: root) }
    let at = Date(timeIntervalSince1970: 1_797_000_000)
    #expect(cache.kept(TMDBCatalog.Page.self, for: "k") == nil)
    #expect(cache.store(page, for: "k", fetched: at))
    let kept = try #require(cache.kept(TMDBCatalog.Page.self, for: "k"))
    #expect(kept.value.items.map(\.name) == ["此刻的生活"])
    #expect(abs(kept.fetched.timeIntervalSince1970 - at.timeIntervalSince1970) <= 1e-6)
    #expect(kept.age(at.addingTimeInterval(90)) == 90)
    // Another shape doesn't decode into a wrong value.
    #expect(cache.kept([String].self, for: "k") == nil)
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
