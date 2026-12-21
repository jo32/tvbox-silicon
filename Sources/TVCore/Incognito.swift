import Foundation
import Observation

/// Incognito mode (#3021): while it is on, the app remembers nothing new about what is watched, listened to, read or
/// searched. No Continue Watching or Recently Played entry, no resume position, no search history, no reading place,
/// and so nothing new for iCloud sync to carry. What was remembered before stays, and stays visible; turning it off
/// doesn't back-fill what was played meanwhile. What the viewer keeps on purpose (favorites, downloads, bookmarks,
/// a followed show) is not history and still works.
///
/// Every such write asks `remembers` first, so the rule lives in one place instead of in a check per store.
/// Thread-safe: some writers (the Bilibili heartbeat) are off the main actor.
@Observable public final class Incognito: @unchecked Sendable {
    public static let shared = Incognito()
    /// The device's standard defaults, not a profile's: the switch is about who is holding the device right now.
    public static let defaultsKey = "incognitoMode"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var on: Bool
    @ObservationIgnored private var session = UUID()

    /// Private in-memory results must not survive leaving and re-entering Incognito.
    public var sessionID: UUID? {
        access(keyPath: \.isOn)
        return lock.withLock { on ? session : nil }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        on = defaults.bool(forKey: Self.defaultsKey)
    }

    /// The switch, saved as it changes so it stays on until turned off.
    public var isOn: Bool {
        get {
            access(keyPath: \.isOn)
            return lock.withLock { on }
        }
        set {
            guard newValue != lock.withLock({ on }) else { return }
            withMutation(keyPath: \.isOn) {
                lock.withLock { on = newValue; session = UUID() }
                defaults.set(newValue, forKey: Self.defaultsKey)
            }
        }
    }

    public func toggle() { isOn.toggle() }

    /// The one check before history, a resume position, search history or reading progress is written.
    /// Not observed: writers ask at the moment they write, and views use `isOn`.
    public var remembers: Bool { !lock.withLock { on } }

    /// `shared.remembers`, for writers that have no instance of their own to ask.
    public static var remembers: Bool { shared.remembers }
}
