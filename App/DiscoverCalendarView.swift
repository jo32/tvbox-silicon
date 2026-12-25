import SwiftUI
import TVCore

/// Discover's series shelf and its week page read the same public calendar. Work belongs to a region, language
/// and server, not to the current profile's selection. A previous request can finish without changing another
/// region's shelf; per-key sharing also avoids asking twice when the user picks a region in the week page.
@MainActor @Observable final class DiscoverSeriesCalendars {
    static let shared = DiscoverSeriesCalendars()
    private var weeks: [String: TMDBCalendar.Week] = [:]
    @ObservationIgnored private var reading: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var running: [String: Task<TMDBCalendar.Week?, Never>] = [:]

    private func key(_ region: TMDBCalendar.Region, language: String) -> String {
        AnswerCache.discoverKey(region.discoverCacheList, language: language)
    }

    func week(_ region: TMDBCalendar.Region, language: String = TMDBMatch.language) -> TMDBCalendar.Week? {
        weeks[key(region, language: language)]
    }

    /// Read the selected region's kept answer without using the network, including at app preload.
    func restore(_ region: TMDBCalendar.Region, language: String = TMDBMatch.language) async {
        await restore(key(region, language: language))
    }

    private func restore(_ key: String) async {
        guard weeks[key] == nil else { return }
        if let existing = reading[key] { return await existing.value }
        let task = Task {
            let kept = await Task.detached(priority: .userInitiated) {
                AnswerCache.shared.kept(TMDBCalendar.Week.self, for: key)?.value
            }.value
            // Another caller may already have refreshed this exact cache key.
            if weeks[key] == nil, let kept, kept.current() { weeks[key] = kept }
            reading[key] = nil
        }
        reading[key] = task
        await task.value
    }

    @discardableResult func load(_ region: TMDBCalendar.Region, refresh: Bool = false, freshFor: TimeInterval = 5 * 60,
                                language: String = TMDBMatch.language) async -> TMDBCalendar.Week? {
        let cacheKey = key(region, language: language)
        if let existing = running[cacheKey] {
            let value = await existing.value
            guard refresh else { return value }
            if let next = running[cacheKey] { return await next.value }
        }
        let task = Task {
            await restore(cacheKey)
            let current = weeks[cacheKey]?.current() ?? false
            let outcome = await AnswerCache.shared.refresh(cacheKey, freshFor: current ? freshFor : 0, force: refresh) {
                try await TMDBCalendar.week(.tv, region: region, language: language, reload: refresh)
            }
            // A request's identity is immutable, even when the viewer changes region/profile/language while waiting.
            if case .fetched(let week) = outcome { weeks[cacheKey] = week }
            running[cacheKey] = nil
            return weeks[cacheKey]
        }
        running[cacheKey] = task
        return await task.value
    }
}

