import Foundation

/// Sources › Auto Update Subscriptions (#5736): when subscriptions refresh by themselves. It replaced the Update on
/// Launch switch; that switch's On is On Launch. The modes that go by days refresh, when the app or a profile opens,
/// only the subscriptions last fetched that many calendar days ago or more.
public enum SubscriptionAutoUpdate: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case onLaunch = -1
    case daily = 1
    case everyThreeDays = 3
    case everySevenDays = 7

    /// The setting's key (global, shared by profiles).
    public static let key = "subscriptions.autoUpdateInterval"
    /// The Update on Launch switch it replaced.
    public static let legacyKey = "subscriptions.autoUpdate"

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .off: L10n.text("Off")
        case .onLaunch: L10n.text("On Launch")
        case .daily: L10n.text("Every Day")
        case .everyThreeDays: L10n.text("Every 3 Days")
        case .everySevenDays: L10n.text("Every 7 Days")
        }
    }

    /// The setting as saved; before it was ever written, what the old switch said.
    public static func current(_ defaults: UserDefaults = .standard) -> SubscriptionAutoUpdate {
        if let raw = defaults.object(forKey: key) as? Int { return SubscriptionAutoUpdate(rawValue: raw) ?? .off }
        return defaults.bool(forKey: legacyKey) ? .onLaunch : .off
    }

    /// Moves the old switch over once: On becomes On Launch, Off stays Off.
    public static func migrate(_ defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: key) == nil, defaults.object(forKey: legacyKey) != nil else { return }
        defaults.set(current(defaults).rawValue, forKey: key)
        defaults.removeObject(forKey: legacyKey)
    }

    /// Whether a subscription last fetched at `fetched` refreshes now. On Launch: always; Off: never. By days, it counts
    /// calendar days, so Every Day refreshes on the first open of each day, not 24 hours after the last fetch. A
    /// subscription without a saved copy is always due.
    public func isDue(fetched: Date?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch self {
        case .off: return false
        case .onLaunch: return true
        case .daily, .everyThreeDays, .everySevenDays:
            guard let fetched else { return true }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: fetched), to: calendar.startOfDay(for: now)).day ?? 0
            return days >= rawValue
        }
    }

    /// The next choice, for the Apple TV row, which steps through them.
    public var next: SubscriptionAutoUpdate {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
}

/// Background checks and the individual source pages report failures the same way: which item, and why.
public enum SourceRefresh {
    /// What kind of item an update was for. The order is the order the failure list shows them in.
    public enum Kind: Int, Sendable, Comparable, CaseIterable {
        case subscription, bookSourceList, lxSource, musicExtension, comicSource, comicSourceList, livePlugin, livePluginSource, playerLayout

        /// The heading the item is listed under; a source list goes with the sources it serves.
        public var title: String {
            switch self {
            case .subscription: L10n.text("Subscriptions")
            case .bookSourceList: L10n.text("Book Sources")
            case .lxSource: L10n.text("LX Music Sources")
            case .musicExtension: L10n.text("Music Extensions")
            case .comicSource, .comicSourceList: L10n.text("Comic Sources")
            case .livePlugin, .livePluginSource: L10n.text("Live Plugins")
            case .playerLayout: L10n.text("Player Layouts")
            }
        }

        /// Everything but video subscriptions: what `run` checks.
        public static let libraries = Set(allCases).subtracting([.subscription])

        public static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// An item an update left on its last copy. `item` is its identity in its own library (a subscription's or a
    /// list's address, a source's ID), so its page can mark the row.
    public struct Failure: Hashable, Sendable, Identifiable {
        public let kind: Kind
        public let item: String
        public let name: String
        public let reason: String
        public var id: String { "\(kind.rawValue) \(item)" }

        public init(_ kind: Kind, item: String, name: String, reason: String) {
            self.kind = kind; self.item = item; self.name = name; self.reason = reason
        }
    }

    /// Each library walks its own list serially. At most three libraries download at a time.
    public static func run(_ mode: SubscriptionAutoUpdate) async -> [Failure] {
        let jobs: [@Sendable () async -> [Failure]] = [
            { await NovelSources.shared.refreshAll(mode) },
            { await LXSourceLibrary.shared.refreshAll(mode) },
            { await MusicExtensionLibrary.shared.refreshAll(mode) },
            { await MangaSources.shared.refreshAll(mode) },
            { await LivePlugins.shared.refreshAll(mode) },
            { await PlayerLayoutLibrary.shared.refreshAll(mode) }
        ]
        return await withTaskGroup(of: [Failure].self) { group in
            var failures: [Failure] = []
            for (index, job) in jobs.enumerated() {
                if index >= 3 { failures += await group.next() ?? [] }
                if !group.addTaskUnlessCancelled(operation: job) { break }
            }
            for await batch in group { failures += batch }
            return failures.sorted { $0.kind < $1.kind }
        }
    }

    /// One line for a status row: the subscription by name when it is the only one, else how many.
    public static func notice(_ failures: [Failure]) -> String? {
        guard let first = failures.first else { return nil }
        guard failures.allSatisfy({ $0.kind == .subscription }) else {
            return L10n.text("%lld sources could not be refreshed. Their last copies stay in use.", failures.count)
        }
        return failures.count == 1 ? L10n.text("%@ could not be refreshed; its last copy stays in use.", first.name)
            : L10n.text("%lld subscriptions could not be refreshed; their last copies stay in use.", failures.count)
    }

    /// The failure to show for `error`, or nil when the update was cancelled (a profile switch, a page closing).
    public static func failure(_ kind: Kind, item: String, name: String, _ error: Error) -> Failure? {
        guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled,
              (error as? MusicProviderError) != .cancelled else { return nil }
        Diagnostics.shared.failure("sources.refresh", "\(kind)", error)
        return Failure(kind, item: item, name: name, reason: reason(error))
    }

    /// Why, in the viewer's words. A timeout reads the same whichever client gave up.
    public static func reason(_ error: Error) -> String {
        if (error as? URLError)?.code == .timedOut || (error as? MusicProviderError) == .timeout {
            return L10n.text("It took too long to answer.")
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Check dates are local to this device. An unchanged script must not rewrite its library or trigger cloud sync.
    static func due(_ mode: SubscriptionAutoUpdate, address: URL?, defaults: UserDefaults, key: String, installed: Date) -> Bool {
        SourceSync.fetchable(address) != nil && mode.isDue(fetched: defaults.object(forKey: key) as? Date ?? installed)
    }
}
