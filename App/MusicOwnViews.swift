import SwiftUI
import TVCore

/// The listener's own music in the app (#1863, #2256, #4817, #2120, #4860): their Subsonic-API servers and local
/// folders, as rows on the Music page under Liked Songs and Downloaded Songs, each opening a library page, and their
/// sections in Music Settings. Kept here, not on `Store`, since only Music uses it.
@MainActor @Observable final class MusicOwnModel {
    static let shared = MusicOwnModel()

    private(set) var servers: [MusicServer] = MusicServerLibrary.shared.servers
    private(set) var folders: [MusicLocalFolder] = MusicLocalLibrary.isAvailable ? MusicLocalLibrary.shared.folders : []
    private(set) var localSongs = 0
    /// While indexing: what was found and read so far.
    private(set) var scan: MusicLocalScanProgress?
    /// Bumped when the local index changed, so open pages read it again.
    private(set) var localRevision = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var synced: Set<String> = []
    /// The favorites of the open profile, for stars. Static, so setting it at launch opens no library.
    static weak var favorites: Favorites?

    private init() {
        observers.append(NotificationCenter.default.addObserver(forName: MusicServerLibrary.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MusicOwnModel.shared.servers = MusicServerLibrary.shared.servers }
        })
        guard MusicLocalLibrary.isAvailable else { return }
        observers.append(NotificationCenter.default.addObserver(forName: MusicLocalLibrary.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MusicOwnModel.shared.refreshLocal() }
        })
        Task { await refreshCount() }
    }

    /// Liking or unliking a song of a server stars or unstars it there.
    static func install(_ favorites: Favorites) {
        Self.favorites = favorites
        Favorites.musicToggled = { track, liked in
            if let ref = track.ids[.server] { MusicServerLibrary.shared.setStarred(ref, liked) }
        }
    }

    private func refreshLocal() {
        folders = MusicLocalLibrary.shared.folders
        localRevision += 1
        Task { await refreshCount() }
    }

    private func refreshCount() async {
        localSongs = await Task.detached(priority: .utility) { MusicLocalLibrary.shared.songCount }.value
    }

    /// Whether the Music page shows the local library's row.
    var showsLocal: Bool { MusicLocalLibrary.isAvailable && (localSongs > 0 || folders.contains { !$0.isDocuments }) }

    /// Indexes the folders: at once when asked, or when the last run was a while ago (a page opening). New and changed
    /// files only, so a run over an unchanged library is a walk through its folders.
    func scanLocal(force: Bool = false) async {
        guard MusicLocalLibrary.isAvailable, scan == nil || force else { return }
        scan = MusicLocalScanProgress()
        await MusicLocalLibrary.shared.scan(minimumInterval: force ? 0 : 600) { progress in
            Task { @MainActor in if !progress.finished { MusicOwnModel.shared.scan = progress } }
        }
        scan = nil
        folders = MusicLocalLibrary.shared.folders
        await refreshCount()
    }

    func addFolder(_ url: URL) throws {
        let folder = try MusicLocalLibrary.shared.add(url)
        folders = MusicLocalLibrary.shared.folders
        Task {
            await MusicLocalLibrary.shared.scan([folder.id]) { progress in
                Task { @MainActor in MusicOwnModel.shared.scan = progress.finished ? nil : progress }
            }
            scan = nil
            await refreshCount()
        }
    }

    func removeFolder(_ id: String) {
        MusicLocalLibrary.shared.remove(id)
        folders = MusicLocalLibrary.shared.folders
    }

    /// Liked Songs and the server's starred songs as one, once a launch per server, when its page opens.
    func syncStars(_ serverID: String) async {
        guard let favorites = Self.favorites, synced.insert(serverID).inserted else { return }
        let liked = favorites.musicTracks.filter { $0.ids[.server].flatMap(MusicServerRef.decode)?.server == serverID }
        do {
            let (like, unlike) = try await MusicServerLibrary.shared.syncStars(serverID, liked: liked)
            #if DEBUG && os(macOS)
            // An isolated Mac QA run still shares the listener's real defaults, where Liked Songs are kept.
            if UserDefaults.standard.bool(forKey: "qaIsolatedData") {
                Diagnostics.shared.record(.info, "music", "qa: stars would like \(like.count), unlike \(unlike.count)")
                return
            }
            #endif
            for track in like { favorites.setLiked(track, true) }
            for track in liked where track.ids[.server].map(unlike.contains) == true { favorites.setLiked(track, false) }
        } catch {
            synced.remove(serverID)
            Diagnostics.shared.record(.info, "music", "server stars not synced: \(error)")
        }
    }

    /// Why a song of the listener's own server or folder didn't play, in words.
    static func failure(_ error: MusicProviderError, track: MusicTrack) -> String {
        if let ref = track.ids[.server] {
            let name = MusicServerRef.decode(ref).flatMap { MusicServerLibrary.shared.server($0.server) }?.displayName ?? L10n.text("The music server")
            switch error {
            case .authRequired: return L10n.text("%@ didn't accept the user name or password. Check them in Music Settings.", name)
            case .noResource: return L10n.text("%@ no longer has this song.", name)
            case .network, .timeout: return L10n.text("Can't reach %@.", name)
            default: return L10n.text("%@ couldn't play this song.", name)
            }
        }
        // A song of Cloud Files (#7896): its drive by name.
        if track.ids[.cloud] != nil, let name = MusicCloudFiles.driveName(of: track) {
            switch error {
            case .authRequired: return L10n.text("Sign in to %@ to browse its files.", name)
            case .noResource: return L10n.text("This file is no longer in its folder.")
            case .network, .timeout: return L10n.text("Can't reach %@.", name)
            default: return L10n.text("%@ couldn't play this song.", name)
            }
        }
        if error == .noResource { return L10n.text("This file is no longer in its folder.") }
        return L10n.text("This file can't be played.")
    }
}

