import SwiftUI
import TVCore

/// Coming Soon on Discover (#9110): films not out yet and series that haven't started, soonest first, each under its day.
/// The bell on a cover asks for the reminder. It keeps no list of its own: a film becomes a favorite movie, announced the
/// day it opens, and a series is followed, announced with its first episode.
enum DiscoverUpcoming {
    /// Without what came out since the list was made.
    static func current(_ items: [TMDBCatalog.Item], today: String = DiscoverFollowing.today) -> [TMDBCatalog.Item] {
        items.filter { TMDBUpcoming.isComing($0, today: today) }
    }

    /// "Jan 13 · Movie", with Today and Tomorrow in words.
    static func caption(_ item: TMDBCatalog.Item, today: String = DiscoverFollowing.today) -> String {
        let kind = L10n.text(item.mediaType == .movie ? "Movie" : "Series")
        guard let date = item.date else { return kind }
        let name = DiscoverFollowing.dayName(date, today: today)
        let near = name == L10n.text("Today") || name == L10n.text("Tomorrow")
        return "\(near ? name : DiscoverFollowing.format(date, Date.FormatStyle().month(.abbreviated).day())) · \(kind)"
    }

    /// The list by month, for the full page.
    static func months(_ items: [TMDBCatalog.Item]) -> [(month: String, items: [TMDBCatalog.Item])] {
        var months: [(month: String, items: [TMDBCatalog.Item])] = []
        for item in items {
            let month = String((item.date ?? "").prefix(7))
            if months.last?.month == month { months[months.count - 1].items.append(item) } else { months.append((month, [item])) }
        }
        return months
    }

    /// A filter's name; nil is all of them.
    static func title(_ kind: TMDBUpcoming.Kind?) -> String {
        switch kind {
        case .movie?: L10n.text("Movies")
        case .series?: L10n.text("TV Series")
        case .variety?: L10n.text("Variety Shows")
        case .anime?: L10n.text("Animation")
        case nil: L10n.text("All")
        }
    }

    #if os(tvOS)
    @MainActor static func entry(_ item: TMDBCatalog.Item) -> DiscoverTVNativeShelf.Entry {
        DiscoverTVNativeShelf.Entry(key: item.key, title: item.displayName, detail: caption(item), image: item.poster, faces: .work(item.key))
    }
    #endif
}

#if !os(tvOS)
/// A coming work's card: the cover opens its page, the bell over it asks for the reminder.
struct DiscoverUpcomingCard: View {
    let item: TMDBCatalog.Item
    /// On the full page, dark whatever the appearance (#7392).
    var onDark = false
    /// Batch reservation (#10832): while picking, a tap ticks the card instead of opening it, and a work already
    /// reserved shows its filled bell and cannot be ticked, so the batch only ever adds.
    var picking = false
    var picked = false
    var reserved = false
    var pick: (() -> Void)? = nil
    var body: some View {
        RouteLink { DiscoverDetailView(item: item) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.aspectRatio(2.0 / 3, contentMode: .fit)
                    .overlay { PosterImage(url: item.poster) }
                    .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                    .overlay(alignment: .bottomLeading) { AudienceCoverBadge(work: item.key, size: 20).padding(6) }
                    .zoomCover(cornerRadius: 12)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
                    Text(DiscoverUpcoming.caption(item)).font(.system(size: DiscoverLayout.secondary, design: .rounded)).monospacedDigit()
                        .foregroundStyle(onDark ? .white.opacity(0.56) : .primary.opacity(0.56)).lineLimit(1)
                        .frame(height: DiscoverLayout.secondary + 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: DiscoverLayout.captionHeight)
            }
            .accessibilityElement(children: .combine)
        }
        .tmdbCardButton()
        .opacity(picking && reserved ? 0.55 : 1)
        .allowsHitTesting(!picking)
        .accessibilityHidden(picking)
        .accessibilityIdentifier("discover.upcoming.\(item.key)")
        .overlay(alignment: .topTrailing) { if !picking { DiscoverReminderBell(item: item) } }
        .overlay {
            if picking {
                Button { pick?() } label: {
                    Image(systemName: reserved ? "bell.fill" : picked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(.black.opacity(0.45)))
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(reserved)
                .sensoryFeedback(.selection, trigger: picked)
                .accessibilityLabel(item.displayName)
                .accessibilityAddTraits(picked ? .isSelected : [])
                .accessibilityIdentifier("discover.upcoming.pick.\(item.key)")
            }
        }
    }
}

