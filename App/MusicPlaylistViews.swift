import Foundation
import SwiftUI
import TVCore
#if os(iOS)
import PhotosUI
#endif

// The listener's own playlists (#1568). A song's menu adds it to one, or to a new one; My Playlists on the Music
// page lists them. Names are asked for on these pages only, so no song row carries an alert.

/// A playlist's cover (#3552): the photo it was given, else the first song's cover. `revision` redraws it
/// after a new photo is saved or the old one removed.
struct PlaylistArtwork: View {
    let playlist: MusicPlaylist
    var size: CGFloat
    var revision = 0
    @State private var custom: CGImage?

    var body: some View {
        // The cover file's stamp: a photo changed or removed on the playlist's page reloads here too,
        // where no revision is passed in.
        let attributes = try? FileManager.default.attributesOfItem(atPath: MusicPlaylistArtwork.file(id: playlist.id).path)
        let stamp = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        Group {
            if let custom {
                Image(decorative: custom, scale: 1)
                    .resizable().aspectRatio(1, contentMode: .fill)
                    .frame(width: size, height: size)
                    .posterClip(RoundedRectangle(cornerRadius: max(4, size * 0.12), style: .continuous))
                    .zoomCover(cornerRadius: max(4, size * 0.12))
            } else {
                MusicArtwork(url: playlist.tracks.first?.artwork, size: size, symbol: "music.note.list")
            }
        }
        .task(id: "\(playlist.id)#\(revision)#\(stamp)#\(bytes)") {
            let id = playlist.id
            custom = await Task.detached(priority: .userInitiated) { MusicPlaylistArtwork.load(id: id) }.value
        }
    }
}

/// "Add to Playlist" in a song's menu: New Playlist…, which asks for a name (#3551) and makes one holding the songs, then
/// the playlists. With `moving`, "Move to Playlist" for songs picked in that playlist (#2022): they leave it for the one chosen.
struct MusicPlaylistMenu: View {
    @Environment(Store.self) private var store
    let tracks: [MusicTrack]
    /// The playlist on screen, left out of the choices.
    var excluding: String?
    var moving: String?
    /// After a choice is made, as edit mode ends.
    var done: (() -> Void)?
    /// The songs, found once a choice is made rather than before the menu opens: a Cloud Files folder's audio files
    /// (#7896), listed from the drive then. `tracks` is then unused.
    var load: (() async -> [MusicTrack])?

    var body: some View {
        Menu {
            Button {
                choose(nil)
            } label: {
                Label(L10n.text("New Playlist…"), menuIcon: "plus")
            }
            ForEach(store.playlists.playlists.filter { $0.id != excluding && $0.id != moving }) { playlist in
                Button { choose(playlist) } label: { Label(playlist.name, menuIcon: "music.note.list") }
            }
        } label: {
            if moving != nil {
                Label(L10n.text("Move to Playlist"), menuIcon: "arrowshape.turn.up.right")
            } else {
                Label(L10n.text("Add to Playlist"), menuIcon: "text.badge.plus")
            }
        }
    }

    /// `playlist` nil: New Playlist…, which asks for a name.
    private func choose(_ playlist: MusicPlaylist?) {
        guard let load else { add(tracks, to: playlist); return }
        Task { @MainActor in
            let found = await load()
            guard !found.isEmpty else {
                MusicPlaylistToast.shared.show(L10n.text("No songs to add here."), symbol: "info.circle.fill")
                return
            }
            add(found, to: playlist)
        }
    }

    private func add(_ tracks: [MusicTrack], to playlist: MusicPlaylist?) {
        guard let playlist else {
            done?()
            store.playlistPrompt = MusicPlaylistPrompt(.create(tracks, moveFrom: moving))
            return
        }
        if let moving {
            store.playlists.move(tracks, from: moving, to: playlist.id)
            if !tracks.isEmpty { MusicPlaylistToast.shared.show(L10n.text("Moved to “%@”", playlist.name)) }
        } else if !tracks.isEmpty {
            if store.playlists.add(tracks, to: playlist.id) > 0 {
                MusicPlaylistToast.shared.show(L10n.text("Added to “%@”", playlist.name))
            } else {
                MusicPlaylistToast.shared.show(L10n.text("Already in “%@”", playlist.name), symbol: "info.circle.fill")
            }
        }
        done?()
    }
}

