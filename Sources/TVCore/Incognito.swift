import Foundation
import Observation

/// Incognito mode (#3021): while it is on, the app remembers nothing new about what is watched, listened to, read or
/// searched. No Continue Watching or Recently Played entry, no resume position, no search history, no reading place,
/// and so nothing new for iCloud sync to carry. What was remembered before stays, and stays visible; turning it off
/// doesn't back-fill what was played meanwhile. What the viewer keeps on purpose (favorites, downloads, bookmarks,
/// a followed show) is not history and still works.
///
/// It can cover one kind of content at a time (#4749) — video, music, comics or novels — so reading a comic
/// privately doesn't also stop a film's place being kept, and covering video no longer hides the music widget
/// with it (#10870). The plain switch still covers everything, as it always has, and a saved plain switch from
/// an older build reads as all four.
///
/// A source, or a whole subscription, can also be covered on its own: what is watched on it is never remembered,
/// while every other source still is. That is a standing choice about the source, like hiding it from Playback
/// History, not the switch about who is holding the device — so it is not part of `isOn`, and turning the switch
/// off leaves it in place. Any one cover — the switch, a kind, the source or its subscription — is enough.
///
/// Every such write asks `remembers` first, so the rule lives in one place instead of in a check per store.
/// Thread-safe: some writers (the Bilibili heartbeat) are off the main actor.
@Observable public final class Incognito: @unchecked Sendable {
    public static let shared = Incognito()
    /// Saved per profile's defaults (#11478); the main profile uses standard defaults.
    public static let defaultsKey = "incognitoMode"
    static let scopesKey = "incognitoScopes"
    /// Set once the saved scopes have been read with music as its own kind (#10870): before that, music
    /// followed video, so a saved cover that included video is read as covering music too, once.
    static let musicScopeKey = "incognitoMusicScope"
    static let privateSourcesKey = "incognitoPrivateSources"
    static let privateSubscriptionsKey = "incognitoPrivateSubscriptions"

    /// One kind of content incognito can cover on its own (#4749).
    public enum Scope: String, CaseIterable, Sendable {
        /// Video, live channels and searches. Music has its own kind (#10870); an audiobook is a novel.
        case video, music, manga, novels

        /// The kind a played title is: an audiobook is a novel, though it plays in the music player.
        public static func of(_ context: PlaybackHistoryContext?) -> Scope {
            context.map(NovelListening.isAudiobook) == true ? .novels : .video
        }
    }

    @ObservationIgnored private var defaults: UserDefaults
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var covered: Set<Scope>
    /// Sources covered on their own, by the subscription-qualified key `PinnedSources` and `HiddenSources` use.
    @ObservationIgnored private var privateSources: Set<String>
    /// Subscriptions covered whole, by their origin: every source of one is covered.
    @ObservationIgnored private var privateSubscriptions: Set<String>
    @ObservationIgnored private var session = UUID()

    /// Set while video and searches are covered. Private in-memory results must not survive leaving and re-entering Incognito.
    public var sessionID: UUID? {
        access(keyPath: \.isOn)
        return lock.withLock { covered.contains(.video) ? session : nil }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = Self.load(from: defaults)
        covered = loaded.covered
        privateSources = loaded.privateSources
        privateSubscriptions = loaded.privateSubscriptions
    }

    private static func load(from defaults: UserDefaults) -> (
        covered: Set<Scope>, privateSources: Set<String>, privateSubscriptions: Set<String>
    ) {
        var covered: Set<Scope>
        if let saved = defaults.stringArray(forKey: Self.scopesKey) {
            covered = Set(saved.compactMap(Scope.init(rawValue:)))
            // Music followed video before it had a kind of its own (#10870): a cover saved then that
            // included video covered music too, and reads that way once. After that the two are
            // chosen apart, so uncovering music alone stays uncovered across launches.
            if !defaults.bool(forKey: Self.musicScopeKey) {
                if covered.contains(.video) { covered.insert(.music) }
                defaults.set(Scope.allCases.filter(covered.contains).map(\.rawValue), forKey: Self.scopesKey)
                defaults.set(true, forKey: Self.musicScopeKey)
            }
        } else {
            covered = defaults.bool(forKey: Self.defaultsKey) ? Set(Scope.allCases) : []
        }
        let privateSources = Set(defaults.stringArray(forKey: Self.privateSourcesKey) ?? [])
        let privateSubscriptions = Set(defaults.stringArray(forKey: Self.privateSubscriptionsKey) ?? [])
        return (covered, privateSources, privateSubscriptions)
    }

