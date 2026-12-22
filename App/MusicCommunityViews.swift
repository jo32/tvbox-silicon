import SwiftUI
import TVCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: Music on Yingxia, on screen
// What the listener plays goes to the accounts server in batches (MusicListenReporter), for the Music page's Popular
// Songs and Popular Albums on Yingxia rows (MusicHotShelves), whose covers show their newest listeners' faces as
// Discover's covers do; and a playlist can be shared as a link (MusicPlaylistSharePage). Sources/TVCore/MusicCommunity.swift.

/// Sends the songs the listener plays to the accounts server, for the music charts. A song counts once it has played
/// 2% of its length, as a title does for its audience (WatchAudienceReporter.minimumProgress). Plays wait on the device
/// and go together: every few minutes at most, when enough have gathered, or when the app goes to the background; a
/// failed batch waits for the next. Never in Incognito or while signed out, only catalogs' songs, and nothing is kept
/// once the server says sharing is off.
@MainActor final class MusicListenReporter {
    static let shared = MusicListenReporter()

    /// Percent of the song: below it, a song skipped at once doesn't count.
    static let minimumProgress = WatchAudienceReporter.minimumProgress
    /// The oldest waiting play goes out after this long, with the rest.
    static let flushAfter: TimeInterval = 5 * 60
    /// Or once this many songs wait.
    static let flushCount = 20
    /// Waiting plays kept on the device at most (the oldest go first).
    static let keptLimit = 200
    private static let key = "musicListensPending"

    private let defaults: UserDefaults
    private(set) var pending: [MusicCommunity.Listen]
    private var sending = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pending = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([MusicCommunity.Listen].self, from: $0) } ?? []
    }

    /// From the player, once the song has played `minimumProgress` percent.
    func played(_ track: MusicTrack, at date: Date = Date()) {
        guard Incognito.shared.remembers, AccountStore.shared.signedIn, MusicCommunity.counts(track) else { return }
        let listen = MusicCommunity.Listen(track, at: date)
        if let index = pending.firstIndex(where: { $0.song == listen.song }) {
            pending[index].plays += 1
            pending[index].at = max(pending[index].at, listen.at)
            if pending[index].album == nil { pending[index].album = listen.album }
        } else {
            pending.append(listen)
        }
        if pending.count > Self.keptLimit { pending.removeFirst(pending.count - Self.keptLimit) }
        save()
        if pending.count >= Self.flushCount || isDue { flush() }
    }

    /// Whether the oldest waiting play has waited `flushAfter`.
    var isDue: Bool {
        guard let oldest = pending.map(\.at).min() else { return false }
        return Date().timeIntervalSince1970 - Double(oldest) >= Self.flushAfter
    }

    /// When the app comes back: plays left from before go once they are due.
    func flushIfDue() { if isDue { flush() } }

    /// Sends what waits, one batch at a time.
    func flush() {
        guard !sending, !pending.isEmpty, Incognito.shared.remembers, let token = AccountKeychain.token() else { return }
        sending = true
        let batch = Array(pending.prefix(MusicCommunity.listensPerRequest))
        Task {
            defer { sending = false }
            do {
                if try await MusicCommunity.report(batch, token: token) {
                    sent(batch)
                } else {
                    // Sharing is off: the server keeps nothing, so nothing waits for it.
                    pending.removeAll()
                    save()
                }
            } catch AccountService.Failure.signedOut {
                pending.removeAll()
                save()
            } catch {
                Diagnostics.shared.record(.debug, "music", "listens not sent: \(error.localizedDescription)")
            }
        }
    }

    /// Takes what was sent out of the waiting plays; plays of the same songs that came meanwhile stay.
    private func sent(_ batch: [MusicCommunity.Listen]) {
        for listen in batch {
            guard let index = pending.firstIndex(where: { $0.song == listen.song }) else { continue }
            if pending[index].plays <= listen.plays { pending.remove(at: index) } else { pending[index].plays -= listen.plays }
        }
        save()
    }

    private func save() {
        if pending.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: Self.key) }
    }
}

