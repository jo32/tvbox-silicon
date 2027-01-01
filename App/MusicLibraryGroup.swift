import SwiftUI
import TVCore

/// The listener's choice for the My Library group; `.unset` until they fold or open it themselves, so the first-run
/// default (`startsOpen`) still applies. Stored as a string.
enum MusicLibraryFold: String {
    case unset, expanded, collapsed
}

/// One place on the Music page that holds the listener's own music: liked songs, albums and artists, playlists,
/// podcasts, music videos, cached songs, their servers and local folder.
struct MusicLibraryItem: Identifiable {
    enum Kind: Hashable {
        case recent, liked, collections, artists, playlists, podcasts, radio, audiobooks, videos, cached, server(String), local

        /// The Kubai still each one leads with, by its SF Symbol (`KubaiSymbols`), on the chips and tiles alike.
        var symbol: String {
            switch self {
            case .recent: "clock.arrow.circlepath"
            case .liked: "heart.fill"
            case .collections: "square.stack.fill"
            case .artists: "music.mic"
            case .playlists: "music.note.list"
            case .podcasts: "dot.radiowaves.left.and.right"
            case .radio: "antenna.radiowaves.left.and.right"
            case .audiobooks: "headphones"
            case .videos: "play.rectangle.fill"
            case .cached: "arrow.down.circle.fill"
            case .server: "server.rack"
            case .local: "folder.fill"
            }
        }

        /// Picks each one's own colour from `KubaiSymbols.tinted`, so the eight read apart at a glance.
        var tint: Color {
            switch self {
            case .recent: .indigo
            case .liked: .red
            case .collections: .orange
            case .artists: .teal
            case .playlists: .cyan
            case .podcasts: .red
            case .radio: .orange
            case .audiobooks: .purple
            case .videos: .pink
            case .cached: .green
            case .server, .local: .blue
            }
        }

        /// The identifiers the rows had before they were grouped, kept for UI tests.
        var identifier: String {
            switch self {
            case .recent: "music.recentlyPlayed"
            case .liked: "music.liked"
            case .collections: "music.likedCollections"
            case .artists: "music.likedArtists"
            case .playlists: "music.playlists"
            case .podcasts: "music.podcasts"
            case .radio: "music.radio"
            case .audiobooks: "music.audiobooks"
            case .videos: "music.videos"
            case .cached: "music.cached"
            case .server(let id): "music.server.\(id)"
            case .local: "music.local"
            }
        }

        @MainActor @ViewBuilder var destination: some View {
            switch self {
            case .recent: MusicRecentlyPlayedView()
            case .liked: MusicLikedView()
            case .collections: MusicLikedCollectionsView()
            case .artists: MusicLikedArtistsView()
            case .playlists: MusicPlaylistsView()
            case .podcasts: PodcastsView()
            case .radio: RadioView()
            case .audiobooks: NovelShelfView(onlyAudio: true)
            case .videos: MusicVideosView()
            case .cached: MusicDownloadsView()
            case .server(let id): MusicServerView(serverID: id)
            #if os(tvOS)
            case .local: EmptyView()
            #else
            case .local: MusicLocalView()
            #endif
            }
        }
    }

    let kind: Kind
    /// The page's own name, on its tile.
    let title: String
    /// The short name on its chip while the group is folded.
    let short: String
    /// How much it holds; nil where there is nothing to count (a server, a folder being indexed).
    let count: Int?
    /// A second line on the tile where the count alone says too little.
    var detail: String? = nil
    var id: Kind { kind }

    /// On the folded summary only once it holds something, except Playlists (#9670): reaching your own playlists is
    /// important enough to keep one tap away even when folded with none yet. Servers and the local folder exist only
    /// once set up, so they always show too.
    var inSummary: Bool {
        switch kind {
        case .playlists, .server, .local: true
        default: (count ?? 0) > 0
        }
    }

