import SwiftUI
import TVCore

/// A built-in live platform: its areas as chips over a grid of rooms, like the platform's own live
/// home, more rooms as the grid scrolls, and its search.
struct LivePlatformView: View {
    let platform: LivePlatform
    var initialQuery = ""
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var areas: [LiveArea] = []
    @State private var areaGroups: [LiveAreaGroup] = []
    @State private var selectedGroup: LiveAreaGroup?
    @State private var showingFavorites = false
    @State private var area: LiveArea?
    @State private var rooms: [LiveRoom] = []
    @State private var page = 0
    @State private var exhausted = false
    @State private var loader: Task<Void, Never>?
    @State private var error: String?
    @State private var query = ""
    /// Read again on appearing: Douyin becomes searchable once signed in. It starts as the platform is: iOS 26 leaves
    /// the search field's magnifying glass on the page, and on every page after it, when a field goes as its page opens (#893).
    @State private var searchable: Bool
    /// The plugin said it shows nothing until the viewer signs in (Kuaishou, Xiaohongshu).
    @State private var needsSignIn = false
    #if !os(tvOS)
    @State private var signInFlow: LivePluginLoginFlow?
    @State private var signingIn = false
    #endif
    @State private var qrPlan: LivePluginQRPlan?
    @State private var qrSignIn = false
    /// The home page of a plugin platform, while its "Recommended" area is selected.
    @State private var feed: LivePluginCatalog.HomeFeed?
    @State private var deviceCode = false
    @State private var deviceSignIn = false
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(platform: LivePlatform, initialQuery: String = "") {
        self.platform = platform
        self.initialQuery = initialQuery
        _searchable = State(initialValue: platform.searchable)
    }

