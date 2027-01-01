import AppIntents
import SwiftUI
import WidgetData
import WidgetKit

/// Reads the App Group container the app writes (App/WidgetPublisher.swift). Nothing here touches the network.
enum WidgetEntries {
    static let storage = WidgetStorage.appGroup()

    /// The app's language, for the gallery's names and descriptions.
    static var strings: WidgetStrings { WidgetStrings(language: storage?.readShared()?.language) }

    /// `perList` caps how many thumbnails each list decodes (the dashboard draws a few of many lists, and the
    /// extension's memory is small); lists it doesn't name get `WidgetLimits.shown`.
    static func entry(profile: String?, lists: [WidgetList], nowPlaying: Bool = false, date: Date = Date(),
                      perList: [WidgetList: Int] = [:]) -> YingxiaEntry {
        let library = WidgetLibrary.load(storage, profile: profile)
        let items = lists.flatMap { library.items($0).prefix(perList[$0] ?? WidgetLimits.shown) }
        let images = WidgetImageSet.load(items, extra: [nowPlaying ? library.nowPlaying?.image : nil], from: storage)
        return YingxiaEntry(date: date, library: library, images: images)
    }

    static func sample(date: Date = Date()) -> YingxiaEntry {
        YingxiaEntry(date: date, library: WidgetSamples.library(now: date), images: WidgetSamples.images, isSample: true)
    }

    /// The real entry, or sample content for the gallery's preview while the real lists are empty.
    static func preview(_ real: YingxiaEntry, lists: [WidgetList], nowPlaying: Bool = false) -> YingxiaEntry {
        let empty = lists.allSatisfy { real.library.items($0).isEmpty } && (!nowPlaying || real.library.nowPlaying?.title == nil)
        return empty && !real.library.profileLocked ? sample() : real
    }

    /// Now, and the next midnights, so "Today" and "Tomorrow" move on without the app.
    static func days(from now: Date, count: Int) -> [Date] {
        var dates = [now]
        var day = Calendar.current.startOfDay(for: now)
        for _ in 0..<count {
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: day) else { break }
            dates.append(next.addingTimeInterval(1)); day = next
        }
        return dates
    }
}

enum WidgetLimits {
    /// The most any family shows of a list.
    static let shown = 8
}

/// The profile whose library a widget shows (Edit Widget). Nil follows the profile open in the app.
struct WidgetProfileEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: LocalizedStringResource("Profile", table: "Widgets"))
    static let defaultQuery = WidgetProfileQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct WidgetProfileQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetProfileEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [WidgetProfileEntity] {
        (WidgetEntries.storage?.readShared()?.profiles ?? []).map { WidgetProfileEntity(id: $0.id, name: $0.name) }
    }
}

struct ProfileWidgetIntent: WidgetConfigurationIntent {
    static let title = LocalizedStringResource("Profile", table: "Widgets")
    static let description = IntentDescription(LocalizedStringResource("Choose whose library this widget shows.", table: "Widgets"))

    @Parameter(title: LocalizedStringResource("Profile", table: "Widgets"))
    var profile: WidgetProfileEntity?
}

/// A widget that follows a profile: Continue Watching, Up Next, Favorites, Live TV, Liked Songs.
struct ProfileProvider: AppIntentTimelineProvider {
    let lists: [WidgetList]
    /// Midnights to add entries for (Up Next's day names).
    var days = 0

    func placeholder(in context: Context) -> YingxiaEntry { WidgetEntries.sample() }

    func snapshot(for configuration: ProfileWidgetIntent, in context: Context) async -> YingxiaEntry {
        let entry = WidgetEntries.entry(profile: configuration.profile?.id, lists: lists)
        return context.isPreview ? WidgetEntries.preview(entry, lists: lists) : entry
    }

