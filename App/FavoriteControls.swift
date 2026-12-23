import SwiftUI
import TVCore


extension View {
    /// The round badge of a control drawn on poster artwork (the heart, a card's details and remove buttons): one size
    /// and one dark plate for all of them, so a row of them reads as a set. Off, a 44-point plain hit area.
    @ViewBuilder func artworkBadge(_ on: Bool = true, fill: Color? = nil) -> some View {
        if on {
            #if os(tvOS)
            frame(width: 28, height: 28)
                .background(Circle().fill(fill ?? .black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                .contentShape(Circle())
            #else
            // Dark Liquid Glass where the system draws it, so the artwork shows through; a dark plate before it.
            frame(width: 30, height: 30)
                .glassOrFill(.regular.tint(fill ?? .black.opacity(0.25)), fill ?? .black.opacity(0.55), in: Circle())
                .environment(\.colorScheme, .dark)
                .shadow(color: .black.opacity(0.22), radius: 4, y: 1)
                .contentShape(Circle())
            #endif
        } else {
            frame(width: 44, height: 44)
        }
    }

    /// A favorite's menu on the Favorites page: Pin to Top and its folders (#7190, #1540), and Unlike, which is how
    /// Apple TV's remote removes it (it cannot reach a heart drawn on a card). `hasMenu`: the card has a menu of its own,
    /// which shows the same through `FavoriteMenuButton`.
    @ViewBuilder func favoriteMenu(_ item: FavoriteItem, name: String, hasMenu: Bool = false) -> some View {
        if hasMenu {
            self
        } else {
            contextMenu { FavoriteMenuButton(item: item, name: name) }
        }
    }
}

struct FavoriteMenuButton: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem
    let name: String
    var body: some View {
        let on = store.favorites.contains(item)
        // On the Favorites page, Pin to Top and the folders first.
        FavoriteShelfMenuItems(item: item)
        // A title, an episode or a file can go in a video playlist from wherever its menu is (#6024).
        VideoPlaylistMenuItems(item: item)
        // A saved film or episode, and a Continue Watching title (whose menu holds its film favorite), can be
        // looked up on every current source by its saved title (#8305, #6170, #3054): the way back when its
        // own source is gone, and a change of source when it is not. The title comes from the item, not the
        // menu's name, which for an episode is the episode's name.
        if store.subscription != nil {
            switch item {
            case .video(let video) where !video.videoName.isEmpty:
                Button(L10n.text("Search Sources"), menuIcon: "magnifyingglass") { store.searchVideos(video.videoName) }
            case .episode(let episode) where !episode.video.videoName.isEmpty:
                Button(L10n.text("Search Sources"), menuIcon: "magnifyingglass") { store.searchVideos(episode.video.videoName) }
            default:
                EmptyView()
            }
        }
        // A menu row is short: the title is already on the card it was opened from.
        Button(L10n.text(on ? "Unlike" : "Like"), systemImage: on ? "heart.slash" : "heart") {
            store.favorites.toggle(item)
        }
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", name) : L10n.text("Add %@ to favorites", name))
    }
}

/// A cloud favorite opens a directory as a directory, or plays a saved file as before.
struct FavoriteCloudOpener<Label: View>: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    let file: FavoriteCloudFile
    @ViewBuilder let label: () -> Label

    var body: some View {
        if file.isFolder == true, let drive = CloudFiles.drive(key: file.driveKey) {
            RouteLink {
                CloudFolderView(drive: drive, folder: file.fileID, name: file.fileName, parentTitle: file.folderName)
            } label: { label() }
        } else {
            Button {
                guard drag?.active != true else { return }
                if file.isFolder == true {
                    store.error = L10n.text("This file's drive is no longer in Cloud Files.")
                } else {
                    store.play(file)
                }
            } label: { label() }
        }
    }
}

/// The player's own Like (#6428): the same item the history row saves, so a title can be kept without leaving playback.
/// A live channel or a plain link has no history context, so no favorite to offer.
struct PlayerFavoriteButton: View {
    @Environment(Store.self) private var store
    let channel: Channel
    var body: some View {
        if let context = channel.historyContext {
            let item = context.favoriteItem()
            let on = store.favorites.contains(item)
            Button { store.favorites.toggle(item) } label: {
                Label(L10n.text(on ? "Unlike" : "Like"), menuIcon: on ? "heart.slash" : "heart")
            }
            .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", context.displayName) : L10n.text("Add %@ to favorites", context.displayName))
        }
    }
}

