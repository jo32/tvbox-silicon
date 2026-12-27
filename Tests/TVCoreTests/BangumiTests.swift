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
