import SwiftUI
import TVCore

extension Store {
    /// A song's music video in the video player (#3715), so a TV can sing along. The song stops as it does for any video;
    /// Now Playing closes first, as for a source's episode handed to the video player.
    func playMusicVideo(_ video: MusicVideo, for track: MusicTrack) {
        let covered = music.presentsPlayer
        music.presentsPlayer = false
        Diagnostics.shared.record(.info, "music", "music video \(video.quality ?? "-")")
        let channel = Channel(name: track.title, group: track.artistLine, url: video.url, logo: track.artwork)
        Task { @MainActor [weak self] in
            // The video player can't open while Now Playing is still closing.
            if covered { try? await Task.sleep(for: .milliseconds(700)) }
            guard let self, self.playing == nil else { return }
            self.playing = channel
        }
    }
}

extension View {
    /// Looks up the music video of `track` whenever it changes, into `video` (nil while looking and when there is none).
    func musicVideoLookup(_ track: MusicTrack?, into video: Binding<MusicVideo?>) -> some View {
        modifier(MusicVideoLookup(track: track, video: video))
    }
}

private struct MusicVideoLookup: ViewModifier {
    let track: MusicTrack?
    @Binding var video: MusicVideo?
    func body(content: Content) -> some View {
        content.task(id: track?.id) {
            video = nil
            guard let track, track.source == nil else { return }
            let found = await MusicVideoFinder.shared.video(for: track)
            if !Task.isCancelled { video = found }
        }
    }
}

/// Play Music Video in Now Playing's menu, once the song's video is found.
struct MusicVideoButton: View {
    @Environment(Store.self) private var store
    let video: MusicVideo
    let track: MusicTrack
    var body: some View {
        Button { store.playMusicVideo(video, for: track) } label: {
            Label(L10n.text("Play Music Video"), menuIcon: "music.note.tv")
        }
        .accessibilityIdentifier("music.playVideo")
    }
}

/// Play Music Video in a song's menu: it looks for the video when chosen, and says so when the song has none.
struct MusicVideoMenuItem: View {
    @Environment(Store.self) private var store
    let track: MusicTrack
    var body: some View {
        if track.source == nil {
            Button {
                let store = store, track = track
                Task { @MainActor in
                    if let video = await MusicVideoFinder.shared.video(for: track) {
                        store.playMusicVideo(video, for: track)
                    } else {
                        store.error = L10n.text("No music video was found for this song.")
                    }
                }
            } label: {
                Label(L10n.text("Play Music Video"), menuIcon: "music.note.tv")
            }
            .accessibilityIdentifier("music.row.playVideo")
        }
    }
}

/// The way to music videos from the Music page itself. Play Music Video used to live only in a song's menu and in
/// Now Playing, so a listener browsing a catalog's shelves (QQ Music's charts and playlists, say) had no sign that
/// MVs exist at all. This row sits with Liked Songs and My Playlists, always, and opens the songs the listener
/// already knows — liked first, then recently played — each one tap from its MV.
struct MusicVideosLink: View {

    var body: some View {
        RouteLink { MusicVideosView() } label: {
            HStack(spacing: MusicLayout.gap) {
                Image(systemName: "music.note.tv")
                    .font(.system(size: MusicLayout.art * 0.42, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.accent.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicVideosView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(L10n.text("Watch the MV of a liked or recently played song"))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
        .accessibilityIdentifier("music.videos")
    }
}

/// Liked and recently played songs, each playing its music video when tapped. The lookup is the same one a song's
/// menu makes (QQ Music's catalog, no sign-in), and a song with no MV says so instead of failing silently.
struct MusicVideosView: View {
    @Environment(Store.self) private var store
    @State private var lookingID: String?

    static var title: String { L10n.text("Music Videos") }

    /// Liked songs first, then recently played ones not already listed; a source's episodes have no MV lookup.
    private var tracks: [MusicTrack] {
        var seen: Set<String> = []
        var tracks: [MusicTrack] = []
        for track in store.favorites.musicTracks + store.music.library.history.compactMap(\.track) {
            guard track.source == nil, seen.insert(track.id).inserted else { continue }
            tracks.append(track)
            if tracks.count >= 100 { break }
        }
        return tracks
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                VStack(alignment: .leading, spacing: 6) {
                    #if os(macOS)
                    Text(Self.title).font(.largeTitle.weight(.bold))
                    #endif
                    Text(L10n.text("Tap a song to play its music video."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.bottom, 14)
                if tracks.isEmpty {
                    EmptyResults(symbol: "music.note.tv", title: L10n.text("No Music Videos Yet"),
                              message: L10n.text("Like a song or play one, and it will show here, ready to watch its MV."))
                        .frame(minHeight: 320)
                } else {
                    ForEach(tracks) { track in
                        Button { play(track) } label: {
                            HStack(spacing: MusicLayout.gap) {
                                MusicArtwork(url: track.artwork, size: MusicLayout.art, symbol: "music.note.tv")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.displayTitle).font(.headline).lineLimit(1).foregroundStyle(.primary)
                                    Text(track.displayArtistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if lookingID == track.id {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.rectangle.fill")
                                        .font(.title3).foregroundStyle(Brand.accent).accessibilityHidden(true)
                                }
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .glassRow()
                        .disabled(lookingID != nil)
                        .accessibilityIdentifier("music.videos.row")
                        .accessibilityLabel(Text([track.title, track.artistLine].joined(separator: ", ")))
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(Self.title)
    }

    private func play(_ track: MusicTrack) {
        guard lookingID == nil else { return }
        lookingID = track.id
        let store = store
        Task { @MainActor in
            let video = await MusicVideoFinder.shared.video(for: track)
            lookingID = nil
            if let video {
                store.playMusicVideo(video, for: track)
            } else {
                store.error = L10n.text("No music video was found for this song.")
            }
        }
    }
}
