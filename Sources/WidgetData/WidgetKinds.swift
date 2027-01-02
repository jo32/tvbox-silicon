import Foundation

/// The widgets' kinds (WidgetKit's names for them). Lock Screen and desktop sizes of a widget share its kind.
public enum WidgetKind: String, CaseIterable, Sendable {
    case continueWatching = "ContinueWatching"
    case comics = "ContinueReadingComics"
    case novels = "ContinueReadingNovels"
    case upNext = "UpNext"
    case favorites = "Favorites"
    case liveChannels = "LiveChannels"
    case nowPlaying = "NowPlaying"
    case likedSongs = "LikedSongs"
    case quickActions = "QuickActions"
    case dashboard = "Dashboard"

    /// The widgets that show a profile's lists, and which of them changed between two snapshots.
    public static func changed(from old: WidgetProfileSnapshot?, to new: WidgetProfileSnapshot) -> Set<WidgetKind> {
        guard let old, old.profile == new.profile, old.locked == new.locked else {
            return [.continueWatching, .upNext, .favorites, .liveChannels, .likedSongs, .dashboard]
        }
        var kinds = Set<WidgetKind>()
        if old.watching != new.watching { kinds.insert(.continueWatching) }
        if old.upNext != new.upNext { kinds.insert(.upNext) }
        if old.favorites != new.favorites { kinds.insert(.favorites) }
        if old.channels != new.channels { kinds.insert(.liveChannels) }
        // The dashboard counts and rows these three lists.
        if old.watching != new.watching || old.upNext != new.upNext || old.channels != new.channels { kinds.insert(.dashboard) }
        if old.likedSongs != new.likedSongs { kinds.insert(.likedSongs) }
        return kinds
    }

    /// The same for what all profiles share. The profile list, lock, features, language and theme touch every widget.
    public static func changed(from old: WidgetSharedSnapshot?, to new: WidgetSharedSnapshot) -> Set<WidgetKind> {
        guard let old, old.currentProfile == new.currentProfile, old.profiles == new.profiles, old.appLocked == new.appLocked,
              old.features == new.features, old.language == new.language, old.theme == new.theme else { return Set(allCases) }
        var kinds = Set<WidgetKind>()
        if old.comics != new.comics { kinds.insert(.comics) }
        if old.novels != new.novels { kinds.insert(.novels) }
        if old.airingToday != new.airingToday { kinds.insert(.upNext) }
        // The dashboard's reading row and airing count.
        if old.comics != new.comics || old.novels != new.novels || old.airingToday != new.airingToday { kinds.insert(.dashboard) }
        return kinds
    }
}

/// Coalesces reload requests: the first one waits `debounce`, later ones join it, and two reloads are at least
/// `interval` apart. WidgetKit budgets reloads, and the app's data can change many times a second (a progress save,
/// a profile switch rebuilding every store).
public struct WidgetReloadThrottle: Sendable {
    public var debounce: TimeInterval
    public var interval: TimeInterval
    public private(set) var pending: Set<String> = []
    public private(set) var lastFire: Date?

    public init(debounce: TimeInterval, interval: TimeInterval) {
        self.debounce = debounce; self.interval = interval
    }

    /// Adds `kinds` to the next reload. Returns how long to wait before calling `fire`, or nil when a reload is
    /// already waiting (it will carry these kinds too) or there is nothing to reload.
    public mutating func request(_ kinds: Set<String>, now: Date) -> TimeInterval? {
        guard !kinds.isEmpty else { return nil }
        let idle = pending.isEmpty
        pending.formUnion(kinds)
        guard idle else { return nil }
        let spacing = lastFire.map { $0.addingTimeInterval(interval).timeIntervalSince(now) } ?? 0
        return max(debounce, spacing)
    }

    /// The kinds to reload now; the throttle starts counting the interval again.
    public mutating func fire(now: Date) -> Set<String> {
        defer { pending = []; lastFire = now }
        return pending
    }
}

/// What one widget needs, read from the container: the shared snapshot, the profile's, and the song playing.
public struct WidgetLibrary: Sendable {
    public var shared: WidgetSharedSnapshot?
    public var profile: WidgetProfileSnapshot?
    public var nowPlaying: WidgetNowPlaying?
    public var storage: WidgetStorage?

    public init(shared: WidgetSharedSnapshot? = nil, profile: WidgetProfileSnapshot? = nil, nowPlaying: WidgetNowPlaying? = nil,
                storage: WidgetStorage? = nil) {
        self.shared = shared; self.profile = profile; self.nowPlaying = nowPlaying; self.storage = storage
    }

    /// Reads the container. `profile` is the widget's chosen profile; nil (or one that is gone) follows the profile
    /// open in the app.
    public static func load(_ storage: WidgetStorage?, profile chosen: String? = nil) -> WidgetLibrary {
        guard let storage else { return WidgetLibrary() }
        let shared = storage.readShared()
        let known = shared?.profiles.map(\.id) ?? []
        let id = chosen.flatMap { known.contains($0) ? $0 : nil } ?? shared?.currentProfile ?? "main"
        return WidgetLibrary(shared: shared, profile: storage.readProfile(id), nowPlaying: storage.readNowPlaying(), storage: storage)
    }

    /// Nothing written yet: the app hasn't run since the widgets were added.
    public var isEmpty: Bool { shared == nil && profile == nil }

    /// A locked profile, or App Lock for what all profiles share.
    public var profileLocked: Bool { profile?.locked == true || shared?.appLocked == true }
    public var sharedLocked: Bool { shared?.appLocked == true }

    public var features: WidgetFeatures { shared?.features ?? WidgetFeatures() }

    public func items(_ list: WidgetList) -> [WidgetItem] {
        switch list {
        case .watching: profileLocked ? [] : profile?.watching ?? []
        case .favorites: profileLocked ? [] : profile?.favorites ?? []
        case .upNext: profileLocked ? [] : profile?.upNext ?? []
        case .airingToday: shared?.airingToday ?? []
        case .channels: profileLocked ? [] : profile?.channels ?? []
        case .likedSongs: profileLocked || !features.music ? [] : profile?.likedSongs ?? []
        case .comics: sharedLocked ? [] : shared?.comics ?? []
        case .novels: sharedLocked ? [] : shared?.novels ?? []
        }
    }

    public func isLocked(_ list: WidgetList) -> Bool {
        switch list {
        case .comics, .novels: sharedLocked
        case .airingToday: false
        default: profileLocked
        }
    }
}

/// The lists widgets show.
public enum WidgetList: String, CaseIterable, Sendable {
    case watching, favorites, upNext, airingToday, channels, likedSongs, comics, novels
}