    func timeline(for configuration: ProfileWidgetIntent, in context: Context) async -> Timeline<YingxiaEntry> {
        let dates = WidgetEntries.days(from: Date(), count: days)
        let entries = dates.map { WidgetEntries.entry(profile: configuration.profile?.id, lists: lists, date: $0) }
        return Timeline(entries: entries, policy: days > 0 ? .after(dates.last!.addingTimeInterval(3600)) : .never)
    }
}

/// The Dashboard's configuration: the profile, plus which rows it shows and how tightly. The defaults show
/// everything, so the widget needs no setup.
struct DashboardWidgetIntent: WidgetConfigurationIntent {
    static let title = LocalizedStringResource("Dashboard", table: "Widgets")
    static let description = IntentDescription(LocalizedStringResource("Choose whose library this widget shows.", table: "Widgets"))

    @Parameter(title: LocalizedStringResource("Profile", table: "Widgets"))
    var profile: WidgetProfileEntity?

    @Parameter(title: LocalizedStringResource("Show Live TV", table: "Widgets"), default: true)
    var showLive: Bool

    @Parameter(title: LocalizedStringResource("Show Reading", table: "Widgets"), default: true)
    var showReading: Bool

    @Parameter(title: LocalizedStringResource("Compact Rows", table: "Widgets"), default: false)
    var compact: Bool
}

/// The Dashboard: several lists in one entry, each capped to the thumbnails its row draws. Counts come from the
/// snapshot lists themselves, so airing today decodes no pictures at all.
struct DashboardProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> YingxiaEntry { WidgetEntries.sample() }

    private func lists(_ configuration: DashboardWidgetIntent) -> [WidgetList] {
        [.watching, .upNext, .airingToday] + (configuration.showLive ? [.channels] : [])
            + (configuration.showReading ? [.comics, .novels] : [])
    }

    private func entry(_ configuration: DashboardWidgetIntent, date: Date = Date()) -> YingxiaEntry {
        var entry = WidgetEntries.entry(profile: configuration.profile?.id, lists: lists(configuration), date: date,
                                        perList: [.watching: 1, .upNext: 3, .airingToday: 0, .channels: 6, .comics: 2, .novels: 2])
        entry.dashboard = WidgetDashboardOptions(showLive: configuration.showLive, showReading: configuration.showReading,
                                                 compact: configuration.compact)
        return entry
    }

    func snapshot(for configuration: DashboardWidgetIntent, in context: Context) async -> YingxiaEntry {
        let entry = entry(configuration)
        return context.isPreview ? WidgetEntries.preview(entry, lists: lists(configuration)) : entry
    }

    func timeline(for configuration: DashboardWidgetIntent, in context: Context) async -> Timeline<YingxiaEntry> {
        // Midnights too, so the airing count and My Shows move on without the app.
        let dates = WidgetEntries.days(from: Date(), count: 3)
        return Timeline(entries: dates.map { entry(configuration, date: $0) },
                        policy: .after(dates.last!.addingTimeInterval(3600)))
    }
}

/// A widget on what all profiles share, or on nothing stored: comics, novels, music, Quick Actions.
struct SharedProvider: TimelineProvider {
    let lists: [WidgetList]
    var nowPlaying = false

    func placeholder(in context: Context) -> YingxiaEntry { WidgetEntries.sample() }

    func getSnapshot(in context: Context, completion: @escaping (YingxiaEntry) -> Void) {
        let entry = WidgetEntries.entry(profile: nil, lists: lists, nowPlaying: nowPlaying)
        completion(context.isPreview ? WidgetEntries.preview(entry, lists: lists, nowPlaying: nowPlaying) : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<YingxiaEntry>) -> Void) {
        completion(Timeline(entries: [WidgetEntries.entry(profile: nil, lists: lists, nowPlaying: nowPlaying)], policy: .never))
    }
}

/// The widget's size, for views that lay out by it.
struct WidgetFamilyReader<Content: View>: View {
    @Environment(\.widgetFamily) private var family
    @ViewBuilder let content: (WidgetFamily) -> Content
    var body: some View { content(family) }
}