/// A control on poster artwork beside the heart: a white glyph on the same badge. A destructive one turns rose under
/// the pointer, so the warning color shows only when it is about to be pressed.
struct ArtworkBadgeButton: View {
    let symbol: String
    let label: String
    var destructive = false
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .artworkBadge(fill: destructive && hovering ? Brand.rose : nil)
        }
        .buttonStyle(.plain)
        #if !os(tvOS)
        .onHover { hovering = $0 }
        #endif
        .animation(.smooth(duration: 0.12), value: hovering)
        .accessibilityLabel(label).help(label)
    }
}
struct FavoriteHeartButton: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.selectsFavorites) private var selecting
    let item: FavoriteItem
    let name: String
    /// Draws a dark badge so the heart stays readable on poster artwork.
    var onArtwork = false
    /// An empty artwork heart stays hidden until this is true. A saved heart ignores it.
    var revealed = true
    var iconSize: CGFloat?
    @State private var heartScale: CGFloat = 1
    @State private var particleProgress: CGFloat = 0
    @State private var isCelebrating = false
    @State private var celebrationID = 0

    private static let particleColors: [Color] = [
        .red, .orange, .yellow, .green, .mint, .blue, .purple, .pink
    ]

    private var heartSize: CGFloat { onArtwork ? 14 : (iconSize ?? 20) }

    var body: some View {
        let on = store.favorites.contains(item)
        let shown = !selecting && (on || !onArtwork || revealed)
        Button {
            guard !isCelebrating else { return }
            store.favorites.toggle(item)
            if !on {
                startCelebration()
            }
        } label: {
            ZStack {
                if isCelebrating {
                    ForEach(Self.particleColors.indices, id: \.self) { index in
                        particle(index: index)
                    }
                }

                Image(systemName: on ? "heart.fill" : "heart")
                    .font(onArtwork ? .system(size: 14, weight: .semibold) : iconSize.map { .system(size: $0, weight: .semibold) } ?? .title3)
                    // The app's own heart colors, as every other heart draws them: rose when saved, white on artwork.
                    .foregroundStyle(on ? Brand.rose : (onArtwork ? Color.white : Color.secondary))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .scaleEffect(heartScale)
            }
            .artworkBadge(onArtwork)
        }
        .buttonStyle(.plain)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", name) : L10n.text("Add %@ to favorites", name))
        .task(id: celebrationID) {
            await runCelebration(id: celebrationID)
        }
        .onChange(of: item) { _, _ in
            cancelCelebration()
        }
        .onChange(of: on) { _, newValue in
            if !newValue {
                cancelCelebration()
            }
        }
        .onChange(of: reduceMotion) { _, newValue in
            if newValue {
                cancelCelebration()
            }
        }
        .onDisappear {
            cancelCelebration()
        }
    }

    private func particle(index: Int) -> some View {
        let angle = Double(index) * .pi / 4 - .pi / 2
        let distance = heartSize * (index.isMultiple(of: 2) ? 1.3 : 1.05)
        let size = max(4, heartSize * 0.34)
        return Circle()
            .fill(Self.particleColors[index])
            .frame(width: size, height: size)
            .scaleEffect(1 - particleProgress * 0.35)
            .offset(
                x: CGFloat(cos(angle)) * distance * particleProgress,
                y: CGFloat(sin(angle)) * distance * particleProgress
            )
            .opacity(Double(1 - particleProgress * particleProgress))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func startCelebration() {
        guard !reduceMotion, !isCelebrating else { return }
        heartScale = 1
        particleProgress = 0
        isCelebrating = true
        celebrationID += 1
    }

    private func cancelCelebration() {
        guard isCelebrating else { return }
        celebrationID += 1
        isCelebrating = false
        heartScale = 1
        particleProgress = 0
    }

    @MainActor
    private func runCelebration(id: Int) async {
        guard !Task.isCancelled, id == celebrationID, isCelebrating, !reduceMotion else { return }
        defer {
            if id == celebrationID {
                isCelebrating = false
                heartScale = 1
                particleProgress = 0
            }
        }

        withAnimation(.easeOut(duration: 0.09)) {
            heartScale = 0.8
        }
        guard await wait(milliseconds: 90, id: id) else { return }

        withAnimation(.easeOut(duration: 0.21)) {
            heartScale = 1.2
        }
        withAnimation(.easeOut(duration: 0.51)) {
            particleProgress = 1
        }
        guard await wait(milliseconds: 210, id: id) else { return }

        withAnimation(.easeInOut(duration: 0.3)) {
            heartScale = 1
        }
        _ = await wait(milliseconds: 300, id: id)
    }

    @MainActor
    private func wait(milliseconds: Int, id: Int) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(milliseconds))
        } catch {
            return false
        }
        return !Task.isCancelled && id == celebrationID && isCelebrating
    }
}

