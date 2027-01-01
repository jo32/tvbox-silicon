import Foundation
import Testing
@testable import TVCore

/// Layouts are written by strangers: whatever a script does, the servers are asked once for one thing and only so often.
@MainActor struct LayoutRequestsTests {
    private final class Count { var asked = 0, now = 0, most = 0 }
    private struct Down: Error {}

    @Test func theSameQuestionIsOneRequest() async throws {
        let requests = LayoutRequests(), count = Count()
        let ask = { @MainActor @Sendable in try await requests.ask("a", for: 60) { count.asked += 1; try await Task.sleep(for: .milliseconds(30)); return 7 } }
        async let first = ask()
        async let second = ask()
        #expect(try await first + second == 14)
        #expect(try await ask() == 7)
        #expect(count.asked == 1)
        // A server that is down isn't asked again by every run of the script.
        for _ in 0..<5 { await #expect(throws: Down.self) { try await requests.ask("down", for: 60) { count.asked += 1; throw Down() } as Int } }
        #expect(count.asked == 2)
    }

    @Test func onlySoManyAtOnceAndInAWhile() async throws {
        let requests = LayoutRequests(lanes: 2, most: 6, window: 0.5, room: 6), count = Count(), start = Date()
        let tasks = (0..<14).map { index in
            Task { try await requests.ask("\(index)", for: 60) {
                count.asked += 1; count.now += 1; count.most = max(count.most, count.now)
                defer { count.now -= 1 }
                try await Task.sleep(for: .milliseconds(10)); return index
            } }
        }
        var refused = 0
        for task in tasks { do { _ = try await task.value } catch is LayoutRequests.Busy { refused += 1 } }
        #expect(count.most == 2)
        // Two went at once and six waited, two of them for the next half second.
        #expect(count.asked == 8 && refused == 6)
        #expect(Date().timeIntervalSince(start) >= 0.5)
    }

    @Test func aPageThatLeavesTakesItsQuestionsAlong() async throws {
        let requests = LayoutRequests(lanes: 1), count = Count()
        let busy = Task { try await requests.ask("busy", for: 60) { try await Task.sleep(for: .milliseconds(150)); return 1 } }
        let left = Task { try await requests.ask("left", for: 60) { count.asked += 1; return 2 } }
        try await Task.sleep(for: .milliseconds(30))
        left.cancel()
        #expect(try await busy.value == 1)
        _ = await left.result
        #expect(count.asked == 0)
        // Another page can still ask it.
        #expect(try await requests.ask("left", for: 60) { count.asked += 1; return 2 } == 2)
    }
}
