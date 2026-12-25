import Foundation

/// How quickly a live channel's address answers (#3843), for the response times beside the channels in a playlist,
/// as APTV shows them. One GET per address, closed as soon as the server's answer begins (nothing of the stream is
/// read), only for the channels on screen, a few at a time, and kept for five minutes: a playlist of hundreds of
/// channels is never asked all at once, and scrolling back asks nothing again.
public actor ChannelProbe {
    public enum Result: Equatable, Sendable {
        /// The server answered, in this many milliseconds (connection, TLS and redirects included).
        case answered(milliseconds: Int)
        /// No answer in time, or an error status.
        case failed
    }

    /// How quickly an answer came, for its colour.
    public enum Speed: Equatable, Sendable { case fast, fair, slow, failed }

    /// Asks for the address and gives the HTTP status once the answer begins.
    public typealias Fetch = @Sendable (URLRequest) async throws -> Int

    public static let shared = ChannelProbe()

    /// The answers kept, one per address, readable without waiting a turn on the actor: the player chooses a live line
    /// to start on before playback (`LiveLineRanking`) and must not block the main thread for it (#8326). The one
    /// store for both the actor and that reading, so no second copy is kept. An answer counts while it is younger than
    /// `lifetime`, as before; periodic sweeps drop the ones that are older, so addresses asked once and never
    /// again (a playlist scrolled past, a renewed URL) don't stay for the life of the app.
    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private let lifetime: TimeInterval
        private var nextSweep = Date.distantPast
        private var values: [String: (result: Result, at: Date)] = [:]
        init(lifetime: TimeInterval) { self.lifetime = lifetime }

        func result(for url: URL, now: Date) -> Result? {
            lock.withLock {
                guard let kept = values[url.absoluteString], now.timeIntervalSince(kept.at) < lifetime else { return nil }
                return kept.result
            }
        }

        func store(_ result: Result, for url: URL, at date: Date) {
            lock.withLock {
                if date >= nextSweep {
                    values = values.filter { date.timeIntervalSince($0.value.at) < lifetime }
                    nextSweep = date.addingTimeInterval(min(60, lifetime))
                }
                values[url.absoluteString] = (result, date)
            }
        }

        /// How many addresses are kept, fresh or not yet dropped: for the tests.
        var count: Int { lock.withLock { values.count } }
    }

    private let limit: Int
    private nonisolated let now: @Sendable () -> Date
    private let fetch: Fetch
    nonisolated let answers: Answers
    private var active = 0

    public init(lifetime: TimeInterval = 300, limit: Int = 3, now: @escaping @Sendable () -> Date = Date.init,
                fetch: @escaping Fetch = ChannelProbe.answerStatus) {
        self.limit = max(1, limit); self.now = now; self.fetch = fetch
        answers = Answers(lifetime: lifetime)
    }

    /// The speed last measured for `url` while it is fresh, without awaiting the actor (`LiveLineRanking`).
    public nonisolated func cachedSpeed(_ url: URL) -> Speed? {
        answers.result(for: url, now: now()).map(Self.speed)
    }

    /// The response time last measured for `url` while it is fresh, for a line's label (#9629); nil when it
    /// was never measured or last failed. Reads the kept answers only — showing a menu asks nothing new.
    public nonisolated func cachedMilliseconds(_ url: URL) -> Int? {
        guard case .answered(let milliseconds)? = answers.result(for: url, now: now()) else { return nil }
        return milliseconds
    }

    /// Only web addresses: a plugin's, RTMP's or RTSP's would need the player's own reader.
    public static func probes(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    public static func speed(_ result: Result) -> Speed {
        switch result {
        case .failed: .failed
        case .answered(let milliseconds): milliseconds < 400 ? .fast : milliseconds < 1200 ? .fair : .slow
        }
    }

    /// The answer kept for `url`, while it is fresh.
    public func cached(_ url: URL) -> Result? {
        answers.result(for: url, now: now())
    }

    /// The address's response time, kept or measured; nil for an address it doesn't ask, or when the caller went away
    /// (the row scrolled off) before its turn came.
    public func probe(_ url: URL, headers: [String: String] = [:]) async -> Result? {
        guard Self.probes(url) else { return nil }
        if let kept = cached(url) { return kept }
        // A few at a time; one whose row left the screen while it waited gives up its turn.
        while active >= limit {
            try? await Task.sleep(for: .milliseconds(120))
            if Task.isCancelled { return nil }
        }
        if let kept = cached(url) { return kept }
        guard !Task.isCancelled else { return nil }
        active += 1
        defer { active -= 1 }
        var request = URLRequest(url: url, timeoutInterval: 6)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let clock = ContinuousClock(), start = clock.now
        let result: Result
        do {
            let status = try await fetch(request)
            let elapsed = start.duration(to: clock.now)
            let milliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            result = (200..<400).contains(status) ? .answered(milliseconds: max(1, milliseconds)) : .failed
        } catch {
            // Cancelled with its row: no answer to keep.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
            result = .failed
        }
        answers.store(result, for: url, at: now())
        return result
    }

    /// The answer last kept for `url` while it is fresh, without awaiting the actor (`LiveLineRanking.sortedIndices`).
    public nonisolated func cachedResult(_ url: URL) -> Result? { answers.result(for: url, now: now()) }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration)
    }()

    /// The status of a GET, cancelled once its headers arrive: a live stream's body never ends.
    @Sendable public static func answerStatus(_ request: URLRequest) async throws -> Int {
        let (bytes, response) = try await session.httpBytes(for: request)
        bytes.task.cancel()
        return (response as? HTTPURLResponse)?.statusCode ?? 200
    }
}

/// A live line's label in the player's line list (#7618, #9629): which line, the picture and the playlist its name gives,
/// and how quickly it last answered when that is already known. A line with neither shows its host, so lines can be told
/// apart: the host only, never the whole address, which can carry a token in its path or query.
public enum LiveLineLabel {
    public static func text(index: Int, quality: String? = nil, playlist: String? = nil, url: URL, milliseconds: Int?) -> String {
        var parts = [L10n.text("Line %@", "\(index + 1)")]
        let named = [quality, playlist].compactMap { $0 }.filter { !$0.isEmpty }
        parts += named.isEmpty ? [url.host() ?? ""].filter { !$0.isEmpty } : named
        if let milliseconds { parts.append("\(milliseconds) ms") }
        return parts.joined(separator: " · ")
    }
}
