import SwiftUI
import TVCore

/// Music › Podcasts (#7406): shows found in Apple's podcast directory or added by their feed, subscribed to, and their
/// episodes played in the music player with their places kept. The row on the Music page, under My Playlists.
struct MusicPodcastsLink: View {
    @Environment(Store.self) private var store

    var body: some View {
        let count = store.podcasts.shows.count
        RouteLink { PodcastsView() } label: {
            HStack(spacing: MusicLayout.gap) {
                #if os(tvOS)
                PodcastTVTile(symbol: "dot.radiowaves.left.and.right", tint: .red, size: MusicLayout.art)
                #else
                SettingsIcon(symbol: "dot.radiowaves.left.and.right", tint: .red, size: MusicLayout.art)
                #endif
                VStack(alignment: .leading, spacing: 3) {
                    Text(PodcastsView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(count == 0 ? L10n.text("Find shows and subscribe") : PodcastText.shows(count))
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
        .accessibilityIdentifier("music.podcasts")
    }
}

#if os(tvOS)
/// Apple TV's rows have no Kubai stills (`SettingsIcon` is not there): a white symbol on colour, as the TV's other Music
/// rows (My Playlists, Liked Songs) draw theirs.
private struct PodcastTVTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 48
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}
#endif

enum PodcastText {
    static func shows(_ count: Int) -> String {
        count == 1 ? L10n.text("1 show") : L10n.text("%lld shows", count)
    }

    /// "1h 5m", in the app's language.
    static func length(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        formatter.unitsStyle = .abbreviated
        formatter.calendar?.locale = Locale(identifier: L10n.resolvedLanguage())
        return formatter.string(from: max(60, seconds)) ?? ""
    }

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.abbreviated).day().locale(Locale(identifier: L10n.resolvedLanguage())))
    }
}

/// The subscriptions, what to hear next, and finding shows: a search of Apple's podcast directory, or a feed link
/// (an Apple Podcasts link finds its feed). On iPhone, iPad and Mac the page opens on the shows' covers, then Up Next as
/// cards in each cover's colour, then the other new episodes; Apple TV keeps its focusable lists.
#if os(tvOS)
/// The search keyboard, on Podcasts' search page only.
private struct PodcastTVSearchField: ViewModifier {
    let on: Bool
    @Binding var query: String
    func body(content: Content) -> some View {
        if on {
            content.catalogSearchable(text: $query, prompt: L10n.text("Search podcasts, or paste a feed link"))
        } else {
            content
        }
    }
}
#endif

struct PodcastsView: View {
    @Environment(Store.self) private var store
    @State private var query = ""
    @State private var results: [PodcastDirectory.Result] = []
    @State private var searched = ""
    @State private var searching = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var opened: URL?
    /// The directory's entry for the show `opened` from an Apple Podcasts link: its ID lets the page fall back to the
    /// directory's episodes when the feed can't be read.
    @State private var openedHint: PodcastDirectory.Result?
    @State private var opening = false
    #if !os(tvOS)
    /// New-episode alerts for the subscriptions (#8219): off until the listener turns them on in this page's menu.
    @AppStorage(PodcastNotifications.alertsEnabledKey) private var alerts = false
    @StoredSetting(PodcastLibrary.deleteAfterPlayedKey) private var deletesPlayed = false
    #else
    /// Apple TV: this is the search page a Search button on Podcasts opens. The search keyboard sat over the top of
    /// Podcasts itself and the page's title ran into its rows (owner, 12-22), so only this page has it.
    var searchPage = false
    #endif

    /// A topic chip on the empty page opens this page with its word already searched (#10041), so Back
    /// returns to the topics instead of leaving Podcasts altogether.
    init(query: String = "") { _query = State(initialValue: query) }
    #if os(tvOS)
    init(searchPage: Bool) { self.searchPage = searchPage }
    #endif

    static var title: String { L10n.text("Podcasts") }
    /// Up Next holds this many cards: one per show.
    static let cards = 10
    /// New episodes listed on the page under the cards; All New Episodes has the rest.
    static let listed = 6

    private var typed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The field holds a web address: a feed, or an Apple Podcasts page.
    private var typedLink: URL? { PodcastDirectory.link(typed) }

