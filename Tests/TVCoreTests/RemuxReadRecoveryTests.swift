import Foundation
import Testing
@testable import TVCore

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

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

    /// The waits stay short and bounded: a dead link costs under two seconds, not a request storm.
    @Test func waitScheduleIsShortAndBounded() {
        #expect(RemuxReadRecovery.waits == [0.25, 0.5, 1.0])
        #expect(RemuxReadRecovery.waits.reduce(0, +) <= 2)
        let dropped = URLError(.cannotConnectToHost) // NSURLErrorDomain -1004, the error in the logs.
        #expect((dropped as NSError).code == -1004)
        #expect((0..<RemuxReadRecovery.waits.count).map { RemuxReadRecovery.wait(after: dropped, attempt: $0) }
                == RemuxReadRecovery.waits)
        #expect(RemuxReadRecovery.wait(after: dropped, attempt: RemuxReadRecovery.waits.count) == nil)
        #expect(RemuxReadRecovery.wait(after: dropped, attempt: -1) == nil)
    }

    @Test func aDroppedConnectionRecoversOnTheSameRead() async throws {
        let script = Script([.failure(URLError(.cannotConnectToHost)),
                             .failure(URLError(.networkConnectionLost)),
                             .success(Data("bytes".utf8))])
        #expect(try await run(script) == Data("bytes".utf8))
        #expect(script.calls == 3)
        #expect(script.waits == [0.25, 0.5])
    }

    @Test func aBusyServerAlsoRecovers() async throws {
        let script = Script([.failure(TVError.http(503)), .success(Data([1, 2, 3]))])
        #expect(try await run(script) == Data([1, 2, 3]))
        #expect(script.calls == 2)
        #expect(script.waits == [0.25])
    }

    @Test func aLinkThatStaysDownThrowsItsLastErrorAfterTheBudget() async {
        let script = Script([.failure(URLError(.cannotConnectToHost))])
        await #expect(throws: URLError.self) { try await run(script) }
        #expect(script.calls == RemuxReadRecovery.waits.count + 1)
        #expect(script.waits == RemuxReadRecovery.waits)
    }

    @Test(arguments: [
        URLError(.cancelled) as Error,
        CancellationError(),
        URLError(.badURL),
        TVError.http(404),
        TVError.http(403),
    ])
    func cancellationAndPermanentErrorsFailAtOnce(_ error: Error) async {
        let script = Script([.failure(error), .success(Data([1]))])
        await #expect(throws: (any Error).self) { try await run(script) }
        #expect(script.calls == 1)
        #expect(script.waits.isEmpty)
    }

    /// Static guard: the FFmpeg read callback goes through the recovery, and the existing 500 response for genuinely
    /// failed segments (asserted by `aSegmentWithoutMemoryFailsAndIsMadeAgain`) stays intact.
    @Test func remuxSessionUsesRecoveryAndKeepsThe500Contract() throws {
        let session = try String(contentsOf: root.appending(path: "Sources/TVCore/RemuxSession.swift"), encoding: .utf8)
        let start = try #require(session.range(of: "fileprivate func read(at offset: Int64"))
        let end = try #require(session.range(of: "\n    }\n", range: start.upperBound..<session.endIndex))
        let body = String(session[start.upperBound..<end.lowerBound])
        #expect(body.contains("RemuxReadRecovery.perform"))
        #expect(body.contains("readFailures.fail()"))
        #expect(body.contains("readFailures.succeed()"))

        let remux = try String(contentsOf: root.appending(path: "Sources/TVCore/Remux.swift"), encoding: .utf8)
        #expect(remux.contains("HTTP/1.1 500 Internal Server Error"))
        #expect(remux.contains("send(connection, status: 500)"))
    }
}
