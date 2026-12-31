import SwiftUI
import TVCore

#if os(macOS) || os(tvOS)

/// Search results in rows, as Music on the Mac and Spotify on Apple TV lay them out: albums and
/// playlists as rows of covers, songs as columns of a few rows, each scrolling sideways. On the
/// Mac a row's title opens all of it; on Apple TV See All, left of the first cover, does.
struct MusicTopResults: View {
    let search: MusicSearchModel
    /// Plays the results from this song.
    let play: (MusicTrack) -> Void

    var body: some View {
        let albums = search.collections.filter { $0.kind == .album }
        let playlists = search.collections.filter { $0.kind == .playlist }
        VStack(alignment: .leading, spacing: MusicBrowseMetrics.sectionSpacing) {
            if !albums.isEmpty { collections(L10n.text("Albums"), albums) }
            if !search.results.isEmpty {
                VStack(alignment: .leading, spacing: MusicBrowseMetrics.headerSpacing) {
                    #if os(macOS)
                    MusicSectionLink(title: L10n.text("Songs")) { MusicSongsPage(title: L10n.text("Songs"), tracks: search.results) }
                    #else
                    WatchNowTVHeading(title: L10n.text("Songs"), gutter: 0)
                    #endif
                    MusicSongGrid(tracks: Array(search.results.prefix(36)), play: play)
                }
            }
            if !playlists.isEmpty { collections(L10n.text("Playlists"), playlists) }
            if search.busy { ProgressView().frame(maxWidth: .infinity) }
        }
        .padding(.top, 4)
    }

    private func collections(_ title: String, _ items: [MusicCollection]) -> some View {
        VStack(alignment: .leading, spacing: MusicBrowseMetrics.headerSpacing) {
            let page = MusicCollectionsPage(title: title, collections: items, isAlbumSearch: items.first?.kind == .album)
            #if os(macOS)
            MusicSectionLink(title: title) { page }
            ScrollStrip(overlayArrows: true, arrowCenter: MusicBrowseMetrics.cover / 2) { tiles(items) }
                // The strip keeps its place by item: results ranked again as catalogs answer left it
                // scrolled to where the old first item went. A new first item starts it over.
                .id(items.first?.id)
            #else
            // The Music page's rails (`MusicBrowseShelves`), with See All left of the first cover.
            let all = Route { AnyView(page) }
            WatchNowTVRail(title: title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.width, route: all), gutter: MusicBrowseMetrics.inset) {
                ForEach(items.prefix(24)) { MusicCollectionTile(collection: $0) }
            }
            .padding(.horizontal, -MusicBrowseMetrics.inset)
            #endif
        }
    }

    private func tiles(_ items: [MusicCollection]) -> some View {
        HStack(alignment: .top, spacing: MusicBrowseMetrics.tileSpacing) {
            ForEach(items.prefix(24)) { MusicCollectionTile(collection: $0, size: MusicBrowseMetrics.cover) }
        }
    }
}

#endif

enum MusicBrowseMetrics {
    #if os(tvOS)
    static let cover = DiscoverLayout.posterWidth, tileSpacing = DiscoverLayout.spacing, sectionSpacing: CGFloat = 50, headerSpacing: CGFloat = 18
    /// The Music pages' margin: `pageContainer`'s gutter and `glassRowInsets`. Rails run out to the page's edge and
    /// take it back as their own gutter, so a row scrolls under the margin and See All has room there.
    static let inset = Layout.gutter + 40
    static let songArt: CGFloat = 72, songColumn: CGFloat = 560, songRows = 3
    #elseif os(iOS)
    static let cover: CGFloat = 148, tileSpacing: CGFloat = 14, sectionSpacing: CGFloat = 28, headerSpacing: CGFloat = 8
    #else
    static let cover: CGFloat = 164, tileSpacing: CGFloat = 18, sectionSpacing: CGFloat = 34, headerSpacing: CGFloat = 10
    static let songArt: CGFloat = 40, songRows = 3
    #endif
}

