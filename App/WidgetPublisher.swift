#if os(iOS) || os(macOS)
import SwiftUI
import TVCore
import WidgetData
import WidgetKit

/// Keeps the widgets' snapshots in the App Group container up to date (Docs/widgets.md): watches the stores, writes
/// what changed a moment later, fetches the thumbnails, and reloads only the widgets whose data changed. Nothing new is
/// written while Incognito is on, and a locked profile writes no titles at all.
@MainActor final class WidgetPublisher {
    static let shared = WidgetPublisher()

    private let storage = WidgetStorage.appGroup()
    private weak var store: Store?
    private var libraryTask: Task<Void, Never>?
    private var musicTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?
    private var musicReloadTask: Task<Void, Never>?
    /// Library widgets reload at most every 20 s (WidgetKit budgets reloads); Now Playing within a second.
    private var reloads = WidgetReloadThrottle(debounce: 0.5, interval: 20)
    private var musicReloads = WidgetReloadThrottle(debounce: 0.2, interval: 1)
    private var writtenShared: WidgetSharedSnapshot?
    private var writtenProfiles: [String: WidgetProfileSnapshot] = [:]
    private var writtenNowPlaying: WidgetNowPlaying?
    /// Today's airings from the TMDB calendar, fetched at most every 6 hours.
    private var airing: (entries: [WidgetEntry], fetched: Date, language: String)?
    private var airingTask: Task<Void, Never>?
    #if os(iOS)
    /// Holds the app awake while `flush` writes and reloads; iOS suspends it seconds after it leaves the screen.
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    /// Whether this build can share data with widgets (signed with its App Group).
    var isAvailable: Bool { storage != nil }

    func attach(_ store: Store) {
        guard let storage, self.store == nil else { return }
        self.store = store
        writtenShared = storage.readShared()
        writtenNowPlaying = storage.readNowPlaying()
        observeLibrary()
        observeMusic()
        scheduleLibrary(after: 1)
        scheduleMusic()
    }

