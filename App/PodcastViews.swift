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

/// The subscriptions, their newest episodes, and finding shows: a search of Apple's podcast directory, or a feed link
/// (an Apple Podcasts link finds its feed).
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

    static var title: String { L10n.text("Podcasts") }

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
                if typed.isEmpty {
                    home(library)
                } else {
                    search(library)
                }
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
        .catalogSearchable(text: $query, prompt: L10n.text("Search podcasts, or paste a feed link"))
        .onSearchSubmit { runSearch(immediately: true) }
        #if !os(tvOS)
        // On Apple TV the results wait for the search button: rows replaced under the keyboard take its focus.
        .onChange(of: query) { _, _ in runSearch(immediately: false) }
        #endif
        .navigationDestination(item: $opened) { PodcastShowView(feed: $0, hint: openedHint?.feed == $0 ? openedHint : nil) }
        .refreshable { await library.refreshAll(force: true) }
        .task {
            await library.reloadRecent()
            await library.refreshAll()
        }
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }

    // MARK: Subscriptions

    @ViewBuilder private func home(_ library: PodcastLibrary) -> some View {
        let fresh = library.recent.filter { library.state(of: $0) != .played }
        if !fresh.isEmpty {
            SectionHeader(title: L10n.text("New Episodes")).padding(.bottom, 8).tvFocusSection()
            ForEach(fresh.prefix(5)) { episode in
                PodcastEpisodeRow(episode: episode, showsCover: true, queue: Array(fresh.prefix(50)))
            }
            if fresh.count > 5 {
                RouteLink { PodcastNewEpisodesView() } label: {
                    HStack(spacing: MusicLayout.gap) {
                        #if os(tvOS)
                        PodcastTVTile(symbol: "sparkles", tint: .purple)
                        #else
                        SettingsIcon(symbol: "sparkles", tint: .purple)
                        #endif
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
                .contextMenu {
                    Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { try? await library.refresh(show.feed) } }
                    Divider()
                    Button(L10n.text("Unsubscribe"), menuIcon: "minus.circle", role: .destructive) { library.unsubscribe(show.feed) }
                }
            }
        }
    }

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

/// One show: its cover and description, Subscribe, and its episodes newest first. A show not subscribed to is fetched
/// for the page only.
struct PodcastShowView: View {
    let feed: URL
    /// What the directory said of it, shown while the feed loads.
    var hint: PodcastDirectory.Result?
    @Environment(Store.self) private var store
    @State private var preview: PodcastShow?
    @State private var previewEpisodes: [PodcastEpisode] = []
    @State private var loading = false
    @State private var error: String?
    @State private var expanded = false

    private var library: PodcastLibrary { store.podcasts }
    private var show: PodcastShow? { library.show(feed) ?? preview }
    private var episodes: [PodcastEpisode] { library.episodes[feed.absoluteString] ?? previewEpisodes }
    private var title: String { show?.title ?? hint?.title ?? "" }

    var body: some View {
        let episodes = episodes
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                header(episodes).padding(.bottom, 20)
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
                ForEach(episodes) { episode in
                    PodcastEpisodeRow(episode: episode, queue: episodes, preview: show)
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .refreshable { await load(force: true) }
        .task(id: feed) { await load(force: false) }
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

    @ViewBuilder private func header(_ episodes: [PodcastEpisode]) -> some View {
        let subscribed = library.isSubscribed(feed)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: MusicLayout.gap + 4) {
                MusicArtwork(url: show?.image ?? hint?.artwork, size: MusicLayout.header, symbol: "dot.radiowaves.left.and.right")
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
                if subscribed {
                    Button(L10n.text("Subscribed"), menuIcon: "checkmark.circle") { library.unsubscribe(feed) }
                        .controlButton()
                        .accessibilityHint(L10n.text("Unsubscribe"))
                } else {
                    Button(L10n.text("Subscribe"), menuIcon: "plus") {
                        if let show { library.subscribe(show, episodes: episodes) }
                    }
                    .controlButton(prominent: true)
                    .disabled(show == nil)
                }
                if let next = episodes.first(where: { library.state(of: $0) != .played }) ?? episodes.first {
                    Button(L10n.text(library.state(of: next) == .unplayed || library.state(of: next) == .played ? "Play Latest" : "Resume"),
                           menuIcon: "play.fill") {
                        PodcastPlayer.play(next, in: [next], store: store, show: show)
                    }
                    .controlButton()
                }
                if subscribed {
                    Menu {
                        Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { await load(force: true) } }
                        Button(L10n.text("Mark All as Played"), menuIcon: "text.badge.checkmark") { library.setPlayed(true, episodes) }
                            .disabled(episodes.isEmpty)
                        Divider()
                        Button(L10n.text("Unsubscribe"), menuIcon: "minus.circle", role: .destructive) { library.unsubscribe(feed) }
                    } label: {
                        Image(systemName: "ellipsis").frame(minHeight: 20)
                    }
                    .controlButton()
                    .accessibilityLabel(L10n.text("More"))
                }
            }
            .fixedSize()
            .tvFocusSection()
            if let summary = show?.summary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(expanded ? nil : 3)
                    Button(L10n.text(expanded ? "Show Less" : "More")) { withAnimation(.smooth(duration: 0.25)) { expanded.toggle() } }
                        .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
                }
            }
        }
    }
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

    static func track(for episode: PodcastEpisode, store: Store, preview: PodcastShow? = nil) -> MusicTrack {
        let show = store.podcasts.show(episode.feed) ?? preview
        return episode.track(show: show?.title ?? "", cover: show?.image)
    }
}

