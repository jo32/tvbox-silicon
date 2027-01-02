import os
import SwiftUI
import TVCore

/// The viewer's own channel rows on the Live TV page (#10837), each hidden on its own as the Manga
/// page's rows are. Recent Channels shows until switched off, as it always has; Favorite Channels
/// stays off until switched on. Hiding either keeps what it lists.
private enum LivePageRows {
    static let favoritesKey = "live.showsFavoriteChannels"
    static let recentKey = "live.showsRecentChannels"
}

struct LiveView: View {
    @Environment(Store.self) private var store
    @State private var query = ""
    /// Submitting a search, or picking a recent one, puts the keyboard away, as Global Search does: the
    /// results were left under it (#8731).
    @FocusState private var searchFocused: Bool
    #if !os(tvOS)
    @State private var editing = false
    #endif
    /// The open profile's live searches, as Music keeps its own (#3864).
    @AppStorage("liveSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    /// Play Last Channel (#3985): Live TV opens on the channel watched last.
    @StoredSetting(LastLiveChannel.resumeKey) private var playsLastChannel = false
    @StoredSetting(LastLiveChannel.quickKey) private var startsWithoutWaiting = false
    @StoredSetting(LivePageRows.favoritesKey) private var showsFavoriteChannels = false
    @StoredSetting(LivePageRows.recentKey) private var showsRecentChannels = true
    /// Play Last Channel ran when the tab first showed; coming back from a playlist or the player doesn't run it again.
    @State private var resumedOnAppear = false
    @State private var resuming = false
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// A search the viewer asked for (Return, or a past one picked): newest first in Recent Searches.
    private func remember(_ text: String) {
        guard Incognito.remembers else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(text, to: SearchHistory.decode(historyData)))
    }
    var body: some View {
        Group {
            if case let sources = store.liveSources, !sources.isEmpty {
                ScrollView {
                    Group {
                        if trimmed.isEmpty {
                            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                                let past = SearchHistory.decode(historyData)
                                RecentSearches(history: past, clear: { historyData = Data() },
                                               remove: { historyData = SearchHistory.encode(SearchHistory.removing($0, from: past)) }) { item in
                                    query = item; remember(item); searchFocused = false
                                }
                                if showsRecentChannels {
                                    RecentLiveRow()
                                }
                                LiveSourceGrid(sources: sources, grouped: true)
                                if showsFavoriteChannels, !store.visibleFavorites(.live).isEmpty {
                                    favoriteChannels
                                }
                                #if os(tvOS)
                                // No toolbar on Apple TV: the way to hide a platform or bring one back is where the list ends.
                                // The app's own glass: the system's bordered button drew its words in its own accent colour (#11215).
                                RouteLink { LiveSourcesEditor(presented: false) } label: {
                                    Label(L10n.text("Hide or Show Live TV"), systemImage: "eye.slash")
                                }
                                .controlButton()
                                if !store.checkablePlaylists.isEmpty {
                                    RouteLink { LiveSourceCheckView() } label: {
                                        Label(L10n.text("Check Live Sources"), systemImage: "checklist")
                                    }
                                    .controlButton()
                                }
                                #endif
                            }
                            // The page's full width, at its leading edge: with every playlist section folded and no
                            // recent searches, nothing in the stack was wider than its headings, and the page centred
                            // them (#6667).
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            LiveSearchResults(query: trimmed, sources: sources)
                        }
                    }.pageContainer()
                }
                .browseSearchable(text: $query, prompt: L10n.text("Search live rooms and channels"), onSubmit: { remember(query); searchFocused = false })
                #if !os(tvOS)
                .searchFieldFocused($searchFocused)
                #endif
                // Merge Channels Across Playlists reads the playlists while the viewer picks one.
                .task { store.refreshLiveLineIndex() }
                #if os(macOS)
                .searchBackButton(!trimmed.isEmpty) { query = "" }
                #endif
                #if DEBUG
                // `-qaSection live -qaQuery <text>` shows the Live tab's search.
                .task { if QALaunch.page == nil, let text = UserDefaults.standard.string(forKey: "qaQuery") { query = text } }
                #endif
            } else if !store.allLiveSources.isEmpty {
                // Everything was hidden: say so, rather than asking for a subscription the viewer already has.
                #if os(tvOS)
                VStack(spacing: 40) {
                    EmptyResults(symbol: "eye.slash", title: L10n.text("All Live TV Is Hidden"),
                                 message: L10n.text("Show platforms and playlists again in Hide or Show Live TV."))
                    RouteLink { LiveSourcesEditor(presented: false) } label: { Text(L10n.text("Hide or Show Live TV")) }.controlButton()
                }
                #else
                EmptyPage(symbol: "eye.slash", title: L10n.text("All Live TV Is Hidden"),
                          message: L10n.text("Show platforms and playlists again in Hide or Show Live TV."),
                          action: L10n.text("Hide or Show Live TV"), actionSymbol: "eye", perform: { editing = true })
                #endif
            } else {
                EmptyPage(symbol: AppSection.live.icon, title: L10n.text("Connect a Live Subscription"),
                          message: L10n.text("In Settings, add a TVBox subscription with live playlists, an M3U or TXT live playlist, or live plugins."),
                          action: AppSection.settings.title, actionSymbol: AppSection.settings.icon, perform: { store.section = .settings })
            }
        }
        .screenBackdrop()
        .tabTitle(L10n.text("Live TV"))
        // Each time Live TV is opened: the first time its page shows, and on coming back to its tab later.
        .task { if !resumedOnAppear { resumedOnAppear = true; await resumeLastChannel() } }
        .onChange(of: store.section) { _, section in if section == .live { Task { await resumeLastChannel() } } }
        #if !os(tvOS)
        .toolbar {
            // Hiding a platform, bringing one back, and adding or removing a playlist (#601, #837).
            #if os(iOS)
            // Opens the playlists page Sources has, with its Add already up: no scrolling to its end (#10556).
            ToolbarItem(placement: .primaryAction) {
                RouteLink { LiveSourcesEditor(presented: false, adds: true) } label: { Label(L10n.text("Add Live Playlist"), systemImage: "plus") }
                    .accessibilityLabel(L10n.text("Add Live Playlist"))
                    .accessibilityIdentifier("live.addPlaylist")
            }
            #endif
            if !store.allLiveSources.isEmpty {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !store.checkablePlaylists.isEmpty {
                        RouteLink { LiveSourceCheckView() } label: { Label(L10n.text("Check Live Sources"), systemImage: "checklist") }
                            .accessibilityLabel(L10n.text("Check Live Sources"))
                            .accessibilityIdentifier("live.checkSources")
                    }
                    Button(L10n.text("Edit")) { editing = true }.accessibilityIdentifier("live.edit")
                }
            }
        }
        .sheet(isPresented: $editing) { LiveSourcesEditor(presented: true) }
        #if DEBUG
        // `-qaEditLive 1` opens Hide or Show Live TV for screenshots.
        .task { if UserDefaults.standard.bool(forKey: "qaEditLive") { try? await Task.sleep(for: .seconds(2)); editing = true } }
        #endif
        #endif
    }
}

extension LiveView {
    /// Only the current profile's existing favorites, using the same lineup as the Favorites page.
    private var favoriteChannels: some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Favorite Channels"))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
                ForEach(store.visibleFavorites(.live)) { item in
                    if case .live(let channel) = item {
                        ChannelCard(channel: channel, shortcut: true) { store.watchFavorite($0) }
                    }
                }
            }
        }
        .tvFocusSection()
        .accessibilityIdentifier("live.favoriteChannels")
    }

    /// Plays the channel watched last, from its playlist as it loads now, so Previous/Next Channel and the channel list
    /// work as if it had been picked there (#3985). Nothing when the switch is off, something already plays, the
    /// playlist is gone or hidden, or the playlist no longer lists the channel. A playlist that can't be loaded right now
    /// still gets its channel tried, alone. With Start Without Waiting on, so does one still loading after four seconds,
    /// and the player gets the rest of its channels when they arrive (#11004).
    private func resumeLastChannel() async {
        guard playsLastChannel, !resuming, store.playing == nil,
              let last = LastLiveChannel.load(from: Profiles.shared.currentDefaults),
              let source = store.liveSources.first(where: { $0.id == last.source }) else { return }
        resuming = true
        defer { resuming = false }
        let loading = Task { try? await HTTPClient().playlist(source) }
        var playlist: LivePlaylist?
        var waited = true
        if startsWithoutWaiting {
            // A task group would wait for the slow list after all: it ends only when each of its tasks has.
            let first = AsyncStream<(LivePlaylist?, Bool)> { answer in
                Task { answer.yield((await loading.value, true)); answer.finish() }
                Task { try? await Task.sleep(for: .seconds(4)); answer.yield((nil, false)); answer.finish() }
            }
            for await answer in first { (playlist, waited) = answer; break }
        } else {
            playlist = await loading.value
        }
        guard !Task.isCancelled, store.playing == nil else { return loading.cancel() }
        guard let playlist else {
            store.watch(last.channel, in: LiveLineup(title: source.name, channels: [last.channel]), source: source)
            guard !waited else { return }
            // Not this view's task: the player covers the page, and the list is for the player.
            Task { [store] in
                if let late = await loading.value { store.fillLineup(of: last.channel, from: late, source: source) }
            }
            return
        }
        if let found = last.match(in: playlist.channels) {
            store.watch(found, from: playlist, of: source)
        } else if LiveCatalog.isRoomAddress(last.channel.url) {
            // A room picked in a category isn't in the platform's first list, but its address still opens it.
            store.watch(last.channel, in: LiveLineup(title: source.name, channels: [last.channel], isRooms: true), source: source)
        }
    }
}

/// A playlist as `HTTPClient.playlist` loads it.
typealias LivePlaylist = (channels: [Channel], guide: String?)

extension Store {
    /// Plays a playlist's channel as its channel list does, with the rest of the playlist and its guide.
    func watch(_ channel: Channel, from playlist: LivePlaylist, of source: LiveSource) {
        watch(channel, in: LiveLineup(title: source.name, channels: playlist.channels, isRooms: source.isBuiltIn, more: LiveCatalog.pager(source)),
              guide: LiveGuide.forPlaylist(source, named: playlist.guide, channels: playlist.channels, in: self), source: source)
    }
}

/// The channels watched lately, at the top of the Live page: one tap plays, with no playlist to choose first (#10028,
/// #9753). The channel is found again in its playlist as that loads now, so the player switches through the whole playlist;
/// a playlist that takes too long, or no longer lists it, leaves the kept address and the other recent channels.
struct RecentLiveRow: View {
    @Environment(Store.self) private var store
    @State private var opening: String?
    @State private var task: Task<Void, Never>?
    #if os(tvOS)
    private static let width: CGFloat = 400, spacing: CGFloat = 32
    #else
    private static let width: CGFloat = 188, spacing: CGFloat = 10
    #endif

