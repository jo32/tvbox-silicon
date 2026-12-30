#if os(tvOS)
import SwiftUI
import TVCore

/// The Apple TV player's 选集: a tab of the info panel (swipe down), as in the TV app. The lines (线路) in a row, and
/// under them the chosen line's episodes, the one playing marked and focused first. Choosing one plays it in the same
/// player. Drawn like the Danmaku tab beside it: white plates on a dark panel, no glass over the moving picture.
struct TVPlayerEpisodesPanel: View {
    let channel: Channel
    @Environment(Store.self) private var store
    @State private var selectedFlag: String?
    @FocusState private var focus: Focus?
    /// The show's TMDB match, as the details page kept it: the episodes' stills.
    @State private var tmdb = TMDBLookup()
    /// Settings › Playback: leave the fast lines out of the line picker (#4447).
    @StoredSetting(PlaybackLineFilter.hideFastKey) private var hideFastLines = false
    @StoredSetting(PreferredCloudLine.key) private var preferredCloudLine = PreferredCloudLine.standard.rawValue
    @StoredSetting(PreferredCloudLine.orderKey) private var preferredCloudOrder = ""

    private enum Focus: Hashable { case line(String), episode(Episode.ID) }

    /// The episode playing now: the next one may have started by itself while the panel was open.
    private var playing: Channel {
        store.playing.flatMap {
            $0.url.scheme == DownloadLibrary.scheme || store.catalog(for: $0) != nil ? $0 : nil
        } ?? channel
    }

