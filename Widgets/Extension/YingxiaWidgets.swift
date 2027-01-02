import AppIntents
import SwiftUI
import WidgetData
import WidgetKit

// Yingxia's widgets (Docs/widgets.md). The views are in Widgets/Shared, which the app compiles too.

@main
struct YingxiaWidgets: WidgetBundle {
    var body: some Widget {
        ContinueWatchingWidget()
        ComicsWidget()
        NovelsWidget()
        UpNextWidget()
        FavoritesWidget()
        LiveChannelsWidget()
        QuickActionsWidget()
        DashboardWidget()
        // Offered in every build. While Music is hidden (an App Store/TestFlight build before a subscription is added)
        // they show a neutral "Open Yingxia" state and their buttons do nothing (WidgetBridge.music).
        NowPlayingWidget()
        LikedSongsWidget()
        if #available(iOS 18, macOS 26, *) {
            SearchControl()
            ContinueWatchingControl()
            MusicPlayPauseControl()
        }
    }
}

private extension WidgetConfiguration {
    func families(_ desktop: [WidgetFamily], lockScreen: [WidgetFamily] = []) -> some WidgetConfiguration {
        #if os(iOS)
        supportedFamilies(desktop + lockScreen)
        #else
        supportedFamilies(desktop)
        #endif
    }
}

#if os(iOS)
private let ring: [WidgetFamily] = [.accessoryCircular], card: [WidgetFamily] = [.accessoryRectangular], line: [WidgetFamily] = [.accessoryInline]
#else
private let ring: [WidgetFamily] = [], card: [WidgetFamily] = [], line: [WidgetFamily] = []
#endif

struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return AppIntentConfiguration(kind: WidgetKind.continueWatching.rawValue, intent: ProfileWidgetIntent.self,
                                      provider: ProfileProvider(lists: [.watching])) { entry in
            WidgetFamilyReader { WidgetListView(spec: .watching(entry.strings), entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Continue Watching")))
        .description(Text(strings.text("Pick up the shows and movies you're watching.")))
        .families([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge], lockScreen: ring + card + line)
    }
}

struct ComicsWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return StaticConfiguration(kind: WidgetKind.comics.rawValue, provider: SharedProvider(lists: [.comics])) { entry in
            WidgetFamilyReader { WidgetListView(spec: .comics(entry.strings), entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Continue Reading: Comics")))
        .description(Text(strings.text("Open a comic at the page where you stopped.")))
        .families([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge], lockScreen: ring + card)
    }
}

struct NovelsWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return StaticConfiguration(kind: WidgetKind.novels.rawValue, provider: SharedProvider(lists: [.novels])) { entry in
            WidgetFamilyReader { WidgetListView(spec: .novels(entry.strings), entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Continue Reading: Novels")))
        .description(Text(strings.text("Open a book where you stopped.")))
        .families([.systemSmall, .systemMedium, .systemLarge], lockScreen: card)
    }
}

struct UpNextWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return AppIntentConfiguration(kind: WidgetKind.upNext.rawValue, intent: ProfileWidgetIntent.self,
                                      provider: ProfileProvider(lists: [.upNext, .airingToday], days: 3)) { entry in
            WidgetFamilyReader { family in
                WidgetListView(spec: .upNext(entry.strings, airing: entry.library.items(.upNext).isEmpty), entry: entry, family: family)
            }
            .widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("My Shows")))
        .description(Text(strings.text("New episodes of the shows you follow, and what airs today.")))
        .families([.systemSmall, .systemMedium, .systemLarge], lockScreen: card + line)
    }
}

struct FavoritesWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return AppIntentConfiguration(kind: WidgetKind.favorites.rawValue, intent: ProfileWidgetIntent.self,
                                      provider: ProfileProvider(lists: [.favorites])) { entry in
            WidgetFamilyReader { WidgetPosterWall(entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Favorites")))
        .description(Text(strings.text("Your favorite shows and movies, a tap away.")))
        .families([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

struct LiveChannelsWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return AppIntentConfiguration(kind: WidgetKind.liveChannels.rawValue, intent: ProfileWidgetIntent.self,
                                      provider: ProfileProvider(lists: [.channels])) { entry in
            WidgetFamilyReader { WidgetChannelGrid(entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Live TV")))
        .description(Text(strings.text("Your favorite channels, ready to play.")))
        .families([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct QuickActionsWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return StaticConfiguration(kind: WidgetKind.quickActions.rawValue, provider: SharedProvider(lists: [])) { entry in
            WidgetFamilyReader { WidgetQuickActionsView(entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Quick Actions")))
        .description(Text(strings.text("Search, or jump to a section.")))
        .families([.systemSmall, .systemMedium])
    }
}

struct DashboardWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return AppIntentConfiguration(kind: WidgetKind.dashboard.rawValue, intent: DashboardWidgetIntent.self,
                                      provider: DashboardProvider()) { entry in
            WidgetFamilyReader { WidgetDashboardView(entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Dashboard")))
        .description(Text(strings.text("Your watching, shows, live TV and reading at a glance.")))
        .families([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return StaticConfiguration(kind: WidgetKind.nowPlaying.rawValue, provider: SharedProvider(lists: [], nowPlaying: true)) { entry in
            WidgetFamilyReader { WidgetNowPlayingView(entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Now Playing")))
        .description(Text(strings.text("Play, pause and skip songs.")))
        .families([.systemSmall, .systemMedium], lockScreen: ring + card)
    }
}

struct LikedSongsWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = WidgetEntries.strings
        return AppIntentConfiguration(kind: WidgetKind.likedSongs.rawValue, intent: ProfileWidgetIntent.self,
                                      provider: ProfileProvider(lists: [.likedSongs])) { entry in
            WidgetFamilyReader { WidgetLikedSongsView(entry: entry, family: $0) }.widgetEnvironment(entry)
        }
        .configurationDisplayName(Text(strings.text("Liked Songs")))
        .description(Text(strings.text("Shuffle or play the songs you liked.")))
        .families([.systemSmall, .systemMedium, .systemLarge])
    }
}