    var body: some View {
        let recents = store.recentLive
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                HStack(alignment: .firstTextBaseline) {
                    SectionHeader(title: L10n.text("Recent Channels"))
                    Spacer(minLength: 12)
                    Button(L10n.text("Clear")) { withAnimation(ContinuousMotion.settle) { store.removeRecentLive() } }
                        .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("live.recent.clear")
                }
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Self.spacing) {
                        ForEach(recents, id: \.channel.id) { recent in
                            Button { open(recent) } label: {
                                RecentLiveCard(channel: recent.channel, place: place(of: recent), opening: opening == recent.channel.id)
                                    .frame(width: Self.width)
                            }
                            .tileButton()
                            .contextMenu {
                                Button(role: .destructive) { withAnimation(ContinuousMotion.rows) { store.removeRecentLive(recent.channel) } } label: {
                                    Label(L10n.text("Remove"), menuIcon: "trash")
                                }
                            }
                            .accessibilityIdentifier("live.recent.\(recent.channel.name)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
            .tvFocusSection()
            .transition(ContinuousMotion.panelTransition)
            .onDisappear { task?.cancel(); opening = nil }
        }
    }

    private func place(of recent: LastLiveChannel) -> String {
        store.liveSources.first { $0.id == recent.source }.map { LiveSourceCard.split($0.name).title } ?? recent.channel.displayGroup
    }

    private func open(_ recent: LastLiveChannel) {
        task?.cancel()
        guard let source = store.liveSources.first(where: { $0.id == recent.source }) else { opening = nil; return store.watch(recent.channel, on: .recents) }
        #if !os(tvOS)
        // A room opens by its address, among the other recent channels (#10961); the platform's list isn't where it was picked.
        if LiveCatalog.isRoomAddress(recent.channel.url) { opening = nil; return store.watch(recent.channel, on: .recents) }
        #endif
        opening = recent.channel.id
        task = Task {
            let playlist = await Self.playlist(source, within: .seconds(4))
            guard !Task.isCancelled else { return }
            opening = nil
            guard store.playing == nil else { return }
            if let playlist, let found = recent.match(in: playlist.channels) {
                store.watch(found, from: playlist, of: source)
            } else {
                store.watch(recent.channel, on: .recents)
            }
        }
    }

    private static func playlist(_ source: LiveSource, within limit: Duration) async -> LivePlaylist? {
        await withTaskGroup(of: LivePlaylist?.self) { group in
            group.addTask { try? await HTTPClient().playlist(source) }
            group.addTask { try? await Task.sleep(for: limit); return nil }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }
}

private struct RecentLiveCard: View {
    @Environment(\.isFocused) private var isFocused
    let channel: Channel
    let place: String
    let opening: Bool
    #if os(tvOS)
    private var focused: Bool { isFocused }
    private let padding: CGFloat = 18, radius: CGFloat = 28
    #else
    private let focused = false
    private let padding: CGFloat = 10, radius: CGFloat = 16
    #endif
    var body: some View {
        HStack(spacing: padding) {
            ChannelLogo(channel: channel, size: 40)
                .overlay {
                    if opening {
                        ZStack { Color.black.opacity(0.45); ProgressView().tint(.white).appControlSize(.small) }
                            .clipShape(RoundedRectangle(cornerRadius: 40 * 0.28, style: .continuous))
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: opening)
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    .foregroundStyle(focused ? Color.black : Color.primary)
                Text(place).font(.caption).lineLimit(1)
                    .foregroundStyle(focused ? Color.black.opacity(0.6) : Color.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(padding)
        .background { TileSurface(focused: focused, radius: radius) }
        .accessibilityElement(children: .combine)
    }
}

extension LiveGuide {
    /// A playlist's guide as its channel list makes it: the address typed in, the subscription's or the playlist's own,
    /// loading it now when it is an XMLTV file.
    static func forPlaylist(_ source: LiveSource, named playlistGuide: String?, channels: [Channel], in store: Store) -> LiveGuide? {
        guard let guide = LiveGuide(addresses: LiveGuide.addresses(for: source, playlist: playlistGuide, in: store),
                                    context: GuideRequestContext(sourceID: source.id, origin: source.url, headers: source.headers)) else { return nil }
        guide.load(channels)
        return guide
    }
}

/// Live sources as the Live tab and Home show them: the built-in platforms as a row of brand cards
/// showing a room that is live now, then the subscription's playlists as launcher tiles. Touching and holding
/// one hides it, or removes a playlist that was added on its own (#601, #837).
struct LiveSourceGrid: View {
    @Environment(Store.self) private var store
    let sources: [LiveSource]
    /// Section titles; Home's Live TV section has its own header and leaves them out.
    var titled = true
    /// The playlists in one section per subscription (#815), as the Live tab shows them.
    var grouped = false
    @State private var removing: (source: LiveSource, entry: SubscriptionEntry)?
    /// Playlist sections the viewer folded. Every section starts open and stays as the viewer left it: a fold is saved
    /// and comes back on the next visit and launch, the same as the source groups (#517, #3126).
    @State private var collapsed: Set<String> = Set(UserDefaults.standard.stringArray(forKey: Self.foldKey) ?? [])
    private static let foldKey = "live.foldedSections"
    var body: some View {
        let platforms = sources.compactMap(\.platform)
        let playlists = sources.filter { !$0.isBuiltIn }
        let groups = grouped ? store.livePlaylistGroups(playlists) : []
        VStack(alignment: .leading, spacing: titled ? Layout.sectionSpacing : Layout.cardSpacing) {
            if !platforms.isEmpty {
                VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                    if titled { SectionHeader(title: L10n.text("Live Platforms")) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.tileMin), spacing: Layout.cardSpacing)], spacing: Layout.cardSpacing) {
                        ForEach(platforms) { platform in
                            RouteLink { LivePlatformView(platform: platform) } label: { LivePlatformCard(platform: platform) }.tileButton()
                                .contextMenu { hideButton(platform.source) }
                        }
                    }
                }.tvFocusSection()
            }
            // One subscription's playlists keep the one heading they always had.
            if groups.count > 1 {
                ForEach(groups) { group in playlistSection(group.title ?? L10n.text("Live Playlists"), group.sources) }
            } else if !playlists.isEmpty {
                playlistSection(L10n.text("Live Playlists"), groups.first?.sources ?? playlists)
            }
        }
        .confirmationDialog(removing.map { L10n.text("Remove the playlist %@?", $0.entry.title) } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button(L10n.text("Remove Playlist"), role: .destructive) { if let removing { store.removeSubscription(removing.entry) } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("It was added as a subscription of its own, so the subscription is removed too."))
        }
    }

    private func playlistSection(_ title: String, _ playlists: [LiveSource]) -> some View {
        // Folding is the Live tab's, where the heading that unfolds it shows. Watch Now lists the playlists
        // untitled (`titled: false`): honouring the fold there hid every imported playlist with no way to
        // bring it back from that page, leaving only the built-in platforms (#4341).
        let folded = titled && collapsed.contains(title)
        return VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            if titled {
                Button {
                    var next = collapsed
                    if folded { next.remove(title) } else { next.insert(title) }
                    UserDefaults.standard.set(next.sorted(), forKey: Self.foldKey)
                    withAnimation(.smooth) { collapsed = next }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: folded ? "chevron.right" : "chevron.down")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        SectionHeader(title: title)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
            }
            if !folded {
                LazyVGrid(columns: Layout.cardColumns, spacing: Layout.cardSpacing) {
                    ForEach(playlists) { source in
                        RouteLink { ChannelListView(source: source) } label: { LiveSourceCard(source: source) }.tileButton()
                            .contextMenu {
                                hideButton(source)
                                playlistLinkItems(source)
                                if let entry = store.playlistSubscription(source) {
                                    Button(role: .destructive) { removing = (source, entry) } label: {
                                        Label(L10n.text("Remove Playlist"), menuIcon: "trash")
                                    }
                                }
                            }
                    }
                }
            }
        }.tvFocusSection()
    }

    /// Copy Link and Share Link for a playlist that lives at a web address (#10229). A playlist imported as a file has
    /// no address to hand to anyone, so it gets neither.
    @ViewBuilder private func playlistLinkItems(_ source: LiveSource) -> some View {
        #if !os(tvOS)
        // Nor has one its plugin serves on this device (127.0.0.1), nor a file imported on this
        // device: its address is on the reserved files.yingxia.invalid host (#11884), which reads
        // as https here but resolves nowhere for anyone it is handed to.
        if let scheme = source.url.scheme?.lowercased(), scheme == "http" || scheme == "https", source.spider == nil,
           !ImportedFiles.isImported(source.url.absoluteString),
           let host = source.url.host?.lowercased(), host != "localhost", host != "::1", !host.hasPrefix("127.") {
            Button {
                #if os(iOS)
                UIPasteboard.general.url = source.url
                #elseif os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source.url.absoluteString, forType: .string)
                #endif
            } label: {
                Label(L10n.text("Copy Link"), menuIcon: "doc.on.doc")
            }
            ShareLink(item: source.url) { Label(L10n.text("Share Link"), menuIcon: "square.and.arrow.up") }
        }
        #endif
    }

    private func hideButton(_ source: LiveSource) -> some View {
        Button { withAnimation(.smooth) { store.hiddenLiveSources.setHidden([source], hidden: true) } } label: {
            Label(L10n.text("Hide"), menuIcon: "eye.slash")
        }
    }
}

/// A live playlist as a launcher tile, like a source card: a monogram icon, its name, and the note
/// its name carries in brackets ("需开启V6网络") as a quiet second line. Use with `tileButton()`.
struct LiveSourceCard: View {
    @Environment(\.isFocused) private var isFocused
    let source: LiveSource
    #if os(tvOS)
    private var focused: Bool { isFocused }
    private let icon: CGFloat = 88, padding: CGFloat = 20, radius: CGFloat = 28
    #else
    private let focused = false
    private let icon: CGFloat = 48, padding: CGFloat = 12, radius: CGFloat = 16
    #endif
    var body: some View {
        let name = Self.split(source.name)
        let label = SourceLabel(name.title)
        let detail = (label.parts.dropFirst() + [name.note].compactMap { $0 }).joined(separator: " · ")
        HStack(spacing: padding) {
            MonogramIcon(seed: source.name, label: label, size: icon)
            VStack(alignment: .leading, spacing: 4) {
                Text(label.parts[0]).font(.headline).lineLimit(1)
                    .foregroundStyle(focused ? Color.black : Color.primary)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).lineLimit(1)
                        .foregroundStyle(focused ? Color.black.opacity(0.6) : Color.secondary)
                }
            }
            Spacer(minLength: 0)
            #if !os(tvOS)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .padding(padding).frame(maxWidth: .infinity, alignment: .leading)
        .background { TileSurface(focused: focused, radius: radius) }
        .accessibilityElement(children: .combine)
    }

    /// "范明明（需开启V6网络）" → ("范明明", "需开启V6网络").
    static func split(_ name: String) -> (title: String, note: String?) {
        let text = name.trimmingCharacters(in: .whitespaces)
        guard let last = text.last, "）)".contains(last),
              let open = text.lastIndex(where: { "（(".contains($0) }), open > text.startIndex else { return (text, nil) }
        let note = text[text.index(after: open)..<text.index(before: text.endIndex)].trimmingCharacters(in: .whitespaces)
        return (text[..<open].trimmingCharacters(in: .whitespaces), note.isEmpty ? nil : note)
    }
}

/// A playlist's groups and the channels they leave showing, worked out once for a redraw and handed
/// to the parts that draw them. As computed properties each read re-walked every channel — `groups`
/// from `hiddenGroups`, `shownGroups` and `filtered`, `filtered` three times in one body — so a long
/// playlist paid for its whole list many times a frame, and again on every keystroke of the search.
private struct ChannelGroups {
    let groups: [String]
    /// The groups the viewer hid from this playlist's row, to get unused ones out of the way (#5562).
    let hiddenGroups: [String]
    let shownGroups: [String]
    let filtered: [Channel]

    init(channels: [Channel], group: String?, query: String, isHidden: (String) -> Bool) {
        groups = Array(Set(channels.map(\.group))).sorted()
        var hidden: [String] = [], shown: [String] = []
        for value in groups { if isHidden(value) { hidden.append(value) } else { shown.append(value) } }
        hiddenGroups = hidden
        shownGroups = shown
        // All leaves out the channels of hidden groups, unless every group is hidden.
        let hiddenSet = Set(hidden)
        let skipHidden = hidden.count < groups.count
        filtered = channels.filter {
            (group == nil ? !(skipHidden && hiddenSet.contains($0.group)) : $0.group == group)
                && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }
    }
}

