import SwiftUI
import TVCore

/// Ordered list of songs or MV listings playing sequentially in the video player (#10945).
struct MusicVideoQueue {
    enum Item: Equatable {
        case track(MusicTrack)
        case listing(MusicVideoListing)

        var title: String {
            switch self {
            case .track(let track): track.title
            case .listing(let listing): listing.title
            }
        }

        var track: MusicTrack {
            switch self {
            case .track(let track): track
            case .listing(let listing):
                MusicTrack(platform: .ext, songID: listing.id, title: listing.title,
                           artists: listing.artist.isEmpty ? [] : [listing.artist], artwork: listing.artwork)
            }
        }
    }

    var items: [Item]
    var index: Int
    var currentChannelID: String

    func neighbor(back: Bool) -> (index: Int, item: Item)? {
        let target = index + (back ? -1 : 1)
        guard items.indices.contains(target) else { return nil }
        return (target, items[target])
    }
}

extension Store {
    /// A song's music video in the video player (#3715), so a TV can sing along. The song stops as it does for any video;
    /// Now Playing closes first, as for a source's episode handed to the video player.
    func playMusicVideo(_ video: MusicVideo, for track: MusicTrack, queue: [MusicVideoQueue.Item] = [], at index: Int = 0) {
        let covered = music.presentsPlayer
        let origin = importOrigin
        #if os(iOS)
        if covered, playing != nil { return }
        let run = music.generation
        #endif
        music.presentsPlayer = false
        Diagnostics.shared.record(.info, "music", "music video \(video.quality ?? "-")")
        let channel = Channel(name: track.title, group: track.artistLine, url: video.url, logo: track.artwork, headers: video.headers)
        let nextQueue = queue.count > 1 && queue.indices.contains(index)
            ? MusicVideoQueue(items: queue, index: index, currentChannelID: channel.id)
            : nil
        Task { @MainActor [weak self] in
            #if os(iOS)
            if covered {
                guard let self, self.playing == nil, self.music.generation == run else { return }
                self.music.stopForMusicVideo(channel)
            }
            #endif
            // The video player can't open while Now Playing is still closing.
            if covered { try? await Task.sleep(for: .milliseconds(700)) }
            guard self?.importOrigin == origin else { return }
            #if os(iOS)
            if covered, self?.music.stoppedForMusicVideo(channel) != true { return }
            #endif
            guard let self, self.playing == nil else { return }
            self.musicVideoQueue = nextQueue
            self.playing = channel
        }
    }

    func musicVideoNeighbor(back: Bool, from channel: Channel) -> (index: Int, item: MusicVideoQueue.Item)? {
        guard let queue = musicVideoQueue, queue.currentChannelID == channel.id else { return nil }
        return queue.neighbor(back: back)
    }