    var body: some View {
        Group {
            if playing.url.scheme == DownloadLibrary.scheme {
                let items = DownloadLibrary.shared.completedEpisodes(inShowOf: playing.url)
                if items.count > 1 { cachedContent(items) } else { Color.clear }
            } else if let catalog = store.catalog(for: playing) {
                content(catalog).task(id: catalog.video.id) {
                    guard TMDBLookup.applies(to: catalog.client.site) else { return }
                    _ = await tmdb.prepare(key: TMDBMatchStore.key(source: catalog.client.site.key, video: catalog.video.id))
                }
            } else { Color.clear }
        }
        .tvPlayerStrip()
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
        let target = items.first(where: { $0.id == current?.id }) ?? items.first
        let title = current?.title ?? playing.name
        return VStack(alignment: .leading, spacing: 14) {
            if flags.count > 1 {
                HStack(alignment: .center, spacing: 28) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(title).font(.headline).lineLimit(1)
                        Text("\(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    lineChoices(flags, selected: flag, current: current?.source.flag)
                }
                .padding(.leading, 40)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(title).font(.headline).lineLimit(1)
                    Text("\(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.leading, 40)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 30) {
                        ForEach(items) { item in
                            let isCurrent = item.id == current?.id
                            Button {
                                guard !isCurrent else { return }
                                store.playing = store.savedChannel(item)
                            } label: {
                                TMDBEpisodeTile(name: EpisodeLabels.displayLabel(EpisodeRow.title(item.episode)), info: nil, detail: nil,
                                                current: isCurrent, loading: false, width: 250,
                                                backdrops: [item.poster].compactMap { $0 },
                                                backdropHeaders: item.posterHeaders, oneLine: true)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .tmdbCardButton()
                            .focused($focus, equals: .episode(item.id))
                            .id(item.id)
                            .accessibilityLabel(item.episode)
                            .accessibilityValue(item.source.flag)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 40).padding(.top, 10).padding(.bottom, 2)
                }
                .scrollClipDisabled()
                .focusSection()
                .onAppear { if let id = target?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: flag) { _, _ in
                    if let first = target {
                        proxy.scrollTo(first.id, anchor: .leading)
                    }
                }
            }
        }
        .padding(.top, 16).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .defaultFocus($focus, target.map { .episode($0.id) })
        .accessibilityIdentifier("player.episodes.panel")
    }

    private func lineChoices(_ flags: [String], selected: String, current: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(flags, id: \.self) { line in
                        Button { selectedFlag = line } label: {
                            HStack(spacing: 8) {
                                if line == current { PlayerIcon.image("speaker.wave.2.fill").font(.caption) }
                                Text(line.isEmpty ? L10n.text("Play") : line).lineLimit(1)
                            }
                        }
                        .buttonStyle(TVEpisodePlateStyle(selected: line == selected, capsule: true))
                        .focused($focus, equals: .line(line))
                        .id(line)
                    }
                }
                .padding(.trailing, 48).padding(.vertical, 8)
            }
            .scrollClipDisabled()
            .focusSection()
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
        }
    }

    /// The episodes' watched marks (#7263), from the playing title's history entry, once per list.
    private func watchMarks(_ items: [Episode]) -> EpisodeWatchMarks {
        let context = playing.historyContext
        let entry = context.flatMap { context in store.playbackHistory.entries.first { $0.id == context.id } }
        return EpisodeWatchMarks(entry: entry, in: items, playing: context)
    }

    private func content(_ catalog: PlaybackCatalog) -> some View {
        let episodes = catalog.video.episodes
        var seen = Set<String>()
        let allFlags = episodes.map(\.flag).filter { seen.insert($0).inserted }
        let cloudOrder = PreferredCloudLine.effectiveOrder(primary: PreferredCloudLine(rawValue: preferredCloudLine) ?? .standard,
                                                           rawOrder: preferredCloudOrder)
        let scope = SourcePreferenceScope(catalog.client)
        let hideFast = scope.flatMap { store.cloudSync?.hideFast(for: $0) } ?? hideFastLines
        let visible = PlaybackLineFilter.visible(allFlags, hideFast: hideFast)
        let source = scope.flatMap { store.cloudSync?.driveOrder(for: $0) }
        let flags = source?.ordered(visible) ?? PreferredCloudLine.ordered(visible, by: cloudOrder)
        let current = playing.historyContext?.episode(in: episodes)
        let flag = PlaybackLineFilter.preferredFlag(flags, current: selectedFlag ?? current?.flag, hideFast: false) ?? ""
        let items = episodes.filter { $0.flag == flag }
        let target = items.first(where: { $0.id == current?.id }) ?? items.first
        let marks = watchMarks(items)
        let titles = Dictionary(items.map {
            ($0.id, EpisodeLabels.displayLabel(catalog.labels[$0.id] ?? EpisodeRow.title($0.name)))
        }, uniquingKeysWith: { first, _ in first })
        // Pictures, as on the details page: TMDB's stills, else the show's backdrops (or the cover) with the number.
        let stills = tmdb.episodes(items, among: episodes)
        let backdrops = tmdb.episodeBackdrops.isEmpty ? [catalog.video.poster].compactMap { $0 } : tmdb.episodeBackdrops
        let backdropHeaders = tmdb.episodeBackdrops.isEmpty ? catalog.video.posterHeaders : [:]
        return VStack(alignment: .leading, spacing: 14) {
            // The lines (线路), when there are several, beside the title: the tab is a compact strip, as in other players.
            if flags.count > 1 || store.episodeError != nil {
            HStack(alignment: .center, spacing: 28) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(SeasonTitles.title(catalog.video.name, following: flag, among: allFlags)).font(.headline).lineLimit(1)
                    Text("\(items.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    if let error = store.episodeError {
                        Label(error, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .fixedSize()
                if flags.count > 1 {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 14) {
                                ForEach(flags, id: \.self) { line in
                                    Button { selectedFlag = line } label: {
                                        HStack(spacing: 8) {
                                            if line == current?.flag { PlayerIcon.image("speaker.wave.2.fill").font(.caption) }
                                            Text(line.isEmpty ? L10n.text("Play") : line).lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(TVEpisodePlateStyle(selected: line == flag, capsule: true))
                                    .focused($focus, equals: .line(line))
                                    .id(line)
                                }
                            }
                            .padding(.trailing, 48).padding(.vertical, 8)
                        }
                        .scrollClipDisabled()
                        // Up and Down move between the rows from anywhere, not only to a button straight above or below.
                        .focusSection()
                        .onAppear { proxy.scrollTo(flag, anchor: .center) }
                    }
                }
            }
            .padding(.leading, 40)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 30) {
                        ForEach(items) { episode in
                            let isCurrent = episode.id == current?.id
                            Button {
                                guard !isCurrent else { return }
                                store.selectEpisode(episode, from: playing)
                            } label: {
                                TMDBEpisodeTile(name: titles[episode.id] ?? episode.name, info: stills[episode.id], detail: catalog.details[episode.id],
                                                current: isCurrent, loading: store.resolvingEpisode?.id == episode.id, width: 250,
                                                backdrops: backdrops, backdropHeaders: backdropHeaders, oneLine: true, watch: marks.state(episode.id),
                                                source: episode.name)
                                    // Its whole 16:9 picture: the panel's height otherwise squeezed it to a stamp.
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .tmdbCardButton()
                            .focused($focus, equals: .episode(episode.id))
                            .id(episode.id)
                            .accessibilityLabel(episode.name)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 40).padding(.top, 10).padding(.bottom, 2)
                }
                .scrollClipDisabled()
                .focusSection()
                .onAppear { if let id = target?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: flag) { _, _ in
                    if let first = target { proxy.scrollTo(first.id, anchor: .leading) }
                }
            }
        }
        .padding(.top, 16).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .defaultFocus($focus, target.map { .episode($0.id) })
        .accessibilityIdentifier("player.episodes.panel")
    }
}