#if !os(tvOS)
/// A section's title with a chevron; it opens the whole section.
struct MusicSectionLink<Destination: View>: View {
    let title: String
    @ViewBuilder let destination: () -> Destination
    var body: some View {
        RouteLink(destination: destination) {
            HStack(spacing: 5) {
                Text(title).font(.title3.weight(.bold)).foregroundStyle(.primary)
                // The chevron sits at the trailing edge, as on Watch Now (#7911): easier for the
                // right thumb, and the whole row stays tappable.
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
    }
}
#endif

/// An album or playlist as a cover with its title and artist under it; it opens the list.
struct MusicCollectionTile: View {
    let collection: MusicCollection
    var size: CGFloat?
    /// The line under the title, when not the artist or creator: an album's year on its artist's page (#7269).
    var detail: String?
    @State private var hovering = false

    var body: some View {
        #if os(tvOS)
        // Watch Now's and Discover's card: the cover lifts and the captions move down from under it.
        RouteLink { MusicCollectionView(collection: collection) } label: {
            WatchNowTVCover(title: ContentText.display(collection.title), detail: detail ?? collection.subtitle.map { ContentText.display($0) } ?? collection.platform.name, poster: collection.artwork,
                            square: true, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
        }
        .cardButton()
        .contextMenu { MusicCollectionLikeButton(collection: collection) }
        #else
        let link = RouteLink { MusicCollectionView(collection: collection) } label: {
            VStack(alignment: .leading, spacing: 7) {
                MusicArtwork(url: collection.artwork, size: size, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(hovering ? 0.12 : 0)) }
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ContentText.display(collection.title)).font(Self.titleFont).foregroundStyle(.primary).lineLimit(1)
                    Text(detail ?? collection.subtitle ?? collection.platform.name).font(Self.subtitleFont).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: size, alignment: .leading)
            .contentShape(.rect)
        }
        link.buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
            // A right click (a long press on iPhone) likes the whole album or playlist (#720).
            .contextMenu { MusicCollectionLikeButton(collection: collection) }
        #endif
    }

    #if os(iOS)
    private static let titleFont = Font.subheadline.weight(.medium), subtitleFont = Font.caption
    #elseif os(macOS)
    private static let titleFont = Font.system(size: 12, weight: .medium), subtitleFont = Font.system(size: 11)
    #endif
}

/// The list presentation uses the same destination and like menu as each cover tile.
struct MusicCollectionListRow: View {
    let collection: MusicCollection

    var body: some View {
        RouteLink { MusicCollectionView(collection: collection) } label: {
            HStack(spacing: 12) {
                MusicArtwork(url: collection.artwork, size: 52, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                VStack(alignment: .leading, spacing: 3) {
                    Text(ContentText.display(collection.title)).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    Text(collection.subtitle ?? collection.platform.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { MusicCollectionLikeButton(collection: collection) }
    }
}

/// The Music page with nothing searched, laid out as Discover is for video: a row of covers for each
/// shelf (charts, playlists, new albums), scrolling sideways. On the Mac and iPhone a shelf's title
/// opens all of it as a grid. The shelves come from `MusicBrowseModel`, whatever catalog filled them.
struct MusicBrowseShelves: View {
    let sections: [MusicBrowseSection]
    #if !os(tvOS)
    /// On the Music page a shelf can be hidden from its heading's menu (#6866); a source's own page lists them all. Not on
    /// Apple TV, which has no Edit Layout to bring one back.
    var hides = false
    @StoredSetting(MusicBrowse.hiddenShelvesKey) private var hiddenShelves = ""
    @StoredSetting(MusicBrowse.shelfOrderKey) private var shelfOrder = ""
    @StoredSetting(MusicBrowse.shelfStyleKey) private var shelfStyle = MusicBrowse.ShelfStyle.standard
    @State private var shuffled: [String: [MusicCollection]] = [:]
    private var shown: [MusicBrowseSection] {
        let visible = hides ? MusicBrowse.shown(sections, hidden: hiddenShelves) : sections
        return hides ? MusicBrowse.ordered(visible, saved: shelfOrder) : visible
    }
    #endif

    var body: some View {
        #if os(tvOS)
        // Watch Now's rails: a heading, covers that lift, and See All waiting left of the first cover.
        VStack(alignment: .leading, spacing: 6) {
            ForEach(sections) { section in
                let all = Route { AnyView(MusicCollectionsPage(title: section.title, collections: section.collections)) }
                WatchNowTVRail(title: section.title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.width, route: all),
                               gutter: MusicBrowseMetrics.inset) {
                    ForEach(section.collections) { MusicCollectionTile(collection: $0) }
                }
            }
        }
        .padding(.horizontal, -MusicBrowseMetrics.inset)
        #else
        VStack(alignment: .leading, spacing: MusicBrowseMetrics.sectionSpacing) {
            ForEach(shown) { section in
                let items = shuffled[section.id] ?? section.collections
                VStack(alignment: .leading, spacing: MusicBrowseMetrics.headerSpacing) {
                    MusicSectionLink(title: section.title) { MusicCollectionsPage(title: section.title, collections: items) }
                        .contextMenu {
                            if hides {
                                Button { withAnimation(ContinuousMotion.rows) { hiddenShelves = MusicBrowse.hidingShelf(section, in: hiddenShelves) } } label: {
                                    Label(L10n.text("Hide"), menuIcon: "eye.slash")
                                }
                                .accessibilityIdentifier("music.shelf.hide")
                            }
                        }
                        // Before the chevron, which stays in line with the other shelves' chevrons.
                        .overlay(alignment: .trailing) {
                            if section.id == MusicBrowse.playlists && items.count > 1 { shuffleButton(section.id, items) }
                        }
                    if shelfStyle == .list {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            // The heading opens the rest.
                            ForEach(items.prefix(5)) { MusicCollectionListRow(collection: $0) }
                        }
                    } else {
                        ScrollStrip(overlayArrows: true, arrowCenter: MusicBrowseMetrics.cover / 2) { tiles(items) }
                    }
                }
            }
        }
        .onChange(of: sections) { shuffled.removeAll() }
        #endif
    }

    #if !os(tvOS)
    /// Puts the recommended playlists in another order (#5678).
    private func shuffleButton(_ id: String, _ items: [MusicCollection]) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) { shuffled[id] = items.shuffled() }
        } label: {
            Image(systemName: "shuffle").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 32, height: 32).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("Shuffle"))
        #if os(macOS)
        .help(L10n.text("Shuffle"))
        #endif
        .padding(.trailing, 22)
    }
    #endif

