import Foundation
import Testing
@testable import TVCore

/// `RemuxReadRecovery`: a passing upstream read error gets a short bounded retry inside `RemuxSession.read`, so a
/// connection that drops mid-file (`read offset=… NSURLErrorDomain -1004`) does not fail the segment and send
/// AVPlayer HTTP 500 (which interrupts playback and switches line).
@Suite struct RemuxReadRecoveryTests {
    /// Counts the calls and the waits; `results` are what each call does in turn (the last one repeats).
    final class Script: @unchecked Sendable {
        var results: [Result<Data, Error>]
        var calls = 0
        var waits: [Double] = []
        init(_ results: [Result<Data, Error>]) { self.results = results }
        func call() throws -> Data {
            calls += 1
            return try results[min(calls, results.count) - 1].get()
        }
    }

    private func run(_ script: Script) async throws -> Data {
        try await RemuxReadRecovery.perform(sleep: { script.waits.append($0) }) { try script.call() }
    }

    @Test func aDroppedConnectionRecoversOnTheSameRead() async throws {
        let script = Script([.failure(URLError(.cannotConnectToHost)),
                             .failure(URLError(.networkConnectionLost)),
                             .success(Data("bytes".utf8))])
        #expect(try await run(script) == Data("bytes".utf8))
        #expect(script.calls == 3)
        #expect(script.waits == [0.25, 0.5])
    }

    @Test func aLinkThatStaysDownThrowsItsLastErrorAfterTheBudget() async {
        let script = Script([.failure(URLError(.cannotConnectToHost))])
        await #expect(throws: URLError.self) { try await run(script) }
        #expect(script.calls == RemuxReadRecovery.waits.count + 1)
        #expect(script.waits == RemuxReadRecovery.waits)
    }

}
