import Foundation
import Observation

/// Incognito mode (#3021): while it is on, the app remembers nothing new about what is watched, listened to, read or
/// searched. No Continue Watching or Recently Played entry, no resume position, no search history, no reading place,
/// and so nothing new for iCloud sync to carry. What was remembered before stays, and stays visible; turning it off
/// doesn't back-fill what was played meanwhile. What the viewer keeps on purpose (favorites, downloads, bookmarks,
/// a followed show) is not history and still works.
///
/// It can cover one kind of content at a time (#4749) — video, comics or novels — so reading a comic privately
/// doesn't also stop a film's place being kept. The plain switch still covers everything, as it always has, and a
/// saved plain switch from an older build reads as all three.
///
/// Every such write asks `remembers` first, so the rule lives in one place instead of in a check per store.
/// Thread-safe: some writers (the Bilibili heartbeat) are off the main actor.
@Observable public final class Incognito: @unchecked Sendable {
    public static let shared = Incognito()
    /// The device's standard defaults, not a profile's: the switch is about who is holding the device right now.
    public static let defaultsKey = "incognitoMode"
    static let scopesKey = "incognitoScopes"

    /// One kind of content incognito can cover on its own (#4749).
    public enum Scope: String, CaseIterable, Sendable {
        /// Video, and everything else that isn't a comic or a novel: music, podcasts, live channels, searches.
        case video, manga, novels

        /// The kind a played title is: an audiobook is a novel, though it plays in the music player.
        public static func of(_ context: PlaybackHistoryContext?) -> Scope {
            context.map(NovelListening.isAudiobook) == true ? .novels : .video
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var covered: Set<Scope>
    @ObservationIgnored private var session = UUID()

    /// Set while video and searches are covered. Private in-memory results must not survive leaving and re-entering Incognito.
    public var sessionID: UUID? {
        access(keyPath: \.isOn)
        return lock.withLock { covered.contains(.video) ? session : nil }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.stringArray(forKey: Self.scopesKey) {
            covered = Set(saved.compactMap(Scope.init(rawValue:)))
        } else {
            covered = defaults.bool(forKey: Self.defaultsKey) ? Set(Scope.allCases) : []
        }
    }

    /// The kinds covered now; empty is off. Saved as it changes so it stays until changed.
    public var scopes: Set<Scope> {
        get {
            access(keyPath: \.isOn)
            return lock.withLock { covered }
        }
        set {
            guard newValue != lock.withLock({ covered }) else { return }
            withMutation(keyPath: \.isOn) {
                lock.withLock {
                    if covered.contains(.video) != newValue.contains(.video) { session = UUID() }
                    covered = newValue
                }
                defaults.set(Scope.allCases.filter(newValue.contains).map(\.rawValue), forKey: Self.scopesKey)
                // The plain switch older builds read: on while anything is covered.
                defaults.set(!newValue.isEmpty, forKey: Self.defaultsKey)
            }
        }
    }

    /// Whether `scope` is covered.
    public func covers(_ scope: Scope) -> Bool { scopes.contains(scope) }

    /// Covers or uncovers one kind, leaving the others as they are.
    public func set(_ scope: Scope, covered: Bool) {
        var next = scopes
        if covered { next.insert(scope) } else { next.remove(scope) }
        scopes = next
    }

    /// The switch, saved as it changes so it stays on until turned off. On covers everything.
    public var isOn: Bool {
        get { !scopes.isEmpty }
        set { scopes = newValue ? Set(Scope.allCases) : [] }
    }

    public func toggle() { isOn.toggle() }

    /// The one check before history, a resume position, search history or reading progress is written.
    /// Not observed: writers ask at the moment they write, and views use `isOn`.
    /// Unscoped writers are the video, music and search ones, so they answer for `.video`;
    /// novel and comic writers ask for their own kind.
    public var remembers: Bool { remembers(.video) }

    /// Whether new history of `scope` may be written.
    public func remembers(_ scope: Scope) -> Bool { !lock.withLock { covered.contains(scope) } }

    /// `shared.remembers`, for writers that have no instance of their own to ask.
    public static var remembers: Bool { shared.remembers }
    public static func remembers(_ scope: Scope) -> Bool { shared.remembers(scope) }
}
