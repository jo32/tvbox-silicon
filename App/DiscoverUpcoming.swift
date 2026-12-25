import SwiftUI
import TVCore

/// Coming soon (#9110), on Discover: the films not out yet and the series that have not started, one rail in the page's
/// own shape, with each work's kind and the day it arrives. Following one here is what asks for the reminder: a series
/// by its episodes (`FollowNotifications`), a film by the day it opens (`ReleaseUpdates`).
enum DiscoverUpcoming {
    static var today: String { DiscoverFollowing.today }

    /// The kind, as the card's caption names it ("Movie", "Series").
    static func kind(_ mediaType: TMDBMatch.MediaType) -> String { L10n.text(mediaType == .movie ? "Movie" : "Series") }

    /// How soon, in the words the page uses elsewhere: "Today", "Tomorrow", "In 12 days", then the day itself; a film
    /// already out says so rather than counting backwards.
    static func timing(_ days: Int, date: String) -> String {
        switch days {
        case ..<0: L10n.text("In Theaters")
        case 0: L10n.text("Today")
        case 1: L10n.text("Tomorrow")
        case 2...30: L10n.text("In %@ days", String(days))
        default: day(date)
        }
    }

    /// The caption under a cover: the kind, then when ("Movie · In 12 days").
    static func caption(_ item: TMDBCatalog.Item, today: String = today) -> String {
        guard let days = ReleaseUpdates.days(item.date, from: today), let date = item.date else { return kind(item.mediaType) }
        return "\(kind(item.mediaType)) · \(timing(days, date: date))"
    }

    /// The words the bell uses, of the work's kind: a film is followed for its opening day, a series for its episodes,
    /// and the app already says so in its own words on a title's page.
    static func followTitle(_ following: Bool, kind mediaType: TMDBMatch.MediaType) -> String {
        switch (mediaType, following) {
        case (.movie, true): L10n.text("Unfollow Film")
        case (.movie, false): L10n.text("Follow Film")
        case (.tv, true): L10n.text("Unfollow Show")
        case (.tv, false): L10n.text("Follow Show")
        }
    }

    /// "Following Film" / "Following Show": what VoiceOver reads once it is followed.
    static func followingTitle(_ kind: TMDBMatch.MediaType) -> String {
        L10n.text(kind == .movie ? "Following Film" : "Following Show")
    }

    /// The bell's symbol: filled once followed, and a calendar for a series, which is followed for its episodes.
    static func symbol(_ following: Bool, kind mediaType: TMDBMatch.MediaType) -> String {
        switch (mediaType, following) {
        case (.movie, true): "bell.fill"
        case (.movie, false): "bell"
        case (.tv, true): "calendar.badge.checkmark"
        case (.tv, false): "calendar.badge.plus"
        }
    }

    /// Whether the work is still to come: a day TMDB knows, today or later. Only these are followed for a reminder.
    static func isUpcoming(_ item: TMDBCatalog.Item, today: String = today) -> Bool {
        guard let days = ReleaseUpdates.days(item.date, from: today) else { return false }
        return days >= 0
    }

    /// "Dec 26" / "12月26日": a day past the counting-out window, in the app's language.
    static func day(_ date: String) -> String {
        guard let value = AirSchedule.date(date) else { return date }
        return value.formatted(Date.FormatStyle(locale: Locale(identifier: L10n.resolvedLanguage())).month(.abbreviated).day())
    }

    #if os(tvOS)
    @MainActor static func entry(_ item: TMDBCatalog.Item) -> DiscoverTVNativeShelf.Entry {
        DiscoverTVNativeShelf.Entry(key: item.key, title: item.name, detail: caption(item), image: item.poster,
                                    ratingItem: item, faces: .work(item.key))
    }
    #endif
}

