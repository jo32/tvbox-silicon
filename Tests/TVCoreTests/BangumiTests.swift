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

@Test func bangumiFindsABookByAnyOfItsNames() {
    let rows = subjects(row(1, "タイカの理性", cn: "大河的理性", aliases: ["泰卡的理性"]), row(2, "カラフルグレー", cn: "五彩斑斓的灰"))
    #expect(Bangumi.match(title: "泰卡的理性", author: nil, isNovel: false, in: rows)?.id == 1)
    // Traditional and simplified are one name.
    #expect(Bangumi.match(title: "五彩斑斕的灰", author: nil, isNovel: false, in: rows)?.id == 2)
    #expect(Bangumi.match(title: "五彩斑斕", author: nil, isNovel: false, in: rows) == nil)
    // Without its subtitle, unless a spin-off could be meant too.
    let long = row(3, "最强阴阳师的异世界转生记 ～比起仆役的妖怪们怪物太弱了～")
    #expect(Bangumi.match(title: "最強陰陽師的異世界轉生記", author: nil, isNovel: false, in: subjects(long))?.id == 3)
    #expect(Bangumi.match(title: "最強陰陽師的異世界轉生記", author: nil, isNovel: false, in: subjects(long, row(4, "最强阴阳师的异世界转生记～外传～"))) == nil)
}

@Test func bangumiKeepsComicsNovelsAndVolumesApart() {
    let rows = subjects(row(1, "诡秘之主", platform: "漫画", votes: 900), row(2, "诡秘之主", author: "爱潜水的乌贼", platform: "小说"),
                        row(3, "诡秘之主", platform: "小说", series: false, votes: 5000))
    #expect(Bangumi.match(title: "诡秘之主", author: "爱潜水的乌贼", isNovel: true, in: rows)?.id == 2)
    #expect(Bangumi.match(title: "诡秘之主", author: nil, isNovel: true, in: rows)?.id == 2)
    #expect(Bangumi.match(title: "诡秘之主", author: nil, isNovel: false, in: rows)?.id == 1)
    // Another writer's novel of the same name isn't it.
    #expect(Bangumi.match(title: "重生", author: "张三", isNovel: true, in: subjects(row(4, "重生", author: "李四", platform: "小说"))) == nil)
}

@Test func bangumiPlaceComesFromTheChaptersNumber() {
    #expect(Bangumi.Place(title: "第12話", finished: true) == .init(chapter: 12))
    #expect(Bangumi.Place(title: "第12话 相遇", finished: false) == .init(chapter: 11))
    #expect(Bangumi.Place(title: "第一百二十章 夜", finished: true) == .init(chapter: 120))
    #expect(Bangumi.Place(title: "第3卷", finished: true) == .init(volume: 3))
    #expect(Bangumi.Place(title: "第1话", finished: false) == .init())
    #expect(Bangumi.Place(title: "番外", finished: true) == .init())
    #expect(Bangumi.Place(title: "卷08", finished: true) == .init(volume: 8))
    #expect(Bangumi.Place(title: "9.1", finished: true) == .init(chapter: 8))
    #expect(Bangumi.Place(title: "第53.5話", finished: false) == .init(chapter: 53))
}

@Test func bangumiCountsANovelsChaptersWithoutNumbers() {
    func book(_ titles: [String]) -> [NovelChapter] { titles.enumerated().map { NovelChapter(index: $0, title: $1, url: "", isVolume: $1.hasPrefix("卷一")) } }
    let named = book(["卷一 小丑", "绯红", "情况", "梅丽莎"])
    #expect(Bangumi.Place(named[2], in: named, finished: true) == .init(chapter: 2))
    #expect(Bangumi.Place(named[2], in: named, finished: false) == .init(chapter: 1))
    #expect(Bangumi.Place(named[2], in: nil, finished: true) == .init())
    // Among numbered chapters a notice says nothing.
    let numbered = book(["第1章", "第2章", "上架感言", "第3章"])
    #expect(Bangumi.Place(numbered[2], in: numbered, finished: true) == .init())
}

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

@Test func bangumiSignsInWithATokenItsServerKnows() async throws {
    let server = FakeBangumi(["GET /v0/me": (200, ["username": "me", "nickname": "Me"])])
    let store = MemoryBangumiUserStore()
    let client = BangumiClient(store: store, transport: server.transport)
    #expect(try await client.signIn(token: " t\n") == user)
    #expect(store.load() == user)
    #expect(server.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer t")
    await client.signOut()
    #expect(store.load() == nil)
    let refusing = BangumiClient(store: store, transport: FakeBangumi(["GET /v0/me": (401, [:])]).transport)
    await #expect(throws: BangumiClient.Failure.refused) { try await refusing.signIn(token: "bad") }
    #expect(store.load() == nil)
}

@Test func bangumiReadAddsThenPatches() async throws {
    let search: (Int, Any) = (200, ["data": [row(7, "カラフルグレー", cn: "五彩斑斓的灰")]])
    let new = FakeBangumi(["POST /v0/search/subjects": search, "POST /v0/users/-/collections/7": (202, [:])])
    #expect(try await BangumiClient(store: MemoryBangumiUserStore(user), transport: new.transport).read(comic, place: .init(chapter: 4)))
    #expect(new.writes.count == 1 && new.writes[0].method == "POST" && new.writes[0].body == ["type": 3, "ep_status": 4])

    let known = FakeBangumi(["POST /v0/search/subjects": search, "GET /v0/users/me/collections/7": (200, ["type": 3, "ep_status": 4, "rate": 8]),
                             "PATCH /v0/users/-/collections/7": (204, [:])])
    let client = BangumiClient(store: MemoryBangumiUserStore(user), transport: known.transport)
    #expect(try await client.read(comic, place: .init(chapter: 4)))
    #expect(known.writes.isEmpty)
    #expect(try await client.read(comic, place: .init(chapter: 5)))
    #expect(known.writes.count == 1 && known.writes[0].method == "PATCH" && known.writes[0].body == ["ep_status": 5])
    // Searched once for both.
    #expect(known.requests.filter { $0.url!.path.contains("search") }.count == 1)
}