/// The music charts (`MusicCommunity.Popular`), kept on disk so the rows show at once on the next visit, and asked for
/// again every half hour at most (the server's answer changes no faster). The window is the listener's choice: today
/// (1 day) or this week (7 days), remembered; each window keeps its own kept answer, so switching back shows at once.
/// A week-long window over a small audience barely moves day to day, which read as a chart that never changes; the
/// day window turns over with each day's plays.
@MainActor @Observable final class MusicHotModel {
    static let shared = MusicHotModel()
    private(set) var popular: MusicCommunity.Popular?
    /// The chart window in days: 1 (today) or 7 (this week).
    private(set) var days: Int
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var restoredDays: Int?
    static let freshFor: TimeInterval = 30 * 60
    private static let daysKey = "music.popularDays"

    init() {
        days = UserDefaults.standard.object(forKey: Self.daysKey) == nil ? 7 : UserDefaults.standard.integer(forKey: Self.daysKey)
        if days != 1 && days != 7 { days = 7 }
    }

    nonisolated static func cacheKey(days: Int) -> String { AnswerCache.key("music", "popular", String(days)) }

    func setDays(_ newDays: Int) async {
        guard newDays != days else { return }
        days = newDays
        UserDefaults.standard.set(newDays, forKey: Self.daysKey)
        popular = nil
        await load(force: true)
    }

    func load(force: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let window = days
        if restoredDays != window {
            restoredDays = window
            let key = Self.cacheKey(days: window)
            if popular == nil { popular = await Task.detached(priority: .utility) { AnswerCache.shared.kept(MusicCommunity.Popular.self, for: key)?.value }.value }
        }
        let outcome = await AnswerCache.shared.refresh(Self.cacheKey(days: window), freshFor: popular == nil ? 0 : Self.freshFor, force: force) {
            try await MusicCommunity.popular(days: window, reload: true)
        }
        if case .fetched(let found) = outcome, found != popular, window == days { popular = found }
    }
}

/// Settings › Account › Audience › Show Popular Songs and Albums (#8357): on by default. Off, the Music page's
/// two Popular on Yingxia shelves aren't shown or asked for. Read in a view's body, it redraws when the switch
/// moves (StoredSetting's signal), as `audienceLineupsVisible` does.
enum MusicHotShelvesSetting {
    static let key = "music.showPopularShelves"
}

@MainActor var musicHotShelvesVisible: Bool {
    let store = UserDefaults.standard
    StoredSettingSignal.signal(for: MusicHotShelvesSetting.key, in: store).track()
    return store.object(forKey: MusicHotShelvesSetting.key) == nil ? true : store.bool(forKey: MusicHotShelvesSetting.key)
}

/// The Music page's Popular Songs and Popular Albums on Yingxia: what the most people played this week. Like Popular on
/// Yingxia on Discover, only for someone who has played something here, and left out while nobody has.
struct MusicHotShelves: View {
    @Environment(Store.self) private var store
    private let model = MusicHotModel.shared