    /// Writes the latest at once and reloads the widgets now (the app is leaving the screen). The throttled reload
    /// waits in a sleeping task that a suspended app never finishes, so a change made just before going Home, such
    /// as deleting history, stayed on the widget until the app came back.
    func flush() {
        guard store != nil else { return }
        libraryTask?.cancel(); libraryTask = nil
        #if os(iOS)
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Widgets") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTask() }
            }
        }
        #endif
        Task {
            await publishLibrary()
            reloadNow()
            #if os(iOS)
            endBackgroundTask()
            #endif
        }
    }

    #if os(iOS)
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #endif

    // MARK: Watching for changes

    private func observeLibrary() {
        guard let store else { return }
        withObservationTracking {
            _ = store.profile; _ = store.visibleHistory; _ = store.visibleFavorites; _ = store.followedShows.shows
            _ = store.favorites.liveChannels; _ = store.favorites.musicTracks; _ = store.hiddenSections
            _ = MangaStore.shared.history; _ = NovelStore.shared.shelf; _ = Profiles.shared.all
            _ = Incognito.shared.isOn; _ = AppLockSettings.shared.isAppLockOn; _ = AppLockSettings.shared.guards(store.profile)
            _ = ColorThemes.shared.current
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleLibrary(after: 2); self?.observeLibrary() }
        }
    }

    private func observeMusic() {
        guard let store else { return }
        withObservationTracking {
            let music = store.music
            _ = music.track?.id; _ = music.isPlaying; _ = music.queue?.source; _ = music.library.resumePoint == nil
            _ = Incognito.shared.isOn; _ = store.hiddenSections
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleMusic(); self?.observeMusic() }
        }
    }

    /// One write after a burst of changes (a profile switch rebuilds every store; playback saves its place often).
    private func scheduleLibrary(after delay: Double) {
        guard libraryTask == nil else { return }
        libraryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.libraryTask = nil
            await self?.publishLibrary()
        }
    }

    private func scheduleMusic() {
        guard musicTask == nil else { return }
        musicTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.musicTask = nil
            await self?.publishMusic()
        }
    }

    // MARK: Library

    private func publishLibrary() async {
        guard let store, let storage, !Incognito.shared.covers(.video) else { return }
        let profile = store.profile, id = profile.id
        let locks = AppLockSettings.shared
        let hidden = store.hiddenSections
        let features = WidgetFeatures(music: !hidden.contains(.music), comics: !hidden.contains(.manga), novels: !hidden.contains(.novels))
        let language = L10n.resolvedLanguage()

        var entries: [WidgetEntry] = []
        var snapshot = WidgetProfileSnapshot(profile: WidgetProfile(id: id, name: profile.title), locked: locks.guards(profile))
        if !snapshot.locked {
            let watching = WidgetItems.watching(store.visibleHistory, profile: id)
            let favorites = WidgetItems.favorites(store.visibleFavorites, profile: id)
            let channels = WidgetItems.channels(store.favorites.liveChannels, profile: id)
            let songs = features.music ? WidgetItems.songs(store.favorites.musicTracks, profile: id) : []
            let shows = store.followedShows.shows
            let schedules = await AirSchedules.shared.cached(shows.map(\.id))
            let today = AirSchedule.day(Date())
            let upNext = WidgetItems.upNext(AirSchedule.upcoming(shows, schedules: schedules, today: today), profile: id) {
                DiscoverFollowing.caption($0, today: today)
            }
            entries = watching + favorites + channels + songs + upNext
            snapshot.watching = watching.map(\.item); snapshot.favorites = favorites.map(\.item)
            snapshot.channels = channels.map(\.item); snapshot.likedSongs = songs.map(\.item); snapshot.upNext = upNext.map(\.item)
        }

        // Comics (#7714) and books (#7599) are the open profile's now: a locked profile's stay out, as its videos do.
        let comics = locks.isAppLockOn || snapshot.locked ? [] : WidgetItems.comics(MangaStore.shared.history)
        let novels = locks.isAppLockOn || snapshot.locked ? [] : WidgetItems.novels(NovelStore.shared.shelf)
        let airingToday = currentAiring(language: TMDBMatch.language)
        entries += comics + novels + airingToday
        var shared = WidgetSharedSnapshot(
            currentProfile: id, profiles: Profiles.shared.all.map { WidgetProfile(id: $0.id, name: $0.title) },
            appLocked: locks.isAppLockOn, features: features, language: language, theme: Self.theme(),
            comics: comics.map(\.item), novels: novels.map(\.item), airingToday: airingToday.map(\.item))

        // Thumbnails first, so the reload draws them; an item whose picture can't be had shows a tinted tile.
        let missing = await saveImages(entries, in: storage)
        func clear(_ items: [WidgetItem]) -> [WidgetItem] {
            items.map { item in var item = item; if let image = item.image, missing.contains(image) { item.image = nil }; return item }
        }
        snapshot.watching = clear(snapshot.watching); snapshot.favorites = clear(snapshot.favorites); snapshot.upNext = clear(snapshot.upNext)
        snapshot.channels = clear(snapshot.channels); snapshot.likedSongs = clear(snapshot.likedSongs)
        shared.comics = clear(shared.comics); shared.novels = clear(shared.novels); shared.airingToday = clear(shared.airingToday)

        // A profile switch can land while the thumbnails load: that profile writes its own snapshot next.
        guard store.profile.id == id, !Incognito.shared.covers(.video) else { return }
        var kinds = Set<WidgetKind>()
        let previous = writtenProfiles[id] ?? storage.readProfile(id)
        if !Self.same(previous, snapshot) {
            kinds.formUnion(WidgetKind.changed(from: previous, to: snapshot))
            try? storage.write(snapshot)
            writtenProfiles[id] = snapshot
        }
        if !Self.same(writtenShared, shared) {
            kinds.formUnion(WidgetKind.changed(from: writtenShared, to: shared))
            try? storage.write(shared)
            writtenShared = shared
        }
        guard !kinds.isEmpty else { return }
        storage.removeProfiles(except: Set(shared.profiles.map(\.id)))
        storage.removeImages(keeping: storage.referencedImages())
        reload(kinds.map(\.rawValue))
    }

    /// Equal but for when they were made.
    private static func same(_ old: WidgetProfileSnapshot?, _ new: WidgetProfileSnapshot) -> Bool {
        guard var old else { return false }
        old.updated = new.updated
        return old == new
    }

    private static func same(_ old: WidgetSharedSnapshot?, _ new: WidgetSharedSnapshot) -> Bool {
        guard var old else { return false }
        old.updated = new.updated
        return old == new
    }

    /// What airs today, from the last fetch; starts a new one when that is old or in another language.
    private func currentAiring(language: String) -> [WidgetEntry] {
        let fresh = airing.map { Date().timeIntervalSince($0.fetched) < 6 * 3600 && $0.language == language
            && Calendar.current.isDateInToday($0.fetched) } ?? false
        if !fresh, airingTask == nil {
            airingTask = Task { [weak self] in
                var items: [TMDBCalendar.Item] = []
                for kind in [TMDBCalendar.Kind.tv, .anime] {
                    if let week = try? await TMDBCalendar.week(kind, language: language) { items += week.today()?.items ?? [] }
                }
                guard let self else { return }
                self.airingTask = nil
                // An empty answer (offline) keeps the last list and tries again next time.
                guard !items.isEmpty else { return }
                self.airing = (WidgetItems.airing(items), Date(), language)
                self.scheduleLibrary(after: 0.5)
            }
        }
        return airing?.entries ?? []
    }

    /// Saves the thumbnails not saved yet. Returns the names that couldn't be fetched.
    private func saveImages(_ entries: [WidgetEntry], in storage: WidgetStorage) async -> Set<String> {
        var sources: [String: WidgetImageSource] = [:]
        for entry in entries { if let source = entry.image, !storage.hasImage(source.fileName) { sources[source.fileName] = source } }
        var missing = Set<String>()
        for (name, source) in sources {
            if Task.isCancelled { missing.insert(name); continue }
            if let data = await Self.thumbnail(source) { try? storage.saveImage(data, name: name) } else { missing.insert(name) }
        }
        return missing
    }

    /// A thumbnail, through the same loaders and caches the app's own views use (headers, media server tokens).
    private static func thumbnail(_ source: WidgetImageSource) async -> Data? {
        switch source {
        case let .poster(url, headers):
            guard let image = await PosterPalette.image(url, headers: headers, pixels: WidgetImages.maxPixels) else { return nil }
            return WidgetImages.encode(image)
        case let .comic(source, url):
            guard let data = try? await MangaImages.shared.data(source: source, url: url, kind: .cover) else { return nil }
            return WidgetImages.thumbnail(data)
        }
    }

    /// The colour theme's highlight, canvas and panels, in sRGB.
    private static func theme() -> WidgetTheme {
        let palette = ColorThemes.shared.current.palette
        func rgb(_ color: Color) -> WidgetRGB {
            let resolved = color.resolve(in: EnvironmentValues())
            guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let converted = resolved.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
                  let parts = converted.components, parts.count >= 3 else { return WidgetRGB(0.5, 0.5, 0.5) }
            return WidgetRGB(Double(parts[0]), Double(parts[1]), Double(parts[2]))
        }
        return WidgetTheme(accentLight: rgb(palette.accentLight), accentDark: rgb(palette.accentDark),
                           canvasLight: rgb(palette.backdropLight), canvasDark: rgb(palette.backdropDark),
                           panelLight: rgb(palette.surfaceLight), panelDark: rgb(palette.surfaceDark))
    }

    // MARK: Music

    private func publishMusic() async {
        guard let store, let storage else { return }
        let music = store.music
        let track = music.track
        let incognito = !Incognito.remembers(playing: track?.source?.context)
        var now = WidgetNowPlaying(isPlaying: music.isPlaying, isPrivate: incognito && track != nil,
                                   canPlay: track != nil || music.library.resumePoint != nil)
        if let track, !incognito {
            now.title = track.title
            now.artist = track.artistLine.isEmpty ? nil : track.artistLine
            now.collection = music.queue?.source
            if let artwork = track.artwork {
                let source = WidgetImageSource.poster(artwork, headers: [:])
                if !storage.hasImage(source.fileName), let data = await Self.thumbnail(source) { try? storage.saveImage(data, name: source.fileName) }
                if storage.hasImage(source.fileName) { now.image = source.fileName }
            }
        }
        guard !now.sameContent(as: writtenNowPlaying) else { return }
        try? storage.write(now)
        writtenNowPlaying = now
        guard let delay = musicReloads.request([WidgetKind.nowPlaying.rawValue], now: Date()) else { return }
        musicReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self else { return }
            let kinds = self.musicReloads.fire(now: Date())
            for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
            if #available(iOS 18, macOS 26, *) { ControlCenter.shared.reloadControls(ofKind: "YingxiaPlayPause") }
        }
    }

    // MARK: Reloads

    private func reload(_ kinds: [String]) {
        guard let delay = reloads.request(Set(kinds), now: Date()) else { return }
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.reloadNow()
        }
    }

    /// Reloads what is waiting at once, without the throttle's wait.
    private func reloadNow() {
        reloadTask?.cancel(); reloadTask = nil
        let kinds = reloads.fire(now: Date())
        guard !kinds.isEmpty else { return }
        for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        if #available(iOS 18, macOS 26, *) { ControlCenter.shared.reloadControls(ofKind: "YingxiaContinueWatching") }
    }
}
#endif
