import Foundation
import Testing
@testable import TVCore

// Your Feedback keeps more than 20 and shows them by kind (#7173).

private func feedbackSent(_ number: Int, _ kind: Feedback.Kind, seen: Int = 0) -> Feedback.Sent {
    var item = Feedback.Sent(number: number, url: URL(string: "https://github.com/o/r/issues/\(number)")!, title: "#\(number)", kind: kind,
                             date: Date(timeIntervalSince1970: 1_792_870_000 + Double(number)))
    item.seen = seen
    return item
}

private func feedbackStatus(_ number: Int, replies: Int) -> Feedback.Status {
    Feedback.Status(number: number, state: .open,
                    replies: (0..<replies).map { Feedback.Status.Reply(date: Date(timeIntervalSince1970: Double($0)), text: "r\($0)") }, tier: nil)
}

@Test func feedbackGroupsByKindProblemsFirstEachNewestFirst() {
    // As kept: newest first, kinds mixed.
    let list = [feedbackSent(9, .other), feedbackSent(8, .idea), feedbackSent(7, .bug), feedbackSent(6, .idea), feedbackSent(5, .bug)]
    let groups = Feedback.grouped(list)
    #expect(groups.map(\.kind) == [.bug, .idea, .other])
    #expect(groups.map { $0.items.map(\.number) } == [[7, 5], [8, 6], [9]])
    // Every one is in exactly one group.
    #expect(groups.flatMap(\.items).count == list.count)
}

@Test func feedbackGroupsLeaveOutKindsWithNothingSent() {
    #expect(Feedback.grouped([]).isEmpty)
    #expect(Feedback.grouped([feedbackSent(3, .idea), feedbackSent(2, .idea)]).map(\.kind) == [.idea])
    #expect(Feedback.grouped([feedbackSent(4, .other), feedbackSent(1, .bug)]).map(\.kind) == [.bug, .other])
}

@Test func feedbackGroupCountsUnreadReplies() {
    let group = Feedback.grouped([feedbackSent(3, .bug), feedbackSent(2, .bug, seen: 1), feedbackSent(1, .bug, seen: 2)])[0]
    let statuses = [3: feedbackStatus(3, replies: 1), 2: feedbackStatus(2, replies: 2), 1: feedbackStatus(1, replies: 2)]
    // #3 has one unread, #2 one more than it has seen, #1 none; an issue without a status counts as read.
    #expect(group.unread(statuses) == 2)
    #expect(group.unread([:]) == 0)
}

@Test func feedbackKeepsOldEntriesInTheirGroupAfterLoading() throws {
    let defaults = try #require(UserDefaults(suiteName: "feedback-groups-\(UUID())"))
    // Saved by a version from before groups: each entry already has its kind.
    let old = #"[{"number":12,"url":"https://github.com/o/r/issues/12","title":"Reverse","kind":"idea","date":0,"seen":0},"#
        + #"{"number":11,"url":"https://github.com/o/r/issues/11","title":"Freeze","kind":"bug","date":0,"seen":1}]"#
    defaults.set(Data(old.utf8), forKey: Feedback.sentKey)
    let groups = Feedback.grouped(Feedback.sent(defaults: defaults))
    #expect(groups.map(\.kind) == [.bug, .idea])
    #expect(groups.map { $0.items.map(\.number) } == [[11], [12]])
}

@Test func feedbackAsksAboutTheNewestTwentyWhenThePageOpens() {
    let list = (1...(Feedback.sentLimit)).reversed().map { feedbackSent($0, .bug) }
    let numbers = Feedback.toCheck(list)
    #expect(numbers == Array(list.prefix(Feedback.checkedAtOpen).map(\.number)))
    // Two of the server's batches, no more than when 20 were kept: its limit is per network.
    #expect((numbers.count + Feedback.checked - 1) / Feedback.checked == 2)
    // Fewer than twenty: all of them.
    #expect(Feedback.toCheck(Array(list.prefix(3))) == list.prefix(3).map(\.number))
    #expect(Feedback.toCheck([]).isEmpty)
}

@Test func feedbackAsksAgainAboutOlderOnesOpenedOnThisVisitUpToALimit() {
    let list = (1...(Feedback.sentLimit)).reversed().map { feedbackSent($0, .bug) }
    let older = list.dropFirst(Feedback.checkedAtOpen).map(\.number)
    // Opened ones come after the newest, newest first; numbers that aren't kept are ignored.
    #expect(Feedback.toCheck(list, opened: [older[3], older[0], 9999]) == list.prefix(Feedback.checkedAtOpen).map(\.number) + [older[0], older[3]])
    // A newest one opened isn't asked about twice.
    #expect(Feedback.toCheck(list, opened: [list[0].number]).count == Feedback.checkedAtOpen)
    // Never more than `checkedAtMost`, however many were opened.
    #expect(Feedback.toCheck(list, opened: Set(older)).count == Feedback.checkedAtMost)
}

@Test func feedbackOpeningAnOlderOneAsksAboutItAndTheNextOfItsKind() {
    // Newest first: bugs and ideas alternate.
    let list = (1...40).reversed().map { feedbackSent($0, $0.isMultiple(of: 2) ? .bug : .idea) }
    let known = Set(Feedback.toCheck(list))
    // #15 is an idea past the first twenty: it and the next unknown ideas after it, one request's worth.
    #expect(Feedback.toCheck(opening: 15, in: list, known: known) == [15, 13, 11, 9, 7, 5, 3, 1])
    #expect(Feedback.toCheck(opening: 14, in: list, known: known) == [14, 12, 10, 8, 6, 4, 2])
    // Already asked about, or not in the list: nothing.
    #expect(Feedback.toCheck(opening: 40, in: list, known: known).isEmpty)
    #expect(Feedback.toCheck(opening: 999, in: list, known: known).isEmpty)
    // Ones already known further down are skipped, and a batch is never more than the server answers at once.
    #expect(Feedback.toCheck(opening: 15, in: list, known: known.union([11, 7])) == [15, 13, 9, 5, 3, 1])
    let many = (1...60).reversed().map { feedbackSent($0, .other) }
    let first = Feedback.toCheck(opening: 30, in: many, known: Set(Feedback.toCheck(many)))
    #expect(first == Array((21...30).reversed()))
    #expect(first.count == Feedback.checked)
}