struct ChannelListView: View {
    let source: LiveSource
    #if !os(tvOS)
    var subscriptionAddress: String? = nil
    #endif
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var channels: [Channel] = []
    @State private var query = ""
    @State private var group: String?
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    /// The guide the playlist's header names, and the guide in use (#802).
    @State private var playlistGuide: String?
    @State private var guide: LiveGuide?
    @State private var editingGuide = false
    /// The channel the list opens on, when the channel playing now is in it (#6197).
    @State private var scrollTarget: String?
    private var waiting: Bool { channels.isEmpty && error == nil && (loading || !loaded) }
    private func channelGroups() -> ChannelGroups {
        ChannelGroups(channels: channels, group: group, query: query) {
            store.tabLayout.isHidden(scope: groupPinScope, id: $0)
        }
    }
    private func hideGroup(_ value: String, groups: [String]) {
        store.tabLayout.setHidden(scope: groupPinScope, id: value, true, current: groups)
        if group == value { group = nil }
    }
    /// Why the program guide shows nothing, once it's known (#3810).
    private var guideNote: String? { LiveGuide.unusableAddress(for: source, in: store) ?? guide?.problem }
    var body: some View {
        #if os(tvOS)
        TVChannelGuide(source: source, channels: channels, query: $query, group: $group,
                       loading: waiting, refreshing: loading, error: error, guideNote: guideNote,
                       reload: { Task { await load() } }, editGuide: { editingGuide = true })
            .environment(guide)
            .modifier(GuideAddressAlert(isPresented: $editingGuide, source: source, automatic: source.guide ?? playlistGuide, saved: applyGuide))
            .task(id: source.id) { if !loaded { await load() } }
        #else
        let list = channelGroups()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                #if os(tvOS)
                HStack {
                    Spacer()
                    Button { Task { await load() } } label: { Label(L10n.text("Refresh"), systemImage: "arrow.clockwise") }
                        .controlButton().disabled(loading)
                }
                #endif
                if !channels.isEmpty { filterBar(list) } else if waiting { ChipSkeletonRow() }
                if waiting {
                    LoadingCard { .server(source.url.host(), title: L10n.text("Loading channels…")) }
                    ChannelSkeletonGrid()
                }
                if let error {
                    let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
                    ErrorState(
                        title: L10n.text("Unable to Load Channels"),
                        message: shown.message,
                        details: shown.details,
                        retry: { Task { await load() } },
                        // A dead playlist can be removed right here (#3120), but only when it was added as its
                        // own subscription: built-in platforms and subscription-member playlists can only be
                        // hidden, not deleted, so the button is hidden (not a Hide action) otherwise.
                        alternate: store.playlistSubscription(source, address: subscriptionAddress).map { entry in
                            (L10n.text("Remove Playlist"), "trash", { store.removeSubscription(entry); dismiss() })
                        },
                        goBack: { dismiss() },
                        busy: loading
                    ).padding(.vertical, 24).tvFocusSection()
                }
                if !waiting && error == nil && list.filtered.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Channels"))
                }
                if !list.filtered.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
                        ForEach(list.filtered) { ChannelCard(channel: $0, play: watch).id($0.id) }
                    }
                    .scrollTargetLayout()
                }
            }.pageContainer()
        }
        // A long list opens on the channel playing now (#6197): coming back to it, the channel being watched was a
        // long scroll away, and the list is the only place to pick another.
        .scrollPosition(id: $scrollTarget, anchor: .center)
        .screenBackdrop()
        .catalogSearchable(text: $query, prompt: L10n.text("Search channels")).screenTitle(source.name)
        .toolbar {
            // With titles: a portrait iPad moves these into the bar's "…" menu, which lists only what has one (#11677).
            ChannelResponseTimesButton()
            Button { editingGuide = true } label: { Label(L10n.text("Program Guide"), systemImage: "calendar") }.accessibilityLabel(L10n.text("Program Guide"))
            Button { Task { await load() } } label: { Label(L10n.text("Refresh"), systemImage: "arrow.clockwise") }.disabled(loading).accessibilityLabel(L10n.text("Refresh"))
        }
        .environment(guide)
        .modifier(GuideAddressAlert(isPresented: $editingGuide, source: source, automatic: source.guide ?? playlistGuide, saved: applyGuide))
        .task(id: source.id) { if !loaded { await load() } }
        // `initial`: a list whose channels are already there when it opens takes the playing one as well.
        .onChange(of: channels.count, initial: true) { _, _ in openOnPlaying() }
        #endif
    }
    /// Opens the list on the channel playing now, once the list holds it (#6197), or, with the player closed, on the
    /// one last watched from this playlist (kept by `Store.rememberLiveChannel`, not in incognito): the report's
    /// case is coming back to the list after watching. Nothing when the channel is from another playlist, or a filter
    /// leaves it out: a list that scrolled somewhere it had nothing to show would jump nowhere.
    private func openOnPlaying() {
        guard scrollTarget == nil else { return }
        let shown = channelGroups().filtered
        let target = store.playing.flatMap { playing in shown.first { $0.id == playing.id } }
            ?? LastLiveChannel.load(from: Profiles.shared.currentDefaults).flatMap { $0.source == source.id ? $0.match(in: shown) : nil }
        if let target { scrollTarget = target.id }
    }
    private var groupPinScope: String { PinnedTabs.scope(kind: "live", owner: source.id) }
    #if !os(tvOS)
    private func groupTitle(_ value: String) -> String {
        value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value)
    }

    private func groupBar(_ list: ChannelGroups) -> some View {
        let groups = store.pinnedTabs.arrange(list.shownGroups, scope: groupPinScope, id: \.self)
        return HStack(spacing: 8) {
            ChipRow(scrollTo: group.map { "group:" + $0 } ?? "all", followsSelectionOnMac: true) {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Chip(title: L10n.text("All"), selected: group == nil) { group = nil }.id("all")
                        ForEach(groups, id: \.self) { value in
                            let pinned = store.pinnedTabs.contains(scope: groupPinScope, id: value)
                            Chip(title: groupTitle(value), selected: group == value, symbol: pinned ? "pin.fill" : nil) { group = value }
                                .id("group:" + value)
                                .contextMenu {
                                    PinTabButton(pinned: pinned) {
                                        store.pinnedTabs.toggle(scope: groupPinScope, id: value)
                                        if !pinned { group = value }
                                    }
                                    Button { hideGroup(value, groups: list.groups) } label: { Label(L10n.text("Hide"), menuIcon: "eye.slash") }
                                }
                        }
                        if !list.hiddenGroups.isEmpty { hiddenGroupMenu(list) }
                    }
                    #if os(macOS)
                    .scrollTargetLayout()
                    #endif
                }.padding(.vertical, 4)
            }
            if groups.count > 4 { allGroupsMenu(groups) }
        }
    }

    private func filterBar(_ list: ChannelGroups) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            groupBar(list)
            Text(L10n.text("Channels: %lld", list.filtered.count)).font(.caption).foregroundStyle(.secondary)
            if let guideNote { Text(guideNote).font(.caption).foregroundStyle(Brand.amber) }
            LineCheckNote().font(.caption).foregroundStyle(.secondary)
        }
    }
    #endif
    /// Plays a channel with the whole playlist to switch through in the player (#1010), and its guide (#802).
    private func watch(_ channel: Channel) { store.watch(channel, in: LiveLineup(title: source.name, channels: channels), guide: guide, source: source) }

    /// Uses the guide the viewer typed in, the subscription names or the playlist names, and loads it if it's XMLTV.
    private func applyGuide() {
        let addresses = LiveGuide.addresses(for: source, playlist: playlistGuide, in: store)
        let context = GuideRequestContext(sourceID: source.id, origin: source.url, headers: source.headers)
        if addresses != guide?.addresses ?? [] || context != guide?.context { guide = LiveGuide(addresses: addresses, context: context) }
        guide?.load(channels)
    }

    private func load() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false; if !Task.isCancelled { loaded = true } }
        do {
            let playlist = try await HTTPClient().playlist(source)
            channels = playlist.channels; playlistGuide = playlist.guide
            let list = channelGroups()
            if let group, !list.groups.contains(group) { self.group = nil }
            // With groups pinned the page opens the first pin, not All.
            if group == nil { group = store.pinnedTabs.firstPinned(list.shownGroups, scope: groupPinScope, id: \.self) }
            applyGuide()
        }
        catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            // A loopback playlist says which kind it is (`LoopbackPlaylist.label`), never its address.
            let route = LoopbackPlaylist.label(source.url).map { " " + $0 } ?? ""
            Diagnostics.shared.failure("live", "playlist host=\(source.url.host() ?? "-")\(route)", error)
            self.error = ErrorPresentation.reason(for: error)
        }
    }
}