/// Filled once asked for. A finger's width to tap, whatever the circle's size.
private struct DiscoverReminderBell: View {
    @Environment(Store.self) private var store
    let item: TMDBCatalog.Item
    var body: some View {
        let film = item.mediaType == .movie
        let on = film ? store.followedTitles.contains(item.id) : store.followedShows.contains(item.id)
        let title = L10n.text(on ? "Turn Off Reminder" : "Remind Me")
        Button {
            if film { DiscoverFollowing.toggleFavorite(item, in: store) } else { DiscoverFollowing.toggle(item, in: store) }
        } label: {
            Image(systemName: on ? "bell.fill" : "bell")
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? .black : .white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(on ? AnyShapeStyle(.white) : AnyShapeStyle(.black.opacity(0.45))))
                .padding(6)
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: on)
        .help(title)
        .accessibilityLabel("\(title), \(item.displayName)")
        .accessibilityIdentifier("discover.upcoming.remind.\(item.key)")
    }
}
#endif

/// The whole list, by month.
struct DiscoverUpcomingView: View {
    let items: [TMDBCatalog.Item]
    /// The one kind shown (#10622); nil shows them all.
    @State private var kind: TMDBUpcoming.Kind? = nil
    #if !os(tvOS)
    @Environment(Store.self) private var store
    @StoredSetting(DiscoverGridSize.key) private var gridSize = DiscoverGridSize.large
    /// Batch reservation (#10832): ticking several works, then one tap reserves them all.
    @State private var picking = false
    @State private var picked: Set<String> = []

    private func isReserved(_ item: TMDBCatalog.Item) -> Bool {
        item.mediaType == .movie ? store.followedTitles.contains(item.id) : store.followedShows.contains(item.id)
    }

    /// What Select All reaches and the batch can still add: everything shown (the kind picked, #10622) not
    /// already reserved, so Select All never ticks a work the filter is hiding.
    private var unreserved: [TMDBCatalog.Item] {
        TMDBUpcoming.unreserved(TMDBUpcoming.items(items, of: kind),
                                followedShows: Set(store.followedShows.shows.map(\.id)),
                                followedTitles: Set(store.followedTitles.titles.map(\.id)))
    }

    private func togglePick(_ item: TMDBCatalog.Item) {
        if !picked.insert(item.key).inserted { picked.remove(item.key) }
    }