// MARK: The Favorites page's pins and folders (#7190, #1540, #1884)

/// What a favorite's menu on the Favorites page can ask of the page: naming a new folder for it. Nil off that page,
/// where the menus have no pins or folders. Apple TV has no naming (no text alerts on its pages): its folders are made
/// on an iPhone, iPad or Mac and arrive by iCloud.
struct FavoriteShelfActions {
    var newFolder: ((FavoriteItem) -> Void)?
}

extension EnvironmentValues {
    @Entry var favoritesShelf: FavoriteShelfActions? = nil
    /// The Favorites page is selecting (#8922): the cards' hearts make room for the ticks.
    @Entry var selectsFavorites = false
}

/// Has Watch Now's Favorites row show this folder instead of every favorite (#8396).
struct FavoriteHomeFolderToggle: View {
    @Environment(Store.self) private var store
    let folder: FavoriteFolder
    var body: some View {
        let favorites = store.favorites
        Toggle(L10n.text("Show on Watch Now"), menuIcon: "play.rectangle", isOn: Binding(
            get: { favorites.homeFolderID == folder.id }, set: { favorites.setHomeFolder($0 ? folder.id : nil) }))
            .accessibilityIdentifier("favorites.folder.watchNow")
    }
}

/// Keeps what kind of title a favorite is while its page is open (`FavoriteType`), for the Favorites page's By Type
/// order: the source's category says, else the TMDB match.
struct FavoriteTypeKeeper: ViewModifier {
    @Environment(Store.self) private var store
    let item: FavoriteItem
    let category: String?
    let details: TMDBMatch.Details?
    func body(content: Content) -> some View {
        let saved = store.favorites.contains(item)
        content.task(id: "\(saved)|\(category ?? "")|\(details?.id ?? 0)") {
            guard saved, let scope = item.watchScope,
                  let type = FavoriteType(category: category) ?? details.map(FavoriteType.init(details:)) else { return }
            store.favorites.setTypes([scope: type])
        }
    }
}

#if !os(tvOS)
/// A favorite's card while the page is selecting: the whole card is the tick's button, and what isn't picked is dimmed.
struct FavoriteSelectable: ViewModifier {
    let item: FavoriteItem
    @Binding var selected: Set<String>?
    /// Where the tick sits: on a poster's corner, or at the end of a row in the heart's place.
    let onArtwork: Bool
    var inset: CGFloat = 8

    func body(content: Content) -> some View {
        let selecting = selected != nil, on = selected?.contains(item.key) == true
        content
            .environment(\.selectsFavorites, selecting)
            .opacity(selecting && !on ? 0.6 : 1)
            .allowsHitTesting(!selecting)
            .accessibilityHidden(selecting)
            .overlay {
                if selecting {
                    Button { if on { selected?.remove(item.key) } else { selected?.insert(item.key) } } label: {
                        Color.clear
                            .overlay(alignment: onArtwork ? .topTrailing : .trailing) { mark(on).padding(inset) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("favorites.select.\(item.title)")
                }
            }
    }

    @ViewBuilder private func mark(_ on: Bool) -> some View {
        if onArtwork {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 24))
                .foregroundStyle(on ? Brand.onAccent : .white, on ? Brand.accent : .black.opacity(0.35))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        } else {
            SelectionMark(selected: on)
        }
    }
}
#endif