#if !os(tvOS)
extension ChannelListView {
    /// The same groups in a vertical menu at the end of a long row, as on a video source (#10388).
    private func allGroupsMenu(_ groups: [String]) -> some View {
        Menu {
            Picker(L10n.text("Categories"), selection: $group) {
                Text(L10n.text("All")).tag(String?.none)
                ForEach(groups, id: \.self) { value in
                    Text(verbatim: groupTitle(value)).tag(String?.some(value))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                .glassSurface(.regular.interactive(), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.text("Categories"))
        .accessibilityIdentifier("live.groups.all")
    }

    /// The row's hidden groups, to bring one (or all) back, as a source's hidden categories do (#5562).
    @ViewBuilder fileprivate func hiddenGroupMenu(_ list: ChannelGroups) -> some View {
        Menu {
            ForEach(list.hiddenGroups, id: \.self) { value in
                Button(groupTitle(value)) {
                    store.tabLayout.setHidden(scope: groupPinScope, id: value, false, current: list.groups)
                }
            }
            Divider()
            Button(L10n.text("Show All")) { store.tabLayout.showAll(scope: groupPinScope) }
        } label: {
            FilterChipLabel(title: L10n.text("Hidden"))
        }
    }
}
#endif

#if os(tvOS)
/// A living-room channel guide, with what's on now and next when the playlist has a program guide (#802).
private struct TVChannelGuide: View {
    let source: LiveSource
    let channels: [Channel]
    @Binding var query: String
    @Binding var group: String?
    let loading: Bool
    let refreshing: Bool
    let error: String?
    let guideNote: String?
    let reload: () -> Void
    let editGuide: () -> Void
    @Environment(Store.self) private var store
    @Environment(LiveGuide.self) private var guide: LiveGuide?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedChannel: String?
    @FocusState private var searchFocused: Bool
    @State private var lastFocusedChannel: String?
    @State private var showingSearch = false
    private func channelGroups() -> ChannelGroups {
        ChannelGroups(channels: channels, group: group, query: query) {
            store.tabLayout.isHidden(scope: groupPinScope, id: $0)
        }
    }
    private func highlighted(_ list: ChannelGroups) -> Channel? {
        list.filtered.first { $0.id == (focusedChannel ?? lastFocusedChannel) } ?? list.filtered.first
    }

    var body: some View {
        let list = channelGroups()
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 18) {
                Text(source.name).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                Spacer()
                Button { showingSearch = true } label: {
                    Label(query.isEmpty ? L10n.text("Search channels") : query, systemImage: "magnifyingglass")
                        .lineLimit(1)
                }.controlButton().focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark") }
                        .controlButton().accessibilityLabel(L10n.text("Clear search"))
                }
                ChannelResponseTimesButton().controlButton()
                Button(action: editGuide) { Image(systemName: "calendar") }
                    .controlButton().accessibilityLabel(L10n.text("Program Guide"))
                Button(action: reload) { Image(systemName: "arrow.clockwise") }
                    .controlButton().disabled(refreshing).accessibilityLabel(L10n.text("Refresh"))
            }
            .tvFocusSection()
            // Up from below comes back to Search, where Down left, rather than the end of the bar.
            .defaultFocus($searchFocused, true, priority: .userInitiated)

            if let channel = highlighted(list) {
                HStack(alignment: .center, spacing: 48) {
                    VStack(alignment: .leading, spacing: 18) {
                        Label(L10n.text("Live TV"), systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 21, weight: .semibold)).foregroundStyle(.secondary)
                        Text(channel.displayName).font(.system(size: 52, weight: .bold)).lineLimit(2)
                        HStack(spacing: 18) {
                            Text(channel.displayGroup)
                            if store.isFavorite(channel) { Image(systemName: "heart.fill") }
                        }.font(.system(size: 24)).foregroundStyle(.secondary)
                        NowAndNext(channel: channel).font(.system(size: 24))
                        if let guideNote { Text(guideNote).font(.system(size: 21)).foregroundStyle(Brand.amber).lineLimit(2) }
                        ProgrammeCatchupButton(channel: channel, play: watch).controlButton()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    TVGuideLogo(channel: channel, size: 112)
                        .frame(width: 350, height: 198)
                        .background(TVStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                        // The channel's live picture once focus rests on it for a second (#3843), as in APTV.
                        .overlay {
                            if focusedChannel != nil, LiveChannelPreview.previews(channel.url) {
                                LiveChannelPreview(channel: channel, delay: .seconds(1)).id(channel.id)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .frame(minHeight: 218)
                // The full width is one section, so Down from anywhere in the top bar reaches Replay Programs (at the
                // left, it was out of line with the search button) before the groups, and Up from the groups returns.
                .tvFocusSection()
            }

            if !channels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        category(L10n.text("All"), value: nil, list: list)
                        ForEach(store.pinnedTabs.arrange(list.shownGroups, scope: groupPinScope, id: \.self), id: \.self) { value in
                            category(value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value), value: value, list: list)
                        }
                        if !list.hiddenGroups.isEmpty { hiddenGroupsCategory(list) }
                    }.padding(4)
                }.scrollClipDisabled().tvFocusSection()
            }

            if loading {
                LoadingCard(maxWidth: LoadingCard.compact) { .server(source.url.host(), title: L10n.text("Loading channels…")) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
                ErrorState(title: L10n.text("Unable to Load Channels"),
                           message: shown.message,
                           details: shown.details, retry: reload,
                           // A dead playlist can be removed right here (#3120), but only when it was added as its
                           // own subscription; built-in platforms and subscription-member playlists can only be
                           // hidden, so the button is hidden otherwise.
                           alternate: store.playlistSubscription(source).map { entry in
                               (L10n.text("Remove Playlist"), "trash", { store.removeSubscription(entry); dismiss() })
                           },
                           goBack: { dismiss() }, busy: refreshing)
                Spacer()
            } else if list.filtered.isEmpty {
                EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Channels"), fills: true)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L10n.text("Channels: %lld", list.filtered.count))
                        Spacer()
                        Text(L10n.text("Live TV"))
                    }.font(.system(size: 20)).foregroundStyle(.secondary)
                    LineCheckNote().font(.system(size: 20)).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(list.filtered) { channel in
                                channelRow(channel)
                                    .focused($focusedChannel, equals: channel.id)
                            }
                        }.padding(4)
                    }
                    // Rows run on to the screen's bottom edge, but never up over the count above them (#11218).
                    .scrollClipDisabled().clipShape(BelowTopEdge()).tvFocusSection()
                }
            }
        }
        .padding(.horizontal, Layout.gutter).padding(.top, 24).padding(.bottom, 24)
        .screenBackdrop()
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: focusedChannel) { _, channel in if let channel { lastFocusedChannel = channel } }
        #if DEBUG
        // `-qaGuideFocus <index>` puts focus on that channel once the list shows, for the preview (#3843).
        .task(id: list.filtered.count) {
            let index = UserDefaults.standard.integer(forKey: "qaGuideFocus")
            guard index > 0, list.filtered.indices.contains(index - 1) else { return }
            try? await Task.sleep(for: .seconds(1))
            focusedChannel = list.filtered[index - 1].id
        }
        #endif
        .fullScreenCover(isPresented: $showingSearch) {
            NavigationStack {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(list.filtered) { channel in
                            Button {
                                showingSearch = false
                                watch(channel)
                            } label: {
                                HStack(spacing: 24) {
                                    TVGuideLogo(channel: channel, size: 54)
                                    Text(channel.displayName)
                                    Spacer()
                                    Image(systemName: "play.fill")
                                }.padding(20)
                            }.buttonStyle(TVGuideRowStyle())
                        }
                        if list.filtered.isEmpty { Text(L10n.text("No Matching Channels")) }
                    }.padding(48)
                }
                .pageSearchable(text: $query, prompt: L10n.text("Search channels"))
                .screenBackdrop()
            }.onExitCommand { showingSearch = false }
        }
    }

    private var groupPinScope: String { PinnedTabs.scope(kind: "live", owner: source.id) }
    /// Opens the hidden groups, each of which shows again when chosen.
    private func hiddenGroupsCategory(_ list: ChannelGroups) -> some View {
        Menu {
            ForEach(list.hiddenGroups, id: \.self) { value in
                Button(value.isEmpty ? L10n.text("Ungrouped") : ContentText.display(value)) {
                    store.tabLayout.setHidden(scope: groupPinScope, id: value, false, current: list.groups)
                }
            }
            Divider()
            Button(L10n.text("Show All")) { store.tabLayout.showAll(scope: groupPinScope) }
        } label: {
            Text(L10n.text("Hidden"))
        }
        .buttonStyle(TVGuideCategoryStyle(selected: false))
    }

    @ViewBuilder private func category(_ title: String, value: String?, list: ChannelGroups) -> some View {
        let pinned = value.map { store.pinnedTabs.contains(scope: groupPinScope, id: $0) } ?? false
        let button = Button { group = value; focusedChannel = nil; lastFocusedChannel = nil } label: {
            HStack(spacing: 8) {
                if pinned { Image(systemName: "pin.fill").font(.system(size: 16)) }
                Text(title)
            }
        }
        .buttonStyle(TVGuideCategoryStyle(selected: group == value))
        .accessibilityAddTraits(group == value ? [.isSelected] : [])
        // "All" (nil) is the row's fixed head: only the source's own groups pin.
        if let value {
            button.contextMenu {
                PinTabButton(pinned: pinned) {
                    store.pinnedTabs.toggle(scope: groupPinScope, id: value)
                    if !pinned { group = value; focusedChannel = nil; lastFocusedChannel = nil }
                }
                Button {
                    store.tabLayout.setHidden(scope: groupPinScope, id: value, true, current: list.groups)
                    if group == value { group = nil }
                } label: { Label(L10n.text("Hide"), menuIcon: "eye.slash") }
            }
        } else {
            button
        }
    }

    /// Plays a channel with the whole playlist to switch through in the player (#1010).
    private func watch(_ channel: Channel) { store.watch(channel, in: LiveLineup(title: source.name, channels: channels), guide: guide, source: source) }

    private func channelRow(_ channel: Channel) -> some View {
        Button { watch(channel) } label: {
            HStack(spacing: 26) {
                TVGuideLogo(channel: channel, size: 52).frame(width: 100)
                Rectangle().fill(.primary.opacity(0.12)).frame(width: 1, height: 48)
                Text(channel.displayName).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 20)
                NowOnText(channel: channel, otherwise: channel.displayGroup).font(.system(size: 22)).opacity(0.65).lineLimit(1)
                ChannelResponseBadge(channel: channel).font(.system(size: 20)).opacity(0.75)
                if store.isFavorite(channel) { Image(systemName: "heart.fill").font(.system(size: 20)) }
                Image(systemName: "play.fill").font(.system(size: 20)).frame(width: 44)
            }.padding(.horizontal, 22).frame(height: 90)
        }
        .buttonStyle(TVGuideRowStyle())
        .contextMenu {
            Button { store.toggleFavorite(channel) } label: {
                Label(store.isFavorite(channel) ? L10n.text("Remove %@ from favorites", channel.name) : L10n.text("Add %@ to favorites", channel.name),
                      systemImage: store.isFavorite(channel) ? "heart.slash" : "heart")
            }
            ChannelLineMenuItems(channel: channel)
        }
        .accessibilityLabel("\(channel.name), \(channel.displayGroup), \(L10n.text("Play"))")
    }
}

private struct TVGuideLogo: View {
    let channel: Channel
    let size: CGFloat
    private var letter: some View {
        Text(String(channel.name.prefix(1))).font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(Color.white)
    }
    var body: some View {
        ZStack {
            if let url = channel.logo {
                LogoImage(url: url, pixels: 256) { letter }.padding(5)
            } else {
                letter
            }
        }.frame(width: size, height: size)
            .background(TVStyle.raised, in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Clips at the top edge alone.
private struct BelowTopEdge: Shape {
    func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX - 200, y: rect.minY, width: rect.width + 400, height: rect.height + 200)) }
}

private struct TVGuideRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }
    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .background(focused ? Color.white : TVStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                .scaleEffect(configuration.isPressed ? 0.99 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

private struct TVGuideCategoryStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { Category(configuration: configuration, selected: selected) }
    private struct Category: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label.font(.system(size: 23, weight: .semibold))
                .padding(.horizontal, 24).padding(.vertical, 13)
                .foregroundStyle(selected ? Brand.onAccent : Color.white)
                .background(selected ? Brand.accent : TVStyle.raised, in: Capsule())
                .overlay { Capsule().strokeBorder(focused ? Color.white : .clear, lineWidth: 3).padding(-5) }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
        }
    }
}
#endif