/// The same local choice is available in Edit Layout even when that region has no titles airing today.
struct DiscoverSeriesRegionPicker: View {
    @StoredSetting(TMDBCalendar.Region.preferenceKey, store: Profiles.shared.currentDefaults) private var region = TMDBCalendar.Region.all
    var body: some View {
        Picker(L10n.text("Region"), selection: $region) {
            ForEach(TMDBCalendar.Region.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .accessibilityIdentifier("discover.layout.airingSeriesRegion")
    }
}

/// The week page behind Discover's Airing Today shelves (TMDBCalendar): anime, or series by region, one day at a
/// time, as Discover's own poster grid with the air time and episode under each cover. On the TV it is laid out as
/// the See All pages there are, with the filters as menu chips.
struct DiscoverCalendarView: View {
    @State private var weeks: [String: TMDBCalendar.Week]
    @State private var failed = Set<String>()
    @State private var kind: TMDBCalendar.Kind
    @StoredSetting(TMDBCalendar.Region.preferenceKey, store: Profiles.shared.currentDefaults) private var region = TMDBCalendar.Region.all
    @State private var seriesCalendars = DiscoverSeriesCalendars.shared
    /// The day picked, by date; today until the viewer picks another.
    @State private var picked: [String: String] = [:]
    /// Only this platform's titles (#5840); nil shows them all. Kept while the page is open, so another day keeps it.
    @State private var platform: String?
    #if !os(tvOS)
    /// How big the day's covers are drawn, the same choice every See All page of Discover keeps (#3915). Two across
    /// was the only size this page had (#5484).
    @StoredSetting(DiscoverGridSize.key) private var gridSize = DiscoverGridSize.large
    #endif

    init(initial: [TMDBCalendar.Kind: TMDBCalendar.Week] = [:], kind: TMDBCalendar.Kind = .anime) {
        var weeks: [String: TMDBCalendar.Week] = [:]
        if let anime = initial[.anime] { weeks[Self.key(.anime, .preferred)] = anime }
        _weeks = State(initialValue: weeks)
        _kind = State(initialValue: kind)
    }

    private static func key(_ kind: TMDBCalendar.Kind, _ region: TMDBCalendar.Region) -> String { kind == .anime ? "anime" : "tv|\(region.rawValue)|\(TMDBMatch.language)" }
    private var key: String { Self.key(kind, region) }
    private var week: TMDBCalendar.Week? { kind == .tv ? seriesCalendars.week(region) : weeks[key] }
    private var date: String? {
        // A pick from last week is not in the fresh week's days; fall back to today rather than show nothing.
        let chosen = picked[key]
        if let chosen, week?.days.contains(where: { $0.date == chosen }) ?? false { return chosen }
        return week?.today()?.date ?? week?.days.first?.date
    }
    private var day: TMDBCalendar.Day? { week?.days.first { $0.date == date } }
    /// The day's titles under the platform picked; a day without that platform shows all of its own.
    private var shownItems: [TMDBCalendar.Item] { day?.items(on: platform) ?? [] }
    private var platforms: [String] { day?.platforms ?? [] }
    /// The platform the day is filtered by: nil too when this day doesn't have the one picked.
    private var shownPlatform: String? { platform.flatMap { platforms.contains($0) ? $0 : nil } }
    private var isToday: Bool { day != nil && day?.date == week?.today()?.date }
    private var next: String? { isToday ? day.flatMap { DiscoverAiring.next($0.items) } : nil }
    private var dateBinding: Binding<String> { Binding(get: { date ?? "" }, set: { picked[key] = $0 }) }

    /// Part of the load task's id: on the TV the view outlives the week rollover, so a week it kept is fetched again
    /// once it no longer covers today. The week itself says so, in the calendar's own time zone (not the device's
    /// week, which rolls over hours apart from it). A fresh week clears the mark; an answer that is still the old
    /// week leaves it, so nothing is asked twice.
    private var staleMark: String { week.map { $0.current() ? "" : "|stale" } ?? "" }

    var body: some View {
        content
            .background { DiscoverCanvas(poster: day?.items.first?.cover) }
            .foregroundStyle(.white).preferredColorScheme(.dark)
            .task(id: key + staleMark) {
                if let week, week.current() { return }
                await load()
            }
    }

    #if os(tvOS)
    private static var width: CGFloat { 6 * 224 + 5 * 51 }
    private var content: some View {
        GeometryReader { proxy in
        ScrollView {
            VStack(spacing: 0) {
                Text(L10n.text("Airing Schedule")).font(.system(size: 52, weight: .semibold)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                    .frame(maxWidth: .infinity).padding(.top, 60)
                HStack(spacing: 20) {
                    chip(L10n.text("Content Type"), value: $kind, options: TMDBCalendar.Kind.allCases, title: \.title)
                    if kind == .tv {
                        chip(L10n.text("Region"), value: $region, options: TMDBCalendar.Region.allCases, title: \.title)
                    }
                    if let week {
                        chip(L10n.text("Day"), value: dateBinding, options: week.days.map(\.date)) { DiscoverAiring.dayName($0, in: week) }
                    }
                    if platforms.count > 1 {
                        chip(L10n.text("Platform"), value: Binding(get: { shownPlatform }, set: { platform = $0 }), options: [nil] + platforms.map(Optional.some)) {
                            $0 ?? L10n.text("All")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 56).focusSection()
                if !shownItems.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(224), spacing: 51, alignment: .top), count: 6), spacing: 66) {
                        ForEach(shownItems) { item in
                            DiscoverAiringLink(item: item) {
                                DiscoverAiringTile(item: item, next: item.id == next, width: 224, source: week?.source, onDark: true)
                            }
                                .accessibilityIdentifier("calendar.item.\(item.id)")
                        }
                    }.padding(.top, 54)
                }
                status.padding(40)
                // At the foot of the page however few titles the day has.
                Spacer(minLength: 0)
                if let week { DiscoverCalendarCredits(week: week) }
            }
            .frame(width: Self.width).frame(maxWidth: .infinity)
            .padding(.bottom, 80)
            .frame(minHeight: proxy.size.height, alignment: .top)
        }
        .scrollClipDisabled()
        }
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
    }

    /// A filter as a chip that opens a menu, as on Browse and the person page.
    private func chip<Value: Hashable>(_ title: String, value: Binding<Value>, options: [Value], title name: @escaping (Value) -> String) -> some View {
        Menu {
            Picker(title, selection: value) { ForEach(options, id: \.self) { Text(name($0)).tag($0) } }
        } label: {
            let shown = name(value.wrappedValue)
            Text(TMDBMatch.language.hasPrefix("zh") ? "\(title)：\(shown)" : "\(title): \(shown)")
        }
        .menuStyle(.button)
        .buttonStyle(DiscoverTVChipStyle(active: false))
    }
    private func chip<Value: Hashable>(_ title: String, value: Binding<Value>, options: [Value], title name: KeyPath<Value, String>) -> some View {
        chip(title, value: value, options: options) { $0[keyPath: name] }
    }
    #else
    private var content: some View {
        GeometryReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(TMDBCalendar.Kind.allCases, id: \.self) { value in
                            DiscoverChip(title: value.title, selected: kind == value) { kind = value }
                                .accessibilityIdentifier("calendar.kind.\(value.rawValue)")
                        }
                        if kind == .tv {
                            Divider().frame(height: 18).padding(.horizontal, 4)
                            ForEach(TMDBCalendar.Region.allCases, id: \.self) { value in
                                DiscoverChip(title: value.title, selected: region == value) { region = value }
                                    .accessibilityIdentifier("calendar.region.\(value.rawValue)")
                            }
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }.scrollIndicators(.hidden)
                if let week {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(week.days) { value in
                                DiscoverChip(title: DiscoverAiring.dayName(value.date, in: week), selected: value.date == date) { picked[key] = value.date }
                                    .accessibilityIdentifier("calendar.day.\(value.weekday)")
                            }
                        }.padding(.horizontal, DiscoverLayout.gutter)
                    }.scrollIndicators(.hidden)
                }
                // The day's own platforms, when it has several (#5840).
                if platforms.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            DiscoverChip(title: L10n.text("All"), selected: shownPlatform == nil) { platform = nil }
                                .accessibilityIdentifier("calendar.platform.all")
                            ForEach(platforms, id: \.self) { value in
                                DiscoverChip(title: value, selected: shownPlatform == value) { platform = value }
                                    .accessibilityIdentifier("calendar.platform.\(value)")
                            }
                        }.padding(.horizontal, DiscoverLayout.gutter)
                    }.scrollIndicators(.hidden)
                }
                if !shownItems.isEmpty {
                    LazyVGrid(columns: gridSize.columns, alignment: .leading, spacing: gridSize.rowSpacing) {
                        ForEach(shownItems) { item in
                            DiscoverAiringLink(item: item) {
                                DiscoverAiringTile(item: item, next: item.id == next, source: week?.source, onDark: true)
                            }
                                .accessibilityIdentifier("calendar.item.\(item.id)")
                        }
                    }
                    .padding(.horizontal, DiscoverLayout.gutter).padding(.top, 8)
                }
                status.frame(maxWidth: .infinity)
                // At the foot of the page however few titles the day has.
                Spacer(minLength: 0)
                if let week { DiscoverCalendarCredits(week: week).padding(.horizontal, DiscoverLayout.gutter) }
            }
            .padding(.vertical, DiscoverLayout.gutter)
            .frame(minHeight: proxy.size.height, alignment: .top)
        }
        }
        #if os(macOS)
        // `preferredColorScheme` doesn't reach the page in a light window: the filters not chosen were black on it (#9904).
        .environment(\.colorScheme, .dark)
        #endif
        .navigationTitle(L10n.text("Airing Schedule"))
        #if os(macOS)
        .darkToolbarTitle()
        #endif
        // The size menu the other See All pages carry (#5484): the day's grid and its neighbours share one choice.
        .toolbar { ToolbarItem(placement: .primaryAction) { DiscoverGridSizeMenu(size: $gridSize) } }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // The page paints itself dark whatever the system setting: the bar takes the dark scheme's ink in both modes,
        // and keeps its background, so the grid doesn't run under the clock once scrolled (as DiscoverListView, #3972).
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(navigationBarBackground, for: .navigationBar)
        #endif
    }
    #endif

    @ViewBuilder private var status: some View {
        if let week {
            if week.stale {
                Label(L10n.text("The schedule sources can't be reached right now, so this is an older copy."), systemImage: "clock.arrow.circlepath")
                    .font(.footnote).foregroundStyle(.white.opacity(0.6))
            }
            if day?.items.isEmpty ?? true { EmptyResults(symbol: "calendar", title: L10n.text("Nothing Airing")) }
        } else if failed.contains(key) {
            EmptyResults(symbol: "calendar.badge.exclamationmark", title: L10n.text("Couldn't load the airing schedule."),
                         message: L10n.text("Please try again later."), action: L10n.text("Try Again")) { Task { await load() } }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
        }
    }

    #if os(iOS)
    /// Before iOS 26 a bar applies its color scheme only while its background shows: at the top of the page the
    /// transparent bar kept light mode's dark title and Back on this dark canvas (#4899). Its background is the one it
    /// takes once scrolled anyway. iOS 26's bar takes the scheme without one.
    private var navigationBarBackground: Visibility {
        if #available(iOS 26, *) { .automatic } else { .visible }
    }
    #endif

    private func load() async {
        let (key, kind, region) = (key, kind, region)
        failed.remove(key)
        if kind == .tv {
            let week = await seriesCalendars.load(region, freshFor: 0)
            guard !Task.isCancelled else { return }
            if week == nil { failed.insert(key) }
            return
        }
        do { weeks[key] = try await TMDBCalendar.week(kind, region: region) } catch {
            guard !(error is CancellationError) else { return }
            Diagnostics.shared.record(.warning, "calendar", "calendar=\(key) failed=\(String(reflecting: error))")
            failed.insert(key)
        }
    }
}

