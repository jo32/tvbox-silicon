import SwiftUI
import TVCore

extension Store {
    /// A song's music video in the video player (#3715), so a TV can sing along. The song stops as it does for any video;
    /// Now Playing closes first, as for a source's episode handed to the video player.
    func playMusicVideo(_ video: MusicVideo, for track: MusicTrack) {
        let covered = music.presentsPlayer
        music.presentsPlayer = false
        Diagnostics.shared.record(.info, "music", "music video \(video.quality ?? "-")")
        let channel = Channel(name: track.title, group: track.artistLine, url: video.url, logo: track.artwork, headers: video.headers)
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
/// Now Playing, so a listener browsing a catalog's shelves had no sign that MVs exist at all. This row sits with
/// Liked Songs and My Playlists, always, and opens the songs the listener already knows — liked first, then
/// recently played — each one tap from its MV.
struct MusicVideosLink: View {

    var body: some View {
        RouteLink { MusicVideosView() } label: {
            HStack(spacing: MusicLayout.gap) {
                #if os(tvOS)
                Image(systemName: "music.note.tv")
                    .font(.system(size: MusicLayout.art * 0.42, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.accent.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                #else
                // A Kubai picture, as the Podcasts row beside it has (KubaiSymbols.settings).
                SettingsIcon(symbol: "play.rectangle.fill", tint: .pink, size: MusicLayout.art)
                    .accessibilityHidden(true)
                #endif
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
/// menu makes — a music source's own MV first, then the built-in catalog. The page asks after each song as it
/// shows, a few at a time, and a song the lookup confirms has no MV leaves the list (#10745): it used to sit
/// here until tapped, then say so. A lookup that merely failed confirms nothing, so its song stays.
struct MusicVideosView: View {
    @Environment(Store.self) private var store
    @State private var lookingID: String?
    /// Songs the lookup has confirmed have no MV, by track id; they are not listed.
    @State private var withoutVideo: Set<String> = []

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

    /// The listed songs: `tracks` without the ones confirmed to have no MV.
    private var shown: [MusicTrack] { tracks.filter { !withoutVideo.contains($0.id) } }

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
                if shown.isEmpty {
                    EmptyResults(symbol: "music.note.tv", title: L10n.text("No Music Videos Yet"),
                              message: tracks.isEmpty
                                  ? L10n.text("Like a song or play one, and it will show here, ready to watch its MV.")
                                  : L10n.text("None of these songs has a music video."))
                        .frame(minHeight: 320)
                } else {
                    ForEach(shown) { track in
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
        .task(id: tracks.map(\.id).joined(separator: "|")) { await confirmVideos(tracks) }
    }

    /// Asks after each song's MV, four at a time, removing the ones confirmed to have none as the answers
    /// land. Only a confirmed answer removes a song (`known` holds one only when a catalog answered): a
    /// lookup that failed leaves its song listed, to be asked again on the next visit.
    private func confirmVideos(_ tracks: [MusicTrack]) async {
        let pending = tracks.filter { !withoutVideo.contains($0.id) }
        guard !pending.isEmpty else { return }
        await withTaskGroup(of: String?.self) { group in
            var next = 0
            while next < min(4, pending.count) {
                let track = pending[next]; next += 1
                group.addTask { await Self.confirmedWithoutVideo(track) }
            }
            for await confirmed in group {
                if Task.isCancelled { group.cancelAll(); return }
                if let confirmed { withoutVideo.insert(confirmed) }
                if next < pending.count {
                    let track = pending[next]; next += 1
                    group.addTask { await Self.confirmedWithoutVideo(track) }
                }
            }
        }
    }

    /// The track's id when a catalog answered and named no MV for it; nil when it has one, or when no
    /// answer was kept (`known`'s outer nil) because the lookup failed.
    private static func confirmedWithoutVideo(_ track: MusicTrack) async -> String? {
        _ = await MusicVideoFinder.shared.video(for: track)
        if case .some(.none) = await MusicVideoFinder.shared.known(track) { return track.id }
        return nil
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
                if case .some(.none) = await MusicVideoFinder.shared.known(track) { withoutVideo.insert(track.id) }
                store.error = L10n.text("No music video was found for this song.")
            }
        }
    }
}

/// The newest music videos a music source lists, as a shelf on the Music page beside the catalogs' charts and
/// playlists: MVs had no shelf of their own, so a listener who had liked and played nothing yet had nothing to
/// watch. The source lists them (`getMusicVideos`) and hands out the address when one is chosen
/// (`getMusicVideo`); a shelf no source fills shows nothing at all, leaving no hole in the page.
struct MusicVideoShelf: View {
    @Environment(Store.self) private var store
    @State private var listings: [MusicVideoListing] = []
    @State private var lookingID: String?

    var body: some View {
        Group {
            if !listings.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: L10n.text("Latest Music Videos"))
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: MusicLayout.gap) {
                            ForEach(listings) { listing in card(listing) }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .task {
            if listings.isEmpty { listings = await MusicVideoFinder.shared.latest() }
        }
        .accessibilityIdentifier("music.videos.shelf")
    }

    private func card(_ listing: MusicVideoListing) -> some View {
        #if os(tvOS)
        let width: CGFloat = 320
        #else
        let width: CGFloat = 200
        #endif
        return Button { play(listing) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary)
                    AsyncImage(url: listing.artwork) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Image(systemName: "music.note.tv").foregroundStyle(.secondary)
                    }
                    if lookingID == listing.id { ProgressView() }
                }
                .frame(width: width, height: width * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(listing.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                Text(listing.artist).font(.subheadline).lineLimit(1).foregroundStyle(.secondary)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(lookingID != nil)
        .accessibilityIdentifier("music.videos.shelf.row")
        .accessibilityLabel(Text([listing.title, listing.artist].joined(separator: ", ")))
    }

    private func play(_ listing: MusicVideoListing) {
        guard lookingID == nil else { return }
        lookingID = listing.id
        let store = store
        Task { @MainActor in
            let track = MusicTrack(platform: .ext, songID: listing.id, title: listing.title,
                                   artists: listing.artist.isEmpty ? [] : [listing.artist], artwork: listing.artwork)
            let video = await MusicVideoFinder.shared.video(for: listing)
            lookingID = nil
            if let video {
                store.playMusicVideo(video, for: track)
            } else {
                store.error = L10n.text("No music video was found for this song.")
            }
        }
    }
}