    /// The saved room address identifies its platform, including installed plugins; names and loaded rooms do not.
    private var platformFavorites: [Channel] {
        // If two platforms share a scheme, a saved address cannot distinguish them. Do not attribute it to either.
        let owners = LivePlatform.all.filter { $0.scheme == platform.scheme }
        guard owners.count == 1, owners.first?.id == platform.id else { return [] }
        return store.favorites.liveChannels.filter {
            $0.url.scheme?.lowercased() == platform.scheme && $0.url.host() == "room" &&
                !$0.url.lastPathComponent.isEmpty && $0.url.lastPathComponent != "/"
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if trimmed.isEmpty { browse } else {
                    LiveRoomSearch(platform: platform, query: trimmed, signIn: canSignIn ? AnyView(signInPage) : nil) { await lookForSignIn($0) }
                }
            }.pageContainer()
        }
        .screenBackdrop()
        .liveSearchable(searchable, text: $query, prompt: L10n.text("Search %@", platform.name))
        .screenTitle(platform.name)
        .onAppear { searchable = platform.searchable }
        .onChange(of: platformFavorites.isEmpty) { _, empty in
            if empty { showingFavorites = false }
        }
        .onChange(of: store.profile.id) { _, _ in showingFavorites = false }
        #if !os(tvOS)
        .toolbar { Button { reload() } label: { Label(L10n.text("Refresh"), systemImage: "arrow.clockwise") }.disabled(loader != nil).accessibilityLabel(L10n.text("Refresh")) }
        #endif
        .task {
            if query.isEmpty, !initialQuery.isEmpty { query = initialQuery }
            if areas.isEmpty { reload() }
        }
        .onDisappear { loader?.cancel(); loader = nil }
        #if !os(tvOS)
        .sheet(isPresented: $signingIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed), let signInFlow { LivePluginWebSignIn(plugin: plugin, flow: signInFlow) }
        }
        .sheet(isPresented: $qrSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed), let qrPlan {
                LivePluginQRPage(plugin: plugin, plan: qrPlan, useWebPage: signInFlow == nil ? nil : { signingIn = true })
            }
        }
        .sheet(isPresented: $deviceSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed) { LivePluginDevicePage(plugin: plugin) }
        }
        #else
        .navigationDestination(isPresented: $deviceSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed) { LivePluginDevicePage(plugin: plugin) }
        }
        // A page, not a sheet: sheets over a pushed page hang on tvOS 27.
        .navigationDestination(isPresented: $qrSignIn) {
            if let plugin = platform.plugin.flatMap(LivePlugins.shared.installed), let qrPlan { LivePluginQRPage(plugin: plugin, plan: qrPlan) }
        }
        #endif
        // Signed in (here or in Settings): show the rooms.
        .onReceive(NotificationCenter.default.publisher(for: LivePluginAccounts.changed).receive(on: RunLoop.main)) { note in
            if needsSignIn, note.object as? String == platform.plugin { reload() }
        }
    }

    private var areaPinScope: String { PinnedTabs.scope(kind: "livePlatform", owner: platform.id) }
    @ViewBuilder private var browse: some View {
        let favorites = platformFavorites
        let favoritesSelected = showingFavorites && !favorites.isEmpty
        if platform.account == "douyin" && !searchable { DouyinSignInBanner() }
        if areaGroups.count > 1 || !favorites.isEmpty {
            ChipRow(scrollTo: favoritesSelected ? "favorites" : selectedGroup.map { "group:" + $0.id }) {
                // Lazy: a platform can list hundreds of categories, and hundreds of glass chips made at once in one
                // glass container stuttered as the row scrolled (#3587). Only the chips in view are made.
                GlassGroup(spacing: 8) {
                    LazyHStack(spacing: 8) {
                        if !favorites.isEmpty {
                            Chip(title: L10n.text("Favorites"), selected: favoritesSelected, symbol: "heart.fill") {
                                showingFavorites.toggle()
                            }.id("favorites")
                        }
                        ForEach(store.pinnedTabs.arrange(areaGroups, scope: areaPinScope, id: \.id)) { group in
                            let pinned = store.pinnedTabs.contains(scope: areaPinScope, id: group.id)
                            Chip(title: ContentText.display(group.name), selected: !favoritesSelected && selectedGroup?.id == group.id, symbol: pinned ? "pin.fill" : nil) { select(group) }
                                .id("group:" + group.id)
                                .pinTabMenu(pinned: pinned) {
                                    store.pinnedTabs.toggle(scope: areaPinScope, id: group.id)
                                    if !pinned { select(group) }
                                }
                        }
                    }
                }.padding(.vertical, 4)
            }
        }
        if areaGroups.isEmpty && loader != nil && !favoritesSelected {
            ChipSkeletonRow()
        }
        if favoritesSelected {
            favoriteGrid(favorites)
        } else {
            areaContents
        }
    }

    /// Use the saved channels, not a filtered page of the remote platform; saved rooms may be off air.
    private func favoriteGrid(_ channels: [Channel]) -> some View {
        let origin = store.importOrigin
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
            ForEach(channels) { channel in
                ChannelCard(channel: channel, showsStatus: true) { tapped in
                    guard store.importOrigin == origin else { return }
                    let current = platformFavorites
                    guard let saved = current.first(where: { $0.id == tapped.id }) else { return }
                    // With the favorites of every platform to switch through, not only this one's (#10109).
                    store.watchFavorite(saved)
                }
            }
        }.tvFocusSection()
    }

    @ViewBuilder private var areaContents: some View {
        if let selectedGroup, selectedGroup.isHierarchical, selectedGroup.areas.count > 1 {
            // Second-level areas pin within their own group, never across the platform's other groups.
            let subPinScope = areaPinScope + "|" + selectedGroup.id
            ChipRow(scrollTo: area?.id) {
                GlassGroup(spacing: 8) {
                    LazyHStack(spacing: 8) {
                        ForEach(store.pinnedTabs.arrange(selectedGroup.areas, scope: subPinScope, id: \.id)) { value in
                            let pinned = store.pinnedTabs.contains(scope: subPinScope, id: value.id)
                            Chip(title: ContentText.display(value.name), selected: area == value, symbol: pinned ? "pin.fill" : nil) { select(value) }
                                .id(value.id)
                                .pinTabMenu(pinned: pinned) {
                                    store.pinnedTabs.toggle(scope: subPinScope, id: value.id)
                                    if !pinned { select(value) }
                                }
                        }
                    }
                }.padding(.vertical, 4)
            }
        }
        if let error { if canSignIn { signInPage } else { failure(error) } }
        if let feed, let area, LiveCatalog.isHome(area), feed.sections.count > 1 || !feed.banners.isEmpty {
            LiveHomeFeedView(feed: feed, areas: areas) { select($0) }
        } else {
            LiveRoomGrid(rooms: rooms, title: area.flatMap { $0.id.isEmpty || LiveCatalog.isHome($0) ? nil : ContentText.display($0.name) }, pager: pager) { room in if room.id == rooms.last?.id { more() } }
        }
        if loader != nil && rooms.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
        if loader == nil && error == nil && page > 0 && rooms.isEmpty {
            EmptyResults(symbol: "dot.radiowaves.left.and.right", title: L10n.text("No Live Rooms"))
        }
    }

    /// The platform asks for a sign-in the app can offer.
    private var canSignIn: Bool {
        #if os(tvOS)
        needsSignIn && (qrPlan != nil || deviceCode)
        #else
        needsSignIn && (signInFlow != nil || qrPlan != nil || deviceCode)
        #endif
    }

    private var signInPage: some View {
        #if !os(tvOS)
        // The Mac has no camera app to hand: the code first. A phone can't scan its own screen: the page first.
        EmptyPage(symbol: "person.crop.circle.badge.exclamationmark", title: L10n.text("Sign In to %@", platform.name),
                  message: L10n.text("%@ shows its live rooms once you sign in. The sign-in stays on this device.", platform.name),
                  action: L10n.text("Sign In"), actionSymbol: "person.crop.circle", perform: {
                      if deviceCode { deviceSignIn = true; return }
                      #if os(macOS)
                      if qrPlan != nil { qrSignIn = true } else { signingIn = true }
                      #else
                      if signInFlow != nil { signingIn = true } else { qrSignIn = true }
                      #endif
                  }) { EmptyView() }
            .padding(.vertical, 24)
        #else
        EmptyPage(symbol: "person.crop.circle.badge.exclamationmark", title: L10n.text("Sign In to %@", platform.name),
                  message: L10n.text("%@ shows its live rooms once you sign in. The sign-in stays on this device.", platform.name),
                  action: deviceCode ? L10n.text("Sign In") : L10n.text("Sign In by QR Code"), actionSymbol: "qrcode",
                  perform: { if deviceCode { deviceSignIn = true } else { qrSignIn = true } }) { EmptyView() }
            .padding(.vertical, 24).tvFocusSection()
        #endif
    }

    private func failure(_ error: String) -> some View {
        let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Try again, or choose another source to keep watching."))
        return ErrorState(title: L10n.text("Unable to Load Channels"), message: shown.message,
                   details: shown.details, retry: { reload() }, goBack: { dismiss() }, busy: loader != nil)
            .padding(.vertical, 24).tvFocusSection()
    }

    /// Shows `error`, and whether signing in to the plugin's platform would help.
    private func show(_ error: Error) async {
        await lookForSignIn(error)
        self.error = ErrorPresentation.reason(for: error)
    }

    private func lookForSignIn(_ error: Error) async {
        let code = (error as? LivePluginError)?.code
        needsSignIn = platform.plugin != nil && (code == "AUTH_REQUIRED" || code == "AUTH_EXPIRED")
        #if !os(tvOS)
        if needsSignIn, signInFlow == nil, let id = platform.plugin { signInFlow = await LivePlugins.shared.loginFlow(id) }
        #endif
        if needsSignIn, qrPlan == nil, let id = platform.plugin { qrPlan = await LivePlugins.shared.qrLogin(id) }
        if needsSignIn, !deviceCode, let id = platform.plugin { deviceCode = await LivePlugins.shared.signsInByDeviceCode(id) }
    }

    private func reload() {
        loader?.cancel()
        areas = []; areaGroups = []; selectedGroup = nil; rooms = []; page = 0; exhausted = false; error = nil; needsSignIn = false; feed = nil
        loader = Task {
            do {
                let found = try await LiveCatalog.areaGroups(platform)
                guard !Task.isCancelled else { return }
                areaGroups = found
                areas = found.flatMap(\.areas)
                // Pinned groups come first; so do a group's pinned areas.
                var group = store.pinnedTabs.firstPinned(found, scope: areaPinScope, id: \.id) ?? found.first
                var chosen = group.flatMap { store.pinnedTabs.firstPinned($0.areas, scope: areaPinScope + "|" + $0.id, id: \.id) ?? $0.areas.first }
                #if DEBUG
                // `-qaLiveArea <name>` opens that area, for screenshots.
                if let name = UserDefaults.standard.string(forKey: "qaLiveArea"), let match = areas.first(where: { $0.name == name }) {
                    chosen = match
                    group = found.first(where: { $0.areas.contains(match) })
                }
                #endif
                selectedGroup = group
                area = chosen
                loader = nil
                more()
            } catch {
                guard !Task.isCancelled else { return }
                Diagnostics.shared.failure("live", "\(platform.id) areas", error)
                await show(error); loader = nil
            }
        }
    }

    private func select(_ group: LiveAreaGroup) {
        showingFavorites = false
        guard group.id != selectedGroup?.id, let first = defaultArea(in: group) else { return }
        selectedGroup = group
        selectArea(first)
    }

    private func select(_ value: LiveArea) {
        showingFavorites = false
        guard value != area else { return }
        if let group = areaGroups.first(where: { $0.areas.contains(value) }) { selectedGroup = group }
        selectArea(value)
    }

    private func selectArea(_ value: LiveArea) {
        loader?.cancel(); loader = nil
        area = value; rooms = []; page = 0; exhausted = false; error = nil; feed = nil
        more()
    }

    private func defaultArea(in group: LiveAreaGroup) -> LiveArea? {
        group.areas.first { ["全部", "all", "全部直播"].contains($0.name.lowercased()) } ?? group.areas.first
    }

    /// The rooms after those on the page, for the player's channel list.
    private func pager() -> LiveRoomPager? {
        guard !exhausted, page > 0, let area, !LiveCatalog.isHome(area) else { return nil }
        return LiveRoomPager(after: page) { [platform] in try await LiveCatalog.rooms(platform, area: area, page: $0).map(\.channel) }
    }

    /// The next page of the selected area.
    private func more() {
        guard loader == nil, !exhausted, let area else { return }
        let next = page + 1
        loader = Task {
            do {
                var found: [LiveRoom]
                if LiveCatalog.isHome(area) {
                    // One page: the feed's sections, also flattened for when it has a single one.
                    let home = next == 1 ? try await LiveCatalog.homeFeed(platform) : LivePluginCatalog.HomeFeed()
                    guard !Task.isCancelled else { return }
                    if next == 1 { feed = home }
                    var seen = Set<String>()
                    found = home.sections.flatMap(\.rooms).filter { seen.insert($0.id).inserted }
                } else {
                    found = try await LiveCatalog.rooms(platform, area: area, page: next)
                }
                guard !Task.isCancelled else { return }
                var seen = Set(rooms.map(\.id))
                let fresh = found.filter { seen.insert($0.id).inserted }
                rooms += fresh; page = next
                // A page of only rooms already shown means the list has started over.
                if fresh.isEmpty { exhausted = true }
            } catch {
                guard !Task.isCancelled else { return }
                Diagnostics.shared.failure("live", "\(platform.id) rooms page=\(next)", error)
                if rooms.isEmpty { await show(error) } else { exhausted = true }
            }
            loader = nil
        }
    }
}