    private func tiles(_ items: [MusicCollection]) -> some View {
        LazyHStack(alignment: .top, spacing: MusicBrowseMetrics.tileSpacing) {
            ForEach(items) { MusicCollectionTile(collection: $0, size: MusicBrowseMetrics.cover) }
        }
    }
}

/// Every album or playlist a search found, or a whole shelf of the Music page, as a grid of covers.
struct MusicCollectionsPage: View {
    let title: String
    let collections: [MusicCollection]
    var isAlbumSearch = false
    @State private var albumOrder = MusicAlbumSearchOrder.relevance

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                #if os(macOS)
                Text(title).font(.largeTitle.weight(.bold))
                #endif
                if isAlbumSearch { MusicFilterMenus.albumOrderMenu($albumOrder) }
                let items = isAlbumSearch ? albumOrder.sorted(collections) : collections
                #if os(tvOS)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: WatchNowTVCover.width), spacing: DiscoverLayout.spacing, alignment: .top)],
                          alignment: .leading, spacing: 30) {
                    ForEach(items) { MusicCollectionTile(collection: $0) }
                }
                .focusSection()
                #else
                LazyVGrid(columns: [GridItem(.adaptive(minimum: MusicBrowseMetrics.cover, maximum: MusicBrowseMetrics.cover * 1.35), spacing: 20, alignment: .top)],
                          alignment: .leading, spacing: 24) {
                    ForEach(items) { MusicCollectionTile(collection: $0) }
                }
                #endif
            }
            .pageContainer()
        }
        .screenBackdrop()
        #if os(macOS)
        .navigationTitle(title)
        .toolbar(removing: .title)
        #else
        .screenTitle(title)
        .musicPlayerInset()
        #endif
    }
}

#if os(macOS) || os(tvOS)
/// Songs a few to a column, scrolling sideways: three columns to the width on the Mac.
private struct MusicSongGrid: View {
    let tracks: [MusicTrack]
    let play: (MusicTrack) -> Void

    var body: some View {
        let rows = MusicBrowseMetrics.songRows
        let columns = stride(from: 0, to: tracks.count, by: rows).map { Array(tracks[$0..<min($0 + rows, tracks.count)]) }
        #if os(macOS)
        ScrollStrip(overlayArrows: true) {
            HStack(alignment: .top, spacing: 26) {
                ForEach(columns.indices, id: \.self) { column in
                    self.column(columns[column]).containerRelativeFrame(.horizontal, count: 3, spacing: 26)
                }
            }
        }
        #else
        ChipRow {
            HStack(alignment: .top, spacing: 40) {
                ForEach(columns.indices, id: \.self) { column in
                    self.column(columns[column]).frame(width: MusicBrowseMetrics.songColumn)
                }
            }
        }
        .tvFocusSection()
        #endif
    }