    /// What the listener has now, in the order the rows had.
    @MainActor static func current(_ store: Store) -> [MusicLibraryItem] {
        let own = MusicOwnModel.shared
        let downloads = MusicDownloadLibrary.shared
        var items: [MusicLibraryItem] = []
        // Recently Played at the top of My Library (#6865): its shelf sits under every browse shelf, so
        // finding what played last meant scrolling the whole page. The shelf itself stays where it was.
        let recent = store.music.library.history.count
        if recent > 0 {
            items.append(.init(kind: .recent, title: L10n.text("Recently Played"), short: L10n.text("Recent"), count: recent))
        }
        let liked = store.favorites.musicTracks.count
        if liked > 0 { items.append(.init(kind: .liked, title: MusicLikedView.title, short: L10n.text("Liked"), count: liked)) }
        let collections = store.favorites.musicCollections.count
        if collections > 0 {
            items.append(.init(kind: .collections, title: MusicLikedCollectionsView.title, short: L10n.text("Albums & Playlists"), count: collections))
        }
        let artists = store.favorites.musicArtists.count
        if artists > 0 { items.append(.init(kind: .artists, title: MusicLikedArtistsView.title, short: L10n.text("Artists"), count: artists)) }
        // Always, even with none yet: the ways to make the first playlist (#7711) and to find the first show (#7406).
        // No "0" on its folded chip when there are no playlists (#9670).
        let playlists = store.playlists.playlists.count
        items.append(.init(kind: .playlists, title: MusicPlaylistsView.title, short: L10n.text("Playlists"),
                           count: playlists > 0 ? playlists : nil))
        let shows = store.podcasts.shows.count
        items.append(.init(kind: .podcasts, title: PodcastsView.title, short: PodcastsView.title, count: shows,
                           detail: shows == 0 ? L10n.text("Find shows and subscribe") : nil))
        // Radio stations and playlists the listener added (#9083); always, so the first can be added.
        let stations = RadioStations.shared.all.count
        items.append(.init(kind: .radio, title: L10n.text("Radio"), short: L10n.text("Radio"), count: stations,
                           detail: stations == 0 ? L10n.text("Add stations and radio playlists") : nil))
        // The audiobooks on the bookshelf (#8044), once there are any or a source to find them in (#10045).
        let audiobooks = NovelLibrary.shown(NovelStore.shared.shelf).filter(\.book.isAudio).count
        if store.hasAudiobooksPage {
            items.append(.init(kind: .audiobooks, title: L10n.text("Audiobooks"), short: L10n.text("Audiobooks"), count: audiobooks > 0 ? audiobooks : nil))
        }
        // Always as well (#7952): the MVs of the songs the listener knows. Nothing to count, so a tile only, no chip.
        items.append(.init(kind: .videos, title: MusicVideosView.title, short: MusicVideosView.title, count: nil))
        if !downloads.items.isEmpty {
            let running = downloads.pending.filter { $0.status != .failed }.count
            items.append(.init(kind: .cached, title: MusicDownloadsView.title, short: L10n.text("Cached"), count: downloads.completed.count,
                               detail: running > 0 ? L10n.text("%lld caching", running) : (downloads.size > 0 ? DownloadFormat.size(downloads.size) : nil)))
        }
        // The listener's own servers and folders, once set up in Music Settings (#4817, #4860).
        for server in own.servers {
            items.append(.init(kind: .server(server.id), title: server.displayName, short: server.displayName, count: nil, detail: server.summary))
        }
        #if !os(tvOS)
        if own.showsLocal {
            items.append(.init(kind: .local, title: MusicLocalView.title, short: MusicLocalView.title, count: own.scan == nil ? own.localSongs : nil,
                               detail: own.scan.map { L10n.text("Indexing… %lld songs found", $0.found) }))
        }
        #endif
        return items
    }

    /// The same places in the listener's own order (#10917).
    @MainActor static func current(_ store: Store, order: String) -> [MusicLibraryItem] {
        MusicLibraryOrder.arrange(current(store), saved: order) { $0.kind.identifier }
    }
}

