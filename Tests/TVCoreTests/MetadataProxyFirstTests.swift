import Foundation
import Testing
@testable import TVCore

/// A picture from Yingxia's Worker or, when that fails or stalls, from its own host (#9556).
@Suite struct MetadataProxyFirstTests {
    private actor Count { var asked = 0; func add() { asked += 1 } }
    private static let relayed = Data("relay".utf8), direct = Data("host".utf8)
    private static func stall() async throws -> Data { try await Task.sleep(for: .seconds(60)); return relayed }

    @Test func aQuickRelayIsUsedAlone() async throws {
        let count = Count()
        let data = try await MetadataProxy.first(patience: .seconds(30), pace: .init(), relay: { Self.relayed }, host: { await count.add(); return Self.direct })
        #expect(data == Self.relayed)
        #expect(await count.asked == 0)
    }

    @Test func aFailedRelayAsksTheHostAtOnce() async throws {
        let start = ContinuousClock.now
        let data = try await MetadataProxy.first(patience: .seconds(30), pace: .init(), relay: { throw URLError(.badServerResponse) }, host: { Self.direct })
        #expect(data == Self.direct && ContinuousClock.now - start < .seconds(20))
    }

    @Test func aStalledRelayDoesNotHoldThePictureBack() async throws {
        let start = ContinuousClock.now
        let data = try await MetadataProxy.first(patience: .milliseconds(50), pace: .init(), relay: { try await Self.stall() }, host: { Self.direct })
        #expect(data == Self.direct && ContinuousClock.now - start < .seconds(20))
    }

    /// Where the host is blocked, a slow relay still answers; with both failing, the host's error is the one told.
    @Test func aBlockedHostWaitsForTheRelay() async throws {
        let data = try await MetadataProxy.first(patience: .milliseconds(20), pace: .init(), relay: { try await Task.sleep(for: .milliseconds(300)); return Self.relayed },
                                                 host: { throw URLError(.cannotConnectToHost) })
        #expect(data == Self.relayed)
        await #expect(throws: URLError(.cannotConnectToHost)) {
            try await MetadataProxy.first(patience: .milliseconds(20), pace: .init(), relay: { throw URLError(.timedOut) }, host: { throw URLError(.cannotConnectToHost) })
        }
    }

    /// Where the Worker is slow and the host quick, only the first cover waits; the others ask both at once.
    @Test func aHostThatWonIsAskedAtOnceNextTime() async throws {
        let pace = MetadataProxy.Pace(), now = ContinuousClock.now
        #expect(pace.patience(now: now) == .seconds(1.5))
        let data = try await MetadataProxy.first(patience: .milliseconds(20), pace: pace, relay: { try await Self.stall() }, host: { Self.direct })
        #expect(data == Self.direct && pace.patience() == .zero)
        #expect(pace.patience(now: .now + .seconds(601)) == .seconds(1.5))
        // The Worker quick again has the next pictures to itself.
        _ = try await MetadataProxy.first(patience: .seconds(30), pace: pace, relay: { Self.relayed }, host: { try await Self.stall() })
        #expect(pace.patience() == .seconds(1.5))
    }
}