    /// Resolves and plays the next (or previous) available MV in the active queue, skipping tracks without an MV (#10945).
    func stepMusicVideo(back: Bool, from channel: Channel) {
        guard !resolvingMusicVideo, let queue = musicVideoQueue, queue.currentChannelID == channel.id else { return }
        resolvingMusicVideo = true
        let direction = back ? -1 : 1
        Task { @MainActor [weak self] in
            defer { self?.resolvingMusicVideo = false }
            var cursor = queue.index + direction
            while queue.items.indices.contains(cursor) {
                let item = queue.items[cursor]
                let resolved: MusicVideo?
                switch item {
                case .track(let track): resolved = await MusicVideoFinder.shared.video(for: track)
                case .listing(let listing): resolved = await MusicVideoFinder.shared.video(for: listing)
                }
                guard let self, self.playing == channel else { return }
                if let video = resolved {
                    let track = item.track
                    let nextChannel = Channel(name: track.title, group: track.artistLine, url: video.url, logo: track.artwork, headers: video.headers)
                    self.musicVideoQueue = MusicVideoQueue(items: queue.items, index: cursor, currentChannelID: nextChannel.id)
                    self.music.musicVideoAdvanced(from: channel, to: nextChannel)
                    self.playing = nextChannel
                    return
                }
                cursor += direction
            }
            if let self, self.playing == channel {
                self.error = L10n.text("No music video was found for this song.")
            }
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
        Button {
            // The songs around it in Up Next, whose videos follow; a song that isn't in it plays its own only.
            let tracks = store.music.queue?.tracks ?? []
            let index = tracks.firstIndex { $0.id == track.id }
            store.playMusicVideo(video, for: track, queue: index == nil ? [] : tracks.map(MusicVideoQueue.Item.track), at: index ?? 0)
        } label: {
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
                let store = store, track = track, origin = store.importOrigin
                Task { @MainActor in
                    let video = await MusicVideoFinder.shared.video(for: track)
                    guard store.importOrigin == origin else { return }
                    if let video {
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
/// menu makes — a music source's own MV first, then the built-in catalog. The page asks after a song once its
/// row shows, two at a time and no more than `lookups` a visit, and a song the lookup confirms has no MV leaves the
/// list (#10745). A lookup that failed confirms nothing, so its song stays.
struct MusicVideosView: View {
    @Environment(Store.self) private var store
    @State private var lookingID: String?
    /// Songs the lookup has confirmed have no MV, by track id; they are not listed.
    @State private var withoutVideo: Set<String> = []
    @State private var asked: Set<String> = []
    @State private var asking = 0
    /// Every lookup asks a music service: a long list of liked songs must not become hundreds of requests.
    private static let lookups = 40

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
                    HStack(spacing: 8) {
                        Text(L10n.text("Tap a song to play its music video."))
                        if !shown.isEmpty {
                            Text("·")
                            Text(L10n.text("%lld Music Videos", Int64(shown.count))).monospacedDigit()
                        }
                    }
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
                        .task { await confirm(track) }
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

    /// Asks whether a song on screen has an MV, and takes it off the list when a catalog answered that it has none
    /// (`known` keeps only such answers).
    private func confirm(_ track: MusicTrack) async {
        while asking >= 2 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        guard !Task.isCancelled, asked.count < Self.lookups, asked.insert(track.id).inserted else { return }
        asking += 1
        defer { asking -= 1 }
        _ = await MusicVideoFinder.shared.video(for: track)
        // Scrolled away before the answer: asked again when it is back.
        if Task.isCancelled { asked.remove(track.id); return }
        if case .some(.none) = await MusicVideoFinder.shared.known(track) {
            withAnimation(ContinuousMotion.rows) { _ = withoutVideo.insert(track.id) }
        }
    }

    private func play(_ track: MusicTrack) {
        guard lookingID == nil else { return }
        lookingID = track.id
        let store = store, origin = store.importOrigin
        Task { @MainActor in
            let video = await MusicVideoFinder.shared.video(for: track)
            lookingID = nil
            guard store.importOrigin == origin else { return }
            if let video {
                let items = shown
                let idx = items.firstIndex(where: { $0.id == track.id }) ?? 0
                store.playMusicVideo(video, for: track, queue: items.map(MusicVideoQueue.Item.track), at: idx)
            } else {
                if case .some(.none) = await MusicVideoFinder.shared.known(track) { withoutVideo.insert(track.id) }
                guard store.importOrigin == origin else { return }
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
        let store = store, origin = store.importOrigin
        Task { @MainActor in
            let track = MusicTrack(platform: .ext, songID: listing.id, title: listing.title,
                                   artists: listing.artist.isEmpty ? [] : [listing.artist], artwork: listing.artwork)
            let video = await MusicVideoFinder.shared.video(for: listing)
            lookingID = nil
            guard store.importOrigin == origin else { return }
            if let video {
                let idx = listings.firstIndex(where: { $0.id == listing.id }) ?? 0
                store.playMusicVideo(video, for: track, queue: listings.map(MusicVideoQueue.Item.listing), at: idx)
            } else {
                store.error = L10n.text("No music video was found for this song.")
            }
        }
    }
}
