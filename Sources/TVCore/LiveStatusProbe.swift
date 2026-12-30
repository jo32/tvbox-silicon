import Foundation

/// Whether a favorited live room is on the air, for the badges on the Favorites page and for Hide Off-Air Rooms
/// (#11085). A room of a live platform (`<scheme>://room/<id>`) is asked through the platform's own stream lookup, the
/// call the player starts with, but without opening the stream (`LiveCatalog.checkStream`). One probe per room, kept
/// for five minutes, a few at a time, only while its card is on screen or, with Hide Off-Air Rooms on, among the first
/// `mostAskedPerVisit` rooms the Favorites page is showing: opening Favorites never asks every platform at once.
/// Playlist channels are never asked: an address that answers says nothing about whether anything is on.
public actor LiveStatusProbe {
    public enum Status: Equatable, Sendable {
        /// The platform gave the room a stream.
        case live
        /// The platform said the room isn't broadcasting (a plugin's `NOT_LIVE`).
        case offline
    }

    /// On-Air Badges in Settings, on unless turned off. Off, no badge shows; a room is still asked while Hide
    /// Off-Air Rooms is on, since hiding needs the answer the badge would have shown.
    public static let enabledKey = "live.onAirBadges"
    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: enabledKey) as? Bool ?? true }

    /// Hide Off-Air Rooms in Settings (#11085), off unless turned on: a favorite room the platform says isn't
    /// broadcasting leaves the Favorites page. A room with no answer stays: unknown is not off the air.
    public static let hideOffAirKey = "live.hideOffAirFavorites"
    public static func hidesOffAir(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: hideOffAirKey) }

    /// Whether a room stays on the Favorites page under Hide Off-Air Rooms: only a room the platform said is off
    /// the air leaves, so a room not asked yet, one that gave no answer and a playlist channel all stay.
    public static func shown(_ status: Status?, hidingOffAir: Bool) -> Bool { !hidingOffAir || status != .offline }

    /// The most rooms one visit to the Favorites page asks about for Hide Off-Air Rooms, in the order shown; the
    /// rest are unknown and stay. With the probe's own few-at-a-time limit and five-minute answers, a long list of
    /// favorites never turns one visit into asking every platform at once.
    public static let mostAskedPerVisit = 60

    /// The stream lookup the probe waits on, for tests: returns when the room has a stream, throws otherwise.
    public typealias Resolve = @Sendable (Channel) async throws -> Void

    public static let shared = LiveStatusProbe()

    private let lifetime: TimeInterval
    private let retry: TimeInterval
    private let limit: Int
    private let now: @Sendable () -> Date
    private let enabled: @Sendable () -> Bool
    private let resolve: Resolve
    /// Each room's answer and when it came; nil when the platform didn't say (an error, a timeout, a sign-in).
    private var results: [String: (status: Status?, at: Date)] = [:]
    private var active = 0
    /// Probes waiting for a turn, first come first served.
    private var waiting: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []

    /// `lifetime`: how long an answer is kept; `retry`: how long a room that gave no answer waits before it is asked again.
    public init(lifetime: TimeInterval = 300, retry: TimeInterval = 30, limit: Int = 3,
                now: @escaping @Sendable () -> Date = Date.init,
                enabled: @escaping @Sendable () -> Bool = { LiveStatusProbe.isEnabled() || LiveStatusProbe.hidesOffAir() },
                resolve: @escaping Resolve = { try await LiveCatalog.checkStream($0) }) {
        self.lifetime = lifetime; self.retry = retry; self.limit = max(1, limit); self.now = now
        self.enabled = enabled; self.resolve = resolve
    }

    /// Whether a card can ask for the channel's status at all: a room of a platform this copy knows. A room kept from
    /// a platform the subscription no longer lists can't be asked, and a playlist channel isn't, so they show no badge.
    public static func probes(_ channel: Channel) -> Bool { LiveCatalog.isRoom(channel.url) }

    /// Whether `error` is the platform saying the room isn't broadcasting, rather than failing to say anything.
    public static func isOffAir(_ error: Error) -> Bool { (error as? LivePluginError)?.code == "NOT_LIVE" }

    /// The status kept for the channel, while it is fresh.
    public func cached(_ channel: Channel) -> Status? { kept(channel.url.absoluteString) ?? nil }

    /// The kept answer while it is fresh: `.some(nil)` for a room that gave no answer a moment ago.
    private func kept(_ key: String) -> Status?? {
        guard let entry = results[key] else { return nil }
        return now().timeIntervalSince(entry.at) < (entry.status == nil ? retry : lifetime) ? .some(entry.status) : nil
    }

    /// The channel's status, kept or asked; nil for a channel it doesn't ask, with On-Air Badges and Hide Off-Air
    /// Rooms both off, when the platform didn't say, or when the caller went away (the card scrolled off) before its
    /// turn came.
    public func probe(_ channel: Channel) async -> Status? {
        guard enabled(), Self.probes(channel) else { return nil }
        let key = channel.url.absoluteString
        if let kept = kept(key) { return kept }
        // A few at a time; one whose card left the screen while it waited gives up its turn.
        guard await turn() else { return nil }
        defer { done() }
        if let kept = kept(key) { return kept }
        guard !Task.isCancelled else { return nil }
        let status: Status?
        do {
            try await resolve(channel)
            status = .live
        } catch {
            // Cancelled with its card: no answer to keep.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
            // Only the platform saying so is Off Air; anything else is no answer, asked again after `retry`.
            status = Self.isOffAir(error) ? .offline : nil
        }
        results[key] = (status, now())
        return status
    }

    /// Waits for one of the `limit` turns; false when the caller was cancelled first.
    private func turn() async -> Bool {
        if active < limit { active += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (turn: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled { turn.resume(returning: false) } else { waiting.append((id, turn)) }
            }
        } onCancel: {
            Task { await self.giveUp(id) }
        }
    }

    private func giveUp(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(returning: false)
    }

    /// Hands the turn to the next probe waiting, if any.
    private func done() {
        if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().turn.resume(returning: true) }
    }
}