#if os(tvOS)
/// Apple TV's My Library: the iPhone's tiles in one row under the heading, so the places are a swipe apart rather than
/// a stack of full-width rows to scroll down through (owner, 12-22).
struct MusicLibraryShelf: View {
    let items: [MusicLibraryItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeader(title: L10n.text("My Library"))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 32) {
                    ForEach(items) { MusicLibraryTVTile(item: $0) }
                }
                .padding(.vertical, 24)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

/// One place as a tile: the Kubai icon with the count across from it, the name and a second line under them.
private struct MusicLibraryTVTile: View {
    let item: MusicLibraryItem

    var body: some View {
        RouteLink { item.kind.destination } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    // The TV's rows lead with a white symbol on its colour (Settings' Kubai tiles are not on tvOS).
                Image(systemName: item.kind.symbol).font(.system(size: 28, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 60, height: 60)
                    .background(item.kind.tint.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityHidden(true)
                    Spacer(minLength: 12)
                    if let count = item.count, count > 0 {
                        Text(count, format: .number).font(.system(size: 44, weight: .bold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
                Spacer(minLength: 12)
                Text(item.title).font(.system(size: 28, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(item.detail ?? " ").font(.system(size: 22)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(24)
            .frame(width: 330, height: 200, alignment: .topLeading)
        }
        .buttonStyle(MusicLibraryTVTileStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(item.kind.identifier)
    }
}

/// Quiet glass that lifts and brightens when focused, as the Discover page's cards do.
private struct MusicLibraryTVTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Tile(configuration: configuration) }
    private struct Tile: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
            configuration.label
                .foregroundStyle(.primary)
                .glassSurface(focused ? .regular.tint(.white.opacity(0.2)).interactive() : .regular.interactive(), in: shape)
                .scaleEffect(configuration.isPressed ? 0.98 : focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 14)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}
#else
/// The Music page's library behind one heading (#7951), so the page opens on music rather than a stack of rows. Folded,
/// it is the heading over one line of chips, each a quiet Kubai icon, a short name and a count that opens its page;
/// opened, the chips give way to a grid of tiles, one per place, as Reminders lists its own. Open until the listener has
/// a playlist, so the way to make the first one is not folded away (#7711); once they fold or open it themselves, that is
/// remembered on the device.
struct MusicLibraryGroup: View {
    let items: [MusicLibraryItem]
    let startsOpen: Bool
    // One preference for the device, not per profile. `@StoredSetting` rather than `@AppStorage`: on iOS 17 `@AppStorage`
    // does not redraw a dotted key's content closure (see StoredSetting).
    @StoredSetting("music.library.expanded") private var storedFold = MusicLibraryFold.unset
    /// The tap's answer at once, so the fold animates in the tap's own transaction; the stored value follows.
    @State private var opened: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool {
        if let opened { return opened }
        switch storedFold {
        case .expanded: return true
        case .collapsed: return false
        case .unset: return startsOpen
        }
    }

    var body: some View {
        let summary = items.filter(\.inSummary)
        let expanded = expanded
        VStack(alignment: .leading, spacing: 0) {
            header(expanded)
            // Chips and tiles share one spot, so folding is a cross-fade while the height springs between them, and the
            // tiles come in one after another. The grid stays in the hierarchy (empty while folded) so each tile gets its
            // own insertion transition rather than the grid's.
            ZStack(alignment: .topLeading) {
                if !expanded && !summary.isEmpty {
                    ScrollStrip {
                        HStack(spacing: Metrics.chipSpacing) {
                            ForEach(summary) { MusicLibraryChip(item: $0) }
                        }
                        .padding(.vertical, 2)
                    }
                    .padding(.top, MusicBrowseMetrics.headerSpacing)
                    .transition(chipTransition)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.tileWidth), spacing: Metrics.tileSpacing)],
                          alignment: .leading, spacing: Metrics.tileSpacing) {
                    ForEach(expanded ? Array(items.enumerated()) : [], id: \.element.id) { index, item in
                        MusicLibraryTile(item: item).transition(tileTransition(index))
                    }
                }
                .padding(.top, expanded ? MusicBrowseMetrics.headerSpacing + 2 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, MusicBrowseMetrics.sectionSpacing)
    }

    private func header(_ expanded: Bool) -> some View {
        Button { toggle(expanded) } label: {
            // The shelves' own heading (MusicSectionLink): the same type, and the chevron at the trailing edge, turned down
            // here since it folds rather than opens a page.
            HStack(spacing: 5) {
                Text(L10n.text("My Library")).font(.title3.weight(.bold)).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? -180 : 0))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(expanded ? L10n.text("Expanded") : L10n.text("Collapsed"))
        .accessibilityIdentifier("music.library.toggle")
    }

    private func toggle(_ expanded: Bool) {
        let next = !expanded
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.44, dampingFraction: 0.86)) { opened = next }
        storedFold = next ? .expanded : .collapsed
    }

    private var chipTransition: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.22).delay(reduceMotion ? 0 : 0.1)),
                    removal: .opacity.animation(.easeOut(duration: 0.12)))
    }