/// An episode: its date, title, notes and how far it was heard. Tapping plays it (from its place); its menu queues it
/// or marks it played.
struct PodcastEpisodeRow: View {
    @Environment(Store.self) private var store
    let episode: PodcastEpisode
    /// In lists of several shows: the show's cover and name.
    var showsCover = false
    /// The list it is in: what plays after it.
    let queue: [PodcastEpisode]
    /// The show of a page not subscribed to, for its name and cover.
    var preview: PodcastShow?

    var body: some View {
        let library = store.podcasts
        let state = library.state(of: episode)
        let current = store.music.track?.source?.podcastKey == episode.id
        Button { PodcastPlayer.play(episode, in: queue, store: store, show: preview) } label: {
            HStack(alignment: .top, spacing: MusicLayout.gap) {
                if showsCover {
                    MusicArtwork(url: episode.image ?? library.show(episode.feed)?.image, size: MusicLayout.art,
                                 symbol: "dot.radiowaves.left.and.right")
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if state == .unplayed {
                            Circle().fill(Brand.accent).frame(width: 7, height: 7).accessibilityLabel(L10n.text("Unplayed"))
                        }
                        Text(meta(library)).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(episode.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                        .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : state == .played ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    if let summary = episode.summary {
                        Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    status(state)
                }
                Spacer(minLength: 8)
                if current { MusicActivityMark() }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .glassRow()
        .contextMenu {
            Button(L10n.text("Play"), menuIcon: "play.fill") { PodcastPlayer.play(episode, in: [episode], store: store, show: preview) }
            Button { store.music.playNext([PodcastPlayer.track(for: episode, store: store, preview: preview)]) } label: {
                Label(L10n.text("Play Next"), menuIcon: "text.line.first.and.arrowtriangle.forward")
            }
            if state == .played {
                Button(L10n.text("Mark as Unplayed"), menuIcon: "circle") { library.setPlayed(false, [episode]) }
            } else {
                Button(L10n.text("Mark as Played"), menuIcon: "checkmark.circle") { library.setPlayed(true, [episode]) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func meta(_ library: PodcastLibrary) -> String {
        let show = showsCover ? library.show(episode.feed)?.title : nil
        return [episode.published.map(PodcastText.date), show].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func status(_ state: PodcastEpisodeState) -> some View {
        switch state {
        case .played:
            Label(L10n.text("Played"), menuIcon: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
        case .inProgress(let remaining, let fraction):
            HStack(spacing: 8) {
                ProgressView(value: fraction).tint(Brand.accent).frame(width: 60)
                if let remaining {
                    Text(L10n.text("%@ left", PodcastText.length(remaining))).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        case .unplayed:
            if let duration = episode.duration {
                Text(PodcastText.length(duration)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}