    var body: some View {
        let library = store.podcasts
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                #if os(macOS)
                Text(Self.title).font(.largeTitle.weight(.bold)).padding(.bottom, 12)
                #endif
                #if os(tvOS)
                if !searchPage {
                    RouteLink { PodcastsView(searchPage: true) } label: {
                        Label(L10n.text("Search Podcasts"), systemImage: "magnifyingglass")
                    }
                    .glassPill()
                    .focusSection()
                    .padding(.bottom, 24)
                    .accessibilityIdentifier("podcasts.search")
                    home(library)
                } else if typed.isEmpty {
                    Text(L10n.text("Search podcasts, or paste a feed link")).font(.system(size: 26)).foregroundStyle(.secondary)
                        .padding(.top, 20)
                } else {
                    search(library)
                }
                #else
                if typed.isEmpty {
                    home(library)
                } else {
                    search(library)
                }
                #endif
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem {
                Button { Task { await library.refreshAll(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .help(L10n.text("Refresh")).disabled(!library.refreshing.isEmpty)
            }
        }
        #endif
        #if !os(tvOS)
        .toolbar {
            if !library.shows.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Menu {
                        Toggle(isOn: Binding(get: { alerts }, set: { on in
                            alerts = on
                            PodcastNotifications.setEnabled(on, store: store)
                        })) {
                            Label(L10n.text("New Episode Alerts"), menuIcon: "bell")
                        }
                        // For every show's downloaded episodes (#8140).
                        Toggle(isOn: $deletesPlayed) {
                            Label(L10n.text("Delete Downloads After Playing"), menuIcon: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(L10n.text("More"))
                    .accessibilityIdentifier("podcasts.alerts")
                }
            }
        }
        #endif
        // On iOS 26+ a second `.searchable` drawer pushed from Music's hid both pages' search capsules until the
        // push or the pop finished, so the field popped in late each way (#8128); the pinned field Liked Songs uses
        // for the same reason (#2443) stays put. Its return key searches at once, as the drawer's did.
        #if os(iOS)
        .musicLikedSearch(text: $query, prompt: L10n.text("Search podcasts, or paste a feed link"))
        .onSubmit(of: .text) { runSearch(immediately: true) }
        #elseif os(tvOS)
        .modifier(PodcastTVSearchField(on: searchPage, query: $query))
        #else
        .catalogSearchable(text: $query, prompt: L10n.text("Search podcasts, or paste a feed link"))
        #endif
        .onSearchSubmit { runSearch(immediately: true) }
        #if !os(tvOS)
        // On Apple TV the results wait for the search button: rows replaced under the keyboard take its focus.
        .onChange(of: query) { _, _ in runSearch(immediately: false) }
        #endif
        .navigationDestination(item: $opened) { PodcastShowView(feed: $0, hint: openedHint?.feed == $0 ? openedHint : nil) }
        .refreshable { await library.refreshAll(force: true) }
        .task {
            // Once: coming back from a show runs this again, with the results still here.
            if !typed.isEmpty, searched != typed { runSearch(immediately: true) }
            await library.reloadRecent()
            await library.refreshAll()
        }
        .podcastNotesSheet()
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }

    /// What to hear next, one episode per show: the ones started, last heard first, then each show's newest unheard.
    static func upNext(_ fresh: [PodcastEpisode], library: PodcastLibrary) -> [PodcastEpisode] {
        let started = fresh.filter {
            if case .inProgress = library.state(of: $0) { true } else { false }
        }.sorted { (library.progress[$0.id]?.updated ?? .distantPast) > (library.progress[$1.id]?.updated ?? .distantPast) }
        var shows = Set<URL>()
        return (started + fresh).filter { shows.insert($0.feed).inserted }.prefix(cards).map { $0 }
    }

    // MARK: Subscriptions

    @ViewBuilder private func home(_ library: PodcastLibrary) -> some View {
        let fresh = library.recent.filter { library.state(of: $0) != .played }
        #if os(tvOS)
        tvHome(library, fresh: fresh)
        #else
        if library.shows.isEmpty {
            invitation
        } else {
            let upNext = Self.upNext(fresh, library: library)
            let carded = Set(upNext.map(\.id))
            let rest = fresh.filter { !carded.contains($0.id) }
            HStack {
                sectionTitle(L10n.text("Your Shows"))
                Spacer()
                if !library.refreshing.isEmpty { ProgressView().appControlSize(.small) }
            }
            PodcastRail {
                ForEach(library.shows) { show in
                    RouteLink { PodcastShowView(feed: show.feed) } label: {
                        PodcastShowTile(show: show, failed: library.failures[show.id] != nil && library.episodes[show.id] == nil && show.fetched == nil)
                    }
                    .buttonStyle(.plain)
                    .opacity(show.isEnabled ? 1 : 0.45)
                    .contextMenu {
                        Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { try? await library.refresh(show.feed) } }
                        Button(L10n.text(show.isEnabled ? "Turn Off" : "Turn On"),
                               menuIcon: show.isEnabled ? "pause.fill" : "play.fill") {
                            library.setEnabled(show.feed, !show.isEnabled)
                        }
                        Divider()
                        Button(L10n.text("Unsubscribe"), menuIcon: "minus.circle", role: .destructive) { library.unsubscribe(show.feed) }
                    }
                }
            }
            .padding(.bottom, 20)
            if !upNext.isEmpty {
                sectionTitle(L10n.text("Up Next"))
                PodcastRail(spacing: 12) {
                    ForEach(upNext) { episode in
                        PodcastUpNextCard(episode: episode, queue: upNext, tintCover: library.show(episode.feed)?.image ?? episode.image)
                            #if os(macOS)
                            .frame(width: PodcastMetrics.cardWidth)
                            #else
                            .containerRelativeFrame(.horizontal) { length, _ in min(length - Layout.gutter * 2 - 28, PodcastMetrics.cardWidth) }
                            #endif
                    }
                }
                .padding(.bottom, 20)
                .accessibilityIdentifier("podcasts.upNext")
            }
            if !rest.isEmpty {
                RouteLink { PodcastNewEpisodesView() } label: {
                    HStack(spacing: 8) {
                        sectionTitle(L10n.text("All New Episodes"))
                        Text("\(fresh.count)").font(.title3).monospacedDigit().foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("podcasts.newEpisodes")
                ForEach(rest.prefix(Self.listed)) { episode in
                    PodcastEpisodeRow(episode: episode, showsCover: true, queue: Array(rest.prefix(50)))
                }
            }
        }
        #endif
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.title3.weight(.bold)).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
    }

    #if !os(tvOS)
    /// No shows yet: a quiet invitation to search, with a few topics to start from.
    private var invitation: some View {
        VStack(spacing: 14) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 30, weight: .medium)).foregroundStyle(Brand.accent)
                .frame(width: 84, height: 84)
                .glassSurface(.regular, in: Circle())
                .padding(.bottom, 4)
            Text(L10n.text("No Podcasts Yet")).font(.title3.weight(.bold))
            Text(L10n.text("Search for a show above, or paste its RSS feed or Apple Podcasts link. New episodes show up here."))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
            let topics = [L10n.text("News"), L10n.text("Technology"), L10n.text("Business"), L10n.text("History"), L10n.text("Comedy")]
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { ForEach(topics, id: \.self, content: topic) }
                VStack(spacing: 8) {
                    HStack(spacing: 8) { ForEach(topics.prefix(3), id: \.self, content: topic) }
                    HStack(spacing: 8) { ForEach(topics.suffix(2), id: \.self, content: topic) }
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
        .accessibilityIdentifier("podcasts.empty")
    }

    private func topic(_ term: String) -> some View {
        RouteLink { PodcastsView(query: term) } label: {
            Text(term).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                .padding(.horizontal, 16).frame(height: 36)
                .glassSurface(.regular, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
    #endif

    #if os(tvOS)
    /// Apple TV: the new episodes as focusable rows, then the shows.
    @ViewBuilder private func tvHome(_ library: PodcastLibrary, fresh: [PodcastEpisode]) -> some View {
        if !fresh.isEmpty {
            SectionHeader(title: L10n.text("New Episodes")).padding(.bottom, 8).tvFocusSection()
            ForEach(fresh.prefix(5)) { episode in
                PodcastEpisodeRow(episode: episode, showsCover: true, queue: Array(fresh.prefix(50)))
            }
            if fresh.count > 5 {
                RouteLink { PodcastNewEpisodesView() } label: {
                    HStack(spacing: MusicLayout.gap) {
                        PodcastTVTile(symbol: "sparkles", tint: .purple)
                        Text(L10n.text("All New Episodes")).font(.headline).foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text("\(fresh.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .glassRow()
                .accessibilityIdentifier("podcasts.newEpisodes")
            }
            Color.clear.frame(height: 20)
        }
        if library.shows.isEmpty {
            EmptyResults(symbol: "dot.radiowaves.left.and.right", title: L10n.text("No Podcasts Yet"),
                         message: L10n.text("Search for a show above, or paste its RSS feed or Apple Podcasts link. New episodes show up here."))
        } else {
            HStack {
                SectionHeader(title: L10n.text("Your Shows"))
                Spacer()
                if !library.refreshing.isEmpty { ProgressView().appControlSize(.small) }
            }
            .padding(.bottom, 8)
            .tvFocusSection()
            ForEach(library.shows) { show in
                RouteLink { PodcastShowView(feed: show.feed) } label: {
                    PodcastShowLabel(title: show.title, author: show.author, artwork: show.image,
                                     failed: library.failures[show.id] != nil && library.episodes[show.id] == nil && show.fetched == nil)
                }
                .glassRow()
                .opacity(show.isEnabled ? 1 : 0.45)
                .contextMenu {
                    Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { try? await library.refresh(show.feed) } }
                    Button(L10n.text(show.isEnabled ? "Turn Off" : "Turn On"),
                           menuIcon: show.isEnabled ? "pause.fill" : "play.fill") {
                        library.setEnabled(show.feed, !show.isEnabled)
                    }
                    Divider()
                    Button(L10n.text("Unsubscribe"), menuIcon: "minus.circle", role: .destructive) { library.unsubscribe(show.feed) }
                }
            }
        }
    }
    #endif

    // MARK: Finding shows

    @ViewBuilder private func search(_ library: PodcastLibrary) -> some View {
        if let link = typedLink {
            Button { open(link) } label: {
                HStack(spacing: MusicLayout.gap) {
                    #if os(tvOS)
                    PodcastTVTile(symbol: "link", tint: .blue)
                    #else
                    SettingsIcon(symbol: "link", tint: .blue)
                    #endif
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.text("Open This Feed")).font(.headline).foregroundStyle(.primary)
                        Text(link.host() ?? link.absoluteString).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if opening { ProgressView().appControlSize(.small) }
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .glassRow()
            .disabled(opening)
            .accessibilityIdentifier("podcasts.openLink")
            if let searchError {
                Text(searchError).font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
            }
        } else {
            #if os(tvOS)
            if typed != searched {
                SearchQueryButton(query: typed) { runSearch(immediately: true) }.padding(.bottom, 12)
            }
            #endif
            if searching && results.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
            } else if let searchError {
                EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Couldn't Search Podcasts"), message: searchError)
            } else if results.isEmpty, searched == typed, !searching {
                EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Podcasts Found"),
                             message: L10n.text("Try another name, or paste the show's RSS feed link."))
            }
            ForEach(results) { result in
                RouteLink { PodcastShowView(feed: result.feed, hint: result) } label: {
                    PodcastShowLabel(title: result.title, author: [result.author, result.genre].compactMap { $0 }.joined(separator: " · "),
                                     artwork: result.artwork, subscribed: library.isSubscribed(result.feed))
                }
                .glassRow()
            }
        }
    }

    private func runSearch(immediately: Bool) {
        searchTask?.cancel()
        let term = typed
        guard !term.isEmpty, typedLink == nil else {
            results = []; searched = ""; searching = false; searchError = nil
            return
        }
        guard term != searched || immediately else { return }
        searchTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            searching = true; searchError = nil
            defer { if !Task.isCancelled { searching = false } }
            do {
                let found = try await PodcastDirectory.search(term)
                guard !Task.isCancelled else { return }
                results = found; searched = term
            } catch {
                guard !Task.isCancelled else { return }
                results = []; searched = term
                searchError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// A feed opens as it is; an Apple Podcasts page opens the feed the directory lists for it.
    private func open(_ link: URL) {
        guard let id = PodcastDirectory.appleID(in: link.absoluteString) else { opened = link; return }
        opening = true; searchError = nil
        Task {
            defer { opening = false }
            do {
                if let found = try await PodcastDirectory.feed(appleID: id) { openedHint = found; opened = found.feed }
                else { searchError = L10n.text("Apple Podcasts lists no feed for this show.") }
            } catch {
                searchError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// A show's row: its cover, name and maker.
private struct PodcastShowLabel: View {
    let title: String
    let author: String?
    let artwork: URL?
    var subscribed = false
    var failed = false

    var body: some View {
        HStack(spacing: MusicLayout.gap) {
            MusicArtwork(url: artwork, size: MusicLayout.art, symbol: "dot.radiowaves.left.and.right")
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                if failed {
                    Text(L10n.text("Couldn't refresh")).font(.subheadline).foregroundStyle(Brand.amber).lineLimit(1)
                } else if let author, !author.isEmpty {
                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if subscribed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.accent).accessibilityLabel(L10n.text("Subscribed"))
            }
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// One show: its cover over a wash of the cover's colour, its name and maker, Play (or Continue) as the one white pill,
/// the subscription as a quieter glass control beside it, its description, and its episodes newest first. A show not
/// subscribed to is fetched for the page only.
struct PodcastShowView: View {
    let feed: URL
    /// What the directory said of it, shown while the feed loads.
    var hint: PodcastDirectory.Result?
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var preview: PodcastShow?
    @State private var previewEpisodes: [PodcastEpisode] = []
    @State private var loading = false
    @State private var error: String?
    @State private var expanded = false
    /// The big title is on screen: the navigation bar leaves the name out until it scrolls away.
    @State private var titleInView = true
    @State private var confirmsUnsubscribe = false
    /// Newest first, as feeds list them, or oldest first to hear a show from its start (#10296).
    @StoredSetting("podcast.episodeOrder") private var order = PodcastEpisodeOrder.newestFirst
    @State private var tint: Color?

    private var library: PodcastLibrary { store.podcasts }
    private var show: PodcastShow? { library.show(feed) ?? preview }
    private var episodes: [PodcastEpisode] { library.episodes[feed.absoluteString] ?? previewEpisodes }
    private var title: String { show?.title ?? hint?.title ?? "" }
    private var cover: URL? { show?.image ?? hint?.artwork }

    private var wide: Bool {
        #if os(macOS)
        true
        #elseif os(iOS)
        sizeClass == .regular
        #else
        true
        #endif
    }

    var body: some View {
        let episodes = episodes
        let listed = order.sorted(episodes)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                tvHeader(episodes, listed: listed).padding(.bottom, 20)
                #else
                header(episodes, listed: listed).padding(.bottom, 24)
                #endif
                if episodes.isEmpty {
                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                    } else if let error {
                        EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Couldn't Load This Podcast"), message: error)
                    } else if show != nil {
                        EmptyResults(symbol: "dot.radiowaves.left.and.right", title: L10n.text("No Episodes"),
                                     message: L10n.text("This feed lists no episodes to play."))
                    }
                }
                #if !os(tvOS)
                if !episodes.isEmpty {
                    HStack {
                        Text(PodcastText.episodes(episodes.count)).font(.title3.weight(.bold)).monospacedDigit()
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Menu {
                            Picker(L10n.text("Sort By"), selection: $order) {
                                Text(L10n.text("Newest First")).tag(PodcastEpisodeOrder.newestFirst)
                                Text(L10n.text("Oldest First")).tag(PodcastEpisodeOrder.oldestFirst)
                            }
                        } label: {
                            Label(L10n.text(order == .newestFirst ? "Newest First" : "Oldest First"), systemImage: "arrow.up.arrow.down")
                                .font(.subheadline)
                        }
                        .menuStyle(.button).buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Sort By"))
                        .accessibilityIdentifier("podcast.sort")
                    }
                }
                #endif
                ForEach(listed) { episode in
                    PodcastEpisodeRow(episode: episode, queue: listed, preview: show)
                }
            }
            .glassRowInsets()
            .pageContainer()
            #if !os(tvOS)
            .background(alignment: .top) { backdrop }
            #endif
        }
        .screenBackdrop()
        #if os(iOS)
        .screenTitle(titleInView ? "" : title)
        #else
        .screenTitle(title)
        #endif
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .refreshable { await load(force: true) }
        .task(id: feed) { await load(force: false) }
        .task(id: cover) {
            guard let cover else { return }
            if let known = PodcastTint.cached(cover) { tint = known; return }
            let found = await PodcastTint.color(cover)
            withAnimation(.easeInOut(duration: 0.5)) { tint = found }
        }
        #if !os(tvOS)
        .confirmationDialog(title, isPresented: $confirmsUnsubscribe, titleVisibility: .visible) {
            Button(L10n.text("Unsubscribe"), role: .destructive) { unsubscribe(episodes) }
        }
        #endif
        .podcastNotesSheet()
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }

    private func load(force: Bool) async {
        if library.isSubscribed(feed) {
            await library.loadEpisodes(feed)
            guard force || library.isStale(feed) else { return }
        } else if !force, preview != nil {
            return
        }
        loading = true
        defer { loading = false }
        do {
            let fetched = try await library.refresh(feed, appleID: hint?.id)
            error = nil
            if !library.isSubscribed(feed) { preview = fetched.show; previewEpisodes = fetched.episodes }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// The page keeps showing the show and its episodes once it is no longer subscribed to.
    private func unsubscribe(_ episodes: [PodcastEpisode]) {
        let kept = show
        withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
            library.unsubscribe(feed)
            preview = kept
            previewEpisodes = episodes
        }
    }

    /// The episode the pill plays: one started, else the newest not heard, else the newest.
    private func next(_ episodes: [PodcastEpisode]) -> PodcastEpisode? {
        episodes.first { if case .inProgress = library.state(of: $0) { true } else { false } }
            ?? episodes.first { library.state(of: $0) == .unplayed }
            ?? episodes.first
    }

    #if !os(tvOS)
    /// The cover's colour from the top of the page, fading into it.
    private var backdrop: some View {
        let color = tint ?? .clear
        let strength = scheme == .dark ? 1.0 : 0.45
        return LinearGradient(stops: [.init(color: color.opacity(0.95 * strength), location: 0),
                                      .init(color: color.opacity(0.6 * strength), location: 0.42),
                                      .init(color: color.opacity(0), location: 1)],
                              startPoint: .top, endPoint: .bottom)
            .frame(height: 800)
            .offset(y: -320)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func header(_ episodes: [PodcastEpisode], listed: [PodcastEpisode]) -> some View {
        let art = MusicArtwork(url: cover, size: PodcastMetrics.showCover, symbol: "dot.radiowaves.left.and.right")
            .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
        VStack(alignment: wide ? .leading : .center, spacing: 18) {
            if wide {
                HStack(alignment: .bottom, spacing: 26) {
                    art
                    VStack(alignment: .leading, spacing: 16) {
                        titleBlock(alignment: .leading)
                        actions(episodes, listed: listed)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                art.padding(.top, 6)
                titleBlock(alignment: .center)
                actions(episodes, listed: listed)
            }
            if let summary = PodcastNotes.clean(show?.summary) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(expanded ? nil : 3)
                    Button(L10n.text(expanded ? "Show Less" : "More")) { withAnimation(.smooth(duration: 0.25)) { expanded.toggle() } }
                        .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
    }

    private func titleBlock(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(title).font(wide ? .largeTitle.weight(.bold) : .title2.weight(.bold))
                .multilineTextAlignment(alignment == .center ? .center : .leading).lineLimit(3)
                .onScrolledIntoView(threshold: 0.01) { titleInView = $0 }
            if let author = show?.author ?? hint?.author, !author.isEmpty {
                Text(author).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(2)
                    .multilineTextAlignment(alignment == .center ? .center : .leading)
            }
        }
    }

    /// One white pill (Play Latest, or Continue Playing with the time left); the subscription beside it as glass:
    /// a "+ Subscribe" pill that folds into a round check once subscribed; and More, a round glass button.
    @ViewBuilder private func actions(_ episodes: [PodcastEpisode], listed: [PodcastEpisode]) -> some View {
        let subscribed = library.isSubscribed(feed)
        let size = PodcastMetrics.button
        HStack(spacing: 10) {
            if let next = next(listed) {
                let state = library.state(of: next)
                let current = store.music.track?.source?.podcastKey == next.id
                let resumes = if case .inProgress = state { true } else { false }
                Button { PodcastPlayer.playOrToggle(next, in: listed, store: store, show: show) } label: {
                    PodcastPlayPill(state: state == .played ? .unplayed : state, duration: next.duration, current: current,
                                    inverted: scheme == .light, title: L10n.text(resumes ? "Continue Playing" : order == .newestFirst ? "Play Latest" : "Play"),
                                    height: size, stretches: !wide)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("podcast.play")
            }
            if subscribed {
                Button { confirmsUnsubscribe = true } label: {
                    Image(systemName: "checkmark").font(.system(size: size * 0.34, weight: .bold)).foregroundStyle(.primary)
                        .frame(width: size, height: size)
                        .glassSurface(.regular, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
                .accessibilityLabel(L10n.text("Subscribed"))
                .accessibilityHint(L10n.text("Unsubscribe"))
                .accessibilityIdentifier("podcast.subscribed")
            } else {
                Button {
                    guard let show else { return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) { library.subscribe(show, episodes: episodes) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: size * 0.32, weight: .bold))
                        Text(L10n.text("Subscribe"))
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).fixedSize()
                    .padding(.horizontal, 18).frame(height: size)
                    .glassSurface(.regular, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(show == nil)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
                .accessibilityIdentifier("podcast.subscribe")
            }
            Menu {
                Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { await load(force: true) } }
                if subscribed {
                    // The newest ten: a show can have hundreds of long episodes.
                    Button(L10n.text("Download 10 Latest Unplayed Episodes"), menuIcon: "arrow.down.circle") {
                        MusicDownloadLibrary.shared.download(library.latestUnplayed(episodes).map { PodcastPlayer.track(for: $0, store: store, preview: show) })
                    }
                    .disabled(episodes.isEmpty)
                    Button(L10n.text("Mark All as Played"), menuIcon: "text.badge.checkmark") { library.setPlayed(true, episodes) }
                        .disabled(episodes.isEmpty)
                    Divider()
                    Button(L10n.text("Unsubscribe"), menuIcon: "minus.circle", role: .destructive) { unsubscribe(episodes) }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: size * 0.34, weight: .bold)).foregroundStyle(.primary)
                    .frame(width: size, height: size)
                    .glassSurface(.regular, in: Circle())
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            #if os(macOS)
            .menuIndicator(.hidden)
            #endif
            .accessibilityLabel(L10n.text("More"))
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.72), value: subscribed)
        .frame(maxWidth: wide ? nil : 520)
    }
    #endif

    #if os(tvOS)
    @ViewBuilder private func tvHeader(_ episodes: [PodcastEpisode], listed: [PodcastEpisode]) -> some View {
        let subscribed = library.isSubscribed(feed)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: MusicLayout.gap + 4) {
                MusicArtwork(url: cover, size: MusicLayout.header, symbol: "dot.radiowaves.left.and.right")
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title2.weight(.bold)).lineLimit(3)
                    if let author = show?.author ?? hint?.author, !author.isEmpty {
                        Text(author).font(.headline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !episodes.isEmpty {
                        Text(PodcastText.episodes(episodes.count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                if let next = next(listed) {
                    let resumes = if case .inProgress = library.state(of: next) { true } else { false }
                    Button(L10n.text(resumes ? "Continue Playing" : order == .newestFirst ? "Play Latest" : "Play"), menuIcon: "play.fill") {
                        PodcastPlayer.play(next, in: listed, store: store, show: show)
                    }
                    .controlButton()
                }
                if subscribed {
                    Button(L10n.text("Subscribed"), menuIcon: "checkmark.circle") { unsubscribe(episodes) }
                        .controlButton()
                        .accessibilityHint(L10n.text("Unsubscribe"))
                } else {
                    Button(L10n.text("Subscribe"), menuIcon: "plus") {
                        if let show { library.subscribe(show, episodes: episodes) }
                    }
                    .controlButton(prominent: true)
                    .disabled(show == nil)
                }
                if subscribed {
                    Menu {
                        Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { await load(force: true) } }
                        Picker(L10n.text("Sort By"), selection: $order) {
                            Text(L10n.text("Newest First")).tag(PodcastEpisodeOrder.newestFirst)
                            Text(L10n.text("Oldest First")).tag(PodcastEpisodeOrder.oldestFirst)
                        }
                        Button(L10n.text("Mark All as Played"), menuIcon: "text.badge.checkmark") { library.setPlayed(true, episodes) }
                            .disabled(episodes.isEmpty)
                        Divider()
                        Button(L10n.text("Unsubscribe"), menuIcon: "minus.circle", role: .destructive) { unsubscribe(episodes) }
                    } label: {
                        Image(systemName: "ellipsis").frame(minHeight: 20)
                    }
                    .controlButton()
                    .accessibilityLabel(L10n.text("More"))
                }
            }
            .fixedSize()
            .tvFocusSection()
            if let summary = PodcastNotes.clean(show?.summary) {
                Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            }
        }
    }
    #endif
}

extension PodcastText {
    static func episodes(_ count: Int) -> String {
        count == 1 ? L10n.text("1 episode") : L10n.text("%lld episodes", count)
    }
}

/// The newest episodes of every subscription not played yet, newest first.
struct PodcastNewEpisodesView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let library = store.podcasts
        let fresh = library.recent.filter { library.state(of: $0) != .played }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                #if os(macOS)
                Text(L10n.text("New Episodes")).font(.largeTitle.weight(.bold)).padding(.bottom, 12)
                #endif
                if fresh.isEmpty {
                    EmptyResults(symbol: "checkmark.circle", title: L10n.text("All Caught Up"),
                                 message: L10n.text("New episodes of the shows you subscribe to show up here."))
                }
                ForEach(fresh) { episode in
                    PodcastEpisodeRow(episode: episode, showsCover: true, queue: fresh)
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(L10n.text("New Episodes"))
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .refreshable { await library.refreshAll(force: true) }
        .podcastNotesSheet()
        .musicPlayerInset()
    }
}

/// Plays episodes in the music player: the one picked, then the unplayed ones after it in the list.
@MainActor enum PodcastPlayer {
    static func play(_ episode: PodcastEpisode, in list: [PodcastEpisode], store: Store, show preview: PodcastShow? = nil) {
        let library = store.podcasts
        let start = list.firstIndex(of: episode) ?? 0
        let rest = list.dropFirst(start + 1).filter { library.state(of: $0) != .played }.prefix(30)
        let tracks = ([episode] + rest).map { track(for: $0, store: store, preview: preview) }
        let name = library.show(episode.feed)?.title ?? preview?.title
        store.music.play(MusicQueue(tracks: tracks, start: 0, source: name))
    }

    /// The episode playing pauses (or goes on); any other starts.
    static func playOrToggle(_ episode: PodcastEpisode, in list: [PodcastEpisode], store: Store, show preview: PodcastShow? = nil) {
        if store.music.track?.source?.podcastKey == episode.id, store.music.failure == nil {
            store.music.toggle()
        } else {
            play(episode, in: list, store: store, show: preview)
        }
    }

    static func track(for episode: PodcastEpisode, store: Store, preview: PodcastShow? = nil) -> MusicTrack {
        let show = store.podcasts.show(episode.feed) ?? preview
        return episode.track(show: show?.title ?? "", cover: show?.image)
    }
}

/// Radio (#9083): stations added by their stream address, and whole radio playlists (#10356), played live in the music
/// player. There are no episodes, no places and nothing to mark played. This page is for listening: stations are added
/// and kept on Sources › Music › Radio (owner, 12-27), as every other source.
struct RadioView: View {
    @Environment(Store.self) private var store
    @State private var query = ""
    /// The section picked in the chips; nil shows them all.
    @State private var picked: String?
    #if !os(tvOS)
    @State private var arrangingFavorites = false
    #endif
    private var library: RadioStations { RadioStations.shared }

    #if os(tvOS)
    private static let columns = [GridItem(.adaptive(minimum: 520), spacing: 28)]
    private static let spacing: CGFloat = 20
    private static let art: CGFloat = 72
    #else
    private static let columns = [GridItem(.adaptive(minimum: 300), spacing: 12)]
    private static let spacing: CGFloat = 10
    private static let art: CGFloat = 44
    #endif
    /// Search is for a page too long to look through.
    private static let searchFrom = 12

    var body: some View {
        let sections = library.sections(matching: query)
        let titles = query.isEmpty ? sections.map(\.title) : []
        let chosen = picked.flatMap { titles.contains($0) ? $0 : nil }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                RouteLink { MusicSourcesPage(kind: .radio) } label: { Label(L10n.text("Add Station"), systemImage: "plus") }
                    .glassPill()
                    .focusSection()
                    .padding(.bottom, 16)
                    .accessibilityIdentifier("radio.add")
                #endif
                #if os(macOS)
                Text(L10n.text("Radio")).font(.largeTitle.weight(.bold)).padding(.bottom, 8)
                #endif
                ForEach(library.playlists.filter { library.failed.contains($0.id) }) { playlist in
                    Label(L10n.text("“%@” couldn't be refreshed. Its stations stay as they were.", playlist.title), systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if titles.count > 1 {
                    ChipRow(scrollTo: chosen) {
                        HStack(spacing: 8) {
                            Chip(title: L10n.text("All"), selected: chosen == nil) { pick(nil) }
                            ForEach(titles, id: \.self) { title in
                                Chip(title: title, selected: chosen == title) { pick(title) }.id(title)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                // Favorites outlive their playlists (#10893): with none left, they are still the page.
                if library.all.isEmpty && library.favorites.isEmpty {
                    empty
                } else if sections.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Results"))
                } else {
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: Self.spacing) {
                        ForEach(chosen == nil ? sections : sections.filter { $0.title == chosen }) { section in
                            Section {
                                // A favorite shows here and in its own section, so a row is itself
                                // within its section, not by stream alone.
                                ForEach(section.stations, id: \.stream) { row($0) }
                            } header: {
                                // One section alone needs no heading: the chip, or the page's title, says it.
                                if chosen == nil, sections.count > 1 || !query.isEmpty {
                                    Text(section.title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
                                }
                            }
                        }
                    }
                    .id(chosen)
                    .transition(ContinuousMotion.panelTransition)
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(L10n.text("Radio"))
        .refreshable { await library.refreshAll() }
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        #if !os(tvOS)
        .toolbar {
            if library.favorites.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Button { arrangingFavorites = true } label: { Label(L10n.text("Arrange Favorites"), systemImage: "arrow.up.arrow.down") }
                        .help(L10n.text("Arrange Favorites")).accessibilityLabel(L10n.text("Arrange Favorites"))
                        .accessibilityIdentifier("radio.arrangeFavorites")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                RouteLink { MusicSourcesPage(kind: .radio, adds: library.all.isEmpty) } label: { Label(L10n.text("Add Station"), systemImage: "plus") }
                    .help(L10n.text("Add Station")).accessibilityLabel(L10n.text("Add Station"))
                    .accessibilityIdentifier("radio.add")
            }
        }
        .sheet(isPresented: $arrangingFavorites) { RadioArrangeFavoritesSheet() }
        .modifier(RadioSearch(on: library.all.count >= Self.searchFrom, query: $query))
        #else
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task { await library.refreshAll(staleOnly: true) }
        .musicPlayerInset()
    }

    private func pick(_ title: String?) { withAnimation(ContinuousMotion.settle) { picked = title } }

    @ViewBuilder private var empty: some View {
        if !library.refreshing.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        } else {
            EmptyResults(symbol: "antenna.radiowaves.left.and.right", title: L10n.text("No Radio Stations Yet"),
                         message: L10n.text("Add one station, or a whole radio playlist, and it plays live here.")) {
                #if !os(tvOS)
                RouteLink { MusicSourcesPage(kind: .radio, adds: true) } label: { Label(L10n.text("Add in Sources"), systemImage: "plus") }
                    .controlButton(prominent: true)
                #endif
            }
        }
    }

    /// Most lists have no logos: a quiet tile in Radio's own colour rather than a dark missing cover on every row.
    @ViewBuilder private func logo(_ station: RadioStation) -> some View {
        if let url = station.logo {
            MusicArtwork(url: url, size: Self.art, symbol: "antenna.radiowaves.left.and.right", cornerRadius: 10)
        } else {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: Self.art * 0.4, weight: .medium)).foregroundStyle(.orange)
                .frame(width: Self.art, height: Self.art)
                .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private func row(_ station: RadioStation) -> some View {
        let current = store.music.track?.source?.isRadio == true
            && store.music.track?.source?.address == station.stream.absoluteString
        return Button {
            if current, store.music.failure == nil {
                store.music.toggle()
            } else {
                store.music.play(MusicQueue(tracks: [station.track], start: 0, source: L10n.text("Radio")))
            }
        } label: {
            HStack(spacing: 12) {
                logo(station)
                Text(station.name).font(.body.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                    .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                Spacer(minLength: 0)
                if library.isFavorite(station) {
                    Image(systemName: "heart.fill").font(.subheadline).foregroundStyle(.red)
                        .accessibilityLabel(L10n.text("Favorites"))
                }
                Image(systemName: current && store.music.isPlaying ? "pause.fill" : "play.fill")
                    .font(.subheadline).foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: Self.art + 16, alignment: .leading)
            #if !os(tvOS)
            .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.primary.opacity(0.06)) }
            #endif
            .contentShape(.rect(cornerRadius: 14))
        }
        .glassRow()
        .contextMenu {
            // Favorite first (#10893): it is the menu's point on a playlist's station, which can't be
            // removed by itself.
            if library.isFavorite(station) {
                Button(L10n.text("Remove from Favorites"), menuIcon: "heart") {
                    withAnimation(ContinuousMotion.rows) { library.toggleFavorite(station) }
                }
                #if os(tvOS)
                // No drag sheet on Apple TV, as Arrange Songs there: picked favorites move by menu.
                Button(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") { moveFavorite(station, to: 0) }
                Button(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") {
                    moveFavorite(station, to: library.favorites.count - 1)
                }
                #endif
            } else {
                Button(L10n.text("Favorite"), menuIcon: "heart") {
                    withAnimation(ContinuousMotion.rows) { library.toggleFavorite(station) }
                }
            }
            // A playlist's station would be back with its next refresh: the playlist goes from its own menu.
            if library.isOwn(station) {
                Button(L10n.text("Remove Station"), menuIcon: "trash", role: .destructive) {
                    withAnimation(ContinuousMotion.rows) { library.remove(station) }
                }
            }
        }
        .accessibilityIdentifier("radio.station")
    }
}

#if !os(tvOS)
/// The search field, once there are enough stations to need one.
private struct RadioSearch: ViewModifier {
    let on: Bool
    @Binding var query: String
    func body(content: Content) -> some View {
        if on {
            #if os(iOS)
            content.musicLikedSearch(text: $query, prompt: L10n.text("Search Stations"))
            #else
            content.catalogSearchable(text: $query, prompt: L10n.text("Search Stations"))
            #endif
        } else { content }
    }
}
#endif

#if os(tvOS)
extension RadioView {
    fileprivate func moveFavorite(_ station: RadioStation, to index: Int) {
        var streams = library.favorites.map { $0.stream.absoluteString }
        guard let from = streams.firstIndex(of: station.stream.absoluteString) else { return }
        streams.insert(streams.remove(at: from), at: min(max(index, 0), streams.count - 1))
        withAnimation(ContinuousMotion.rows) { library.arrangeFavorites(as: streams) }
    }
}
#endif

#if !os(tvOS)
/// Arrange Favorites (#10891), as Arrange Songs does it: drag in edit mode, one-tap moves in a row's
/// menu, saved on Done; Cancel leaves the order as it was.
private struct RadioArrangeFavoritesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var stations: [RadioStation]

    init() { _stations = State(initialValue: RadioStations.shared.favorites) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L10n.text("Drag stations to reorder them. New favorites go at the end."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(Array(stations.enumerated()), id: \.element.stream) { index, station in
                        HStack(spacing: 12) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .foregroundStyle(.orange)
                                .frame(width: 40, height: 40)
                                .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Text(station.name).font(.body.weight(.medium)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contextMenu {
                            if index > 0 {
                                Button(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") { move(index, to: 0) }
                                Button(L10n.text("Move Up"), menuIcon: "arrow.up") { move(index, to: index - 1) }
                            }
                            if index < stations.count - 1 {
                                Button(L10n.text("Move Down"), menuIcon: "arrow.down") { move(index, to: index + 2) }
                                Button(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") { move(index, to: stations.count) }
                            }
                        }
                    }
                    .onMove { stations.move(fromOffsets: $0, toOffset: $1) }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle(L10n.text("Arrange Favorites"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) {
                        RadioStations.shared.arrangeFavorites(as: stations.map { $0.stream.absoluteString })
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("radio.arrangeFavorites.done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, idealHeight: 640)
        #endif
    }

    private func move(_ index: Int, to offset: Int) {
        withAnimation(.smooth) { stations.move(fromOffsets: IndexSet(integer: index), toOffset: offset) }
    }
}
#endif