/// Pin to Top and the viewer's folders, in a favorite's menu on the Favorites page.
struct FavoriteShelfMenuItems: View {
    @Environment(Store.self) private var store
    @Environment(\.favoritesShelf) private var shelf
    let item: FavoriteItem
    var body: some View {
        // The saved item: a live room is saved under its address, and its menu may hold a newer copy of the channel.
        if let shelf, let saved = store.favorites.items.first(where: { $0.matches(item) }) {
            let favorites = store.favorites
            if favorites.isPinned(saved) {
                Button(L10n.text("Unpin"), menuIcon: "pin") { withAnimation(.smooth) { favorites.unpin(saved) } }
            } else {
                Button(L10n.text("Pin to Top"), menuIcon: "pin") { withAnimation(.smooth) { favorites.pin(saved) } }
                    .accessibilityIdentifier("favorites.pin")
            }
            #if os(tvOS)
            // Apple TV's menus don't nest: one row per folder.
            ForEach(favorites.folders) { folder in
                if favorites.isInFolder(saved, folder.id) {
                    Button(L10n.text("Remove from “%@”", folder.name), menuIcon: "folder.badge.minus") {
                        favorites.setItem(saved, inFolder: folder.id, false)
                    }
                } else {
                    Button(L10n.text("Add to “%@”", folder.name), menuIcon: "folder") { favorites.setItem(saved, inFolder: folder.id, true) }
                }
            }
            #else
            Menu(L10n.text("Add to Folder"), menuIcon: "folder") {
                ForEach(favorites.folders) { folder in
                    Toggle(folder.name, menuIcon: "folder", isOn: Binding(get: { favorites.isInFolder(saved, folder.id) },
                                                                        set: { favorites.setItem(saved, inFolder: folder.id, $0) }))
                }
                if let newFolder = shelf.newFolder {
                    if !favorites.folders.isEmpty { Divider() }
                    Button(L10n.text("New Folder…"), menuIcon: "folder.badge.plus") { newFolder(saved) }
                }
            }
            .accessibilityIdentifier("favorites.addToFolder")
            #endif
        }
    }
}

#if !os(tvOS)
/// How big the Favorites page draws its posters (#4469): Medium is the usual three to a row on a phone, Large two.
enum FavoritePosterSize: String, CaseIterable, Identifiable {
    case large, medium
    static let key = "favorites.posterSize"
    var id: String { rawValue }
    var columns: [GridItem] {
        [GridItem(.adaptive(minimum: self == .large ? Layout.posterMin * 1.45 : Layout.posterMin), spacing: Layout.gridSpacing, alignment: .top)]
    }
}

/// Naming a folder of favorites: a new one or one being renamed.
enum FavoriteFolderNaming: Identifiable {
    /// A new one, with the favorites it was made for: one from its menu, the page's selected ones, or none.
    case new([FavoriteItem])
    case rename(FavoriteFolder)
    var id: String {
        switch self {
        case .new(let items): "new." + items.map(\.key).joined(separator: ",")
        case .rename(let folder): "rename." + folder.id
        }
    }
}

/// The alert that names a new folder of favorites or renames one. A new folder is handed to `created` with the favorites
/// put in it, so the page can show an empty one, or finish selecting.
struct FavoriteFolderNamer: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var naming: FavoriteFolderNaming?
    var created: ((String, [FavoriteItem]) -> Void)? = nil
    @State private var name = ""
    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField(L10n.text("Name"), text: $name)
                    .onChange(of: name) { _, value in
                        if value.count > Favorites.maxFolderNameLength { name = String(value.prefix(Favorites.maxFolderNameLength)) }
                    }
                Button(L10n.text("Cancel"), role: .cancel) {}
                Button(L10n.text(isNew ? "Create" : "Rename"), action: commit)
            } message: {
                if isNew { Text(L10n.text("Put favorites in it from their menus, then pick it above the list.")) }
            }
            .onChange(of: naming?.id) {
                if case .rename(let folder) = naming { name = folder.name } else { name = "" }
                #if DEBUG
                if case .new = naming, let typed = UserDefaults.standard.string(forKey: "qaNewGroupName") { name = typed }
                #endif
            }
    }

    private var isNew: Bool { if case .new = naming { true } else { false } }
    private var title: String { L10n.text(isNew ? "New Folder" : "Rename Folder") }

    private func commit() {
        switch naming {
        case .new(let items):
            if let id = withAnimation(.smooth, { store.favorites.createFolder(named: name, with: items) }) { created?(id, items) }
        case .rename(let folder): store.favorites.renameFolder(folder.id, to: name)
        case nil: break
        }
        naming = nil
    }
}

extension View {
    func favoriteFolderNaming(_ naming: Binding<FavoriteFolderNaming?>, created: ((String, [FavoriteItem]) -> Void)? = nil) -> some View {
        modifier(FavoriteFolderNamer(naming: naming, created: created))
    }
}
#endif

// MARK: Video playlists (#6024, #4690)

extension Store {
    /// Whether a playlist entry can play now: its source is in the subscription, or its drive in Cloud Files. One that
    /// can't is passed over when the playlist moves on by itself.
    func playsInPlaylist(_ item: FavoriteItem) -> Bool {
        switch item {
        case .video(let video): catalogClient(for: video) != nil
        case .episode(let episode): catalogClient(for: episode.video) != nil
        case .cloud(let file): file.isFolder != true && CloudFiles.drive(key: file.driveKey) != nil
        case .live, .music: false
        }
    }

