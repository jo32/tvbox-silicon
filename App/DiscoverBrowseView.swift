import SwiftUI
import TVCore

/// A typed destination prevents movie genres and company IDs from becoming TV network queries.
struct DiscoverBrowseView: View {
    let title: String
    @State private var filter: TMDBCatalog.Filter
    let logo: URL?
    /// The genres the page opened with: a genre page's own genre is its subject, not a filter to reset.
    private let openingGenres: Set<Int>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var items: [TMDBCatalog.Item] = []
    @State private var page = 0
    @State private var totalPages = 1
    @State private var loading = false
    @State private var failed = false
    @State private var sort = "popularity.desc"
    @State private var layout = "grid"
    @State private var generation = UUID()
    /// The request the results on screen are for. `.task` runs again each time the page comes back on screen (a title
    /// pushed over it popped, the search closed): reloading from the first page then emptied the grid and sent it back
    /// to the top (#1649).
    @State private var shownRequest: TMDBCatalog.Filter?
    init(title: String, filter: TMDBCatalog.Filter, logo: URL? = nil) {
        self.title = title; self.logo = logo; openingGenres = filter.genres; _filter = State(initialValue: filter)
    }
    private var request: TMDBCatalog.Filter { var value = filter; value.sort = sort; return value }
    /// The page's title follows its genre filter (#5303): opened as 家庭 and switched to 科幻， it said 家庭
    /// over science fiction. A brand or studio page keeps its name — there the genre is only a filter —
    /// and so does a genre page back on the genre it opened with, whose title may be a feed's own.
    private var shownTitle: String {
        guard !openingGenres.isEmpty, filter.genres != openingGenres,
              filter.genres.count == 1, let name = DiscoverGenres.names[filter.genres.first!] else { return title }
        return L10n.text(name)
    }
    private var noResults: some View {
        EmptyResults(symbol: "film", title: L10n.text("No Results"),
                     action: filter.genres == openingGenres ? nil : L10n.text("Reset Filters"), actionSymbol: "xmark") { filter.genres = openingGenres }
    }
    private var loadFailed: some View {
        EmptyResults(symbol: "wifi.exclamationmark", title: L10n.text("Couldn't Load Results"), action: L10n.text("Try Again")) {
            Task { await load(reset: true) }
        }.accessibilityIdentifier("discover.browse.retry")
    }
    var body: some View {
        #if os(tvOS)
        DiscoverTVGrid(title: shownTitle, items: items, identifier: "discover.browse.item", showsRating: true, reachedEnd: { await load(reset: false) }) {
            if filter.company.isEmpty {
                chip(L10n.text("Content Type"), value: filter.kind == .tv ? "tv" : "movie", active: false,
                     options: [("movie", L10n.text("Movies")), ("tv", L10n.text("Series"))]) { filter.kind = $0 == "tv" ? .tv : .movie }
            }
            chip(L10n.text("Genres"), value: filter.genres.first.map(String.init) ?? "all", active: !filter.genres.isEmpty,
                 options: [("all", L10n.text("All"))] + DiscoverGenres.ids(for: filter.kind).map { (String($0), L10n.text(DiscoverGenres.names[$0] ?? "")) }) {
                filter.genres = Int($0).map { [$0] } ?? []
            }
            chip(L10n.text("Sort By"), value: sort, active: sort != "popularity.desc", options: Self.sorts.map { ($0.0, L10n.text($0.1)) }) { sort = $0 }
        } footer: {
            if failed && items.isEmpty { loadFailed }
            else if failed { Button(L10n.text("Try Again")) { Task { await load(reset: page == 0) } }.accessibilityIdentifier("discover.browse.retry") }
            else if loading { ProgressView() }
            else if items.isEmpty { noResults }
        }
        .background { DiscoverSearchAtmosphere() }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .onChange(of: filter.kind) { _, kind in filter.genres.formIntersection(DiscoverGenres.ids(for: kind)) }
        .task(id: request) { await reload() }
        #else
        GeometryReader { geometry in
            ScrollView {
                if let logo {
                    TMDBArtwork(url: logo, maxPixels: 600, fill: false).frame(height: 48).padding(.top, 14).padding(.bottom, 14)
                }
                if layout == "grid" {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: geometry.size.width < 600 ? 3 : 5), spacing: 14) {
                        ForEach(items, id: \.key) { item in
                            RouteLink { DiscoverDetailView(item: item) } label: { tile(item) }.buttonStyle(.plain)
                                .accessibilityIdentifier("discover.browse.item.\(item.key)")
                        }
                    }.padding(.horizontal, 14).padding(.top, 14)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(items, id: \.key) { item in
                            RouteLink { DiscoverDetailView(item: item) } label: { DiscoverSearchRow(item: item) }.buttonStyle(.plain)
                                .accessibilityIdentifier("discover.browse.item.\(item.key)")
                        }
                    }.padding(14)
                }
                if failed && items.isEmpty { loadFailed }
                else if failed {
                    Button(L10n.text("Try Again")) { Task { await load(reset: page == 0) } }.padding(24)
                        .accessibilityIdentifier("discover.browse.retry")
                } else if loading { ProgressView().padding(24) }
                else if items.isEmpty { noResults }
                else if page < totalPages {
                    Button(L10n.text("Load More")) { Task { await load(reset: false) } }.padding(24)
                        .accessibilityIdentifier("discover.browse.more")
                        .onAppear { Task { await load(reset: false) } }
                }
                Color.clear.frame(height: 90)
            }.scrollIndicators(.hidden)
                .overlay(alignment: .bottomTrailing) { sortMenu.padding(20) }
        }
        .background { DiscoverSearchAtmosphere() }
        .navigationTitle(shownTitle)
        #if !os(macOS)
        .toolbar(.visible, for: .navigationBar)
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // The page paints itself dark whatever the system setting: the bar takes the dark scheme's ink in both modes,
        // and keeps its background, so the results don't run under the clock once scrolled (as DiscoverListView,
        // #3972).
        .toolbarColorScheme(.dark, for: .navigationBar)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                DiscoverBrowseMenu(filter: $filter, layout: $layout, reduceMotion: reduceMotion).equatable()
            }
        }
        .onChange(of: filter.kind) { _, kind in filter.genres.formIntersection(DiscoverGenres.ids(for: kind)) }
        .task(id: request) { await reload() }
        #endif
    }
    private static let sorts = [("popularity.desc", "Popularity ↓"), ("vote_average.desc", "Rating ↓"), ("vote_count.desc", "Most Votes"),
                                ("date.desc", "Newest First"), ("date.asc", "Oldest First")]
    #if os(tvOS)
    /// A filter as a chip that opens a menu, as on the person page and in Rex.
    private func chip(_ title: String, value: String, active: Bool, options: [(String, String)], set: @escaping (String) -> Void) -> some View {
        Menu {
            Picker(title, selection: Binding(get: { value }, set: set)) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
        } label: {
            let shown = options.first { $0.0 == value }?.1 ?? ""
            Text(TMDBMatch.language.hasPrefix("zh") ? "\(title)：\(shown)" : "\(title): \(shown)")
        }
        .menuStyle(.button)
        .buttonStyle(DiscoverTVChipStyle(active: active))
    }
    #endif
    private func tile(_ item: TMDBCatalog.Item) -> some View {
        VStack(spacing: 5) {
            PosterImage(url: item.poster).aspectRatio(2.0 / 3.0, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .bottomLeading) { AudienceCoverBadge(work: item.key, size: 18).padding(5) }
            Text(item.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Text(item.date ?? item.year.map(String.init) ?? "—").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity)
    }
    private var sortMenu: some View {
        Menu {
            Picker(L10n.text("Sort By"), selection: $sort) {
                Text(L10n.text("Popularity ↓")).tag("popularity.desc")
                Text(L10n.text("Rating ↓")).tag("vote_average.desc")
                Text(L10n.text("Most Votes")).tag("vote_count.desc")
                Text(L10n.text("Newest First")).tag("date.desc")
                Text(L10n.text("Oldest First")).tag("date.asc")
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 20)).frame(width: 48, height: 48).glassSurface(.regular, in: Circle())
        }.accessibilityLabel(L10n.text("Sort By")).accessibilityIdentifier("discover.browse.sort")
    }
    /// A new filter or sort starts over; the same one, shown again, keeps its results and scroll position.
    @MainActor private func reload() async {
        guard shownRequest != request || items.isEmpty else { return }
        shownRequest = request
        await load(reset: true)
    }
    @MainActor private func load(reset: Bool) async {
        if reset { generation = UUID(); page = 0; totalPages = 1; items = [] }
        else if loading || page >= totalPages { return }
        let token = generation
        loading = true; failed = false
        defer { if token == generation { loading = false } }
        do {
            var request = filter; request.sort = sort
            let value = try await TMDBCatalog.search(page: page + 1, filter: request)
            try Task.checkCancellation()
            guard token == generation else { return }
            var seen = Set(items.map(\.key))
            let incoming = value.items.filter { seen.insert($0.key).inserted }
            withAnimation(reduceMotion || !reset ? nil : .easeOut(duration: 0.25)) { items += incoming }
            page = value.page; totalPages = value.totalPages
        } catch { if token == generation && !Task.isCancelled { failed = true } }
    }
}