/// A plugin platform's home page: its banners in a row that scrolls sideways, then each section under its
/// title. A section whose category is among the platform's areas opens it from the title.
private struct LiveHomeFeedView: View {
    let feed: LivePluginCatalog.HomeFeed
    let areas: [LiveArea]
    let open: (LiveArea) -> Void

    var body: some View {
        if !feed.banners.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                    ForEach(feed.banners) { banner in LiveBannerCard(banner: banner) }
                }
                .padding(.vertical, Self.bleed)
            }
            .scrollClipDisabled()
            .tvFocusSection()
        }
        ForEach(feed.sections) { section in
            let target = section.more.flatMap { more in areas.first { $0.id == more.id } }
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: section.title, action: target.map { area in { open(area) } })
                // The category has the rest: two rows' worth here.
                LiveRoomGrid(rooms: target == nil ? section.rooms : Array(section.rooms.prefix(Self.preview)), title: section.title.isEmpty ? nil : ContentText.display(section.title))
            }
            .tvFocusSection()
        }
    }

    private static var bleed: CGFloat {
        #if os(tvOS)
        24
        #else
        4
        #endif
    }
    private static var preview: Int {
        #if os(tvOS)
        8
        #else
        8
        #endif
    }
}

/// One banner of a platform's home page: its picture, wide, with the title over its foot. Opens the room.
private struct LiveBannerCard: View {
    @Environment(Store.self) private var store
    let banner: LivePluginCatalog.HomeFeed.Banner
    /// Set once the banner's own picture has loaded; until then, and when it never does, the room's cover shows.
    @State private var loaded: CGFloat?