struct FavoritesView: View {
    @Environment(Store.self) private var store
    /// The comic favorites and the bookshelf, kept in their own stores as Discover's movies are
    /// (#6854): they show here too, so every saved title is on the one page (#9080, #6858).
    @State private var mangaStore = MangaStore.shared
    @State private var novelStore = NovelStore.shared
    /// The book a bookshelf card opened, for its reader.
    @State private var reading: NovelReading?
    /// The kind the chips show alone, e.g. only live channels (#480), one of the viewer's folders as
    /// `folder:<id>` (#1540), or the comics or the bookshelf as `manga` / `novels`; empty shows
    /// everything. An older build reads a folder's or a shelf's value as no kind: everything.
    @AppStorage("favoritesFilter") private var filterKind = ""
    /// What the page's search looks for (#7271).
    @State private var query = ""
    /// How each kind is ordered (#7190); pinned favorites come first in every order.
    @StoredSetting(FavoriteSort.key) private var sort = FavoriteSort.added
    #if !os(tvOS)
    /// Two posters to a row on a phone, or the usual three (#4469).
    @StoredSetting(FavoritePosterSize.key) private var posterSize = FavoritePosterSize.medium
    @State private var naming: FavoriteFolderNaming?
    /// The favorites chosen while the page is selecting, by key, to put in a folder or remove together (#8922, #8885);
    /// nil when it isn't.
    @State private var selected: Set<String>?
    @State private var confirmsRemoval = false
    @State private var playlistNaming: VideoPlaylistNaming?
    #endif
    @StoredSetting(LiveStatusProbe.enabledKey) private var showsOnAirBadges = true
    @StoredSetting(LiveStatusProbe.hidesOfflineKey) private var hidesOfflineLive = false
    /// Live room statuses probed while Hide Off-Air Rooms is on (#11085).
    @State private var liveStatuses: [URL: LiveStatusProbe.Status] = [:]
    /// The chosen folder while it exists.
    private var folder: FavoriteFolder? {
        guard filterKind.hasPrefix(Self.folderPrefix) else { return nil }
        return store.favorites.folder(id: String(filterKind.dropFirst(Self.folderPrefix.count)))
    }
    private static let folderPrefix = "folder:"
    /// The chosen video playlist (#6024), as `playlist:<id>`, while it exists. An older build reads it as no kind.
    private var playlist: VideoPlaylist? {
        guard filterKind.hasPrefix(Self.playlistPrefix) else { return nil }
        return store.videoPlaylists.playlist(id: String(filterKind.dropFirst(Self.playlistPrefix.count)))
    }
    private static let playlistPrefix = "playlist:"
    /// Not while their own section is hidden: with no source left for it, or where the app has none.
    private var hasManga: Bool { !store.hiddenSections.contains(.manga) && !mangaStore.favorites.isEmpty }
    private var hasNovels: Bool { !store.hiddenSections.contains(.novels) && !novelStore.shelf.isEmpty }
    /// The comics alone, or the bookshelf alone, while either has anything on it; else everything,
    /// so the page is never empty.
    private var mangaOnly: Bool { filterKind == "manga" && hasManga }
    private var novelsOnly: Bool { filterKind == "novels" && hasNovels }
    /// Nothing to show: no favorites, no Discover movies asked for, no video playlist, and neither
    /// shelf has anything on it.
    private var isEmpty: Bool {
        store.visibleFavorites.isEmpty && store.unavailableFavorites.isEmpty
            && (!showsDiscoverMovies || store.followedTitles.count == 0)
            && store.videoPlaylists.playlists.isEmpty && !hasManga && !hasNovels
    }
    /// The comic favorites the page shows: with everything, or alone under their chip; in no folder
    /// or playlist, and not while selecting, as Discover's movies aren't. The search finds them by
    /// title or author, as typed or by pinyin, as their own page's does (#7271).
    private var mangaFavorites: [MangaLibrary.Favorite] {
        guard hasManga, !selecting, folder == nil, playlist == nil, filter == nil || mangaOnly, !novelsOnly else { return [] }
        let favorites = mangaStore.favoritesByUpdates
        let typed = SourceNameMatch.Query(query)
        guard !typed.isEmpty else { return favorites }
        SourceNameMatch.warm(favorites.flatMap { [$0.comic.title, $0.comic.subtitle] })
        return favorites.filter { SourceNameMatch.matches(typed, $0.comic.title) || SourceNameMatch.matches(typed, $0.comic.subtitle) }
    }
    /// The bookshelf the page shows, on the same terms as the comics.
    private var shelfBooks: [NovelLibrary.ShelfBook] {
        guard hasNovels, !selecting, folder == nil, playlist == nil, filter == nil || novelsOnly, !mangaOnly else { return [] }
        let shelf = NovelLibrary.shown(novelStore.shelf)
        let typed = SourceNameMatch.Query(query)
        guard !typed.isEmpty else { return shelf }
        SourceNameMatch.warm(shelf.flatMap { [$0.book.name, $0.book.author] })
        return shelf.filter { SourceNameMatch.matches(typed, $0.book.name) || SourceNameMatch.matches(typed, $0.book.author) }
    }
    /// The chosen kind while there are favorites of it; else everything, so the page is never empty.
    private var filter: FavoriteKind? {
        FavoriteKind(rawValue: filterKind).flatMap { store.visibleKinds.contains($0) ? $0 : nil }
    }
    /// The visible favorites the page shows: in the chosen folder, found by the search, pinned ones first, then in the
    /// chosen order.
    private func shelf() -> [FavoriteItem] {
        var items = store.visibleFavorites
        if let folder {
            let keys = Set(folder.keys)
            items = items.filter { keys.contains($0.key) }
        }
        items = Favorites.matching(items, query)
        return Favorites.arranged(items, sort: sort, pins: store.favorites.pins, watched: sort == .watched ? lastWatched : [:])
    }
    /// Favorites whose source is off or gone (#10240, #10031), found by the page's search like the shelf:
    /// shown under Source Unavailable instead of vanishing with their source. In a folder only that
    /// folder's own (#11173). Not in a playlist, not while selecting, and only with everything or their own kind's chip.
    private var unavailable: [FavoriteItem] {
        guard !selecting, playlist == nil, !mangaOnly, !novelsOnly,
              filter == nil || filter == .video || filter == .episode else { return [] }
        var items = store.unavailableFavorites.filter { filter == nil || $0.kind == filter }
        if let folder {
            let keys = Set(folder.keys)
            items = items.filter { keys.contains($0.key) }
        }
        return Favorites.matching(items, query)
    }
    /// When each title was last played, by its place in Continue Watching.
    private var lastWatched: [String: Date] {
        var dates: [String: Date] = [:]
        for entry in store.playbackHistory.entries {
            let scope = EpisodeSkipSettings.scope(origin: entry.context.origin, source: entry.context.sourceKey, video: entry.context.videoID)
            if entry.updatedAt > dates[scope] ?? .distantPast { dates[scope] = entry.updatedAt }
        }
        return dates
    }
    private func shows(_ kind: FavoriteKind, in shelf: [FavoriteItem]) -> Bool {
        !mangaOnly && !novelsOnly && (filter == nil || filter == kind) && shelf.contains { $0.kind == kind }
    }
    /// Whether titles starred on Discover show here too (#6854, #8574).
    @StoredSetting("favorites.discoverMovies") private var showsDiscoverMovies = false
    /// Discover favorites show with everything and with Films, in no folder.
    private func discoverFavorites<Title: DiscoverFavorite>(_ titles: [Title]) -> [Title] {
        guard showsDiscoverMovies, !selecting, folder == nil, playlist == nil, !mangaOnly, !novelsOnly,
              filter == nil || filter == .video else { return [] }
        let typed = SourceNameMatch.Query(query)
        guard !typed.isEmpty else { return titles }
        return titles.filter { SourceNameMatch.matches(typed, $0.name) }
    }
    /// The page is selecting: its cards are ticked, not opened. Never on Apple TV, and not in a playlist, whose entries
    /// have their own menus.
    private var selecting: Bool {
        #if os(tvOS)
        false
        #else
        selected != nil && playlist == nil
        #endif
    }
    var body: some View {
        Group {
            if isEmpty {
                EmptyPage(symbol: AppSection.favorites.icon, title: L10n.text("No Favorites Yet"),
                          message: L10n.text("Save a live channel, a video, an episode, a song, or a cloud file with the heart."),
                          action: AppSection.live.title, actionSymbol: AppSection.live.icon, perform: { store.section = .live })
            } else {
                let shelf = shelf()
                let unavailable = unavailable
                let movies = discoverFavorites(store.followedTitles.titles)
                let series = discoverFavorites(store.followedTitles.series.shows)
                let manga = mangaFavorites
                let books = shelfBooks
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        if let error = store.favorites.persistenceError {
                            StatusNotice(text: L10n.text("Unable to save favorites: %@", error))
                        }
                        if let error = store.videoPlaylists.persistenceError { StatusNotice(text: error) }
                        filterBar
                        if let playlist {
                            // A playlist shows only its own entries, in their order, favorites or not.
                            VideoPlaylistSection(playlist: playlist, rename: renamePlaylist(playlist)) { filterKind = "" }
                        } else {
                            if (shelf.isEmpty || mangaOnly || novelsOnly) && unavailable.isEmpty && movies.isEmpty && series.isEmpty && manga.isEmpty && books.isEmpty {
                                if !query.isEmpty {
                                    EmptyResults.search(query)
                                } else if folder != nil {
                                    EmptyResults(symbol: "folder", title: L10n.text("No Favorites in This Folder"),
                                                 message: L10n.text("Add favorites to this folder from their menus."))
                                }
                            }
                            // As one block: section by section, a grid jumped to its place while its heading slid there.
                            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                                if shows(.live, in: shelf) { liveSection(shelf) }
                                if shows(.video, in: shelf) { filmSection(shelf) }
                                if !movies.isEmpty { discoverSection(movies, L10n.text("Favorite Movies")) }
                                if !series.isEmpty { discoverSection(series, L10n.text("Favorite TV Shows")) }
                                if shows(.episode, in: shelf) { episodeSection(shelf) }
                                if shows(.music, in: shelf) { musicSection(shelf) }
                                if shows(.cloud, in: shelf) { cloudSection(shelf) }
                                if !manga.isEmpty { mangaSection(manga) }
                                if !books.isEmpty { novelSection(books) }
                                if !unavailable.isEmpty { unavailableSection(unavailable) }
                            }
                            .id(filterKind)
                            .transition(ContinuousMotion.panelTransition)
                        }
                    }
                    // Another chip: what it leaves out goes before what it shows comes in.
                    .animation(ContinuousMotion.settle, value: filterKind)
                    .pageContainer()
                }
                .browseSearchable(text: $query, prompt: L10n.text("Search Favorites"))
            }
        }
        .screenBackdrop()
        .tabTitle(L10n.text("Favorites"))
        .shelfReader($reading)
        // The shelves' new-chapter checks, as their own pages start them; each waits its own
        // interval, so opening this page doesn't ask every source again.
        .onAppear {
            if hasManga { mangaStore.checkUpdates() }
            if hasNovels { novelStore.checkShelf() }
        }
        .task(id: sort == .type ? store.favorites.revision : -1) { await findTypes() }
        #if !os(tvOS)
        .toolbar {
            if selecting {
                ToolbarItemGroup(placement: .primaryAction) { selectionButtons }
            } else if !isEmpty {
                ToolbarItem(placement: .primaryAction) { optionsMenu }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if selecting { selectionBar } }
        .onChange(of: isEmpty) { _, empty in if empty { selected = nil } }
        .onChange(of: playlist?.id) { _, shown in if shown != nil { selected = nil } }
        .favoriteFolderNaming($naming) { id, items in
            // Made for favorites: they go in, and the page stays where it was. An empty one is shown.
            if items.isEmpty { filterKind = Self.folderPrefix + id } else { finishSelecting() }
        }
        .videoPlaylistNaming($playlistNaming) { filterKind = Self.playlistPrefix + $0 }
        #if DEBUG
        // `-qaFavoritesQuery <text>` opens the page with that search typed.
        .onAppear { if let typed = UserDefaults.standard.string(forKey: "qaFavoritesQuery") { query = typed } }
        #endif
        .environment(\.favoritesShelf, FavoriteShelfActions(newFolder: { naming = .new([$0]) }))
        #else
        .environment(\.favoritesShelf, FavoriteShelfActions(newFolder: nil))
        #endif
    }

    #if !os(tvOS)
    /// Order, poster size and the viewer's folders, in the bar.
    private var optionsMenu: some View {
        Menu {
            if playlist == nil, !store.visibleFavorites.isEmpty {
                Button(L10n.text("Select"), menuIcon: "checkmark.circle") { withAnimation(.smooth(duration: 0.25)) { selected = [] } }
                    .accessibilityIdentifier("favorites.select")
                Divider()
            }
            sortPicker
            Picker(L10n.text("Poster Size"), menuIcon: "square.grid.2x2", selection: $posterSize) {
                Label(L10n.text("Large"), menuIcon: "square.grid.2x2").tag(FavoritePosterSize.large)
                Label(L10n.text("Medium"), menuIcon: "square.grid.3x3").tag(FavoritePosterSize.medium)
            }
            .pickerStyle(.inline)
            if canHideOfflineLive {
                Toggle(L10n.text("Hide Off-Air Rooms"), menuIcon: "eye.slash", isOn: $hidesOfflineLive)
                    .accessibilityIdentifier("favorites.hideOfflineLive")
            }
            Divider()
            Button(L10n.text("New Folder…"), menuIcon: "folder.badge.plus") { naming = .new([]) }
                .accessibilityIdentifier("favorites.newFolder")
            Button(L10n.text("New Video Playlist…"), menuIcon: "text.badge.plus") { playlistNaming = .new }
                .accessibilityIdentifier("favorites.newVideoPlaylist")
            if let folder {
                FavoriteHomeFolderToggle(folder: folder)
                Button(L10n.text("Rename Folder…"), menuIcon: "pencil") { naming = .rename(folder) }
                Button(L10n.text("Delete Folder"), menuIcon: "trash", role: .destructive) {
                    withAnimation(.smooth) { filterKind = ""; store.favorites.deleteFolder(folder.id) }
                }
            }
        } label: {
            Label(L10n.text("View Options"), systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityIdentifier("favorites.options")
        .help(L10n.text("View Options"))
    }

    /// The favorites the page shows now, which Select All picks.
    private var shownFavorites: [FavoriteItem] {
        shelf().filter { item in
            guard filter == nil || item.kind == filter else { return false }
            if case .live(let channel) = item {
                return LiveStatusProbe.showsInFavorites(channel, status: liveStatuses[channel.url], hidingOffline: hidingOfflineLive)
            }
            return true
        }
    }

    private func finishSelecting() { withAnimation(.smooth(duration: 0.25)) { selected = nil } }

    @ViewBuilder private var selectionButtons: some View {
        let chosen = selected ?? [], keys = Set(shownFavorites.map(\.key))
        let everything = !keys.isEmpty && chosen.isSuperset(of: keys)
        Button(L10n.text(everything ? "Deselect All" : "Select All")) { selected = everything ? chosen.subtracting(keys) : chosen.union(keys) }
            .accessibilityIdentifier("favorites.selectAll")
        Button(L10n.text("Done"), action: finishSelecting)
            .fontWeight(.semibold)
            .accessibilityIdentifier("favorites.done")
    }

    /// Add to Folder and Remove, for everything picked, over the page's bottom edge as the Sources page's bar is.
    private var selectionBar: some View {
        let favorites = store.favorites
        let items = store.visibleFavorites.filter { selected?.contains($0.key) == true }
        return GlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(favorites.folders) { folder in
                        Button(folder.name, menuIcon: "folder") {
                            favorites.add(items, toFolder: folder.id)
                            finishSelecting()
                        }
                    }
                    if !favorites.folders.isEmpty { Divider() }
                    Button(L10n.text("New Folder…"), menuIcon: "folder.badge.plus") { naming = .new(items) }
                    if let folder {
                        Divider()
                        Button(L10n.text("Remove from “%@”", folder.name), menuIcon: "folder.badge.minus") {
                            withAnimation(.smooth) { favorites.take(items, outOfFolder: folder.id) }
                            finishSelecting()
                        }
                    }
                } label: {
                    Text(L10n.text("Add to Folder")).lineLimit(1).minimumScaleFactor(0.8)
                }
                .controlButton()
                .accessibilityIdentifier("favorites.selected.folder")
                Button(role: .destructive) { confirmsRemoval = true } label: {
                    Text(L10n.text("Remove (%lld)", items.count)).lineLimit(1).minimumScaleFactor(0.8).monospacedDigit()
                        .foregroundStyle(Brand.rose)
                }
                .controlButton()
                .accessibilityIdentifier("favorites.selected.remove")
                .confirmationDialog(L10n.text("Remove %lld from Favorites?", items.count), isPresented: $confirmsRemoval, titleVisibility: .visible) {
                    Button(L10n.text("Remove from Favorites"), role: .destructive) {
                        withAnimation(.smooth) { favorites.remove(items) }
                        finishSelecting()
                    }
                    Button(L10n.text("Cancel"), role: .cancel) {}
                }
            }
            .disabled(items.isEmpty)
        }
        .appControlSize(.large)
        .padding(.horizontal, Layout.gutter).padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
    #endif

    /// By Type for favorites whose pages haven't been opened since types are kept: what their kept TMDB matches say.
    /// Reads this device only; no source and no server is asked.
    private func findTypes() async {
        guard sort == .type else { return }
        var found: [String: FavoriteType] = [:]
        for item in store.favorites.items {
            let video: FavoriteVideo
            switch item {
            case .video(let saved): video = saved
            case .episode(let episode): video = episode.video
            default: continue
            }
            guard !Task.isCancelled else { return }
            guard let scope = item.watchScope, store.favorites.types[scope] == nil, found[scope] == nil,
                  let details = await TMDBMatchStore.shared.kept(for: TMDBMatchStore.key(source: video.sourceKey, video: video.videoID))?.details else { continue }
            found[scope] = FavoriteType(details: details)
        }
        if !found.isEmpty { withAnimation(.smooth) { store.favorites.setTypes(found) } }
    }

    /// A card that can be ticked while the page is selecting.
    @ViewBuilder private func selectable<Card: View>(_ item: FavoriteItem, onArtwork: Bool = false, inset: CGFloat = 8, @ViewBuilder card: () -> Card) -> some View {
        #if os(tvOS)
        card()
        #else
        card().modifier(FavoriteSelectable(item: item, selected: $selected, onArtwork: onArtwork, inset: inset))
        #endif
    }

    private static func title(_ type: FavoriteType?) -> String {
        switch type {
        case .series: L10n.text("TV Series")
        case .movie: L10n.text("Movies")
        case .anime: L10n.text("Animation")
        case .variety: L10n.text("Variety Shows")
        case .short: L10n.text("Short Dramas")
        case .documentary: L10n.text("Documentaries")
        case nil: L10n.text("Other")
        }
    }

    private var sortPicker: some View {
        Picker(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down", selection: $sort) {
            Label(L10n.text("Date Added"), menuIcon: "calendar").tag(FavoriteSort.added)
            Label(L10n.text("Name"), menuIcon: "textformat").tag(FavoriteSort.name)
            Label(L10n.text("Recently Watched"), menuIcon: "clock").tag(FavoriteSort.watched)
            Label(L10n.text("By Source"), menuIcon: "square.stack").tag(FavoriteSort.source)
            Label(L10n.text("By Type"), menuIcon: "film").tag(FavoriteSort.type)
        }
        .pickerStyle(.inline)
    }

    /// One chip per kind that has favorites, with the sections' own names, then the comics and the
    /// bookshelf while either has anything on it, then one per folder (#1540). Apple TV leads
    /// with the order, which its page has no bar for.
    @ViewBuilder private var filterBar: some View {
        let folders = store.favorites.folders
        #if os(tvOS)
        let shown = true
        #else
        let shelves = (!hasManga ? 0 : 1) + (!hasNovels ? 0 : 1)
        let shown = store.visibleKinds.count + shelves > 1 || !folders.isEmpty || !store.videoPlaylists.playlists.isEmpty
        #endif
        if shown {
            ChipRow {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        #if os(tvOS)
                        Menu {
                            sortPicker
                            if canHideOfflineLive {
                                Divider()
                                Toggle(L10n.text("Hide Off-Air Rooms"), menuIcon: "eye.slash", isOn: $hidesOfflineLive)
                                    .accessibilityIdentifier("favorites.hideOfflineLive")
                            }
                        } label: {
                            Label(L10n.text("Sort By"), systemImage: "arrow.up.arrow.down").lineLimit(1).fixedSize()
                        }
                        .controlButton()
                        #endif
                        Chip(title: L10n.text("All"),
                             selected: filter == nil && folder == nil && playlist == nil && !mangaOnly && !novelsOnly) { filterKind = "" }
                        if store.visibleKinds.count > 1 {
                            ForEach(store.visibleKinds, id: \.self) { kind in
                                Chip(title: title(kind), selected: filter == kind) { filterKind = kind.rawValue }
                                    .accessibilityIdentifier("favorites.filter.\(kind.rawValue)")
                            }
                        }
                        if hasManga {
                            Chip(title: L10n.text("Manga"), selected: mangaOnly) { filterKind = "manga" }
                                .accessibilityIdentifier("favorites.filter.manga")
                        }
                        if hasNovels {
                            Chip(title: L10n.text("Novels"), selected: novelsOnly) { filterKind = "novels" }
                                .accessibilityIdentifier("favorites.filter.novels")
                        }
                        ForEach(folders) { item in
                            Chip(title: item.name, selected: folder?.id == item.id, symbol: "folder") {
                                filterKind = Self.folderPrefix + item.id
                            }
                            .accessibilityIdentifier("favorites.folder.\(item.name)")
                            #if os(tvOS)
                            .contextMenu { FavoriteHomeFolderToggle(folder: item) }
                            #else
                            .contextMenu {
                                FavoriteHomeFolderToggle(folder: item)
                                Button(L10n.text("Rename Folder…"), menuIcon: "pencil") { naming = .rename(item) }
                                Button(L10n.text("Delete Folder"), menuIcon: "trash", role: .destructive) {
                                    withAnimation(.smooth) {
                                        if folder?.id == item.id { filterKind = "" }
                                        store.favorites.deleteFolder(item.id)
                                    }
                                }
                            }
                            #endif
                        }
                        // The viewer's video playlists (#6024), after the folders.
                        ForEach(store.videoPlaylists.playlists) { item in
                            Chip(title: item.name, selected: playlist?.id == item.id, symbol: "list.bullet.rectangle") {
                                filterKind = Self.playlistPrefix + item.id
                            }
                            .accessibilityIdentifier("favorites.videoPlaylist.\(item.name)")
                        }
                    }
                }.padding(.vertical, 4)
            }
            .tvFocusSection()
        }
    }

    /// Renaming the playlist, where the page can ask for a name (not Apple TV).
    private func renamePlaylist(_ playlist: VideoPlaylist) -> (() -> Void)? {
        #if os(tvOS)
        return nil
        #else
        return { playlistNaming = .rename(playlist) }
        #endif
    }

    private func title(_ kind: FavoriteKind) -> String {
        switch kind {
        case .live: L10n.text("Live TV")
        case .video: L10n.text("Films")
        case .episode: L10n.text("Saved Episodes")
        case .music: L10n.text("Liked Songs")
        case .cloud: L10n.text("Cloud Files")
        }
    }

    private var posterColumns: [GridItem] {
        #if os(tvOS)
        Layout.posterColumns
        #else
        posterSize.columns
        #endif
    }

    /// A kind's favorites as poster cards; ordered by source or type, each one's under its own name (#4657, #7636).
    @ViewBuilder private func posterGrid<Card: View>(_ items: [FavoriteItem], @ViewBuilder card: @escaping (FavoriteItem) -> Card) -> some View {
        if sort == .source || sort == .type {
            let pinned = items.filter { store.favorites.isPinned($0) }
            let rest = items.filter { !store.favorites.isPinned($0) }
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if !pinned.isEmpty { sourceGrid(L10n.text("Pinned"), pinned, card: card) }
                if sort == .source {
                    ForEach(FavoriteSourceGroup.make(rest)) { group in sourceGrid(group.name, group.items, card: card) }
                } else {
                    ForEach(FavoriteTypeGroup.make(rest, types: store.favorites.types)) { group in sourceGrid(Self.title(group.type), group.items, card: card) }
                }
            }
        } else {
            LazyVGrid(columns: posterColumns, spacing: Layout.gridRowSpacing) {
                ForEach(items) { card($0) }
            }
            .levelsPosterTitles()
        }
    }

    private func sourceGrid<Card: View>(_ name: String, _ items: [FavoriteItem], @ViewBuilder card: @escaping (FavoriteItem) -> Card) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            Text(name).font(.headline).foregroundStyle(.secondary).lineLimit(1)
            LazyVGrid(columns: posterColumns, spacing: Layout.gridRowSpacing) {
                ForEach(items) { card($0) }
            }
            .levelsPosterTitles()
        }
    }

    /// Whether a channel's card has a menu of its own showing Pin to Top and the folders: iPhone, iPad and
    /// Mac do, previewable or not (#7593); Apple TV's card has none, so the page adds one.
    private static var hasOwnMenu: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    private var hasProbeableLive: Bool {
        store.visibleFavorites.contains {
            if case .live(let channel) = $0 { return LiveStatusProbe.probes(channel) }
            return false
        }
    }
    private var canHideOfflineLive: Bool { showsOnAirBadges && hasProbeableLive }
    private var hidingOfflineLive: Bool { showsOnAirBadges && hidesOfflineLive }

    private func visibleLive(in shelf: [FavoriteItem]) -> [FavoriteItem] {
        shelf.filter { item in
            guard case .live(let channel) = item else { return false }
            return LiveStatusProbe.showsInFavorites(channel, status: liveStatuses[channel.url], hidingOffline: hidingOfflineLive)
        }
    }

    private func liveSection(_ shelf: [FavoriteItem]) -> some View {
        let all = shelf.compactMap { item -> Channel? in
            if case .live(let channel) = item { return channel }
            return nil
        }
        let shown = visibleLive(in: shelf)
        let probeKey = hidingOfflineLive ? all.filter(LiveStatusProbe.probes).map(\.url.absoluteString).joined(separator: "\n") : ""
        return VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Live TV"))
            if shown.isEmpty, hidingOfflineLive {
                HStack(spacing: 12) {
                    Text(L10n.text("All favorite live rooms are off air."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button(L10n.text("Show All")) { hidesOfflineLive = false }
                        .font(.subheadline)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
                    ForEach(shown) { item in
                        if case .live(let channel) = item {
                            // The other favorite channels are the ones to switch through in the player (#1010).
                            selectable(item, inset: 22) {
                                ChannelCard(channel: channel, showsStatus: true) { store.watchFavorite($0) }
                                    .favoriteMenu(item, name: channel.name, hasMenu: Self.hasOwnMenu)
                            }
                        }
                    }
                }
            }
        }
        .tvFocusSection()
        .task(id: probeKey) {
            guard hidingOfflineLive else { return }
            let rooms = all.filter(LiveStatusProbe.probes)
            guard !rooms.isEmpty else { return }
            for room in rooms {
                if let cached = await LiveStatusProbe.shared.cached(room) {
                    liveStatuses[room.url] = cached
                }
            }
            await withTaskGroup(of: (URL, LiveStatusProbe.Status?).self) { group in
                for room in rooms {
                    group.addTask { (room.url, await LiveStatusProbe.shared.probe(room)) }
                }
                for await (url, status) in group {
                    // A check cut short says nothing: the rooms keep what was known.
                    guard !Task.isCancelled else { return }
                    if let status {
                        liveStatuses[url] = status
                    } else {
                        liveStatuses.removeValue(forKey: url)
                    }
                }
            }
        }
    }

    private func filmSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Films"))
            posterGrid(shelf.filter { $0.kind == .video }) { item in
                if case .video(let video) = item { selectable(item, onArtwork: true) { FavoriteFilmCard(video: video) } }
            }
        }
        .tvFocusSection()
    }

    /// Titles starred on Discover, as its own shelves draw them.
    private func discoverSection<Title: DiscoverFavorite>(_ titles: [Title], _ heading: String) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: heading)
            LazyVGrid(columns: Layout.posterColumns, spacing: Layout.gridRowSpacing) {
                ForEach(titles) { title in
                    DiscoverFavoriteLink(title: title) {
                        DiscoverFavoriteTile(title: title, width: Layout.posterMin)
                    }
                }
            }
        }
        .tvFocusSection()
        // The tiles' scores, as on Discover's shelf: kept without scores, the Worker has them.
        .task(id: titles.map(\.id)) { await LibraryRatings.shared.load(titles.map(\.ratingTitle)) }
    }

    private func episodeSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Saved Episodes"))
            posterGrid(shelf.filter { $0.kind == .episode }) { item in
                if case .episode(let episode) = item { selectable(item, onArtwork: true) { FavoriteEpisodeCard(episode: episode) } }
            }
        }
        .tvFocusSection()
    }

    private func musicSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Liked Songs"))
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                ForEach(shelf.filter { $0.kind == .music }) { item in
                    if case .music(let saved) = item {
                        let track = store.favorites.liked(saved)
                        selectable(item) { HStack(spacing: 10) {
                            // Its menu (FavoriteMenuButton) has Pin to Top and the folders here.
                            MusicTrackRow(track: track, showsFavoriteMark: false) { store.music.play(track) }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            // The row's own menu has Unlike, which is how the remote removes it.
                            #if !os(tvOS)
                            FavoriteHeartButton(item: .music(track), name: track.title)
                                .fixedSize()
                            #endif
                        } }
                    }
                }
            }
        }
        .tvFocusSection()
    }

    /// The comic favorites (#9080), as their own page's grid draws them: new chapters first and
    /// badged, removal on a long press.
    private func mangaSection(_ favorites: [MangaLibrary.Favorite]) -> some View {
        let remaining = MangaProgressText.remainingCounts()
        return VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Manga"))
            LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(favorites) { favorite in
                    MangaComicLink(comic: favorite.comic, caption: MangaProgressText.updates([favorite.comic])[favorite.id],
                                   showsSource: true, newChapters: mangaStore.newChapters(favorite.comic),
                                   remainingChapters: remaining[favorite.id] ?? 0)
                        .contextMenu {
                            Button(L10n.text("Remove from Favorites"), systemImage: "heart.slash", role: .destructive) {
                                withAnimation(ContinuousMotion.rows) { mangaStore.toggleFavorite(favorite.comic) }
                            }
                        }
                }
            }
        }
        .tvFocusSection()
    }

    /// The bookshelf (#9080), as its own page draws it: a tap opens the reader where reading
    /// stopped, a long press offers the book's page and removal.
    private func novelSection(_ books: [NovelLibrary.ShelfBook]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Novels"))
            LazyVGrid(columns: NovelLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(books) { entry in
                    NovelShelfBookLink(entry: entry, reading: $reading)
                }
            }
        }
        .tvFocusSection()
    }

    /// Favorites whose source is off or gone (#10240, #10031): the same cards as Films and Saved
    /// Episodes, so a tap searches the current sources by title (`searchMissingFavoriteSource`, as on
    /// Watch Now) and the card's menu still offers Search Sources and Unlike. Nothing is deleted or
    /// re-saved here: turning the source back on returns the title to its own section.
    private func unavailableSection(_ items: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Source Unavailable"))
            Text(L10n.text("These favorites' source is off or gone. Tap one to search the current sources by title."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: posterColumns, spacing: Layout.gridRowSpacing) {
                ForEach(items) { item in
                    if case .video(let video) = item {
                        FavoriteFilmCard(video: video)
                    } else if case .episode(let episode) = item {
                        FavoriteEpisodeCard(episode: episode)
                    }
                }
            }
            .levelsPosterTitles()
        }
        .tvFocusSection()
    }

    private func cloudSection(_ shelf: [FavoriteItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Cloud Files"))
            LazyVStack(alignment: .leading, spacing: Layout.cardSpacing) {
                ForEach(shelf.filter { $0.kind == .cloud }) { item in
                    if case .cloud(let file) = item { selectable(item, inset: 20) { FavoriteCloudRow(file: file) } }
                }
            }
        }
        .tvFocusSection()
    }
}

