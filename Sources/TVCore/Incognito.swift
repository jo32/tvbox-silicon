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
    /// Kept in each profile's own defaults (#6542); the main profile's is the standard defaults, where the switch
    /// has always lived, so it carries over as it is.
    public static let defaultsKey = "incognitoMode"

    @ObservationIgnored private var defaults: UserDefaults
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var on: Bool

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
                let defaults = lock.withLock { on = newValue; return self.defaults }
                defaults.set(newValue, forKey: Self.defaultsKey)
            }
        }
    }

    public func toggle() { isOn.toggle() }

    /// Points the switch at another profile's defaults and reads that profile's own setting (#6542): turning
    /// incognito on for one profile no longer turns it on for every profile on the device. The store calls this
    /// when a profile opens, after the old profile's playback has stopped and saved its place under its own switch.
    public func use(_ defaults: UserDefaults) {
        let value = defaults.bool(forKey: Self.defaultsKey)
        withMutation(keyPath: \.isOn) {
            lock.withLock { self.defaults = defaults; on = value }
        }
    }

    /// The one check before history, a resume position, search history or reading progress is written.
    /// Not observed: writers ask at the moment they write, and views use `isOn`.
    public var remembers: Bool { !lock.withLock { on } }

    /// `shared.remembers`, for writers that have no instance of their own to ask.
    public static var remembers: Bool { shared.remembers }
}