extension View {
    /// A tab of the Apple TV player's info panel as one Liquid Glass strip over the picture.
    func tvPlayerStrip() -> some View { modifier(TVPlayerStrip()) }
}

private struct TVPlayerStrip: ViewModifier {
    /// The width the rows are laid out at, never none: AVKit first lays the panel out without a width, and on an Apple TV a
    /// row that began that way stayed at none, so it showed no tile and jumped from one to the next (#8737). Until the
    /// panel has its own width, the screen's inside AVKit's margins.
    @State private var width = UIScreen.main.bounds.width - 160
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
        content
            .frame(width: width)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
            .glassSurface(.regular, in: shape)
            // The row scrolls under the glass's edges, not past them.
            .clipShape(shape)
    }
}

/// A line or an episode: a quiet plate, the chosen one brighter, the focused one white with black text.
struct TVEpisodePlateStyle: ButtonStyle {
    let selected: Bool
    let capsule: Bool
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, selected: selected, capsule: capsule) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let capsule: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: capsule ? 40 : 16, style: .continuous)
            configuration.label
                .font(capsule ? .system(size: 26, weight: .medium) : nil)
                .foregroundStyle(focused ? Color.black : Color.white)
                .tint(focused ? .black : .white)
                .padding(.horizontal, capsule ? 30 : 20).padding(.vertical, capsule ? 12 : 0)
                .background {
                    shape.fill(focused ? Color.white : Color.white.opacity(selected ? 0.32 : 0.12))
                }
                .scaleEffect(focused ? (configuration.isPressed ? 1.02 : 1.08) : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 14, y: 8)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}
/// The info panel's Channel List (#1010): the list the live channel was picked from, a group at a time, as a strip over
/// the picture like the Episodes tab.
struct TVPlayerChannelsPanel: View {
    let channel: Channel
    @Environment(Store.self) private var store
    @State private var selectedGroup: String?
    /// The replay strip, shown in place of the channels while open (#2386).
    @State private var replay: ProgrammeCatchupModel?

    /// The channel playing now, which may have changed while the panel was open.
    private var playing: Channel { store.playing ?? channel }

    var body: some View {
        Group {
            if let lineup = store.lineup(for: playing) ?? store.replayLineup(for: playing) { content(lineup) } else { Color.clear }
        }
        .environment(store.guide(for: playing))
        // The same strip as the Episodes tab, width seed included: this panel's rows are horizontal
        // scrollers in the same info panel, exposed to the same first-layout-without-a-width (#8737).
        .tvPlayerStrip()
    }