    private func column(_ tracks: [MusicTrack]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.offset) { row, track in
                MusicSongCell(track: track, divider: row < tracks.count - 1) { play(track) }
            }
        }
    }
}

/// A song in the grid: cover, title and artist; on the Mac its menu too, on Apple TV a long press.
private struct MusicSongCell: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.musicAlbumOnScreen) private var albumOnScreen
    let track: MusicTrack
    var divider = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let current = store.music.track?.id == track.id
        #if os(tvOS)
        Button(action: action) {
            HStack(spacing: 18) {
                artwork
                    .overlay { if current { MusicPlayingBadge(current: true) } }
                labels(current: current, title: 26, artist: 21)
            }
            .padding(.vertical, 6)
        }
        .glassRow()
        .contextMenu {
            FavoriteMenuButton(item: .music(track), name: track.title)
            Divider()
            Button { store.music.playNext([track]) } label: { Label(L10n.text("Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { store.music.addToUpNext([track]) } label: { Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward") }
            MusicPlaylistMenu(tracks: [track])
            MusicArtistMenu(track: track)
            MusicAlbumMenu(track: track)
            MusicVideoMenuItem(track: track)
            MusicSongFindMenuItems(track: track)
            Divider()
            MusicDownloadMenuItems(tracks: [track])
        }
        #else
        HStack(spacing: 10) {
            // A cover that opens the album says nothing of playing on hover.
            artwork
                .overlay { if current || hovering && !opensAlbum { MusicPlayingBadge(current: current) } }
            labels(current: current, title: 12.5, artist: 11.5)
            MusicRowHeart(track: track, revealed: hovering)
            MusicTrackMenu(tracks: [track])
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { if divider { Divider().padding(.leading, 50) } }
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
        #if os(macOS)
        .accessibilityActions {
            if let openRoute, MusicAlbumLookup.hasAlbumID(track),
               albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
                Button(L10n.text("Go to Album")) { openRoute(MusicAlbumMenu.route(for: track)) }
            }
        }
        #endif
        #endif
    }

    private var opensAlbum: Bool {
        #if os(macOS)
        openRoute != nil && MusicAlbumLookup.hasAlbumID(track) && albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize)
        #else
        false
        #endif
    }
    @ViewBuilder private var artwork: some View {
        #if os(macOS)
        if let openRoute, MusicAlbumLookup.hasAlbumID(track),
           albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
            MusicAlbumCoverButton(track: track, size: MusicBrowseMetrics.songArt, openRoute: openRoute)
        } else {
            MusicArtwork(url: track.artwork, size: MusicBrowseMetrics.songArt)
        }
        #else
        MusicArtwork(url: track.artwork, size: MusicBrowseMetrics.songArt)
        #endif
    }

    private func labels(current: Bool, title: CGFloat, artist: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.displayTitle).font(.system(size: title, weight: .medium)).lineLimit(1)
                .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
            Text(track.displayArtistLine).font(.system(size: artist)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Over a cover: bars while its song plays, a play symbol on hover.
private struct MusicPlayingBadge: View {
    let current: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.black.opacity(0.42))
            if current {
                PlayingWaveform(size: 13, weight: .bold, color: .white).fixedSize()
            } else {
                Image(systemName: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

#if os(macOS)
/// A song's "…": play it next, or after everything queued.
struct MusicTrackMenu: View {
    @Environment(Store.self) private var store
    let tracks: [MusicTrack]
    var body: some View {
        Menu {
            if tracks.count == 1, let track = tracks.first {
                FavoriteMenuButton(item: .music(track), name: track.title)
                Divider()
            }
            Button { store.music.playNext(tracks) } label: { Label(L10n.text("Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { store.music.addToUpNext(tracks) } label: { Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward") }
            MusicPlaylistMenu(tracks: tracks)
            if tracks.count == 1, let track = tracks.first {
                MusicArtistMenu(track: track)
                MusicAlbumMenu(track: track)
                MusicVideoMenuItem(track: track)
                MusicSongFindMenuItems(track: track)
            }
            Divider()
            MusicDownloadMenuItems(tracks: tracks)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 26, height: 26).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.text("More"))
    }
}

/// Songs as a table: cover and title, artist, album and length, as Music lists them. An album's
/// own list numbers the songs instead and leaves out what every row would repeat.
struct MusicSongTable: View {
    let tracks: [MusicTrack]
    var numbered = false
    /// The page's edit mode (#2022, #4486): while it is on, a click picks a song.
    var picker: MusicSongPicker?
    let play: (Int) -> Void
    @State private var width: CGFloat = 800

    var body: some View {
        let artist = max(110, width * 0.2), album = max(120, width * 0.24)
        LazyVStack(spacing: 0) {
            if !numbered {
                HStack(spacing: 12) {
                    Text(L10n.text("Song")).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 48)
                    Text(L10n.text("Artist")).frame(width: artist, alignment: .leading)
                    Text(L10n.text("Album")).frame(width: album, alignment: .leading)
                    Color.clear.frame(width: 26, height: 1)
                    Text(L10n.text("Time")).frame(width: 44, alignment: .trailing)
                    Color.clear.frame(width: 26, height: 1)
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.bottom, 6)
                .overlay(alignment: .bottom) { Divider() }
            }
            ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                MusicSongTableRow(index: index, track: track, numbered: numbered, artist: artist, album: album,
                                  picker: picker) { play(index) }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct MusicSongTableRow: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.musicAlbumOnScreen) private var albumOnScreen
    let index: Int
    let track: MusicTrack
    let numbered: Bool
    let artist: CGFloat
    let album: CGFloat
    let picker: MusicSongPicker?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let current = store.music.track?.id == track.id
        let picking = picker?.active == true
        let picked = picking && picker?.contains(track) == true
        HStack(spacing: 12) {
            if picking { MusicPickMark(on: picked) }
            if numbered {
                Group {
                    if current { MusicActivityMark() }
                    else if hovering { Image(systemName: "play.fill").font(.system(size: 11)) }
                    else { Text("\(index + 1)").monospacedDigit() }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
            } else {
                Group {
                    #if os(macOS)
                    if !picking, let openRoute, MusicAlbumLookup.hasAlbumID(track),
                       albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
                        MusicAlbumCoverButton(track: track, size: 36, openRoute: openRoute)
                    } else {
                        MusicArtwork(url: track.artwork, size: 36)
                    }
                    #else
                    MusicArtwork(url: track.artwork, size: 36)
                    #endif
                }
                .overlay { if current || hovering && !(opensAlbum && !picking) { MusicPlayingBadge(current: current) } }
            }
            HStack(spacing: 6) {
                Text(track.displayTitle).lineLimit(1)
                    .fontWeight(current ? .semibold : .regular)
                    .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                ForEach(track.tags.sorted(), id: \.self) { Pill(text: $0.name) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !numbered {
                // The artist and the album open their pages, as in Music's own tables; a click beside them plays.
                Group {
                    MusicTrackLink(.artist, track: picking ? nil : track, inList: true) { Text(track.displayArtistLine).lineLimit(1) }
                        .frame(width: artist, alignment: .leading)
                    MusicTrackLink(.album, track: picking ? nil : track, inList: true) { Text(track.displayAlbum ?? "").lineLimit(1) }
                        .frame(width: album, alignment: .leading)
                }
                .foregroundStyle(.secondary)
            }
            // Liked songs keep a rose heart; the others show one on hover (#3182).
            MusicRowHeart(track: track, revealed: hovering && !picking).frame(width: 26).opacity(picking ? 0 : 1).disabled(picking)
            Text(track.duration.map(MusicTime.text) ?? "").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            MusicTrackMenu(tracks: [track]).opacity(picking ? 0 : 1).disabled(picking)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).padding(.vertical, numbered ? 9 : 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(picked ? AnyShapeStyle(Brand.accent.opacity(0.14)) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.05 : 0))))
        .overlay(alignment: .bottom) { Divider().padding(.leading, numbered ? 46 : 58) }
        .contentShape(.rect)
        .onTapGesture { tap(picking) }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current || picked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { tap(picking) }
        #if os(macOS)
        .accessibilityActions {
            if !picking, let openRoute, MusicAlbumLookup.hasAlbumID(track),
               albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
                Button(L10n.text("Go to Album")) { openRoute(MusicAlbumMenu.route(for: track)) }
            }
        }
        #endif
    }

    private var opensAlbum: Bool {
        #if os(macOS)
        openRoute != nil && MusicAlbumLookup.hasAlbumID(track) && albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize)
        #else
        false
        #endif
    }

    private func tap(_ picking: Bool) {
        if picking, let picker { picker.toggle(track) } else { action() }
    }
}

