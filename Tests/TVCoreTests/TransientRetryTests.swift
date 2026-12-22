import Foundation
import Testing
@testable import TVCore

/// `TransientRetry.retrying`: a page's own load tries a passing failure again by itself before it offers Try Again.
@Suite struct TransientRetryTests {
    /// Counts the calls and the waits; `results` are what each call does in turn (the last one repeats).
    final class Script: @unchecked Sendable {
        var results: [Result<Int, Error>]
        var calls = 0
        var waits: [Double] = []
        init(_ results: [Result<Int, Error>]) { self.results = results }
        func call() throws -> Int {
            calls += 1
            return try results[min(calls, results.count) - 1].get()
        }
    }

    private func run(_ script: Script, delays: [Double] = TransientRetry.pageRetryDelays) async throws -> Int {
        try await TransientRetry.retrying(delays: delays, sleep: { script.waits.append($0) }) { try script.call() }
    }

    @Test func aPassingFailureIsTriedAgainAfterAShortWait() async throws {
        let script = Script([.failure(URLError(.networkConnectionLost)), .success(7)])
        #expect(try await run(script) == 7)
        #expect(script.calls == 2)
        #expect(script.waits == [1])
    }

    @Test func aUsedUpDayIsNotTriedAgain() async {
        let now = Date(timeIntervalSince1970: 1_797_934_830)
        let used = TMDBMatch.Failure.http(429, body: Data(#"{"error":"daily-limit","code":42903,"retryAfter":600}"#.utf8), now: now)
        #expect(used.status == 429 && used.resetsAt == now.addingTimeInterval(600))
        #expect(TMDBMatch.Failure.http(429, body: Data("busy".utf8)).resetsAt == nil)
        #expect(TMDBMatch.Failure.http(503, body: Data()) == TMDBMatch.Failure(code: "http", message: "HTTP 503"))
        let script = Script([.failure(used), .success(1)])
        await #expect(throws: TMDBMatch.Failure.self) { try await run(script) }
        #expect(script.calls == 1)
    }

    @Test func itGivesUpAfterTwoRetries() async {
        let script = Script([.failure(URLError(.timedOut))])
        await #expect(throws: URLError.self) { try await run(script) }
        #expect(script.calls == 3)
        #expect(script.waits == [1, 3])
    }

    @Test func busyServersAreTriedAgain() async throws {
        let script = Script([.failure(TMDBMatch.Failure(code: "http", message: "HTTP 503")),
                             .failure(TMDBMatch.Failure(code: "http", message: "HTTP 502")), .success(1)])
        #expect(try await run(script) == 1)
        #expect(script.calls == 3)
        #expect(TMDBMatch.Failure(code: "http", message: "HTTP 429").status == 429)
        #expect(TMDBMatch.Failure(code: "incomplete", message: "HTTP 500").status == nil)
    }

    @Test(arguments: [
        TMDBMatch.Failure(code: "http", message: "HTTP 404") as Error,
        TMDBMatch.Failure(code: "http", message: "HTTP 0"),
        TMDBMatch.Failure(code: "error", message: "no such title"),
        DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad")),
        URLError(.badURL),
        URLError(.cancelled),
        CancellationError(),
    ])
    func otherFailuresAreThrownAtOnce(_ error: Error) async {
        let script = Script([.failure(error), .success(1)])
        await #expect(throws: (any Error).self) { try await run(script) }
        #expect(script.calls == 1)
        #expect(script.waits.isEmpty)
    }

    @Test func noDelaysMeansNoRetries() async {
        let script = Script([.failure(URLError(.timedOut)), .success(1)])
        await #expect(throws: URLError.self) { try await run(script, delays: []) }
        #expect(script.calls == 1)
    }

    @Test func aCancelledTaskStopsWaitingAndDoesNotTryAgain() async {
        let script = Script([.failure(URLError(.notConnectedToInternet)), .success(1)])
        let started = AsyncStream<Void>.makeStream()
        let task = Task {
            try await TransientRetry.retrying(sleep: { _ in
                started.continuation.yield()
                try await Task.sleep(for: .seconds(60))
            }) { try script.call() }
        }
        for await _ in started.stream { break }
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(script.calls == 1)
    }

    @Test func aTaskCancelledBeforeTheRetryDoesNotTryAgain() async {
        let script = Script([.failure(URLError(.timedOut)), .success(1)])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TransientRetry.retrying(sleep: { _ in }) { try script.call() }
        }
        let result = await task.result
        #expect(throws: URLError.self) { try result.get() }
        #expect(script.calls == 1)
    }
}
