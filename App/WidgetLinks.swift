#if os(iOS) || os(macOS)
import SwiftUI
import TVCore
import WidgetData

/// What the widgets ask of the app (Docs/widgets.md): their links (`yingxia://widget/...`) and their buttons' intents.
@MainActor enum WidgetBridge {
    /// Connects the intents in Widgets/Shared/WidgetIntents.swift to this store. Called at launch, before an intent
    /// that started the app in the background runs.
    static func connect(_ store: Store) {
        AppLinkBridge.store = store
        WidgetCommands.music = { [weak store] command in
            guard let store else { return }
            music(command, store: store)
        }
        WidgetCommands.opener = { [weak store] url in
            guard let store, let link = WidgetLink(url: url) else { return }
            open(link, store: store)
        }
    }

    /// Handles a widget's link; false for any other URL.
    static func handle(_ url: URL, store: Store) -> Bool {
        guard let link = WidgetLink(url: url) else { return false }
        open(link, store: store)
        return true
    }

    static func open(_ link: WidgetLink, store: Store) {
        Task { await perform(link, store: store) }
    }

    // MARK: Music

    static func music(_ command: WidgetMusicCommand, store: Store) {
        guard !store.hiddenSections.contains(.music) else {
            // The button started the app: Music shows once the subscription is in.
            if awaitsSubscription(store) {
                Task {
                    await subscription(store)
                    if !store.hiddenSections.contains(.music) { music(command, store: store) }
                }
            }
            return
        }
        let music = store.music
        switch command {
        case .toggle:
            if music.track != nil { music.toggle() } else { play(store) }
        case .play:
            if music.track != nil { if !music.isPlaying { music.toggle() } } else { play(store) }
        case .pause:
            if music.isPlaying { music.pause() }
        case .next: music.next()
        case .previous: music.previous()
        case .playLiked: playLiked(store, shuffled: false)
        case .shuffleLiked: playLiked(store, shuffled: true)
        }
    }

    /// Play with nothing loaded: what was playing last, else the liked songs, shuffled.
    private static func play(_ store: Store) {
        if store.music.library.resumePoint != nil { store.music.resume() } else { playLiked(store, shuffled: true) }
    }

    /// The liked songs, from `start` (a song's id) or shuffled.
    static func playLiked(_ store: Store, shuffled: Bool, from start: String? = nil) {
        let tracks = store.favorites.musicTracks
        guard !tracks.isEmpty else { return }
        let source = MusicLikedView.title
        if let start, let index = tracks.firstIndex(where: { $0.id == start }) {
            store.music.play(MusicQueue(tracks: tracks, start: index, source: source))
        } else {
            store.music.play(shuffled ? .shuffled(tracks, source: source) : MusicQueue(tracks: tracks, start: 0, source: source))
        }
    }

    // MARK: Links

