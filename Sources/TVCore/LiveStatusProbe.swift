import Foundation

/// Whether a favorited live channel is on the air, for the badges on the Favorites page. A room of a live platform
/// (`<scheme>://room/<id>`) is asked through the platform's own resolution — the same call the player makes when it
/// starts, one per room — and a playlist's web stream through `ChannelProbe`'s reachability check. One probe per
/// channel, kept for five minutes, a few at a time, only while its card is on screen: opening Favorites never asks
/// every platform at once.
public actor LiveStatusProbe {
    public enum Status: Equatable, Sendable {
        /// The room's stream resolved, or the channel's address answers.
        case live
        /// The room has no stream now (or couldn't be asked), or the address doesn't answer.
        case offline
    }

    /// The room resolution the probe waits on, for tests: throws when the room is off the air.
    public typealias Resolve = @Sendable (Channel) async throws -> Void

    public static let shared = LiveStatusProbe()

    private let lifetime: TimeInterval
    private let limit: Int
    private let now: @Sendable () -> Date
    private let resolve: Resolve
    private let streams: ChannelProbe
    private var results: [String: (status: Status, at: Date)] = [:]
    private var active = 0

    public init(lifetime: TimeInterval = 300, limit: Int = 3, now: @escaping @Sendable () -> Date = Date.init,
                resolve: @escaping Resolve = { _ = try await LiveCatalog.resolve($0) },
                streams: ChannelProbe = .shared) {
        self.lifetime = lifetime; self.limit = max(1, limit); self.now = now; self.resolve = resolve; self.streams = streams
    }

    /// Whether a card can ask for the channel's status at all: a room of a platform this copy knows, or a web stream.
    /// A room kept from a platform the subscription no longer lists can't be resolved, so it shows no badge.
    public static func probes(_ channel: Channel) -> Bool {
        LiveCatalog.isRoom(channel.url) || ChannelProbe.probes(channel.url)
    }

    /// The status kept for the channel, while it is fresh.
    public func cached(_ channel: Channel) -> Status? {
        guard let kept = results[channel.url.absoluteString], now().timeIntervalSince(kept.at) < lifetime else { return nil }
        return kept.status
    }

    /// The channel's status, kept or measured; nil for a channel it doesn't ask, or when the caller went away
    /// (the card scrolled off) before its turn came.
    public func probe(_ channel: Channel) async -> Status? {
        guard Self.probes(channel) else { return nil }
        let key = channel.url.absoluteString
        if let kept = cached(channel) { return kept }
        // A few at a time; one whose card left the screen while it waited gives up its turn.
        while active >= limit {
            try? await Task.sleep(for: .milliseconds(120))
            if Task.isCancelled { return nil }
        }
        if let kept = cached(channel) { return kept }
        guard !Task.isCancelled else { return nil }
        active += 1
        defer { active -= 1 }
        let status: Status
        if LiveCatalog.isRoom(channel.url) {
            do {
                try await resolve(channel)
                status = .live
            } catch {
                // Cancelled with its card: no answer to keep.
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
                status = .offline
            }
        } else {
            guard let answer = await streams.probe(channel.url, headers: channel.headers) else { return nil }
            status = answer == .failed ? .offline : .live
        }
        results[key] = (status, now())
        return status
    }
}