/// A row on the Music page, as Liked Songs' and Downloaded Songs' are: a tinted tile, a title and a count.
struct MusicOwnLinkLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: MusicLayout.gap) {
            Image(systemName: symbol)
                .font(.system(size: MusicLayout.art * 0.42, weight: .semibold)).foregroundStyle(.white)
                .frame(width: MusicLayout.art, height: MusicLayout.art)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                Text(detail).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// The servers' and the local library's rows on the Music page; nothing until one is set up in Music Settings.
struct MusicOwnLinks: View {
    var body: some View {
        let own = MusicOwnModel.shared
        ForEach(own.servers) { server in
            RouteLink { MusicServerView(serverID: server.id) } label: {
                MusicOwnLinkLabel(symbol: "server.rack", tint: Brand.indigo, title: server.displayName, detail: server.summary)
            }
            .glassRow()
            .accessibilityIdentifier("music.server.\(server.id)")
            .padding(.bottom, 20)
        }
        #if !os(tvOS)
        if own.showsLocal {
            RouteLink { MusicLocalView() } label: {
                MusicOwnLinkLabel(symbol: "folder.fill", tint: Brand.amber, title: MusicLocalView.title,
                                  detail: own.scan.map { L10n.text("Indexing… %lld songs found", $0.found) } ?? MusicCount.songs(own.localSongs))
            }
            .glassRow()
            .accessibilityIdentifier("music.local")
            .padding(.bottom, 20)
        }
        #endif
    }
}

/// A chip row choosing what a library page lists.
struct MusicOwnChips<Section: Hashable>: View {
    let sections: [Section]
    let name: (Section) -> String
    @Binding var selection: Section

    var body: some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(sections, id: \.self) { section in
                        Chip(title: name(section), selected: selection == section) { selection = section }
                    }
                }
            }.padding(.vertical, 4)
        }
        .padding(.bottom, 8)
        .tvFocusSection()
    }
}

