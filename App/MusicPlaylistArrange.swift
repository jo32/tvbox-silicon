import SwiftUI
import TVCore

#if !os(tvOS)
/// Arrange Songs (#7862): the playlist's own order (Custom Order), set by dragging its songs, as Arrange Sources does: a
/// list in edit mode with handles on iPhone and iPad, rows dragged into place on the Mac, and Move to Top, Up, Down and
/// to Bottom in a song's menu for long moves. Saved on Done, which also lists the page in Custom Order; Cancel leaves the
/// playlist as it was. Apple TV moves picked songs with Move to Top or Bottom in the edit mode's More instead: a sheet
/// on a pushed page never finishes showing there (#272).
struct MusicPlaylistArrangeSheet: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var songs: [MusicTrack]

    init(id: String, songs: [MusicTrack]) {
        self.id = id
        _songs = State(initialValue: songs)
    }

    var body: some View {
        NavigationStack {
            List {
                // A row above the songs, as Arrange Sources has its switch: the list is found from it to scroll while a
                // song is held at an edge (#3033).
                Section {
                    Text(L10n.text("Drag songs to reorder them. Songs you add go on top."))
                        .font(.footnote).foregroundStyle(.secondary)
                        #if os(iOS)
                        .listRowBackground(Surface())
                        .background { ReorderAutoscroll() }
                        #endif
                }
                Section {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                        MusicArrangeRow(track: track)
                            #if os(iOS)
                            .listRowBackground(Surface())
                            #endif
                            // One-tap moves: dragging a long playlist one screen at a time is slow when a song belongs
                            // at the very top or bottom.
                            .contextMenu {
                                if index > 0 {
                                    Button(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") { move(index, to: 0) }
                                    Button(L10n.text("Move Up"), menuIcon: "arrow.up") { move(index, to: index - 1) }
                                }
                                if index < songs.count - 1 {
                                    Button(L10n.text("Move Down"), menuIcon: "arrow.down") { move(index, to: index + 2) }
                                    Button(L10n.text("Move to Bottom"), menuIcon: "arrow.down.to.line") { move(index, to: songs.count) }
                                }
                            }
                    }
                    .onMove { songs.move(fromOffsets: $0, toOffset: $1) }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle(L10n.text("Arrange Songs"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) {
                        store.playlists.arrange(id, as: songs.map(\.id))
                        // The arrangement shows only in the playlist's own order.
                        store.playlists.setOrder(.custom, for: id)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("music.playlist.arrange.done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 520, idealHeight: 640)
        #endif
    }

    private func move(_ index: Int, to offset: Int) {
        withAnimation(.smooth) { songs.move(fromOffsets: IndexSet(integer: index), toOffset: offset) }
    }
}

/// A song in Arrange Songs: its cover, title and artists, without the page row's links, heart and menu.
private struct MusicArrangeRow: View {
    let track: MusicTrack

    var body: some View {
        HStack(spacing: 12) {
            MusicArtwork(url: track.artwork, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                Text(track.displayArtistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