    private func content(_ lineup: LiveLineup) -> some View {
        let playing = playing
        let groups = lineup.groups
        let group = selectedGroup.flatMap { groups.contains($0) ? $0 : nil } ?? playing.group
        let items = groups.count > 1 ? lineup.channels.filter { $0.group == group } : lineup.channels
        return VStack(alignment: .leading, spacing: 14) {
            if let live = store.liveChannel(for: playing), let guide = store.guide(for: playing), ProgramCatchup.supports(live) || playing.replay != nil {
                // The days sit in this row, so the open strip takes only the channels' row: the info panel keeps the
                // height it was given when it opened.
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        if ProgramCatchup.supports(live) {
                            Button { replay = replay == nil ? ProgrammeCatchupModel(channel: live, guide: guide, line: 0) : nil } label: {
                                Label(L10n.text("Replay Programs"), systemImage: "clock.arrow.circlepath").lineLimit(1)
                            }
                            .buttonStyle(TVEpisodePlateStyle(selected: replay != nil, capsule: true))
                            .accessibilityIdentifier("live.programme-replay")
                        }
                        if playing.replay != nil {
                            Button { replay = nil; store.playing = live } label: {
                                Label(L10n.text("Back to Live"), systemImage: "dot.radiowaves.left.and.right").lineLimit(1)
                            }
                            .buttonStyle(TVEpisodePlateStyle(selected: false, capsule: true))
                        }
                        if let replay {
                            ForEach(replay.days, id: \.self) { day in
                                Button { replay.day = day } label: { Text(replay.title(of: day)).lineLimit(1) }
                                    .buttonStyle(TVEpisodePlateStyle(selected: day == replay.day, capsule: true))
                            }
                        }
                    }
                    .padding(.horizontal, 40).padding(.vertical, 8)
                }
                .scrollClipDisabled()
                .focusSection()
            }
            if let replay {
                TVProgrammeCatchupStrip(model: replay) { store.playing = $0 }
            }
            if replay == nil, groups.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            ForEach(groups, id: \.self) { value in
                                Button { selectedGroup = value } label: {
                                    Text(value.isEmpty ? L10n.text("Ungrouped") : value).lineLimit(1)
                                }
                                .buttonStyle(TVEpisodePlateStyle(selected: value == group, capsule: true))
                                .id(value)
                            }
                        }
                        .padding(.horizontal, 40).padding(.vertical, 8)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                    .onAppear { proxy.scrollTo(group, anchor: .center) }
                }
            }
            if replay == nil {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 20) {
                            ForEach(items) { item in
                                let current = item.id == playing.id
                                Button { if !current { store.playing = item } } label: {
                                    HStack(spacing: 16) {
                                        ChannelLogo(channel: item, size: 56)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name).font(.headline).lineLimit(1)
                                            NowOnText(channel: item).font(.caption).lineLimit(1).opacity(0.7)
                                        }
                                        if current { PlayerIcon.image("speaker.wave.2.fill").font(.caption) }
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                }
                                .buttonStyle(TVEpisodePlateStyle(selected: current, capsule: false))
                                .id(item.id)
                                .onAppear { if item.id == items.last?.id { Task { await store.loadMoreRooms(in: lineup) } } }
                                .accessibilityAddTraits(current ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 40).padding(.vertical, 10)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                    .onAppear { proxy.scrollTo(playing.id, anchor: .center) }
                    .onChange(of: group) { _, _ in if let first = items.first { proxy.scrollTo(first.id, anchor: .leading) } }
                }
            }
        }
        .padding(.vertical, 20)
    }
}

/// The channel list down the left of the playing picture (#8742, #6686, #6594): the groups in one column, the shown
/// group's channels in the next, opened by the remote's Select on the bare picture or from the transport bar. The info
/// panel's strip shows four channels at a time; this shows a screenful. Resting on a group shows its channels.
struct TVLiveChannelList: View {
    let channel: Channel
    let close: () -> Void
    @Environment(Store.self) private var store
    @State private var chosen: String?
    /// Another live source browsed inside the list without exiting the player (#11074).
    @State private var browsed: LiveLineup?
    @State private var browsedSource: LiveSource?
    @State private var browsedGuide: LiveGuide?
    @State private var loadingSource: String?
    @State private var browseFailed = false
    @State private var browseTask: Task<Void, Never>?
    @FocusState private var focus: Item?

    private enum Item: Hashable { case source(String), group(String), channel(String) }
    private struct SourceChoice: Identifiable {
        let id: String
        let name: String
        let source: LiveSource?
    }
    private static let baseID = "list:base"
    /// The viewer's favorites and recent channels stand above the playlist's groups (#10109), named apart from any group.
    private static func id(of shelf: Store.LiveShelf) -> String { "\u{1}" + shelf.rawValue }
    private static func shelf(_ id: String) -> Store.LiveShelf? { Store.LiveShelf.allCases.first { Self.id(of: $0) == id } }