/// A work on the shelf as Discover draws its titles: the cover, the name, and its kind with the day it arrives. The bell
/// in the cover's corner follows it (`DiscoverUpcomingCard`).
struct DiscoverUpcomingTile: View {
    let item: TMDBCatalog.Item
    var width: CGFloat = DiscoverLayout.posterWidth
    /// On a page painted dark whatever the appearance (the full list), the caption must stay white (#7392).
    var onDark = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(2.0 / 3, contentMode: .fit)
                .overlay { PosterImage(url: item.poster, symbol: item.mediaType == .movie ? "film" : "tv") }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .overlay(alignment: .bottomLeading) { AudienceCoverBadge(work: item.key, size: 20).padding(6) }
                .zoomCover(cornerRadius: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
                Text(DiscoverUpcoming.caption(item))
                    .font(.system(size: DiscoverLayout.secondary, design: .rounded)).monospacedDigit()
                    .foregroundStyle(onDark ? .white.opacity(0.56) : .primary.opacity(0.56))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: DiscoverLayout.captionHeight)
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
    }
}

/// A work on the shelf with the button that follows it: the card opens its page, the bell follows or unfollows it. The
/// bell sits over the card rather than inside its link, so a tap on it doesn't open the page instead.
struct DiscoverUpcomingCard: View {
    @Environment(Store.self) private var store
    let item: TMDBCatalog.Item
    var width: CGFloat = DiscoverLayout.posterWidth
    var onDark = false
    var body: some View {
        ZStack(alignment: .topTrailing) {
            DiscoverUpcomingLink(item: item) { DiscoverUpcomingTile(item: item, width: width, onDark: onDark) }
            #if !os(tvOS)
            DiscoverReminderToggle(item: item).padding(6)
            #endif
        }
        .frame(width: width)
    }
}

/// Opens a coming work's Discover page; its menu follows or unfollows it, for the TV too, where the card has no bell.
struct DiscoverUpcomingLink<Label: View>: View {
    @Environment(Store.self) private var store
    let item: TMDBCatalog.Item
    @ViewBuilder let label: Label
    private var following: Bool { store.followedShows.contains(item.id, as: item.mediaType) }
    var body: some View {
        RouteLink { DiscoverDetailView(item: item) } label: { label }
        #if os(tvOS)
        .cardButton()
        #else
        .tmdbCardButton()
        #endif
        .contextMenu {
            Button { DiscoverFollowing.toggle(item, in: store) } label: {
                SwiftUI.Label(DiscoverUpcoming.followTitle(following, kind: item.mediaType),
                              menuIcon: item.mediaType == .movie ? (following ? "bell.slash" : "bell") : "calendar.badge.minus")
            }
        }
        .accessibilityIdentifier("discover.upcoming.\(item.key)")
    }
}

/// The bell in a coming work's cover corner: filled once followed, as the title page's round button fills.
struct DiscoverReminderToggle: View {
    @Environment(Store.self) private var store
    let item: TMDBCatalog.Item
    private var following: Bool { store.followedShows.contains(item.id, as: item.mediaType) }
    var body: some View {
        Button { DiscoverFollowing.toggle(item, in: store) } label: {
            Image(systemName: DiscoverUpcoming.symbol(following, kind: item.mediaType))
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .foregroundStyle(following ? AnyShapeStyle(.black) : AnyShapeStyle(.white))
                .background(Circle().fill(following ? AnyShapeStyle(.white) : AnyShapeStyle(.black.opacity(0.45))))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: following)
        .help(DiscoverUpcoming.followTitle(following, kind: item.mediaType))
        .accessibilityLabel(following ? DiscoverUpcoming.followingTitle(item.mediaType)
                                      : DiscoverUpcoming.followTitle(false, kind: item.mediaType))
        .accessibilityIdentifier("discover.upcoming.follow.\(item.key)")
    }
}

/// The title page's reminder button, for a film still to come (#9110): the same round icon as Follow Show, a bell.
struct DiscoverReminderButton: View {
    @Environment(Store.self) private var store
    let item: TMDBCatalog.Item
    var body: some View {
        let following = store.followedShows.contains(item.id, as: item.mediaType)
        Button { DiscoverFollowing.toggle(item, in: store) } label: {
            let icon = Image(systemName: DiscoverUpcoming.symbol(following, kind: item.mediaType)).modifier(DiscoverRoundPlate())
                .contentTransition(.symbolEffect(.replace))
            if following {
                icon.foregroundStyle(.black).background(Circle().fill(.white))
            } else {
                icon.glassSurface(.regular, in: Circle())
            }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: following)
        .help(DiscoverUpcoming.followTitle(following, kind: item.mediaType))
        .accessibilityLabel(following ? DiscoverUpcoming.followingTitle(item.mediaType)
                                      : DiscoverUpcoming.followTitle(false, kind: item.mediaType))
        .accessibilityHint(L10n.text("We'll remind you when it opens."))
        .accessibilityIdentifier("discover.detail.remind")
    }
}