/// Where an item of today stands against now, and how its time and day read.
enum DiscoverAiring {
    static func next(_ items: [TMDBCalendar.Item], now: Date = Date()) -> String? {
        items.filter { ($0.airDate ?? .distantPast) > now }.min { $0.airDate! < $1.airDate! }?.id
    }

    /// For a shelf: from the last one that aired, so it opens on what's next; all of it once everything has aired.
    static func fromNow(_ items: [TMDBCalendar.Item], now: Date = Date()) -> [TMDBCalendar.Item] {
        guard let next = next(items, now: now), let index = items.firstIndex(where: { $0.id == next }) else { return items }
        return Array(items[max(0, index - 1)...])
    }

    /// 24-hour in every language: a 12-hour clock without AM/PM put midnight (12:00) before 01:00.
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    static func time(_ item: TMDBCalendar.Item) -> String? { item.airDate.map { clock.string(from: $0) } }

    /// The line under a cover: the time and episode, else the network, else the rating.
    static func caption(_ item: TMDBCalendar.Item) -> String {
        let facts = facts(item)
        if !facts.isEmpty { return facts.joined(separator: " · ") }
        return item.rating.map { "★ " + $0.formatted(.number.precision(.fractionLength(1))) } ?? " "
    }

    /// When and which episode, else the network: the caption before a TMDB title's score badges, which stand in for
    /// the caption's own ★ score.
    static func facts(_ item: TMDBCalendar.Item) -> [String] {
        let parts = [time(item), item.episode.map { L10n.text("Episode %@", String($0)) }].compactMap { $0 }
        if !parts.isEmpty { return parts }
        return (item.network ?? item.links.first?.name).map { [$0] } ?? []
    }