    private static func perform(_ link: WidgetLink, store: Store) async {
        // A widget set to another profile: open that one first (its passcode, if it is locked).
        if let id = link.profile, id != store.profile.id, let profile = Profiles.shared.all.first(where: { $0.id == id }) {
            await AppLock.shared.open(profile, in: store)
            guard store.profile.id == id else { return }
            // The app's pages start again for the new profile.
            try? await Task.sleep(for: .milliseconds(600))
        }
        if needsSubscription(link, store: store) { await subscription(store) }
        switch link {
        case let .watch(id, _):
            if let entry = store.visibleHistory.first(where: { $0.context.id == id }) { store.resume(entry) } else { show(.home, store) }
        case let .favorite(id, _):
            switch store.favorites.items.first(where: { $0.key == id }) {
            case let .video(video)?:
                if let listing = video.listingVideo(), let client = store.catalogClient(for: video) {
                    await push(Route { AnyView(VideoDetailView(video: listing, client: client)) }, in: .home, store)
                } else { show(.favorites, store) }
            case let .episode(episode)?: store.play(episode)
            default: show(.favorites, store)
            }
        case let .comic(id):
            let manga = MangaStore.shared
            // A widget written before the shelf key was escaped still links by the old key; a
            // current-key match wins, so a comic whose key that is keeps its own link.
            if let comic = manga.history.first(where: { $0.comic.identity == id })?.comic ?? manga.favorites.first(where: { $0.comic.identity == id })?.comic
                ?? manga.history.first(where: { $0.comic.legacyIdentity == id })?.comic ?? manga.favorites.first(where: { $0.comic.legacyIdentity == id })?.comic {
                await push(Route { AnyView(MangaDetailView(comic: comic, continuesReading: true)) }, in: .manga, store)
            } else { show(.manga, store) }
        case let .novel(id):
            if let book = NovelStore.shared.shelf.first(where: { $0.book.id == id })?.book {
                await push(Route { AnyView(NovelDetailView(book: book, continuesReading: true)) }, in: .novels, store)
            } else { show(.novels, store) }
        case let .channel(id, _):
            if let channel = store.favorites.liveChannels.first(where: { $0.id == id }) { store.watchFavorite(channel) } else { show(.live, store) }
        case let .show(id, _):
            if let show = store.followedShows.shows.first(where: { $0.id == id }) {
                await push(Route { AnyView(DiscoverDetailView(item: show.catalogItem)) }, in: .discover, store)
            } else { show(.discover, store) }
        case .upNext:
            let schedules = await AirSchedules.shared.cached(store.followedShows.shows.map(\.id))
            await push(Route { AnyView(DiscoverFollowingView(initial: schedules)) }, in: .discover, store)
        case .calendar: show(.discover, store)
        case let .section(section): show(appSection(section), store)
        case .nowPlaying: show(.music, store)
        case let .likedSongs(shuffled, _):
            guard !store.hiddenSections.contains(.music) else { return show(.home, store) }
            playLiked(store, shuffled: shuffled)
        case let .song(id, _):
            guard !store.hiddenSections.contains(.music) else { return show(.home, store) }
            playLiked(store, shuffled: false, from: id)
        }
    }

    /// Whether a link opens something only the subscription brings. A tap that starts the app arrives before it has
    /// loaded: the title then had no source and Music was still hidden, so the app only opened on Watch Now (#10197).
    private static func needsSubscription(_ link: WidgetLink, store: Store) -> Bool {
        switch link {
        case let .watch(id, _):
            guard let entry = store.visibleHistory.first(where: { $0.context.id == id }) else { return false }
            return entry.context.sourceKey != CloudFiles.sourceKey && (entry.completed || DownloadLibrary.shared.completedItem(for: entry.context) == nil)
        case .favorite, .channel: return true
        case let .section(section): return store.hiddenSections.contains(appSection(section))
        case .nowPlaying, .likedSongs, .song: return store.hiddenSections.contains(.music)
        case .comic: return store.hiddenSections.contains(.manga)
        case .novel: return store.hiddenSections.contains(.novels)
        case .show, .upNext, .calendar: return false
        }
    }

    private static func awaitsSubscription(_ store: Store) -> Bool {
        store.subscription == nil && store.subscriptions.contains(where: \.enabled)
    }