/// Every song a search found, as a table. Select picks several to add to a playlist at once (#4486).
struct MusicSongsPage: View {
    @Environment(Store.self) private var store
    let title: String
    let tracks: [MusicTrack]
    @State private var picker = MusicSongPicker(.list)
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.largeTitle.weight(.bold))
                    Spacer()
                    if !picker.active, !tracks.isEmpty {
                        Button(L10n.text("Select")) { withAnimation(.smooth(duration: 0.2)) { picker.begin() } }
                            .accessibilityIdentifier("music.select")
                    }
                }
                MusicSongTable(tracks: tracks, picker: picker) { store.music.play(MusicQueue(tracks: tracks, start: $0)) }
            }
            .pageContainer()
        }
        .screenBackdrop()
        .navigationTitle(title)
        .toolbar(removing: .title)
        .musicPickerBar(picker, tracks: tracks)
    }
}

/// An album's or playlist's head: the cover large, the title, who made it, what it is, then Shuffle,
/// Play and Add to Up Next.
struct MusicCollectionHeader: View {
    @Environment(Store.self) private var store
    let collection: MusicCollection
    let tracks: [MusicTrack]
    /// Apple Music's cover of the album, when its catalog has it (`MusicLargeArtwork`).
    var apple: String?
    /// The page's edit mode, which Select starts (#4486).
    var picker: MusicSongPicker?