    /// Plays the playlist in its order from entry `index` (Play All, Play from Here).
    func playVideoPlaylist(_ id: String, from index: Int = 0) {
        guard let item = videoPlaylists.start(id, at: index) else { return }
        playPlaylistEntry(item)
    }

    // MARK: Short-video feed

    /// Starts swiping through `items` (the titles of the list being browsed) from the title picked at
    /// `index`, playing it the way its favorite plays — or at `episode`, the episode picked on its page.
    /// The list keeps its order: swiping down reaches the titles before the pick, up the ones after it.
    /// The feed is the viewer's explicit choice: outside it, the player's slides keep setting brightness
    /// and volume as they do now.
    func startShortsFeed(_ items: [FavoriteItem], from index: Int = 0, episode: FavoriteEpisode? = nil) {
        guard let feed = ShortsFeed(items: items, startingAt: index, allowSingleTitle: episode != nil) else { return }
        shortsFeed = feed
        if let episode { play(episode) } else { playPlaylistEntry(feed.current) }
    }

    /// A title page's feed: this title at the episode picked, then the list it was reached from
    /// (`shortsFeedList`) after it — or its episodes alone when no list holds it. Returns whether it started.
    @discardableResult
    func startShortsFeed(title: FavoriteItem, episode: FavoriteEpisode) -> Bool {
        let list = shortsFeedList
        if let index = list.firstIndex(where: { $0.key == title.key }) {
            startShortsFeed(list, from: index, episode: episode)
        } else {
            startShortsFeed([title], episode: episode)
        }
        return shortsFeed != nil
    }

    /// Whether `channel` is the feed's current title, so the player's middle slide swipes the feed.
    func inShortsFeed(_ channel: Channel) -> Bool {
        shortsFeed?.plays(channel.historyContext) == true
    }

    /// Where a swipe from `channel` would go, for the player's label: the next or previous episode of this
    /// title first, and only at its ends the neighboring title. Nil outside the feed and at the feed's ends.
    func shortsFeedTarget(back: Bool, from channel: Channel) -> (target: ShortsFeed.Target, name: String)? {
        guard inShortsFeed(channel), let feed = shortsFeed else { return nil }
        switch shortsFeedStep(back: back, from: channel, feed: feed) {
        case .episode(let episode): return (back ? .previousEpisode : .nextEpisode, episode.name)
        case .title(let item): return (back ? .previousTitle : .nextTitle, Self.feedTitle(item))
        case .none: return nil
        }
    }

    private enum ShortsFeedStep {
        case episode(Episode)
        case title(FavoriteItem)
        case none
    }

    /// The step itself, by `ShortsFeed.target`: episodes within the title's line, titles across the list.
    private func shortsFeedStep(back: Bool, from channel: Channel, feed: ShortsFeed) -> ShortsFeedStep {
        var episodeIndex: Int?, episodeCount = 0
        if let catalog = catalog(for: channel), let context = channel.historyContext,
           let current = context.episode(in: catalog.video.episodes) {
            let line = catalog.playlist.episodes(for: current.flag)
            episodeIndex = line.firstIndex(of: current)
            episodeCount = line.count
        }
        switch ShortsFeed.target(back: back, episodeIndex: episodeIndex, episodeCount: episodeCount,
                                 hasNextTitle: feed.hasNext, hasPreviousTitle: feed.hasPrevious) {
        case .nextEpisode:
            return nextEpisode(after: channel).map(ShortsFeedStep.episode) ?? .none
        case .previousEpisode:
            return previousEpisode(before: channel).map(ShortsFeedStep.episode) ?? .none
        case .nextTitle, .previousTitle:
            return feed.neighbor(back: back).map(ShortsFeedStep.title) ?? .none
        case .none:
            return .none
        }
    }

    /// Swipes the feed from `channel`: the next or previous episode, crossing to the neighboring title at
    /// this title's ends. Returns whether it moved. Only while `channel` is still the one playing — the
    /// queue may already have moved an ended episode on, and stepping from the old one would skip.
    @discardableResult
    func stepShortsFeed(back: Bool, from channel: Channel) -> Bool {
        guard playing == channel, inShortsFeed(channel), var feed = shortsFeed else { return false }
        switch shortsFeedStep(back: back, from: channel, feed: feed) {
        case .episode(let episode):
            selectEpisode(episode, from: channel)
            return true
        case .title(let item):
            guard feed.step(back: back) != nil else { return false }
            shortsFeed = feed
            playShortsFeedTitle(item, back: back, from: channel, token: feed.token)
            return true
        case .none:
            return false
        }
    }

