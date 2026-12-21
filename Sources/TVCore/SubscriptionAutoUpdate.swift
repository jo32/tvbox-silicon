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

/// Background checks and the individual source pages use the same failure details and diagnostics.
public enum SourceRefresh {
    public enum Kind: String, Sendable {
        case video = "subscription", novel = "novel", lx = "LXSource", musicExtension = "MusicExtension"
        case comic = "manga", comicRepository = "manga.index", livePlugin = "plugins", liveSource = "plugins.index"

        var title: String {
            switch self {
            case .video: L10n.text("Video Subscription")
            case .novel: L10n.text("Book Source List")
            case .lx: L10n.text("LX Music Source")
            case .musicExtension: L10n.text("Music Extension")
            case .comic: L10n.text("Comic Source")
            case .comicRepository: L10n.text("Comic Source Repository")
            case .livePlugin: L10n.text("Live Plugin")
            case .liveSource: L10n.text("Live Plugin Source")
            }
        }
    }

    public struct Failure: Sendable, Hashable, Identifiable {
        public let id = UUID()
        public let kind: String
        public let name: String
        public let reason: String
        public let subscriptionAddress: String?

        fileprivate init(kind: Kind, name: String, reason: String, subscriptionAddress: String? = nil) {
            self.kind = kind.title
            self.name = name
            self.reason = reason
            self.subscriptionAddress = subscriptionAddress
        }

        public init(subscription: SubscriptionEntry, reason: String) {
            self.init(kind: .video, name: subscription.title, reason: reason, subscriptionAddress: subscription.address)
        }
    }

    /// Each library walks its own list serially. At most three libraries download at a time.
    public static func run(_ mode: SubscriptionAutoUpdate) async -> [Failure] {
        let jobs: [@Sendable () async -> [Failure]] = [
            { await NovelSources.shared.refreshAll(mode) },
            { await LXSourceLibrary.shared.refreshAll(mode) },
            { await MusicExtensionLibrary.shared.refreshAll(mode) },
            { await MangaSources.shared.refreshAll(mode) },
            { await LivePlugins.shared.refreshAll(mode) }
        ]
        return await withTaskGroup(of: [Failure].self) { group in
            var failures: [Failure] = []
            for (index, job) in jobs.enumerated() {
                if index >= 3 { failures += await group.next() ?? [] }
                if !group.addTaskUnlessCancelled(operation: job) { break }
            }
            for await batch in group { failures += batch }
            return failures
        }
    }

    public static func notice(_ failures: [Failure]) -> String? {
        failures.isEmpty ? nil : L10n.text("%lld sources could not be refreshed. Their last copies stay in use.", failures.count)
    }

    /// The individual library pages show the details directly under their Update All action.
    public static func detailedNotice(_ failures: [Failure]) -> String? {
        guard let summary = notice(failures) else { return nil }
        return ([summary] + failures.map { "\($0.name) — \($0.reason)" }).joined(separator: "\n")
    }

    public static func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
            || (error as? MusicProviderError) == .cancelled
    }

    public static func failure(_ kind: Kind, name: String, _ error: Error) -> Failure? {
        guard !isCancellation(error) else { return nil }
        Diagnostics.shared.failure("sources.refresh", kind.rawValue, error)
        let reason: String
        if (error as? URLError)?.code == .timedOut || (error as? MusicProviderError) == .timeout {
            reason = L10n.text("It took too long to answer.")
        } else if error is LivePluginError {
            reason = L10n.text("The plugin script failed to load. %@", String(error.localizedDescription.prefix(200)))
        } else {
            reason = error.localizedDescription
        }
        return Failure(kind: kind, name: name, reason: reason)
    }

    /// Check dates are local to this device. An unchanged script must not rewrite its library or trigger cloud sync.
    static func due(_ mode: SubscriptionAutoUpdate, address: URL?, defaults: UserDefaults, key: String, installed: Date) -> Bool {
        SourceSync.fetchable(address) != nil && mode.isDue(fetched: defaults.object(forKey: key) as? Date ?? installed)
    }
}