/// Opens a saved film on its detail page, or reports that the source is gone.
struct FavoriteVideoOpener<Label: View>: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    private let video: FavoriteVideo
    private let label: Label

    init(video: FavoriteVideo, @ViewBuilder label: () -> Label) {
        self.video = video
        self.label = label()
    }

    var body: some View {
        if let listing = video.listingVideo(), let client = store.catalogClient(for: video) {
            RouteLink { VideoDetailView(video: listing, client: client) } label: { label }
                .buttonStyle(IgnoreStripDragCardStyle(drag: drag))
        } else {
            Button {
                if drag?.active != true { store.searchMissingFavoriteSource(video.videoName) }
            } label: { label }
            .cardButton()
        }
    }
}

/// NavigationLink activates on mouse-up; ignore that click while the home strip is dragging.
private struct IgnoreStripDragCardStyle: PrimitiveButtonStyle {
    var drag: StripDrag?
    func makeBody(configuration: Configuration) -> some View {
        Button {
            if drag?.active != true { configuration.trigger() }
        } label: {
            configuration.label
        }
        .cardButton()
    }
}

/// A saved film. The heart is a sibling of the poster button, so it does not open the title.
private struct FavoriteFilmCard: View {
    let video: FavoriteVideo
    @State private var hovering = false
    private var heartRevealed: Bool {
        #if os(macOS)
        hovering
        #else
        true
        #endif
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            FavoriteVideoOpener(video: video) {
                if let listing = video.listingVideo() {
                    PosterCard(video: listing)
                } else {
                    Text(video.videoName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                }
            }
            .favoriteMenu(.video(video), name: video.videoName)
            #if !os(tvOS)
            FavoriteHeartButton(item: .video(video), name: video.videoName, onArtwork: true, revealed: heartRevealed)
                .fixedSize()
                .padding(8)
            #endif
        }
        #if os(macOS)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        #endif
    }
}

