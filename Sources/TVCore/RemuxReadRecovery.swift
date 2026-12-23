import Foundation

/// How `RemuxSession.read` handles a passing upstream failure before it lets a segment fail and the local proxy
/// answers HTTP 500: a short, bounded retry of the same offset inside the FFmpeg read callback.
///
/// `StreamingRemuxSource.reopen` retries opening a new range response, but a connection that fails while reading
/// (`read offset=… NSURLErrorDomain -1004`) escapes that loop and reaches FFmpeg as `Input/output error status=-5`.
/// The segment then fails, `Remux.stream` answers HTTP 500, and AVPlayer interrupts playback and switches line.
/// Giving a brief network hiccup a few short tries on the same read avoids turning it into a player interruption,
/// while a cancelled read, a refused link, or a non-transient error still fails at once.
public enum RemuxReadRecovery {
    /// The waits before each additional try of the same read, in seconds; at most 1.75 s in total.
    public static let waits: [Double] = [0.25, 0.5, 1.0]

    /// The wait before retry `attempt` (0-based) after `error`, or nil when the read should fail.
    /// Only URL-level and HTTP-status transient errors qualify; cancellation and expired links never do.
    public static func wait(after error: Error, attempt: Int) -> Double? {
        guard attempt >= 0, attempt < waits.count, !TransientRetry.isCancellation(error),
              TransientRetry.isTransient(error),
              TransientRetry.urlCode(error) != nil || TransientRetry.status(error) != nil else { return nil }
        return waits[attempt]
    }

    /// Runs `read`, retrying passing upstream errors with `wait(after:attempt:)` and injectable `sleep`.
    /// The last error is thrown once the budget is spent; a cancellation stops at once.
    public static func perform(
        sleep: (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        _ read: () async throws -> Data
    ) async throws -> Data {
        var attempt = 0
        while true {
            do { return try await read() }
            catch {
                guard let wait = wait(after: error, attempt: attempt) else { throw error }
                attempt += 1
                try await sleep(wait)
            }
        }
    }
}
