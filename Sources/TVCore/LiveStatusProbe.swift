import Foundation

/// Whether a favorited live room is on the air, for the badges on the Favorites page. A room of a live platform
/// (`<scheme>://room/<id>`) is asked through the platform's own stream lookup, the call the player starts with, but
/// without opening the stream (`LiveCatalog.checkStream`). One probe per room, kept for five minutes, a few at a time,
/// only while its card is on screen and only with On-Air Badges on: opening Favorites never asks every platform at once.
/// Playlist channels are never asked: an address that answers says nothing about whether anything is on.
public actor LiveStatusProbe {
    /// The raw values are what a kept baseline stores (`LiveOnAirTransitions`).
    public enum Status: String, Equatable, Sendable {
        /// The platform gave the room a stream.
        case live
        /// The platform said the room isn't broadcasting (a plugin's `NOT_LIVE`).
        case offline
    }

    /// On-Air Badges in Settings, on unless turned off. Off, no room is asked.
    public static let enabledKey = "live.onAirBadges"
    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: enabledKey) as? Bool ?? true }
    /// Hide Off-Air Rooms in Favorites' Live TV section, off by default (#11085).
    public static let hidesOfflineKey = "favorites.hideOfflineLive"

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
                enabled: @escaping @Sendable () -> Bool = { LiveStatusProbe.isEnabled() },
                resolve: @escaping Resolve = { try await LiveCatalog.checkStream($0) }) {
        self.lifetime = lifetime; self.retry = retry; self.limit = max(1, limit); self.now = now
        self.enabled = enabled; self.resolve = resolve
    }

    /// Whether a card can ask for the channel's status at all: a room of a platform this copy knows. A room kept from
    /// a platform the subscription no longer lists can't be asked, and a playlist channel isn't, so they show no badge.
    public static func probes(_ channel: Channel) -> Bool { LiveCatalog.isRoom(channel.url) }

    /// Whether `error` is the platform saying the room isn't broadcasting, rather than failing to say anything.
    public static func isOffAir(_ error: Error) -> Bool { (error as? LivePluginError)?.code == "NOT_LIVE" }

    /// Whether a favorited live channel stays visible when Hide Off-Air Rooms is on (#11085). Only rooms confirmed
    /// off air are hidden; live rooms, playlist channels and rooms not yet answered stay visible.
    public static func showsInFavorites(_ channel: Channel, status: Status?, hidingOffline: Bool) -> Bool {
        !(hidingOffline && LiveCatalog.isRoomAddress(channel.url) && status == .offline)
    }

    /// The status kept for the channel, while it is fresh.
    public func cached(_ channel: Channel) -> Status? { kept(channel.url.absoluteString) ?? nil }

    /// The kept answer while it is fresh: `.some(nil)` for a room that gave no answer a moment ago.
    private func kept(_ key: String) -> Status?? {
        guard let entry = results[key] else { return nil }
        return now().timeIntervalSince(entry.at) < (entry.status == nil ? retry : lifetime) ? .some(entry.status) : nil
    }

    /// The channel's status, kept or asked; nil for a channel it doesn't ask, with On-Air Badges off, when the platform
    /// didn't say, or when the caller went away (the card scrolled off) before its turn came.
    /// `evenWhenBadgesOff`: a caller with its own opt-in (live-room notifications) asks even with On-Air Badges
    /// off; the badges' switch governs the badges, not that caller's.
    public func probe(_ channel: Channel, evenWhenBadgesOff: Bool = false) async -> Status? {
        guard evenWhenBadgesOff || enabled(), Self.probes(channel) else { return nil }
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

/// Which favorited rooms have come on air since the last check (#11044), for the notifications the app sends
/// about them. Only a room last seen off air and now live counts: a room first seen live is the baseline being
/// taken (switching the alerts on never announces rooms already broadcasting), and a room the platform gave no
/// answer for keeps its last known state, so a failed check neither announces nor re-arms a room. Rooms no
/// longer favorited drop out of the baseline.
public enum LiveOnAirTransitions {
    /// `previous`: the last check's states by room address. `current`: this check's answers, nil where the
    /// platform didn't say. Answers the rooms that came on air, in `current`'s order, and the new baseline.
    public static func evaluate(previous: [String: LiveStatusProbe.Status],
                                current: [(channel: Channel, status: LiveStatusProbe.Status?)])
        -> (started: [Channel], baseline: [String: LiveStatusProbe.Status]) {
        var baseline: [String: LiveStatusProbe.Status] = [:]
        var started: [Channel] = []
        for (channel, status) in current {
            let key = channel.url.absoluteString
            guard baseline[key] == nil else { continue }
            if let status {
                baseline[key] = status
                if status == .live, previous[key] == .offline { started.append(channel) }
            } else if let known = previous[key] {
                baseline[key] = known
            }
        }
        return (started, baseline)
    }
}