/// An artist row: their name and what they have.
struct MusicOwnArtistRow<Destination: View>: View {
    let name: String
    let detail: String
    var artwork: URL? = nil
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        RouteLink(destination: destination) {
            HStack(spacing: MusicLayout.gap) {
                MusicArtwork(url: artwork, size: MusicLayout.art, symbol: "music.mic")
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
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

/// A label with its title, or its symbol alone (the title still read by VoiceOver).
struct TitledLabelStyle: LabelStyle {
    let titled: Bool
    func makeBody(configuration: Configuration) -> some View {
        if titled { Label(configuration) } else { Label(configuration).labelStyle(.iconOnly) }
    }
}

/// A page header's buttons with Play and Shuffle named where the row fits the page; on a narrower page Shuffle and
/// then Play show their symbols alone. A fixed-size row wider than an iPhone's page pushed the last buttons past the
/// edge, where they could be neither tapped nor scrolled to (a playlist's Select on an iPhone 15 Pro Max, as #5821
/// was on Liked Songs).
struct MusicHeaderButtonRow<Content: View>: View {
    @ViewBuilder let content: (_ playTitled: Bool, _ shuffleTitled: Bool) -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content(true, true).fixedSize()
            content(true, false).fixedSize()
            content(false, false).fixedSize()
            ScrollView(.horizontal, showsIndicators: false) {
                content(false, false).fixedSize()
            }
        }
    }
}

/// Play and Shuffle for a list of songs; a list longer than a queue takes the songs around the one started.
struct MusicOwnPlayButtons: View {
    @Environment(Store.self) private var store
    let tracks: [MusicTrack]
    let source: String

    var body: some View {
        HStack(spacing: 10) {
            Group {
                Button { store.music.play(Self.queue(tracks, start: 0, source: source)) } label: { Label(L10n.text("Play"), systemImage: "play.fill") }
                    .controlButton(prominent: true)
                Button { store.music.play(MusicQueue.shuffled(Array(tracks.shuffled().prefix(MusicCollections.trackLimit)), source: source)) } label: {
                    Label(L10n.text("Shuffle"), systemImage: "shuffle")
                }
                .controlButton()
            }
            .disabled(tracks.isEmpty)
        }
    }

    /// At most `MusicCollections.trackLimit` songs, from a little before `start`, so a queue of a large library stays
    /// small to keep and to save.
    static func queue(_ tracks: [MusicTrack], start: Int, source: String) -> MusicQueue {
        let limit = MusicCollections.trackLimit
        guard tracks.count > limit else { return MusicQueue(tracks: tracks, start: start, source: source) }
        let lower = max(0, min(start - 50, tracks.count - limit))
        return MusicQueue(tracks: Array(tracks[lower..<min(tracks.count, lower + limit)]), start: start - lower, source: source)
    }
}

/// A search field on a library page. iPhone and iPad pin a glass field (`musicLikedSearch`), as Liked Songs does; the
/// Mac takes the toolbar's; Apple TV a text field at the top of the page, which opens the system keyboard.
struct MusicOwnSearchField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        #if os(tvOS)
        TextField(prompt, text: $text)
            .autocorrectionDisabled()
            .padding(.bottom, 12)
        #endif
    }
}

extension View {
    @ViewBuilder func musicOwnSearch(text: Binding<String>, prompt: String) -> some View {
        #if os(iOS)
        musicLikedSearch(text: text, prompt: prompt)
        #elseif os(macOS)
        catalogSearchable(text: text, prompt: prompt, endsWhenIdle: true)
        #else
        self
        #endif
    }
}

/// Go to Artist for a song of the listener's own server or folder: the artist there, not in the catalogs.
enum MusicOwnArtistPage {
    @MainActor static func view(for track: MusicTrack, artist: String) -> AnyView? {
        if let ref = track.ids[.server], let server = MusicServerRef.decode(ref)?.server {
            return AnyView(MusicServerArtistView(serverID: server, artistID: nil, name: artist))
        }
        #if !os(tvOS)
        if track.ids[.local] != nil { return AnyView(MusicLocalArtistView(name: artist)) }
        #endif
        return nil
    }
}