@Test func bangumiSignsOutWhenItsTokenStopsWorking() async {
    let server = FakeBangumi(["POST /v0/search/subjects": (200, ["data": [row(7, "五彩斑斓的灰")]]), "GET /v0/users/me/collections/7": (401, [:])])
    let store = MemoryBangumiUserStore(user)
    let client = BangumiClient(store: store, transport: server.transport)
    await #expect(throws: BangumiClient.Failure.refused) { try await client.read(comic, place: .init(chapter: 4)) }
    #expect(store.load() == nil)
}

@Test func bangumiAsksForACoversScoreOnce() async throws {
    let asked = OSAllocatedUnfairLock(initialState: 0), file = URL.temporaryDirectory.appending(path: "bangumi-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    func client(fails: Bool = false) -> BangumiClient {
        BangumiClient(store: MemoryBangumiUserStore(), scores: file) { request in
            asked.withLock { $0 += 1 }
            let body = #"{"data":[{"id":7,"name":"One","platform":"漫画","series":true,"rating":{"score":7.5,"total":90}}]}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: fails ? 503 : 200, httpVersion: nil, headerFields: nil)!)
        }
    }
    let one = ReadingCommunity.Book(title: "One", author: nil, isNovel: false), other = ReadingCommunity.Book(title: "Other", author: nil, isNovel: false)
    let first = client()
    #expect(try await first.score(one) == 7.5)
    #expect(try await first.score(other) == 0)
    #expect(try await first.score(one) == 7.5)
    #expect(try await first.score(other) == 0)
    #expect(asked.withLock { $0 } == 2)
    // The next launch reads them from the file.
    try await Task.sleep(for: .seconds(3.5))
    #expect(try await client().score(one) == 7.5)
    #expect(asked.withLock { $0 } == 2)
    // Bangumi down: after three failures covers don't ask.
    try? FileManager.default.removeItem(at: file)
    let down = client(fails: true)
    for _ in 1...3 { await #expect(throws: BangumiClient.Failure.self) { try await down.score(one) } }
    await #expect(throws: BangumiClient.Failure.self) { try await down.score(other) }
    #expect(asked.withLock { $0 } == 5)
}

// MARK: Anime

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

@Test func bangumiDaysCountRight() {
    #expect(Bangumi.day("1970-01-01") == 0)
    #expect(Bangumi.day("2024-3-1").map { $0 - Bangumi.day("2024-02-28")! } == 2)
    #expect(Bangumi.day("2026-12-26") == Int(Date(timeIntervalSince1970: 1_798_243_200).timeIntervalSince1970 / 86400))
    #expect(Bangumi.day("") == nil && Bangumi.day("2024") == nil)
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

@Test func bangumiFindsAnEpisodeFarIntoALongSeries() async throws {
    let start = Bangumi.day("2000-01-02")!
    let all = (0..<1100).map { index -> [String: Any] in
        let date = Date(timeIntervalSince1970: Double(start + index * 7) * 86400).formatted(.iso8601.year().month().day())
        return ["id": 5000 + index, "ep": index + 1, "sort": index + 1, "airdate": date]
    }
    let server = FakeAnime([anime(1, "ONE PIECE", "2000-01-02", eps: 1100)], episodes: [1: all])
    try await server.client.watched(.init(names: ["ONE PIECE"], date: all[1023]["airdate"] as? String, season: 21, number: 132, absolute: 1024))
    #expect(server.writes.last == #"PATCH 1/episodes {"episode_id":[6023],"type":2}"#)
}

@Test func bangumiFinishesAFilm() async throws {
    let server = FakeAnime([anime(1, "すずめの戸締まり", "2022-11-11", platform: "剧场版", eps: 1), anime(2, "すずめの戸締まり 特番", "2022-11-01", platform: "WEB", eps: 1)], episodes: [:])
    try await server.client.watched(.init(names: ["すずめの戸締まり"], isMovie: true, date: "2022-11-11"))
    #expect(server.writes == [#"POST 1 {"type":2}"#])
}

@Test func bangumiFindsAnAnimeByItsTranslatedName() async throws {
    // The stand-in answers every search alike, as Bangumi does with an alias.
    let server = FakeAnime([anime(1, "ONE PIECE", "2020-04-05")], episodes: [1: weekly(10, from: 5)])
    try await server.client.watched(.init(names: ["ワンピース", "One Piece"], date: "2020-04-12", number: 2))
    #expect(server.writes.last == #"PATCH 1/episodes {"episode_id":[11],"type":2}"#)
}

@Test func bangumiCountsAnimeApartFromBooks() async throws {
    let transport: BangumiClient.Transport = { request in
        let query = request.url!.query() ?? ""
        let total = (query.contains("subject_type=2") ? 100 : 0) + (query.contains("&type=2") ? 2 : query.contains("&type=3") ? 3 : 1)
        return (try JSONSerialization.data(withJSONObject: ["total": total, "data": []] as [String: Any]),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    let overview = try await BangumiClient(store: MemoryBangumiUserStore(user), transport: transport).overview()
    #expect(overview.counts == [.planned: 1, .finished: 2, .reading: 3])
    #expect(overview.animeCounts == [.planned: 101, .finished: 102, .reading: 103])
}
