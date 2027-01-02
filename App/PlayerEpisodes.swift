#if !os(tvOS)
import SwiftUI
import TVCore

/// The player's 选集 (#524): a button beside Previous and Next Episode that opens the video's episodes in a sheet
/// (`playerEpisodesSheet`). They were four menus deep in the player's ⋯ menu (⋯ › Episodes › line › episode), as a
/// list of bare names. `label` is the button's face in its row's style; nothing shows for a video of one episode.
struct PlayerEpisodesButton<Label: View>: View {
    let channel: Channel
    @Binding var isPresented: Bool
    @ViewBuilder let label: () -> Label
    @Environment(Store.self) private var store

    var body: some View {
        if PlayerEpisodesSheet.offered(for: channel, in: store) {
            Button(action: { isPresented = true }, label: label)
                .help(L10n.text("Episodes"))
                .accessibilityLabel(L10n.text("Episodes"))
                .accessibilityIdentifier("player.episodes")
        }
    }
}

extension View {
    /// The episodes sheet, on a view that stays while the player's controls come and go: on the button itself, the
    /// sheet closed whenever its row did.
    func playerEpisodesSheet(isPresented: Binding<Bool>, channel: Channel) -> some View {
        modifier(PlayerSheetPresentation(isPresented: isPresented) { PlayerEpisodesSheet(channel: channel).playerSheet() })
    }
}

/// A sheet over the player with the store handed in: the iPad app on a Mac presents a sheet from inside the player's
/// full-screen cover without the presenter's environment objects, and 选集 stopped the app there ("No Observable
/// object of type Store found", #1163).
struct PlayerSheetPresentation<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder let sheet: () -> Sheet
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) { sheet().environment(store).playerSheetSize() }
    }
}

extension View {
    /// On iPad the player's sheets are page-sized from iOS 18, as Now Playing already is (#3664): with only
    /// the phone detents a landscape iPad squeezed the picture aside and cut the Done button (#7431).
    @ViewBuilder fileprivate func playerSheetSize() -> some View {
        #if os(iOS)
        if #available(iOS 18, *), UIDevice.current.userInterfaceIdiom == .pad { presentationSizing(.page) } else { self }
        #else
        self
        #endif
    }
}

/// The video's episodes as its page shows them: the lines to choose from, then TMDB's stills and episode titles when
/// the page found the title on TMDB (the answer this device kept), else the page's tiles with the episodes' names.
/// Half the screen on a phone, so the picture stays in view; the episode playing is marked and scrolled to.
struct PlayerEpisodesSheet: View {
    let channel: Channel
    /// At the side of the picture (`PlayerPanelDock`): what closes it. Nil in a sheet.
    var undock: (() -> Void)? = nil
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    private func close() { if let undock { undock() } else { dismiss() } }
    @State private var tmdb = TMDBLookup()
    @State private var selectedFlag: String?
    /// The page of a long series shown (#1464); nil for the one with the episode playing.
    @State private var page: Int?
    /// The same 倒序 as the video's page.
    @AppStorage("episodesReversed") private var reversesEpisodes = false
    /// The same 选集封面 as the video's page.
    @AppStorage("episodesShowCovers") private var showsEpisodeCovers = false
    /// Settings › Playback: leave the fast lines out of the line picker (#4447).
    @StoredSetting(PlaybackLineFilter.hideFastKey) private var hideFastLines = false
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(PreferredCloudLine.orderKey) private var preferredCloudOrder = ""
    /// This sheet and the watch page's All sheet share a compact, image-free layout choice (#2071).
    @StoredSetting(EpisodeSheetLayoutButton.key, store: Profiles.shared.currentDefaults) private var listOnly = false
    /// The viewer chose an episode here: the sheet closes once it plays.
    @State private var picked = false
    /// The Other Seasons sheet (#7743): the player's 选集 can switch to another season of the same series.
    @State private var showsSeasons = false

    /// The Episodes button's symbol, which the player's wait also shows when another line may be faster.
    static let symbol = "rectangle.stack"