/// A playlist's name to ask for: a new one's, holding these songs (moved out of `moveFrom` when given), or a new name for
/// one. Asked once, at the root of the window (`musicPlaylistPrompts`): a song's menu can't hold an alert, and on Apple TV
/// an alert on a pushed page never finishes showing (#272).
struct MusicPlaylistPrompt: Identifiable {
    enum Kind {
        case create([MusicTrack], moveFrom: String?)
        case rename(String)
    }
    let id = UUID()
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
}

extension View {
    /// Shows `Store.playlistPrompt` here while `active`. The root view has it, and Now Playing too on iPhone and iPad, whose
    /// screen covers the root's.
    func musicPlaylistPrompts(active: Bool = true) -> some View { modifier(MusicPlaylistPromptHost(active: active)) }
}

private struct MusicPlaylistPromptHost: ViewModifier {
    @Environment(Store.self) private var store
    let active: Bool
    @State private var name = ""
    @State private var pending: MusicPlaylistPrompt?

    func body(content: Content) -> some View {
        let prompt = active ? store.playlistPrompt : nil
        let shown = prompt ?? pending
        let renaming: Bool = if case .rename = shown?.kind { true } else { false }
        content
            .alert(L10n.text(renaming ? "Rename" : "New Playlist"), isPresented: Binding(get: { prompt != nil }, set: { if !$0 { store.playlistPrompt = nil } })) {
                TextField(L10n.text("Playlist Name"), text: $name)
                Button(L10n.text(renaming ? "Rename" : "Create")) { commit(shown) }
                Button(L10n.text("Cancel"), role: .cancel) { pending = nil }
            }
            .onChange(of: prompt?.id, initial: true) {
                guard let prompt else { return }
                pending = prompt
                if case .rename(let id) = prompt.kind { name = store.playlists.playlist(id)?.name ?? "" } else { name = "" }
            }
    }

    private func commit(_ prompt: MusicPlaylistPrompt?) {
        guard let prompt else { return }
        pending = nil
        store.playlistPrompt = nil
        switch prompt.kind {
        case .create(let tracks, let source):
            let created = store.playlists.create(name: name, fallback: L10n.text("Untitled Playlist"), tracks: tracks)
            if let source { store.playlists.remove(Set(tracks.map(\.id)), from: source) }
            if !tracks.isEmpty {
                if source == nil {
                    MusicPlaylistToast.shared.show(L10n.text("Added to “%@”", created.name))
                } else {
                    MusicPlaylistToast.shared.show(L10n.text("Moved to “%@”", created.name))
                }
            }
        case .rename(let id):
            store.playlists.rename(id, to: name)
        }
    }
}

/// The way to the listener's playlists, under the liked songs and albums on the Music page.
struct MusicPlaylistsLink: View {
    let count: Int

