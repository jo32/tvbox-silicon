import Foundation
import Testing
@testable import TVCore

struct MangaFlightWaiterTests {
    @Test func completedFlightStaysRegisteredUntilAllWaitersLeave() async throws {
        let flights = MangaFlights<String>()
        let key = MangaFlightKey(request: "fixture|chapter", revision: "1", generation: 0)
        let id = UUID()
        let work = Task<String, Error> { "fixture" }
        flights.register(id, work, for: key)

        let first = try #require(flights.join(key))
        let second = try #require(flights.join(key))
        #expect(first.0 == id && second.0 == id)
        #expect(try await first.1.value == "fixture")
        flights.remove(key, if: first.0)
        #expect(flights.isCurrent(key, id))

        // A third caller can still join while the second waiter handles its answer.
        let third = try #require(flights.join(key))
        #expect(third.0 == id)
        #expect(try await second.1.value == "fixture")
        flights.remove(key, if: second.0)
        #expect(flights.isCurrent(key, id))
        #expect(try await third.1.value == "fixture")
        flights.remove(key, if: third.0)
        #expect(flights.join(key) == nil)
    }

    @Test func invalidatingOneRequestDropsEveryGenerationWithoutTouchingOthers() {
        let flights = MangaFlights<String>()
        let old = MangaFlightKey(request: "fixture|chapter", revision: "1", generation: 0)
        let new = MangaFlightKey(request: "fixture|chapter", revision: "2", generation: 1)
        let other = MangaFlightKey(request: "fixture|other", revision: "2", generation: 1)
        let oldID = UUID(), newID = UUID(), otherID = UUID()
        let work = Task<String, Error> { "fixture" }
        flights.register(oldID, work, for: old)
        flights.register(newID, work, for: new)
        flights.register(otherID, work, for: other)
        flights.invalidate(request: old.request)
        #expect(!flights.isCurrent(old, oldID))
        #expect(!flights.isCurrent(new, newID))
        #expect(flights.task(for: old) == nil && flights.task(for: new) == nil)
        #expect(flights.isCurrent(other, otherID))
    }
}