    /// Select All over the unreserved works, and the one tap that reserves the ticked ones.
    private var pickBar: some View {
        let all = !unreserved.isEmpty && picked.isSuperset(of: unreserved.map(\.key))
        return GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                Button(L10n.text(all ? "Deselect All" : "Select All")) {
                    picked = all ? picked.subtracting(unreserved.map(\.key)) : picked.union(unreserved.map(\.key))
                }
                .controlButton().disabled(unreserved.isEmpty)
                .accessibilityIdentifier("discover.upcoming.selectAll")
                Spacer(minLength: 8)
                Button {
                    DiscoverFollowing.reserve(items.filter { picked.contains($0.key) }, in: store)
                    withAnimation(.snappy(duration: 0.2)) { picking = false; picked = [] }
                } label: {
                    Label(L10n.text("Remind Me (%lld)", picked.count), systemImage: "bell.fill")
                        .lineLimit(1).monospacedDigit()
                }
                .controlButton(prominent: true).disabled(picked.isEmpty)
                .accessibilityIdentifier("discover.upcoming.confirmBatch")
            }
        }
        .appControlSize(.large)
        .padding(.horizontal, DiscoverLayout.gutter).padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
    #endif

    private func options(_ kinds: [TMDBUpcoming.Kind]) -> [TMDBUpcoming.Kind?] { [.none] + kinds.map { Optional($0) } }

    var body: some View {
        #if os(tvOS)
        let kinds = TMDBUpcoming.kinds(items)
        DiscoverTVGrid(title: L10n.text("Coming Soon"), items: TMDBUpcoming.items(items, of: kind), identifier: "discover.upcoming",
                       caption: { DiscoverUpcoming.caption($0) }, reachedEnd: {}) {
            if !kinds.isEmpty {
                Menu {
                    Picker(L10n.text("Content Type"), selection: $kind) {
                        ForEach(options(kinds), id: \.self) { Text(DiscoverUpcoming.title($0)).tag($0) }
                    }
                } label: {
                    let title = L10n.text("Content Type"), shown = DiscoverUpcoming.title(kind)
                    Text(TMDBMatch.language.hasPrefix("zh") ? "\(title)：\(shown)" : "\(title): \(shown)")
                }
                .menuStyle(.button)
                .buttonStyle(DiscoverTVChipStyle(active: kind != nil))
                .accessibilityIdentifier("discover.upcoming.kind")
            }
        } footer: { EmptyView() }
            .background { DiscoverCanvas(poster: items.first?.poster) }
            .foregroundStyle(.white).preferredColorScheme(.dark)
        #else
        let kinds = TMDBUpcoming.kinds(items)
        ScrollView {
            if !kinds.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(options(kinds), id: \.self) { value in
                            DiscoverChip(title: DiscoverUpcoming.title(value), selected: kind == value) { withAnimation(ContinuousMotion.rows) { kind = value } }
                                .accessibilityIdentifier("discover.upcoming.kind.\(value?.rawValue ?? "all")")
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                .scrollIndicators(.hidden)
                .padding(.top, DiscoverLayout.gutter)
            }
            // A grid for each month: one grid with the months as its sections guessed its height from them, and the page
            // could spring back at the end of a month with the next ones still below (#11930).
            VStack(alignment: .leading, spacing: gridSize.rowSpacing) {
                ForEach(DiscoverUpcoming.months(TMDBUpcoming.items(items, of: kind)), id: \.month) { month in
                    Text(DiscoverFollowing.format(month.month + "-01", Date.FormatStyle().year().month(.wide)))
                        .font(.system(size: DiscoverLayout.heading, weight: .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: gridSize.columns, alignment: .leading, spacing: gridSize.rowSpacing) {
                        ForEach(month.items, id: \.key) { item in
                            DiscoverUpcomingCard(item: item, onDark: true, picking: picking,
                                                 picked: picked.contains(item.key), reserved: isReserved(item)) {
                                togglePick(item)
                            }
                        }
                    }
                }
            }.padding(DiscoverLayout.gutter)
        }
        .background { DiscoverCanvas(poster: items.first?.poster) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        #if os(macOS)
        .environment(\.colorScheme, .dark)
        #endif
        .navigationTitle(L10n.text("Coming Soon"))
        #if os(macOS)
        .darkToolbarTitle()
        #else
        .barsColorScheme(.dark)
        #endif
        .safeAreaInset(edge: .bottom) { if picking { pickBar } }
        .animation(.snappy(duration: 0.2), value: picking)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(picking ? L10n.text("Cancel") : L10n.text("Batch Reminders")) {
                    withAnimation(.snappy(duration: 0.2)) {
                        picking.toggle()
                        if !picking { picked = [] }
                    }
                }
                .disabled(!picking && unreserved.isEmpty)
                .accessibilityIdentifier("discover.upcoming.batch")
            }
            ToolbarItem(placement: .primaryAction) { DiscoverGridSizeMenu(size: $gridSize) }
        }
        .modifier(DiscoverToastHost())
        #endif
    }
}