/// A saved episode. Playing it does not remove the film favorite, and the heart removes only this episode.
private struct FavoriteEpisodeCard: View {
    @Environment(Store.self) private var store
    let episode: FavoriteEpisode
    @State private var hovering = false
    private var heartRevealed: Bool {
        #if os(macOS)
        hovering
        #else
        true
        #endif
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Button { store.play(episode) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if let listing = episode.video.listingVideo() {
                        PosterCard(video: listing)
                    } else {
                        Text(episode.video.videoName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    }
                    Text(episode.episodeName).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cardButton()
            .favoriteMenu(.episode(episode), name: episode.video.videoName)
            #if !os(tvOS)
            FavoriteHeartButton(item: .episode(episode), name: episode.video.videoName, onArtwork: true, revealed: heartRevealed)
                .fixedSize()
                .padding(8)
            #endif
        }
        .overlay(alignment: .topTrailing) { if hovering { detailsLink.padding(8).transition(.opacity) } }
        #if !os(tvOS)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        #endif
    }

    /// The title's page, where a click on the card only plays the episode. A pointer shows it, as on history cards.
    @ViewBuilder private var detailsLink: some View {
        if let listing = episode.video.listingVideo(), let client = store.catalogClient(for: episode.video) {
            RouteLink { VideoDetailView(video: listing, client: client) } label: {
                Image(systemName: "info").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).artworkBadge()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Show Details")).help(L10n.text("Show Details"))
        }
    }
}

/// A saved cloud file, using the same panel as a channel card and the file row's label.
private struct FavoriteCloudRow: View {
    let file: FavoriteCloudFile

