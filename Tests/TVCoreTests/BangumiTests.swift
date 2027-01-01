import Foundation
import os
import Testing
@testable import TVCore

/// A Bangumi in memory: answers by "METHOD path" and keeps what it was sent.
private final class FakeBangumi: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: (Int, Any)]
    private var seen: [URLRequest] = []
    init(_ answers: [String: (Int, Any)]) { self.answers = answers }
    var requests: [URLRequest] { lock.withLock { seen } }
    var writes: [(method: String, body: [String: Int])] {
        requests.filter { $0.url!.path.contains("/users/-/") }
            .map { ($0.httpMethod!, (try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Int]) ?? [:]) }
    }
    var transport: BangumiClient.Transport {
        { request in
            let (status, object) = self.lock.withLock { () -> (Int, Any) in
                self.seen.append(request)
                return self.answers["\(request.httpMethod!) \(request.url!.path)"] ?? (404, [:])
            }
            return (try JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private func row(_ id: Int, _ name: String, cn: String = "", aliases: [String] = [], author: String? = nil, platform: String = "漫画", series: Bool = true,
                 score: Double = 7, votes: Int = 10, eps: Int = 0) -> [String: Any] {
    var box: [[String: Any]] = []
    if !aliases.isEmpty { box.append(["key": "别名", "value": aliases.map { ["v": $0] }]) }
    if let author { box.append(["key": "作者", "value": author]) }
    return ["id": id, "name": name, "name_cn": cn, "platform": platform, "series": series, "infobox": box, "rating": ["score": score, "total": votes], "eps": eps, "volumes": 0]
}
private func subjects(_ rows: [String: Any]...) -> [Bangumi.Subject] { rows.compactMap(Bangumi.Subject.init) }
private let comic = ReadingCommunity.Book(MangaComic(id: "1", sourceKey: "s", title: "五彩斑斕的灰", subtitle: "", cover: "", tags: [], description: ""))
private let user = BangumiUser(token: "t", username: "me", nickname: "Me")

@Test func bangumiProgressOnlyMovesForward() {
    let book = subjects(row(1, "a", eps: 20))[0]
    #expect(Bangumi.change(from: nil, to: .init(chapter: 5), subject: book) == ["type": 3, "ep_status": 5])
    #expect(Bangumi.change(from: nil, to: .init(), subject: book) == ["type": 3])
    #expect(Bangumi.change(from: .init(status: .reading, chapter: 9), to: .init(chapter: 5), subject: book) == nil)
    #expect(Bangumi.change(from: .init(status: .planned), to: .init(chapter: 5), subject: book) == ["type": 3, "ep_status": 5])
    #expect(Bangumi.change(from: .init(status: .reading), to: .init(chapter: 99), subject: book) == ["ep_status": 20])
    #expect(Bangumi.change(from: .init(status: .finished), to: .init(chapter: 5), subject: book) == nil)
    #expect(Bangumi.change(from: .init(status: .dropped), to: .init(chapter: 5), subject: book) == nil)
}

@Test func bangumiSignsOutWhenItsTokenStopsWorking() async {
    let server = FakeBangumi(["POST /v0/search/subjects": (200, ["data": [row(7, "五彩斑斓的灰")]]), "GET /v0/users/me/collections/7": (401, [:])])
    let store = MemoryBangumiUserStore(user)
    let client = BangumiClient(store: store, transport: server.transport)
    await #expect(throws: BangumiClient.Failure.refused) { try await client.read(comic, place: .init(chapter: 4)) }
    #expect(store.load() == nil)
}

// MARK: Anime

private func animeShelf(_ request: URLRequest) -> (type: Int, limit: Int)? {
    guard let url = request.url, url.path == "/v0/users/me/collections",
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
    func item(_ name: String) -> Int { items.first { $0.name == name }?.value.flatMap(Int.init) ?? 0 }
    return item("subject_type") == 2 ? (item("type"), item("limit")) : nil
}

@Test func bangumiPlannedAnimeKeepsTheTotalAndLeavesWatchingAlone() async throws {
    for available in [true, false] {
        let client = BangumiClient(store: MemoryBangumiUserStore(user)) { request in
            var status = 200, answer: [String: Any] = ["total": 0, "data": []]
            if let shelf = animeShelf(request) {
                if shelf.type == 1 {
                    if !available { status = 503 }
                    let rows = [7, 8].map { ["type": 1, "subject": row($0, "A")] as [String: Any] }
                    answer = ["total": 42, "data": Array(rows.prefix(shelf.limit))]
                } else if shelf.type == 3 {
                    answer = ["total": 1, "data": [["type": 3, "subject": row(9, "B")] as [String: Any]]]
                }
            }
            return (try JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let overview = try await client.overview()
        #expect(overview.watching.map(\.id) == [9])
        #expect(overview.toWatch.map(\.id) == (available ? [7, 8] : []))
        #expect(overview.animeCounts[.planned] == (available ? 42 : nil))
    }
}

@Test func bangumiLateShelfCannotSignOutAnotherAccount() async throws {
    let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
    let server = FakeBangumi(["GET /v0/me": (200, ["username": "other"]), "GET /v0/users/me/collections": (200, ["data": []])])
    let client = BangumiClient(store: MemoryBangumiUserStore(user)) { request in
        if animeShelf(request)?.type == 1 {
            started.continuation.yield(())
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        return try await server.transport(request)
    }
    let old = Task {
        defer { started.continuation.finish() }
        return try? await client.overview()
    }
    var iterator = started.stream.makeAsyncIterator()
    try #require(await iterator.next() != nil)
    await client.signOut()
    let signed = try await client.signIn(token: "new")
    release.continuation.finish()
    #expect(await old.value == nil)
    #expect(await client.user == signed)
}

/// Bangumi with anime: a search, each entry's episodes, and what its viewer has collected.
private final class FakeAnime: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [(String, String)] = []
    let subjects: [[String: Any]], episodes: [Int: [[String: Any]]], collected: [Int: Int]
    init(_ subjects: [[String: Any]], episodes: [Int: [[String: Any]]], collected: [Int: Int] = [:]) { self.subjects = subjects; self.episodes = episodes; self.collected = collected }
    /// "METHOD path body" of everything written.
    var writes: [String] { lock.withLock { seen.map { $0.0 + " " + $0.1 } } }
    var client: BangumiClient {
        BangumiClient(store: MemoryBangumiUserStore(BangumiUser(token: "t", username: "me", nickname: "me"))) { request in
            let path = request.url!.path, items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func item(_ name: String) -> Int { items.first { $0.name == name }?.value.flatMap(Int.init) ?? 0 }
            var status = 200, answer: Any = [String: Any]()
            if path.hasSuffix("/search/subjects") { answer = ["data": self.subjects] }
            else if path.hasSuffix("/v0/episodes") { answer = ["data": Array((self.episodes[item("subject_id")] ?? []).dropFirst(item("offset")).prefix(item("limit")))] }
            else if path.contains("/users/-/") {
                self.lock.withLock { self.seen.append((request.httpMethod! + " " + path.replacingOccurrences(of: "/v0/users/-/collections/", with: ""), String(decoding: try! JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: request.httpBody!), options: .sortedKeys), as: UTF8.self))) }
                status = 204
            } else if let type = Int(request.url!.lastPathComponent).flatMap({ self.collected[$0] }) { answer = ["type": type] }
            else { status = 404 }
            return (try JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}
private func anime(_ id: Int, _ name: String, _ date: String, platform: String = "TV", eps: Int = 12) -> [String: Any] {
    ["id": id, "name": name, "name_cn": "", "date": date, "platform": platform, "eps": eps]
}
/// Weekly from `day` April 2020 on, with ids from `id`.
private func weekly(_ id: Int, from day: Int, count: Int = 4, sort: Int = 1) -> [[String: Any]] {
    (0..<count).map { index -> [String: Any] in
        let date = String(format: "2020-04-%02d", day + index * 7)
        return ["id": id + index, "ep": index + 1, "sort": sort + index, "airdate": date]
    }
}

@Test func bangumiFindsTheSeasonAnEpisodeAiredIn() async throws {
    // The second half of a season has its own entry, its episodes counted from 1 there; its shorts air with it.
    let server = FakeAnime([anime(1, "進撃の巨人", "2013-04-07"), anime(2, "進撃の巨人 Season 3 Part.2", "2020-04-05"), anime(3, "進撃の巨人 ちみキャラ", "2020-04-05", platform: "WEB"), anime(4, "進撃!巨人中学校", "2020-04-05")],
                           episodes: [2: weekly(20, from: 5, sort: 50), 3: weekly(30, from: 5), 4: weekly(40, from: 5)])
    try await server.client.watched(.init(names: ["進撃の巨人", "进击的巨人"], date: "2020-04-12", season: 3, number: 14, absolute: 51))
    #expect(server.writes == [#"POST 2 {"type":3}"#, #"PATCH 2/episodes {"episode_id":[21],"type":2}"#])
}

@Test func bangumiWatchedLeavesFinishedAndDroppedAlone() async throws {
    for (status, writes) in [(1, 2), (2, 0), (3, 1), (4, 2), (5, 0)] {
        let server = FakeAnime([anime(1, "ダンジョン飯", "2020-04-05")], episodes: [1: weekly(10, from: 5)], collected: [1: status])
        try await server.client.watched(.init(names: ["ダンジョン飯"], date: "2020-04-05"))
        #expect(server.writes.count == writes)
        if writes == 2 { #expect(server.writes[0] == #"PATCH 1 {"type":3}"#) }
    }
}

@Test func bangumiWatchedTakesNothingItIsntSureOf() async throws {
    // Another work, the wrong day, and a day when a whole season came out at once under numbers that don't fit.
    let other = FakeAnime([anime(1, "別の作品", "2020-04-05")], episodes: [1: weekly(10, from: 5)])
    try await other.client.watched(.init(names: ["ダンジョン飯"], date: "2020-04-05"))
    #expect(other.writes.isEmpty)
    let late = FakeAnime([anime(1, "ダンジョン飯", "2020-04-05")], episodes: [1: weekly(10, from: 5)])
    try await late.client.watched(.init(names: ["ダンジョン飯"], date: "2021-01-05", season: 2))
    #expect(late.writes.isEmpty)
    let once = (0..<4).map { index -> [String: Any] in ["id": 10 + index, "ep": index + 1, "sort": index + 1, "airdate": "2020-04-05"] }
    let dropped = FakeAnime([anime(1, "ダンジョン飯", "2020-04-05")], episodes: [1: once])
    try await dropped.client.watched(.init(names: ["ダンジョン飯"], date: "2020-04-05", season: 2, number: 30, absolute: 54))
    #expect(dropped.writes.isEmpty)
    try await dropped.client.watched(.init(names: ["ダンジョン飯"], date: "2020-04-05", number: 3))
    #expect(dropped.writes.last == #"PATCH 1/episodes {"episode_id":[12],"type":2}"#)
}
