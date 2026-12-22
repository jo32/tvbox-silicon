import Foundation

/// Addresses whose server said "no such picture" (404 or 410), for an hour: a view made again for one shows its
/// placeholder without asking again. Discover's turning faces asked for the same missing ones every few seconds, for as
/// long as the page stayed open.
public final class MissingPictures: @unchecked Sendable {
    public static let shared = MissingPictures()
    static let lifetime: TimeInterval = 3600
    static let limit = 2000
    private let lock = NSLock()
    private var until: [URL: Date] = [:]

    public init() {}

    public func contains(_ url: URL, now: Date = Date()) -> Bool {
        lock.withLock {
            guard let end = until[url] else { return false }
            if end > now { return true }
            until[url] = nil
            return false
        }
    }

    /// Remembers `url` when `error` says the picture isn't there. A lost connection or a busy server says nothing about it.
    public func note(_ error: Error, for url: URL, now: Date = Date()) {
        guard case TVError.http(let status) = error, status == 404 || status == 410 else { return }
        lock.withLock {
            if until.count >= Self.limit { until = until.filter { $0.value > now } }
            if until.count >= Self.limit { until.removeAll() }
            until[url] = now.addingTimeInterval(Self.lifetime)
        }
    }
}