    /// A video of several episodes, or of several lines. A Cloud Files folder's files count too (#6320): Previous
    /// and Next already step through them, as they step through a saved show's episodes, but 选集 never offered
    /// the folder, so a local series could only be walked one file at a time.
    @MainActor static func offered(for channel: Channel, in store: Store) -> Bool {
        if channel.url.scheme == DownloadLibrary.scheme {
            return DownloadLibrary.shared.completedEpisodes(inShowOf: channel.url).count > 1
        }
        if let folder = store.folder(for: channel) { return folder.files.count > 1 }
        return (store.catalog(for: channel)?.video.episodes.count ?? 0) > 1
    }

    /// The episode playing now: the next one may have started by itself while the sheet was open.
    private var playing: Channel {
        store.playing.flatMap {
            $0.url.scheme == DownloadLibrary.scheme || store.folder(for: $0) != nil || store.catalog(for: $0) != nil ? $0 : nil
        } ?? channel
    }

    /// The episodes' watched marks (#7263), from the playing title's history entry, once per list.
    private func watchMarks(_ items: [Episode]) -> EpisodeWatchMarks {
        let context = playing.historyContext
        let entry = context.flatMap { context in store.playbackHistory.entries.first { $0.id == context.id } }
        return EpisodeWatchMarks(entry: entry, in: items, playing: context)
    }

    private var cachedEpisodes: [DownloadItem] {
        guard playing.url.scheme == DownloadLibrary.scheme else { return [] }
        return DownloadLibrary.shared.completedEpisodes(inShowOf: playing.url)
    }

    var body: some View {
        Group { if let undock { docked(undock) } else { sheet } }
            // The chosen episode is playing: the sheet has done its job.
            .onChange(of: store.playing) { _, _ in if picked { close() } }
            .task(id: store.catalog(for: playing)?.video.id) {
                guard playing.url.scheme != DownloadLibrary.scheme else { return }
                await lookUp()
            }
            .sheet(isPresented: $showsSeasons) {
                let origin = playing
                if let catalog = store.catalog(for: origin) {
                    SeasonsSheet(video: catalog.video, client: catalog.client, appColorScheme: nil,
                                 play: { video, episode in
                                     picked = true
                                     store.selectEpisode(episode, from: origin, season: video)
                                 }, open: nil, inPlayer: true)
                        .playerSheet()
                        .environment(store)
                }
            }
    }

    /// Under a small heading of its own, as the docked channel list: a navigation bar's page would cover the panel's glass.
    private func docked(_ close: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L10n.text("Episodes")).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                EpisodeSheetLayoutButton(listOnly: $listOnly).buttonStyle(DockedCircleStyle())
                Button(action: close) { PlayerIcon.image("xmark") }
                    .buttonStyle(DockedCircleStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L10n.text("Close"))
                    .accessibilityIdentifier("player.episodes.close")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            list.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var list: some View {
        if playing.url.scheme == DownloadLibrary.scheme {
            if cachedEpisodes.count > 1 {
                cachedContent(cachedEpisodes)
            } else {
                Color.clear.onAppear { close() }
            }
        } else if let folder = store.folder(for: playing), folder.files.count > 1 {
            folderContent(folder)
        } else if let catalog = store.catalog(for: playing) {
            content(catalog)
        } else {
            // The video stopped playing behind the sheet.
            Color.clear.onAppear { close() }
        }
    }

