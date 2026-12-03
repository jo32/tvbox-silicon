#if os(iOS) || os(macOS)
import SwiftUI
import TVCore
import WidgetData

/// What the widgets ask of the app (Docs/widgets.md): their links (`yingxia://widget/...`) and their buttons' intents.
@MainActor enum WidgetBridge {
    /// Connects the intents in Widgets/Shared/WidgetIntents.swift to this store. Called at launch, before an intent
    /// that started the app in the background runs.
    static func connect(_ store: Store) {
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
        guard !store.hiddenSections.contains(.music) else { return }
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
            if let comic = manga.history.first(where: { $0.comic.identity == id })?.comic ?? manga.favorites.first(where: { $0.comic.identity == id })?.comic {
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