    /// The page an airing title opens: its TMDB detail page, or for an anime TMDB's list doesn't name, the TMDB title
    /// found by its name.
    @MainActor @ViewBuilder static func destination(_ item: TMDBCalendar.Item) -> some View {
        if let work = item.tmdb { DiscoverDetailView(item: item.catalogItem(work)) } else { DiscoverAiringTitleView(item: item) }
    }

    /// The list's own score as a badge: TMDB's for TMDB's series, Bangumi's for Bangumi's anime. The fallbacks' (Simkl,
    /// TVmaze) have no badge; their titles show the other sites' scores only.
    static func ownScores(_ item: TMDBCalendar.Item, source: String?) -> (tmdb: Double?, bangumi: Double?) {
        switch source {
        case "tmdb": (item.rating, nil)
        case "bangumi": (nil, item.rating)
        default: (nil, nil)
        }
    }

    #if os(tvOS)
    /// A title for the TV's native shelf.
    static func entry(_ item: TMDBCalendar.Item, next: Bool, source: String?) -> DiscoverTVNativeShelf.Entry {
        let own = ownScores(item, source: source)
        let work = item.tmdb.map { item.catalogItem($0, rating: own.tmdb) }
        // With TMDB's work its scores follow the caption, as badges (`Entry.ratingItem`); else Bangumi's alone.
        let ratings = work == nil ? own.bangumi.flatMap(RatingValue.bangumi).map { [$0] } ?? [] : []
        let detail = work == nil && ratings.isEmpty ? caption(item) : facts(item).joined(separator: " · ")
        return DiscoverTVNativeShelf.Entry(key: item.id, title: item.title, detail: detail, image: item.cover,
                                           highlight: next, ratingItem: work, ratings: ratings, bangumi: own.bangumi,
                                           faces: work.map { .work($0.key) })
    }
    #endif

