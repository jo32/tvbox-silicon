#if os(iOS) || os(macOS)
import AppIntents
import TVCore
#endif
#if os(iOS)

// Siri, Spotlight and Shortcuts (#845). "Play music in Yingxia" carries on where the music stopped, or plays the
// liked songs when there is nothing to carry on; "Shuffle my liked songs in Yingxia" shuffles them. Pause, Next and
// the rest already reach the app through the system's Now Playing controls. App Shortcuts need no Siri entitlement,
// and an audio intent plays without bringing the app to the front. Titles and phrases are in App/Resources/*.lproj.

struct PlayMusicIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Music"
    static let description = IntentDescription("Carries on with the music you were listening to, or plays your liked songs.")

    @MainActor func perform() async throws -> some IntentResult {
        let music = Store.shared.music
        if music.track != nil {
            if !music.isPlaying { music.toggle() }
        } else if music.library.resumePoint != nil {
            music.resume()
        } else {
            try MusicIntents.playLiked(shuffled: false)
        }
        return .result()
    }
}

struct ShuffleLikedSongsIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shuffle Liked Songs"
    static let description = IntentDescription("Shuffles the songs you liked.")

    @MainActor func perform() async throws -> some IntentResult {
        try MusicIntents.playLiked(shuffled: true)
        return .result()
    }
}

/// "Play a podcast in Yingxia" (#8377): carries on with the episode in the player, or starts the
/// newest unplayed one, without bringing the app to the front.
struct PlayPodcastIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Podcast"
    static let description = IntentDescription("Carries on with the podcast you were listening to, or plays the newest unplayed episode.")

    @MainActor func perform() async throws -> some IntentResult {
        let store = Store.shared
        if store.music.track?.source?.podcastKey != nil {
            if !store.music.isPlaying { store.music.toggle() }
        } else if store.music.track == nil, store.music.library.resumePoint?.queue.current?.source?.podcastKey != nil {
            store.music.resume()
        } else {
            // The list is read when Podcasts opens; Siri can ask before that.
            if store.podcasts.recent.isEmpty { await store.podcasts.reloadRecent() }
            guard let episode = store.podcasts.nextToPlay else { throw MusicIntentError.noPodcastEpisodes }
            PodcastPlayer.play(episode, in: store.podcasts.recent, store: store)
        }
        return .result()
    }
}

enum MusicIntents {
    @MainActor static func playLiked(shuffled: Bool) throws {
        let tracks = Store.shared.favorites.musicTracks
        guard !tracks.isEmpty else { throw MusicIntentError.noLikedSongs }
        let source = MusicLikedView.title
        Store.shared.music.play(shuffled ? .shuffled(tracks, source: source) : MusicQueue(tracks: tracks, start: 0, source: source))
    }
}

enum MusicIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noLikedSongs, noPodcastEpisodes
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noLikedSongs: "You have no liked songs yet. Like a song from its menu first."
        case .noPodcastEpisodes: "No unplayed podcast episodes. Subscribe to a show in Music, Podcasts first."
        }
    }
}

#endif

#if os(iOS) || os(macOS)
// Deep-link actions for Shortcuts (#6550, #3142, #6683): Search, Open Source, Play Link and Continue Watching, each
// doing what its `yingxia://` link does (`AppLink`, App/WidgetLinks.swift). They open the app.

struct SearchYingxiaIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Yingxia"
    static let description = IntentDescription("Opens Global Search and searches your sources for the words.")
    static let openAppWhenRun = true
    @Parameter(title: "Search For") var query: String

    @MainActor func perform() async throws -> some IntentResult {
        guard let text = AppLink.text(query) else { throw AppLinkIntentError.noWords }
        if await AppLinkBridge.perform(.search(text), store: try AppLinkBridge.current()) == .searchOff { throw AppLinkIntentError.searchOff }
        return .result()
    }
}

struct OpenSourceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Source"
    static let description = IntentDescription("Opens one of your sources.")
    static let openAppWhenRun = true
    @Parameter(title: "Source") var source: SourceEntity

    @MainActor func perform() async throws -> some IntentResult {
        if await AppLinkBridge.perform(.source(source.id), store: try AppLinkBridge.current()) == .noSource { throw AppLinkIntentError.noSource }
        return .result()
    }
}