    var body: some View {
        let popular = musicHotShelvesVisible && !store.music.library.history.isEmpty ? model.popular : nil
        VStack(alignment: .leading, spacing: 0) {
            if popular != nil {
                Picker(L10n.text("Popular Songs on Yingxia"), selection: Binding(get: { model.days }, set: { days in Task { await model.setDays(days) } })) {
                    Text(L10n.text("Today")).tag(1)
                    Text(L10n.text("This Week")).tag(7)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.bottom, MusicBrowseMetrics.sectionSpacing)
                .accessibilityIdentifier("music.hot.window")
            }
            if let songs = popular?.songs, !songs.isEmpty {
                MusicHotSongsShelf(songs: songs).padding(.bottom, MusicBrowseMetrics.sectionSpacing)
            }
            if let albums = popular?.albums.filter({ $0.info.collection != nil }), !albums.isEmpty {
                MusicHotAlbumsShelf(albums: albums).padding(.bottom, MusicBrowseMetrics.sectionSpacing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: musicHotShelvesVisible) { if musicHotShelvesVisible { await model.load() } }
    }

    static var songsTitle: String { L10n.text("Popular Songs on Yingxia") }
    static var albumsTitle: String { L10n.text("Popular Albums on Yingxia") }
}

/// The songs a row of covers plays, in chart order: those that name a catalog's entry.
private func playable(_ songs: [MusicCommunity.Popular.Song]) -> [(song: MusicCommunity.Popular.Song, track: MusicTrack)] {
    songs.compactMap { song in song.info.track.map { (song, $0) } }
}

private struct MusicHotSongsShelf: View {
    @Environment(Store.self) private var store
    let songs: [MusicCommunity.Popular.Song]

    var body: some View {
        let entries = playable(songs)
        let tracks = entries.map(\.track)
        let title = MusicHotShelves.songsTitle
        #if os(tvOS)
        let all = Route { AnyView(MusicHotSongsPage(songs: songs)) }
        WatchNowTVRail(title: title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.width, route: all), gutter: MusicBrowseMetrics.inset) {
            ForEach(Array(entries.enumerated()), id: \.element.song.key) { index, entry in
                Button { store.music.play(MusicQueue(tracks: tracks, start: index, source: title)) } label: {
                    WatchNowTVCover(title: entry.track.displayTitle, detail: entry.track.displayArtistLine, poster: entry.song.info.artwork,
                                    square: true, symbol: "music.note", faces: entry.song.summary)
                }
                .cardButton()
            }
        }
        .padding(.horizontal, -MusicBrowseMetrics.inset)
        #else
        VStack(alignment: .leading, spacing: MusicBrowseMetrics.headerSpacing) {
            MusicSectionLink(title: title) { MusicHotSongsPage(songs: songs) }
            ScrollStrip(overlayArrows: true, arrowCenter: MusicBrowseMetrics.cover / 2) {
                LazyHStack(alignment: .top, spacing: MusicBrowseMetrics.tileSpacing) {
                    ForEach(Array(entries.enumerated()), id: \.element.song.key) { index, entry in
                        MusicHotTile(title: entry.track.displayTitle, subtitle: entry.track.displayArtistLine, artwork: entry.song.info.artwork,
                                     symbol: "music.note", faces: entry.song.summary) {
                            store.music.play(MusicQueue(tracks: tracks, start: index, source: title))
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("music.hot.songs")
        #endif
    }
}

private struct MusicHotAlbumsShelf: View {
    let albums: [MusicCommunity.Popular.Album]

    var body: some View {
        let title = MusicHotShelves.albumsTitle
        let collections = albums.compactMap { $0.info.collection }
        #if os(tvOS)
        let all = Route { AnyView(MusicCollectionsPage(title: title, collections: collections)) }
        WatchNowTVRail(title: title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.width, route: all), gutter: MusicBrowseMetrics.inset) {
            ForEach(albums) { album in
                if let collection = album.info.collection {
                    RouteLink { MusicCollectionView(collection: collection) } label: {
                        WatchNowTVCover(title: ContentText.display(collection.title), detail: collection.subtitle.map { ContentText.display($0) } ?? "",
                                        poster: collection.artwork, square: true, symbol: "square.stack", faces: album.summary)
                    }
                    .cardButton()
                }
            }
        }
        .padding(.horizontal, -MusicBrowseMetrics.inset)
        #else
        VStack(alignment: .leading, spacing: MusicBrowseMetrics.headerSpacing) {
            MusicSectionLink(title: title) { MusicCollectionsPage(title: title, collections: collections) }
            ScrollStrip(overlayArrows: true, arrowCenter: MusicBrowseMetrics.cover / 2) {
                LazyHStack(alignment: .top, spacing: MusicBrowseMetrics.tileSpacing) {
                    ForEach(albums) { album in
                        if let collection = album.info.collection {
                            MusicHotTile(title: ContentText.display(collection.title), subtitle: collection.subtitle.map { ContentText.display($0) } ?? "",
                                         artwork: collection.artwork, symbol: "square.stack", faces: album.summary, collection: collection)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("music.hot.albums")
        #endif
    }
}

#if !os(tvOS)
/// A cover with its newest listeners' faces in its corner, as Discover's covers have, and its title and artist under
/// it: a song plays, an album opens.
private struct MusicHotTile: View {
    let title: String
    let subtitle: String
    let artwork: URL?
    let symbol: String
    let faces: Audience.Summary
    var collection: MusicCollection? = nil
    var play: (() -> Void)? = nil
    @State private var hovering = false

    init(title: String, subtitle: String, artwork: URL?, symbol: String, faces: Audience.Summary, collection: MusicCollection? = nil,
         play: (() -> Void)? = nil) {
        self.title = title; self.subtitle = subtitle; self.artwork = artwork; self.symbol = symbol; self.faces = faces
        self.collection = collection; self.play = play
    }

    var body: some View {
        Group {
            if let collection {
                RouteLink { MusicCollectionView(collection: collection) } label: { label }
                    .contextMenu { MusicCollectionLikeButton(collection: collection) }
            } else {
                Button { play?() } label: { label }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 7) {
            MusicArtwork(url: artwork, size: MusicBrowseMetrics.cover, symbol: symbol)
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(hovering ? 0.12 : 0)) }
                .overlay(alignment: .bottomLeading) { MusicListenerFaces(summary: faces, size: Self.faceSize).padding(6) }
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Self.titleFont).foregroundStyle(.primary).lineLimit(1)
                Text(subtitle).font(Self.subtitleFont).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: MusicBrowseMetrics.cover, alignment: .leading)
        .contentShape(.rect)
    }

    #if os(iOS)
    private static let titleFont = Font.subheadline.weight(.medium), subtitleFont = Font.caption
    private static let faceSize: CGFloat = 22
    #else
    private static let titleFont = Font.system(size: 12, weight: .medium), subtitleFont = Font.system(size: 11)
    private static let faceSize: CGFloat = 20
    #endif
}
#endif

/// A cover's listeners: the newest three, turning through the rest, with a "+N" pill (AudienceStack); hidden with
/// Show Who Watched off, as on Discover.
struct MusicListenerFaces: View {
    let summary: Audience.Summary
    var size: CGFloat = 22

    var body: some View {
        if audienceLineupsVisible, !summary.people.isEmpty {
            AudienceStack(summary: summary, size: size, ring: .white.opacity(0.92))
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Every song on the chart, as a list: a row plays the chart from it.
struct MusicHotSongsPage: View {
    @Environment(Store.self) private var store
    let songs: [MusicCommunity.Popular.Song]

    var body: some View {
        let tracks = playable(songs).map(\.track)
        let title = MusicHotShelves.songsTitle
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(macOS)
                Text(title).font(.largeTitle.weight(.bold)).padding(.bottom, 8)
                #endif
                ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                    MusicTrackRow(track: track, number: index + 1) { store.music.play(MusicQueue(tracks: tracks, start: index, source: title)) }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }
}

// MARK: Sharing a playlist

/// The playlist page's menu item: opens the page that makes the playlist's link.
struct MusicPlaylistShareItem: View {
    let id: String
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        Button {
            openRoute?(Route { AnyView(MusicPlaylistSharePage(id: id)) })
        } label: {
            Label(L10n.text("Share Playlist…"), menuIcon: "square.and.arrow.up")
        }
        .accessibilityIdentifier("music.playlist.share")
    }
}

/// Shares a playlist as a link (yingxia-accounts POST /v1/me/playlists): its web page lists the songs, and opens them in
/// Yingxia to import. Asked for when the page opens; sharing the same playlist again updates its songs and keeps the
/// link. A page, not a sheet: a sheet on a pushed page hangs tvOS 27.
struct MusicPlaylistSharePage: View {
    let id: String
    @Environment(Store.self) private var store
    @State private var link: URL?
    @State private var failure: String?
    @State private var working = false
    @State private var copied = false
    @State private var stopped = false

    var body: some View {
        let playlist = store.playlists.playlists.first { $0.id == id }
        ScrollView {
            VStack(spacing: 22) {
                if let playlist {
                    VStack(spacing: 6) {
                        Text(playlist.name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                        Text(MusicCount.songs(min(playlist.tracks.count, MusicCommunity.playlistLimit))).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if !AccountStore.shared.signedIn {
                    note(L10n.text("Sign in under Settings › Account to share a playlist as a link."))
                } else if let link, !stopped {
                    shared(link)
                } else if let failure {
                    note(failure)
                    Button { Task { await share() } } label: { Label(L10n.text("Try Again"), menuIcon: "arrow.clockwise") }
                        .controlButton(prominent: true)
                } else if stopped {
                    note(L10n.text("The link no longer works."))
                } else {
                    ProgressView(L10n.text("Making the link…")).padding(.vertical, 30)
                }
                Text(L10n.text("Anyone with the link sees this playlist's songs and can import them into Yingxia. Sharing it again updates the songs and keeps the link."))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(L10n.text("Share Playlist"))
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        .task { if link == nil, AccountStore.shared.signedIn { await share() } }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520).padding(.vertical, 12)
    }

    @ViewBuilder private func shared(_ link: URL) -> some View {
        if let qr = ShareCardArt.qr(link) {
            Image(decorative: qr, scale: 1).interpolation(.none).resizable().frame(width: Self.qrSide, height: Self.qrSide)
                .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityHidden(true)
        }
        Text(link.absoluteString).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            #if !os(tvOS)
            .textSelection(.enabled)
            #endif
        #if !os(tvOS)
        HStack(spacing: 12) {
            ShareLink(item: link, subject: Text(store.playlists.playlists.first { $0.id == id }?.name ?? "")) {
                Label(L10n.text("Share Link"), menuIcon: "square.and.arrow.up")
            }
            .controlButton(prominent: true)
            .accessibilityIdentifier("music.playlist.shareLink")
            Button { copy(link) } label: { Label(copied ? L10n.text("Copied") : L10n.text("Copy Link"), menuIcon: "doc.on.doc") }
                .controlButton()
        }
        #endif
        Button(role: .destructive) { Task { await stopSharing() } } label: { Label(L10n.text("Stop Sharing"), menuIcon: "trash") }
            .controlButton()
            .disabled(working)
    }

    #if os(tvOS)
    private static let qrSide: CGFloat = 300
    #else
    private static let qrSide: CGFloat = 180
    #endif

    private func share() async {
        guard !working, let playlist = store.playlists.playlists.first(where: { $0.id == id }), let token = AccountKeychain.token() else { return }
        working = true
        failure = nil
        defer { working = false }
        do {
            let receipt = try await MusicCommunity.share(playlist, token: token)
            link = MusicCommunity.shareURL(playlist: receipt.id)
            stopped = false
        } catch {
            failure = error.localizedDescription
        }
    }

    private func stopSharing() async {
        guard let link, let token = AccountKeychain.token() else { return }
        working = true
        defer { working = false }
        do {
            try await MusicCommunity.unshare(link.lastPathComponent, token: token)
            stopped = true
            self.link = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    private func copy(_ link: URL) {
        #if os(iOS)
        UIPasteboard.general.url = link
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.absoluteString, forType: .string)
        #endif
        copied = true
    }
}
