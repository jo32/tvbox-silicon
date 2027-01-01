import SwiftUI
import TVCore

/// Songs saved for listening without a connection, and those still on their way. Apple TV keeps them
/// in Caches, as it does episodes, and tvOS may clear them when it runs low on space.
struct MusicDownloadsView: View {
    @Environment(Store.self) private var store
    /// Inside the Downloads page, which has its own title.
    var embedded = false
    @State private var confirmsDeleteAll = false
    @State private var confirmsDeduplicate = false
    /// Several saved songs at once (#2022): deleted, added to a playlist, queued or liked together.
    @State private var picker = MusicSongPicker(.downloads)
    /// Finding one song among many cached (#10257), and the order they stand in (#10256).
    @State private var query = ""
    @StoredSetting("music.downloads.sort") private var sort = MusicDownloadSort.recentlySaved
    private var library: MusicDownloadLibrary { .shared }

    /// The saved songs in the chosen order, narrowed by the search field.
    private var saved: [MusicDownload] { sort.applied(to: library.completed, query: query) }
    private var duplicateCount: Int { library.duplicateIDs.count }

    var body: some View {
        let tracks = saved.map(\.track)
        let page = list(tracks)
            .screenBackdrop()
            .musicPlayerInset()
            #if os(tvOS)
            .onPlayPauseCommand { store.music.toggle() }
            #endif
            .task { library.forgetMissing() }
            #if os(macOS)
            // Files may have been deleted or moved in Finder while the app was in the background.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in library.forgetMissing() }
            #endif
            .confirmationDialog(L10n.text("Delete all cached songs?"), isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
                Button(L10n.text("Delete Cached Items"), role: .destructive) { library.remove(library.items.map(\.id)) }
            }
            .confirmationDialog(
                duplicateCount == 1 ? L10n.text("Remove 1 duplicate cached song?") : L10n.text("Remove %lld duplicate cached songs?", Int64(duplicateCount)),
                isPresented: $confirmsDeduplicate,
                titleVisibility: .visible
            ) {
                Button(L10n.text("Remove Duplicates"), role: .destructive) { _ = withAnimation(ContinuousMotion.rows) { library.removeDuplicates() } }
            } message: {
                Text(L10n.text("Keeps the largest file for each song and removes extra copies."))
            }
            .musicPickerBar(picker, tracks: tracks)
            #if !os(tvOS)
            // Always shown, as on other pages: one that hides while scrolling and the Offline Cache page's pinned switch
            // kept moving each other at the top of the list (#11681).
            .catalogSearchable(text: $query, prompt: L10n.text("Search Cached Songs"))
            #endif
            #if DEBUG
            // `-qaPlayDownloaded 1` plays the newest saved song as soon as there is one.
            .task(id: tracks.first?.id) {
                if UserDefaults.standard.bool(forKey: "qaPlayDownloaded"), store.music.track == nil, !tracks.isEmpty {
                    store.music.play(MusicQueue(tracks: tracks, start: 0, source: Self.title))
                }
            }
            #endif
        if embedded {
            page
        } else {
            page.screenTitle(Self.title)
                #if os(macOS)
                .toolbar(removing: .title)
                #endif
        }
    }