#if !os(tvOS)
/// The page's ⋯ menu: Genres, Content Type, and Grid or List. Built only from what it shows: as part of the page it was
/// built again each time results arrived (Load More, the first pages), which put an open Genres list back at its top
/// while it was being scrolled (#7515).
private struct DiscoverBrowseMenu: View, Equatable {
    @Binding var filter: TMDBCatalog.Filter
    @Binding var layout: String
    let reduceMotion: Bool
    /// What the menu is built from, as plain values for `==`.
    private let shown: TMDBCatalog.Filter
    private let shownLayout: String

    init(filter: Binding<TMDBCatalog.Filter>, layout: Binding<String>, reduceMotion: Bool) {
        _filter = filter; _layout = layout; self.reduceMotion = reduceMotion
        shown = filter.wrappedValue; shownLayout = layout.wrappedValue
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.shown == b.shown && a.shownLayout == b.shownLayout && a.reduceMotion == b.reduceMotion
    }

    var body: some View {
        Menu {
            Menu(L10n.text("Genres")) {
                ForEach(DiscoverGenres.ids(for: filter.kind), id: \.self) { id in
                    Button {
                        filter.genres = filter.genres.contains(id) ? [] : [id]
                    } label: {
                        if filter.genres.contains(id) { Label(L10n.text(DiscoverGenres.names[id] ?? ""), menuIcon: "checkmark") }
                        else { Text(L10n.text(DiscoverGenres.names[id] ?? "")) }
                    }
                }
            }
            if filter.company.isEmpty {
                Picker(L10n.text("Content Type"), selection: $filter.kind) {
                    Text(L10n.text("Movies")).tag(TMDBCatalog.SearchKind.movie)
                    Text(L10n.text("Series")).tag(TMDBCatalog.SearchKind.tv)
                }
            }
            Divider()

            Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { layout = layout == "grid" ? "list" : "grid" } } label: {
                Label(L10n.text(layout == "grid" ? "List View" : "Grid View"), menuIcon: layout == "grid" ? "list.bullet" : "square.grid.3x3")
            }
        } label: { Image(systemName: "ellipsis") }
            .accessibilityIdentifier("discover.browse.layout")
    }
}
#endif

extension TMDBCatalog.Filter {
    static func genre(_ id: Int, type: TMDBMatch.MediaType) -> Self {
        var value = Self(); value.kind = type == .tv ? .tv : .movie; value.genres = [id]; return value
    }
    static func studio(_ id: Int, type: TMDBMatch.MediaType) -> Self {
        var value = Self(); value.kind = type == .tv ? .tv : .movie; value.company = String(id); return value
    }
}