    var body: some View {
        HStack(alignment: .bottom, spacing: 28) {
            MusicLargeArtwork(url: collection.artwork, lookup: .album(apple), size: 236,
                              symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                .coverLanding(cornerRadius: 236 * 0.12)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(ContentText.display(collection.title)).font(.system(size: 26, weight: .bold)).lineLimit(2)
                if let subtitle = collection.subtitle {
                    Text(ContentText.display(subtitle)).font(.system(size: 22)).lineLimit(1)
                        .foregroundStyle(collection.kind == .album ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
                }
                Text(details).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
                Spacer(minLength: 18)
                HStack(spacing: 10) {
                    Button { store.music.play(MusicQueue.shuffled(tracks, collection: collection)) } label: {
                        Image(systemName: "shuffle").frame(width: 34, height: 34)
                    }
                    .buttonStyle(MusicHeaderButtonStyle()).help(L10n.text("Shuffle")).accessibilityLabel(L10n.text("Shuffle"))
                    Button { store.music.play(MusicQueue(tracks: tracks, collection: collection)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill").frame(width: 92, height: 34)
                    }
                    .buttonStyle(MusicHeaderButtonStyle())
                    Button { store.music.addToUpNext(tracks) } label: {
                        Image(systemName: "plus").frame(width: 34, height: 34)
                    }
                    .buttonStyle(MusicHeaderButtonStyle()).help(L10n.text("Add to Up Next")).accessibilityLabel(L10n.text("Add to Up Next"))
                    .disabled(store.music.isUpNextTail(tracks))
                    MusicDownloadButton(tracks: tracks, collection: collection, side: 34).buttonStyle(MusicHeaderButtonStyle())
                    MusicCollectionLikeButton(collection: collection, iconOnly: true, side: 34).buttonStyle(MusicHeaderButtonStyle())
                        .help(L10n.text(store.favorites.contains(collection) ? "Unlike" : "Like"))
                    if let picker, !picker.active {
                        Button { withAnimation(.smooth(duration: 0.2)) { picker.begin() } } label: {
                            Image(systemName: "checkmark.circle").frame(width: 34, height: 34)
                        }
                        .buttonStyle(MusicHeaderButtonStyle()).help(L10n.text("Select")).accessibilityLabel(L10n.text("Select"))
                        .accessibilityIdentifier("music.select")
                    }
                }
                .disabled(tracks.isEmpty)
            }
            .frame(height: 236, alignment: .topLeading)
            .padding(.vertical, 6)
        }
    }

    private var details: String {
        [L10n.text(collection.kind == .album ? "Album" : "Playlist"), collection.year,
         collection.trackCount.map { MusicCount.songs($0) }, collection.platform.name]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct MusicHeaderButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Brand.accent)
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.07), in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.45)
    }
}
#endif
#endif
