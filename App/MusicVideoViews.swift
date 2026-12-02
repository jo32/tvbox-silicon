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
            Label(L10n.text("Play Music Video"), systemImage: "music.note.tv")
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
                Label(L10n.text("Play Music Video"), systemImage: "music.note.tv")
            }
            .accessibilityIdentifier("music.row.playVideo")
        }
    }
}