    /// Switches to another profile's saved incognito state (#11478). Each profile keeps its own switch, scopes,
    /// and private source/subscription choices in its own defaults, and rotates any active private video session.
    public func open(defaults next: UserDefaults) {
        guard lock.withLock({ defaults !== next }) else { return }
        withMutation(keyPath: \.isOn) {
            let loaded = Self.load(from: next)
            lock.withLock {
                defaults = next
                if covered.contains(.video) || loaded.covered.contains(.video) { session = UUID() }
                covered = loaded.covered
                privateSources = loaded.privateSources
                privateSubscriptions = loaded.privateSubscriptions
            }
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
                let store = lock.withLock {
                    if covered.contains(.video) != newValue.contains(.video) { session = UUID() }
                    covered = newValue
                    return defaults
                }
                store.set(Scope.allCases.filter(newValue.contains).map(\.rawValue), forKey: Self.scopesKey)
                store.set(true, forKey: Self.musicScopeKey)
                // The plain switch older builds read: on while anything is covered.
                store.set(!newValue.isEmpty, forKey: Self.defaultsKey)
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

    /// A source's covered key: the subscription-qualified scope `PinnedSources` saves, so an unrelated
    /// subscription reusing the same source key is never covered by mistake.
    private static func sourceKey(origin: URL, sourceKey: String) -> String {
        EpisodeSkipSettings.scope(origin: origin, source: sourceKey, video: "")
    }

    /// Whether this source is covered on its own, or by its subscription being covered whole.
    public func coversSource(origin: URL, sourceKey: String) -> Bool {
        access(keyPath: \.isOn)
        // Lent by a friend for one room (`LentSubscriptions`): it couldn't be opened again.
        if LentSubscriptions.shared.contains(origin) { return true }
        return lock.withLock {
            // Asked for every card and every write: nothing covered costs nothing.
            if privateSubscriptions.isEmpty, privateSources.isEmpty { return false }
            return privateSubscriptions.contains(origin.absoluteString)
                || privateSources.contains(Self.sourceKey(origin: origin, sourceKey: sourceKey))
        }
    }

    /// Whether this source is covered on its own (not only through its subscription).
    public func coversSourceAlone(origin: URL, sourceKey: String) -> Bool {
        access(keyPath: \.isOn)
        return lock.withLock { !privateSources.isEmpty && privateSources.contains(Self.sourceKey(origin: origin, sourceKey: sourceKey)) }
    }

    /// Whether the source of what plays is covered. A Cloud Files entry has one source key for every drive, and its line
    /// names the drive, which is what the drive's own source page is saved under (as in `HiddenHistorySources`).
    public func coversSource(of context: PlaybackHistoryContext) -> Bool {
        if coversSource(origin: context.origin, sourceKey: context.sourceKey) { return true }
        guard context.sourceKey == CloudFiles.sourceKey else { return false }
        let drive = CloudFilesSource.keyPrefix + context.episodeFlag
        return lock.withLock { privateSources.contains { Self.parts($0)?[1] == drive } }
    }

    /// `[origin, source, video]` of a saved scope (`EpisodeSkipSettings.scope`).
    private static func parts(_ scope: String) -> [String]? {
        guard let parts = try? JSONDecoder().decode([String].self, from: Data(scope.utf8)), parts.count == 3 else { return nil }
        return parts
    }

    /// Covers or uncovers one source, leaving its subscription and every other source as they are.
    public func setSource(origin: URL, sourceKey: String, covered: Bool) {
        let key = Self.sourceKey(origin: origin, sourceKey: sourceKey)
        withMutation(keyPath: \.isOn) {
            let (store, saved) = lock.withLock {
                if covered { privateSources.insert(key) } else { privateSources.remove(key) }
                return (defaults, privateSources.sorted())
            }
            store.set(saved, forKey: Self.privateSourcesKey)
        }
    }

    /// Uncovers each source of a subscription that was covered on its own: a choice for the whole subscription replaces them.
    public func uncoverSources(of origin: URL) {
        withMutation(keyPath: \.isOn) {
            let (store, left) = lock.withLock {
                privateSources = privateSources.filter { Self.parts($0)?[0] != origin.absoluteString }
                return (defaults, privateSources.sorted())
            }
            store.set(left, forKey: Self.privateSourcesKey)
        }
    }

    /// Whether every source of this subscription is covered.
    public func coversSubscription(origin: URL) -> Bool {
        access(keyPath: \.isOn)
        return lock.withLock { privateSubscriptions.contains(origin.absoluteString) }
    }

    /// Covers or uncovers a whole subscription: every source of it, present and future.
    public func setSubscription(origin: URL, covered: Bool) {
        withMutation(keyPath: \.isOn) {
            let (store, saved) = lock.withLock {
                if covered { privateSubscriptions.insert(origin.absoluteString) }
                else { privateSubscriptions.remove(origin.absoluteString) }
                return (defaults, privateSubscriptions.sorted())
            }
            store.set(saved, forKey: Self.privateSubscriptionsKey)
        }
    }

    /// Covers saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        withMutation(keyPath: \.isOn) {
            let (store, sources, subscriptions) = lock.withLock {
                privateSources = Set(EpisodeSkipSettings.rescope(Array(privateSources), from: old, to: new))
                if privateSubscriptions.remove(old.absoluteString) != nil {
                    privateSubscriptions.insert(new.absoluteString)
                }
                return (defaults, privateSources.sorted(), privateSubscriptions.sorted())
            }
            store.set(sources, forKey: Self.privateSourcesKey)
            store.set(subscriptions, forKey: Self.privateSubscriptionsKey)
        }
    }