    private func tileTransition(_ index: Int) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)).combined(with: .offset(y: -10))
                .animation(.spring(response: 0.42, dampingFraction: 0.8).delay(0.035 * Double(index))),
            removal: .opacity.animation(.easeOut(duration: 0.14)))
    }

    fileprivate enum Metrics {
        #if os(macOS)
        static let tileWidth: CGFloat = 190, tileHeight: CGFloat = 92, tileSpacing: CGFloat = 12
        #else
        static let tileWidth: CGFloat = 150, tileHeight: CGFloat = 88, tileSpacing: CGFloat = 10
        #endif
        static let tileIcon: CGFloat = 30, chipIcon: CGFloat = 20, chipSpacing: CGFloat = 8, corner: CGFloat = 16
    }
}

/// A folded group's chip: the place's Kubai icon, short name and count on a quiet grey capsule; it opens the place.
private struct MusicLibraryChip: View {
    let item: MusicLibraryItem

    var body: some View {
        RouteLink { item.kind.destination } label: {
            HStack(spacing: 6) {
                SettingsIcon(symbol: item.kind.symbol, tint: item.kind.tint, size: MusicLibraryGroup.Metrics.chipIcon)
                Text(item.short).foregroundStyle(.secondary)
                if let count = item.count {
                    Text(count, format: .number).fontWeight(.semibold).monospacedDigit().foregroundStyle(.primary)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
            .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 6)
            .background(.fill.tertiary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(LiftButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.count.map { "\($0)" } ?? (item.detail ?? ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(item.kind.identifier + ".chip")
    }
}

/// An opened group's tile: the Kubai icon with the count across from it, the place's name under them.
private struct MusicLibraryTile: View {
    let item: MusicLibraryItem
    private typealias Metrics = MusicLibraryGroup.Metrics
    /// Taller with larger text, whose second line ran out of the tile (#10319).
    @ScaledMetric(relativeTo: .subheadline) private var textScale: CGFloat = 1
    private var height: CGFloat { Metrics.tileHeight * max(1, textScale) }

    var body: some View {
        RouteLink { item.kind.destination } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .top) {
                    SettingsIcon(symbol: item.kind.symbol, tint: item.kind.tint, size: Metrics.tileIcon)
                    Spacer(minLength: 6)
                    if let count = item.count, count > 0 {
                        Text(count, format: .number).font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(.primary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                Spacer(minLength: 0)
                Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
                // Keep the names level even when only Podcasts has a second line (#9670).
                Text(item.detail ?? " ").font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityHidden(item.detail == nil)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous))
        }
        .buttonStyle(LiftButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(item.kind.identifier)
    }
}
#endif