    /// "Today", else the weekday and day of the month ("Sun 8", "周日 8").
    static func dayName(_ date: String, in week: TMDBCalendar.Week) -> String {
        if date == week.today()?.date { return L10n.text("Today") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: week.timeZone) ?? .current
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let value = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return date }
        var style = Date.FormatStyle(locale: Locale(identifier: L10n.resolvedLanguage())).weekday(.abbreviated)
        style.timeZone = calendar.timeZone
        return "\(value.formatted(style)) \(parts[2])"
    }
}

/// A cover as Discover draws its titles, with the air time and episode as the caption and a badge on the next one
/// to air.
struct DiscoverAiringTile: View {
    let item: TMDBCalendar.Item
    var next = false
    var width: CGFloat = DiscoverLayout.posterWidth
    /// The calendar's source (`TMDBCalendar.Week.source`), which says whose score the item's own is.
    var source: String? = nil
    /// The week grid always has a dark canvas, while the Discover shelf follows appearance.
    var onDark = false
    private var ink: Color { onDark ? .white : .primary }
    private var factsColor: Color { next ? Brand.accent : ink.opacity(0.56) }

    var body: some View {
        #if os(tvOS)
        VStack(spacing: 5) {
            // The badge is painted into the cover, so it lifts with it.
            PosterImage(url: item.cover, symbol: "tv").frame(width: width, height: width * 1.5)
                .coverOverlay(alignment: .topLeading) { badge.padding(12) }
                // Who watched it (Discover's other covers have it too); animated, as the faces turn.
                .coverOverlay(alignment: .bottomLeading, animated: true) { audience(34).padding(12) }
            VStack(spacing: 0) {
                Text(ContentText.display(item.title)).font(.system(size: DiscoverLayout.caption))
                caption.font(.system(size: DiscoverLayout.secondary, weight: .medium))
                    .foregroundStyle(factsColor)
            }.lineLimit(1).cardCaption()
        }.frame(width: width)
        #else
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(2.0 / 3, contentMode: .fit)
                .overlay { PosterImage(url: item.cover, symbol: "tv") }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .overlay(alignment: .topLeading) { badge.padding(6) }
                .overlay(alignment: .bottomLeading) { audience(20).padding(6) }
                .zoomCover(cornerRadius: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(ContentText.display(item.title)).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
                caption.lineLimit(1)
                    .font(.system(size: DiscoverLayout.secondary, design: .rounded)).monospacedDigit()
                    .foregroundStyle(factsColor)
            }.frame(maxWidth: .infinity, alignment: .leading).frame(height: DiscoverLayout.captionHeight)
        }
        .accessibilityElement(children: .combine)
        #endif
    }

    /// Who watched it, for a title TMDB knows.
    @ViewBuilder private func audience(_ size: CGFloat) -> some View {
        if let work = item.tmdb { AudienceCoverBadge(work: item.catalogItem(work).key, size: size) }
    }

    @ViewBuilder private var caption: some View {
        let own = DiscoverAiring.ownScores(item, source: source)
        let badgeColor = next ? Brand.accent : ink.opacity(0.8)
        if let work = item.tmdb {
            // When and which episode, then the scores, on the one line Discover's cards share: the episode gives way first.
            scoresLine(CatalogRatings(item: item.catalogItem(work, rating: own.tmdb), size: DiscoverLayout.secondary, compact: true,
                                      facts: DiscoverAiring.facts(item), factsColor: factsColor, badgeColor: badgeColor, bangumi: own.bangumi))
        } else if let bangumi = own.bangumi.flatMap(RatingValue.bangumi) {
            scoresLine(CardFactsLine(facts: DiscoverAiring.facts(item), values: [bangumi], size: DiscoverLayout.secondary,
                                     factsColor: factsColor, badgeColor: badgeColor))
        } else {
            Text(DiscoverAiring.caption(item))
        }
    }

    private func scoresLine(_ line: some View) -> some View {
        line
            #if os(tvOS)
            .frame(minHeight: DiscoverLayout.secondary + 4)
            #else
            .frame(height: DiscoverLayout.secondary + 4)
            #endif
    }

    @ViewBuilder private var badge: some View {
        if next {
            Text(L10n.text("Airs Next"))
                #if os(tvOS)
                .font(.system(size: 20, weight: .bold)).padding(.horizontal, 12).padding(.vertical, 5)
                #else
                .font(.system(size: 10, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 2)
                #endif
                .foregroundStyle(Brand.onAccent).background(Brand.accent, in: Capsule())
        }
    }
}