    /// The one check before history, a resume position, search history or reading progress is written.
    /// Not observed: writers ask at the moment they write, and views use `isOn`.
    /// Unscoped writers are the video and search ones, so they answer for `.video`; music, novel
    /// and comic writers ask for their own kind.
    public var remembers: Bool { remembers(.video) }

    /// Whether new history of `scope` may be written.
    public func remembers(_ scope: Scope) -> Bool { !lock.withLock { covered.contains(scope) } }

    /// Whether new history of `scope` from this source may be written: the kind, the source on its own, or its
    /// whole subscription being covered each stop it. A writer that knows no source asks `remembers(_:)` instead.
    public func remembers(_ scope: Scope, origin: URL, sourceKey: String) -> Bool {
        remembers(scope) && !coversSource(origin: origin, sourceKey: sourceKey)
    }

    /// Whether anything about what plays may be written or reported: its history and place, and what the viewer's own
    /// Trakt, media server, Bilibili account and audience hear. nil (a file or address of no source) asks the kind alone.
    public func remembers(playing context: PlaybackHistoryContext?) -> Bool {
        remembers(.of(context)) && context.map { !coversSource(of: $0) } ?? true
    }

    /// Whether what the music player plays may be written: Recently Played, Continue Playing and the
    /// now-playing widget (#10870). A catalog song has no context and asks for `.music`; an audiobook
    /// chapter is a novel, as in Playback History; a listening source's episode is music, with its
    /// source's own cover still applying.
    public func remembers(music context: PlaybackHistoryContext?) -> Bool {
        let scope: Scope = context.map(NovelListening.isAudiobook) == true ? .novels : .music
        return remembers(scope) && context.map { !coversSource(of: $0) } ?? true
    }

    /// Whether a choice made for one title (its speed, tracks, picture) may be kept. `scope` is the title's own key
    /// (`EpisodeSkipSettings.scope`), which names its source; any other key asks the kind alone.
    func remembers(title scope: String?) -> Bool {
        guard remembers else { return false }
        guard lock.withLock({ !privateSources.isEmpty || !privateSubscriptions.isEmpty }) || !LentSubscriptions.shared.isEmpty, let scope, let parts = Self.parts(scope),
              let origin = URL(string: parts[0]) else { return true }
        return !coversSource(origin: origin, sourceKey: parts[1])
    }

    /// `shared.remembers`, for writers that have no instance of their own to ask.
    public static var remembers: Bool { shared.remembers }
    public static func remembers(_ scope: Scope) -> Bool { shared.remembers(scope) }
    public static func remembers(playing context: PlaybackHistoryContext?) -> Bool { shared.remembers(playing: context) }
    public static func remembers(music context: PlaybackHistoryContext?) -> Bool { shared.remembers(music: context) }
    public static func remembers(_ scope: Scope, origin: URL, sourceKey: String) -> Bool {
        shared.remembers(scope, origin: origin, sourceKey: sourceKey)
    }
}