    private var playing: Channel { store.playing ?? channel }
    private var playingSource: String { store.liveLineupSource ?? store.liveBase?.source?.id ?? Self.baseID }
    private var shownSource: String { browsed == nil ? playingSource : browsedSource?.id ?? Self.baseID }
    private var sourceChoices: [SourceChoice] {
        let base = store.liveBase.flatMap { $0.source == nil ? SourceChoice(id: Self.baseID, name: $0.lineup.title, source: nil) : nil }
        return (base.map { [$0] } ?? []) + store.liveSources.map { SourceChoice(id: $0.id, name: $0.name, source: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if sourceChoices.count > 1 { sourceStrip }
            HStack(spacing: 0) {
                // While a favorite plays, the groups are still those of the playlist watched before it.
                if let own = store.openLineup(for: playing) ?? store.replayLineup(for: playing) {
                    columns(browsed ?? (store.liveShelf == nil ? own : store.liveBase?.lineup ?? LiveLineup(title: "", channels: [])))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .leading) {
            // Dark behind the list, clear over the rest of the picture.
            LinearGradient(stops: [.init(color: .black.opacity(0.88), location: 0), .init(color: .black.opacity(0.8), location: 0.5),
                                   .init(color: .clear, location: 0.72)], startPoint: .leading, endPoint: .trailing)
        }
        .ignoresSafeArea()
        .environment(browsedGuide ?? store.guide(for: playing))
        .environment(\.colorScheme, .dark)
        .onExitCommand(perform: close)
        .onDisappear { browseTask?.cancel() }
    }

    private var sourceStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(sourceChoices) { choice in
                            let selected = choice.id == shownSource
                            Button { browse(choice) } label: {
                                Text(choice.name).lineLimit(1)
                            }
                            .buttonStyle(TVEpisodePlateStyle(selected: selected, capsule: true))
                            .focused($focus, equals: .source(choice.id))
                            .id(choice.id)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("live.source.\(choice.name)")
                        }
                    }
                    .padding(.horizontal, 80).padding(.top, 44).padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .focusSection()
                .onAppear { proxy.scrollTo(shownSource, anchor: .center) }
            }
            if loadingSource != nil {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.text("Loading channels…")).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.leading, 80).padding(.bottom, 8)
            } else if browseFailed {
                Text(L10n.text("That source didn't load. The list is unchanged."))
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, 80).padding(.bottom, 8)
            }
        }
    }

    /// Loads another live source into the list without changing playback until a channel is picked (#11074).
    private func browse(_ choice: SourceChoice) {
        guard loadingSource != choice.id else { return }
        browseTask?.cancel()
        loadingSource = nil; browseFailed = false
        if choice.id == playingSource {
            browsed = nil; browsedSource = nil; browsedGuide = nil; chosen = nil
            return
        }
        guard let source = choice.source else {
            if let base = store.liveBase {
                browsed = base.lineup; browsedSource = base.source; browsedGuide = base.guide; chosen = nil
            }
            return
        }
        if browsedSource?.id == source.id { return }
        if let base = store.liveBase, base.source?.id == source.id {
            browsed = base.lineup; browsedSource = source; browsedGuide = base.guide; chosen = nil
            return
        }
        loadingSource = source.id
        browseTask = Task {
            let playlist = try? await HTTPClient().playlist(source)
            guard !Task.isCancelled else { return }
            loadingSource = nil
            guard let playlist, !playlist.channels.isEmpty else { browseFailed = true; return }
            browsed = LiveLineup(title: source.name, channels: playlist.channels, isRooms: source.isBuiltIn, more: LiveCatalog.pager(source))
            browsedSource = source
            browsedGuide = LiveGuide.forPlaylist(source, named: playlist.guide, channels: playlist.channels, in: store)
            chosen = nil
        }
    }

    private func columns(_ lineup: LiveLineup) -> some View {
        let playing = playing
        let own = lineup.isRooms ? [""] : lineup.groups
        let shelves = Store.LiveShelf.allCases.filter { $0 == store.liveShelf || !store.channels(on: $0).isEmpty }
        let groups = shelves.map(Self.id) + own
        let start = browsed == nil
            ? (store.liveShelf.map(Self.id) ?? (own.contains(playing.group) ? playing.group : own.first ?? ""))
            : (own.first ?? "")
        let group = chosen.flatMap { groups.contains($0) ? $0 : nil } ?? start
        let shelf = Self.shelf(group)
        let items = shelf.map { $0 == .recents && $0 == store.liveShelf ? store.liveLineup?.channels ?? [] : store.channels(on: $0) }
            ?? (own.count > 1 ? lineup.channels.filter { $0.group == group } : lineup.channels)
        return HStack(spacing: 24) {
            if groups.count > 1 { groupColumn(groups, shown: group, title: own.count == 1 ? lineup.title : nil) }
            channelColumn(items, playing: playing, shelf: shelf, lineup: shelf == nil ? lineup : nil).id(group)
        }
        .padding(.leading, 80)
        // Moving left from a channel goes to its group, not to whichever group is beside it on screen.
        .onChange(of: focus) { old, new in
            if case .channel = old, case .group(let value) = new, value != group { focus = .group(group) }
        }
        // Passing over the groups doesn't rebuild the channels for each one.
        .task(id: focus) {
            guard case .group(let value) = focus, value != group else { return }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { chosen = value }
        }
    }

    /// `title`: what a playlist of a single group is called, beside the favorites.
    private func groupColumn(_ groups: [String], shown: String, title: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(groups, id: \.self) { value in
                        Button { chosen = value } label: {
                            HStack(spacing: 12) {
                                if let shelf = Self.shelf(value) {
                                    PlayerIcon.image(shelf.symbol).font(.caption)
                                    Text(shelf == .recents ? L10n.text("Recent") : shelf.title).lineLimit(1)
                                } else {
                                    Text(title ?? (value.isEmpty ? L10n.text("Ungrouped") : value)).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TVEpisodePlateStyle(selected: value == shown, capsule: true))
                        .focused($focus, equals: .group(value))
                        .id(value)
                    }
                }
                .padding(.horizontal, 24).padding(.top, sourceChoices.count > 1 ? 20 : 60).padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .frame(width: 330)
            .focusSection()
            .onAppear { proxy.scrollTo(shown, anchor: .center) }
        }
    }

    private func play(_ item: Channel, on shelf: Store.LiveShelf?) {
        if let shelf {
            store.watch(item, on: shelf)
        } else if let browsed {
            store.watch(item, in: browsed, guide: browsedGuide, source: browsedSource)
            self.browsed = nil; browsedSource = nil; browsedGuide = nil
        } else if store.liveShelf != nil, let base = store.liveBase {
            store.watch(item, in: base.lineup, guide: base.guide, source: base.source)
        } else {
            store.playing = item
        }
    }

    private func channelColumn(_ items: [Channel], playing: Channel, shelf: Store.LiveShelf?, lineup: LiveLineup?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(items) { item in
                        let current = item.id == playing.id
                        Button {
                            if !current { play(item, on: shelf) }
                            close()
                        } label: {
                            HStack(spacing: 18) {
                                ChannelLogo(channel: item)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.headline).lineLimit(1)
                                    NowOnText(channel: item).font(.caption).lineLimit(1).opacity(0.7)
                                }
                                Spacer(minLength: 0)
                                if current { PlayerIcon.image("speaker.wave.2.fill").font(.caption) }
                            }
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(TVEpisodePlateStyle(selected: current, capsule: false))
                        .focused($focus, equals: .channel(item.id))
                        .id(item.id)
                        .onAppear {
                            guard let lineup, item.id == items.last?.id else { return }
                            Task {
                                guard let longer = await store.loadMoreRooms(in: lineup), browsed?.more === longer.more else { return }
                                browsed = longer
                            }
                        }
                        .accessibilityAddTraits(current ? .isSelected : [])
                        .accessibilityIdentifier("live.list.\(item.name)")
                    }
                }
                .padding(.horizontal, 36).padding(.top, sourceChoices.count > 1 ? 20 : 60).padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .frame(width: 640)
            .focusSection()
            .task {
                // The playing channel, where the list opens and focus starts: scrolled to first, as the lazy stack has to
                // have built its row before it can take focus.
                guard items.contains(where: { $0.id == playing.id }) else { return }
                proxy.scrollTo(playing.id, anchor: .center)
                guard focus == nil || chosen == nil else { return }
                try? await Task.sleep(for: .milliseconds(60))
                focus = .channel(playing.id)
            }
        }
    }
}

/// The player's replay strip (#2386): the picked day's ended programs, in place of the channels.
private struct TVProgrammeCatchupStrip: View {
    let model: ProgrammeCatchupModel
    let play: (Channel) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 20) {
                if model.expired {
                    Text(L10n.text("This program can no longer be replayed.")).font(.headline).opacity(0.7).padding(.vertical, 18)
                }
                if model.loading {
                    ProgressView().padding(.horizontal, 20).padding(.vertical, 18)
                } else if model.programmes.isEmpty {
                    Text(L10n.text("No programs to replay on this date.")).font(.headline).opacity(0.7).padding(.vertical, 18)
                }
                ForEach(model.programmes, id: \.self) { programme in
                    Button { if let replay = model.replay(programme) { play(replay) } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(programme.title).font(.headline).lineLimit(1)
                            Text(programme.start, format: .dateTime.hour().minute()).font(.caption).opacity(0.7)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    .buttonStyle(TVEpisodePlateStyle(selected: false, capsule: false))
                    .accessibilityIdentifier("live.programme-replay.item")
                }
            }
            .padding(.horizontal, 40).padding(.vertical, 10)
        }
        .scrollClipDisabled()
        .focusSection()
        .task(id: model.request) { await model.load() }
    }
}
#endif