    var body: some View {
        RouteLink { MusicPlaylistsView() } label: {
            HStack(spacing: MusicLayout.gap) {
                Image(systemName: "music.note.list")
                    .font(.system(size: MusicLayout.art * 0.42, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.accent.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicPlaylistsView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(MusicCount.playlists(count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
    }
}

/// The listener's playlists, newest first. Rename or delete one from its menu, or on its page.
struct MusicPlaylistsView: View {
    @Environment(Store.self) private var store

    static var title: String { L10n.text("My Playlists") }

    var body: some View {
        let playlists = store.playlists.playlists
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                VStack(alignment: .leading, spacing: 14) {
                    #if os(macOS)
                    Text(Self.title).font(.largeTitle.weight(.bold))
                    #endif
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            Button { store.playlistPrompt = MusicPlaylistPrompt(.create([], moveFrom: nil)) } label: {
                                Label(L10n.text("New Playlist…"), systemImage: "plus")
                            }
                            .controlButton()
                            MusicImportPlaylistLink()
                        }
                        .fixedSize()
                        HStack(spacing: 12) {
                            Button { store.playlistPrompt = MusicPlaylistPrompt(.create([], moveFrom: nil)) } label: {
                                Label(L10n.text("New Playlist…"), systemImage: "plus").labelStyle(.iconOnly)
                            }
                            .controlButton()
                            MusicImportPlaylistLink(titled: false)
                        }
                        .fixedSize()
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                Button { store.playlistPrompt = MusicPlaylistPrompt(.create([], moveFrom: nil)) } label: {
                                    Label(L10n.text("New Playlist…"), systemImage: "plus").labelStyle(.iconOnly)
                                }
                                .controlButton()
                                MusicImportPlaylistLink(titled: false)
                            }
                            .fixedSize()
                        }
                    }
                    .tvFocusSection()
                }
                .padding(.bottom, 20)
                if playlists.isEmpty {
                    EmptyResults(symbol: "music.note.list", title: L10n.text("No Playlists"),
                                 message: L10n.text("Make a playlist here, from a song's menu with Add to Playlist, or import one from another music app."))
                }
                ForEach(playlists) { playlist in
                    RouteLink { MusicPlaylistView(id: playlist.id) } label: {
                        HStack(spacing: MusicLayout.gap) {
                            PlaylistArtwork(playlist: playlist, size: MusicLayout.art)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(ContentText.display(playlist.name)).font(.headline).lineLimit(1).foregroundStyle(.primary)
                                Text(MusicCount.songs(playlist.tracks.count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .glassRow()
                    // On Apple TV, a long press.
                    .contextMenu {
                        // In the order its page shows (#6236).
                        Button { store.music.play(MusicQueue(tracks: playlist.tracks(in: store.playlists.order(for: playlist.id)), start: 0, source: playlist.name, playlistID: playlist.id)) } label: {
                            Label(L10n.text("Play"), menuIcon: "play.fill")
                        }
                        .disabled(playlist.tracks.isEmpty)
                        Button { store.playlistPrompt = MusicPlaylistPrompt(.rename(playlist.id)) } label: { Label(L10n.text("Rename"), menuIcon: "pencil") }
                        Divider()
                        Button(role: .destructive) { store.playlists.delete(playlist.id) } label: { Label(L10n.text("Delete Playlist"), menuIcon: "trash") }
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }
}

/// One playlist: its songs in the order they were added (or newest first, #6236), played as one list. A song leaves
/// from its menu.
struct MusicPlaylistView: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    /// Several songs at once (#2022): removed, moved to another playlist, queued or liked together.
    @State private var picker: MusicSongPicker
    #if !os(tvOS)
    /// Narrows a long playlist by title, artist or album (#5795), as Liked Songs does (#1854).
    @State private var filter = ""
    #endif

    init(id: String) {
        self.id = id
        _picker = State(initialValue: MusicSongPicker(.playlist(id)))
    }
    #if !os(tvOS)
    /// The playlist's own photo (#3552): asked for here, redrawn by bumping `artworkRevision`.
    @State private var choosingPhoto = false
    @State private var artworkRevision = 0
    /// Arrange Songs (#7862): the playlist's own order, set by dragging.
    @State private var arranging = false
    #if os(iOS)
    @State private var pickedPhoto: PhotosPickerItem?
    #endif
    #endif

    var body: some View {
        let playlist = store.playlists.playlist(id)
        // As the page lists them, which is also the order Play, Shuffle's queue and the rest take (#6236).
        let tracks = playlist?.tracks(in: store.playlists.order(for: id)) ?? []
        let title = playlist?.name ?? ""
        #if os(tvOS)
        let shown = tracks
        #else
        let shown = filter.isEmpty ? tracks : tracks.filter { $0.matches(filter) }
        #endif
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if !os(tvOS)
                // A photo the listener gave the playlist leads the page (#3552); without one the page stays as it was.
                if let playlist, artworkRevision >= 0, MusicPlaylistArtwork.exists(id: playlist.id) {
                    PlaylistArtwork(playlist: playlist, size: 72, revision: artworkRevision)
                }
                #endif
                #if os(tvOS)
                if picker.active { MusicPickerBar(picker: picker, tracks: tracks).padding(.bottom, 20) } else { header(tracks, title: title).padding(.bottom, 20) }
                #else
                header(tracks, title: title).padding(.bottom, 20)
                #endif
                if playlist?.songsElsewhere == true {
                    StatusNotice(text: L10n.text("This playlist was made on another device with more songs than iCloud can carry, so only its name came here. Songs added here stay on this device."), symbol: "icloud", tint: .secondary)
                        .padding(.bottom, 12)
                }
                if tracks.isEmpty {
                    EmptyResults(symbol: "music.note.list", title: L10n.text("No Songs Yet"),
                                 message: L10n.text("Add a song from its menu with Add to Playlist."))
                } else if shown.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Songs"))
                }
                ForEach(shown) { track in
                    MusicTrackRow(track: track, picker: picker, pickable: shown, removeFromPlaylist: { withAnimation(ContinuousMotion.rows) { store.playlists.remove(track, from: id) } }) {
                        // The whole playlist stays the queue, even when the field narrows what shows: playing a song
                        // found by searching goes on to its neighbours in the playlist.
                        store.music.play(MusicQueue(tracks: tracks, start: tracks.firstIndex(of: track) ?? 0, source: title, playlistID: id))
                    }
                    .id(track.id)
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        #if os(iOS)
        // A long playlist can keep playing far from the visible rows (#9042). Keep this action in the bar so it
        // remains reachable when scrolled. Only offer a target the current filter actually shows.
        .toolbar {
            if !picker.active, let currentID = store.music.track?.id, shown.contains(where: { $0.id == currentID }) {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        // Read the current song again on tap: playback may have advanced while the bar was visible.
                        guard let songID = store.music.track?.id, shown.contains(where: { $0.id == songID }) else { return }
                        withAnimation(.smooth) { proxy.scrollTo(songID, anchor: .center) }
                    } label: {
                        Label(L10n.text("Go to Current Song"), systemImage: "scope")
                    }
                    .accessibilityIdentifier("music.playlist.locateCurrent")
                }
            }
        }
        #endif
        }
        #if !os(tvOS)
        // The same field the library pages use: pinned glass on iPhone and iPad, the toolbar's on the Mac.
        .musicOwnSearch(text: $filter, prompt: L10n.text("Search Songs"))
        #endif
        .screenBackdrop()
        .screenTitle(title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .musicPickerBar(picker, tracks: shown)
        .onAppear { MusicCurrentPage.show(playlist: id) }
        .onDisappear { MusicCurrentPage.hide(playlist: id) }
        #if DEBUG
        // `-qaSelect <n>` picks the first n songs, for screenshots.
        .task {
            let count = UserDefaults.standard.integer(forKey: "qaSelect")
            if count > 0 { picker.begin(); for track in tracks.prefix(count) { picker.toggle(track) } }
        }
        #endif
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Delete the playlist “%@”?", title), isPresented: $deleting, titleVisibility: .visible) {
            Button(L10n.text("Delete Playlist"), role: .destructive) {
                store.playlists.delete(id)
                dismiss()
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        #endif
        #if !os(tvOS)
        .sheet(isPresented: $arranging) { MusicPlaylistArrangeSheet(id: id, songs: playlist?.tracks ?? []) }
        #endif
        #if os(iOS)
        .photosPicker(isPresented: $choosingPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = MusicPlaylistArtwork.prepare(data) {
                    try? MusicPlaylistArtwork.save(jpeg, id: id)
                    artworkRevision += 1
                }
                pickedPhoto = nil
            }
        }
        #elseif os(macOS)
        .fileImporter(isPresented: $choosingPhoto, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if let data, let jpeg = MusicPlaylistArtwork.prepare(data) {
                try? MusicPlaylistArtwork.save(jpeg, id: id)
                artworkRevision += 1
            }
        }
        #endif
    }

    private func header(_ tracks: [MusicTrack], title: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(tvOS)
            MusicNowPlayingButton()
            #endif
            #if os(macOS)
            Text(title).font(.largeTitle.weight(.bold))
            #endif
            Text(MusicCount.songs(tracks.count))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            MusicHeaderButtonRow { playTitled, shuffleTitled in
                HStack(spacing: 10) {
                    Group {
                        Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: title, playlistID: id)) } label: {
                            Label(L10n.text("Play"), systemImage: "play.fill")
                        }
                        .labelStyle(TitledLabelStyle(titled: playTitled))
                        .controlButton(prominent: true)
                        Button { store.music.play(MusicQueue.shuffled(tracks, source: title, playlistID: id)) } label: {
                            Label(L10n.text("Shuffle"), systemImage: "shuffle")
                        }
                        .labelStyle(TitledLabelStyle(titled: shuffleTitled))
                        .controlButton()
                    }
                    .disabled(tracks.isEmpty)
                    // Caches the whole playlist, as an album's page does (#5800).
                    MusicDownloadButton(tracks: tracks).controlButton()
                    Menu {
                        // The page's order (#6236): the playlist's own (new songs on top, arranged by hand, #7862), or
                        // the songs added last first. This only changes how the page lists and plays them.
                        Picker(selection: Binding(get: { store.playlists.order(for: id) }, set: { store.playlists.setOrder($0, for: id) })) {
                            ForEach(MusicPlaylistOrder.allCases, id: \.self) { Label($0.name, menuIcon: $0.symbol).tag($0) }
                        } label: {
                            Label(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down")
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("music.playlist.order")
                        #if !os(tvOS)
                        Button { arranging = true } label: { Label(L10n.text("Arrange Songs"), menuIcon: "arrow.up.and.down") }
                            .disabled(tracks.count < 2)
                            .accessibilityIdentifier("music.playlist.arrange")
                        #endif
                        // The edit mode the header's check starts, named here too (#7287): select songs to remove, move,
                        // add to another playlist or cache together.
                        Button { withAnimation(.smooth(duration: 0.2)) { picker.begin() } } label: {
                            Label(L10n.text("Select"), menuIcon: "checkmark.circle")
                        }
                        .disabled(tracks.isEmpty)
                        Divider()
                        Button { store.music.addToUpNext(tracks) } label: {
                            Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward")
                        }
                        .disabled(tracks.isEmpty)
                        Button { store.playlistPrompt = MusicPlaylistPrompt(.rename(id)) } label: { Label(L10n.text("Rename"), menuIcon: "pencil") }
                        // Import another playlist into this one (#8174): a share link or a song list, merged in,
                        // taking only the songs it doesn't have. The same page Sync from Link Again opens.
                        Button { Task { try? await AgentNavigator.push(Route { AnyView(MusicPlaylistImportView(into: id)) }, in: .music, store: store) } } label: {
                            Label(MusicPlaylistImportView.title, menuIcon: "square.and.arrow.down")
                        }
                        .accessibilityIdentifier("music.playlist.importInto")
                        // Imported from a share link: import it again to pick up new songs (#6234), into this
                        // playlist, which takes only the songs it doesn't have.
                        if let link = store.playlists.playlists.first(where: { $0.id == id })?.importedFrom {
                            Button { Task { try? await AgentNavigator.push(Route { AnyView(MusicPlaylistImportView(initialText: link, into: id)) }, in: .music, store: store) } } label: {
                                Label(L10n.text("Sync from Link Again"), menuIcon: "arrow.triangle.2.circlepath")
                            }
                            .accessibilityIdentifier("music.playlist.syncAgain")
                        }
                        // A link to the playlist's web page, which imports it into Yingxia (#7590).
                        MusicPlaylistShareItem(id: id).disabled(tracks.isEmpty)
                        #if !os(tvOS)
                        // The playlist's own photo (#3552): asked for as the reader asks for its background.
                        Divider()
                        Button { choosingPhoto = true } label: {
                            Label(L10n.text(MusicPlaylistArtwork.exists(id: id) ? "Change Image…" : "Choose Image…"), menuIcon: "photo")
                        }
                        if MusicPlaylistArtwork.exists(id: id) {
                            Button(role: .destructive) {
                                MusicPlaylistArtwork.remove(id: id)
                                artworkRevision += 1
                            } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                        }
                        #endif
                        Divider()
                        #if os(tvOS)
                        // Asked again in a menu, not a dialog: one on a pushed page hangs tvOS 27 (#272).
                        Menu {
                            Button(role: .destructive) { store.playlists.delete(id); dismiss() } label: {
                                Label(L10n.text("Delete Playlist"), menuIcon: "trash")
                            }
                        } label: { Label(L10n.text("Delete Playlist"), menuIcon: "trash") }
                        #else
                        Button(role: .destructive) { deleting = true } label: { Label(L10n.text("Delete Playlist"), menuIcon: "trash") }
                        #endif
                    } label: {
                        Label(L10n.text("More"), systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .controlButton()
                    if !tracks.isEmpty, !picker.active {
                        MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton()
                    }
                }
            }
            .tvFocusSection()
        }
    }
}

/// Transient confirmation for adding/moving songs to a playlist (#5891).
@MainActor
@Observable
final class MusicPlaylistToast {
    static let shared = MusicPlaylistToast()
    private(set) var message: String?
    private(set) var symbol = "checkmark.circle.fill"
    @ObservationIgnored private var task: Task<Void, Never>?

    func show(_ message: String, symbol: String = "checkmark.circle.fill") {
        self.message = message
        self.symbol = symbol
        AccessibilityNotification.Announcement(message).post()
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self.message = nil
        }
    }
}

struct MusicPlaylistToastHost: ViewModifier {
    var active = true
    var bottomPadding: CGFloat = 24
    private var toast: MusicPlaylistToast { .shared }
    private var font: Font {
        #if os(tvOS)
        .callout.weight(.semibold)
        #else
        .subheadline.weight(.semibold)
        #endif
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ZStack {
                if active, let message = toast.message {
                    Label(message, systemImage: toast.symbol)
                        .font(font)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.85), in: Capsule())
                        .padding(.horizontal, 24)
                        .padding(.bottom, bottomPadding)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.35), value: toast.message)
        }
    }
}