    /// An episode of the feed ended: the next episode plays, and at the title's last episode the next
    /// title — a feed moves on, without waiting for Auto-play Next, since entering it was the viewer's
    /// choice. False when this is not the feed playing, or the feed's last episode just ended.
    func advanceShortsFeed(after channel: Channel) -> Bool {
        stepShortsFeed(back: false, from: channel)
    }

    /// The neighboring title, starting where a swipe expects it: forward where Continue Watching has it,
    /// else its first episode (from what was readied ahead when that is ready); back at its last episode,
    /// so swiping down retraces what swiping up played.
    private func playShortsFeedTitle(_ item: FavoriteItem, back: Bool, from channel: Channel, token: UUID) {
        guard back, case .video(let video) = item, let client = catalogClient(for: video) else {
            if !back {
                Task { [weak self] in
                    guard let self, shortsFeed?.token == token else { return }
                    if await playShortsFeedAhead(item, from: channel) { return }
                    guard shortsFeed?.token == token, playing == channel else { return }
                    playPlaylistEntry(item)
                }
            } else {
                playPlaylistEntry(item)
            }
            return
        }
        Task { [weak self] in
            do {
                let detail = try await client.detail(video.videoID, cached: true)
                guard let self, shortsFeed?.token == token, playing == channel else { return }
                let playlist = EpisodePlaylist(detail.episodes)
                guard let flag = playlist.flags.first, let last = playlist.episodes(for: flag).last else {
                    playPlaylistEntry(item)
                    return
                }
                let resolved = try await client.playback(last)
                guard shortsFeed?.token == token, playing == channel else { return }
                playing = catalogChannel(resolved, video: detail, episode: last, client: client)
            } catch {
                guard let self, !(error is CancellationError), shortsFeed?.token == token, playing == channel else { return }
                playPlaylistEntry(item)
            }
        }
    }

    private static func feedTitle(_ item: FavoriteItem) -> String {
        switch item {
        case .video(let video): video.videoName
        case .episode(let episode): episode.video.videoName
        case .cloud(let file): file.fileName
        case .live(let channel): channel.name
        case .music(let track): track.title
        }
    }

    /// Plays one entry the way its favorite plays: an episode where it stopped, a Cloud Files file, a whole title from
    /// where Continue Watching has it, else from its first episode.
    func playPlaylistEntry(_ item: FavoriteItem) {
        switch item {
        case .episode(let episode): play(episode)
        case .cloud(let file):
            if file.isFolder != true { play(file) }
        case .video(let video): playTitle(video)
        case .live, .music: break
        }
    }

    private func playTitle(_ video: FavoriteVideo) {
        guard let client = catalogClient(for: video) else { searchMissingFavoriteSource(video.videoName); return }
        let scope = EpisodeSkipSettings.scope(origin: video.origin, source: video.sourceKey, video: video.videoID)
        if let watched = playbackHistory.entries.filter({ $0.context.id == scope }).max(by: { $0.updatedAt < $1.updatedAt }) {
            resume(watched)
            return
        }
        // Never watched: its first episode, found from its details. The answer is dropped when the viewer has since
        // played something else or started the playlist again.
        let token = videoPlaylists.run?.token
        let before = playing
        Task { [weak self] in
            do {
                let detail = try await client.detail(video.videoID, cached: true)
                guard let self, self.playing == before, token.map({ self.videoPlaylists.isCurrent($0) }) ?? true else { return }
                guard let first = detail.episodes.first else {
                    self.error = L10n.text("This title has no episodes to play.")
                    return
                }
                let context = PlaybackHistoryContext(origin: client.origin, site: client.site, video: detail, episode: first)
                self.resume(PlaybackHistoryEntry(context: context, position: 0, duration: 0, updatedAt: Date()))
            } catch {
                guard let self, !(error is CancellationError), self.playing == before else { return }
                self.error = L10n.text("Unable to resume playback: %@", error.localizedDescription)
            }
        }
    }

    /// Adds `item` to the playlist, saying why when it can't.
    func addToVideoPlaylist(_ item: FavoriteItem, _ id: String) {
        switch videoPlaylists.add(item, to: id) {
        case .added, .alreadyThere, .unsupported: break
        case .full: error = L10n.text("This video playlist is full.")
        case .notSaved: error = videoPlaylists.persistenceError ?? L10n.text("The playlist is too large to save.")
        }
    }