    var body: some View {
        Button { if let room = banner.room { store.playing = room.channel } } label: {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { PosterImage(url: banner.room?.cover, headers: [:]) }
                .overlay { PosterImage(url: banner.image, headers: [:], aspect: $loaded).opacity(loaded == nil ? 0 : 1) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(banner.title.isEmpty ? banner.room?.title ?? "" : banner.title).font(.headline).lineLimit(1)
                        let caption = banner.subtitle.isEmpty ? banner.room?.host ?? "" : banner.subtitle
                        if !caption.isEmpty { Text(caption).font(.caption).opacity(0.8).lineLimit(1) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                }
                .posterClip(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(width: Self.width)
        }
        .cardButton()
        .accessibilityLabel(banner.title)
    }

    private static var width: CGFloat {
        #if os(tvOS)
        760
        #elseif os(macOS)
        440
        #else
        300
        #endif
    }
}

/// Search results for one platform, as a grid.
private struct LiveRoomSearch: View {
    let platform: LivePlatform
    let query: String
    /// The page's sign-in, once `failed` found that the platform wants one: only its rooms offered it, and a search ended on
    /// "Sign in to this platform to see this." with nowhere to do so (#10469).
    var signIn: AnyView?
    var failed: (Error) async -> Void = { _ in }
    @State private var rooms: [LiveRoom] = []
    @State private var searching = false
    @State private var error: String?
    /// Counts the sign-ins, each of which searches again.
    @State private var signIns = 0

    var body: some View {
        Group {
            if error != nil, let signIn {
                signIn
            } else if let error {
                let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Check your network connection and try again."))
                ErrorState(title: L10n.text("Search Failed"), message: shown.message,
                           details: shown.details, symbol: "exclamationmark.magnifyingglass")
                    .padding(.vertical, 24)
            } else if rooms.isEmpty {
                if searching { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
                else { EmptyResults.search(query) }
            } else {
                LiveRoomGrid(rooms: rooms)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LivePluginAccounts.changed).receive(on: RunLoop.main)) { note in
            if error != nil, note.object as? String == platform.plugin { signIns += 1 }
        }
        .task(id: "\(signIns) \(query)") {
            // The view is reused as query changes; drop the last keyword's rooms so they don't show as this
            // keyword's while the new search is debounced and in flight (as LiveSearchResults does below).
            searching = true; error = nil; rooms = []
            // Wait for the typing to pause.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            do { rooms = try await LiveCatalog.search(platform, keyword: query) }
            catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                Diagnostics.shared.failure("live", "\(platform.id) search", error)
                await failed(error)
                guard !Task.isCancelled else { return }
                self.error = ErrorPresentation.reason(for: error); rooms = []
            }
            if !Task.isCancelled { searching = false }
        }
    }
}

/// Tracks a room card's favorite context menu so the tap that ends it doesn't also open another room (#7324). SwiftUI
/// hands the outside tap both to the menu (dismissing it) and to the card underneath; on iPhone that made leaving the
/// favorite focus open the room instead. A tap is consumed while the menu is up, or just after it went down — the two
/// orders in which SwiftUI can deliver the menu's dismissal and the card's action.
struct MenuDismissGuard {
    var presented = false
    var dismissedAt: Date = .distantPast

    /// Whether this tap belongs to dismissing the menu rather than to the card.
    mutating func consumesTap(now: Date = Date()) -> Bool {
        if presented { presented = false; dismissedAt = now; return true }
        return now.timeIntervalSince(dismissedAt) < 0.35
    }
}

struct LiveRoomGrid: View {
    let rooms: [LiveRoom]
    /// The category or section they are, as the page names it: the player's channel list is called that too (#10961).
    var title: String?
    var pager: () -> LiveRoomPager? = { nil }
    var appeared: (LiveRoom) -> Void = { _ in }
    /// Shared across the grid: a menu opened on one card must swallow the tap aimed at another (#7324).
    @State private var menuGuard = MenuDismissGuard()
    var body: some View {
        // Search results can list a room twice.
        var seen = Set<String>()
        let unique = rooms.filter { seen.insert($0.id).inserted }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.tileMin), spacing: Layout.cardSpacing)], spacing: Layout.gridRowSpacing) {
            ForEach(unique) { room in
                LiveRoomCard(room: room, rooms: unique, list: title, pager: pager, menuGuard: $menuGuard).onAppear { appeared(room) }
            }
        }
    }
}

