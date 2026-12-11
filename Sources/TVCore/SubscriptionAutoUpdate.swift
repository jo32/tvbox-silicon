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