    var body: some View {
        let cloud = file.cloudFile
        let driveName = CloudFiles.drive(key: file.driveKey)?.name ?? file.driveKey
        HStack(spacing: 10) {
            FavoriteCloudOpener(file: file) {
                FileRowLabel(symbol: cloud.symbol, tint: cloud.tint, title: file.fileName, subtitle: driveName, chevron: cloud.isFolder)
            }
            .glassRow()
            .favoriteMenu(.cloud(file), name: file.fileName)
            #if !os(tvOS)
            FavoriteHeartButton(item: .cloud(file), name: file.fileName)
                .fixedSize()
            #endif
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel()
    }
}

struct ChannelLogo: View {
    let channel: Channel
    var size: CGFloat = 50
    /// Shortcuts can show an already cached logo but never load an uncached one.
    var cachedOnly = false
    private static let palette: [[Color]] = [
        [Brand.cyan, Color(red: 0.05, green: 0.36, blue: 0.75)], [Brand.indigo, Color(red: 0.20, green: 0.22, blue: 0.62)],
        [Brand.teal, Color(red: 0.04, green: 0.42, blue: 0.55)], [Color(red: 0.62, green: 0.50, blue: 1.0), Color(red: 0.32, green: 0.18, blue: 0.62)],
        [Color(red: 0.45, green: 0.66, blue: 0.95), Color(red: 0.16, green: 0.30, blue: 0.55)],
    ]
    private var colors: [Color] {
        Self.palette[channel.name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % Self.palette.count]
    }
    @State private var loaded: ChannelLogoArt?
    @StoredSetting(ChannelLogoAddress.key) private var logoAddress = ""
    /// The playlist's own logo, then, for a playlist's channel, where the viewer's logo address may have one (#6846).
    private var addresses: [URL] {
        let own = channel.logo.map { [$0] } ?? []
        guard !logoAddress.isEmpty, !LiveCatalog.isRoom(channel.url) else { return own }
        return own + ChannelLogoAddress.addresses(for: channel.name, typed: logoAddress)
    }
    /// The loaded logo or, until it arrives, the one already decoded for this address, so a row made again draws it at once.
    private func art(_ addresses: [URL]) -> ChannelLogoArt? {
        if let loaded, addresses.contains(loaded.url) { return loaded }
        return addresses.lazy.compactMap(ChannelLogoArt.cached).first
    }
    var body: some View {
        #if os(tvOS)
        let size: CGFloat = 72
        #endif
        let addresses = self.addresses
        let art = self.art(addresses)
        let shown = art?.url
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(channel.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                .font(.system(size: size * 0.4, weight: .bold, design: .rounded)).foregroundStyle(.white)
            if let art {
                Image(decorative: art.image, scale: 1).resizable().scaledToFit().padding(size * 0.12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(art.plate)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .task(id: addresses) {
            // A logo from further down the list shows meanwhile, but the ones before it are still tried: the playlist's
            // own takes its place once it loads again.
            guard !cachedOnly, shown != addresses.first else { return }
            for url in addresses where !ChannelLogoArt.isMissing(url) {
                if let found = ChannelLogoArt.cached(url) { loaded = found; return }
                if let found = await ChannelLogoArt.load(url) { loaded = found; return }
                guard !Task.isCancelled else { return }
                // The playlist's own logo is asked for again on each visit, as before.
                if url != channel.logo { ChannelLogoArt.setMissing(url) }
            }
        }
    }
}

#if !os(tvOS)
/// Settings › Live TV › Channel Logo Address (#6846): the address, typed in an alert as a playlist's guide address is.
struct ChannelLogoAddressRow: View {
    @StoredSetting(ChannelLogoAddress.key) private var address = ""
    @State private var editing = false
    @State private var text = ""

    private var status: String {
        if address.isEmpty { return L10n.text("Off") }
        guard let template = ChannelLogoAddress.template(address) else { return L10n.text("The address needs http(s) and {name} in it.") }
        return URL(string: template.replacingOccurrences(of: "{name}", with: "name"))?.host() ?? template
    }

    var body: some View {
        Button { text = address; editing = true } label: {
            FormLabel(symbol: "photo.fill", tint: .orange, title: L10n.text("Channel Logo Address"), subtitle: status)
                .foregroundStyle(.primary)
        }
        .accessibilityIdentifier("settings.liveLogoAddress")
        .alert(L10n.text("Channel Logo Address"), isPresented: $editing) {
            TextField("https://…/{name}.png", text: $text)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            Button(L10n.text("Save")) { address = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("For channels whose playlist gives no logo: an address with {name} where the channel's name goes. Leave it empty to look nothing up."))
        }
    }
}
#endif

/// A channel's logo and the plate it sits on: light grey, or dark grey for a light logo with a transparent background,
/// whose white lettering vanished on the light plate (#3643).
struct ChannelLogoArt {
    let url: URL
    let image: CGImage
    let light: Bool
    var plate: Color { light ? Color(white: 0.24) : Color(white: 0.85) }

    /// NSCache is safe from any thread; the tone is worked out once per logo.
    private nonisolated(unsafe) static let tones = NSCache<NSURL, NSNumber>()

    /// Addresses that had no logo, and when they were asked: a logo address has none for many channels, and a list
    /// would ask for them again each time a row comes on screen.
    private static let missing = OSAllocatedUnfairLock(initialState: [URL: Date]())
    static func isMissing(_ url: URL) -> Bool { missing.withLock { $0[url].map { Date().timeIntervalSince($0) < 600 } ?? false } }
    static func setMissing(_ url: URL) { missing.withLock { $0[url] = Date() } }

    static func cached(_ url: URL) -> ChannelLogoArt? {
        guard let image = PosterPalette.cachedImage(url), let light = tones.object(forKey: url as NSURL) else { return nil }
        return ChannelLogoArt(url: url, image: image, light: light.boolValue)
    }

    /// Through the poster loader, which keeps logos on disk too: a long channel list no longer fetches them every visit.
    static func load(_ url: URL) async -> ChannelLogoArt? {
        guard let image = await PosterPalette.image(url) else { return nil }
        let light = tones.object(forKey: url as NSURL)?.boolValue ?? LogoTone.isLight(image)
        tones.setObject(NSNumber(value: light), forKey: url as NSURL)
        return ChannelLogoArt(url: url, image: image, light: light)
    }
}

struct ChannelCard: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    @Environment(\.selectsFavorites) private var selecting
    let channel: Channel
    /// Whether the card shows if the channel is on the air: the Favorites page does, where a room can be off.
    var showsStatus = false
    /// The live home shortcuts are a local list, without background response, guide or preview requests.
    var shortcut = false
    /// How the card plays its channel, when it is one of a list to switch through (#1010).
    var play: ((Channel) -> Void)? = nil
    var body: some View {
        let favorite = store.isFavorite(channel)
        HStack(spacing: 10) {
            Button {
                guard drag?.active != true else { return }
                if let play { play(channel) } else { store.playing = channel }
            } label: {
                HStack(spacing: 14) {
                    ChannelLogo(channel: channel, cachedOnly: shortcut)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(channel.displayName).font(.headline).foregroundStyle(.primary).lineLimit(1)
                            // How quickly it answers, with Response Times on (#3843).
                            if !shortcut { ChannelResponseBadge(channel: channel).font(.caption2).foregroundStyle(.secondary) }
                        }
                        HStack(spacing: 0) {
                            // On the air or not, for a live room on the Favorites page.
                            if shortcut {
                                Text(channel.displayGroup).lineLimit(1)
                            } else {
                                if showsStatus, LiveStatusProbe.probes(channel) { LiveStatusBadge(channel: channel) }
                                // What's on now, when the playlist has a guide (#802).
                                NowOnText(channel: channel, otherwise: channel.displayGroup).lineLimit(1)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.rowCardButton()
            if !shortcut {
                ProgrammeCatchupButton(channel: channel) { replay in
                    if let play { play(replay) } else { store.playing = replay }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 44, height: 44)
            }
            Button { if drag?.active != true { store.toggleFavorite(channel) } } label: {
                Image(systemName: favorite ? "heart.fill" : "heart")
                    .font(.title3).foregroundStyle(favorite ? Brand.rose : .secondary)
                    .frame(width: 44, height: 44).contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .opacity(selecting ? 0 : 1)
            .accessibilityLabel(favorite ? L10n.text("Remove %@ from favorites", channel.name) : L10n.text("Add %@ to favorites", channel.name))
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel()
        #if os(iOS)
        // Not in a strip that reorders by dragging: there a long press starts a drag.
        // Favorite Channels on the Live TV page are shortcuts too, and get the same long-press preview and menu (#10539).
        .modifier(ChannelPreviewMenu(channel: channel, enabled: drag == nil) {
            if let play { play(channel) } else { store.playing = channel }
        })
        #elseif os(macOS)
        .contextMenu {
            // On the Favorites page: Pin to Top and the folders (#7593).
            FavoriteShelfMenuItems(item: .live(channel))
            ChannelLineMenuItems(channel: channel)
        }
        #endif
    }
}

/// Every live platform and playlist with a tick: ticked ones show in Live TV, Watch Now and live search (#601, #783, #837).
/// The built-in platforms and a subscription's playlists can't be deleted on their own, so they are hidden; a playlist
/// added as its own subscription can be removed, and another one added, from here.
struct LiveSourcesEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @StoredSetting(LivePageRows.favoritesKey) private var showsFavoriteChannels = false
    @StoredSetting(LivePageRows.recentKey) private var showsRecentChannels = true
    /// False when the page is pushed, as from the Sources tab: a NavigationStack of its own inside a pushed page drew
    /// only a yellow warning sign, and the tab's stack then pushed blank pages until the app was quit (#3689). Pushed,
    /// it leaves Done out too, as Back takes the viewer out. No default, so every caller says which it is.
    private let presented: Bool
    /// Opened to add a playlist: the add sheet comes up with the page, once.
    private let adds: Bool
    init(presented: Bool, adds: Bool = false) { self.presented = presented; self.adds = adds }
    @State private var removing: SubscriptionEntry?
    #if !os(tvOS)
    /// A playlist added as its own subscription being renamed here (#7947), and the name being typed. Not on Apple TV, whose
    /// pushed pages hang with an alert: Settings › Subscriptions renames it there.
    @State private var renaming: SubscriptionEntry?
    @State private var renameDraft = ""
    #endif
    /// The page this is to `ImportConflictDialog`: a question about a picked file's name shows here only (#1682).
    @State private var conflictPresenter = UUID()
    /// Groups folded away in the Hide or Show Live TV list, by section id, like Hide or Show Sources (#5568).
    @State private var collapsed = Set<String>()
    #if os(iOS)
    @State private var adding = false
    @State private var offeredAdd = false
    #endif
    #if !os(tvOS)
    @State private var choosesFile = false
    #endif

    private var platforms: [LiveSource] { store.allLiveSources.filter(\.isBuiltIn) }
    private var groups: [LivePlaylistGroup] { store.livePlaylistGroups(store.allLiveSources) }
    private var sections: [(id: String, title: String, sources: [LiveSource])] {
        (platforms.isEmpty ? [] : [("platforms", L10n.text("Live Platforms"), platforms)])
            + groups.map { ($0.id.isEmpty ? "playlists" : $0.id, $0.title ?? L10n.text("Live Playlists"), $0.sources) }
    }
    private func shown(_ source: LiveSource) -> Bool { !store.hiddenLiveSources.contains(source) }
    private func setHidden(_ sources: [LiveSource], _ hidden: Bool) {
        withAnimation(.smooth) { store.hiddenLiveSources.setHidden(sources, hidden: hidden) }
    }
    private var removeTitle: String { removing.map { L10n.text("Remove the playlist %@?", $0.title) } ?? "" }
    private var removingShown: Binding<Bool> { Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }) }

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "eye.slash", title: L10n.text("Hide or Show Live TV"),
                          subtitle: L10n.text("Ticked platforms and playlists show in Live TV and Watch Now.")) {
            TVSettingsSection(title: L10n.text("Live TV"), footer: L10n.text("Hiding Recent Channels only takes the row off the Live TV page. The channels are kept, and turning it back on shows them again.")) {
                TVSettingsToggle(title: L10n.text("Recent Channels"), isOn: $showsRecentChannels)
                    .settingsSwitch()
                    .accessibilityIdentifier("live.edit.recentChannels")
                TVSettingsToggle(title: L10n.text("Favorite Channels"), isOn: $showsFavoriteChannels)
                    .settingsSwitch()
                    .accessibilityIdentifier("live.edit.favoriteChannels")
            }
            ForEach(sections, id: \.id) { section in
                TVSettingsSection(title: section.title) {
                    ForEach(section.sources) { source in
                        let isShown = shown(source)
                        Button { setHidden([source], isShown) } label: {
                            TVSettingsRowLabel(title: source.name, value: isShown ? nil : L10n.text("Hidden")) {
                                Image(systemName: isShown ? "checkmark.circle.fill" : "circle").font(.system(size: 30))
                            }
                        }
                        .glassRow()
                        .accessibilityAddTraits(isShown ? [.isSelected] : [])
                        .contextMenu {
                            if let entry = store.playlistSubscription(source) {
                                Button(role: .destructive) { removing = entry } label: { Label(L10n.text("Remove Playlist"), menuIcon: "trash") }
                            }
                        }
                    }
                }
            }
            TVSettingsSection(footer: L10n.text("An M3U or TXT address, or a subscription with live playlists.")) {
                TVSettingsLink(title: L10n.text("Add Live Playlist")) { TVAddSubscriptionPage() }
            }
        }
        .confirmationDialog(removeTitle, isPresented: removingShown, titleVisibility: .visible) { removeActions } message: { removeMessage }
        #else
        if presented {
            NavigationStack { editor }
            #if os(macOS)
            .frame(width: 480, height: 600)
            #endif
        } else {
            editor
        }
        #endif
    }

    #if !os(tvOS)
    private var editor: some View {
        List {
            Section {
                Text(L10n.text("Ticked platforms and playlists show in Live TV and Watch Now."))
                    .font(.subheadline).foregroundStyle(.secondary)
                    #if os(iOS)
                    .listRowBackground(Surface())
                    #endif
            } footer: {
                Text(L10n.text("Built-in platforms and a subscription's playlists can't be deleted, only hidden. A playlist added as its own subscription can be removed here."))
            }
            Section {
                Toggle(L10n.text("Recent Channels"), isOn: $showsRecentChannels)
                    .settingsSwitch()
                    .accessibilityIdentifier("live.edit.recentChannels")
                Toggle(L10n.text("Favorite Channels"), isOn: $showsFavoriteChannels)
                    .settingsSwitch()
                    .accessibilityIdentifier("live.edit.favoriteChannels")
            } header: {
                Text(L10n.text("Live TV"))
            } footer: {
                Text(L10n.text("Hiding Recent Channels only takes the row off the Live TV page. The channels are kept, and turning it back on shows them again."))
            }
            ForEach(sections, id: \.id) { section in
                let hidden = section.sources.filter { !shown($0) }
                let folded = collapsed.contains(section.id)
                Section {
                    if !folded {
                        ForEach(section.sources) { source in row(source) }
                    }
                } header: {
                    HStack(spacing: 12) {
                        Button {
                            withAnimation(.smooth) {
                                if folded { collapsed.remove(section.id) } else { collapsed.insert(section.id) }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: folded ? "chevron.right" : "chevron.down")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(section.title).lineLimit(1)
                            }
                        }
                        .accessibilityLabel(section.title)
                        Spacer(minLength: 8)
                        Button(L10n.text("Show All")) { setHidden(section.sources, false) }.disabled(hidden.isEmpty)
                        Button(L10n.text("Hide All")) { setHidden(section.sources, true) }.disabled(hidden.count == section.sources.count)
                    }
                    .buttonStyle(.borderless)
                    .textCase(nil)
                }
            }
            addSection
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(L10n.text("Hide or Show Live TV"))
        .toolbar {
            if presented {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold).accessibilityIdentifier("live.edit.done")
                }
            }
        }
        .confirmationDialog(removeTitle, isPresented: removingShown, titleVisibility: .visible) { removeActions } message: { removeMessage }
        .background { renameAlert }
        .copyingFileImporter(isPresented: $choosesFile, allowedContentTypes: SubscriptionFile.types, allowsMultipleSelection: true) { result in
            store.importConflicts.start(conflictPresenter) { await store.importSubscriptionFiles(result, presenter: conflictPresenter) }
        }
        // A picked file named like one already added asks Replace or Keep Both (#1682).
        .importConflictDialog(presenter: conflictPresenter)
        #if os(iOS)
        .sheet(isPresented: $adding) { AddSubscriptionSheet() }
        .task { if adds, !offeredAdd { offeredAdd = true; adding = true } }
        #endif
    }
    #endif

    @ViewBuilder private var removeActions: some View {
        Button(L10n.text("Remove Playlist"), role: .destructive) { if let removing { store.removeSubscription(removing) } }
        Button(L10n.text("Cancel"), role: .cancel) {}
    }
    private var removeMessage: some View { Text(L10n.text("It was added as a subscription of its own, so the subscription is removed too.")) }

    #if !os(tvOS)
    /// Renaming writes the subscription's name, as its settings page does; empty brings back its own title.
    private var renameAlert: some View {
        Color.clear.alert(L10n.text("Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L10n.text("Name"), text: $renameDraft)
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Rename")) { if let renaming { store.renameSubscription(renaming, to: renameDraft) } }
        }
    }

    private func row(_ source: LiveSource) -> some View {
        let isShown = shown(source)
        let entry = store.playlistSubscription(source)
        return Button { setHidden([source], isShown) } label: {
            HStack(spacing: 12) {
                Image(systemName: isShown ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(isShown ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
                Group {
                    if let platform = source.platform { LivePlatformMark(platform: platform, size: 32) }
                    else { MonogramIcon(seed: source.name, label: SourceLabel(source.name), size: 32) }
                }
                .opacity(isShown ? 1 : 0.45)
                Text(source.name).font(.body.weight(.medium)).lineLimit(1)
                    .foregroundStyle(isShown ? Color.primary : Color.secondary)
                Spacer(minLength: 8)
                if !isShown { Text(L10n.text("Hidden")).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isShown ? [.isSelected] : [])
        .swipeActions {
            if let entry {
                Button(role: .destructive) { removing = entry } label: { Label(L10n.text("Remove Playlist"), systemImage: "trash") }
            }
        }
        .contextMenu {
            if let entry {
                Button { renaming = entry; renameDraft = entry.name } label: { Label(L10n.text("Rename"), menuIcon: "pencil") }
                Button(role: .destructive) { removing = entry } label: { Label(L10n.text("Remove Playlist"), menuIcon: "trash") }
            }
        }
        #if os(iOS)
        .listRowBackground(Surface())
        #endif
    }

    @ViewBuilder private var addSection: some View {
        @Bindable var store = store
        Section {
            #if os(iOS)
            Button { adding = true } label: { Label(L10n.text("Add Live Playlist"), systemImage: "plus") }
                .listRowBackground(Surface())
            #else
            TextField(L10n.text("Subscription URL (TVBox JSON, M3U or TXT)"), text: $store.subscriptionAddress)
                .autocorrectionDisabled()
                .onSubmit(add)
            Button(L10n.text("Add Live Playlist"), action: add)
                .disabled(store.importing || store.subscriptionAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #endif
            Button { choosesFile = true } label: { Label(L10n.text("Add from File…"), systemImage: "doc.badge.plus") }
                .disabled(store.importing)
                #if os(iOS)
                .listRowBackground(Surface())
                #endif
        } footer: {
            if let error = store.importError { Text(error).foregroundStyle(Brand.amber) }
            else { Text(L10n.text("An M3U or TXT address, or a subscription with live playlists.")) }
        }
    }

    private func add() {
        Task { await store.importSubscription() }
    }
    #endif
}