    private var sheet: some View {
        NavigationStack {
            list
                .navigationTitle(L10n.text("Episodes"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    #if os(iOS)
                    ToolbarItem(placement: .topBarLeading) { EpisodeSheetLayoutButton(listOnly: $listOnly) }
                    #else
                    ToolbarItem(placement: .automatic) { EpisodeSheetLayoutButton(listOnly: $listOnly) }
                    #endif
                    ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { close() } }
                }
        }
        .environment(\.glassControls, true)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 620, idealWidth: 720, minHeight: 460, idealHeight: 560)
        #endif
    }

    private func cachedContent(_ allItems: [DownloadItem]) -> some View {
        let current = allItems.first { $0.id == playing.url.host() }
        var seen = Set<String>()
        let allFlags = allItems.map(\.source.flag).filter { seen.insert($0).inserted }
        let cloudOrder = PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                                           rawOrder: preferredCloudOrder)
        let flags = PreferredCloudLine.ordered(PlaybackLineFilter.visible(allFlags, hideFast: hideFastLines), by: cloudOrder)
        let flag = PlaybackLineFilter.preferredFlag(allFlags, current: selectedFlag ?? current?.source.flag, hideFast: hideFastLines,
                                                    cloudOrder: cloudOrder) ?? ""
        let items = allItems.filter { $0.source.flag == flag }
        let pages = EpisodePages.pages(count: items.count)
        let index = current.flatMap { current in items.firstIndex { $0.id == current.id } }
        let shownPage = pages.isEmpty ? nil : min(page ?? EpisodePages.openingPage(holding: index, reversed: reversesEpisodes, in: pages), pages.count - 1)

        return ScrollView {
            EpisodePagesColumn {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(current?.title ?? playing.name).font(.headline).lineLimit(1)
                    Text("\(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button { reversesEpisodes.toggle(); page = nil } label: {
                        PlayerIcon.image("arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(reversesEpisodes ? Brand.accent : Color.secondary)
                            .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("Reverse Order"))
                    .accessibilityLabel(L10n.text("Reverse Order"))
                    .accessibilityAddTraits(reversesEpisodes ? .isSelected : [])
                }
                if flags.count > 1 {
                    SourceStrip(items: flags.map { .init(id: $0, name: $0.isEmpty ? L10n.text("Play") : $0) }, selection: flag) {
                        selectedFlag = $0; page = nil
                    }
                    .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                    .padding(.horizontal, -16)
                }
            } tabs: {
                if let shownPage { pageTabs(pages, shownPage) }
            } grid: {
                cachedGrid(shownPage.map { Array(items[pages[$0]]) } ?? items, current: current?.id)
            }
            .padding(16)
        }
        .modifier(OpensAtEpisode(current?.id, among: shownPage.map { items[pages[$0]] }.map { $0.map(\.id) } ?? items.map(\.id)))
        .id("cached|\(flag)|\(shownPage ?? -1)|\(listOnly)")
    }

    private func cachedGrid(_ items: [DownloadItem], current: String?) -> some View {
        let titles = Dictionary(items.map { ($0.id, EpisodeLabels.displayLabel(EpisodeRow.title($0.episode))) },
                                uniquingKeysWith: { first, _ in first })
        // Sized as the online sheet's tiles are (`grid`). The line is the strip above, as there, not a second line on
        // every tile.
        let short = titles.values.allSatisfy(Self.fitsShortTile)
        let rows = !short && items.contains { Self.overflowsCard(titles[$0.id] ?? $0.episode, withDetail: false) }
        let wide = short && titles.values.contains { $0.unicodeScalars.contains { $0.value >= 0x2E80 } }
        let minimum = wide ? Self.wideShortTile : short ? Self.shortTile : Self.longTile
        let shown = reversesEpisodes ? items.reversed() : items
        let columns = listOnly || rows ? [GridItem(.flexible(), alignment: .top)]
            : [GridItem(.adaptive(minimum: minimum), spacing: 8, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(shown) { item in
                let title = titles[item.id] ?? item.episode
                let isCurrent = item.id == current
                Button {
                    guard !isCurrent else { close(); return }
                    picked = true
                    store.playing = store.savedChannel(item)
                } label: {
                    if listOnly {
                        FullEpisodeListLabel(name: item.episode, detail: nil, current: isCurrent, loading: false, download: nil, watch: .unwatched)
                    } else {
                        EpisodeCell(title: title, detail: nil, current: isCurrent, loading: false, compact: short, whole: rows)
                    }
                }
                .buttonStyle(.plain)
                .id(item.id)
                .accessibilityLabel(item.episode)
                .accessibilityValue(item.source.flag)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityIdentifier("player.episodes.cached.\(item.id)")
            }
        }
        .scrollTargetLayout()
    }

    /// A Cloud Files folder's files (#6320), as `cachedContent` lists a saved show's episodes: the folder's name,
    /// 倒序, pages for a long folder, and the file playing marked. Picking one plays it as the folder's page does,
    /// resuming where it was left.
    private func folderContent(_ folder: CloudFilesFolder) -> some View {
        let items = folder.files
        let current = playing.historyContext?.episodeID
        let pages = EpisodePages.pages(count: items.count)
        let index = current.flatMap { current in items.firstIndex { $0.id == current } }
        let shownPage = pages.isEmpty ? nil : min(page ?? EpisodePages.openingPage(holding: index, reversed: reversesEpisodes, in: pages), pages.count - 1)

        return ScrollView {
            EpisodePagesColumn {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(folder.name).font(.headline).lineLimit(1)
                    Text("\(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button { reversesEpisodes.toggle(); page = nil } label: {
                        PlayerIcon.image("arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(reversesEpisodes ? Brand.accent : Color.secondary)
                            .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("Reverse Order"))
                    .accessibilityLabel(L10n.text("Reverse Order"))
                    .accessibilityAddTraits(reversesEpisodes ? .isSelected : [])
                }
            } tabs: {
                if let shownPage { pageTabs(pages, shownPage) }
            } grid: {
                folderGrid(shownPage.map { Array(items[pages[$0]]) } ?? items, in: folder, current: current)
            }
            .padding(16)
        }
        .modifier(OpensAtEpisode(current, among: shownPage.map { items[pages[$0]] }.map { $0.map(\.id) } ?? items.map(\.id)))
        .id("folder|\(shownPage ?? -1)|\(listOnly)")
    }

    private func folderGrid(_ items: [CloudFile], in folder: CloudFilesFolder, current: String?) -> some View {
        let titles = Dictionary(items.map { ($0.id, EpisodeLabels.displayLabel(EpisodeRow.title($0.name))) },
                                uniquingKeysWith: { first, _ in first })
        // Sized as the cached sheet's tiles are (`cachedGrid`).
        let short = titles.values.allSatisfy(Self.fitsShortTile)
        let rows = !short && items.contains { Self.overflowsCard(titles[$0.id] ?? $0.name, withDetail: false) }
        let wide = short && titles.values.contains { $0.unicodeScalars.contains { $0.value >= 0x2E80 } }
        let minimum = wide ? Self.wideShortTile : short ? Self.shortTile : Self.longTile
        let shown = reversesEpisodes ? items.reversed() : items
        let columns = listOnly || rows ? [GridItem(.flexible(), alignment: .top)]
            : [GridItem(.adaptive(minimum: minimum), spacing: 8, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(shown) { file in
                let title = titles[file.id] ?? file.name
                let isCurrent = file.id == current
                Button {
                    guard !isCurrent else { close(); return }
                    picked = true
                    store.playFile(file, in: folder)
                } label: {
                    if listOnly {
                        FullEpisodeListLabel(name: file.name, detail: nil, current: isCurrent, loading: false, download: nil, watch: .unwatched)
                    } else {
                        EpisodeCell(title: title, detail: nil, current: isCurrent, loading: false, compact: short, whole: rows)
                    }
                }
                .buttonStyle(.plain)
                .id(file.id)
                .accessibilityLabel(file.name)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityIdentifier("player.episodes.folder.\(file.id)")
            }
        }
        .scrollTargetLayout()
    }

    private func content(_ catalog: PlaybackCatalog) -> some View {
        let episodes = catalog.video.episodes
        var seen = Set<String>()
        let allFlags = episodes.map(\.flag).filter { seen.insert($0).inserted }
        let appOrder = PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                                         rawOrder: preferredCloudOrder)
        // The source's own order, else the app's (#7563).
        let rule = store.sourceLines.resolved(for: catalog.client, order: appOrder, hideFast: hideFastLines)
        let flags = PreferredCloudLine.ordered(PlaybackLineFilter.visible(allFlags, hideFast: rule.hideFast), by: rule.order)
        let current = playing.historyContext?.episode(in: episodes)
        let flag = PlaybackLineFilter.preferredFlag(allFlags, current: selectedFlag ?? current?.flag, hideFast: rule.hideFast,
                                                    cloudOrder: rule.order) ?? ""
        let items = episodes.filter { $0.flag == flag }
        let marks = watchMarks(items)
        // A long series in pages of 50 or 100, opening at the one with the episode playing (#1464).
        let pages = EpisodePages.pages(count: items.count)
        let index = current.flatMap { current in items.firstIndex { $0.id == current.id } }
        let shownPage = pages.isEmpty ? nil : min(page ?? EpisodePages.openingPage(holding: index, reversed: reversesEpisodes, in: pages), pages.count - 1)
        // TMDB's stills when its season lines up with most of the episodes and it has pictures, as on the page. While
        // TMDB hasn't answered, tiles with the episodes' numbers, also as on the page, so its stills fade into the same
        // tiles: even the answer this device kept arrives a moment after the sheet opens, and rows turning into tiles
        // then drew every tile at a row's width, shrinking, over the others.
        let tiles = !listOnly && (showsEpisodeCovers || !tmdb.episodeTiles(items, among: episodes).isEmpty || (tmdbPending(catalog) && items.count <= 60))
        return ScrollView {
            EpisodePagesColumn {
                header(catalog, title: SeasonTitles.title(catalog.video.name, following: flag, among: allFlags), count: items.count, offersCovers: !listOnly && items.count > 1 && !tmdbPending(catalog) && tmdb.episodeTiles(items, among: episodes).isEmpty)
                if flags.count > 1 {
                    SourceStrip(items: flags.map { .init(id: $0, name: $0.isEmpty ? L10n.text("Play") : $0) }, selection: flag) { line in
                        selectedFlag = line; page = nil
                        switchLine(to: line, episodes: episodes, current: current)
                    }
                    .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
                    .padding(.horizontal, -16)
                }
            } tabs: {
                if let shownPage { pageTabs(pages, shownPage) }
            } grid: {
                grid(shownPage.map { Array(items[pages[$0]]) } ?? items, among: episodes, tiles: tiles, labels: catalog.labels, details: catalog.details, current: current?.id,
                     marks: marks, poster: catalog.video.poster, posterHeaders: catalog.video.posterHeaders)
            }
            .padding(16)
        }
        // Why the chosen episode couldn't play, under the list whatever it is scrolled to. As a row over the grid it was out
        // of sight in a long series, and coming and going it moved the lazy rows, which left the list empty (#11871).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = store.episodeError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.bar)
                    .accessibilityIdentifier("player.episodes.error")
            }
        }
        // At the episode playing, as the page's All sheet opens (#1173): `scrollTo` from onAppear came before the lazy
        // grid was laid out and left a long series at episode 1 (#1380). A new layout under it (TMDB had nothing to
        // show) or another line opens at it again.
        .modifier(OpensAtEpisode(current?.id, among: shownPage.map { items[pages[$0]] }.map { $0.map(\.id) } ?? items.map(\.id)))
        .id("\(flag)|\(tiles)|\(shownPage ?? -1)|\(listOnly)")
    }

    /// Choosing another line (a quality such as P1 or P2) plays the same episode on it (#10535), instead of
    /// only browsing that line until an episode is tapped. The match is `EpisodePlaylist.alternates`': the
    /// exact name, else a unique episode number, else a single-episode film on both lines. No unique match
    /// plays nothing and the sheet stays open on the chosen line, so a switch never lands on a wrong episode.
    /// A season is not a mirror line: choosing one only browses it, as on the video's page (#5715).
    private func switchLine(to line: String, episodes: [Episode], current: Episode?) {
        guard let current, line != current.flag,
              !SeasonTitles.isSeasonChange(from: current.flag, to: line),
              let context = playing.historyContext,
              let same = EpisodePlaylist(episodes).alternates(for: context).first(where: { $0.flag == line })
        else { return }
        picked = true
        store.selectEpisode(same, from: playing)
    }

    /// The pages of a long series as a row of tabs, which `EpisodePagesColumn` keeps at the top of the sheet (#5013).
    private func pageTabs(_ pages: [Range<Int>], _ shownPage: Int) -> some View {
        EpisodePageTabs(pages: pages, selection: shownPage, reversed: reversesEpisodes) { page = $0 }
            .contentMargins(.horizontal, 16, for: .scrollContent).scrollClipDisabled()
            .padding(.horizontal, -16)
            .padding(.vertical, 6)
    }

    /// The title and how many episodes the line has, with 倒序 beside them as on the video's page.
    private func header(_ catalog: PlaybackCatalog, title: String, count: Int, offersCovers: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.headline).lineLimit(1)
            Text("\(count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if SeasonsButton.offered(for: catalog.video, episodes: count, site: catalog.client.site) {
                Button { showsSeasons = true } label: {
                    HStack(spacing: 3) {
                        Text(L10n.text("Other Seasons"))
                        PlayerIcon.image("chevron.down").font(.caption.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accent)
                    .frame(minHeight: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Other Seasons"))
                .accessibilityLabel(L10n.text("Other Seasons"))
                .accessibilityIdentifier("player.seasons")
            }
            if tmdb.details != nil { TMDBBadge() }
            if offersCovers {
                Button { showsEpisodeCovers.toggle() } label: {
                    PlayerIcon.image(showsEpisodeCovers ? "photo.fill" : "photo")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(showsEpisodeCovers ? Brand.accent : Color.secondary)
                        .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Episode Covers"))
                .accessibilityLabel(L10n.text("Episode Covers"))
                .accessibilityAddTraits(showsEpisodeCovers ? .isSelected : [])
                .accessibilityIdentifier("episodes.covers")
            }
            Button { reversesEpisodes.toggle(); page = nil } label: {
                PlayerIcon.image("arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(reversesEpisodes ? Brand.accent : Color.secondary)
                    .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.text("Reverse Order"))
            .accessibilityLabel(L10n.text("Reverse Order"))
            .accessibilityAddTraits(reversesEpisodes ? .isSelected : [])
        }
    }

    /// TMDB hasn't answered yet, or is still looking: the first moment of every sheet for a title it may know.
    private func tmdbPending(_ catalog: PlaybackCatalog) -> Bool {
        tmdb.phase == .looking || (tmdb.phase == .idle && TMDBLookup.applies(to: catalog.client.site))
    }

    private func grid(_ items: [Episode], among all: [Episode], tiles showsStills: Bool, labels: [Episode.ID: String], details: [Episode.ID: EpisodeFileInfo.Detail],
                      current: Episode.ID?, marks: EpisodeWatchMarks, poster: URL?, posterHeaders: [String: String]) -> some View {
        let stills = listOnly ? [:] : tmdb.episodes(items, among: all)
        let titles = Dictionary(items.map {
            ($0.id, EpisodeLabels.displayLabel(labels[$0.id] ?? EpisodeRow.title($0.name)))
        }, uniquingKeysWith: { first, _ in first })
        // 第1集, 01, 4K国语: small tiles. Longer titles: two-line cards. File names a card would cut short: a row
        // each, the whole name, because what tells two files of a film apart (HDR, the audio, the subtitles) is at the
        // end of the name, where a card's … was (#897).
        let short = titles.values.allSatisfy(Self.fitsShortTile)
        let rows = !showsStills && !short && titles.contains { Self.overflowsCard($0.value, withDetail: details[$0.key] != nil) }
        // A Chinese or Japanese character is about twice as wide as a digit: 第307集 needs a wider tile than 01 (#3153).
        let wide = short && titles.values.contains { $0.unicodeScalars.contains { $0.value >= 0x2E80 } }
        let minimum: CGFloat = showsStills ? Self.stillTile : wide ? Self.wideShortTile : short ? Self.shortTile : Self.longTile
        let shown = reversesEpisodes ? items.reversed() : items
        let columns = listOnly || rows ? [GridItem(.flexible(), alignment: .top)]
            : [GridItem(.adaptive(minimum: minimum), spacing: showsStills ? 12 : 8, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: showsStills ? 14 : 8) {
            ForEach(shown) { episode in
                let title = titles[episode.id] ?? episode.name
                let isCurrent = episode.id == current
                let loading = store.resolvingEpisode?.id == episode.id
                Button {
                    // The episode playing keeps playing.
                    guard !isCurrent else { close(); return }
                    picked = true
                    store.selectEpisode(episode, from: playing)
                } label: {
                    if showsStills {
                        TMDBEpisodeTile(name: title, info: stills[episode.id], detail: details[episode.id], current: isCurrent, loading: loading, width: nil,
                                        backdrops: tmdb.episodeBackdrops.isEmpty && showsEpisodeCovers
                                            ? [poster].compactMap { $0 } : tmdb.episodeBackdrops,
                                        backdropHeaders: tmdb.episodeBackdrops.isEmpty && showsEpisodeCovers ? posterHeaders : [:],
                                        watch: marks.state(episode.id), source: episode.name)
                    } else {
                        if listOnly {
                            FullEpisodeListLabel(name: episode.name, detail: details[episode.id], current: isCurrent, loading: loading,
                                                 download: nil, watch: marks.state(episode.id))
                        } else {
                            EpisodeCell(title: title, detail: details[episode.id], current: isCurrent, loading: loading, compact: short, whole: rows,
                                        watch: marks.state(episode.id))
                        }
                    }
                }
                .buttonStyle(.plain)
                .id(episode.id)
                .accessibilityLabel(episode.name)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .contextMenu { if labels[episode.id] != nil { Text(episode.name) } }
            }
        }
        .scrollTargetLayout()
        // Tiles that turn into rows or cards change at once: morphing, each tile shrank or grew across the others.
        .animation(nil, value: showsStills)
    }

    // Landscape fits more columns than portrait, so adaptive() shrinks each one toward its minimum: 76pt cut a
    // three-digit Chinese label to 第 3… (#3153). Labels in digits and Latin letters keep the small tile.
    #if os(macOS)
    private static let stillTile: CGFloat = 180, shortTile: CGFloat = 84, wideShortTile: CGFloat = 96, longTile: CGFloat = 220
    #else
    private static let stillTile: CGFloat = 160, shortTile: CGFloat = 76, wideShortTile: CGFloat = 96, longTile: CGFloat = 220
    #endif

    private static func fitsShortTile(_ title: String) -> Bool { title.count <= 6 || EpisodeCompactTiles.isShortTitle(title) }

    /// Whether a card at its narrowest shows less than the whole title: one line above the file's detail, two without
    /// it. A card's line holds about 26 Latin letters or digits, or 13 Chinese characters.
    static func overflowsCard(_ title: String, withDetail: Bool) -> Bool {
        title.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } > (withDetail ? 26 : 52)
    }

    /// TMDB's details as the video's page has them: the answer this device kept, else the same lookup the page runs.
    private func lookUp() async {
        guard let catalog = store.catalog(for: playing) else { return }
        let site = catalog.client.site
        guard TMDBLookup.applies(to: site) else { return }
        let key = TMDBMatchStore.key(source: site.key, video: catalog.video.id)
        let request = TMDBMatch.Request(video: catalog.video, listVideo: catalog.video,
                                        source: TMDBMatch.SourceRef(key: site.key, name: site.name))
        guard !TMDBMatch.labeledNotOnTMDB(request) else { tmdb.skip(); return }
        await tmdb.run(key: key, request: request)
    }
}

/// Toggle the expanded episodes sheet between its existing layout and rows without any preview artwork.
struct EpisodeSheetLayoutButton: View {
    static let key = "player.episodeSheet.listOnly"
    @Binding var listOnly: Bool
    private var title: String { L10n.text(listOnly ? "Grid View" : "List View") }

    var body: some View {
        Button { listOnly.toggle() } label: {
            PlayerIcon.image(listOnly ? "square.grid.2x2" : "list.bullet")
                .renderingMode(.template)
                .foregroundStyle(.primary)
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("episodes.sheet.layout")
    }
}

/// The round buttons over the episodes docked beside the picture, as the docked channel list's Close.
private struct DockedCircleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .frame(width: 30, height: 30)
            .background(.white.opacity(0.14), in: Circle())
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The sheet's column: the title and the lines, which scroll away, then the row of page tabs, which stays at the top of
/// the sheet while the grid's tiles scroll under it (#5013): two hundred episodes down, the row a viewer changes pages
/// with was a screenful above them.
///
/// The row has a backing only while it is pinned, so tiles don't show through the tabs; at rest it is a row of the
/// sheet like the ones above it, not a band across it. Pinned is told from where the rows are in the scroll view: at
/// rest the tabs sit one `spacing` under `above`, pinned they are further from it. A lazy stack drops `above` once it is
/// well off screen, which leaves its last place, off the top: still pinned. The places are kept out of the view's
/// state, so scrolling redraws nothing until the answer changes.
private struct EpisodePagesColumn<Above: View, Tabs: View, Grid: View>: View {
    @ViewBuilder let above: Above
    @ViewBuilder let tabs: Tabs
    @ViewBuilder let grid: Grid
    @State private var pin = EpisodePagesPin()

    var body: some View {
        LazyVStack(alignment: .leading, spacing: EpisodePagesPin.spacing, pinnedViews: [.sectionHeaders]) {
            VStack(alignment: .leading, spacing: EpisodePagesPin.spacing) { above }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { pin.above = $0 }
            Section {
                grid
            } header: {
                tabs
                    .background { EpisodePagesBacking(pin: pin) }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { pin.tabs = $0 }
            }
        }
    }
}

/// Where `EpisodePagesColumn`'s rows are in the scroll view, and so whether the tabs are pinned.
@Observable private final class EpisodePagesPin {
    static let spacing: CGFloat = 14
    @ObservationIgnored var above = -CGFloat.infinity { didSet { update() } }
    @ObservationIgnored var tabs: CGFloat = 0 { didSet { update() } }
    private(set) var pinned = false
    private func update() {
        let now = tabs > above + Self.spacing + 1
        if now != pinned { pinned = now }
    }
}

/// Blurs the tiles passing under the pinned tabs and lets them fade in below the row, as the sheet's title bar does
/// above it, instead of ending at a hard line. As wide as the sheet (the column's padding is taken back), and a little
/// taller than the row, for the fade.
private struct EpisodePagesBacking: View {
    let pin: EpisodePagesPin
    var body: some View {
        Rectangle().fill(.regularMaterial)
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.78), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .padding(.bottom, -10).padding(.horizontal, -16)
            .opacity(pin.pinned ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: pin.pinned)
            .allowsHitTesting(false)
    }
}

/// The pages of a long series (#1464) as a row of tabs, in the list's order: 1–50, 51–100…
struct EpisodePageTabs: View {
    let pages: [Range<Int>]
    let selection: Int
    /// 倒序: the last page first.
    let reversed: Bool
    let select: (Int) -> Void

    var body: some View {
        let order = reversed ? Array(pages.indices.reversed()) : Array(pages.indices)
        SourceStrip(items: order.map { .init(id: String($0), name: EpisodePages.title(pages[$0])) }, selection: String(selection)) {
            if let index = Int($0) { select(index) }
        }
        .accessibilityIdentifier("episodes.pages")
    }
}

/// An episode without TMDB's still: the page's tile (iPhone watch page), the one playing filled with the accent.
private struct EpisodeCell: View {
    let title: String
    /// Resolution and size from the file name (4K · 5.2G), or its badges, under the title.
    let detail: EpisodeFileInfo.Detail?
    let current: Bool
    let loading: Bool
    let compact: Bool
    /// A row of its own with the whole name, however many lines that takes (within reason), for file names.
    var whole = false
    /// Watched, or how far it got (#7263): a checkmark and a dimmed name, or a line along the foot.
    var watch: EpisodeWatchState = .unwatched
    /// A file name that wraps where its parts end. Left alone, Movie.2025.2160p.WEB-DL.H265 is one word that breaks
    /// only at its hyphen, leaving most of a line empty: a line may end after a dot or an underscore, and not at a hyphen.
    static func breakable(_ name: String) -> String {
        name.replacingOccurrences(of: ".", with: ".\u{200B}").replacingOccurrences(of: "_", with: "_\u{200B}")
            .replacingOccurrences(of: "-", with: "\u{2011}")
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: compact ? 4 : 6) {
            if loading { ProgressView().appControlSize(.small) }
            else if watch.isWatched { WatchedCheck() }
            VStack(alignment: compact ? .center : .leading, spacing: whole ? 3 : 1) {
                Text(whole ? Self.breakable(title) : title).lineLimit(whole ? 4 : compact || detail != nil ? 1 : 2)
                    // Smaller before it is cut: beside the checkmark a three-digit episode lost its number (#10284).
                    .minimumScaleFactor(compact ? 0.65 : 1)
                    .multilineTextAlignment(compact ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: whole)
                if let detail { EpisodeFileDetail(detail: detail) }
            }
            .opacity(watch.isWatched && !current ? 0.6 : 1)
        }
        .font(.subheadline.weight(current ? .semibold : .regular))
        .foregroundStyle(current ? Brand.onAccent : Color.primary)
        .tint(current ? Brand.onAccent : nil)
        .padding(.horizontal, compact ? 8 : 12).padding(.vertical, whole ? 10 : 0)
        .frame(maxWidth: .infinity, minHeight: compact ? 44 : 54, alignment: compact ? .center : .leading)
        .overlay(alignment: .bottom) {
            if let progress = watch.progress {
                EpisodeProgressLine(progress: progress).foregroundStyle(current ? Brand.onAccent : Color.primary)
                    .padding(.horizontal, compact ? 8 : 12).padding(.bottom, 5)
            }
        }
        .glassOrFill(current ? GlassStyle.regular.tint(Brand.accent).interactive() : .regular.interactive(),
                     current ? Brand.accent : Color.primary.opacity(0.06), in: shape)
        .contentShape(shape)
    }
}
#endif