/// The Live tab's search: rooms from each built-in platform that can search, then the matching
/// channels of the subscription's live playlists.
struct LiveSearchResults: View {
    let query: String
    let sources: [LiveSource]
    @Environment(Store.self) private var store
    @State private var found: [LivePlatform: [LiveRoom]] = [:]
    @State private var failures: [LivePlatform: String] = [:]
    @State private var playlists: [String: [Channel]] = [:]
    @State private var loadingPlaylists = true
    private var platforms: [LivePlatform] { sources.compactMap(\.platform).filter(\.searchable) }
    private var playlistSources: [LiveSource] { sources.filter { !$0.isBuiltIn } }
    private var channels: [Channel] {
        var seen = Set<String>()
        // With Merge Channels Across Playlists on, the same channel from every playlist is
        // one result (#7618): playback already gathers its lines from the other playlists
        // and moves to the next on failure, so the repeats only bury the other channels.
        let merging = LiveLineIndex.isOn
        return playlistSources.flatMap { playlists[$0.id] ?? [] }
            .filter { $0.name.localizedCaseInsensitiveContains(query)
                && seen.insert(merging ? LiveChannelName.key($0.name) : $0.id).inserted }
    }
    private var finished: Bool { !loadingPlaylists && platforms.allSatisfy { found[$0] != nil || failures[$0] != nil } }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            ForEach(platforms) { platform in
                if found[platform]?.isEmpty != true || failures[platform] != nil { section(platform) }
            }
            if !channels.isEmpty {
                VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                    SectionHeader(title: L10n.text("Live Channels"))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
                        ForEach(channels.prefix(60)) { ChannelCard(channel: $0, play: watch) }
                    }
                }
            }
            if finished && channels.isEmpty && platforms.allSatisfy({ found[$0]?.isEmpty != false }) {
                EmptyResults.search(query)
            }
        }
        .task(id: query) {
            found = [:]; failures = [:]
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: (LivePlatform, Result<[LiveRoom], Error>).self) { group in
                for platform in platforms {
                    group.addTask {
                        do { return (platform, .success(try await LiveCatalog.search(platform, keyword: query))) }
                        catch { return (platform, .failure(error)) }
                    }
                }
                for await (platform, result) in group where !Task.isCancelled {
                    switch result {
                    case .success(let rooms): found[platform] = rooms
                    case .failure(let error): failures[platform] = error.localizedDescription
                    }
                }
            }
        }
        .task {
            // Playlists load once; searching them is a filter.
            guard playlists.isEmpty else { return }
            // Six playlists at a time; each still lands in `playlists` as it arrives, so its channels
            // become searchable without waiting for the rest. Fetching every playlist at once put
            // dozens of whole lists in flight (and in memory) together.
            await withTaskGroup(of: (String, [Channel]).self) { group in
                var pending = playlistSources.makeIterator()
                func next() {
                    guard !Task.isCancelled, let source = pending.next() else { return }
                    group.addTask { (source.id, (try? await HTTPClient().channels(source)) ?? []) }
                }
                for _ in 0..<6 { next() }
                for await (id, list) in group { playlists[id] = list; next() }
            }
            loadingPlaylists = false
        }
    }

    /// Plays a channel found here with the rest of its playlist to switch through in the player (#1172).
    private func watch(_ channel: Channel) {
        // The playlist it is in goes with it, for Play Last Channel and the recent channels.
        guard let source = playlistSources.first(where: { playlists[$0.id]?.contains { $0.id == channel.id } == true }) else { store.playing = channel; return }
        store.watch(channel, in: LiveLineup(title: source.name, channels: playlists[source.id] ?? []), source: source)
    }

    private func section(_ platform: LivePlatform) -> some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            RouteLink { LivePlatformView(platform: platform, initialQuery: query) } label: {
                HStack(spacing: 10) {
                    LivePlatformMark(platform: platform, size: 28)
                    SectionHeader(title: platform.name)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                    #if !os(tvOS)
                    Spacer(minLength: 0)
                    #endif
                }.contentShape(Rectangle()).foregroundStyle(.primary)
            }.buttonStyle(.plain)
            if let rooms = found[platform] {
                LiveRoomGrid(rooms: Array(rooms.prefix(8)))
            } else if let failure = failures[platform] {
                Text(failure).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            } else {
                ProgressView().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
            }
        }
    }
}