    /// A playlist named `Video Playlist`, `Video Playlist 2`…, holding `item`: menus have no room to type a name, and
    /// the Favorites page renames it.
    func newVideoPlaylist(with item: FavoriteItem) {
        guard videoPlaylists.playlists.count < VideoPlaylists.maxPlaylists else {
            error = L10n.text("You can have up to %d video playlists.", VideoPlaylists.maxPlaylists)
            return
        }
        if videoPlaylists.create(named: "", fallback: L10n.text("Video Playlist"), with: [item]) == nil {
            error = videoPlaylists.persistenceError ?? L10n.text("The playlist is too large to save.")
        }
    }
}

/// Add to Video Playlist in a title's, an episode's or a Cloud Files file's menu: a toggle per playlist, and a new
/// playlist holding it. Nothing for a live channel or a song.
struct VideoPlaylistMenuItems: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem
    var body: some View {
        if VideoPlaylists.accepts(item) {
            let lists = store.videoPlaylists
            #if os(tvOS)
            // Apple TV's menus don't nest: one row per playlist.
            ForEach(lists.playlists) { playlist in
                if lists.contains(item, in: playlist.id) {
                    Button(L10n.text("Remove from Video Playlist “%@”", playlist.name), menuIcon: "minus.circle") {
                        lists.remove(item.key, from: playlist.id)
                    }
                } else {
                    Button(L10n.text("Add to Video Playlist “%@”", playlist.name), menuIcon: "text.badge.plus") {
                        store.addToVideoPlaylist(item, playlist.id)
                    }
                }
            }
            Button(L10n.text("New Video Playlist"), menuIcon: "plus") { store.newVideoPlaylist(with: item) }
            #else
            Menu(L10n.text("Add to Video Playlist"), menuIcon: "text.badge.plus") {
                ForEach(lists.playlists) { playlist in
                    Toggle(playlist.name, menuIcon: "list.bullet.rectangle", isOn: Binding(
                        get: { lists.contains(item, in: playlist.id) },
                        set: { $0 ? store.addToVideoPlaylist(item, playlist.id) : lists.remove(item.key, from: playlist.id) }))
                }
                if !lists.playlists.isEmpty { Divider() }
                Button(L10n.text("New Video Playlist"), menuIcon: "plus") { store.newVideoPlaylist(with: item) }
            }
            .accessibilityIdentifier("videoPlaylists.add")
            #endif
        }
    }
}

/// A video playlist on the Favorites page: Play All, then its entries in the order they play. Each one plays the
/// playlist from there; its menu moves it or takes it out.
struct VideoPlaylistSection: View {
    @Environment(Store.self) private var store
    let playlist: VideoPlaylist
    /// Renames the playlist; nil on Apple TV, which has no text alerts on its pages.
    var rename: (() -> Void)?
    let deleted: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            HStack(spacing: 12) {
                SectionHeader(title: playlist.name)
                Spacer(minLength: 0)
                if !playlist.items.isEmpty {
                    Button { store.playVideoPlaylist(playlist.id) } label: {
                        Label(L10n.text("Play All"), systemImage: "play.fill").lineLimit(1).fixedSize()
                    }
                    .controlButton(prominent: true).tint(Brand.accent)
                    .accessibilityIdentifier("videoPlaylists.playAll")
                }
                Menu {
                    if let rename {
                        Button(L10n.text("Rename Video Playlist…"), menuIcon: "pencil", action: rename)
                    }
                    Button(L10n.text("Delete Video Playlist"), menuIcon: "trash", role: .destructive) {
                        withAnimation(.smooth) { deleted(); store.videoPlaylists.delete(playlist.id) }
                    }
                } label: {
                    Label(L10n.text("Edit"), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .controlButton()
                .accessibilityIdentifier("videoPlaylists.edit")
            }
            if playlist.items.isEmpty {
                EmptyResults(symbol: "list.bullet.rectangle", title: L10n.text("No Videos in This Playlist"),
                             message: L10n.text("Add titles, episodes and Cloud Files videos from their menus. They play in this order."))
            } else {
                LazyVStack(alignment: .leading, spacing: Layout.cardSpacing) {
                    ForEach(Array(playlist.items.enumerated()), id: \.element.key) { index, item in
                        row(item, at: index)
                    }
                }
            }
        }
        .tvFocusSection()
    }