#if !os(tvOS)
/// The coming works' whole list, behind the shelf's heading: a poster grid as the other See All pages, with the bell on
/// each card so the list can be worked through on its own. Nothing dated shows a note instead, and a failure offers Try
/// Again rather than an empty page.
struct DiscoverUpcomingView: View {
    @Environment(Store.self) private var store
    let initial: TMDBUpcoming?
    @Environment(\.dismiss) private var dismiss
    @StoredSetting(DiscoverGridSize.key) private var gridSize = DiscoverGridSize.large
    @State private var list: TMDBUpcoming?
    @State private var loading = false
    @State private var failed = false

    init(initial: TMDBUpcoming? = nil) {
        self.initial = initial
        _list = State(initialValue: initial)
    }

    private var items: [TMDBCatalog.Item] { list?.items ?? [] }

    var body: some View {
        ScrollView {
            if items.isEmpty, !loading {
                // A list that failed to load and one that is simply empty read differently, though both offer Try Again.
                EmptyResults(symbol: failed ? "wifi.exclamationmark" : "calendar", title: L10n.text("Nothing Coming Soon"),
                             message: L10n.text("Films and series with a date in the next few months appear here."),
                             action: L10n.text("Try Again"), perform: { Task { await load(force: true) } })
            } else {
                LazyVGrid(columns: gridSize.columns, alignment: .leading, spacing: gridSize.rowSpacing) {
                    ForEach(items, id: \.key) { item in DiscoverUpcomingCard(item: item, onDark: true) }
                }
                .padding(DiscoverLayout.gutter)
            }
            if loading { ProgressView().padding() }
        }
        .background { DiscoverCanvas(poster: items.first?.poster) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .navigationTitle(L10n.text("Coming Soon"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // The page is painted dark whatever the system setting: a light bar's title would be invisible (#7392).
        .toolbarColorScheme(.dark, for: .navigationBar)
        #endif
        .toolbar { ToolbarItem(placement: .primaryAction) { DiscoverGridSizeMenu(size: $gridSize) } }
        .task { await load(force: false) }
        .modifier(DiscoverToastHost())
    }

    private func load(force: Bool) async {
        guard !loading else { return }
        loading = true; failed = false
        defer { loading = false }
        do {
            let value = try await TMDBUpcoming.list(region: TMDBUpcoming.region(for: L10n.resolvedLanguage()),
                                                    reload: force)
            guard !Task.isCancelled else { return }
            list = value
            store.followedShows.refreshDates(from: value.items)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
#else
/// The coming works' whole list on the TV: the same grid as the catalog's other lists.
struct DiscoverUpcomingView: View {
    @Environment(Store.self) private var store
    let initial: TMDBUpcoming?
    @Environment(\.dismiss) private var dismiss
    @State private var list: TMDBUpcoming?
    @State private var loading = false
    @State private var failed = false

    init(initial: TMDBUpcoming? = nil) {
        self.initial = initial
        _list = State(initialValue: initial)
    }

    var body: some View {
        DiscoverTVGrid(title: L10n.text("Coming Soon"), items: list?.items ?? [], identifier: "discover.upcoming.title",
                       // The kind and the day, as the phone's covers say it, rather than the date alone.
                       caption: { DiscoverUpcoming.caption($0) }, reachedEnd: {}) {
            EmptyView()
        } footer: {
            if failed { Button(L10n.text("Try Again")) { Task { await load() } } }
            else if loading, (list?.items ?? []).isEmpty { ProgressView().loadingFocus(takeFocus: true) { dismiss() } }
        }
        .background { DiscoverCanvas(poster: list?.items.first?.poster) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .task { await load() }
        .modifier(DiscoverToastHost())
    }

    private func load() async {
        loading = true; failed = false
        defer { loading = false }
        do {
            let value = try await TMDBUpcoming.list(region: TMDBUpcoming.region(for: L10n.resolvedLanguage()), reload: true)
            guard !Task.isCancelled else { return }
            list = value
            store.followedShows.refreshDates(from: value.items)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
#endif
