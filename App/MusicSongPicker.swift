import SwiftUI
import TVCore

// Several songs at once (#2022, #4486, #7287): a list's Select puts its rows in an edit mode, where a tap picks a song, and
// a bar acts on all of them: add them to a playlist or move them to another, Up Next, Like, Cache, Remove, and in a
// playlist Move to Top or Bottom (#7862). On Apple TV the same actions are in the bar at the top of the list and in a
// picked row's long-press menu, where the remote is.

/// The songs picked on one list, and what the list is, which decides what Remove means.
@MainActor @Observable final class MusicSongPicker {
    enum Context: Equatable {
        /// One of the listener's playlists: Remove takes songs out of it, and they can move to another.
        case playlist(String)
        /// Liked Songs: Remove unlikes them.
        case liked
        /// Cached Songs: Remove deletes the saved copies.
        case downloads
        /// Search results, an album, a catalog's playlist or chart, an artist's songs: nothing to remove.
        case list
    }

    let context: Context
    private(set) var active = false
    private(set) var ids: Set<String> = []

    init(_ context: Context) { self.context = context }

    func begin() { ids = []; active = true }
    func end() { active = false; ids = [] }
    func toggle(_ track: MusicTrack) { if ids.contains(track.id) { ids.remove(track.id) } else { ids.insert(track.id) } }
    func contains(_ track: MusicTrack) -> Bool { ids.contains(track.id) }
    func selectAll(_ tracks: [MusicTrack]) { ids = Set(tracks.map(\.id)) }
    /// The picked songs in the list's order, once each.
    func picked(_ tracks: [MusicTrack]) -> [MusicTrack] {
        var seen = Set<String>()
        return tracks.filter { ids.contains($0.id) && seen.insert($0.id).inserted }
    }
    /// Songs picked that left the list (removed elsewhere) no longer count.
    func keep(_ tracks: [MusicTrack]) {
        let present = Set(tracks.map(\.id))
        if !ids.isSubset(of: present) { ids.formIntersection(present) }
    }
}

/// "Select" in a list's header: starts its edit mode.
struct MusicSelectButton: View {
    let picker: MusicSongPicker
    var body: some View {
        Button { withAnimation(.smooth(duration: 0.2)) { picker.begin() } } label: {
            Label(L10n.text("Select"), systemImage: "checkmark.circle")
        }
        .accessibilityIdentifier("music.select")
    }
}

/// The round check in front of a row in edit mode.
struct MusicPickMark: View {
    let on: Bool
    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: MusicLayout.pickMark, weight: .regular))
            .foregroundStyle(on ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.tertiary))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

/// What can be done with the picked songs, as buttons and menus: the bar's, and a picked row's long press on Apple TV.
struct MusicPickerActions: View {
    @Environment(Store.self) private var store
    let picker: MusicSongPicker
    /// The list's songs in its order.
    let tracks: [MusicTrack]