/// A live room: its 16:9 cover with a live badge and the audience, then the title and the streamer.
struct LiveRoomCard: View {
    @Environment(Store.self) private var store
    let room: LiveRoom
    /// The rooms around this one, which travel with it into the player (#9135): its channel list and Previous/Next
    /// Channel switch rooms without leaving, as a playlist's channels do.
    var rooms: [LiveRoom] = []
    /// What the page calls those rooms.
    var list: String?
    var pager: () -> LiveRoomPager? = { nil }
    /// Set by the grid so a tap that only leaves the favorite menu doesn't open this room (#7324).
    @Binding var menuGuard: MenuDismissGuard

    var body: some View {
        let favorite = store.isFavorite(room.channel)
        Button {
            #if os(iOS)
            // Leaving the long-press favorite menu is one tap; don't let it start playback too (#7324).
            if menuGuard.consumesTap() { return }
            #endif
            // A room switches among the rooms it was picked from, a favorite too (#10961): the favorites are a tap away in
            // the player's list (#9135, #4995). On Apple TV, whose list has no such row, a favorite brings the favorites.
            let source = rooms.allSatisfy { $0.platform == room.platform } ? store.liveSources.first { $0.id == room.platform.source.id } : nil
            let lineup = rooms.count > 1 ? LiveLineup(title: list ?? source?.name ?? L10n.text("Live Rooms"), channels: rooms.map(\.channel), isRooms: true, more: pager()) : nil
            #if os(tvOS)
            let favoritesFirst = true
            #else
            let favoritesFirst = lineup == nil
            #endif
            if favoritesFirst, store.favorites.liveChannels.contains(where: { $0.id == room.channel.id }) {
                store.watchFavorite(room.channel, among: lineup, source: source)
            } else if let lineup {
                store.watch(room.channel, in: lineup, source: source)
            } else {
                store.playing = room.channel
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay { PosterImage(url: room.cover, headers: [:]) }
                    .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .coverOverlay(alignment: .topLeading) {
                        HStack(spacing: 5) {
                            Image(systemName: "dot.radiowaves.left.and.right").font(.caption2.weight(.bold))
                            Text(L10n.text("LIVE")).font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Brand.rose, in: Capsule()).padding(8)
                    }
                    .coverOverlay(alignment: .bottomTrailing) {
                        if room.online > 0 {
                            Label(room.online.formatted(.number.notation(.compactName).locale(L10n.locale)), systemImage: "person.2.fill")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.white).labelStyle(.titleAndIcon)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .glassSurface(.regular.tint(.black.opacity(0.45)), in: Capsule()).padding(8)
                        }
                    }
                    .coverOverlay(alignment: .bottomLeading) {
                        if favorite {
                            Image(systemName: "heart.fill").font(.caption).foregroundStyle(Brand.rose)
                                .padding(6).glassSurface(.regular.tint(.black.opacity(0.45)), in: Circle()).padding(8)
                        }
                    }
                Text(ContentText.display(room.title.isEmpty ? room.host : room.title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(1).truncationMode(.tail).cardCaption()
                Text(ContentText.display([room.host, room.area].filter { !$0.isEmpty }.joined(separator: " · "))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .cardCaption()
            }
            // Cards in a row share its height; a one-line title leaves the space below, not between.
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .cardButton()
        .contextMenu {
            // The menu's content appears when it opens and disappears when it closes: bracket it here so the grid
            // knows a favorite menu is up and can spend the next tap leaving that focus (#7324).
            favoriteButton
                .onAppear { menuGuard.presented = true }
                .onDisappear { menuGuard.presented = false; menuGuard.dismissedAt = Date() }
        }
        .accessibilityLabel("\(room.host), \(room.title)")
    }

    private var favoriteButton: some View {
        let favorite = store.isFavorite(room.channel)
        return Button(favorite ? L10n.text("Remove %@ from favorites", room.host) : L10n.text("Add %@ to favorites", room.host),
                      systemImage: favorite ? "heart.slash" : "heart") { store.toggleFavorite(room.channel) }
    }
}

extension LivePlatform {
    /// The platform's brand colour, behind its mark and its card.
    var color: Color {
        let hex = tint.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return Brand.rose }
        return Color(red: Double(value >> 16 & 0xff) / 255, green: Double(value >> 8 & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}

/// A room each built-in platform is showing now, for its card: the busiest room with a cover in the
/// first of its areas that has one (a signed-out "Following" list is empty), asked again after ten
/// minutes. The fetch outlives the card's appearance: a slow platform would otherwise never finish.
@MainActor @Observable final class LivePreviews {
    static let shared = LivePreviews()
    private(set) var rooms: [LivePlatform: LiveRoom] = [:]
    @ObservationIgnored private var asked: [LivePlatform: Date] = [:]

    func load(_ platform: LivePlatform) {
        if let date = asked[platform], Date.now.timeIntervalSince(date) < 600 { return }
        asked[platform] = .now
        Task {
            let areas = (try? await LiveCatalog.areas(platform)) ?? []
            for area in areas.prefix(3) {
                let found = (try? await LiveCatalog.rooms(platform, area: area, page: 1)) ?? []
                if let room = found.filter({ $0.cover != nil }).max(by: { $0.online < $1.online }) {
                    rooms[platform] = room
                    return
                }
            }
            // Nothing to show: ask again next time the card shows.
            asked[platform] = nil
        }
    }
}

/// A built-in platform as a 16:9 card: its mark and name over a room it is showing now, or over its
/// brand colour until that loads. Use with `tileButton()`: on tvOS the card draws its own focus ring.
struct LivePlatformCard: View {
    let platform: LivePlatform
    @Environment(\.isFocused) private var isFocused
    #if os(tvOS)
    private var focused: Bool { isFocused }
    private let mark: CGFloat = 56, padding: CGFloat = 22, radius: CGFloat = 26
    private let titleFont = Font.system(size: 30, weight: .bold), detailFont = Font.system(size: 22, weight: .medium)
    #else
    private let focused = false
    private let mark: CGFloat = 28, padding: CGFloat = 10, radius: CGFloat = 16
    private let titleFont = Font.subheadline.weight(.semibold), detailFont = Font.caption2
    #endif
    private var room: LiveRoom? { LivePreviews.shared.rooms[platform] }
    #if os(iOS)
    private static let compact = true
    #else
    private static let compact = false
    #endif

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
            // A cover fills the card and runs past it (some are portrait); clipping hides that but still lets it
            // take clicks, so on the Mac the card above a portrait cover didn't open.
            .background { backdrop.allowsHitTesting(false).animation(.easeOut(duration: 0.3), value: room) }
            // Shade under the caption so white text reads on any cover.
            .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.15), location: 0), .init(color: .clear, location: 0.3), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .topTrailing) { ZStack { if room != nil { badge.padding(padding) } }.animation(.easeOut(duration: 0.3), value: room) }
            .overlay(alignment: .bottomLeading) { caption.padding(padding).animation(.easeOut(duration: 0.3), value: room) }
            .clipShape(shape)
            .contentShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1) }
            // Only what is on the card fades in, never the card: rooms come in just as the page opens and its rows are
            // still finding their places, and an animation on the whole card can move it there slowly too (#9626).
            .geometryGroup()
            .onAppear { LivePreviews.shared.load(platform) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(platform.name)
    }