/// Opens an airing title: its TMDB detail page, or for an anime TMDB's list doesn't name, the TMDB title found by
/// its name.
struct DiscoverAiringLink<Label: View>: View {
    let item: TMDBCalendar.Item
    @ViewBuilder let label: Label
    var body: some View {
        RouteLink { DiscoverAiring.destination(item) } label: { label }
        #if os(tvOS)
        .cardButton()
        #else
        .tmdbCardButton()
        #endif
    }
}

/// An anime without a TMDB ID opens as the TMDB series of the same name. Without one it keeps the calendar's
/// card, and Global Search looks for it by name.
struct DiscoverAiringTitleView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: TMDBCalendar.Item
    @State private var match: TMDBCatalog.Item?
    @State private var looked = false
    var body: some View {
        Group {
            if let match { DiscoverDetailView(item: match) }
            else if looked { card }
            // Nothing focusable while the match is looked up: Back would leave the app (#6511).
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).loadingFocus(takeFocus: true) { dismiss() } }
        }
        .task(id: item.id) {
            guard !looked else { return }
            match = await find()
            looked = true
        }
    }

    private func find() async -> TMDBCatalog.Item? {
        let names = Set([item.title, item.originalTitle].map(Self.normal).filter { !$0.isEmpty })
        for query in [item.originalTitle, item.title] where !query.isEmpty {
            guard let results = try? await TMDBMatch.search(query), !Task.isCancelled else { continue }
            let series = results.filter { $0.mediaType == .tv }
            if let exact = series.first(where: { names.contains(Self.normal($0.name)) || names.contains(Self.normal($0.originalName ?? "")) }) {
                return exact.catalogItem
            }
        }
        return nil
    }
    private static func normal(_ name: String) -> String { name.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation } }

    private var card: some View {
        ScrollView {
            VStack(spacing: 16) {
                PosterImage(url: item.cover, symbol: "tv").frame(width: 220, height: 330).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(ContentText.display(item.title)).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                if item.originalTitle != item.title { Text(item.originalTitle).font(.headline).opacity(0.7) }
                Text(DiscoverAiring.caption(item)).font(.subheadline).opacity(0.6)
                DiscoverFindSourcesButton(title: item.title).padding(.top, 8).accessibilityIdentifier("calendar.findSources")
            }.padding(40).frame(maxWidth: .infinity)
        }
        .background { DiscoverCanvas(poster: item.cover) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
    }
}