    var body: some View {
        let picked = picker.picked(tracks)
        let none = picked.isEmpty
        let playlist: String? = if case .playlist(let id) = picker.context { id } else { nil }
        Group {
            MusicPlaylistMenu(tracks: picked, excluding: playlist, done: picker.end)
                .disabled(none)
            if let playlist {
                MusicPlaylistMenu(tracks: picked, moving: playlist, done: picker.end)
                    .disabled(none)
            }
            // In a playlist the bar has Move and Remove too, and caches the picked songs in sight (#7287), so Up Next and
            // Like wait in More: five fit across a phone.
            if let playlist {
                MusicDownloadMenuItems(tracks: picked)
                    .disabled(none)
                    .accessibilityIdentifier("music.select.cache." + playlist)
            } else {
                upNext(picked)
            }
            if picker.context != .liked, playlist == nil { like(picked) }
            remove(picked)
            Menu {
                if let playlist {
                    upNext(picked)
                    like(picked)
                    // In the playlist's own order (#7862): the picked songs together, keeping their order.
                    if store.playlists.order(for: playlist) == .custom {
                        Button { store.playlists.move(Set(picked.map(\.id)), in: playlist, toOffset: 0); picker.end() } label: {
                            Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line")
                        }
                        Button { store.playlists.move(Set(picked.map(\.id)), in: playlist, toOffset: .max); picker.end() } label: {
                            Label(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line")
                        }
                    }
                }
                Button { store.music.playNext(picked); picker.end() } label: {
                    Label(L10n.text("Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                if picker.context != .downloads, playlist == nil { MusicDownloadMenuItems(tracks: picked) }
            } label: {
                Label(L10n.text("More"), systemImage: "ellipsis.circle")
            }
            .disabled(none)
        }
    }

    private func upNext(_ picked: [MusicTrack]) -> some View {
        Button { store.music.addToUpNext(picked); picker.end() } label: {
            Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        .disabled(picked.isEmpty)
    }

    /// Like for the picked songs, or Unlike when every one of them is liked already.
    private func like(_ picked: [MusicTrack]) -> some View {
        let allLiked = !picked.isEmpty && picked.allSatisfy { store.favorites.contains(.music($0)) }
        return Button {
            if allLiked { store.favorites.unlike(picked) } else { store.favorites.like(picked) }
            picker.end()
        } label: {
            Label(L10n.text(allLiked ? "Unlike" : "Like"), systemImage: allLiked ? "heart.slash" : "heart")
        }
        .disabled(picked.isEmpty)
    }

    @ViewBuilder private func remove(_ picked: [MusicTrack]) -> some View {
        switch picker.context {
        case .playlist(let id):
            Button(role: .destructive) {
                store.playlists.remove(Set(picked.map(\.id)), from: id)
                picker.end()
            } label: { Label(L10n.text("Remove from Playlist"), systemImage: "minus.circle") }
            .disabled(picked.isEmpty)
        case .liked:
            Button(role: .destructive) {
                store.favorites.unlike(picked)
                picker.end()
            } label: { Label(L10n.text("Unlike"), systemImage: "heart.slash") }
            .disabled(picked.isEmpty)
        case .downloads:
            // A menu asks once more: deleting saved copies can't be undone. Not a dialog: one on a pushed page hangs
            // tvOS 27 (#272).
            Menu {
                Button(role: .destructive) {
                    let library = MusicDownloadLibrary.shared
                    store.music.deleteCached(picked.compactMap { library.item(for: $0)?.id })
                    picker.end()
                } label: { Label(MusicCount.deleteSongs(picked.count), menuIcon: "trash") }
            } label: { Label(L10n.text("Delete"), systemImage: "trash") }
            .disabled(picked.isEmpty)
        case .list:
            EmptyView()
        }
    }
}

/// The bar a list shows in edit mode: how many are picked, Select All, Done, and the actions. Along the bottom on iPhone
/// and iPad, along the top on the Mac (its player bar is at the bottom), and at the head of the list on Apple TV.
struct MusicPickerBar: View {
    let picker: MusicSongPicker
    let tracks: [MusicTrack]

    var body: some View {
        let count = picker.picked(tracks).count
        let all = count == Set(tracks.map(\.id)).count && count > 0
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 18) {
            Text(L10n.text("%lld Selected", count)).font(.headline).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Button { withAnimation(.smooth(duration: 0.2)) { picker.end() } } label: { Label(L10n.text("Done"), systemImage: "checkmark") }
                    .controlButton(prominent: true)
                Button { all ? picker.selectAll([]) : picker.selectAll(tracks) } label: {
                    Label(L10n.text(all ? "Deselect All" : "Select All"), systemImage: all ? "circle" : "checkmark.circle")
                }
                .controlButton()
                // Named, not only drawn: Apple TV has no tooltips to tell the symbols apart.
                MusicPickerActions(picker: picker, tracks: tracks)
                    .menuStyle(.button)
                    .controlButton()
            }
            .fixedSize()
        }
        .tvFocusSection()
        #else
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button { all ? picker.selectAll([]) : picker.selectAll(tracks) } label: { Text(L10n.text(all ? "Deselect All" : "Select All")) }
                    .buttonStyle(.plain)
                Spacer(minLength: 8)
                Text(L10n.text("%lld Selected", count)).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                Spacer(minLength: 8)
                Button { withAnimation(.smooth(duration: 0.2)) { picker.end() } } label: { Text(L10n.text("Done")).fontWeight(.semibold) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.select.done")
            }
            .font(.subheadline)
            .frame(height: 30)
            HStack(spacing: 0) {
                MusicPickerActions(picker: picker, tracks: tracks)
                    .labelStyle(MusicPickerLabelStyle())
                    .buttonStyle(.plain)
                    .menuStyle(.button)
                    #if os(macOS)
                    .menuIndicator(.hidden)
                    #endif
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 560)
        .padding(.horizontal, Layout.gutter)
        #if os(macOS)
        .padding(.top, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
        #else
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        #endif
        #endif
    }
}

#if !os(tvOS)
/// An action in the bar: its symbol over a short name, each taking an equal share of the width.
private struct MusicPickerLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 3) {
            configuration.icon.font(.system(size: 17, weight: .medium)).frame(height: 22)
            configuration.title.font(.caption2).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
    }
}
#endif

extension View {
    /// The edit mode's bar, while `picker` is active: pinned to the bottom of the page on iPhone and iPad, and to the top on
    /// the Mac. Apple TV puts `MusicPickerBar` at the head of the list itself.
    @ViewBuilder func musicPickerBar(_ picker: MusicSongPicker, tracks: [MusicTrack]) -> some View {
        #if os(tvOS)
        self
        #elseif os(macOS)
        safeAreaInset(edge: .top, spacing: 0) {
            if picker.active { MusicPickerBar(picker: picker, tracks: tracks) }
        }
        .onChange(of: tracks.map(\.id)) { picker.keep(tracks) }
        #else
        safeAreaInset(edge: .bottom, spacing: 0) {
            if picker.active { MusicPickerBar(picker: picker, tracks: tracks) }
        }
        .onChange(of: tracks.map(\.id)) { picker.keep(tracks) }
        #endif
    }
}