    @ViewBuilder private var backdrop: some View {
        ZStack {
            platform.color
            LinearGradient(colors: [.white.opacity(0.18), .black.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if platform.split {
                RadialGradient(colors: [Color(red: 0.15, green: 0.96, blue: 0.94).opacity(0.35), .clear], center: .topTrailing, startRadius: 0, endRadius: 260)
                RadialGradient(colors: [Color(red: 1.0, green: 0.17, blue: 0.33).opacity(0.35), .clear], center: .bottomLeading, startRadius: 0, endRadius: 260)
            }
            if let cover = room?.cover {
                AsyncImage(url: cover) { phase in
                    if let image = phase.image { image.resizable().scaledToFill().transition(.opacity) }
                }
            }
        }
    }

    private var caption: some View {
        HStack(spacing: padding * 0.7) {
            LivePlatformMark(platform: platform, size: mark)
            details
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(platform.name).font(titleFont).lineLimit(1)
            HStack(spacing: 10) {
                if let room {
                    // A phone's card has room for the audience only.
                    if !Self.compact || room.online == 0 { Text(ContentText.display(room.host.isEmpty ? room.title : room.host)).lineLimit(1) }
                    if room.online > 0 {
                        Label(room.online.formatted(.number.notation(.compactName).locale(L10n.locale)), systemImage: "person.2.fill")
                            .labelStyle(.titleAndIcon).lineLimit(1).layoutPriority(1)
                    }
                } else {
                    Text(platform.plugin != nil ? L10n.text("Plugin") : L10n.text("Recommended"))
                }
            }
            .font(detailFont).foregroundStyle(.white.opacity(0.8))
        }
    }

    private var badge: some View {
        HStack(spacing: 5) {
            Image(systemName: "dot.radiowaves.left.and.right")
            Text(L10n.text("LIVE"))
        }
        .font(.caption2.weight(.bold)).foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Brand.rose, in: Capsule())
    }
}

/// A live platform's icon: Bilibili's own mark, a plugin's own icon, the others as their initial on the platform's colour.
struct LivePlatformMark: View {
    let platform: LivePlatform
    var size: CGFloat = 44