    /// Waits for the subscription, up to 10 s; not at all without one.
    private static func subscription(_ store: Store) async {
        for _ in 0..<100 where awaitsSubscription(store) { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func appSection(_ section: WidgetSection) -> AppSection {
        switch section {
        case .home: .home
        case .discover: .discover
        case .live: .live
        case .music: .music
        case .manga: .manga
        case .novels: .novels
        case .search: .search
        case .downloads: .downloads
        case .favorites: .favorites
        case .history: .history
        }
    }

    /// A section, or Watch Now when this build hides it (Music before a subscription, Comics without sources).
    private static func show(_ section: AppSection, _ store: Store) {
        if (try? AgentNavigator.open(section, in: store)) == nil { store.section = .home }
    }

    private static func push(_ route: Route, in section: AppSection, _ store: Store) async {
        do { try await AgentNavigator.push(route, in: section, store: store) } catch {
            try? await AgentNavigator.push(route, in: .home, store: store)
        }
    }
}
#endif

#if os(iOS) || os(macOS)
/// The app's own deep links (`AppLink`, #6550, #3142) and the Shortcuts actions built on them (App/MusicIntents.swift):
/// Global Search, a source's page, Play a URL and Continue Watching, reached from other apps and Shortcuts.
@MainActor enum AppLinkBridge {
    /// What a link did, for a shortcut to say when it couldn't.
    enum Outcome { case done, noSource, noHistory, noReading, searchOff }

    /// The app's store, for the Shortcuts actions, which run outside any view. Set at launch (`WidgetBridge.connect`),
    /// before an action that opened the app runs.
    static weak var store: Store?

    /// Handles one of the app's links; false for any other URL.
    static func handle(_ url: URL, store: Store) -> Bool {
        guard let link = AppLink(url: url) else { return false }
        Task { await perform(link, store: store) }
        return true
    }

    @discardableResult static func perform(_ link: AppLink, store: Store) async -> Outcome {
        switch link {
        case let .search(text):
            guard (try? AgentNavigator.open(.search, in: store)) != nil else { return .searchOff }
            // Just launched: the page shows at once, the search once the subscription has loaded.
            guard let config = await subscription(store) else { return .done }
            let model = store.searchModel
            // A link searches everything, whatever subscription the page was last limited to.
            model.limit(to: nil)
            model.draft = text
            model.search(text, config: config) { [store] site in store.leftOutOfSearch(site, origin: config.origin) }
            return .done
        case let .source(key):
            guard let config = await subscription(store), let site = site(key, in: config, store: store) else {
                show(.sites, store)
                return .noSource
            }
            let route = Route { AnyView(SiteView(site: site, origin: config.origin, jarURL: config.spiderURL)) }
            do { try await AgentNavigator.push(route, in: .sites, store: store) } catch {
                try? await AgentNavigator.push(route, in: .home, store: store)
            }
            return .done
        case let .play(url):
            // As Settings › Play a URL: `AppLink` let only an http or https address through.
            store.playing = Channel(name: L10n.text("URL Playback"), url: url)
            return .done
        case let .watch(code):
            WatchTogether.shared.join(code, store: store)
            return .done
        case .continueWatching:
            _ = await subscription(store)
            guard let entry = store.continueWatching.first else {
                show(.home, store)
                return .noHistory
            }
            store.resume(entry)
            return .done
        case .continueReading:
            // Whichever was read most recently: a shelf book (audiobooks too) or a comic (#8377).
            let book = NovelLibrary.shown(NovelStore.shared.shelf).max { $0.updated < $1.updated }
            let comic = MangaStore.shared.history.max { $0.updated < $1.updated }
            if let comic, book == nil || comic.updated > book!.updated {
                await push(Route { AnyView(MangaDetailView(comic: comic.comic, continuesReading: true)) }, in: .manga, store)
            } else if let book {
                await push(Route { AnyView(NovelDetailView(book: book.book, continuesReading: true)) }, in: .novels, store)
            } else {
                show(.novels, store)
                return .noReading
            }
            return .done
        }
    }

    /// A section, or Watch Now when this build hides it.
    private static func push(_ route: Route, in section: AppSection, _ store: Store) async {
        do { try await AgentNavigator.push(route, in: section, store: store) } catch {
            try? await AgentNavigator.push(route, in: .home, store: store)
        }
    }

    /// The sources a shortcut offers: those of the subscriptions that are on, without the ones hidden in Sources.
    static func sources(_ store: Store) async -> [(key: String, name: String)] {
        guard let config = await subscription(store) else { return [] }
        var seen = Set<String>()
        return config.sites.compactMap { site in
            guard !store.hiddenSources.contains(site, origin: config.origin), seen.insert(site.key).inserted else { return nil }
            return (site.key, site.name)
        }
    }

    /// A source by its key, else by its name; never one the viewer hid in Sources.
    private static func site(_ key: String, in config: Subscription, store: Store) -> Site? {
        let shown = config.sites.filter { !store.hiddenSources.contains($0, origin: config.origin) }
        return shown.first { $0.key == key } ?? shown.first { $0.sourceKey == key }
            ?? shown.first { $0.name.compare(key, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
    }

    /// The subscription, waiting up to 10 s for it right after launch.
    private static func subscription(_ store: Store) async -> Subscription? {
        for _ in 0..<40 where store.subscription == nil { try? await Task.sleep(for: .milliseconds(250)) }
        return store.subscription
    }

    /// A section, or Watch Now when this build hides it.
    private static func show(_ section: AppSection, _ store: Store) {
        if (try? AgentNavigator.open(section, in: store)) == nil { store.section = .home }
    }
}
#endif
