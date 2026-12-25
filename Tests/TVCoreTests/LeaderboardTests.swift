import Foundation
import Testing
@testable import TVCore

@Test func leaderboardDecodesTheWorkersList() throws {
    // As the private yingxia-accounts repo answers /v1/leaderboard?period=30d with a session: a tie shares rank 2; the
    // viewer ranks below the list, so their row is pinned.
    let json = #"""
    {"period":"30d","days":30,"since":1796313600,"count":120,"updated":1797000000,"people":[
      {"rank":1,"id":"b11111111111111111111111","name":"小明","avatar":"https://yingxia-accounts.getmegaportal.com/v1/avatars/b11111111111111111111111?v=5","tier":"pro","points":900,"profile":true},
      {"rank":2,"id":"c22222222222222222222222","name":"","avatar":null,"tier":"member","points":500,"profile":false},
      {"rank":2,"id":"d33333333333333333333333","name":"Fan","avatar":null,"tier":"core","points":500,"profile":true}],
     "me":{"id":"e44444444444444444444444","points":12,"rank":87,"shown":true}}
    """#
    let board = try JSONDecoder().decode(Leaderboard.self, from: Data(json.utf8))
    #expect(board.period == .lastMonth && board.days == 30 && board.count == 120)
    #expect(board.people.map(\.rank) == [1, 2, 2])
    #expect(board.people[0].person.isPro && board.people[0].person.id == "b11111111111111111111111")
    // No public profile: the row opens nothing, and a nameless account gets the stand-in name.
    #expect(board.people[1].person.id == nil && !board.people[1].opensProfile)
    #expect(board.people[1].person.shownName == board.people[1].person.shownName.trimmingCharacters(in: .whitespaces) && !board.people[1].person.shownName.isEmpty)
    #expect(board.pinnedMe?.rank == 87)

    // In the list already: marked there, not pinned.
    var listed = board
    listed.me = .init(id: "d33333333333333333333333", points: 500, rank: 2, shown: true)
    #expect(listed.pinnedMe == nil && listed.isMine(listed.people[2]))
    // Left the leaderboards, or signed out: nothing pinned.
    listed.me = .init(id: "e44444444444444444444444", points: 12, rank: nil, shown: false)
    #expect(listed.pinnedMe == nil)
    listed.me = nil
    #expect(listed.pinnedMe == nil)
}

@Test func leaderboardAllTimeWithoutASession() throws {
    let json = #"{"period":"all","days":null,"since":null,"count":0,"updated":1797000000,"people":[]}"#
    let board = try JSONDecoder().decode(Leaderboard.self, from: Data(json.utf8))
    #expect(board.period == .allTime && board.days == nil && board.people.isEmpty && board.me == nil)
    #expect(Leaderboard.address(.lastMonth).query == "period=30d")
}

/// The viewer's place is shown with how many people are ranked (#8491), and only when they have one.
@Test func leaderboardStandingCountsEveryoneRanked() {
    func board(count: Int, me: Leaderboard.Me?) -> Leaderboard { Leaderboard(period: .allTime, count: count, people: [], me: me) }
    #expect(board(count: 4812, me: .init(id: "e", points: 12, rank: 23, shown: true)).standing == L10n.text("%lld of %lld", 23, 4812))
    // Signed out, no points yet, or left the leaderboards: no place to show.
    #expect(board(count: 4812, me: nil).standing == nil)
    #expect(board(count: 4812, me: .init(id: "e", points: 0, rank: nil, shown: true)).standing == nil)
    #expect(board(count: 4812, me: .init(id: "e", points: 12, rank: 23, shown: false)).standing == nil)
    // An answer whose total can't be right is left out instead of reading "23 of 0".
    #expect(board(count: 0, me: .init(id: "e", points: 12, rank: 23, shown: true)).standing == nil)
}
