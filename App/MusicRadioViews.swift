import SwiftUI
import TVCore

/// Similar Songs while its queue plays (#7286): the song it started from, for the next batch.
struct MusicRadioRun: Equatable {
    let id = UUID()
    let seed: MusicTrack
    /// The queue ran out before the next batch came: it plays as soon as the batch does.
    var waiting = false
    /// Asks left after a batch came back empty while the queue was waiting (#9162): an ask the background cut off is
    /// asked again, where a catalog with nothing left ends the radio.
    var wait = MusicRadioWait()
}

/// The instrumental versions found for a song, offered to pick from (#7432).
struct MusicInstrumentalChoice: Identifiable {
    let id = UUID()
    let original: MusicTrack
    let versions: [MusicTrack]
}

/// Play Similar Songs and Find Instrumental Version in a song's menu, together after Play Music Video. Left out for a
/// source's episode; Find Instrumental Version also for a song that already is one.
struct MusicSongFindMenuItems: View {
    @Environment(Store.self) private var store
    let track: MusicTrack

    var body: some View {
        if track.source == nil {
            Button { store.music.startRadio(from: track) } label: {
                Label(L10n.text("Play Similar Songs"), menuIcon: "dot.radiowaves.left.and.right")
            }
            .accessibilityIdentifier("music.row.similar")
        }
        if MusicInstrumental.canLook(track) {
            Button { MusicInstrumentalSearch.start(track, music: store.music) } label: {
                Label(L10n.text("Find Instrumental Version"), menuIcon: "mic.slash")
            }
            .accessibilityIdentifier("music.row.instrumental")
        }
    }
}

/// Looks for a song's instrumental version and plays it: at once when one release fits, the listener's pick when
/// several do, and a plain notice when none does.
@MainActor enum MusicInstrumentalSearch {
    static func start(_ track: MusicTrack, music: MusicPlaybackSession) {
        MusicPlaylistToast.shared.show(L10n.text("Looking for an instrumental version…"), symbol: "magnifyingglass")
        Task { @MainActor in
            let found = await MusicInstrumentalFinder.shared.versions(of: track)
            switch found.count {
            case 0: MusicPlaylistToast.shared.show(L10n.text("No instrumental version of this song was found."), symbol: "info.circle.fill")
            case 1: music.playNow(found[0])
            default: music.instrumentalChoice = MusicInstrumentalChoice(original: track, versions: found)
            }
        }
    }
}

extension View {
    /// Offers the instrumental versions found (`MusicInstrumentalChoice`). Asked where a song's menu can't hold the
    /// dialog: the window's root, and Now Playing while it covers the root (`active` off there meanwhile).
    func musicInstrumentalChoices(active: Bool = true) -> some View { modifier(MusicInstrumentalChoiceHost(active: active)) }
}

private struct MusicInstrumentalChoiceHost: ViewModifier {
    @Environment(Store.self) private var store
    let active: Bool

    func body(content: Content) -> some View {
        let music = store.music
        let choice = active ? music.instrumentalChoice : nil
        content.confirmationDialog(L10n.text("Instrumental Versions"),
                                   isPresented: Binding(get: { choice != nil }, set: { if !$0 { music.instrumentalChoice = nil } }),
                                   titleVisibility: .visible, presenting: choice) { choice in
            ForEach(choice.versions) { version in
                Button(Self.label(version)) {
                    music.instrumentalChoice = nil
                    music.playNow(version)
                }
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { choice in
            Text(verbatim: choice.original.displayTitle + " · " + choice.original.displayArtistLine)
        }
    }

    /// "晴天 (伴奏) · 叶惠美 · 4:29": what tells the releases apart.
    static func label(_ version: MusicTrack) -> String {
        [version.displayTitle, version.displayAlbum, version.duration.map(MusicTime.text)].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