    var body: some View {
        #if os(tvOS)
        let size = size >= 44 ? max(size, 56) : size
        #endif
        if platform.mark == "bilibili" { BilibiliMark(size: size) }
        else if platform.plugin != nil { PluginIconView(file: platform.icon, fallback: platform.name, size: size) }
        // A split glyph has cyan and red offsets, like Douyin's.
        else { tile(platform.glyph, platform.color, size: size, split: platform.split) }
    }

    private func tile(_ glyph: String, _ color: Color, size: CGFloat, split: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        let offset = split ? size * 0.03 : 0
        return Text(glyph).font(.system(size: size * 0.52, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            .background { Text(glyph).font(.system(size: size * 0.52, weight: .heavy, design: .rounded)).foregroundStyle(Color(red: 0.15, green: 0.96, blue: 0.94)).offset(x: -offset, y: -offset).opacity(split ? 1 : 0) }
            .background { Text(glyph).font(.system(size: size * 0.52, weight: .heavy, design: .rounded)).foregroundStyle(Color(red: 1.0, green: 0.17, blue: 0.33)).offset(x: offset, y: offset).opacity(split ? 1 : 0) }
            .frame(width: size, height: size)
            .background(color, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

extension View {
    /// The system search, on platforms that can search.
    @ViewBuilder func liveSearchable(_ enabled: Bool, text: Binding<String>, prompt: String) -> some View {
        if enabled && !Self.hidesSearchForScreenshots { browseSearchable(text: text, prompt: prompt) } else { self }
    }
    /// `-qaHideSearch 1` (debug builds) leaves out the search field, whose tvOS keyboard would fill
    /// the top of website screenshots.
    private static var hidesSearchForScreenshots: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "qaHideSearch")
        #else
        false
        #endif
    }
}