    private func list(_ tracks: [MusicTrack]) -> some View {
        let pending = library.pending
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                if picker.active { MusicPickerBar(picker: picker, tracks: tracks).padding(.bottom, 20) } else { header(tracks).padding(.bottom, 20) }
                #else
                header(tracks).padding(.bottom, 20)
                #endif
                if library.items.isEmpty {
                    EmptyResults(symbol: "arrow.down.circle", title: L10n.text("No Cached Songs"),
                                 message: L10n.text("Cache a song, album or playlist from its menu to listen without a connection."))
                }
                if !pending.isEmpty {
                    // Its own stack: a song that finishes moves to the list below under the same ID,
                    // and in one lazy stack its old row stayed on screen in place of the new one.
                    VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                        // The buttons go under the title when a phone has no room beside it.
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 8) {
                                SectionHeader(title: L10n.text("Caching"))
                                Spacer(minLength: 8)
                                MusicPendingActions(pending: pending)
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeader(title: L10n.text("Caching"))
                                MusicPendingActions(pending: pending)
                            }
                        }
                        .padding(.bottom, 8)
                        .tvFocusSection()
                        ForEach(pending) { MusicPendingRow(item: $0) }
                    }
                }
                shelf(L10n.text("Playlists"), library.collections.filter { $0.collection.kind == .playlist })
                shelf(L10n.text("Albums"), library.collections.filter { $0.collection.kind == .album })
                if saved.isEmpty, !library.completed.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Cached Songs Match"),
                                 message: L10n.text("No cached song's title, artist or album matches the search."))
                }
                if !saved.isEmpty {
                    if !pending.isEmpty || !library.collections.isEmpty {
                        SectionHeader(title: L10n.text(library.collections.isEmpty ? "Cached" : "Songs")).padding(.top, 24).padding(.bottom, 8)
                    }
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, picker: picker, pickable: tracks) {
                            store.music.play(MusicQueue(tracks: tracks, start: index, source: Self.title))
                        }
                    }
                }
            }
            .pageContainer()
        }
    }

    static var title: String { L10n.text("Cached Songs") }
    #if os(macOS)
    static let tile: CGFloat = 150, tileSpacing: CGFloat = 16
    #elseif os(tvOS)
    static let tile = MusicBrowseMetrics.cover, tileSpacing = MusicBrowseMetrics.tileSpacing
    #else
    static let tile: CGFloat = 132, tileSpacing: CGFloat = 16
    #endif

    /// Albums or playlists downloaded from their pages, as covers in a row; each opens its saved songs.
    @ViewBuilder private func shelf(_ title: String, _ collections: [MusicDownloadedCollection]) -> some View {
        if !collections.isEmpty {
            #if os(tvOS)
            // Watch Now's rail, out to the page's edge as on the Music page.
            WatchNowTVRail(title: title, gutter: Layout.gutter) {
                ForEach(collections) { MusicDownloadedTile(entry: $0, size: Self.tile) }
            }
            .padding(.horizontal, -Layout.gutter)
            .padding(.top, 24)
            #else
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Self.tileSpacing) {
                        ForEach(collections) { MusicDownloadedTile(entry: $0, size: Self.tile) }
                    }
                }
                .scrollClipDisabled()
            }
            .padding(.top, 24)
            #endif
        }
    }

    private func header(_ tracks: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(macOS)
            if !embedded { Text(Self.title).font(.largeTitle.weight(.bold)) }
            #endif
            Text([MusicCount.songs(tracks.count), DownloadFormat.size(library.size)].joined(separator: " · "))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            MusicHeaderButtonRow { playTitled, shuffleTitled in
                HStack(spacing: 10) {
                    Group {
                        Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: Self.title)) } label: {
                            Label(L10n.text("Play"), systemImage: "play.fill")
                        }
                        .labelStyle(TitledLabelStyle(titled: playTitled))
                        .controlButton(prominent: true)
                        Button { store.music.play(MusicQueue.shuffled(tracks, source: Self.title)) } label: {
                            Label(L10n.text("Shuffle"), systemImage: "shuffle")
                        }
                        .labelStyle(TitledLabelStyle(titled: shuffleTitled))
                        .controlButton()
                    }
                    .disabled(tracks.isEmpty)
                    if duplicateCount > 0 {
                        Button { confirmsDeduplicate = true } label: { Label(L10n.text("Remove Duplicates"), systemImage: "square.stack.3d.up.slash").labelStyle(.iconOnly) }
                            .controlButton()
                            .help(L10n.text("Remove Duplicates"))
                            .accessibilityIdentifier("music.downloads.deduplicate")
                    }
                    // In plain sight rather than in the toolbar: it also clears songs still on their way.
                    if !library.items.isEmpty {
                        Button { confirmsDeleteAll = true } label: { Label(L10n.text("Delete Cached Items"), systemImage: "trash").labelStyle(.iconOnly) }
                            .controlButton()
                            .help(L10n.text("Delete Cached Items"))
                    }
                    if !tracks.isEmpty, !picker.active { MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton().help(L10n.text("Select")) }
                    Menu {
                        Picker(L10n.text("Sort By"), selection: $sort) {
                            Text(L10n.text("Recently Saved")).tag(MusicDownloadSort.recentlySaved)
                            Text(L10n.text("Title")).tag(MusicDownloadSort.title)
                            Text(L10n.text("Artist")).tag(MusicDownloadSort.artist)
                        }
                    } label: {
                        Label(L10n.text("Sort By"), systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
                    }
                    .menuStyle(.button).controlButton().help(L10n.text("Sort By"))
                    .accessibilityIdentifier("music.downloads.sort")
                }
            }
            .tvFocusSection()
        }
    }

}