/// Global Search (Add Subscription without one) as the detail page draws it: a white capsule, or the TV's
/// action button. It always opens the search page, so it is named for that (#9717).
struct DiscoverFindSourcesButton: View {
    @Environment(Store.self) private var store
    let title: String
    var body: some View {
        Button {
            if store.subscription == nil { store.section = .settings } else { store.searchVideos(title) }
        } label: {
            Label(L10n.text(store.subscription == nil ? "Add Subscription" : "Global Search"), systemImage: "magnifyingglass")
                #if os(tvOS)
                .frame(width: 380)
                #else
                .font(.system(size: 15, weight: .semibold)).frame(width: 260).frame(height: 50)
                .foregroundStyle(Color.black).background(Color.white, in: Capsule()).contentShape(Capsule())
                #endif
        }
        #if os(tvOS)
        .buttonStyle(DiscoverTVActionStyle(height: 86, font: 30))
        #else
        .buttonStyle(.plain)
        #endif
    }
}

#if !os(tvOS)
/// A filter pill as Discover's search filters draw them.
struct DiscoverChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        #if os(macOS)
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 28)
                .foregroundStyle(selected ? Brand.onAccent : Color.primary)
                .background(selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary.opacity(0.08)), in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        #else
        Button(action: action) {
            Text(title).font(.system(size: 15)).lineLimit(1)
                .padding(.horizontal, 16).frame(height: 36)
                .foregroundStyle(selected ? Color.black : Color.primary)
                .background { if selected { Capsule().fill(Color.white) } }
                .glassSurface(selected ? .identity : .regular, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        #endif
    }
}
#endif

/// Whom the data comes from, as their licenses ask.
private struct DiscoverCalendarCredits: View {
    let week: TMDBCalendar.Week
    var body: some View {
        if !week.attribution.isEmpty {
            HStack(spacing: 4) {
                Text(L10n.text("Data:"))
                ForEach(Array(week.attribution.enumerated()), id: \.offset) { index, credit in
                    if index > 0 { Text("·") }
                    #if os(tvOS)
                    Text(ContentText.display(credit.name))
                    #else
                    Link(credit.name, destination: credit.url)
                    #endif
                }
            }
            #if os(tvOS)
            .font(.system(size: 22))
            #else
            .font(.caption2)
            #endif
            .foregroundStyle(.white.opacity(0.5)).padding(.top, 12)
        }
    }
}

extension TMDBCalendar.Kind {
    var title: String { self == .anime ? L10n.text("Anime") : L10n.text("TV Series") }
    /// Discover's shelf of today's titles.
    var shelfTitle: String { self == .anime ? L10n.text("Anime Airing Today") : L10n.text("Series Airing Today") }
}

extension TMDBCalendar.Region {
    var title: String {
        switch self {
        case .all: L10n.text("All")
        case .cn: L10n.text("Chinese Series")
        case .hktw: L10n.text("Hong Kong & Taiwan Series")
        case .us: L10n.text("American Series")
        case .jp: L10n.text("Japanese Series")
        case .kr: L10n.text("Korean Series")
        case .gb: L10n.text("British Series")
        }
    }
}

extension TMDBCalendar.Item {
    /// Enough of a catalog card for the detail page, which loads the rest itself. `rating` is TMDB's score when the
    /// calendar has it; an anime's own is Bangumi's (or Simkl's), not TMDB's, so by default it is left out.
    func catalogItem(_ work: TMDBCalendar.Work, rating: Double?) -> TMDBCatalog.Item {
        TMDBCatalog.Item(id: work.id, mediaType: work.type, name: title, originalName: originalTitle, year: nil, overview: overview ?? "",
                         poster: cover, backdrop: nil, rating: rating, genreIDs: [], ratings: ratings)
    }
    func catalogItem(_ work: TMDBCalendar.Work) -> TMDBCatalog.Item { catalogItem(work, rating: bangumi == nil ? rating : nil) }
}