struct PlayLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Link"
    static let description = IntentDescription("Plays a video link, as Play a URL in Settings does.")
    static let openAppWhenRun = true
    @Parameter(title: "Link") var link: URL

    @MainActor func perform() async throws -> some IntentResult {
        guard let url = AppLink.playable(link.absoluteString) else { throw AppLinkIntentError.notPlayable }
        await AppLinkBridge.perform(.play(url), store: try AppLinkBridge.current())
        return .result()
    }
}

struct ContinueWatchingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Watching"
    static let description = IntentDescription("Carries on with the latest title in your playback history.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        if await AppLinkBridge.perform(.continueWatching, store: try AppLinkBridge.current()) == .noHistory { throw AppLinkIntentError.noHistory }
        return .result()
    }
}

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static let description = IntentDescription("Carries on with the book or comic you read most recently.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        if await AppLinkBridge.perform(.continueReading, store: try AppLinkBridge.current()) == .noReading { throw AppLinkIntentError.noReading }
        return .result()
    }
}

/// A source of the subscriptions that are on, for Open Source; its id is the source's key.
struct SourceEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Source") }
    static var defaultQuery: SourceEntityQuery { SourceEntityQuery() }
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SourceEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [SourceEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    @MainActor func entities(matching string: String) async throws -> [SourceEntity] {
        await all().filter { $0.name.localizedCaseInsensitiveContains(string) || $0.id == string }
    }

    @MainActor func suggestedEntities() async throws -> [SourceEntity] { await all() }

    @MainActor private func all() async -> [SourceEntity] {
        guard let store = try? AppLinkBridge.current() else { return [] }
        return await AppLinkBridge.sources(store).map { SourceEntity(id: $0.key, name: $0.name) }
    }
}

extension AppLinkBridge {
    /// The store a Shortcuts action works on; the app always has one once it has launched.
    static func current() throws -> Store {
        guard let store else { throw AppLinkIntentError.notReady }
        return store
    }
}

enum AppLinkIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noWords, searchOff, noSource, notPlayable, noHistory, noReading, notReady
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Yingxia is still starting. Try again in a moment."
        case .noWords: "Enter the words to search for."
        case .searchOff: "Global Search isn't available right now."
        case .noSource: "That source isn't in your subscriptions, or it's hidden in Sources."
        case .notPlayable: "Only http and https links can be played."
        case .noHistory: "Nothing to continue yet: your playback history is empty."
        case .noReading: "Nothing to continue yet: no book or comic has been read."
        }
    }
}

struct YingxiaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        #if os(iOS)
        AppShortcut(intent: PlayMusicIntent(), phrases: [
            "Play music in \(.applicationName)",
            "Play music with \(.applicationName)",
            "Resume music in \(.applicationName)",
        ], shortTitle: "Play Music", systemImageName: "music.note")
        AppShortcut(intent: PlayPodcastIntent(), phrases: [
            "Play a podcast in \(.applicationName)",
            "Play podcasts in \(.applicationName)",
            "Resume my podcast in \(.applicationName)",
        ], shortTitle: "Play Podcast", systemImageName: "dot.radiowaves.left.and.right")
        AppShortcut(intent: ShuffleLikedSongsIntent(), phrases: [
            "Shuffle my liked songs in \(.applicationName)",
            "Play my liked songs in \(.applicationName)",
        ], shortTitle: "Shuffle Liked Songs", systemImageName: "heart.fill")
        #endif
        AppShortcut(intent: SearchYingxiaIntent(), phrases: [
            "Search in \(.applicationName)",
            "Search \(.applicationName)",
        ], shortTitle: "Search", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenSourceIntent(), phrases: [
            "Open a source in \(.applicationName)",
        ], shortTitle: "Open Source", systemImageName: "square.stack")
        AppShortcut(intent: PlayLinkIntent(), phrases: [
            "Play a link in \(.applicationName)",
            "Play a link with \(.applicationName)",
        ], shortTitle: "Play Link", systemImageName: "link")
        AppShortcut(intent: ContinueWatchingIntent(), phrases: [
            "Continue watching in \(.applicationName)",
            "Resume watching in \(.applicationName)",
        ], shortTitle: "Continue Watching", systemImageName: "play.circle")
        AppShortcut(intent: ContinueReadingIntent(), phrases: [
            "Continue reading in \(.applicationName)",
            "Resume reading in \(.applicationName)",
        ], shortTitle: "Continue Reading", systemImageName: "book")
    }
}
#endif