    private func row(_ item: FavoriteItem, at index: Int) -> some View {
        let playable = store.playsInPlaylist(item)
        return Button { store.playVideoPlaylist(playlist.id, from: index) } label: {
            FileRowLabel(symbol: Self.symbol(item), tint: playable ? Brand.accent : .gray,
                         title: "\(index + 1). \(item.title)", subtitle: Self.detail(item))
        }
        .glassRow()
        .opacity(playable ? 1 : 0.55)
        .contextMenu {
            Button(L10n.text("Play from Here"), menuIcon: "play.fill") { store.playVideoPlaylist(playlist.id, from: index) }
            if index > 0 {
                Button(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") { move(item, to: 0) }
                Button(L10n.text("Move Up"), menuIcon: "arrow.up") { move(item, by: -1) }
            }
            if index < playlist.items.count - 1 {
                Button(L10n.text("Move Down"), menuIcon: "arrow.down") { move(item, by: 1) }
            }
            Button(L10n.text("Remove from Video Playlist"), menuIcon: "minus.circle", role: .destructive) {
                withAnimation(.smooth) { store.videoPlaylists.remove(item.key, from: playlist.id) }
            }
        }
        .accessibilityIdentifier("videoPlaylists.item.\(index)")
    }

    private func move(_ item: FavoriteItem, to position: Int) {
        withAnimation(.smooth) { _ = store.videoPlaylists.move(item.key, in: playlist.id, to: position) }
    }

    private func move(_ item: FavoriteItem, by offset: Int) {
        withAnimation(.smooth) { _ = store.videoPlaylists.move(item.key, in: playlist.id, by: offset) }
    }

    private static func symbol(_ item: FavoriteItem) -> String {
        switch item {
        case .video: "film"
        case .episode: "play.rectangle"
        case .cloud: "cloud"
        case .live, .music: "questionmark"
        }
    }

    /// What tells the entry apart: an episode's name, the source or drive it plays from.
    private static func detail(_ item: FavoriteItem) -> String {
        switch item {
        case .episode(let episode): [episode.episodeName, episode.video.sourceName].filter { !$0.isEmpty }.joined(separator: " · ")
        case .video(let video): video.sourceName
        case .cloud(let file): CloudFiles.drive(key: file.driveKey)?.name ?? file.driveKey
        case .live, .music: ""
        }
    }
}

#if !os(tvOS)
/// Naming a video playlist: a new, empty one, or one being renamed.
enum VideoPlaylistNaming: Identifiable {
    case new
    case rename(VideoPlaylist)
    var id: String {
        switch self {
        case .new: "new"
        case .rename(let playlist): "rename." + playlist.id
        }
    }
}

/// The alert that names a new video playlist or renames one. A new playlist is handed to `created`, so the page can
/// show it.
struct VideoPlaylistNamer: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var naming: VideoPlaylistNaming?
    var created: ((String) -> Void)? = nil
    @State private var name = ""
    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField(L10n.text("Name"), text: $name)
                    .onChange(of: name) { _, value in
                        if value.count > VideoPlaylists.maxNameLength { name = String(value.prefix(VideoPlaylists.maxNameLength)) }
                    }
                Button(L10n.text("Cancel"), role: .cancel) {}
                Button(L10n.text(isNew ? "Create" : "Rename"), action: commit)
            } message: {
                if isNew { Text(L10n.text("Add titles, episodes and Cloud Files videos from their menus. They play in this order.")) }
            }
            .onChange(of: naming?.id) {
                if case .rename(let playlist) = naming { name = playlist.name } else { name = "" }
            }
    }

    private var isNew: Bool { if case .new = naming { true } else { false } }
    private var title: String { L10n.text(isNew ? "New Video Playlist" : "Rename Video Playlist") }

    private func commit() {
        switch naming {
        case .new:
            if store.videoPlaylists.playlists.count >= VideoPlaylists.maxPlaylists {
                store.error = L10n.text("You can have up to %d video playlists.", VideoPlaylists.maxPlaylists)
            } else if let id = store.videoPlaylists.create(named: name, fallback: L10n.text("Video Playlist")) {
                created?(id)
            } else {
                store.error = store.videoPlaylists.persistenceError ?? L10n.text("The playlist is too large to save.")
            }
        case .rename(let playlist): store.videoPlaylists.rename(playlist.id, to: name)
        case nil: break
        }
        naming = nil
    }
}

extension View {
    func videoPlaylistNaming(_ naming: Binding<VideoPlaylistNaming?>, created: ((String) -> Void)? = nil) -> some View {
        modifier(VideoPlaylistNamer(naming: naming, created: created))
    }
}
#endif