/// An album or playlist downloaded from its page: its saved songs in its order with Play and Shuffle,
/// the songs still on their way, and Remove Download for all of it.
struct MusicDownloadedCollectionView: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemove = false
    private var library: MusicDownloadLibrary { .shared }

    var body: some View {
        if let entry = library.collection(id: id) {
            let collection = entry.collection
            let items = library.items(in: entry)
            let tracks = items.filter { $0.status == .completed }.map(\.track)
            let pending = items.filter(\.isPending)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                    #if os(macOS)
                    MusicCollectionHeader(collection: collection, tracks: tracks).padding(.bottom, 28)
                    #else
                    header(collection, tracks).padding(.bottom, 24)
                    #endif
                    if !pending.isEmpty {
                        VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                            ForEach(pending) { MusicPendingRow(item: $0) }
                        }
                        .padding(.bottom, 12)
                    }
                    #if os(macOS)
                    MusicSongTable(tracks: tracks, numbered: collection.kind == .album) {
                        store.music.play(MusicQueue(tracks: tracks, start: $0, collection: collection))
                    }
                    #else
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, number: collection.kind == .album ? index + 1 : nil) {
                            store.music.play(MusicQueue(tracks: tracks, start: index, collection: collection))
                        }
                    }
                    #endif
                }
                .glassRowInsets()
                .pageContainer()
            }
            .screenBackdrop()
            .screenTitle(ContentText.display(collection.title))
            #if os(macOS)
            .toolbar(removing: .title)
            #endif
            .musicPlayerInset()
            #if os(tvOS)
            .onPlayPauseCommand { store.music.toggle() }
            #else
            .toolbar {
                Button { confirmsRemove = true } label: { Label(L10n.text("Remove from Cache"), systemImage: "trash") }
                    .help(L10n.text("Remove from Cache")).accessibilityLabel(L10n.text("Remove from Cache"))
            }
            #endif
            .confirmationDialog(ContentText.display(collection.title), isPresented: $confirmsRemove, titleVisibility: .visible) {
                Button(L10n.text("Remove from Cache"), role: .destructive) { library.remove(collection: id); dismiss() }
            }
        } else {
            EmptyResults(symbol: "arrow.down.circle", title: L10n.text("No Cached Songs"), fills: true).screenBackdrop()
        }
    }

    private func header(_ collection: MusicCollection, _ tracks: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: MusicLayout.gap * 1.4) {
                MusicArtwork(url: collection.artwork, size: MusicLayout.header, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text(collection.kind == .album ? "Album" : "Playlist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                    Text(ContentText.display(collection.title)).font(.title2.weight(.bold)).lineLimit(2)
                    Text([collection.subtitle, MusicCount.songs(tracks.count)].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            HStack(spacing: 10) {
                Group {
                    Button { store.music.play(MusicQueue(tracks: tracks, collection: collection)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .controlButton(prominent: true)
                    Button { store.music.play(MusicQueue.shuffled(tracks, collection: collection)) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .controlButton()
                }
                .disabled(tracks.isEmpty)
                #if os(tvOS)
                // Apple TV hides the navigation bar, and the toolbar's trash with it.
                Button(role: .destructive) { confirmsRemove = true } label: {
                    Label(L10n.text("Remove from Cache"), systemImage: "trash")
                }
                .controlButton()
                #endif
            }
            .fixedSize()
            .tvFocusSection()
        }
    }

}

/// A saved album or playlist as its cover, title and song count; it opens the songs saved from it.
private struct MusicDownloadedTile: View {
    let entry: MusicDownloadedCollection
    let size: CGFloat
    @State private var hovering = false

    var body: some View {
        let collection = entry.collection
        let saved = MusicDownloadLibrary.shared.items(in: entry).filter { $0.status == .completed }.count
        #if os(tvOS)
        RouteLink { MusicDownloadedCollectionView(id: entry.id) } label: {
            WatchNowTVCover(title: ContentText.display(collection.title), detail: MusicCount.songs(saved), poster: collection.artwork,
                            square: true, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
        }
        .cardButton()
        #else
        let link = RouteLink { MusicDownloadedCollectionView(id: entry.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                MusicArtwork(url: collection.artwork, size: size, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(hovering ? 0.12 : 0)) }
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ContentText.display(collection.title)).font(Self.titleFont).foregroundStyle(.primary).lineLimit(1)
                    Text(MusicCount.songs(saved)).font(Self.subtitleFont).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: size, alignment: .leading)
            .contentShape(.rect)
        }
        link.buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
        #endif
    }

    #if !os(tvOS)
    private static let titleFont = Font.subheadline.weight(.medium), subtitleFont = Font.caption
    #endif
}

/// One Pause All (Resume All once paused) for every song on its way, and Cancel All.
private struct MusicPendingActions: View {
    let pending: [MusicDownload]

    var body: some View {
        let library = MusicDownloadLibrary.shared
        let paused = library.isPaused
        HStack(spacing: 8) {
            // Failed songs wait for Retry: with only those left there is nothing to pause.
            if pending.contains(where: { $0.status != .failed }) {
                Button { paused ? library.resumeAll() : library.pauseAll() } label: {
                    Label(L10n.text(paused ? "Resume All" : "Pause All"), systemImage: paused ? "play.fill" : "pause.fill")
                }
            }
            // Busy channels fail a run of songs at once; one press tries them all again.
            if pending.filter({ $0.status == .failed }).count > 1 {
                Button { library.retryFailed() } label: { Label(L10n.text("Retry All"), systemImage: "arrow.clockwise") }
            }
            Button(role: .destructive) { library.remove(pending.map(\.id)) } label: {
                Label(L10n.text("Cancel All"), systemImage: "xmark")
            }
        }
        .labelStyle(.titleAndIcon)
        #if os(tvOS)
        .controlButton()
        #else
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered).buttonBorderShape(.capsule).appControlSize(.small)
        #endif
        .fixedSize()
    }
}

/// A song on its way: how far it got, or why it stopped, with Retry and Cancel. On Apple TV the row
/// is one button that offers them: small buttons beside each other are hard to reach with a remote.
private struct MusicPendingRow: View {
    let item: MusicDownload
    @State private var choosing = false

    var body: some View {
        #if os(tvOS)
        Button { choosing = true } label: { row.contentShape(.rect) }
            .glassRow()
            .confirmationDialog(item.track.title, isPresented: $choosing, titleVisibility: .visible) {
                if item.status == .failed { Button(L10n.text("Retry")) { MusicDownloadLibrary.shared.retry(item.id) } }
                if item.status == .paused { Button(L10n.text("Resume")) { MusicDownloadLibrary.shared.retry(item.id) } }
                Button(L10n.text("Cancel Caching"), role: .destructive) { MusicDownloadLibrary.shared.remove([item.id]) }
            }
        #else
        row
        #endif
    }

    private var row: some View {
        HStack(spacing: MusicLayout.gap) {
            MusicArtwork(url: item.track.artwork, size: MusicLayout.art)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.track.title).font(.headline).lineLimit(1)
                Text(status).font(.subheadline).monospacedDigit().lineLimit(2)
                    .foregroundStyle(item.status == .failed ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            #if os(tvOS)
            DownloadState(status: item.status, fraction: item.fraction)
            #else
            if item.status == .failed {
                Button { MusicDownloadLibrary.shared.retry(item.id) } label: {
                    Image(systemName: "arrow.clockwise").font(.body.weight(.semibold)).frame(width: 30, height: 30).contentShape(.rect)
                }
                .buttonStyle(.borderless).help(L10n.text("Retry")).accessibilityLabel(L10n.text("Retry"))
            } else if item.status == .paused {
                Button { MusicDownloadLibrary.shared.retry(item.id) } label: {
                    Image(systemName: "play.fill").font(.body.weight(.semibold)).frame(width: 30, height: 30).contentShape(.rect)
                }
                .buttonStyle(.borderless).help(L10n.text("Resume")).accessibilityLabel(L10n.text("Resume"))
            } else {
                DownloadState(status: item.status, fraction: item.fraction)
            }
            Button { MusicDownloadLibrary.shared.remove([item.id]) } label: {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 30, height: 30).contentShape(.rect)
            }
            .buttonStyle(.borderless).help(L10n.text("Cancel Caching")).accessibilityLabel(L10n.text("Cancel Caching"))
            #endif
        }
        .padding(.vertical, 6)
    }

    private var status: String {
        switch item.status {
        case .queued: L10n.text("Waiting")
        case .paused: L10n.text("Paused")
        case .downloading:
            if let expected = item.expected, expected > 0 {
                L10n.text("%@ of %@", DownloadFormat.size(item.received), DownloadFormat.size(expected))
            } else {
                L10n.text("Caching")
            }
        case .finishing: L10n.text("Finishing…")
        case .failed: item.failure ?? L10n.text("Caching failed")
        case .completed: L10n.text("Cached")
        }
    }
}

/// The way to saved songs, at the top of the Music page and on the Downloads page.
struct MusicDownloadsLink: View {
    /// On the Downloads page it sits among cards, so it is one too.
    var card = false

    var body: some View {
        let library = MusicDownloadLibrary.shared
        RouteLink { MusicDownloadsView() } label: {
            HStack(spacing: MusicLayout.gap) {
                #if os(iOS)
                SectionGlyph(section: .downloads, size: MusicLayout.art)
                #else
                Image(systemName: AppSection.downloads.icon)
                    .font(.system(size: MusicLayout.art * 0.46, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.cyan.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                #endif
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicDownloadsView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(details(library)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, card ? 12 : 6)
            .padding(.horizontal, card ? 14 : 0)
            .background { if card { Color.clear.contentPanel(cornerRadius: 18) } }
            .contentShape(Rectangle())
        }
        .glassRow()
    }

    private func details(_ library: MusicDownloadLibrary) -> String {
        var parts = [MusicCount.songs(library.completed.count)]
        // Failed songs wait for Retry on the page; only those on their way count here.
        let running = library.pending.filter { $0.status != .failed }.count
        if running > 0 { parts.append(L10n.text("%lld caching", running)) }
        if library.size > 0 { parts.append(DownloadFormat.size(library.size)) }
        return parts.joined(separator: " · ")
    }
}

/// Download, or Remove Download once every song is saved or on its way, for songs' menus. One failed
/// song also shows why it stopped, with Retry (#11042, #11047).
struct MusicDownloadMenuItems: View {
    let tracks: [MusicTrack]

    var body: some View {
        let library = MusicDownloadLibrary.shared
        let saved = tracks.compactMap { library.item(for: $0) }
        if tracks.contains(where: { $0.source != nil || $0.ids[.local] != nil || $0.ids[.cloud] != nil }) {
            // A source's episode (#289) downloads from its video page; a local song is a file here already, and a song of
            // Cloud Files streams from its drive (#7896).
            EmptyView()
        } else if !tracks.isEmpty, saved.count == tracks.count {
            // A failed song's row shows only the exclamation mark (#11042, #11047), and this menu
            // offered nothing but Cancel Caching: say why it stopped and offer Retry here, as the
            // Cached Songs page's pending row already does, so neither needs that page first.
            if tracks.count == 1, let failed = saved.first, failed.status == .failed {
                Button {} label: {
                    Label(failed.failureReason.map { L10n.text("Caching failed: %@", $0) } ?? L10n.text("Caching failed"),
                          menuIcon: "info.circle")
                }
                .disabled(true)
                .accessibilityIdentifier("music.downloadFailure")
                Button { library.retry(failed.id) } label: { Label(L10n.text("Retry"), menuIcon: "arrow.clockwise") }
                    .accessibilityIdentifier("music.downloadRetry")
            }
            let paused = saved.filter { $0.status == .paused }
            if !paused.isEmpty {
                Button {
                    for item in paused { library.retry(item.id) }
                } label: {
                    Label(L10n.text("Resume"), menuIcon: "play.fill")
                }
                .accessibilityIdentifier("music.downloadResume")
            }
            Button(role: .destructive) { library.remove(saved.map(\.id)) } label: {
                Label(L10n.text(saved.allSatisfy { $0.status == .completed } ? "Remove from Cache" : "Cancel Caching"), menuIcon: "trash")
            }
        } else {
            Button { library.download(tracks) } label: { Label(L10n.text("Cache"), menuIcon: "arrow.down.circle") }
        }
    }
}

/// Downloads an album's or playlist's songs; a check once they are all saved.
struct MusicDownloadButton: View {
    let tracks: [MusicTrack]
    /// The album or playlist they belong to, kept with them for Downloaded Songs.
    var collection: MusicCollection?
    /// The Mac header's buttons have a fixed size.
    var side: CGFloat?

    var body: some View {
        let library = MusicDownloadLibrary.shared
        let items = tracks.compactMap { library.item(for: $0) }
        // Songs saved one by one before still leave the button on until the album or playlist is kept too.
        let kept = collection.map { library.collection(id: $0.id) != nil } ?? true
        let queued = kept && !tracks.isEmpty && items.count == tracks.count && !items.contains { $0.status == .failed || $0.status == .paused }
        let done = queued && items.allSatisfy { $0.status == .completed }
        let label = L10n.text(done ? "Cached" : queued ? "Caching" : "Cache")
        Button { library.download(tracks, from: collection) } label: {
            Label(label, systemImage: done ? "checkmark.circle" : queued ? "arrow.down.circle.dotted" : "arrow.down.circle")
                #if !os(tvOS)
                .labelStyle(.iconOnly)
                #endif
                .frame(width: side, height: side)
        }
        .disabled(tracks.isEmpty || queued)
        .help(label).accessibilityLabel(label)
    }
}
